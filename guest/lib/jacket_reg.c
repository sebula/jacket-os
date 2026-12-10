/*
 * libjacketreg.so: LD_PRELOAD for CUDA programs in the guest. When the program asks NVIDIA's driver to
 * register some of its own memory for the card (libcuda's OS descriptors, cudaHostRegister, pinned
 * buffers), move just those pages to the card-visible NUMA node first (mbind with MPOL_MF_MOVE), so the
 * card can reach them through the window. The rest of the process stays where Linux puts it.
 *
 * The two routes into the driver (src/nvidia/arch/nvalloc/unix/src/escape.c, 615.78.08):
 *   NV_ESC_RM_VID_HEAP_CONTROL, function NVOS32_FUNCTION_ALLOC_OS_DESCRIPTOR, virtual-address descriptor
 *   NV_ESC_RM_ALLOC_MEMORY, class NV01_MEMORY_SYSTEM_OS_DESCRIPTOR
 * each directly or through NV_ESC_IOCTL_XFER_CMD.
 *
 * Also, for the length of every ioctl on an NVIDIA device (nvidia*, nvidia-uvm), the calling thread's memory
 * policy is bound to the window node, so memory the drivers allocate for the program in that call
 * (nvidia-uvm's own buffers, for one) lands there too; the thread's policy is restored afterwards.
 *
 * Not in Chromium's child processes (an argument --type=…: the zygote and what it forks, the GPU process; Steam's
 * interface, CEF): their seccomp filter kills the process at the first memory-policy call (get_mempolicy), so
 * there every ioctl goes straight to the driver. Their drawing registers no memory that needs the window node.
 *
 * Environment: JACKET_WINDOW_NODE (default 1), JACKET_REG_LOG=1 to print each move, 2 every NVIDIA ioctl.
 * Build in the guest (headers: NVIDIA's, MIT, from open-gpu-kernel-modules 615.78.08):
 *   gcc -O2 -shared -fPIC -I<src/common/sdk/nvidia/inc> -I<src/nvidia/arch/nvalloc/unix/include>
 *       -I<kernel-open/common/inc> -o libjacketreg.so jacket_reg.c   (build.sh does this)
 *
 * SPDX-License-Identifier: MIT
 */
#define _GNU_SOURCE
#include <errno.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/syscall.h>
#include <unistd.h>

#include "nvtypes.h"
#include "nvos.h"
#include "nv_escape.h"
#include "nv-ioctl.h"
#include "nv-ioctl-numbers.h"
#include "class/cl0071.h"

#define MPOL_BIND     2
#define MPOL_MF_STRICT 1
#define MPOL_MF_MOVE   2

/* The kernel's ioctl itself, not the C library's by name: finding that one (dlsym) needs libdl with an older
 * glibc, which small images do not have (busybox), and their programs then would not start at all. */
static int real_ioctl(int fd, unsigned long req, void *arg) { return (int)syscall(SYS_ioctl, fd, req, arg); }
static int window_node = -1, verbose;
static unsigned long moved_bytes, moves, failures;

static unsigned nv_majors[8];
static int n_majors;

static void read_majors(void)
{
    FILE *f = fopen("/proc/devices", "r");
    char line[128];
    unsigned m;
    char name[64];
    if (!f) return;
    while (fgets(line, sizeof line, f) && n_majors < 8)
        if (sscanf(line, "%u %63s", &m, name) == 2 && !strncmp(name, "nvidia", 6)) nv_majors[n_majors++] = m;
    fclose(f);
}

static int is_nvidia_fd(int fd)
{
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISCHR(st.st_mode)) return 0;
    for (int i = 0; i < n_majors; i++) if (major(st.st_rdev) == nv_majors[i]) return 1;
    return 0;
}

static void setup(void)
{
    if (window_node >= 0) return;
    read_majors();
    const char *n = getenv("JACKET_WINDOW_NODE"), *l = getenv("JACKET_REG_LOG");
    window_node = n ? atoi(n) : 1;
    verbose = l ? atoi(l) : 0;
}

