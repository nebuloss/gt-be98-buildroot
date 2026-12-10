// SPDX-License-Identifier: GPL-2.0
/* host test of devmem_guard.h (run by devmem-guard-test.sh) */
#include <stdio.h>
#include "../src/devmem_guard.h"

static int fails, passes;
#define CHECK(c, ...) do { if (c) passes++; else { fails++; printf("FAIL " __VA_ARGS__); printf("\n"); } } while (0)

int main(void)
{
	const uint64_t R = BOOTSTATE_REG;
	const uint32_t curs[] = { 0xfbe30100, 0xece30034, 0x00000000, 0xffffffff, 0x12345601, 0xfe0000fe };
	unsigned int i, b, w;
	uint64_t a;

	/* writes away from the register: allowed at every width */
	for (w = 8; w <= 64; w *= 2) {
		CHECK(bootstate_write_ok(0x1000, w, 0, 0x5a) == 0, "far write w%u", w);
		CHECK(bootstate_write_ok(R + 4, w, 0, 0x5a) == 0, "write after the register w%u", w);
		CHECK(bootstate_write_ok(R - w / 8, w, 0, 0x5a) == 0, "write just before the register w%u", w);
	}
	/* any write overlapping it other than one 32-bit word at R: refused */
	for (a = R - 7; a < R + 4; a++)
		for (w = 8; w <= 64; w *= 2) {
			/* unaligned too: the guard must not rely on the caller's alignment check */
			if (a + w / 8 <= R || a >= R + 4)
				continue;
			if (a == R && w == 32)
				continue;
			CHECK(bootstate_write_ok(a, w, 0xfbe30100, 0) == -1, "overlap 0x%llx w%u",
			      (unsigned long long)a, w);
		}
	for (i = 0; i < sizeof(curs) / sizeof(curs[0]); i++) {
		uint32_t c = curs[i], n = bootstate_once_value(c);

		/* the post-code byte: every value allowed */
		for (b = 0; b < 256; b++)
			CHECK(bootstate_write_ok(R, 32, c, (c & 0x00ffffff) | (b << 24)) == 0,
			      "post-code 0x%02x over 0x%08x", b, c);
		/* any one bit of [23:0] flipped: refused */
		for (b = 0; b < 24; b++)
			CHECK(bootstate_write_ok(R, 32, c, c ^ (1u << b)) == -2, "bit %u over 0x%08x", b, c);
		/* the one-shot value: reason 0x01, nothing else changed */
		CHECK((n & 0xff) == 0x01, "once low byte 0x%08x -> 0x%08x", c, n);
		CHECK(((n ^ c) & 0xffffff00) == 0, "once kept the rest 0x%08x -> 0x%08x", c, n);
		/* and a plain write can never set it */
		if ((c & 0xff) != 0x01)
			CHECK(bootstate_write_ok(R, 32, c, n) == -2, "plain write of the one-shot over 0x%08x", c);
	}
	printf("devmem guard test: %d passed, %d failed\n", passes, fails);
	return fails != 0;
}
