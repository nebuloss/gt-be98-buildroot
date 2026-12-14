# Watchdog and crash record: design (2026-12-14)

Applies to both boxes that run this OS (GT-BE98 root, RT-BE86U leaf). Status: design, nothing built yet.

## 1. What exists today

- **Hardware watchdog** `bcm7038-wdt` (`/dev/watchdog`). `watchdog.stop_on_reboot=0`, so it keeps
  counting across a reboot.
- **initramfs `/init`** pets it for at most 300 s while the rootfs loads (`ml.wdt_max=600` on the
  command line, read by `/init` as `wdt_max`).
- **`gt-be98-wdtd`** (`/etc/conf.d/gt-be98-watchdog`, `MODE=health`):
  - It pets unconditionally until `PROBATION`=180 s, then only while `gt-be98-health` passes
    (an IPv4 address plus sshd).
  - After `GRACE`=300 s of failed checks it stops petting, and the hardware watchdog resets the
    box into the committed slot.
- **Kernel:** `SOFTLOCKUP_DETECTOR=y` with `softlockup_panic=1`, `oops=panic`, `panic=5`. At boot
  the kernel logs "NMI not fully supported" and "Hard watchdog permanently disabled", so there
  is **no hard-lockup detection**.
- **Boot milestones:** `gt-be98-postcode XX` writes bits [31:24] of the earlycon register
  `0xff802628`, which survive a reset. The last code says how far the previous boot got.
  Only the stock slot reads it today (after a trial).
- **Crash text:** netconsole only, when a target is configured. pstore/ramoops cannot work: the
  loader's DDR init re-keys the DDR scrambler on every reset, so RAM reads back as noise
  (`board/gt-be98-mainline/linux/gt-be98-os.config`, crash-capture section).

## 2. Gaps

1. **A hard lockup is not detected by the kernel.** With interrupts off on one CPU, the
   softlockup detector on that CPU never runs. The box is only reset if the lockup also breaks
   `gt-be98-wdtd` or the health check, and then only after up to 300 s.
2. **A wedged CPU can go unseen.** The petting daemon runs on whichever CPU is still alive.
   One CPU stuck in a kernel loop (preemption off, interrupts on) gets caught by the softlockup
   detector after 20 s. But a CPU spinning with preemption enabled, or a stuck kworker, makes
   no progress while wdtd keeps petting.
3. **D3 (defect, measured on the RT-BE86U leaf, 2026-12-14): no crash record survives a reset.**
   - No pstore or ramoops (see above).
   - The persistent syslog in `/jffs` is not written by this OS.
   - The reset reason (`rd_metadata reset_reason`) is only readable from the stock slot.
   - Two leaf resets that day (18:11 after a module bind hang, and 18:13:50) left nothing behind.
     The second one's cause could only be inferred from timing.
   - For production, the box must keep the last panic or watchdog reason across a reboot.

## 3. Design

### 3a. Hard-lockup detection (kernel)

- `CONFIG_HARDLOCKUP_DETECTOR=y` with the **buddy** detector (`HARDLOCKUP_DETECTOR_BUDDY`).
  Each CPU checks that its neighbour's hrtimer interrupts advance, so it needs no NMI or perf
  counter.
- `CONFIG_BOOTPARAM_HARDLOCKUP_PANIC=y` (or `nmi_watchdog=panic` in the forced command line,
  written by `gen-linux-config.sh`). A detected hard lockup then panics, and `panic=5` resets
  the box.
- Limit: the buddy detector needs at least 2 CPUs (both boxes have 4), and it cannot report a
  lockup of every CPU at once. The hardware watchdog (3b) covers that case.

### 3b. Per-CPU progress in `gt-be98-wdtd`

- Every `CHECK_EVERY` the daemon reads `/proc/stat` and requires each online CPU's total tick
  count (user+nice+system+idle+iowait+irq+softirq) to have advanced.
- A CPU whose counters stay frozen for `CPU_STALL` (proposed 60 s, kept above the 20 s
  softlockup threshold so the kernel reports first) counts as unhealthy, like a failed health
  check. Petting stops after `GRACE`.
- No new shipped parameter: `CPU_STALL` is a constant in the daemon, not a knob.

### 3c. A crash record that survives the reset (D3)

Three parts, cheapest first.

1. **Reason byte, via the existing postcode register** (bits [31:24] of `0xff802628`):
   - Add a kernel panic notifier (in the be98pc earlycon patch, 0500) that writes a reason
     code before the reset: `cc` panic, `cd` softlockup panic, `ce` hardlockup panic, `cf` oops (cb..cf were free; e0..ef are the Runner's rmmod steps). A foreign breadcrumb below 0xc0 is kept against milestones.
   - `gt-be98-wdtd` already writes `fd` before it stops petting (watchdog reset).
   - A hang with no code (the last milestone still `fb`) then reads as "the hardware watchdog
     fired on a box that looked healthy".
2. **Harvest at boot.** Early in boot, before any new milestone overwrites it, `/init` reads
   the previous code and the SoC reset-cause status (the source stock uses for `reset_reason`;
   to be located by reading the vendor `rd_metadata` code). It appends one line to
   `/jffs/mainline-os/resets.log`: time, previous build id, last code, reset cause. The log is
   bounded to 64 lines, and `gt-be98-health` shows its last line.
3. **Last panic text:**
   - `CONFIG_MTD_OOPS` (mtdoops) on a small dedicated NAND area, or pstore/blk on a UBI
     volume, written by the panic path with `panic_write`.
   - It needs a free 1–2 erase-block area that the flash layout does not use. To be
     confirmed against `FLASHING.md` before it ships. Until then, netconsole stays the text
     channel.

## 4. Tests

- **3a:** a test module (`test_lockup`, `CONFIG_TEST_LOCKUP=m`, bench builds only) with
  `disable_irq=1 time_secs=30`. Expect "Watchdog detected hard LOCKUP", a panic, a reset, and
  `ea` in `resets.log` after the boot.
- **3b:** the daemon's check is a function over two `/proc/stat` snapshots. A selftest feeds
  fake snapshots: all advancing passes; one CPU frozen for longer than `CPU_STALL` fails.
  On the box, `test_lockup` with `disable_preempt=0`, a busy-loop kthread, and
  `time_secs>CPU_STALL`.
- **3c:**
  - `echo c > /proc/sysrq-trigger` gives `cf` in `resets.log` (and the mtdoops text, once 3c.3
    exists).
  - Stopping wdtd with `kill -STOP` gives a hardware reset with the last code `fb` or `fd`
    and a reset cause of "watchdog".
  - A plain `reboot` logs "reboot" as the cause.

## 5. Open points

- Where stock reads `reset_reason`: the register is not yet identified.
- A free NAND area for mtdoops/pstore-blk.
- Whether the buddy detector's 10 s default (`watchdog_thresh`) suits both boxes, given the
  RT-BE86U Kauai PHY load that holds rtnl for about 50 s (open-ethernet
  `docs/rtbe86u-qxgmii.md`, defect D2). That load does not disable interrupts, so it should
  not trigger the detector. Confirm it once on the box.
