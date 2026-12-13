// SPDX-License-Identifier: MIT
/* jacket-tsomem: memcpy, memmove and memset with integer registers only, for programs running in Apple silicon's
 * hardware TSO mode (jacket_tso). In that mode this CPU stores vector registers (str q, stp q: what glibc's copies
 * use) about 14x slower; integer stores barely change. Built with -mgeneral-regs-only and loaded with LD_PRELOAD. */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

typedef uint64_t __attribute__((may_alias, aligned(1))) u64u;
typedef uint32_t __attribute__((may_alias, aligned(1))) u32u;
typedef uint16_t __attribute__((may_alias, aligned(1))) u16u;

static inline void fwd(unsigned char *d, const unsigned char *s, size_t n)
{
	while (n >= 64) {
		uint64_t a = *(const u64u *)s, b = *(const u64u *)(s + 8), c = *(const u64u *)(s + 16),
			 e = *(const u64u *)(s + 24), f = *(const u64u *)(s + 32), g = *(const u64u *)(s + 40),
			 h = *(const u64u *)(s + 48), k = *(const u64u *)(s + 56);
		*(u64u *)d = a; *(u64u *)(d + 8) = b; *(u64u *)(d + 16) = c; *(u64u *)(d + 24) = e;
		*(u64u *)(d + 32) = f; *(u64u *)(d + 40) = g; *(u64u *)(d + 48) = h; *(u64u *)(d + 56) = k;
		d += 64; s += 64; n -= 64;
	}
	while (n >= 8) { *(u64u *)d = *(const u64u *)s; d += 8; s += 8; n -= 8; }
	if (n >= 4) { *(u32u *)d = *(const u32u *)s; d += 4; s += 4; n -= 4; }
	if (n >= 2) { *(u16u *)d = *(const u16u *)s; d += 2; s += 2; n -= 2; }
	if (n) *d = *s;
}

static inline void bwd(unsigned char *d, const unsigned char *s, size_t n)
{
	d += n; s += n;
	while (n >= 64) {
		d -= 64; s -= 64; n -= 64;
		uint64_t a = *(const u64u *)s, b = *(const u64u *)(s + 8), c = *(const u64u *)(s + 16),
			 e = *(const u64u *)(s + 24), f = *(const u64u *)(s + 32), g = *(const u64u *)(s + 40),
			 h = *(const u64u *)(s + 48), k = *(const u64u *)(s + 56);
		*(u64u *)d = a; *(u64u *)(d + 8) = b; *(u64u *)(d + 16) = c; *(u64u *)(d + 24) = e;
		*(u64u *)(d + 32) = f; *(u64u *)(d + 40) = g; *(u64u *)(d + 48) = h; *(u64u *)(d + 56) = k;
	}
	while (n >= 8) { d -= 8; s -= 8; n -= 8; *(u64u *)d = *(const u64u *)s; }
	while (n) { d--; s--; n--; *d = *s; }
}

void *memcpy(void *restrict d, const void *restrict s, size_t n) { fwd(d, s, n); return d; }
void *mempcpy(void *restrict d, const void *restrict s, size_t n) { fwd(d, s, n); return (char *)d + n; }

void *memmove(void *d, const void *s, size_t n)
{
	if ((uintptr_t)d - (uintptr_t)s >= n) fwd(d, s, n);   /* no overlap, or d before s */
	else bwd(d, s, n);
	return d;
}

void *memset(void *d, int c, size_t n)
{
	unsigned char *p = d;
	uint64_t v = (unsigned char)c * 0x0101010101010101ULL;
	while (n >= 64) {
		*(u64u *)p = v; *(u64u *)(p + 8) = v; *(u64u *)(p + 16) = v; *(u64u *)(p + 24) = v;
		*(u64u *)(p + 32) = v; *(u64u *)(p + 40) = v; *(u64u *)(p + 48) = v; *(u64u *)(p + 56) = v;
		p += 64; n -= 64;
	}
	while (n >= 8) { *(u64u *)p = v; p += 8; n -= 8; }
	while (n) { *p++ = (unsigned char)c; n--; }
	return d;
}

void *__memcpy_chk(void *d, const void *s, size_t n, size_t dn) { (void)dn; fwd(d, s, n); return d; }
void *__memmove_chk(void *d, const void *s, size_t n, size_t dn) { (void)dn; return memmove(d, s, n); }
void *__memset_chk(void *d, int c, size_t n, size_t dn) { (void)dn; return memset(d, c, n); }
