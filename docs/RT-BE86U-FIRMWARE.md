# RT-BE86U firmware and blobs, compared with the GT-BE98

Status: 2026-12-07, written before the hardware arrived. Static analysis of
official ASUS images and of the public GPL tree only; nothing here ran on an
RT-BE86U. Each finding is marked **confirmed** (read in the bytes or the
source) or **inferred** (follows from what was read, not measured). The board
support itself (board table, dts, defconfig, day-1 runbook) is the board
lane's: `docs/RT-BE86U-DAY1.md` on `br-rtbe86u-2026-12-07`. This document
covers only what the box loads.

## Inputs

All downloaded on the build host from their original sources. The ASUS zips
are checked against the sha256 that ASUS publishes in its support API
(`GetPDBIOS?model=...`).

| tag | what | origin | sha256 |
|---|---|---|---|
| B44 | RT-BE86U 3.0.0.6.102_39444 (2026-11-17) | ASUS CDN | zip `94bf2d0c...a23cd6` = published |
| B62 | RT-BE86U 3.0.0.6.102_39262 (2026-05-05) | ASUS CDN | zip `6873ebbb...0af48f` = published |
| G74 | GT-BE98 3.0.0.6.102_39274 (2026-05-18) | ASUS CDN (build host inputs) | zip `511873f9...a9aa84` = published |
| G48 | GT-BE98 3.0.0.6.102_39448 (2026-10-20) | ASUS CDN | zip `17148858...7091d8` = published |
| P | our pinned 6726b0 `rtecdc.bin` (GT-BE98 build) | gnuton/asuswrt-merlin.ng `ad42d5e8`, `.../dongle/sysdeps/GT-BE98/6726b0/` | `ad6f9433...c8a687` |
| GR | the RT-BE86U's 6726b0 build + its `rtecdc.map` | same tree, `.../dongle/sysdeps/RT-BE86U/6726b0/` | bin `f3a49c0d...df035e`, map `d2df96e5...6c0f61` (git blob shas match GitHub's) |

B62 and G48 are controls: they pair each product with the other product's
image of the same SDK generation, so "differs because of the board" can be
told apart from "differs because of the date". The 12-01 prep named 39437,
which ASUS lists without a sha256; 39444 replaces it.

Working files on the build host: `~/orch/lanes/be86u-fw/` (unpacked images,
the scripts used below). Verified copies of the new files:
`~/be98/inputs/fw-rtbe86u/{phy,wlan/dhd-rt-be86u}`, sums in
`~/be98/inputs/fw-rtbe86u/fw-lane.sha256`.

## Summary

