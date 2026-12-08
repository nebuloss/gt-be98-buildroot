# The board descriptor: board support as data (2026-12-08)

Every difference between the boards the OS runs on (the GT-BE98, the
RT-BE86U, next the GT-BE19000) is meant to be a **value in one file per board**:
`package/gt-be98-os/src/board/<board, lower case>/board.conf`. The image installs
it as `/etc/gt-be98-board.conf`.

Who reads it:
- **the OS tools**: `gt-be98-board get KEY`, or the tool's own `board_val`;
- **the build**: `post-image.sh`, `gt-be98-os.mk`, and the open-ethernet and
  vendor-firmware packages;
- **the web UI**.

A tool whose key is absent (no descriptor: the offline tests, an older image)
uses the GT-BE98's value. The GT-BE98's descriptor therefore states those
defaults, and changes nothing (proved below).

## The board directory

| file | what | used by |
|---|---|---|
| `board.conf` | the descriptor (keys below) | the OS, the build, the web UI |
| `firmware.list` | the board's own vendor files: `<when> <group>:<src>:<dst>:<sha256>`, `<when>` = `always` or `board-fw` (the board's own Wi-Fi build option) | `gt-be98-vendor-firmware.mk` |
| `os.dtsi` (`BOOT_DTSI`) | the OS's own device-tree nodes added to the board dts (GT-BE98: the WPS button) | `post-image.sh` |
| `conf.d/<file>` | `KEY=value` lines merged into `/etc/conf.d/<file>`: each replaces the file's first `KEY=` line or is appended; comments are not copied | `board-apply.sh` |
| `rootfs/...` | files installed as they are (0644; 0600 under `etc/hostapd/`) | `board-apply.sh` |

`board-apply.sh` (target-finalize, before `apply-local-conf.sh`) applies them. It
also links the descriptor's `OS_SERVICES` into the default runlevel. The GT-BE98
directory has only `board.conf`, `firmware.list` and `os.dtsi`, so its target
gains `/etc/gt-be98-board.conf` and nothing else (`test/gt-be98-board-test.sh`).

## Keys

Format: `KEY="value"` (or `KEY=value`), one per line, the last one wins. Parsed,
never sourced. Values contain only `[A-Za-z0-9 =:,._+-]`. Every key must be
present, empty if none. `gt-be98-board check` enforces the format and the
consistency rules below, and so do the build (`board-apply.sh`) and the test.

