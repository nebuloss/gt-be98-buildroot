// SPDX-License-Identifier: GPL-2.0
/*
 * devmem - read/write physical memory through /dev/mem (BusyBox-compatible
 * syntax), with one GT-BE98 guard.
 *
 *   devmem ADDRESS [WIDTH [VALUE]]      WIDTH: 8, 16, 32 (default) or 64
 *   devmem --boot-once
 *
 * Guard: 0xff802628 is the boot-state register (devmem_guard.h). A write to
 * that word (or any write that overlaps it) that would change bits [23:0]
 * is refused: only the post-code byte [31:24] may be written. The single
 * exception (owner, 2026-12-10) is --boot-once: it sets the boot reason
 * [7:0] to the one-shot request 0x01, keeps every other bit, and takes no
 * address or value. The next reset then boots the non-committed slot once
 * (use gt-be98-boot-other-slot, which checks we run from the committed one).
 * --force does not exist on purpose.
 */
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include "devmem_guard.h"

static void usage(void)
{
	fprintf(stderr, "usage: devmem ADDRESS [WIDTH [VALUE]]\n"
		"       devmem --boot-once\n"
		"  WIDTH: 8, 16, 32 (default) or 64 bits\n");
	exit(2);
}

static int parse_u64(const char *s, uint64_t *v)
{
	char *end;

	errno = 0;
	*v = strtoull(s, &end, 0);
	return errno || *end || end == s ? -1 : 0;
}

/* --boot-once: the one write of bits [23:0] this tool makes */
static int boot_once(void)
{
	long pg = sysconf(_SC_PAGESIZE);
	off_t base = (off_t)(BOOTSTATE_REG & ~((uint64_t)pg - 1));
	size_t off = BOOTSTATE_REG - (uint64_t)base;
	volatile uint32_t *r;
	uint32_t cur, next, after;
	void *map;
	int fd;

	fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (fd < 0) {
		perror("devmem: /dev/mem");
		return 1;
	}
	map = mmap(NULL, off + 4, PROT_READ | PROT_WRITE, MAP_SHARED, fd, base);
	if (map == MAP_FAILED) {
		perror("devmem: mmap");
		return 1;
	}
	r = (volatile uint32_t *)((volatile uint8_t *)map + off);
	cur = *r;
	next = bootstate_once_value(cur);
	*r = next;
	after = *r;
	munmap(map, off + 4);
	close(fd);
	printf("0x%08X -> 0x%08X\n", cur, after);
	if ((after & BOOTSTATE_REASON) != BOOTSTATE_ONCE) {
		fprintf(stderr, "devmem: --boot-once did not read back\n");
		return 1;
	}
	return 0;
}

int main(int argc, char **argv)
{
	uint64_t addr, val = 0, width = 32;
	long pg = sysconf(_SC_PAGESIZE);
	unsigned int bytes;
	int fd, wr = 0;
	void *map;
	volatile uint8_t *p;
	off_t base;
	size_t off;

	if (argc == 2 && !strcmp(argv[1], "--boot-once"))
		return boot_once();
	if (argc < 2 || argc > 4 || parse_u64(argv[1], &addr))
		usage();
	if (argc >= 3 && parse_u64(argv[2], &width))
		usage();
	if (width != 8 && width != 16 && width != 32 && width != 64)
		usage();
	bytes = width / 8;
	if (addr % bytes) {
		fprintf(stderr, "devmem: 0x%" PRIx64 " not aligned to %u bytes\n",
			addr, bytes);
		return 1;
	}
	if (argc == 4) {
		if (parse_u64(argv[3], &val))
			usage();
		wr = 1;
	}

	fd = open("/dev/mem", (wr ? O_RDWR : O_RDONLY) | O_SYNC);
	if (fd < 0) {
		perror("devmem: /dev/mem");
		return 1;
	}
	base = (off_t)(addr & ~((uint64_t)pg - 1));
	off = addr - (uint64_t)base;
	map = mmap(NULL, off + bytes, wr ? PROT_READ | PROT_WRITE : PROT_READ,
		   MAP_SHARED, fd, base);
	if (map == MAP_FAILED) {
		perror("devmem: mmap");
		return 1;
	}
	p = (volatile uint8_t *)map + off;

	if (wr) {
		uint32_t cur = 0;
		int g;

		if (addr == BOOTSTATE_REG && width == 32)
			cur = *(volatile uint32_t *)p;
		g = bootstate_write_ok(addr, (unsigned int)width, cur, val);
		if (g == -1) {
			fprintf(stderr, "devmem: refused: 0x%llx may only be written "
				"as one 32-bit word\n", BOOTSTATE_REG);
			return 1;
		}
		if (g) {
			fprintf(stderr, "devmem: refused: 0x%llx bits [23:0] must not "
				"change (now 0x%08x, asked 0x%08x); only the post-code "
				"byte [31:24] may be written (the one-shot request: "
				"--boot-once)\n", BOOTSTATE_REG, cur, (uint32_t)val);
			return 1;
		}
	}

	if (wr) {
		switch (width) {
		case 8:  *(volatile uint8_t *)p = (uint8_t)val; break;
		case 16: *(volatile uint16_t *)p = (uint16_t)val; break;
		case 32: *(volatile uint32_t *)p = (uint32_t)val; break;
		case 64: *(volatile uint64_t *)p = val; break;
		}
	} else {
		switch (width) {
		case 8:  val = *(volatile uint8_t *)p; break;
		case 16: val = *(volatile uint16_t *)p; break;
		case 32: val = *(volatile uint32_t *)p; break;
		case 64: val = *(volatile uint64_t *)p; break;
		}
		printf("0x%0*" PRIX64 "\n", (int)(bytes * 2), val);
	}
	munmap(map, off + bytes);
	close(fd);
	return 0;
}