| item | RT-BE86U vs our GT-BE98 pin | action |
|---|---|---|
| 6726b0 dongle fw | not board-neutral: embedded CLM (regulatory tables) is per product, and the RT-BE86U builds contain an AVS-disable for a "67263" 5 GHz part that the GT-BE98 builds do not have | day 1: our pin works with no driver change. Before a release: the RT-BE86U build (GR); cost below |
| `RT-BE86U.nvm` | 190 of the 425 keys shared with the GT-BE98's 5 GHz block differ (PA, power, FEM switch map, board rev); chain masks, sromrev, boardtype, devid are the same | ship it (already pinned by the board lane) |
| Runner microcode | identical to the same-generation GT-BE98's; differs from our pin only because ours is the May generation | keep our pin |
| `xphy_firmware.bin` | identical (`204238e1...`) | keep |
| `merlin16-shortfin.bin` | one SerDes image for every mode, QXGMII included | keep; QXGMII needs register tables, not a new image |
| quad 2.5G PHY | BCM54904EL "Kauai" (from the stock kernel's PHY table and the dts), needs `kauai_a0_firmware.bin`, loaded by the host | new blob, pinned below; new driver needed |
| dhd host voltage step | RT-BE86U's `dhd.ko` raises the 6726 core voltage on a "67263" part; our driver has no equivalent | day 1: check whether this unit takes that path |

## 1. Wi-Fi 5 GHz (BCM6726, 0x602d)

### 1.1 The four 6726b0 images

Confirmed. Parsed as LFOC (`bca_fwloader.c` layout: size@0x08, section 0 at
0x0C, then `{type,len}` sections).

| | P (our pin) | GR (RT-BE86U, GPL tree) | G74 (stock) | B44 (stock) |
|---|---|---|---|---|
| size | 5 365 784 | 5 369 880 | 5 370 085 | 5 374 182 |
| version string | `17.10.369.39012 (r839077) BSPv1W13` (all four) | | | |
| ucode | 1892.42713 | 1892.42722 | 1892.42726 | 1892.42726 |
| section 0 (TCM) length | 0x24b004 | 0x24b004 | 0x24b0d1 | 0x24b0d2 |
| section 1 (host-paged "ROM") start / length | 0x24b018 / 0x2d3000 | 0x24b018 / 0x2d4000 | 0x24b0e5 / 0x2d4000 | 0x24b0e6 / 0x2d5000 |
| reset vector | `0xb818f001` (all four) | | | |
| embedded CLM | `BE98_20240925` | `RT-BE86U_240927` | `BE98_20240925` | `RT-BE86U` |
| `.data` start (map) | 0xea004 (by reference counts, below) | 0xea004 | 0xea004 | **0xeb004** |
| "disable AVS for 67263 on 5G band" | no | yes | no | yes |

The stock builds (G74, B44) end section 0 with a 0xcd-byte trailer
(`CRC: ... Date: ... Ucode Ver: ... FWID`), which shifts section 1.

### 1.2 What in the dongle firmware is board-specific

Confirmed, by symbol-set comparison of the three maps (GR, G74, B44) and by
string search in all six images (P, GR, G74, B44, B62, G48):

1. **The embedded CLM** (the locale/regulatory power-limit database). The
   per-product tables differ by name (`DE_aliases` in the GT-BE98 builds,
   `E0_aliases` in the RT-BE86U builds, plus 30 rate-set/sub-channel tables
   present in one and not the other). The CLM header names the product
   (`CLM DATA ... BE98_20240925` at P file 0xb3b68, `RT-BE86U_240927` at GR
   0xb3b28). Calibration is not in the CLM: PA, target power, FEM and chain
   data all come from the nvram.
2. **An AVS disable for a "67263" 5 GHz part**, in RT-BE86U builds only (GR,
   B44 and B62 have it, P, G74 and G48 do not). GR `avs_timer_cb` (0x2c824),
   with `h = *ctx`: if bit 2 of `*(*(*h + 0xd4) + 0x50)` is clear and the
   radio's device id (u16 at `h + 0xfe`) is 0x602d, it stops the AVS timer
   and prints
   `disable AVS for 67263 on 5G band`. P's `avs_timer_cb` (also at 0x2c824)
   has no such test. The name of that bit is not established (inferred: a
   chip-variant flag; "67263" looks like a cheaper bin of the 6726).
3. Nothing else at symbol level. The other differences in the symbol sets
   (`wlc_mlo_process_incarn_sync`, `wlc_mbss_*`, `hwa_txfifo_shadow_hw_count`)
   follow the build date, not the product.

So the GT-BE98 build runs the RT-BE86U's 5 GHz radio (same chip, same
`devid`, `sromrev`, `boardtype` and chain masks, below). The costs are the
GT-BE98's regulatory tables on a product certified with different antennas,
and AVS left running if this unit is a "67263".

### 1.3 The firmware addresses the driver depends on

From open-wifi `om-board-rtbe86u-2026-12-07` (`bf8b35ab`): every TCM/firmware
address literal outside comments. Names come from GR's map. A name lands at
`+0` on a symbol start for every data address, which supports the map.

