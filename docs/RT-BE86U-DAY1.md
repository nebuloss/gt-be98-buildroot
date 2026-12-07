# RT-BE86U day 1: from the box in its carton to our OS on its 5 GHz link

Status: written 2026-12-07, **before the hardware arrived**. Nothing here has
run on an RT-BE86U. Every step that writes something is preceded by the
read-only step that tells whether it applies to this unit. Where this unit
differs from what is written here, stop at that step and report: do not adapt
a write on the spot.

Goal of the day (owner, 12-01): the RT-BE86U boots our OS once (one-shot,
slot 1), its 10G port (eth0, `rnr0`) passes traffic, its 5 GHz radio joins the
GT-BE98 as a 4-address Wi-Fi client (the mesh leaf: `repeater=multiap
trunk=1`), and two VLAN networks cross that link. Not today: the four 2.5G
ports, the 2.4 GHz radio, the LEDs and buttons, writing NAND from our OS,
making our OS the default boot.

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
| diagnostic image (lab build, `NAND=off`, rootfs over the USB lifeline) | build host, `~/orch/lanes/rtbe86u/out/images/` (+ `ml-bootfs.info`) | built 2026-12-07 (buildroot `670d0d1`, open-wifi `bf8b35ab`, open-ethernet `ba37ea58`, build id `20261207T153635Z-f6c7c459cfdc-off`): `ml-bootfs.itb` sha256 `c2422f2c...` 16 139 324 B, `rootfs.squashfs` sha256 `c5a3e258...`; never booted |
| firmware comparison RT-BE86U vs GT-BE98 (6726b0 builds, `.nvm`, Ethernet blobs, the quad PHY) | buildroot `br-rtbe86u-fw-2026-12-07`, `docs/RT-BE86U-FIRMWARE.md` (the firmware RE lane) | static analysis; its day-1 checks are folded in below |

⚠**The FIT is 16.1 MB**: under the post-image limit (16 MiB) but larger than
the 14.7 MB GT-BE98 images proven to boot (a 46 MB one did not; the limit in
between is unknown). The RT-BE86U's own stock bootfs is 13.2 MB (the
GT-BE98's 39274 one is smaller). If the boot never reaches the first
post-code (`00`, step 9), the FIT size is the first suspect: report it, do
not retry with a bigger image. `ml-bootfs-pad30.itb` is the size probe, for
later.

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
  voltage to ~850 mV after `WLC_GET_REVINFO`. Our driver does neither (design:
  open-wifi `docs/RT-BE86U-67263-VSTEP-DESIGN.md`). **On such a unit the 5 GHz
  radio is not brought up with our driver** (the gate before step 7.7).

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
                                                  # ROOTFS_URL=http://@DHCP_SERVER@:8089/rt-be86u/rootfs.squashfs
   GT_BE98_LOCAL_CONF=$C nice -n 19 rtk sh board/gt-be98-mainline/build.sh
   GT_BE98_LOCAL_CONF=$C sh board/gt-be98-mainline/flash/build-flash-kit.sh   # $OUT/images/flash-kit
   GT_BE98_LOCAL_CONF=$C sh board/gt-be98-mainline/nand/build-stock-tools.sh  # $OUT/images/nand-tools
   ```

   `ml-bootfs.info` must say `board: RT-BE86U (rt-be86u-mlboot.dts, MPM
   0x8000000)`; the kit's `gt-be98-flash.sh` refuses any box whose board id
   is not `RT-BE86U*`.
2. The official RT-BE86U firmware zip (the same 39444 as the build inputs,
   sha256 checked against ASUS's list), for the update in step 4 and the
   rescue mode. ASUS's Firmware Restoration tool on a PC.
3. The lifeline, as for the GT-BE98: a USB-Ethernet adapter with a Realtek
   RTL8152/8153 (the image's only USB NIC driver). The RT-BE86U has **one**
   USB port, so the adapter takes it: the rootfs comes over the adapter.
   On the PC end of the adapter: a DHCP server (one address) and an HTTP
   server on port 8089 serving `rt-be86u/rootfs.squashfs` and
   `rt-be86u/rootfs.squashfs.sha256` from the build's `images/`. (With a
   USB hub, a stick with a partition labelled `GTBE98-ROOT` holding
   `rootfs.squashfs` + `.sha256` works too.)
4. A cable from eth0 (the 10G port) to a switch or PC with a DHCP server,
   for the Ethernet check.
5. On the GT-BE98 (the mesh root): its network list ready with a
   `backhaul=5gl` block and the two VLAN networks (step 8). Do not apply it
   yet.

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
devmem 0xff802628 32                                                    # the boot-state register (read only!)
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
1, so stock must run from slot 2 with slot 2 committed. If step 2 showed
`ubi.block=0,6` and `committed 2`, skip this step. Otherwise update stock
once with the official 39444 file (web UI, Administration, Firmware
Upgrade, manual upload): the ASUS update writes the slot that is not
running and commits it. Then repeat the slot lines of step 2, and the
backups of `mtd1` if you want a post-update reference.

## 5. Flash slot 1 (the kit's helper, as on the GT-BE98)

Copy the kit (`docs/FLASHING.md` step 2), then:

```sh
cd /tmp/gtb
/bin/busybox sh ./gt-be98-flash.sh status            # booted slot 2, committed 2, reset_reason 34,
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