static void to_window(uint64_t addr, uint64_t len, const char *how)
{
    if (!addr || !len) return;
    long page = sysconf(_SC_PAGESIZE);
    uint64_t start = addr & ~(uint64_t)(page - 1);
    uint64_t end = (addr + len + page - 1) & ~(uint64_t)(page - 1);
    unsigned long mask = 1UL << window_node;
    long r = syscall(SYS_mbind, (void *)start, end - start, MPOL_BIND, &mask, 64, MPOL_MF_MOVE | MPOL_MF_STRICT);
    if (r == 0) { moves++; moved_bytes += end - start; }
    else failures++;
    if (verbose || r != 0)
        fprintf(stderr, "jacketreg: %s %#llx+%llu -> node %d: %s\n", how, (unsigned long long)addr,
                (unsigned long long)len, window_node, r == 0 ? "ok" : strerror(errno));
}

static void inspect(unsigned nr, void *arg)
{
    if (!arg) return;
    if (verbose > 1) {
        if (nr == NV_ESC_RM_VID_HEAP_CONTROL)
            fprintf(stderr, "jacketreg: ioctl %#x function %u type %u\n", nr, ((NVOS32_PARAMETERS *)arg)->function,
                    ((NVOS32_PARAMETERS *)arg)->data.AllocOsDesc.descriptorType);
        else
            fprintf(stderr, "jacketreg: ioctl %#x\n", nr);
    }
    if (nr == NV_ESC_RM_VID_HEAP_CONTROL) {
        NVOS32_PARAMETERS *p = arg;
        if (p->function == NVOS32_FUNCTION_ALLOC_OS_DESCRIPTOR &&
            p->data.AllocOsDesc.descriptorType == NVOS32_DESCRIPTOR_TYPE_VIRTUAL_ADDRESS)
            to_window((uint64_t)(uintptr_t)NvP64_VALUE(p->data.AllocOsDesc.descriptor),
                      p->data.AllocOsDesc.limit + 1, "os-descriptor");
    } else if (nr == NV_ESC_RM_ALLOC_MEMORY) {
        NVOS02_PARAMETERS *p = arg;
        if (p->hClass == NV01_MEMORY_SYSTEM_OS_DESCRIPTOR)
            to_window((uint64_t)(uintptr_t)NvP64_VALUE(p->pMemory), p->limit + 1, "alloc-memory");
    }
}

/* Whether this process is one of Chromium's children: read at load, before their sandbox starts (see the top). */
static int sandboxed_gpu;
__attribute__((constructor)) static void which_process(void)
{
    char buf[4096];
    FILE *f = fopen("/proc/self/cmdline", "r");
    if (!f) return;
    size_t n = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    for (size_t i = 0; i < n; i += strlen(buf + i) + 1) {
        buf[n] = 0;
        if (!strncmp(buf + i, "--type=", 7)) { sandboxed_gpu = 1; return; }
    }
}

int ioctl(int fd, unsigned long req, ...)
{
    va_list ap;
    va_start(ap, req);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    if (sandboxed_gpu) return real_ioctl(fd, req, arg);
    setup();
    if (!is_nvidia_fd(fd)) return real_ioctl(fd, req, arg);
    /* Bind this thread to the window node for the call; restore its policy after (set/get_mempolicy). */
    int old_mode = 0;
    unsigned long old_mask[16] = { 0 }, mask = 1UL << window_node;
    int saved = syscall(SYS_get_mempolicy, &old_mode, old_mask, 1024, NULL, 0) == 0;
    syscall(SYS_set_mempolicy, MPOL_BIND, &mask, 64);
    if (_IOC_TYPE(req) == NV_IOCTL_MAGIC) {
        unsigned nr = _IOC_NR(req);
        if (nr == NV_ESC_IOCTL_XFER_CMD) {
            nv_ioctl_xfer_t *x = arg;
            if (x) inspect(x->cmd, NvP64_VALUE(x->ptr));
        } else {
            inspect(nr, arg);
        }
    }
    int ret = real_ioctl(fd, req, arg);
    int err = errno;
    if (saved) syscall(SYS_set_mempolicy, old_mode, old_mode ? old_mask : NULL, old_mode ? 1024 : 0);
    errno = err;
    return ret;
}

__attribute__((destructor)) static void report(void)
{
    if (verbose || failures)
        fprintf(stderr, "jacketreg: %lu ranges (%lu KB) moved to node %d, %lu failed\n",
                moves, moved_bytes >> 10, window_node, failures);
}