| address (P) | GR symbol | GR | B44 | where in the driver | use |
|---|---|---|---|---|---|
| sec1+0xEFF10 (VA 0x33af28) | ADDBA `cbz`, signature `91 f8 50 33 0c 46 16 46 db b1` | **sec1+0xEFF78** | sec1+0xF0080 (sec1 at 0x24b0e6) | `bca_fwloader.c:310` | shipped patch (`fw_fix_addba_burst=1`); a mismatch is refused, so the 5 GHz ADDBA-burst bug comes back silently |
| 0xea76c | `pciedev_dev+0x1c` | same | 0xeb76c | msgbuf, ctrl, ds, event, ioctl, tcm, tx_wd, rxstall | dongle device pointer |
| 0xeab34 | `hwa_dev` | same | 0xebb34 | `bca_pcie_ipc.h:447`, hme, main, peer, tx_wd, stock, debugfs | HWA object |
| 0xeb338 | `bcmwl+0x1c` | same | 0xec338 | `bca_pcie_ipc.h:442`, ap, bringup, cfg80211_ap/chan | `wl` pointer |
| 0xebe24 | `rxcpl_info_sys_gp` | same | 0xece24 | `bca_pcie_ipc.h:455`, tcm, rxstall | RX completion context |
| 0xec1f8 / 0xec1fc / 0xec200 | `g_assert_type` / `hmo_event` / `hmo_event_s` | same | +0x1000 | debugfs, `bca_msgbuf_event.c:5375` | HMO event ring |
| 0xec2c0 | `hnd_sih` | same | 0xed2c0 | `bca_msgbuf_ctrl.c:802` | diagnostic |
| 0xec320 | `g_pcie_ipc` | same | 0xed320 | `bca_pcie_ipc.h:244`, `bca_radio_link.c:559` | IPC block |
| 0xf2290 / 0xf2294 | `wl_msg_level` / `wl_msg_level2` | same | 0xf3290 | `bca_stock.c:166-244` (writes) | fw log level |
| 0xf3084 | `bme_pktfetch_g` | same | 0xf4084 | `bca_tcm.c:3208` | diagnostic |
| 0x1bc24, 0x1bc64 | `hwa_rxfill_fifo_attach` +0/+0x40 | same | 0x1bc28 | `bca_debugfs.c:921` | debugfs only |
| 0x800000..0xad3000 | host-paged window = section 1 length | end 0xad4000 | end 0xad5000 | `bca_msgbuf.c:907` | trap stack scan only |
| 0x2502c0, 0x2665cc, 0x2928f8, 0x2b0c44 | heap (after `_end` = 0x24b000 in all) | not provable statically | | tx (EAPOL post), flowring, tcm, `bca_cfg80211_ap.c:2019` | "allocator-deterministic" pciedev/wlc/slots: day-1 check |
| 0x89c289 (written into 0x2928f8) | host-paged function pointer | differs | differs | `bca_cfg80211_ap.c:2032` | bench only (`ap_hwa_activate=0`) |
| 0xb0000 + 32 KB | CLM scan window | CLM at 0xb3b1c, inside | inside | `bca_fwloader.c:1143` | diagnostic |

**P and GR have the same `.data`/`.bss` layout** (confirmed): the number of
4-byte-aligned literal-pool references to each of 0xea750, 0xeab34, 0xeb31c,
0xebe24, 0xec1fc, 0xec200, 0xec2c0, 0xec320, 0xf2290 and 0xf3084 in section 0
is identical in P, GR and G74 (2, 76, 1, 16, 4, 1, 15, 7, 801, 2). B44 has
zero references to each, and exactly the same counts at address + 0x1000.
RAM text in GR tracks P with skews of 0, −0x4c and −0x50 (e.g.
`wlc_dbg_get_hw_timestamp` P 0x64cbc / GR 0x64d0c). This is the "neighbouring
map" of the 09-07 map-validity work: its sha256 equals GR's `rtecdc.map`, so
that map has always been the RT-BE86U build's.