This writes vol 4 and vol 3 only (slot 1). The diagnostic image is built
with `NAND=off`: it does not read vol 4 (U-Boot only checks its squashfs
magic); its rootfs comes over the lifeline.

## 6. The one-shot boot

Plug the USB-Ethernet adapter into the box's USB port, its other end into
the PC that serves DHCP + HTTP (step 0.3). eth0 to the switch/PC of step
0.4. Then on stock:

```sh
/bin/busybox sh ./gt-be98-flash.sh boot --clear-postcode
```

It arms `bcm_bootstate 3` (committed stays 2) and reboots. **Never
`bcm_bootstate +1`.** Expected: the PC's DHCP server hands out an address
within ~1 minute, the HTTP log shows `GET /rt-be86u/rootfs.squashfs`, then
ssh as root to that address works (`ROOT` key of the lab
`authorized_keys`).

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
| 7.6 | Runner + eth0 | `rc-service gt-be98-drivers status`; `ip -br link`; `ethtool rnr0`; `dhcpcd -U rnr0` | `rnr0` only; link at the partner's speed (10G/5G/2.5G/1G); an address; `iperf3 -c <pc>` both ways |
| gate | ⛔**the 67263 gate** | step 2's `Raise from` / `67263` check | no such line on stock. Otherwise stop here: `gt-be98-wifi` stays stopped (it is off by default in this image) and `bca_pcie_ipc` is not loaded |
| 7.7 | the 5 GHz radio enumerates | `ls /sys/bus/pci/devices/`; `cat /sys/bus/pci/devices/0001:01:00.0/{vendor,device}` | domain 1 only; `0x14e4 0x6716` |
| 7.8 | the Wi-Fi driver picks the RT-BE86U table | `rc-service gt-be98-wifi start` (or `modprobe bca_pcie_ipc`); `dmesg \| grep -E 'bca: board\|devpath prefix'` | `bca: board RT-BE86U (asus,rt-be86u), board data brcm/bca/RT-BE86U.nvm`; `devpath prefix '1:' (PCIe domain 1)` |
| 7.9 | the radio | `ip -br link \| grep bcawl`; `iw phy` | `bcawl1` only; bands: 5 GHz only (36..165), no 6 GHz, no 2.4 GHz |
| 7.9b | the regulatory database binds (our pinned firmware's CLM with the driver's E0/101) | `dmesg \| grep -iE 'clm\|ccode'`; `iw reg get`; `iw phy \| grep -c 'MHz \['` | a CLM version is logged, no `-14` on CLM queries, the 5 GHz channel list is not empty |
| 7.9c | the firmware heap anchors the driver hard-codes | `dmesg \| grep -E 'dev=\[\[0xea76c\]'`; the driver's debugfs `health` | `[0xea76c]` points at the 0x2502c0 structure (as on the GT-BE98) and `[0xeb338]` is non-zero; otherwise stop the Wi-Fi and report (`docs/RT-BE86U-FIRMWARE.md` §1.6) |
| 7.10 | a scan | `iw dev bcawl1 scan \| grep -E 'SSID\|freq'` | the GT-BE98's 5 GHz BSSes are seen |

## 8. The 4-address link and two VLAN networks

The leaf design is `docs/MESH-BACKHAUL-DESIGN.md` (built and passed on two
GT-BE98 radios, lane sta4addr): the root's hidden backhaul BSS on its `5gl`
radio, the RT-BE86U's station `repeater=multiap trunk=1`, every VLAN
network carried on `bhs.<vid>`, management on `mgmt_vid`.

1. GT-BE98 (root): apply the prepared list (step 0.5): `backhaul=5gl`, the
   two VLAN networks (e.g. the user LAN and the server LAN).
2. RT-BE86U (leaf), `/etc/conf.d/gt-be98-wifi` (`WIFI_RADIO_DEVS` is
   already `5gl=bcawl1` on this board) and its network list:

   ```
   station=5gl enabled=1 ssid=<backhaul ssid> security=sae passphrase=<...> repeater=multiap trunk=1 carry=<vid-a>,<vid-b> mgmt_vid=<vid-a>
   ```

   `rc-service gt-be98-wifi restart`.
