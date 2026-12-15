// jacket-gpustat: the card's live numbers for Jacket's GPU pane, from NVIDIA's management library (libnvidia-ml),
// kept open. The pane started nvidia-smi every few seconds: each start opens the driver anew, about a fifth of a
// second of CPU, and the driver's own lock is taken while a program uses the card (2026-12-10: 339 starts in 10
// minutes). Here a query is a few calls on an open handle.
//
// Writes /run/jacket-gpu/stats once a second while someone reads it (read in the last 10 s; otherwise it only looks
// at the file's times once a second, and after 30 s it starts itself again without the library, which it loads
// again at the next read: that read gets the last numbers, the one after fresh ones), in nvidia-smi's CSV form: one line "name, memory.used, memory.total, utilization.gpu, temperature.gpu,
// power.draw, fan.speed, pstate" (MiB, %, C, W; [N/A] where the card has no value), "---", then one line per program
// using the card: "path, MiB".
//
// The library's interface is declared here from NVIDIA's public NVML documentation; the library is loaded at run time.
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

typedef void *nvmlDevice_t;
typedef struct { unsigned long long total, free, used; } nvmlMemory_t;
// The _v2 form, as nvidia-smi shows it: used without the driver's reserved memory.
typedef struct { unsigned int version; unsigned long long total, reserved, free, used; } nvmlMemory_v2_t;
typedef struct { unsigned int gpu, memory; } nvmlUtilization_t;
typedef struct { unsigned int pid; unsigned long long usedGpuMemory; unsigned int gpuInstanceId, computeInstanceId; } nvmlProcessInfo_t;

static int (*Init)(void);
static int (*HandleByIndex)(unsigned int, nvmlDevice_t *);
static int (*Name)(nvmlDevice_t, char *, unsigned int);
static int (*MemoryInfo)(nvmlDevice_t, nvmlMemory_t *);
static int (*MemoryInfo2)(nvmlDevice_t, nvmlMemory_v2_t *);
static int (*Utilization)(nvmlDevice_t, nvmlUtilization_t *);
static int (*Temperature)(nvmlDevice_t, int, unsigned int *);
static int (*Power)(nvmlDevice_t, unsigned int *);
static int (*Fan)(nvmlDevice_t, unsigned int *);
static int (*PState)(nvmlDevice_t, int *);
static int (*Processes)(nvmlDevice_t, unsigned int *, nvmlProcessInfo_t *);

#define DIR "/run/jacket-gpu"
#define OUT DIR "/stats"

static int load(void) {
    void *h = dlopen("libnvidia-ml.so.1", RTLD_NOW);
    if (!h) return -1;
    Init = dlsym(h, "nvmlInit_v2");
    HandleByIndex = dlsym(h, "nvmlDeviceGetHandleByIndex_v2");
    Name = dlsym(h, "nvmlDeviceGetName");
    MemoryInfo = dlsym(h, "nvmlDeviceGetMemoryInfo");
    MemoryInfo2 = dlsym(h, "nvmlDeviceGetMemoryInfo_v2");
    Utilization = dlsym(h, "nvmlDeviceGetUtilizationRates");
    Temperature = dlsym(h, "nvmlDeviceGetTemperature");
    Power = dlsym(h, "nvmlDeviceGetPowerUsage");
    Fan = dlsym(h, "nvmlDeviceGetFanSpeed");
    PState = dlsym(h, "nvmlDeviceGetPerformanceState");
    Processes = dlsym(h, "nvmlDeviceGetComputeRunningProcesses_v3");
    if (!Processes) Processes = dlsym(h, "nvmlDeviceGetComputeRunningProcesses_v2");
    if (!Init || !HandleByIndex || !Name || !MemoryInfo || !Utilization) return -1;
    return Init() == 0 ? 0 : -1;
}

// The path the program was started as (nvidia-smi's process_name).
static void program(unsigned int pid, char *out, size_t n) {
    char p[64];
    snprintf(p, sizeof p, "/proc/%u/cmdline", pid);
    FILE *f = fopen(p, "r");
    out[0] = 0;
    if (f) {
        size_t r = fread(out, 1, n - 1, f);
        out[r] = 0;
        fclose(f);
    }
    if (!out[0]) snprintf(out, n, "%u", pid);
    for (char *c = out; *c; c++) if (*c == ',' || *c == '\n') *c = ' ';
}