| key | GT-BE98 | RT-BE86U | read by |
|---|---|---|---|
| `BOARD`, `BOARD_NAME`, `BOARD_SOC` | GT-BE98 … | RT-BE86U … | post-image (must equal the Config.in board), web UI |
| `BOARD_COMPATIBLE` | `asus,gt-be98` | `asus,rt-be86u` | board-check.py: must be in the OS dtb's root compatible; selects the driver's board row |
| `WIFI_RADIOS` | `2g=bcawl3 5gl=bcawl0 5gh=bcawl1 6g=bcawl2` | `5gl=bcawl1` | gt-be98-wifi (the generator's `-d`, radio MACs, BSS limit, beacon protection, 6 GHz top), gt-be98-wifi-gen (default), gt-be98-rfscan, gt-be98-capture, web UI (the bands the board has); board-check.py vs the driver row |
| `WIFI_MLO_MEMBERS`, `WIFI_MLO_3RD` | `bcawl2 bcawl1`, `bcawl3` | empty | gt-be98-wifi `members_up`, gt-be98-wifi-reprobe; board-check.py |
| `ETH_PORTS` | `rnr0 rnr1 rnr2 rnr3` | `rnr0 rnr3 rnr4 rnr5 rnr6` | gt-be98-l2 (`valid_wired`) |
| `ETH_TRUNK_PORTS` | = ETH_PORTS | = ETH_PORTS | gt-be98-wifi, gt-be98-l2 (`valid_trunk`), gt-be98-wan (WAN_PORT) |
| `ETH_BARE_PORTS` | `rnr2 rnr3` | `rnr3 rnr4 rnr5 rnr6` | gt-be98-lan (the `LAN_PORT_<port>` profiles) |
| `ETH_SWITCH_PORT`, `ETH_SWITCH_JACKS` | `rnr1`, `4 5 6 7` | empty | web UI; check rules |
| `ETH_LABELS` | empty (the web UI's own "1G port", "10G port") | `rnr6=Jack_1 rnr5=Jack_2 rnr4=Jack_3 rnr3=Jack_4` | web UI (bare ports, panel order, "_" = space); check: labelled ports are bare ports |
| `LED_WIFI`, `LED_WAN`, `LED_LAN_LINK`, `LED_LAN_ACTIVITY` | the gt-be98-leds defaults | `bcawl1`, empty ×3 | gt-be98-leds (defaults; `/etc/conf.d/gt-be98-leds` overrides) |
| `BUTTONS_INPUT`, `BUTTONS` | `gpio-keys-polled`, `wps` | `keys`, `wps led reset` | gt-be98-buttons; post-image (a dtb gpio-keys node when BUTTONS is set) |
| `OS_SERVICES` | empty | `gt-be98-wifi` | board-apply.sh |
| `BOOT_DTS`, `BOOT_DTSI` | `gt-be98-mlboot.dts`, `os.dtsi` | `rt-be86u-mlboot.dts`, empty | post-image |
| `BOOT_MPM_SIZE`, `BOOT_MKBOOTFS_BOARD` | `0x10000000`, empty | `0x8000000`, `RT-BE86U` | post-image |
| `BOOT_NAND_IMAGE_SIZE`, `BOOT_NAND_RW` | `0xfd00000`, `1` | `0x3fe00000`, `0` | post-image |
| `BOOT_KERNEL_SERIES` | empty | `series.rtbe86u` | gt-be98-open-ethernet.mk |

Check rules:
- bands are 2g, 5gl, 5gh or 6g, each once; netdevs are `bcawl<digit>`, each once;
- MLO members: none, or two radios of WIFI_RADIOS; WIFI_MLO_3RD needs them;
- trunk, bare, switch and LED ports are ports of ETH_PORTS, and a bare port is never the switch port;
- switch jacks exist if and only if a switch port does;
- buttons are among wps, led and reset, and need BUTTONS_INPUT;
- BOOT_NAND_RW is 0 or 1, and the sizes are hex.

## Adding a board

1. `src/board/<board>/`: `board.conf` (check it with `gt-be98-board -f … check`), `firmware.list`, optional `os.dtsi`, `conf.d/`, `rootfs/`.
2. A `Config.in` choice entry (Kconfig cannot list a directory) and a `configs/<board>_mainline_defconfig`.
3. Outside buildroot, the two places that cannot read the descriptor:
   - the board dts in open-ethernet `tools/mainline-boot`, and `mkbootfs.py --board`;
   - the Wi-Fi driver's row in open-wifi `driver/bca_board.c`.

   `board-check.py`, run by post-image, refuses an image whose descriptor disagrees with either: the dtb root compatible, the driver row's radios, MLO pair and netdev names.
4. The web UI needs no change for a board whose differences are all keys above.

## Inventory: what was hard-coded, where it is now

| place | before | now |
|---|---|---|
| gt-be98-wifi: radio map (4 loops + the generator's `-d`) | `${WIFI_RADIO_DEVS:-2g=bcawl3 …}`; RT-BE86U by a sed of conf.d | WIFI_RADIO_DEVS, else `WIFI_RADIOS` |
| gt-be98-wifi: MLO members `members_up` | bcawl1/bcawl2/bcawl3 literal | `WIFI_MLO_MEMBERS`, `WIFI_MLO_3RD` |
| gt-be98-wifi, gt-be98-l2, gt-be98-wan: trunk / WAN port | `rnr[0-3]` + `rnr[4-6]` if present | `ETH_TRUNK_PORTS` (no descriptor: as before) |
| gt-be98-l2 `valid_wired` | `rnr[1-6]` | and in `ETH_PORTS` |
| gt-be98-lan `BARE_PORTS` | `rnr2 … rnr6` (union of both boards) | `ETH_BARE_PORTS` |
| gt-be98-wifi-gen default `-d` | literal | `WIFI_RADIOS`, else literal |
| gt-be98-rfscan, gt-be98-capture `band_dev` | conf.d / literal | + `WIFI_RADIOS` |
| gt-be98-wifi-reprobe `mlo_build`, `mlo_check` | bcawl2/1/3 | `WIFI_MLO_*` |
| gt-be98-leds defaults | literal GT-BE98 | `LED_*` |
| gt-be98-buttons | two tools: dev-int's C daemon (GT-BE98 WPS, by key capability) and the RT-BE86U shell tool (by node name "keys") | one shell tool: `BUTTONS_INPUT`, `BUTTONS`; WPS = dev-int's semantics (press, 3 s guard, `gt-be98-wps button`, detached) |
| gt-be98-os.mk board finalize | an RT-BE86U-only block of seds and installs | `board-apply.sh` for every board |
| post-image board case | `case $BOARD` with literals; **the GT-BE98's WPS gpio-keys node (GPIO 12) was added to every board's dtb, the RT-BE86U's included** (a merge of dev-int's WPS button and the RT-BE86U branch) | `BOOT_*` + the board's `os.dtsi` (only the GT-BE98's has the WPS node) |
| gt-be98-open-ethernet.mk board series | `ifeq RT_BE86U` | `BOOT_KERNEL_SERIES` |
| gt-be98-vendor-firmware.mk | `ifeq RT_BE86U … else …` | `firmware.list` |
| web UI board tables | Go tables keyed by the release file's board line | the descriptor (web UI `wu-boardconf-2026-12-08` 0a7383b; the tables stay as the no-descriptor fallback) |
| web UI firmware upload check | the image must contain the string "GT-BE98" | the image's FIT `description` must equal this board's `BOARD` exactly (web UI 0a7383b; stock-firmware flasher path) |

Still hard-coded, and why:
- **gt-be98-netguard** covers the union rnr0..rnr6 with fixed per-port nft counters. "rnr1 = the switch uplink, never bare" is GT-BE98 (and GT-BE19000) semantics; the RT-BE86U has no rnr1. It is the last line of defence, and data-driving its ruleset needs its own selftest pass. A board with a port beyond rnr6, or a switch on another port, needs a netguard change first.
- **gt-be98-lan `detect-status`** has the switch jacks fixed at 4..7 on rnr1. It is the same on both GT boards.
- **The generator's band model**: one radio per band, with a 5 GHz split into 5gl and 5gh, and the MLO pair being 5gh + 6g. A whole-band 5 GHz radio is called "5gl" (RT-BE86U, no MLO). A board whose whole-band 5 GHz radio is an MLO member (GT-BE19000), or that has two 6 GHz radios (GT-BE98 Pro), needs generator work, not just data.
- **The driver's board table** (open-wifi `bca_board.c`, C, keyed by the dtb compatible) must exist at probe, before any file. `board-check.py` keeps it and the descriptor in step (post-image, with the built driver source: GT-BE98 and RT-BE86U rows).
- **The board dts and mkbootfs `--board`** live in open-ethernet. post-image checks the compatible.
- **`Config.in` / defconfigs**: Kconfig needs one entry per board.

## Proof: GT-BE98 unchanged

`test/gt-be98-board-identity.sh OLD_GENERATOR` records every generator call that
`test/gt-be98-wifi-gen-test.sh` makes, plus the shipped `networks.conf.example`:
the argument list, the input files and the `GT_BE98_*` environment. It then
replays each case through the old generator and the new one, three ways:

- (a) no descriptor;
- (b) the GT-BE98 descriptor;
- (c) (b) plus the `-d` the Wi-Fi service now passes from the descriptor.

It compares rc, stdout, stderr, the output directory and the slots file byte for
byte.

**Result, 2026-12-08:** the old generator is that of the merge commit
`594f782`, the tree before the descriptor. 2329 cases, 0 mismatches in all three
ways (2325 cases got the added `-d`).

Positive control: a mutant generator with bcawl0 and bcawl1 swapped in its
default map, on the first 60 cases, gives 28 mismatches in way (a) and none in
(b)/(c), where the descriptor supplies the map. So the harness sees a change,
and the descriptor carries the map.

```
git show 594f782:package/gt-be98-os/src/sbin/gt-be98-wifi-gen > /tmp/old-gen
bash package/gt-be98-os/test/gt-be98-board-identity.sh /tmp/old-gen /tmp/ident
```

Two more proofs:
- `test/gt-be98-board-test.sh`:
  - the GT-BE98 descriptor's values equal the tools' built-in defaults;
  - `board-apply.sh` adds only `/etc/gt-be98-board.conf` to a GT-BE98 target;
  - the RT-BE86U target equals the old finalize: the LED map, 0600 network list, LAN_PORT_rnr3 in place, rnr4..6 appended, WIFI_NETWORKS, the Wi-Fi runlevel link.
- The firmware lists the vendor-firmware package resolves are the same as before for both boards (make-level check, same order).

## GT-BE19000 (draft descriptor, `src/board/gt-be19000/`)

Read from the GT-BE19000's own files in the official 3.0.0.6.102_39575 image:
`fdt_GT-BE19000`, `GT-BE19000.nvm`, and its `rc`. Static analysis, no box.

Overall it is a GT-BE98 without the 5 GHz-low radio (PCIe dom0 disabled, no `1:`
nvram block). The same as on the GT-BE98:
- the Ethernet port blocks (rnr0 10G xphy, rnr1 RTL8372, rnr2 gphy1, rnr3 BCM84891L) and the rc eth nvram;
- the buttons (WPS GPIO 12, reset 13, boost 10, all active low);
- the DDR memcfg (2 GiB [inferred]);
- the pwr, lan, 10g and wan LEDs and the 3 RGB groups;
- USB, no fan;
- the MLO pair (6 GHz dom1 + 5 GHz dom3).

Different:
- the RTL8372 reset is on GPIO 52 (14 on the GT-BE98);
- a WPS LED on GPIO 53 (active high);
- a 4th RGB group;
- an ICP-201xx pressure sensor on i2c1 (GPIO 14/15);
- sdhci disabled;
- the stock wlN order: wl0 2.4, wl1 5, wl2 6.

To be a board, it still needs:
1. **The open-ethernet `gt-be19000-mlboot.dts`**: the GT-BE98's with dom0 off, the switch reset on GPIO 52 and i2c1. Also the `mkbootfs.py --board GT-BE19000` FIT configuration.
2. **An open-wifi board row** (compatible `asus,gt-be19000`, `brcm/bca/GT-BE19000.nvm`): dom0 NONE; dom1 6G block '2' unit 2 MLO 0; dom2 2G '3' unit 3; dom3 5G_HI '4' unit 1 MLO 1. This keeps the GT-BE98's netdev names (bcawl2/3/1), not stock's wl order.
3. **The whole-band 5 GHz radio as an MLO member**: today "5gh" (36-64 unused). The generator and the driver's band policy decide this.
4. **On the box**:
   - the NAND layout (no env file in the image: 256 MiB assumed);
   - the front-panel label map (taken to be the GT-BE98's).