3. Checks: `wpa_cli -p /run/wpa_supplicant -i bcawl1 status` (COMPLETED,
   the root's backhaul BSSID); `iw dev bcawl1 info` (4addr on);
   `ip -d link show type vlan` (`bhs.<vid-a>`, `bhs.<vid-b>`);
   `bridge link` (each bridge has its `bhs.<vid>`); the leaf's management
   address on `bhm0` from the root's DHCP on `<vid-a>`; ping the root's
   gateway of each VLAN from a port of each bridge; `iperf3` over the link.
   On the root: the AP_VLAN of the leaf exists, `bridge link` shows it in
   both VLANs' bridges.
4. ⚠**The wired side is the open question** (below): the RT-BE86U's only
   working Ethernet port today is `rnr0`, and the OS treats `rnr0` as the
   uplink and management port (gt-be98-lan and gt-be98-netguard refuse it
   as a LAN port). So day 1 proves the link and the two networks up to
   the leaf's bridges; the desktop and its IPMI cannot be attached to them
   until either decision below is taken.

## After day 1: before a release on this board

- **Its own dongle firmware**: the RT-BE86U's 6726b0 build (the GR image of
  `docs/RT-BE86U-FIRMWARE.md`, same GPL tree commit as our pin): its own CLM
  (regulatory tables for its antennas) and the 67263 AVS disable. Driver
  work: find the ADDBA patch site by its 10-byte signature instead of the
  fixed offset (0xEFF10 in our pin, 0xEFF78 in GR), `BCA_FW_ROM_HI` 0xad4000,
  a per-board firmware file name in the board table (as the `.nvm` today),
  then re-run the CLM and heap-anchor checks (7.9b, 7.9c). Its package line
  is in the firmware lane's draft, commented out until then.
- **A "67263" unit**: the voltage step (`RT-BE86U-67263-VSTEP-DESIGN.md`),
  on top of the GR firmware.
- **The four 2.5G jacks**: the quad PHY is a BCM54904EL "Kauai"
  (`docs/RT-BE86U-FIRMWARE.md` §3). It needs `kauai_a0_firmware.bin`
  (sha256 `0e394670...`, pinned in the firmware lane's draft package as
  `brcm/bcm54904el-kauai-a0.bin`), loaded by the host at every boot with the
  package-wide sequence of the public `phy_drv_ext3.c` (`load_kauai`), then
  per port `CMD_SET_USXGMII` (data3 = 0x100); plus the Runner's port@8..10
  and the SerDes 10G-QXGMII programming (`merlin16_shortfin_config.c`, the
  same SerDes image). A `bcm84881.c` relative in mainline. L-XL, not day 1.
- NAND: once step 2's layout is recorded and equal to the GT-BE98's, allow
  `NAND=rw-jffs` for this board (post-image.sh) and boot from vol 4.

## 9. Recovery

In order, each only if the previous did not bring stock back:

1. **Wait.** A kernel that hangs or panics: stock within ~2 minutes (the
   U-Boot-armed watchdog). Userspace up but unreachable: stock within ~10
   minutes (`gt-be98-watchdog` stops petting after 300 s unhealthy).
2. **`reboot`** from our OS (ssh, or telnet on the lifeline): stock.
3. **Power cycle**: a cold start always boots the committed slot (stock).
4. **Read the post-code** on stock: `devmem 0xff802628 32`, top byte, decoded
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

- `bcm_bootstate +1` (commit slot 1), or write bits [23:0] of `0xff802628`;
- flash slot 2, the metadata volumes or the loader partition;
- build an RT-BE86U image with `NAND` other than `off` (post-image refuses)
  until step 2's layout is confirmed equal to the GT-BE98's and recorded;
- run anything written for the GT-BE98's GPIOs on this board (its LED map:
  GPIO 43 = the GT-BE98's red WAN LED = this board's 2.4 GHz radio supply;
  the RT-BE86U image installs no LED service);
- use a GT-BE98 flash kit on it (the helper refuses: board id), or update
  stock while slot 1 holds our OS without re-running step 5's `status`.

## Open questions (owner)

1. **The leaf's wired port.** The bridge box's desktop and IPMI need a wired
   port in the two VLAN networks. Today only `rnr0` works on this board,
   and the OS reserves `rnr0` as uplink/management. Either (A) a leaf mode
   in which `rnr0` is a LAN port (access, or an 802.1Q trunk to a small
   switch / the desktop's VLAN-aware NIC; the management address stays on
   `mgmt_vid` over the Wi-Fi): an OS change in gt-be98-lan / gt-be98-netguard
   / gt-be98-wifi (the leaf bridges `rnr0.<vid>` beside `bhs.<vid>`), M; or
   (B) the four 2.5G jacks first (Runner port@8..10 + 10G-QXGMII + a quad
   PHY driver), L-XL. Which one?
2. Which network carries the IPMI (server LAN) and which the desktop, and
   is the IPMI on its own jack or shared with the desktop's NIC (NC-SI)?
   That decides access vs trunk on the leaf port.
3. The stock version on the unit: update it to 39444 (our build inputs)
   in step 4 even if it already runs from slot 2?
4. A "67263" unit (step 2): stop at 5 GHz until the voltage step and the
   RT-BE86U firmware build are in, or accept running it on 5 GHz without
   them? (This runbook says stop.)
5. The day-1 rootfs comes over the USB lifeline (the image cannot use NAND
   yet). Is a PC with DHCP + HTTP on the adapter fine, or should the
   lifeline host be the lab's (its address then goes into a lab image)?
