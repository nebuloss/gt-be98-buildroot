# SPDX-License-Identifier: GPL-2.0
CFLAGS ?= -O2
CFLAGS += -Wall -Wextra
all: devmem nandtool buttons
devmem: devmem.c devmem_guard.h
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<
clean:
	rm -f devmem nandtool buttons
.PHONY: all clean
nandtool: nandtool.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<
buttons: buttons.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<
