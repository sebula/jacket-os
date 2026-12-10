// SPDX-License-Identifier: GPL-2.0
/* jacket_tso: x86's memory ordering (TSO) in hardware, per program, for x86 emulators (FEX) on Apple silicon.
 *
 * Apple's CPUs have a TSO mode, ACTLR_EL1.EnTSO (bit 1). Under macOS's Hypervisor.framework a guest's kernel may set
 * it itself. A program asks for it with the prctl Asahi Linux and Apple's guest patches use, which FEX already calls:
 *   prctl(PR_SET_MEM_MODEL, PR_SET_MEM_MODEL_TSO or _DEFAULT), prctl(PR_GET_MEM_MODEL)
 * The kernel this runs on lacks that prctl, so this module answers it (a kprobe on the prctl system call) and keeps
 * a set of the address spaces (mm) that asked. At every task switch the CPU's bit follows the next task's address
 * space, so all threads of such a program run with TSO and everything else (the kernel, native programs, drivers)
 * keeps Arm's weaker, faster ordering. An address space leaves the set when it is torn down (exit_mmap).
 * FEX then leaves out its software ordering (barriers and ordered loads and stores for every memory access). */
#include <linux/module.h>
#include <linux/kprobes.h>
#include <linux/tracepoint.h>
#include <linux/sched.h>
#include <linux/xarray.h>
#include <linux/percpu.h>
#include <linux/cpuhotplug.h>
#include <linux/string.h>
#include <asm/ptrace.h>

#define PR_GET_MEM_MODEL 0x6d4d444c
#define PR_SET_MEM_MODEL 0x4d4d444c
#define PR_SET_MEM_MODEL_DEFAULT 0
#define PR_SET_MEM_MODEL_TSO 1
#define ENTSO (1UL << 1)

static DEFINE_XARRAY(tso_mms);                     /* address spaces that asked for TSO */
static DEFINE_PER_CPU(bool, cpu_tso);              /* what this CPU's bit is now */
static enum cpuhp_state hp_state;
static struct tracepoint *tp_switch;

static inline u64 actlr_read(void) { u64 v; asm volatile("mrs %0, s3_0_c1_c0_1" : "=r"(v)); return v; }
static inline void actlr_write(u64 v) { asm volatile("msr s3_0_c1_c0_1, %0" :: "r"(v)); }

static inline void apply(bool want)
{
	if (this_cpu_read(cpu_tso) == want)
		return;
	actlr_write(want ? (actlr_read() | ENTSO) : (actlr_read() & ~ENTSO));
	isb();
	this_cpu_write(cpu_tso, want);
}

static inline bool mm_tso(struct mm_struct *mm)
{
	return mm && xa_load(&tso_mms, (unsigned long)mm);
}

static void on_switch(void *data, bool preempt, struct task_struct *prev, struct task_struct *next,
		      unsigned int prev_state)
{
	apply(mm_tso(next->mm));
}

/* prctl: answered here for the two memory-model options; everything else goes on to the kernel's prctl. */
static int on_prctl(struct kprobe *p, struct pt_regs *regs)
{
	struct pt_regs *user = (struct pt_regs *)regs->regs[0];
	unsigned long option = user->regs[0], arg = user->regs[1];
	struct mm_struct *mm = current->mm;
	long ret;

	if (option == PR_GET_MEM_MODEL) {
		ret = mm_tso(mm) ? PR_SET_MEM_MODEL_TSO : PR_SET_MEM_MODEL_DEFAULT;
	} else if (option == PR_SET_MEM_MODEL && mm) {
		if (arg == PR_SET_MEM_MODEL_TSO)
			ret = xa_err(xa_store(&tso_mms, (unsigned long)mm, xa_mk_value(1), GFP_ATOMIC));
		else if (arg == PR_SET_MEM_MODEL_DEFAULT)
			ret = (xa_erase(&tso_mms, (unsigned long)mm), 0);
		else
			ret = -EINVAL;
		if (!ret)
			apply(arg == PR_SET_MEM_MODEL_TSO);
		pr_info_ratelimited("jacket_tso: %s (%d) %s\n", current->comm, task_tgid_nr(current),
				    arg == PR_SET_MEM_MODEL_TSO ? "TSO" : "default ordering");
	} else {
		return 0;
	}
	/* Return from the system call's entry with that value, without running it. */
	regs->regs[0] = ret;
	instruction_pointer_set(regs, procedure_link_pointer(regs));
	return 1;
}

static int on_exit_mmap(struct kprobe *p, struct pt_regs *regs)
{
	xa_erase(&tso_mms, regs->regs[0]);
	return 0;
}

static struct kprobe kp_prctl = { .symbol_name = "__arm64_sys_prctl", .pre_handler = on_prctl };
static struct kprobe kp_exit_mmap = { .symbol_name = "exit_mmap", .pre_handler = on_exit_mmap };

static void find_switch(struct tracepoint *tp, void *priv)
{
	if (!strcmp(tp->name, "sched_switch"))
		tp_switch = tp;
}

static int tso_cpu_online(unsigned int cpu)
{
	actlr_write(actlr_read() & ~ENTSO);
	isb();
	this_cpu_write(cpu_tso, false);
	return 0;
}

static void cpu_off(void *unused) { tso_cpu_online(smp_processor_id()); }

static int __init tso_init(void)
{
	int ret;

	for_each_kernel_tracepoint(find_switch, NULL);
	if (!tp_switch)
		return -ENOENT;
	ret = cpuhp_setup_state(CPUHP_AP_ONLINE_DYN, "jacket/tso:online", tso_cpu_online, NULL);
	if (ret < 0)
		return ret;
	hp_state = ret;
	ret = tracepoint_probe_register(tp_switch, on_switch, NULL);
	if (ret)
		goto out_hp;
	ret = register_kprobe(&kp_exit_mmap);
	if (ret)
		goto out_tp;
	ret = register_kprobe(&kp_prctl);
	if (ret)
		goto out_exit;
	pr_info("jacket_tso: PR_SET_MEM_MODEL answered; TSO per program\n");
	return 0;
out_exit:
	unregister_kprobe(&kp_exit_mmap);
out_tp:
	tracepoint_probe_unregister(tp_switch, on_switch, NULL);
	tracepoint_synchronize_unregister();
out_hp:
	cpuhp_remove_state(hp_state);
	return ret;
}

static void __exit tso_exit(void)
{
	unregister_kprobe(&kp_prctl);
	unregister_kprobe(&kp_exit_mmap);
	tracepoint_probe_unregister(tp_switch, on_switch, NULL);
	tracepoint_synchronize_unregister();
	cpuhp_remove_state(hp_state);
	on_each_cpu(cpu_off, NULL, 1);
	xa_destroy(&tso_mms);
}

module_init(tso_init);
module_exit(tso_exit);
MODULE_DESCRIPTION("TSO (x86 memory ordering) per program on Apple silicon, through PR_SET_MEM_MODEL");
MODULE_LICENSE("GPL");