static void write_stats(nvmlDevice_t d) {
    char buf[8192], name[96] = "", v[6][24];
    unsigned int u, n = 64;
    int s;
    nvmlMemory_t m;
    nvmlUtilization_t ut;
    static nvmlProcessInfo_t procs[64];
    for (int i = 0; i < 6; i++) strcpy(v[i], "[N/A]");
    Name(d, name, sizeof name);
    nvmlMemory_v2_t m2 = {.version = (unsigned int)sizeof(nvmlMemory_v2_t) | (2u << 24)};
    if (MemoryInfo2 && MemoryInfo2(d, &m2) == 0) {
        snprintf(v[0], 24, "%llu", m2.used >> 20);
        snprintf(v[1], 24, "%llu", m2.total >> 20);
    } else if (MemoryInfo(d, &m) == 0) {
        snprintf(v[0], 24, "%llu", m.used >> 20);
        snprintf(v[1], 24, "%llu", m.total >> 20);
    }
    if (Utilization(d, &ut) == 0) snprintf(v[2], 24, "%u", ut.gpu);
    if (Temperature && Temperature(d, 0, &u) == 0) snprintf(v[3], 24, "%u", u);
    if (Power && Power(d, &u) == 0) snprintf(v[4], 24, "%.2f", u / 1000.0);
    if (Fan && Fan(d, &u) == 0) snprintf(v[5], 24, "%u", u);
    char ps[16] = "[N/A]";
    if (PState && PState(d, &s) == 0 && s >= 0 && s < 16) snprintf(ps, sizeof ps, "P%d", s);
    int len = snprintf(buf, sizeof buf, "%s, %s, %s, %s, %s, %s, %s, %s\n---\n", name, v[0], v[1], v[2], v[3], v[4], v[5], ps);
    if (Processes && Processes(d, &n, procs) == 0) {
        for (unsigned int i = 0; i < n && len < (int)sizeof buf - 600; i++) {
            char prog[512];
            program(procs[i].pid, prog, sizeof prog);
            len += snprintf(buf + len, sizeof buf - len, "%s, %llu\n", prog, procs[i].usedGpuMemory >> 20);
        }
    }
    FILE *f = fopen(OUT ".tmp", "w");
    if (!f) return;
    fwrite(buf, 1, len, f);
    fclose(f);
    rename(OUT ".tmp", OUT);
}

// Someone read it in the last 10 s: a read since the last write moves its access time past the write (relatime).
static time_t last_read;
static int read_since_write(void);
static int wanted(void) {
    struct stat st;
    if (stat(OUT, &st) != 0) return 1;
    if (read_since_write()) last_read = time(NULL);
    return time(NULL) - last_read < 10;
}

// Read since the last write: a read moves its access time past the write (the file system's relatime).
static int read_since_write(void) {
    struct stat st;
    if (stat(OUT, &st) != 0) return 0;
    return st.st_atim.tv_sec > st.st_mtim.tv_sec ||
           (st.st_atim.tv_sec == st.st_mtim.tv_sec && st.st_atim.tv_nsec > st.st_mtim.tv_nsec);
}

int main(int argc, char **argv) {
    nvmlDevice_t d;
    char self[512];
    ssize_t n = readlink("/proc/self/exe", self, sizeof self - 1);   // by its own name, not "exe"
    if (n <= 0) return 1;
    self[n] = 0;
    mkdir(DIR, 0755);
    // Started again after no one read for a while: wait for a read before loading the library (about 20 MB).
    if (argc > 1 && strcmp(argv[1], "idle") == 0)
        while (!read_since_write()) sleep(1);
    // Not before Jacket's GPU service has loaded the driver: NVIDIA's library, run as root, loads nvidia.ko itself when
    // it is not loaded yet, without Jacket's options (jacket_window_node), and the card then fails to start
    // ("DMA addr ... overflow", 2026-12-15).
    while (access("/proc/driver/nvidia/gpus", F_OK) != 0) sleep(2);
    while (load() != 0 || HandleByIndex(0, &d) != 0) {
        unlink(OUT);   // no numbers: the pane falls back to nvidia-smi
        sleep(5);
    }
    last_read = time(NULL);   // fresh numbers at once, not a file left from before
    for (;;) {
        if (wanted()) write_stats(d);
        else if (time(NULL) - last_read > 30) execl(self, self, "idle", (char *)NULL);   // memory back
        sleep(1);
    }
}
