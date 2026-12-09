// SPDX-License-Identifier: GPL-2.0
/* jacket_naa: sets SCTLR_EL1.nAA on every CPU, so ordered loads and stores (LDAPR, LDAR, STLR and their kin)
 * that cross a 16-byte boundary do not take an alignment fault. x86 emulators (FEX) use these for every x86
 * memory access; each fault otherwise costs a trap through the program's signal handler. Needs FEAT_LSE2. */
#include <linux/module.h>
#include <linux/cpu.h>
#include <linux/cpuhotplug.h>
#include <asm/sysreg.h>
#include <asm/cpufeature.h>

#define NAA_BIT (1UL << 6)
static enum cpuhp_state state;

static int naa_online(unsigned int cpu) { sysreg_clear_set(sctlr_el1, 0, NAA_BIT); isb(); return 0; }
static int naa_offline(unsigned int cpu) { sysreg_clear_set(sctlr_el1, NAA_BIT, 0); isb(); return 0; }

static int __init naa_init(void)
{
	u64 mmfr2 = read_sysreg_s(SYS_ID_AA64MMFR2_EL1);
	int ret;

	if (((mmfr2 >> 32) & 0xf) == 0) {              /* ID_AA64MMFR2_EL1.AT: unaligned atomics (LSE2) */
		pr_info("jacket_naa: no FEAT_LSE2, nothing set\n");
		return -ENODEV;
	}
	ret = cpuhp_setup_state(CPUHP_AP_ONLINE_DYN, "jacket/naa:online", naa_online, naa_offline);
	if (ret < 0) return ret;
	state = ret;
	pr_info("jacket_naa: SCTLR_EL1.nAA set on all CPUs\n");
	return 0;
}
static void __exit naa_exit(void) { cpuhp_remove_state(state); }
module_init(naa_init);
module_exit(naa_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("Jacket: no alignment faults for ordered loads and stores crossing 16 bytes");