### 1.4 The other 67263 half: `dhd.ko`'s voltage step

Confirmed in the bytes, semantics inferred. The RT-BE86U's stock `dhd.ko`
(B44 `2a75cc5b...`, and B62) has `dhdpcie_adjust_voltage` (0x58390). The
GT-BE98's (G74 `71258ee9...`, G48) does not. `dhd_sync_with_dongle` calls it
right after `WLC_GET_REVINFO` (ioctl 98), with the 100-byte `wlc_rev_info`:

- runs if `chipnum` (+44) is 0x6716, 0x6726, 0xaac8 or 0xaadc, `deviceid`
  (+4) is 0x602d, and bit 2 of the word at +92 is **clear** (the same test as
  the firmware's AVS disable);
- calls `si_cnfrm_voltage_and_reset_otp_ctrl` (0x74500): reads a PVT/voltage
  monitor (backplane 0x28022100 control, 0x2802220c status: bit 16 valid,
  bits 9:0 the reading, mV ≈ reading × 9440 / 8192), then steps a regulator
  target (0x28022114, latched by 0x28022110 = 1) up by 10 per step, at most
  20 steps, until the reading exceeds about 850 mV (threshold 0x6a3fff before
  the shift). It logs `Raise from %dmV to %dmV and reset otp control`
  unconditionally, then resets OTP control.

Our driver has no equivalent (no `voltage`/`otp_ctrl` code). The function
also exists in the GT-BE98's dhd (called from `dhdpcie_bus_download_state`
there). Only the post-REVINFO call is RT-BE86U-only.

**Day-1 check, on stock, read-only:** `dmesg | grep -i -e 'Raise from' -e 67263`.
A "Raise from" line means this unit is a "67263" and stock raised its 5 GHz
core voltage. In that case, run our OS on 5 GHz with the GR firmware and a
port of the voltage step (about 20 backplane accesses), not on P with AVS
running. With no such line, this unit is not a "67263", and the AVS question
does not arise.

### 1.5 `RT-BE86U.nvm` vs `GT-BE98.nvm`

Confirmed. NUL-separated `key=value`. The RT-BE86U's 5 GHz radio is block `1:`
(`devpath1=pcie/1/1/`), the GT-BE98's are `1:` (5 GHz low) and `4:` (5 GHz
high), with identical values. `RT-BE86U_2666.nvm` = `RT-BE86U.nvm`.
`RT-BE86U_67263.nvm` has identical radio blocks; only `HwId` (A → B) and
`bl_version` differ. Stock picks the file from U-Boot `boardid`, or from
`wlnvram` when that variable exists (`/rom/etc/init.d/hndnvram.sh`). There is
no `RT-BE86U_67263` dtb, so a `wlnvram` variable is what would select it
(inferred; read `/proc/environment/wlnvram` on day 1).

| key | GT-BE98 `1:`/`4:` | RT-BE86U `1:` | note |
|---|---|---|---|
| devid, sromrev, boardtype | 0x602d, 19, 0xa5e | same | same chip and board family |
| txchain / rxchain / aa5g | 15 / 15 / 15 | same | 4x4 |
| femctrl, epagain5g, pdgain5g, papdcap5g, subband5gver, xtalfreq | 2, 0, 0, 0, 0x5, 800 | same | |
| boardrev | 0x1104 | **0x1302** | |
| boardflags4 | 0xb230008 | **0x8220008** | |
| swctrlmap4_cfg | 0x501 | **0x701** | FEM switch control |
| tempthresh | 110 | **120** | |
| maxp5gb\*a\* | 102 | **0x6E** (110) | target power, all 28 |
| pa5ga\*, pa5g40/80/160a\* | ... | all different | PA calibration |
| mcs\*po, mcsbw\*po, ru\*ppr_5g, pdoffset\*, avvmid_5g\* | ... | all different | per-rate power offsets |
| tssifloor5g, olpc_5g_th | `0,0xbc,0,0`, 8 | `0,0xbc,0x20,0`, 7 | |
| ccode / regrev | US / 0 | ALL / 0 | the driver replaces both (E0/101) |
| ed_thresh5g, sarlimit6g, 2.4 GHz leftovers | present | absent | 41 keys |
| 6 GHz keys (maxp6g\*, mcs\*6g\*, ...) | absent | present | 411 keys, unused by a 5 GHz-only radio |

