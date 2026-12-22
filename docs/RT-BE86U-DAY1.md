# RT-BE86U day 1: from the box in its carton to our OS on its 5 GHz link

Status: written 2026-12-07, **before the hardware arrived**. Nothing here has
run on an RT-BE86U. Every step that writes something is preceded by the
read-only step that tells whether it applies to this unit. Where this unit
differs from what is written here, stop at that step and report: do not adapt
a write on the spot.

Goal of the day (owner, 12-01): the RT-BE86U boots our OS once (one-shot,
slot 1), its 10G port (eth0, `rnr0`) passes traffic, its 5 GHz radio joins the
GT-BE98 as a 4-address Wi-Fi client (the mesh leaf: `repeater=multiap
trunk=1`), and two VLAN networks cross that link. Not today: the 2.4 GHz radio,
writing NAND from our OS, making our OS the default boot. Since 2026-12-08
the image boots as the **5 GHz client bridge** by default (section 11) and
names its LEDs and buttons (section 12), with all four jacks on the bridge;
the image is a standalone, flashable one (section 13: its rootfs in slot
1's vol 4, no lab rootfs server). All untested on the box.

Words: **stock** = the ASUS firmware; **slot 1 / slot 2**, **one-shot boot**,
**committed**, **post-code**: as in `docs/FLASHING.md` (GT-BE98), whose
mechanism this board shares (same SoC, same U-Boot family: to be checked in
step 2).

## What is ready, and how sure we are

| Item | Where | State |
|---|---|---|
| Wi-Fi driver board table: `asus,rt-be86u` -> `RT-BE86U.nvm`, the 5 GHz radio on PCI domain 1 = nvram block `1:`, the whole 5 GHz band, `bcawl1`, no MLO | open-wifi `om-board-rtbe86u-2026-12-07` (`driver/bca_board.c`) | built; GT-BE98 behaviour gated identical (`tools/om/gates.sh`) |
| board dts `rt-be86u-mlboot.dts`, `mkbootfs.py --board RT-BE86U` | open-ethernet `oe-rtbe86u-2026-12-07` | dts compiled into the diagnostic image; FIT checked: `conf_lx_RT-BE86U` and `_2666` boot `fdt_mainline`, every other model's configuration stays stock |
| defconfig, board option, firmware set, OS defaults, flash-helper board guard | this branch (`configs/rt-be86u_mainline_defconfig`, `BR2_PACKAGE_GT_BE98_OS_BOARD_RT_BE86U`) | built: the diagnostic image below |
| diagnostic image (lab build, `NAND=off`, rootfs over the USB lifeline) | build host, `~/orch/lanes/rtbe86u/out/images/` (+ `ml-bootfs.info`) | built 2026-12-07 (buildroot `4dd428d`: with the leaf LAN port; open-wifi `bf8b35ab`, open-ethernet `ba37ea58`; build id `20261207T173855Z-bd266c6eb6af-off`; `ROOTFS_URL` = the lab host's `rt-be86u/`): `ml-bootfs.itb` sha256 `b9d300ca...` 16 140 300 B, `rootfs.squashfs` sha256 `13db27b0...`; flash kit and stock-side NAND tools beside it; never booted |
| firmware comparison RT-BE86U vs GT-BE98 (6726b0 builds, `.nvm`, Ethernet blobs, the quad PHY) | buildroot `br-rtbe86u-fw-2026-12-07`, `docs/RT-BE86U-FIRMWARE.md` (the firmware RE lane) | static analysis; its day-1 checks are folded in below |

**The FIT size limit is 256 LEBs = 32 505 856 B** (2026-12-08, static
analysis): the first-stage loader (TPL) loads the whole bootfs volume to
0x07000000 with ubispl and refuses LEB 256 and up (`ubispl.c:133`,
`CONFIG_SPL_UBI_MAX_VOL_LEBS 256` in `bcm96813.h:97`; in the compiled 6813
TPL `cmp w4,#0xff`, then "Vol: %u LEB %d > %d" and -EINVAL). The 46 MB FIT
that did not boot on the GT-BE98 needed 363 LEBs. U-Boot proper's second
read (to 0x02000000) has no size check; the kernel must end below it
(post-image's existing Image check). The 16.1 MB FIT uses 128 of 256 LEBs
(stock RT-BE86U 13.2 MB = 104): ~15.6 MiB of margin, so nothing was cut
from the image. [inferred] The RT-BE86U's own TPL is not dumped (it is not
in the pkgtb): the same 6813 TPL config and the 126 976 B LEB are assumed
(a 256 KiB-block NAND would double the limit). post-image now refuses a
FIT over 32 505 856 B. If the boot never reaches the first post-code (`00`,
step 9), report it; `ml-bootfs-pad30.itb` (31.45 MB, 248 LEBs) is the size
probe, for later.

Confirmed (read in ASUS's official RT-BE86U 3.0.0.6.102_39444 image, zip
sha256 = ASUS's published `94BF2D0C...A23CD6`):

- one bootfs FIT for every 6813 model; the RT-BE86U's U-Boot board ids are
  `RT-BE86U` and `RT-BE86U_2666` (their dtbs differ only in `memcfg`: the
  DDR speed bin); stock picks `/rom/etc/wlan/nvram/<boardid>.nvm`
  (`/rom/etc/init.d/hndnvram.sh`, `/proc/environment/boardid`);
- `RT-BE86U.nvm` = `RT-BE86U_2666.nvm` (sha256 `d579e4a5...`):
  `devpath0=pcie/3/1/` with `0:devid=0x6711` (2.4 GHz BCM6711) and
  `devpath1=pcie/1/1/` with `1:devid=0x602d` (5 GHz BCM6726).
  `RT-BE86U_67263.nvm` (`HwId=B`) differs only in `bl_version` and `HwId`;
- 5 GHz radio supply GPIO 44, 2.4 GHz radio supply GPIO 43 (stock
  `vreg-pcie1` / `vreg-pcie3`); PCIe cores 0 and 2 unused;
- eth0 = `port_xphy` (vport 5, on-die 10G PHY at MDIO 9); eth1..eth4 =
  vports 10..7 in 10G-QXGMII to PHYs at MDIO 24..27;
- the USB controller, its pins (58..61) and XHCI are the GT-BE98's;
- the 6726b0 dongle firmware build is the GT-BE98's (17.10.369.39012); we
  ship the same pinned `rtecdc.bin` as on the GT-BE98. The firmware lane
  checked that every data address the driver hard-codes is the same in the
  RT-BE86U's own build (`docs/RT-BE86U-FIRMWARE.md` §1.3); only the ADDBA
  patch site moves there, which matters only when we switch builds (below).
- ⚠**Some RT-BE86U units have a "67263" 5 GHz part**: the vendor's RT-BE86U
  firmware turns AVS off for it and its `dhd.ko` raises the radio core
  voltage to ~850 mV after `WLC_GET_REVINFO`. [2026-12-08] Our driver now
  does the voltage step (open-wifi `driver/bca_vstep.c`, ported from the
  vendor's GPL `siutils.c`), but **refuses a 67263 radio on a firmware without
  the AVS disable** — i.e. on the GT-BE98 build this image ships: the kmsg
  says `67263: yes (...)` then `refusing the 5 GHz radio`. **On such a unit
  the 5 GHz radio stays down with our driver** (the gate before step 7.7)
  until the board's own 6726b0 build ships (below).

Inferred (check on the box, step 2 / step 7):

- 1 GiB RAM (`memcfg` size field 5 vs the RT-BE88U's 6 = 2 GiB);
- the quad PHY is a BCM54904EL (only its MDIO addresses are known);
- the 5 GHz radio's PCI id is 14e4:6716, as the GT-BE98's 6726 (the driver
  binds only that id);
- the NAND layout (partitions, UBI volume names and numbers, LEB size
  126976) and the slot mechanism (`bcm_bootstate`, `reset_reason` 34/1,
  the boot-state register `0xff802628`) are the GT-BE98's;
- the ASUS rescue mode works as on other ASUS routers (reset button held at
  power-on, then the Firmware Restoration tool / TFTP).

## 0. Prepare (before the box arrives, build host and PC)

1. The diagnostic image, its flash kit and the stock-side NAND tools, built
   on the build host from this branch:

   ```sh
   C=~/.config/gt-be98-os/rtbe86u-diag.conf     # DEFCONFIG=rt-be86u_mainline_defconfig, NAND=off,
                                                  # ROOTFS_URL=<the lab host's rootfs server>/rt-be86u/rootfs.squashfs
   GT_BE98_LOCAL_CONF=$C nice -n 19 rtk sh board/gt-be98-mainline/build.sh
   GT_BE98_LOCAL_CONF=$C sh board/gt-be98-mainline/flash/build-flash-kit.sh   # $OUT/images/flash-kit
   GT_BE98_LOCAL_CONF=$C sh board/gt-be98-mainline/nand/build-stock-tools.sh  # $OUT/images/nand-tools
   ```

   (Since 2026-12-08 the two images are standalone, `NAND=ro` and no
   `ROOTFS_URL`: section 13; the lab rootfs server of 0.3 is then only a
   fallback.) `ml-bootfs.info` must say `board: RT-BE86U (rt-be86u-mlboot.dts, MPM
   0x8000000)`; the kit's `gt-be98-flash.sh` refuses any box whose board id
   is not `RT-BE86U*`.
2. The official RT-BE86U firmware zip (the same 39444 as the build inputs,
   sha256 checked against ASUS's list), for the update in step 4 and the
   rescue mode. ASUS's Firmware Restoration tool on a PC.
3. The lifeline and the rootfs, **from the lab host, as for the GT-BE98**
   (owner 2026-12-07). A USB-Ethernet adapter with a Realtek RTL8152/8153
   (the image's only USB NIC driver) on the **lab network** (the GT-BE98's
   own lifeline adapter, or another one). The RT-BE86U has one USB port: the
   adapter takes it, and the rootfs comes over it from the lab host's
   rootfs server (`lab-tools/srv.py` on the lab host, the same one as the
   GT-BE98's `ROOTFS_URL`; the image's `ROOTFS_URL` points at its
   `rt-be86u/` directory). On day 1, before the boot:
   - fetch the two files from the build host into the server's directory
     (the lab host is source-only otherwise: delete them after the day):

     ```sh
     W=~/be98/lab-tools/www/rt-be86u; mkdir -p $W
     scp <user>@<build host>:orch/lanes/rtbe86u/out/images/rootfs.squashfs{,.sha256} $W/
     (cd $W && sha256sum -c rootfs.squashfs.sha256)   # = the sha256 in ml-bootfs.info
     ```
   - the server answers only the addresses in its `ALLOW` list: the
     adapter's lab address must be one of them (a DHCP reservation for the
     adapter's MAC, added to `ALLOW`; the GT-BE98's lifeline address already
     is). Start the server if it is not running (`lab-tools/README.md`).
4. For the Ethernet check (7.6): a cable from eth0 (the 10G port) to a lab
   switch port with DHCP. For the bridge (step 8): a small **managed switch**
   (VLAN-capable, 1G or faster; the 10G port also links at 5G/2.5G/1G) and
   two cables, see 8.2.
5. On the GT-BE98 (the mesh root): its network list ready with a
   `backhaul=5gl` block and the two VLAN networks, the user LAN and the
   server LAN (step 8). Note their two VLAN ids. Do not apply it yet.

## 1. First power-on, stock only

1. Do **not** let the box update itself. No WAN cable at first: the setup
   wizard can be completed offline (or skip to the advanced settings).
2. Set the admin account, enable SSH (Administration, System: Enable SSH =
   LAN only, choose a port), and **note the stock firmware version** on the
   web UI's front page.
3. `ssh -p <port> <admin>@<box>`. Every command below runs with the stock
   busybox (`/bin/busybox sh` when a script is involved).

## 2. Inventory (read-only)

Save the output of each block to a file on the PC (`ssh ... '<cmds>' >
inv-<n>.txt`). Compare with the expected values; a difference stops the day
at this step.

```sh
cat /proc/environment/boardid 2>/dev/null || cat /proc/nvram/boardid   # RT-BE86U or RT-BE86U_2666
dmesg | grep -i -e 'Raise from' -e 67263                                # ⚠THE 67263 GATE: any line = a "67263" unit
cat /proc/environment/wlnvram 2>/dev/null                               # which .nvm stock used (RT-BE86U_67263?)
dmesg | grep -i -e 'Detecting PHYs' -e '0x18 -->' -e Kauai -e 'Firmware loading completed'   # the quad PHY
ethctl phy ext 0x18 0x10002; ethctl phy ext 0x18 0x10003; ethctl phy ext 0x18 0x1000e         # its C45 IDs, if stock ethctl takes them
nvram get productid; nvram get firmver; nvram get buildno; nvram get extendno
nvram get odmpid; nvram get HwId 2>/dev/null                            # the HwId=B board (_67263 nvm)?
uname -a; cat /proc/cmdline                                             # ubi.block=0,4 or 0,6: the running slot
free; grep -i memtotal /proc/meminfo                                    # ~1 GiB minus reserves
cat /proc/mtd; ubinfo -a                                                # partitions, UBI volumes, LEB size
for v in /sys/class/ubi/ubi0_*; do echo "${v##*_} $(cat $v/name) $(cat $v/type) $(cat $v/reserved_ebs)"; done
bcm_bootstate; cat /proc/bootstate/reset_reason                         # committed slot; 34 after a reboot
/tmp/gtb/devmem 0xff802628 32 2>/dev/null || echo "no devmem yet (the kit's, step 5)"  # boot-state register, read only
lspci -nn 2>/dev/null || ls /sys/bus/pci/devices/                       # 0001:01:00.0 = 14e4:6716? 0003:... = 0x6711
for d in /sys/bus/pci/devices/*; do echo "$d $(cat $d/vendor) $(cat $d/device)"; done
ls /rom/etc/wlan/nvram/ | grep BE86; md5sum /rom/etc/wlan/nvram/RT-BE86U*.nvm
wl -i eth6 revinfo 2>/dev/null; wl -i eth7 revinfo 2>/dev/null          # stock's wl names: read `nvram get wl_ifnames`
nvram get wl_ifnames; nvram get wl0_ifname; nvram get wl1_ifname
ifconfig -a | grep -E '^[a-z]'; nvram get lan_ifnames; nvram get wan_ifnames
dmesg > /tmp/dmesg.txt; cat /tmp/dmesg.txt                              # keep it: stock's own bring-up log
```

Also `/bin/busybox sh /tmp/gtb/stock-nandinfo.sh > stock-nand.txt` (from
the nand-tools of step 0: the NAND controller, ECC, bad blocks, UBI, the
static volume sha256s). Photograph the label (model, H/W version, MACs) and
keep the photo out of every repository.

Expected (from the stock image; stop if different): board id `RT-BE86U` or
`RT-BE86U_2666`; **no `Raise from` / `67263` line** (if there is one: the
unit is a "67263": record the two mV values and `wlnvram`, and the day ends
after step 7.6: no 5 GHz bring-up with our driver); the quad PHY
reported as a 54904EL (IDs `0x3590`/`0x53c0` or `0x53c1`); PCI domain 1 = the 5 GHz radio; a UBI device on the
`image` partition with volumes `bootfs1`/`rootfs1` (3/4) and
`bootfs2`/`rootfs2` (5/6), LEB 126976; `bcm_bootstate` present.

## 3. Backups (before any write)

All of these are reads; stream them to the PC (the box's `/tmp` is RAM).

1. **Raw NAND, every partition** (the restore source; `nanddump` is the
   static one of the nand-tools, `/tmp/gtb`):

   ```sh
   for m in $(sed -n 's/^\(mtd[0-9]*\):.*/\1/p' /proc/mtd); do
   	ssh $B "/tmp/gtb/nanddump --noecc --oob /dev/$m 2>/dev/null" > $m-raw-oob.bin
   	ssh $B "/tmp/gtb/nanddump --oob /dev/$m 2>/dev/null" > $m-ecc-oob.bin
   done
   sha256sum mtd*-oob.bin > SHA256SUMS
   ```

   (`B="-p <port> <admin>@<box>"`.) Dump `mtd1` (the `image` partition)
   twice and compare the `ecc-oob` sha256s: equal = a stable read.
2. **The UBI volumes, file level** (easier to inspect than the raw dump):
   `ssh $B 'cat /dev/ubi0_N' > ubi0_N-<name>.bin` for every volume, plus
   their sha256 on the box (`sha256sum /dev/ubi0_N`) to compare.
3. **Calibration and manufacturing data.** The per-unit Wi-Fi calibration
   and MACs are not in the `.nvm` file (that is the model's default): stock
   keeps them in the manufacturing nvram and the `defaults` volume
   (`hndnvram.sh`: partition `misc1` mounted on `/mnt/nvram` (`nvram.nvm`),
   UBI volume `defaults` on `/mnt/defaults` (`wl/.wlsromcustomerfile.nvm`)).
   Archive whatever of these is mounted:

   ```sh
   ssh $B 'mount; ls -la /mnt/nvram /mnt/defaults /mnt/defaults/wl 2>&1'
   ssh $B 'cd / && tar cf - mnt/nvram mnt/defaults 2>/dev/null' > mfg.tar
   ssh $B 'nvram show 2>/dev/null' > nvram-show.txt
   ssh $B 'cd / && tar cf - jffs data 2>/dev/null' > jffs-data.tar
   ```

   `nvram-show.txt` holds the admin password and Wi-Fi keys: keep it
   encrypted, never in a repository.
4. Copy everything to two places. Check the sha256s after the copy.

## 4. Stock in slot 2, committed

The mechanism of `docs/FLASHING.md` "Prerequisites": our OS goes into slot
1, so stock must run from slot 2 with slot 2 committed. An ASUS update
(web UI, Administration, Firmware Upgrade, manual upload of the official
39444 file) writes the slot that is not running and commits it.

**The owner's rule (2026-12-07): update stock only if the unit runs a version
older than 39437**, after the backups of step 3 and before any of our writes,
and so that it ends **running from slot 2, committed 2**:

| step 2 found | do |
|---|---|
| >= 39437, slot 2, committed 2 | nothing |
| >= 39437, slot 1 | one update (39444): it writes slot 2 and commits it |
| < 39437, slot 1 | one update (39444): slot 2 |
| < 39437, slot 2 | two updates (39444 twice): the first lands in slot 1, the second back in slot 2 |

After each update: the slot lines of step 2 again (`ubi.block`,
`bcm_bootstate`, the version on the web UI). **Record** in the day's notes:
the version and slot before, each update made, the version and slot after.
If it does not end in slot 2, committed 2, stop (step 5 would refuse anyway).

## 5. Flash slot 1 (the kit's helper, as on the GT-BE98)

Copy the kit (`docs/FLASHING.md` step 2), then:

```sh
cd /tmp/gtb
/bin/busybox sh ./gt-be98-flash.sh status            # booted slot 2, committed 2, reset_reason 34 (39444 prints "3434": the previous byte above),
                                                     # board id: RT-BE86U (this kit: RT-BE86U)
R=$(sed -n 's/  rootfs.squashfs$//p' IMAGES.sha256); I=$(sed -n 's/  ml-bootfs.itb$//p' IMAGES.sha256)
/bin/busybox sh ./gt-be98-flash.sh flash --check rootfs.squashfs $R ml-bootfs.itb $I
```

Any refusal (`LEB size`, `vol 3/4 are not bootfs1/rootfs1`, `this kit is for
the RT-BE86U; the box's board id is ...`) ends the day here: report the
`status` output. Only after `check only: nothing written`:

```sh
/bin/busybox sh ./gt-be98-flash.sh flash rootfs.squashfs $R ml-bootfs.itb $I   # FLASH-OK
```

This writes vol 4 and vol 3 only (slot 1). The standalone image (section
13, `NAND=ro`) boots the rootfs from vol 4 (post-codes `db`, `dc`); a
diagnostic `NAND=off` build does not read vol 4 (U-Boot only checks its
squashfs magic) and takes its rootfs over the lifeline.

## 6. The one-shot boot

Plug the USB-Ethernet adapter into the box's USB port, its other end into
the lab network (step 0.3). eth0 to the lab switch port of step 0.4. Then on
stock:

```sh
/bin/busybox sh ./gt-be98-flash.sh boot --clear-postcode
```

It arms the one-shot boot of slot 1 (committed stays 2) and reboots.
⚠`bcm_bootstate 3` (NEW_IMAGE_ONCE) boots the slot with the **higher
sequence number**, not slot 1: after stock's own updates (step 4's two
updates left slot 1 seq 3, slot 2 seq 4) it boots stock again (day 1,
2026-12-09: post-code 0x00, `BOOT REASON ACTIVATE`). The helper therefore
reads the sequence numbers and arms with `bcm_bootstate 6`
(PART1_IMAGE_ONCE: the stock tool raises slot 1's sequence number above
slot 2's, a metadata write, then the same one-shot) when slot 2's is
higher, `3` otherwise; it checks that committed is still 2 before the
reboot. **Never
`bcm_bootstate +1`.** `--clear-postcode` uses the kit's own static `devmem`
(the stock busybox has none; without it the helper stops before arming
anything). Expected with the standalone image (section 13): the rootfs is
read from vol 4 (`db`, `dc`: `/etc/gt-be98-boot-info` then says
`BOOT_ROOT_SOURCE=ubi:rootfs1`); the adapter gets its lab address within
~1 minute (`c7`) and eth0 its DHCP address; then `ssh root@<either
address>` works with a key of the image's `SSH_AUTHORIZED_KEYS`. With a
diagnostic `NAND=off` image the rootfs is fetched from the lab host
instead (`d9`, `da`).

If nothing happens: wait 10 minutes (the box returns to stock by itself),
then section 9.

## 7. Bring-up, in this order (each step's check before the next)

| # | What | Check | Pass |
|---|---|---|---|
| 7.1 | kernel, `/init`, lifeline | `gt-be98-status`; `cat /etc/gt-be98-boot-info` | `BOOT_ROOT_SOURCE=http:...`; `/etc/gt-be98-release` ends with `board RT-BE86U` |
| 7.2 | the device tree we booted | `tr -d '\000' < /proc/device-tree/model; echo`; `tr -d '\000' < /proc/device-tree/gt-be98,build-id; echo` | `Asus RT-BE86U`; the build id of `ml-bootfs.info` |
| 7.3 | RAM | `free -m`; `dmesg \| grep -iE 'reserved\|mpm\|cma'` | ~1 GiB total; the 64 MB Runner pool and 128 MB MPM pool reserved |
| 7.4 | GPIO 43 untouched | `cat /sys/kernel/debug/gpio 2>/dev/null \| grep -E 'gpio-(43\|44)'` | 44 = `vpcie1-3v3` output high; 43 not requested by anyone |
| 7.5 | MDIO: the quad PHY's identity (inferred BCM54904) | `ls /sys/bus/mdio_bus/devices/`; for `*:18`..`*:1b`: `cat .../phy_id .../c45_phy_ids/*` | four devices answer; record the IDs (expect Broadcom OUI, `0x3590 5xxx`) |
| 7.6 | Runner + eth0 (before step 8: rnr0 is still the uplink here) | `rc-service gt-be98-drivers status`; `ip -br link`; `ethtool rnr0`; `dhcpcd -U rnr0` | `rnr0` only; link at the partner's speed (10G/5G/2.5G/1G); an address; `iperf3 -c <lab host>` both ways |
| gate | ⛔**the 67263 gate** | step 2's `Raise from` / `67263` check | no such line on stock. Otherwise: the client bridge image starts `gt-be98-wifi` at boot, and the driver refuses the 67263 radio (`refusing the 5 GHz radio`): the radio stays down, nothing else is affected. Record it and stop the Wi-Fi part of the day |
| 7.7 | the 5 GHz radio enumerates | `ls /sys/bus/pci/devices/`; `cat /sys/bus/pci/devices/0001:01:00.0/{vendor,device}` | domain 1 only; `0x14e4 0x6716` |
| 7.8 | the Wi-Fi driver picks the RT-BE86U table | `rc-service gt-be98-wifi start` (or `modprobe bca_pcie_ipc`); `dmesg \| grep -E 'bca: board\|devpath prefix'` | `bca: board RT-BE86U (asus,rt-be86u), board data brcm/bca/RT-BE86U.nvm`; `devpath prefix '1:' (PCIe domain 1)` |
| 7.9 | the radio | `ip -br link \| grep bcawl`; `iw phy` | `bcawl1` only; bands: 5 GHz only (36..165), no 6 GHz, no 2.4 GHz |
| 7.9b | the regulatory database binds (our pinned firmware's CLM with the driver's E0/101) | `dmesg \| grep -iE 'clm\|ccode'`; `iw reg get`; `iw phy \| grep -c 'MHz \['` | a CLM version is logged, no `-14` on CLM queries, the 5 GHz channel list is not empty |
| 7.9c | the firmware heap anchors the driver hard-codes | `dmesg \| grep -E 'dev=\[\[0xea76c\]'`; the driver's debugfs `health` | `[0xea76c]` points at the 0x2502c0 structure (as on the GT-BE98) and `[0xeb338]` is non-zero; otherwise stop the Wi-Fi and report (`docs/RT-BE86U-FIRMWARE.md` §1.6) |
| 7.10 | a scan | `iw dev bcawl1 scan \| grep -E 'SSID\|freq'` | the GT-BE98's 5 GHz BSSes are seen |

## 8. The 4-address link, the two VLAN networks, and the wired side

The leaf design is `docs/MESH-BACKHAUL-DESIGN.md` (built and passed on two
GT-BE98 radios, lane sta4addr): the root's hidden backhaul BSS on its `5gl`
radio, the RT-BE86U's station `repeater=multiap trunk=1`, every VLAN
network carried on `bhs.<vid>`, management on `mgmt_vid`. The wired side is
the owner's decision of 2026-12-07 (option A): **on a leaf, rnr0 is the LAN
port that carries the bridged networks**, here a VLAN trunk to a small
managed switch with one access port per network (the desktop on the user
LAN, its IPMI on the server LAN, each on its own cable). Below, `<U>` is the
user LAN's VLAN id and `<S>` the server LAN's, as on the GT-BE98.

### 8.1 What the OS does (buildroot `br-rtbe86u-2026-12-07`)

- rnr0's role is decided in one place, `gt-be98-lan rnr0-role`: `lan` only
  when `/etc/conf.d/gt-be98-lan` has an enabled `LAN_PORT_rnr0` profile AND
  the Wi-Fi network list has a station block with `trunk=1` (a leaf);
  otherwise `uplink`, as on every GT-BE98 (a stray profile can never take a
  root's management port away: gt-be98-lan refuses it there).
- `LAN_PORT_rnr0="native=<vid>|none tagged=none|<vid>[,<vid>...]"`: each
  tagged VLAN's network bridge gets `rnr0.<vid>` (beside the backhaul's
  `bhs.<vid>`), the native one (if any) bare rnr0. Applied once the leaf's
  uplink runs (gt-be98-wifi reloads gt-be98-lan after its own apply).
- rnr0 then has no DHCP client (dhcpcd denies it from its next start; the
  apply releases the running one) and no address. **Management stays
  reachable**: over the Wi-Fi uplink (the leaf's management VLAN,
  `mgmt_vid`: `bhm0` gets its address from the root's DHCP) and on the USB
  lifeline (unchanged).
- Guards: gt-be98-netguard admits bare rnr0 / `rnr0.<vid>` only as applied
  by gt-be98-lan on a running leaf uplink; a BPDU entering rnr0 or any
  `rnr0.<vid>` (a switch loop) and the backhaul loop guard (the leaf's own
  frame coming back on rnr0) latch the whole port until
  `rc-service gt-be98-lan restart`. ⚠So the managed switch must not send
  BPDUs into the RT-BE86U's port: **turn spanning tree off on that switch
  port** (or on the switch), else the port is latched off at once.

### 8.2 The switch (the owner's configuration)

| switch port | to | VLAN membership |
|---|---|---|
| A (uplink) | RT-BE86U 10G port (eth0) | `<U>` tagged, `<S>` tagged (no untagged VLAN, or an unused one); spanning tree / BPDU sending **off** on this port |
| B | the desktop | `<U>` untagged (access), PVID `<U>` |
| C | the desktop's IPMI (its dedicated management NIC) | `<S>` untagged (access), PVID `<S>` |
| others | unused | none, or a switch management VLAN of its own |

The switch's own management address: on its default VLAN on an unused
port, or leave it unmanaged after the configuration; it must not be `<U>`
or `<S>` untagged on port A.

Simpler variant (native option): one network untagged on port A, e.g.
`LAN_PORT_rnr0="native=<U> tagged=<S>"` with port A = `<U>` untagged (PVID
`<U>`) + `<S>` tagged. Use it only if the switch cannot do "tagged only" on
a port. When the four 2.5G jacks work (later), each network can get its own
jack and the switch goes away.

### 8.3 Bring-up

1. GT-BE98 (root): apply the prepared list (step 0.5): `backhaul=5gl`, the
   networks on `<U>` and `<S>`.
2. RT-BE86U (leaf), its Wi-Fi network list (`WIFI_NETWORKS` of
   `/etc/conf.d/gt-be98-wifi`; `WIFI_RADIO_DEVS` is already `5gl=bcawl1` on
   this board), one key per line:

   ```
   station=5gl
   enabled=1
   ssid=<backhaul ssid>
   security=sae
   passphrase=<...>
   repeater=multiap
   trunk=1
   carry=<U>,<S>
   mgmt_vid=<U>
   ```

   and `/etc/conf.d/gt-be98-lan`: `LAN_PORT_rnr0="native=none tagged=<U>,<S>"`.
   Then, over the USB lifeline (not over rnr0: it stops being the uplink):
   `gt-be98-lan rnr0-role` (must print `lan`), `rc-service dhcpcd restart`,
   `rc-service gt-be98-wifi restart` (it reloads gt-be98-lan).
   ⚠Day 1 runs with `NAND=ro` (or `off`): these edits are lost at the next
   reboot (which returns to stock anyway).
3. Checks, leaf: `wpa_cli -p /run/wpa_supplicant -i bcawl1 status`
   (COMPLETED, the root's backhaul BSSID); `iw dev bcawl1 info` (4addr on);
   `ip -d link show type vlan` (`bhs.<U>`, `bhs.<S>`, `rnr0.<U>`, `rnr0.<S>`);
   `bridge link` (each network bridge holds its `bhs.<vid>` and its
   `rnr0.<vid>`); `cat /run/gt-be98-lan.applied` (`rnr0lan`, `porttag rnr0
   ...` per VLAN); no `rnr0` in `/run/gt-be98-lan.tripped`; `ip -4 addr show
   rnr0` (none); the management address on `bhm0` (from the root's DHCP on
   `<U>`); `ssh root@<bhm0 address>` from the lab works (management over
   the Wi-Fi).
4. Checks, root: the leaf's AP_VLAN exists, `bridge link` shows its
   `bh<k>.<vid>` in both networks' bridges.
5. End to end: the desktop (switch port B) gets a user-LAN address from the
   root's DHCP on `<U>`, the IPMI (port C) a server-LAN one on `<S>`; each
   reaches its gateway and nothing of the other network (ping across:
   refused unless routed by the root's policy); `iperf3` desktop <-> a host
   behind the root.
6. If rnr0 is latched (`rnr0` in `/run/gt-be98-lan.tripped`): a BPDU or a
   loop came in on it: fix the switch (STP off on port A, no second cable
   back to the root's LAN), then `rc-service gt-be98-lan restart`.

## After day 1: before a release on this board

- **Its own dongle firmware**: the RT-BE86U's 6726b0 build (the GR image of
  `docs/RT-BE86U-FIRMWARE.md`, same GPL tree commit as our pin): its own CLM
  (regulatory tables for its antennas) and the 67263 AVS disable. Driver
  work: find the ADDBA patch site by its 10-byte signature instead of the
  fixed offset (0xEFF10 in our pin, 0xEFF78 in GR), `BCA_FW_ROM_HI` 0xad4000,
  a per-board firmware file name in the board table (as the `.nvm` today),
  then re-run the CLM and heap-anchor checks (7.9b, 7.9c). Its package line
  is in the firmware lane's draft, commented out until then.
  [2026-12-08] **Driver side implemented, untested** (open-wifi
  `om-rtbe86u-fw-2026-12-08`, `driver/bca_fwbuild.c`): the build is named from
  its bytes, its data layout verified against nine literal-pool anchors (a
  shifted build such as stock 39444 is refused), the ADDBA site found by its
  signature (0xEFF78 in GR), the trap-scan window from the image's own
  section-1 length; the board table names `brcm/bca/6726b0/rtecdc-rt-be86u.bin`,
  tried first with a fallback to the shared build. Image option: local conf
  `WIFI_BOARD_FW=1` (`BR2_PACKAGE_GT_BE98_VENDOR_FIRMWARE_RT_BE86U_WIFI`).
  Still owed on the box: the heap anchors (7.9c) and the CLM check (7.9b).
- **A "67263" unit**: the voltage step is implemented (open-wifi
  `bca_vstep.c`, 2026-12-08, untested); it runs only on the GR firmware
  (the driver checks the image for the vendor's AVS-disable string).
- **The four 2.5G jacks**: the quad PHY is a BCM54904EL "Kauai"
  (`docs/RT-BE86U-FIRMWARE.md` §3). It needs `kauai_a0_firmware.bin`
  (sha256 `0e394670...`, pinned in the firmware lane's draft package as
  `brcm/bcm54904el-kauai-a0.bin`), loaded by the host at every boot with the
  package-wide sequence of the public `phy_drv_ext3.c` (`load_kauai`), then
  per port `CMD_SET_USXGMII` (data3 = 0x100); plus the Runner's port@8..10
  and the SerDes 10G-QXGMII programming (`merlin16_shortfin_config.c`, the
  same SerDes image). A `bcm84881.c` relative in mainline. L-XL, not day 1.
  [2026-12-08] **Implemented, untested** (open-ethernet `oe-rtbe86u-2026-12-08` 5217041,
  `docs/rtbe86u-qxgmii.md`): patch 1300 (Kauai in `bcm84881.c`: the package
  load + host setup), the Runner's serdes-1 QXGMII bring-up and **all four jacks**
  (vports 7..10, port@7..a; jacks 3..1 from `oe-bcm4916-dp-2026-12-08`, all on
  DS_TM core 7 — its §6.5 lists the stock readings that confirm the choice).
  This image ships the firmware file; the TEST-BACKLOG `be86u-eth` items list
  the reads.
- NAND: once step 2's layout is recorded and equal to the GT-BE98's, allow
  `NAND=rw-jffs` for this board (post-image.sh) and boot from vol 4.

## 9. Recovery

In order, each only if the previous did not bring stock back:

1. **Wait.** A kernel that hangs or panics: stock within ~2 minutes (the
   U-Boot-armed watchdog). Userspace up but unreachable: stock within ~10
   minutes (`gt-be98-watchdog` stops petting after 300 s unhealthy).
2. **`reboot`** from our OS (ssh, or telnet on the lifeline): stock.
3. **Power cycle**: a cold start always boots the committed slot (stock).
4. **Read the post-code** on stock: `/tmp/gtb/devmem 0xff802628 32` (the
   kit's static devmem: stock has none), top byte, decoded
   with `board/gt-be98-mainline/README.md` "Boot, services, post-codes"
   (`d9`/`da` = the HTTP rootfs fetch; `e5` = HTTP fetch failed: check the
   PC's HTTP server and path; `e8` = no lifeline address: the PC's DHCP).
   Never write that register by hand.
5. **ASUS rescue mode** (stock itself does not come back; not expected:
   nothing here writes slot 2, the slot metadata or the loader): power off,
   hold the reset button, power on, release when the power LED blinks
   slowly; PC wired to a LAN port with 192.168.1.10/24; ASUS Firmware
   Restoration tool (or TFTP to 192.168.1.1) with the official file of
   step 0.2. ⚠Untested on this unit, and on the GT-BE98 too. Then the
   file-level restores of step 3 (`/jffs`) from stock.
6. The raw NAND restore (`nand/RESTORE.md`, R1) needs an image with
   `NAND=rw-jffs`, which this board does not have yet: the raw dumps of
   step 3 are the last-resort reference, not a ready procedure.

## 10. Do not

- write bits [23:0] of `0xff802628` by hand (only `devmem --boot-once`
  through `gt-be98-boot-other-slot`); `bcm_bootstate +1` (commit slot 1)
  only as section 14 (owner approval of 2026-12-10, this unit);
- arm slot 1 with `bcm_bootstate 3` by hand after a stock update: it boots
  the higher sequence number (slot 2 then); use the helper (it picks 6);
- flash slot 2, the metadata volumes or the loader partition;
- build an RT-BE86U image with `NAND=rw-jffs` without the write fence
  (`/etc/conf.d/gt-be98-jffs` `FENCE_VOLUMES=jffs2`): the layout is
  recorded in section 14 and post-image accepts `rw-jffs` since 2026-12-10;
- run anything written for the GT-BE98's GPIOs on this board (its LED map:
  GPIO 43 = the GT-BE98's red WAN LED = this board's 2.4 GHz radio supply;
  the RT-BE86U image installs no LED service);
- use a GT-BE98 flash kit on it (the helper refuses: board id), or update
  stock while slot 1 holds our OS without re-running step 5's `status`.

## Owner decisions (2026-12-07) and what is still open

Decided: the leaf's wired port is rnr0 (option A, 8.1); the desktop and its
IPMI on separate cables, one network each, through a managed switch on a
VLAN trunk (8.2), the native option kept for a switch that needs it; a
"67263" unit stops before the 5 GHz bring-up (the gate before 7.7) until the
voltage step is implemented and verified; the day-1 rootfs comes from the
lab host (0.3); stock is updated only if older than 39437 (step 4).

Open:
1. The two VLAN ids `<U>` and `<S>` (the GT-BE98's user and server LAN
   networks), and which one is the leaf's management VLAN (`mgmt_vid`).
2. The managed switch's model (for its exact "tagged only + STP off on one
   port" settings).

## 11. The first-boot default: the 5 GHz client bridge (buildroot `br-rtbe86u-bridge-2026-12-08`)

The owner's use: a desktop and its IPMI behind the RT-BE86U, on the far side
of a Wi-Fi link to any upstream AP (the GT-BE98 or another). The image's own
defaults (package/gt-be98-os/src/board/rt-be86u, applied by the board
finalize hook) make that the mode the box boots in:

| File | Default |
|---|---|
| `/etc/hostapd/networks.conf` | `station=5gl enabled=1 repeater=4addr vlan=10`: the station on the one radio (`5gl=bcawl1`), 4-address, a port of network 1's bridge `brwifi100001` |
| `/etc/gt-be98-networks.conf` | `network=1 name=Bridge vlan=10 subnet=` (VLAN 10 is a local id; nothing is tagged on the air) |
| `/etc/conf.d/gt-be98-lan` | `LAN_PORT_rnr3`..`LAN_PORT_rnr6` = `"native=10 tagged=none enabled=1"`: **all four 2.5G jacks** (labelled 4, 3, 2, 1 = rnr3, rnr4, rnr5, rnr6) are ports of the bridge: the desktop and its IPMI each on a jack, no switch needed |
| `/etc/conf.d/gt-be98-wifi` | `WIFI_RADIO_DEVS="5gl=bcawl1"`, `WIFI_NETWORKS=/etc/hostapd/networks.conf`; gt-be98-wifi in the default runlevel |

- **Without an SSID** the station only scans: no error, no AP. Set the
  upstream in the web UI (the Client page; this image's web UI shows the
  5 GHz band only), or at build time in the local configuration:
  `BRIDGE_SSID`, `BRIDGE_SECURITY` (psk2sae default, psk2, sae),
  `BRIDGE_PASSPHRASE`. The build checks them with the image's own
  generator and fails on a refused value; a release build refuses them.
- The upstream must accept a 4-address station (hostapd `wds_sta=1`, or a
  Broadcom DWDS AP). Otherwise the station falls back to 3-address
  (gt-be98-wifi-sta): the box stays reachable, the hosts behind it do not
  get through.
- The 10G port (`rnr0`) stays the management uplink (DHCP) and the USB
  lifeline stays. ⚠Once an address is added to the Addresses list (say a
  DHCP address on network 1), admin and SSH answer only there and on USB.
- The jacks are bare Runner ports (no switch chip on this board): each is a
  bridge port by its `LAN_PORT_<port>` profile, with the BPDU guard (a
  BPDU entering a jack latches it off until `rc-service gt-be98-lan
  restart`) and netguard's checks, as the GT-BE98's rnr2/rnr3. A jack set
  to `enabled=0` (web UI) leaves the bridge.
- The client bridge's network is **not trunked on the 10G port** (owner
  2026-12-08): a network whose bridge a station feeds (the Wi-Fi plan's
  `repeater <dev> 4addr <bridge>` line) is a gateway-mode network for
  gt-be98-l2 from the plan on, before the station joins and while it has
  fallen back, so `rnr0.10` is never created (the wired VLAN would close a
  loop through the upstream AP's LAN). Opt-in: `wired_trunk=1` on the
  network's line of `/etc/gt-be98-networks.conf` carries VLAN 10 tagged on
  the trunk anyway (then never into a switch port that reaches the upstream
  LAN). The jacks are untouched (native VLAN 10). Check: `ip link show
  rnr0.10` = does not exist; `gt-be98-l2 mode 10 brwifi100001` = gateway.
- Day-1 checks, after 7.9: `cat /run/gt-be98-wifi/stations` = `bcawl1`;
  `cat /run/gt-be98-wifi/repeaters` = `bcawl1 brwifi100001`; with an SSID,
  `wpa_cli -i bcawl1 status` reaches `wpa_state=COMPLETED`; `bridge link`
  shows `rnr3`..`rnr6` and the station's 4-address interface in
  `brwifi100001`; a host on any jack gets its address from the upstream's
  DHCP; `ethtool rnr4` etc. show each jack's link; the LAN LEDs follow.

## 12. LEDs and buttons (open-ethernet `oe-rtbe86u-bridge-2026-12-08`)

The GPIOs of ASUS's rc/init.c (MODEL_RTBE86U), all active low, in the
board device tree (`rt-be86u-mlboot.dts`; kernel tree patch 1402); GPIO 43
(the 2.4 GHz supply) is never named.

| LED | GPIO | Driven by (`/etc/conf.d/gt-be98-leds`) |
|---|---|---|
| `white:power` | 2 | on (default-on) |
| `white:lan-1` .. `white:lan-4` | 1, 3, 4, 8 | the jacks' netdevs `rnr6`, `rnr5`, `rnr4`, `rnr3` |
| `white:10g` | 7 | `rnr0` |
| `white:wan` | 19 | `bcawl1` (the Wi-Fi uplink) |
| `red:wan` | 5 | off |
| `white:usb` | 14 | off |

Buttons (gpio-keys-polled, 100 ms; the service gt-be98-buttons):

| Button | GPIO | Action |
|---|---|---|
| WPS | 12 | release: `gt-be98-wps pbc` (refused and logged without a WPS network) |
| LED | 10 | release: every LED off / back on |
| reset | 13 | held 5 s or more: **reboot**, settings kept (never a factory reset) |

Day-1 checks: `ls /sys/class/leds` names the nine LEDs;
`cat /sys/class/input/event*/device/name` shows `keys`; each button press is
logged (`logread | grep gt-be98-buttons`). The stock device tree marks GPIO
2 active high where rc drives it low: if the power LED is dark while
`white:power` reads 1, that pin's polarity is the stock tree's.

## 13. The standalone flashable image, and the way from stock (2026-12-08)

### 13.1 The image

Both RT-BE86U images (the default and the board-firmware variant
`WIFI_BOARD_FW=1`) are now built **standalone**, as the GT-BE98 release
images: `ROOTFS_URL` empty and `NAND=ro`. The initramfs boots, in order, a
`GTBE98-ROOT` USB partition (none on day 1) or **slot 1's vol 4
`rootfs1`**, copied to RAM and checked against the sha256 the kernel was
built with (`ml-bootfs.info`); no lab rootfs server. `NAND=ro` = every NAND
partition read-only (UBI attaches read-only, brcmnand refuses program and
erase): the OS writes nothing to the NAND, so the settings made on the box
(web UI, SSID) last until the next reboot, which returns to stock anyway.
Settings that must survive: the build's `BRIDGE_*` keys (section 11).
`NAND=rw-jffs` (persistent settings in stock's `/jffs`, as the GT-BE98) is
refused for this board until its layout and its `/jffs` volume are read on
the box (post-image.sh).

The NAND node, **as measured on the unit** (2026-12-09, stock 39125; the
earlier text took stock's env file, `IMAGE=NAND:2M,1024M`, which the unit
does not run): a 256 MiB chip (2 KiB pages, 128 KiB blocks, BCH-8, no bad
block), stock's `mtdparts=brcmnand.0:2097152(loader),264241152@2097152(image),524288@266338304(crashlog)`.
The image's node is the same three partitions, all read-only: `loader`
0..2 MiB, `image` 0x200000+0xfc00000 (2016 PEBs, the UBI device), `crashlog`
0xfe00000+0x80000 (outside UBI, never written). post-image checks both
`reg`s in the built dtb. The UBI volume ids and names (metadata 1/2,
`bootfs1` 3, `rootfs1` 4, `bootfs2` 5, `rootfs2` 6, plus `data` 10,
`defaults` 11, `jffs2` 13) are the SDK's. LEB 126976 (VID header offset
2048, measured), which the image's `UBI_VID_OFFSET=2048` and the helper's
LEB check assume. LEB budget on stock 39125: 2016 PEBs, 1875 reserved (40
of them for bad blocks), 141 free; slot 1 = vol 3 104 LEBs + vol 4 480. The
helper sets vol 4 to 265 LEBs (frees 215) and grows vol 3 to the FIT's
size (a 16.2 MB FIT = 128 LEBs, +24): the plan needs no free LEB beyond
what it frees. The FIT itself stays under the loader's limit (256 LEBs,
section 13 round 3).

The flash kit (`build-flash-kit.sh`) now carries a static `devmem` (the
OS's own, which refuses any change of bits [23:0] of the boot-state
register) beside `ubirsvol`/`ubiupdatevol`: the stock busybox of both
boards has no `devmem` applet.

### 13.2 What checks what (read in ASUS's 39444 image and the GPL tree; static analysis, nothing run on a box)

| Path | Checks | Our image |
|---|---|---|
| U-Boot FIT (every boot) | sha256 of every image; FIT signature code built in (`CONFIG_FIT_SIGNATURE`) but **no `/signature` key node** in the U-Boot control dtbs (`fdt_uboot`, `fdt_RT-BE86U`) and none in the FIT configurations: hash-only, as on the GT-BE98 | passes (mkbootfs.py keeps stock ATF/U-Boot, our kernel and dtb with valid hashes) |
| Broadcom secure boot (TPL and `boot_img`, `bcm_sec_validate_fit()`) | only on a unit whose OTP is fused secure: then the `STIF` record after the FIT header (an RSA-PSS/SHA-256 signature over the header) must verify. Stock's record verifies against Broadcom's **demo** key `Krot-fld` (GEN3, public in the GPL tree), on the RT-BE86U 39444 and the GT-BE98 39274 bootfs alike. A non-secure unit (`Board is non secure` on the serial console) skips it | our FIT **carries a `STIF` record** signed with the public demo key (2026-12-08, `BOOTFS_SIGN_KEY`, open-ethernet `fithdrsig.py`; post-image verifies it after signing; the record fills the zero gap after the header, the size does not change). A non-secure unit never reads it; a unit fused with the demo key accepts it. [unknown] the unit's fuse state; a unit fused with ASUS's own key would still refuse slot 1 (falls back to stock) |
| Stock web UI "Firmware Upgrade" (manual upload, httpd `inc_uploadImg` + Broadcom `img_util`) | the FIT description at fixed offset = the build name (`RT-BE86U`), the compatible string (`flash=nand;chip=6813;rev=a0+;ip=ipv6,ipv4;ddr=ddr4;fstype=squashfs`), each segment's sha256, the DDR type. **No ASUS RSA check** (`rsasign_check` with `/usr/sbin/public.pem` runs only for the online auto-update); no downgrade check on this model. It writes the inactive slot and arms a one-shot boot (`NEW_ONCE`); stock commits it at its own first boot, our OS would not | would be accepted in principle, but we build no `.pkgtb` and nothing reads it back: **not used** |
| U-Boot rescue (reset held at power-on; ASUS Firmware Restoration / TFTP `192.168.1.1` ← `192.168.1.100`, `xx.bin`) | FIT hashes, board id against the description, compatible string; no RSA. **Commits** what it writes | the way back to stock (the official `.pkgtb`), never for our image |

### 13.3 The way from stock (the recommended path)

The GT-BE98's: SSH on stock, the kit's helper writes slot 1 (vol 4 rootfs,
vol 3 bootfs, each read back and sha256-checked), a one-shot boot. Stock
stays committed in slot 2, so any reset, power cycle or watchdog returns
to it, and the rescue mode (in the U-Boot of the booted slot's bootfs)
stays intact.

1. Steps 1-4 (stock, inventory, backups, the official 39444 in slot 2,
   committed). Add to step 2: `which devmem` (expect none);
   `dmesg | grep -i secure`; `ls /proc/device-tree/trust 2>/dev/null`; if
   a serial console is ever attached, U-Boot's `Board is non secure` line.
2. Build host: the kit of the image to flash (`images/flash-kit` or
   `images-be86u-gr/flash-kit`); copy it to `/tmp/gtb` on stock
   (`docs/FLASHING.md` step 2), check `SHA256SUMS`.
3. Step 5: `status`, `flash --check`, then `flash` (refuses a wrong board
   id, a LEB size other than 126976, vol 3/4 not `bootfs1`/`rootfs1`).
4. Step 6: `boot --clear-postcode` (= `bcm_bootstate 3`, or 6 when slot 2 has the higher sequence number; one-shot; committed
   stays 2). **Never `bcm_bootstate +1`**, never the web UI or the rescue
   mode for our image (both would commit or depend on stock committing).
5. Back to stock: `reboot`, a power cycle, or wait (watchdog, ≤ ~10 min);
   if slot 1's FIT does not load, the loader tries the other slot. Last
   resort: the rescue mode with the official `.pkgtb` (section 9).

## 14. Our OS as the default boot: slot 1 committed (owner, 2026-12-10)

The owner chose option C of `docs/FLASHING.md` ("Making the mainline OS the
default boot") for this unit on 2026-12-10: our OS in slot 1, committed;
stock 39444 stays in slot 2 as the fallback. Buildroot
`br-rtbe86u-bridge-2026-12-10`.

### 14.1 The image: `NAND=rw-jffs`, the bridge baked in

- `/jffs` read on the unit (our OS, read-only, 2026-12-10): UBI vol 13
  `jffs2`, 413 LEBs, ubifs, 45 MB (42 MB free); volume ids 1, 2, 3, 4, 5,
  6, 10, 11, 13 as on the GT-BE98; 328 free LEBs. `NAND=rw-jffs` uses the
  GT-BE98's write fence unchanged (`FENCE_VOLUMES=jffs2`, `JFFS_MODE=rw`):
  only vol 13 and free PEBs are written. Settings the web UI or the
  scripts change are saved to `/jffs/mainline-os` (autosave) and restored
  at boot. The read-only `crashlog` partition is kept.
- The lab's bridge settings are baked in at build time, never in git: the
  build host's lab configuration (mode 600) sets `BRIDGE_SSID`,
  `BRIDGE_SECURITY=sae`, `BRIDGE_PASSPHRASE` and `LAB_OVERLAY`, a directory
  whose files replace the image defaults: `/etc/gt-be98-networks.conf`
  (SERVER 10, USER 20, DEV 50), `/etc/hostapd/networks.conf` (station
  `repeater=multiap trunk=1 carry=10,20,50 mgmt_vid=10`) and
  `/etc/conf.d/gt-be98-lan` (jacks rnr3 and rnr4 native 10, rnr5 native 20,
  rnr6 native 50). The generated station is SAE only with
  `ieee80211w=2` (PMF required) and `sae_pwe=2`.
- The radio MAC comes from the unit (open-wifi `74b1afde`,
  MAC-FROM-BOARD), so no module or script is bind-mounted any more.

### 14.2 Flash and commit (on stock)

1. Our OS: `reboot` (the old one-shot ends; stock comes up from slot 2).
2. Stock: the kit to `/tmp/gtb` (section 5), `status`, `flash --check`,
   `flash` (FLASH-OK).
3. A one-shot trial first (`boot --clear-postcode`): our OS must come up,
   with `/jffs` mounted `rw` and the DT build id of the kit's
   `ml-bootfs.info`. Then `reboot` (back to stock).
4. Stock: `bcm_bootstate +1`, then `bcm_bootstate`: `committed 1`, slot 2
   commit flag 0. `reboot`: our OS comes up from slot 1 (about 70 s).

Measured 2026-12-10: before the commit `committed 2 valid 1,2 seq 3,4`;
after it `committed 1 valid 1,2 seq 3,4`; the sequence numbers did not
change. The helper's one-shot did not leave slot 1's sequence number
raised either (it read 3,4 again on the next stock boot).

### 14.3 The way back to stock

- **From stock** (stock running, for instance after the way back below):
  `bcm_bootstate +2`, then `bcm_bootstate`: `committed 2`. Every reset then
  boots stock again (option A: section 6's one-shot boots our OS once).
- **The one-shot request boots the NON-COMMITTED slot** (boot reason
  0x01, `reset_reason` 1), whatever the sequence numbers. Measured
  2026-12-10, sequence numbers 3,4 throughout: with slot 1 committed,
  stock's `bcm_bootstate 3` (13:24) and our `devmem --boot-once` (14:41)
  each booted slot 2; with slot 2 committed and our OS on the helper's
  one-shot trial in slot 1, `devmem --boot-once` booted slot 1 again
  (14:55). Stock reached this way had committed slot 2 again by itself
  (`committed 2`), so the unit is back to option A until `bcm_bootstate
  +1` is run again. (Day 1's `bcm_bootstate 3` with slot 2 committed
  booted slot 2: stock's tool may write more than the register; the
  helper's `bcm_bootstate 6` does.)
- **From our OS** (owner approval 2026-12-10): `gt-be98-boot-other-slot
  --check`, then `gt-be98-boot-other-slot --reboot`. It reads both copies
  of the slot metadata (UBI volumes `metadata1`/`metadata2`, read-only:
  `COMMITTED=`, `SEQ=`), refuses unless the booted slot is the committed
  one (and when the copies differ or the boot was not from a flash slot;
  on a one-shot trial a plain `reboot` returns to the committed slot),
  then runs `devmem --boot-once`: the boot reason [7:0] of
  `0xff802628` becomes the one-shot request 0x01, every other bit kept.
  This is the one write of bits [23:0] our `devmem` makes. Stock comes up
  and commits slot 2 again; `bcm_bootstate +1` then `reboot` returns to our
  OS. Our OS still cannot write the slot metadata (the fence admits
  `jffs2` only).
- **Our OS does not come up**: a slot-1 FIT that does not load makes the
  loader try slot 2 (section 13.3); a kernel or userspace failure ends in
  watchdog resets back into slot 1. Then section 9 step 5, the ASUS rescue
  mode (reset button held at power-on, Firmware Restoration or TFTP to
  192.168.1.1, the official 39444 file), untested on this unit, followed
  by `bcm_bootstate` on stock to check which slot is committed.

### 14.4 What a stock update does now

An ASUS firmware update made from stock writes the slot that is not
running and commits it. Run from stock in slot 2, it overwrites our OS in
slot 1. Re-run section 14.2 afterwards.

## The 5 GHz radio is the whole band; an AP on the leaf; a 2.4 GHz radio later (2026-12-22)

- **Radios.** Two only: the .nvm names 0x6711 (2.4 GHz, PCIe 3) and 0x602d (5 GHz, PCIe 1), and the stock
  tree disables PCIe cores 0 and 2. There is no 6 GHz radio, so no MLO. The generator refuses a `radio=`,
  `station=` or `backhaul=` block on 2g, 5gh or 6g here (`-d "5gl=bcawl1"`).
- **WIDE5.** Band `5gl` is this board's one 5 GHz radio, so its channels are 36-64 and 100 up (the country
  table of 5gh applies above 64). An uplink on channel 100 or higher is followed by the APs of the radio.
  Before, the generator ignored it and put the AP on channel 36, which the driver refuses (-EBUSY: one
  channel per radio). A GT-BE98, and any board with a 5gh radio, is unchanged.
- **AP beside the backhaul.** A client bridge: `repeater=ap` in the `station=5gl` block. A mesh leaf
  (`trunk=1`): a normal `network=` block with `bands=5gl`; its `vlan=` joins the trunk. NOT yet run on a box.
- **2.4 GHz hook (off).** When a driver gives a 2.4 GHz netdev, name it in `WIFI_RADIO_DEVS`
  (`/etc/conf.d/gt-be98-wifi`): `"5gl=bcawl1 2g=<netdev>"`. Networks with `2g` in `bands=` then render there.
  The shipped value names 5gl only.
