// SPDX-License-Identifier: GPL-2.0
/* jacket_idlepoll: an idle state that polls for a short while before halting the CPU (WFI).
 * In Jacket's GPU machine a halted virtual CPU is slow to come back: Hypervisor.framework wakes it on a host
 * thread, and wake-ups milliseconds late were common. A thread woken soon after its CPU went idle now finds the
 * CPU still running. One state only, so the governor always picks it.
 *
 * The poll adapts per CPU, as Linux's haltpoll does: a CPU that halted and was woken within max_us polls longer
 * next time (start_us, then doubling up to max_us); one that slept longer polls half as long (under start_us: not
 * at all). Busy CPUs poll, idle ones halt at once and cost the Mac nothing. Both values can be changed at run time
 * (/sys/module/jacket_idlepoll/parameters/; max_us 0: never poll). */
#include <linux/module.h>
#include <linux/cpuidle.h>
#include <linux/percpu.h>
#include <linux/sched.h>
#include <linux/sched/clock.h>
#include <asm/barrier.h>

static unsigned int max_us = 200;
module_param(max_us, uint, 0644);
MODULE_PARM_DESC(max_us, "Longest poll before halting, in microseconds (0: never poll)");
static unsigned int start_us = 50;
module_param(start_us, uint, 0644);
MODULE_PARM_DESC(start_us, "First poll when a CPU starts polling, in microseconds");

static DEFINE_PER_CPU(u64, poll_ns);

static int __cpuidle jk_enter(struct cpuidle_device *dev, struct cpuidle_driver *drv, int index)
{
	u64 *cur = this_cpu_ptr(&poll_ns);
	u64 max = (u64)READ_ONCE(max_us) * NSEC_PER_USEC, grow = (u64)READ_ONCE(start_us) * NSEC_PER_USEC;
	u64 start = local_clock(), slept;

	if (*cur > max)
		*cur = max;
	if (*cur) {
		raw_local_irq_enable();
		while (!need_resched() && local_clock() - start < *cur)
			cpu_relax();
		raw_local_irq_disable();
		if (need_resched())
			return index;             /* caught while polling: keep the poll as it is */
	}
	dsb(sy);
	wfi();
	slept = local_clock() - start;
	if (slept <= max) {                       /* woken soon after halting: poll longer next time */
		*cur = *cur ? min(*cur * 2, max) : min(grow, max);
	} else {                                  /* slept long: poll less */
		*cur /= 2;
		if (*cur < grow)
			*cur = 0;
	}
	return index;
}

static struct cpuidle_driver jk_driver = {
	.name = "jacket_idlepoll",
	.owner = THIS_MODULE,
	.states = {
		{
			.enter = jk_enter,
			.exit_latency = 1,
			.target_residency = 1,
			.name = "POLL-WFI",
			.desc = "poll (adaptive), then WFI",
		},
	},
	.state_count = 1,
};

static int __init jk_init(void)
{
	return cpuidle_register(&jk_driver, NULL);
}

static void __exit jk_exit(void)
{
	cpuidle_unregister(&jk_driver);
}

module_init(jk_init);
module_exit(jk_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Jacket: poll briefly (adaptive) before halting an idle CPU");