In total, 235 of the 425 shared keys are equal and 190 differ. Every
difference is board calibration that the firmware reads from nvram. The
driver reads only `macaddr`, `ccode`, `regrev`, `infra`/`apsta`/`ap` and drops
the system keys (`bca_nvram_keep`), so the right `.nvm` is all it needs. The
board lane already pins `RT-BE86U.nvm` (`d579e4a5...`) and maps block `1:`.

### 1.6 Recommendation (Wi-Fi)

- **Day 1: ship P (our pin) + `RT-BE86U.nvm`**, as the board branch does. No
  driver address changes, and every address in 1.3 is valid as-is. Three
  day-1 checks:
  1. The 67263 question (1.4), on stock before flashing.
  2. The CLM binds with E0/101 on our OS: `clmver` returns a version and the
     channel list is not empty (the known failure mode is `-14` on every
     CLM query). P's CLM is the one this was proven with, on the GT-BE98.
  3. The heap anchors: `[0xea76c]` points into the 0x2502c0 struct the
     driver hard-codes (the driver already logs `dev=[[0xea76c]+8]`), and
     `[0xeb338]` is non-zero.
- **Before a release on this box: switch to GR** (the RT-BE86U's own build,
  same GPL tree commit as P). It brings the RT-BE86U's own CLM, the AVS
  disable, and a real symbol map. Cost, small:
  - ADDBA patch offset 0xEFF10 → 0xEFF78. Better: search for the 10-byte
    signature in section 1, since it occurs exactly once in every image
    checked.
  - `BCA_FW_ROM_HI` 0xad3000 → 0xad4000 (diagnostic).
  - Check the CLM binds with E0/101.
  - Re-check the heap anchors on the box.
  - A per-board firmware name: the board table already selects the nvram.
  - All data addresses stay.
  - If the unit is a "67263": add the voltage step.
- **Do not use the stock build (B44).** Every data global moves by +0x1000,
  section 0 carries the trailer, and the ADDBA site moves again. All of
  that, for ucode 42726 instead of 42722.

The GR line is in the draft package change, commented out until the driver
supports it.

## 2. Ethernet blobs

### 2.1 Runner microcode

Confirmed. Extracted with the build host's `extract-runner-microcode.sh`
(RFW1 container) from each image's `rdpa.ko`:

