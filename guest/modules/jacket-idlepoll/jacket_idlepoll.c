// SPDX-License-Identifier: GPL-2.0
/* jacket_idlepoll: an idle state that polls for a short while (poll_us) before halting the CPU (WFI).
 * In Jacket's GPU machine a halted virtual CPU is slow to come back: Hypervisor.framework wakes it on a host
 * thread, and wake-ups milliseconds late were common. A thread woken soon after its CPU went idle now finds the
 * CPU still running. One state only, so the governor always picks it; poll_us can be changed at run time
 * (/sys/module/jacket_idlepoll/parameters/poll_us, 0: halt at once). */
#include <linux/module.h>
#include <linux/cpuidle.h>
#include <linux/sched.h>
#include <linux/sched/clock.h>
#include <asm/barrier.h>

static unsigned int poll_us = 100;
module_param(poll_us, uint, 0644);
MODULE_PARM_DESC(poll_us, "Microseconds to poll before halting (0: halt at once)");

static int __cpuidle jk_enter(struct cpuidle_device *dev, struct cpuidle_driver *drv, int index)
{
	u64 limit = (u64)READ_ONCE(poll_us) * NSEC_PER_USEC;

	if (limit) {
		u64 start = local_clock();

		raw_local_irq_enable();
		while (!need_resched() && local_clock() - start < limit)
			cpu_relax();
		raw_local_irq_disable();
		if (need_resched())
			return index;
	}
	dsb(sy);
	wfi();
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
			.desc = "poll, then WFI",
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
MODULE_DESCRIPTION("Jacket: poll briefly before halting an idle CPU");
