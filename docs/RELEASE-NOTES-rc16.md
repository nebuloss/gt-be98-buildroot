# GT-BE98 mainline OS 1.0-rc16 - release notes

Date: 2026-12-07 · Status: **release candidate 16**, tagged `gt-be98-rc16`.

Evidence is named by the orchestrator's queue (`qNNN`). The run directories
stay on the orchestrator's machine and are not in this repository.

RC16 is a **feature release** on top of RC15.1. Its headline is Wi-Fi 7
**MLO (multi-link operation)**. It is also the first release built entirely
on the new clean build host from original, verified sources, with ASUS's
official bootloader.

## New

- **Wi-Fi 7 MLO.** One network can run on 6 GHz and 5 GHz-high at once, so a
  Wi-Fi 7 client uses both links together. It is configured in the web UI
  (WPA3-SAE only). Without an MLO network the box behaves as before: the image
  ships one MLO-capable driver.
  - The MLO group is 6 GHz + 5 GHz-high only. 2.4 GHz is an independent radio:
    it can be switched off, scheduled, used for a Wi-Fi client or monitoring
    while MLO is on.
- **Wi-Fi client (4-address) uplink** in the OS, carrying several networks over
  one link (for a second box used as a bridge). Not yet in the web UI.
- **Channel / width validation.** The OS refuses a channel and width the
  country's rules cannot form (for example 5 GHz channel 132 at 80 MHz in DE,
  which needs channel 144) before saving, with a message naming the widest
  valid width. A setting saved before this release is narrowed automatically
  instead of leaving the radio down.
- **Official ASUS ATF and U-Boot** (from stock firmware 3.0.0.6.102_39274) in
  the boot image, replacing the bootloader taken from a locally built Merlin
  image in RC1–RC15.1.

## Fixed (found while making MLO production-ready)

- The 6 GHz radio's microcode died when unsolicited broadcast probe responses
  ran with an MLO group (they are now off on 6 GHz while an MLO network exists,
  and the driver refuses them once an MLO group was set up).
- A radar check (DFS CAC) on 5 GHz-high could be lost when an MLO group restart
  happened during it, leaving 5 GHz-high silent (CYCLE-CAC-ABORT, CAC-RERUN).
- An MLO group restart disconnected the clients of every radio after an idle
  radio was misjudged (CYCLE-IDLE-MEMBER); it now only touches the radios it
  restarts.
- After an MLO network was deleted, deleting a later plain 6 GHz network made
  the 5 GHz-high firmware crash; deleting the last MLO network now fully
  restarts Wi-Fi, which clears the firmware's MLO state.
- The driver read the "radio is up" state with the wrong firmware command
  (WLC-GET-UP-162).
- A dead MLO member radio is no longer rebound in a loop, and the OS reloads the
  driver itself if a radio vanishes.

## Images

| File | sha256 |
|---|---|
| `rootfs.squashfs` | `ce4e273db6463d548961dc721ed6707624e1bc2713201389fc3f05a0d8cfab41` |
| `ml-bootfs.itb` | `41e76d495c25028ae46425d98ee3b6e0107e0e2b65c165aea5b4ea95e5a89863` |

Build id (DT): `20261207T122030Z-cc138bed6861-rw-jffs`

Built with `RELEASE=1` (`WIFI_MLO=1`) from `br-rc16-2026-12-07` `e1b83feb`.
Later commits of that branch change only `docs/`. Inputs: Buildroot 2026.08
(signature checked), vendor firmware from ASUS's official download and the
public GPL tree (each file sha256-pinned), every repository cloned from GitHub.

- **Release check:** `release-check.sh` PASS (selftest 21/21) with the exact lab
  values (addresses, user and host names, the lab web UI hash and rootfs URL).
- **Driver identity:** in-image `bca_pcie_ipc.ko` `cdb5e6d5` = the accepted lab
  image's `09f0b562` by `kocmp` (34/37 sections identical, the rest differ only
  by the build path); the lab image's module rebuilds byte for byte from
  open-wifi `b1572415`.
- **Code gates:** open-wifi `b1572415` vs RC15.1 GREEN on every arm (Linux 7.2,
  7.3 and the vendor 4.19 builds, the QEMU boot gate), with declarations.
- **Leak gate:** 0 on every changed branch.

## Tested (lab image imgint17j = the same sources, lab keys)

- q514 acceptance: MLO through the web UI with a two-link client and 0
  firmware deaths; fixed primary channels; WPA3 PMKSA reconnect; WPA3/PMF
  disconnect on 6 and 5 GHz; driver load/unload; Wi-Fi stop/restore;
  performance with no regression and no dip; 30-minute soak with flat memory;
  the MLO-delete / 6 GHz-delete crash sequence with no crash.
- q515: three more MLO create / join / delete cycles, 0 deaths.
- q509: the CAC re-run fix 3/3 (the previous driver stuck 2/2); q508 r5e: a
  6 GHz client kept through a 5 GHz radar check end with 0 disconnections.
- q516: release-image phases: first boot 16/16, a watched reboot into the release slot (booted on attempt 1, 78 s), second boot 6/6 (host keys kept, web UI still configured, login works), 0 failures.

## Known limits

- MLO speed gains are not measured here: the bench client is single-link and
  the wired test port is 1 Gbit/s.
- The Wi-Fi client uplink and a web UI redesign are not in the web UI yet.
- A failed apply for reasons other than an invalid channel can still leave a
  radio down until a valid setting is saved (restore-last-good is planned).