| image | container sha256 |
|---|---|
| G74 (our pin's source) | `b48ce349...` = pinned |
| B62 | `b48ce349...` |
| G48 | `afd344fe...` |
| B44 | `afd344fe...` |

Per core, G74 vs G48 (and B62 vs B44) differ in `fw_binary_0/6/7` and
`fw_predict_0/6/7`; cores 1-5 are equal. Same generation, the two products
are byte-identical. **The Runner microcode is not board-specific:** the pinned
`bcm4916-runner-microcode.bin` serves the RT-BE86U. Moving to the newer
generation is a separate, product-wide decision.

### 2.2 PHY firmware in `/rom/etc/fw`

Confirmed: all five files are byte-identical in G74, B62, G48 and B44:
`xphy` `204238e1...` (pinned), `blackfin_b0` `c63351f3...` (pinned, not
needed on the RT-BE86U), `kauai_a0` `0e394670...`, `shortfin_b0`
`0912f31a...`, `niihau_a0` `659197f2...`. The GPL tree's
`bcmdrivers/opensource/phy/firmware/` has the same bytes for `kauai_a0`,
`xphy` and `blackfin_b0`.

### 2.3 Merlin16 SerDes and 10G-QXGMII

Confirmed from the GPL source (`bcmdrivers/opensource/phy/Serdes146Class/`).
The BCM4916 SerDes driver (`phy_drv_146class_serdes.c`) loads one image for
every mode (`merlin16_shortfin_ucode_image.h`, 31 664 B, CRC16 0x4949). Its
extraction is byte-identical to our pinned `merlin16-shortfin.bin`
(`d79d3db8...`), and the `Serdes146Class/` and `merlin_shortfin/` copies of
the header are identical files. **No different image is needed for QXGMII.**
What changes is the register programming, in `merlin16_shortfin_config.c`
(tables in `Serdes146Class/M1_merlin.h`):

- `merlin_switch_a_to_b()`: for `USXGMII_M_10G_Q`, the table
  `usxgmii_switch_pcs_from_A_to_B_4port_10g`;
- the lane RAM config word = 0x04 for any USXGMII-M (written through PMI
  0xd204/0xd205/0xd206 at lane var RAM 0x20000300);
- `merline_usxgmii_mac_credit_enable()` (`usxgmii_mac_crdit_enable`);
- per port: `usxgmii_mp_an_slave` + `set_usxgmii_mp_an_enable`
  (`MLN_SPD_AN_USXGMII_MP_SLAVE`), then "USXGMII-M Step7" (PCS reset release,
  port speed) and "Step13" (port reset release), around lines 1240-1250.

The stock kernel contains these strings (`USXGMII-M Step5/6/7/13`), so stock
runs this path. Our Runner driver has none of it: `serdes.c` only sets
single-port USXGMII slave mode. Mainline has `PHY_INTERFACE_MODE_10G_QXGMII`
(phylink, `phy-core.c`), so a port is possible on our side.

## 3. The quad 2.5G PHY

### 3.1 Identity

- **Confirmed (stock dts, `fdt_RT-BE86U` = sha `060d5e12...`):**
  `phy_cascade1`..`_3` are `brcm,bcaphy`, `phy-type = "EXT3"`, MDIO 0x18..0x1b,
  `mphy-index` 0..3, `usxgmii-m-type = "10G-QXGMII"`, each behind
  `phy_serdes1`.. on SerDes core 1, lane 0. No reset GPIO is described.
- **Confirmed (stock kernel `Image` of B44):** its EXT3 table contains
  `54904EL  A0`, `54904EL  A1`, `50904EL  A1` and the Kauai load strings
  (`step4: for Kauai...`, `Step5.2: For KAUAI clear serdes PMI_ADDR_CTL`).
  The bootfs also carries Broadcom's reference `94916..._M4_54904` dtbs.
- **Inferred: BCM54904EL**, PHY ID `0x3590:0x53c0` (A0) or `0x3590:0x53c1`
  (A1, with package id `0x002a` in 1.000e; `0x003a` would be the BCM50904EL).
  Day 1: read `1.0002`, `1.0003`, `1.000e` at MDIO 24..27, or the stock boot
  log line `0x18 --> 54904EL ...`.

### 3.2 Firmware

Confirmed (`phy_drv_ext3.c`): every Kauai entry uses
`firmware_t kauai_a0 = { "kauai_a0", load_kauai }`, file
`/rom/etc/fw/kauai_a0_firmware.bin` (330 132 B, sha256
`0e394670990f49779c5af25aaf6754c21abce2c09e5fac648320abfc4b4d5848`; driver
comment: version 1.0.04). The host loads it at every boot: the PHY has no
flash of its own (inferred, because stock always loads it). Pinned in the
draft package change as `brcm/bcm54904el-kauai-a0.bin`.

### 3.3 How stock initializes it

From the GPL source `bcmdrivers/opensource/phy/phy_drv_ext3.c` (gnuton
`ad42d5e8`), no RE needed. MDIO is Clause 45, device 0x1e unless noted.

**Detection** (`_phy_cfg`): read 1.0002/1.0003 (and 1.000e/1.000f for the
package id) at each enabled address and match the table. All Kauai ports go
into `kauai_a0.map`.

**Load** (`load_kauai`), once for the whole package. The master is the lowest
address. The per-package base is `addr − core_id`, where
`core_id = (1e.401c >> 5) & 7`.

1. `1e.8914 = 0xffff` on every base (in-chip broadcast). On every
   non-master base: `1e.4107 = 0x0400 | (master << 5) | 0x1e`,
   `1e.4117 = 0xf001`.
2. `1e.418c = 0`, `1e.4188 = 0x48f0` (watchdog off, clocks on).
3. Halt the CPUs: 32-bit write `0xf4003000 = 0x00000121`, ctrl 9.
   A 32-bit write is `1e.413a/413b` = address lo/hi, `1e.413c/413d` = data
   lo/hi, then `1e.4138` = ctrl.
4. `1e.88a6 &= 0x0004` (read on the master, written to all):
   IOPAD_CFG_SPARE_REG5, serdes-done/PLL-done.
5. 32-bit writes, ctrl 5: `0xf6034020 = 0` (COMMON_MAILBOX_9: lets the fw
   redo the SerDes load), `0xf7074006 = 0` (SerDes PMI_ADDR_CTL),
   `0xf6020000 = 0x8000` (soft reset of all ports).
6. Broadcast on again for the non-master bases (as in step 1).
7. Upload to the master: `1e.413a/413b = 0xf7900000` (RAM base),
   `1e.4138 = 0x0038`, then for each LE 32-bit word: `1e.413d = hi16`,
   `1e.413c = lo16`. Then `1e.4138 = 0`. (The SDK switches the MDIO bus to
   "fast mode" for this.)
8. Release CPU0: 32-bit write `0xf0003000 = 0x00000020`, ctrl 9.
   `1e.8914 = 0` (broadcast off).
9. Wait for `1.0000 == 0x2040` on every port (2 ms poll, up to 1000), then
   for `1e.400d & 0xc000 == 0x4000` (fw CRC good, up to 8000). The version
   is in `1e.400f`: main = bits 11:7, branch = 6:0, build = 15:12.

**Per-port init** (`_phy_init`, after the load):

1. `1.0000 = 0x8000`, then wait for `0x2040`.
2. Line-side mode.
3. `CMD_SET_XFI_2P5G_5G_MODE` (0x8017).
4. `CMD_SET_USXGMII` (0x8026) with data1=1, data2=0 (AN off),
   **data3=0x100** (Kauai-specific; other PHYs use 0x124), data4=0
   (Broadcom mode), data5=0.
5. Auto-MDIX, wirespeed, pair swap, XFI TX/RX polarity, pause caps, LEDs,
   then speed 10G.

For QXGMII, `inter_phy_type_usxgmii_m_set` super-isolates the 4 ports, sends
`CMD_SET_USXGMII` (data2=0x11, data3=0x100) and polarity to each, then
un-isolates.

The command mailbox: wait until `1e.4037` is not 0x0002 (in progress) and
not 0xbbbb (busy); write the arguments to `1e.4038..403c`; write the
command to `1e.4005`; poll `1e.4037` for 0x0004 (pass) or 0x0008 (error).
Link and speed: `1e.400d`, link = bit 5, speed = bits 4:2.

### 3.4 Mainline

`drivers/net/phy/bcm84881.c` (Linux 7.2.9 here, with our patches 0304/0305)
is the right relative. It is the same Broadcom 0x3590_5xxx multi-gig family,
with the same `1e.400d` status, `1e.4005/4037/4038..` mailbox and `1.0000 ==
0x2040` "running" check. It already loads `xphy`/`blackfin` firmware
(`bcm8489x_fw_boot()` = `load_blackfin`). A Kauai entry needs:

- an ID match for `0x359053c0`/`0x359053c1`;
- a package-wide loader, once for the 4 ports (`load_kauai` above: different
  window registers 1e.4138..413d, RAM 0xf7900000, CPU halt/release words,
  the 88a6/mailbox/PMI clears, broadcast via 1e.8914/4107/4117), instead of
  the per-PHY xphy/blackfin path through 1.a817..a81c;
- `config_init` sending `CMD_SET_USXGMII` (data3 = 0x100);
- `PHY_INTERFACE_MODE_10G_QXGMII`.

`broadcom.c` (BCM54xx gigabit) does not cover it. On the MAC side the work is
the Runner driver's QXGMII support (2.3), which the board branch marks as
missing (`rt-be86u-mlboot.dts` header). Size: L, the largest RT-BE86U item,
as already estimated.

## 4. What else the RT-BE86U loads

Confirmed. Same-generation comparison G48 vs B44, `/rom`, `/etc` and
`lib/modules`:

- **Firmware/blob files:** only the per-build `6726b0`/`6717a0` `rtecdc.bin` and
  `.map` differ, plus the `RT-BE86U_2666.nvm` alias. `/rom/etc/fw` and the
  rest of `/rom/etc/wlan` (`kernel_nvram.setting`, every other `.nvm`) are
  the same files. Both images are multi-model.
- **Modules:** the RT-BE86U lacks `rtl8372.ko` (no Realtek switch) and adds
  nothing. Rebuilt per model: `dhd.ko` (the voltage step, 1.4), `wl.ko`,
  `bcm_enet.ko`, `rdpa.ko` (microcode identical, 2.1), `rdpa_mw`, `bcm_bpm`,
  `bcm_mpm`, `bcmspu`, `gdx`, `wfd`.
- **`dhd.ko` embeds** `merlin16_pcieg3_6726_ucode_image` (16 500 B, the
  6726's PCIe Gen3 SerDes), identical in G74 and B44. Our driver does not
  load it on the GT-BE98, so nothing new here.
- **2.4 GHz BCM6711:** NIC-mode, driven by the closed `wl.ko`, no dongle
  firmware. Out of scope.
- **Broadcom PAK licenses** (`/rom/etc/licenses`, read by `bcm_bp3drv.ko`):
  the May generation carries `...-1077.Asus_RT-BE86U_88U_96U.bin` and
  `...-1079...BE98...`, the November generation neither. They follow the
  date, not the product, and our OS does not use BP3 on the GT-BE98.

## 5. Day-1 checks added by this document

Read-only, on stock, before the board lane's flashing steps:

```sh
dmesg | grep -i -e 'Raise from' -e 67263              # 1.4: is the 5 GHz part a "67263"?
cat /proc/environment/wlnvram 2>/dev/null             # 1.5: which .nvm stock used
dmesg | grep -i -e 'Detecting PHYs' -e '0x18 -->' -e 'Kauai' -e 'Firmware loading completed'   # 3.1/3.2
ethctl phy ext 0x18 0x10002 ; ethctl phy ext 0x18 0x10003 ; ethctl phy ext 0x18 0x1000e        # 3.1 (if stock ethctl has the C45 form)
```

On our OS, at the first 5 GHz bring-up: the CLM and heap-anchor checks of
1.6.

## 6. Reproducing

On the build host, in `~/orch/lanes/be86u-fw/`:

- `fwcmp.py`: LFOC sections, versions, CLM;
- `litcount.py`: literal-reference counts and the ADDBA site;
- `maplook.py` / `mapset.py`: address to symbol and symbol-set diffs;
- `strref.py`: string to referencing function;
- `nvmdiff.py` / `nvmshow.py`: nvram;
- `kosym.py`: per-symbol `.ko` compare;
- `cmp4.sh`: the four-image Ethernet comparison.

The images are under `stock/{x39444,b39262,g39448}` (G74 is the build host's
`~/be98/inputs/asus-stock/x39274`). The GPL sources were read at gnuton
`ad42d5e8`.
