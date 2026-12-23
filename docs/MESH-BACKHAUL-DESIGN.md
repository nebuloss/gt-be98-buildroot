# Wi-Fi mesh / Multi-AP backhaul: design and feasibility (Phase A, for owner review)

Status: DESIGN ONLY. No code, no box run. Base: buildroot `br-routed-gw-2026-11-17` 7e62e5e,
open-wifi main 55013e13 (the repeater code is unchanged since a8860aec), web UI
`wu-gateway-2026-11-17-r` e4315be.

Goal (owner, 11-17): a second GT-BE98, or another AP, extends the network over Wi-Fi, like stock's
AiMesh / EasyMesh. The leaf box serves the same SSIDs and carries every VLAN network.

Tags: **[READ]** read in code, firmware strings or a box log, cited. **[MEAS]** measured on the box,
run cited. **[HYP]** an inference an arm still has to settle. **[PROPOSAL]** design.

---

## 0. Summary

1. **Most of the radio half exists and has passed on silicon.** The repeater lane (11-03..11-05)
   landed both ends of a 4-address link in the driver and a device-SME Multi-AP patch in hostapd.
   The same-box loop (box station on one radio, box backhaul AP on another, a client behind the
   station) passed ping 20/20 on 11-05 [MEAS `1105-0152-repeater-rl2b`]. The OS can already be the
   *leaf* of ONE untagged network (`repeater=4addr|multiap` + `repeated=1`).
2. **What is missing is mostly OS work:**
   - the root side: no way to configure a backhaul BSS (`wds=` is refused, `feature wds 0`);
   - VLAN trunking across the link: the leaf carries one untagged network, never a trunk;
   - re-serving every network on the leaf.
3. **Driver gaps that matter for a product backhaul:**
   - the AP_VLAN drops frames on a busy ring instead of applying back-pressure (a throughput
     problem under TCP load);
   - nobody has measured 802.1Q-tagged frames, a backhaul BSS on a secondary bsscfg, SAE, 6 GHz, or
     throughput;
   - nothing has re-run the loop since 11-05.
4. **Recommendation: a static backhaul (Multi-AP backhaul BSS + 802.1Q over the 4-address link),
   configured from the web UI on both boxes. Not prplMesh/EasyMesh for now** (§4). Stock AiMesh
   has the same shape (hidden dedicated backhaul BSS, Broadcom DWDS link, 802.1Q per network) and
   ASUS does not ship EasyMesh on BE models (§2.4).
5. **The RT-BE92U as Media Bridge** becomes a Broadcom `wet` (MAC-NAT) + `dwds` client. Against
   our AP it should be a single 3-address station for one network. That needs no change and is no
   mesh leaf; in AP mode it can test our station half (§1.4, M7/M8).
6. **The PVE MT7925 cannot test this.** Its Linux driver clears both 4-address wiphy flags (§5).
   The RTL8188 can be a third-party 4-address backhaul station (2.4 GHz only), and the box can loop
   to itself across radios. Together they cover every root-side and OS cell before a second box exists.

---

## 1. The minimal useful feature

### 1.1 Topology [PROPOSAL]

```
   ROOT box (gateway, wired uplink)                       LEAF box (no wired uplink)
   brwifi<N> per network ── rnr0.<vid> (wired trunk)      brwifi<N> per network
        │                                                       │
        └── bh<k>.<vid> ── AP_VLAN bcawlX.staA  ~~~ air ~~~  bcawlY (4addr STA) ── bhs.<vid> ──┘
                           (hostapd wds_sta, created         (wpa_supplicant
                            at the backhaul STA's assoc)       multi_ap_backhaul_sta=1)
   backhaul BSS: hidden, multi_ap=1, SAE/WPA2, 5 GHz (non-DFS) or 6 GHz
   fronthaul BSSes: every network's SSID             fronthaul BSSes: the SAME SSIDs/security
```

- **One backhaul link = one 4-address station** on the leaf, joined to a dedicated **backhaul BSS**
  on the root. The link is a Linux trunk port at each end:
  - on the root, the AP_VLAN `<bss>.sta<aid>` that hostapd creates at the association;
  - on the leaf, the 4-address station netdev.
- **Every network crosses the link as an 802.1Q VLAN**, `<port>.<vid>`. This is the same model as
  the wired trunk `rnr0.<vid>` that `gt-be98-l2` already builds (`sbin/gt-be98-l2:11-17`). The
  management network crosses untagged, so the leaf gets its management address from the root by DHCP.
- **Gateway (routed) networks** have no VLAN on the wire today (`gt-be98-l2` state `trunk -`). On the
  link each one takes a *backhaul VID*: its configured VID if it has one, else one the root allocates.
  The VID map is part of the leaf's configuration. The leaf bridges it and never routes it: the root
  stays the gateway, DHCP server and firewall.
- **The leaf serves the same SSIDs:** every network's `bands=` on the leaf, in its local
  `brwifi<N>`. A network's leaf bridge has exactly one uplink, `bhs.<vid>`, in place of
  `rnr0.<vid>`. Wired jacks on the leaf (`rnr1..rnr3` access ports) join the same bridges, so a
  wired device behind the leaf works too.
- **[11-27, lane sta4addr, G-B1] A network with no SSID crosses too.** Until 11-27 a leaf carried only the
  VLANs of the SSIDs it re-serves, so a wired-only network of the root (a server LAN) never reached the
  leaf. The station key `carry=V[,V...]` (trunk=1 only) lists VLANs the trunk ALSO carries: each one not
  already carried by an SSID gets a bridge with no BSS (the `-L` network object's, else
  `brwifi<200000+V>`), plan line `carry <vid> <bridge>`, on `bhs.<V>` like the others; the leaf's jacks
  join it by VID. A leaf with `carry=` and no network block is a pure bridge (no Wi-Fi of its own,
  G-B3: the web UI's leaf setting). `mgmt_vid=` may name a carry VLAN. `-F`: `feature mesh_carry 1`.
- **Loop rule:** a leaf never has both a wired trunk and a backhaul trunk for one VID. netguard
  already refuses a trunk VLAN in a repeater bridge (`sbin/gt-be98-netguard:313-314`). The same guard
  generalises to "one uplink per network bridge".

### 1.2 Why 4-address + 802.1Q, not the alternatives

| option | carries VLANs | works with our driver today | interop | verdict |
|---|---|---|---|---|
| 4-address (Multi-AP backhaul BSS) + 802.1Q sub-interfaces | yes: Linux tags | both halves built and passed (untagged) | any hostapd/mac80211 Multi-AP peer; EasyMesh R2 frames are also 802.1Q on the backhaul | **chosen** |
| One 4-address link per network (one backhaul STA per VLAN) | yes, by multiplying links | each link needs a STA vif; the leaf has one STA per radio | none needed | wasteful: N associations, N times the airtime overhead |
| 3-address station + routed networks (exists: `routed=`) | no (L3 behind NAT) | yes | any AP | already shipped for "Wi-Fi WAN". Not a mesh: separate subnets, no roaming |
| Proxy-STA / MAC-NAT (Broadcom psta / wet) | no | firmware has `wet_enab`; no proxy-STA iovar in our dongle image (its `psta` strings are the MLO per-STA profile) [READ] | stock-only | only relevant to interop with a stock ASUS client (§1.4) |
| 802.11s mesh | yes | firmware has no 802.11s path [READ: no HWMP / mesh-path strings; `MESH` appears only in ucode symbol names] | mac80211 mesh | not possible on a FullMAC dongle |

### 1.3 Scope of the minimal feature

- One root and one leaf, one backhaul hop. A chain (leaf of a leaf) needs nothing new in the
  driver; it is deferred to make the OS rules simpler.
- Static configuration on both boxes. The backhaul SSID and key are generated on the root and
  copied to the leaf by hand (web UI export/import) or by WPS. No controller.
- Roaming between root and leaf stays plain 802.11 roaming: same SSID and key, same VLAN. 802.11k
  neighbour lists and 802.11v steering already exist per box (`sbin/gt-be98-wifi-steer`). Across
  boxes they need the other box's neighbour entries, which is phase C.
- Out of scope: backhaul band switching, multiple uplinks, airtime-based topology optimisation.

### 1.4 The RT-BE92U (owner's planned Media Bridge client)

Stock ASUS firmware (§2.4) puts a Media Bridge's radio in Broadcom `wet` (MAC-NAT) mode with `dwds=1`.
It never uses proxy STA on HND builds, and it never sends a Multi-AP element.

- **Against our AP as it is today** (no DWDS on the AP bsscfg) the BE92U should fall back to one
  3-address station with MAC-NAT. Its wired devices then sit in the network of the SSID it joined.
  That needs no change from us [HYP: the fallback is inferred from the closed `wl` driver; arm M7
  reads it].
- **It will not trigger our root half.** hostapd arms a link only for a Multi-AP backhaul station.
- **It carries one network, untagged, never a trunk.** It is a useful Broadcom peer for tests (M7, M8),
  not a leaf of this mesh.
- A true DWDS link with a stock ASUS box (AiMesh-style) is possible in principle: both firmwares have
  DWDS. It needs a second driver mode in which the firmware creates the per-peer link itself
  (`dwds=1` on the AP bsscfg) and the driver makes the per-link netdev from `WLC_E_IF` (stock's
  `wds<u>.<b>.<n>`). That is option 2 of open-wifi STA-WDS §3, deferred to phase C (D-MESH8).

---

## 2. Driver and firmware: what exists, with evidence

### 2.1 Root half (AP side of the link): built, passed untagged

| piece | where | evidence |
|---|---|---|
| hostapd device-SME Multi-AP: `check_multi_ap()` in `hostapd_notif_assoc`, Multi-AP element in the association response, `hostapd_set_wds_sta()` for a backhaul STA on a `multi_ap=1` + `wds_sta=1` BSS, spurious class-3 registration | `board/gt-be98-mainline/patches/hostapd/0001-device-sme-multi-ap-wds-sta.patch` | [MEAS] A1 PASS 11-05 (`1104-2244`/`1105-0019` arms, image #27) |
| `WIPHY_FLAG_4ADDR_AP` and AP_VLAN as a software iftype | open-wifi `driver/bca_cfg80211.c:1521-1522` | nl80211 lets hostapd create `<bss>.sta<aid>` |
| AP_VLAN netdev (no firmware bsscfg; the link's L2 port) | `driver/bca_cfg80211_iface.c:367-395` | [MEAS] A1B: bridge learned the peer on `bcawl3.sta0` |
| `struct bca_wds` per radio, OO lifecycle, ≤ 8 links per radio (`BCA_WDS_MAX`) | `driver/bca_wds.{h,c}`, `bca_wds.h:92` | debugfs `bca/domN/wds` |
| arm = `dwds_config {enable 1, mode 0, ea}` at `.change_station(params->vlan)` | `bca_wds.c`, `bca_iovars.def:155` | [MEAS] A0b: WLC_E_IF add role WDS, new rte ifidx, ping 10/10; without it every 4-address data frame is dropped (A0-DROP) |
| RX on the link's rte ifidx goes up its AP_VLAN; unicast TX goes on a **link ring set** created on the link's own if_id | `bca_wds_rx_ndev`, `bca_wds_vlan_peer`, `bca_pt_link_get` | [MEAS] A1F PASS-AP-TX-OK: a station *behind* a mac80211 4-address peer 20/20 (it was 0/20 on the peer's if_id-0 ring) |
| End-to-end loop: box STA → box backhaul AP, RTL behind the box's front AP | — | [MEAS] RL2B ping 20/20, `wds.rx_link 36 tx_link 27`, FDB: RTL on `bcawl0.sta0` (`1105-0152-repeater-rl2b/summary.txt`) |

### 2.2 Leaf half (4-address station): built, passed

- `WIPHY_FLAG_4ADDR_STATION` (`bca_cfg80211.c:1512`). The station's nl80211 4addr flag and
  `multi_ap_backhaul_sta` become the firmware's `dwds` / `map=4` / `map_profile`, written in the
  join's core-down window (`bca_iovars.def:151,201-202`; STA-WDS §29-30 on open-wifi main).
- [MEAS] W1 PASS: a Multi-AP backhaul association with the box's own traffic. RL2B: a client's
  foreign SA carried across the link.
- The OS sets 4addr **before** the join and runs `wpa_supplicant -b <bridge>`
  (`sbin/gt-be98-wifi-sta:140-160`), which is what the firmware needs.
- [READ] Plain 4-address without Multi-AP (`repeater=4addr` into a `wds_sta=1` AP) has no trigger on
  our root: the firmware drops the data before the host sees an "unexpected 4-address frame"
  (A0-DROP). **Our root therefore requires a Multi-AP backhaul STA.** Stock instead sets `dwds=1`
  on the AP bsscfg and lets the firmware create each peer's link (§2.4). That mode is unbuilt
  here (§1.4).

### 2.3 Firmware capabilities read from the 6726b0 image [READ, `strings` of `rtecdc.bin`]

- 4-address machinery: `dwds`, `dwds_config`, `wlc_dwds_addsa`, `wds%d.%d.%d` (stock's
  per-link interface name), `wds_type`, `wds_enable`, `wdstimeout`, `wds_wpa_role`, `dwds_lb_filter`.
- Multi-AP R2 (EasyMesh profile 2):
  - `map`, `map_profile`, `map_8021q_settings`;
  - "Trying to set Multi-AP Default 802.1Q Settings on a non Backhaul AP interface";
  - "denied multiap backhaul sta association due to profile 1/2 disallowed";
  - "not allowed for normal sta to join backhaul BSS";
  - "Block Non-MAP STAs feature is only for backhaul BSS".

  ⇒ **the firmware enforces backhaul-BSS admission itself and knows the 802.1Q default setting.**
- VLAN handling in the data path: `vlan_mode` and "short VLAN frame (%d)". **[HYP] the firmware
  parses 802.1Q tags on TX/RX** (Broadcom's `vlan_mode` strips a tag and uses its PCP as the
  802.1d priority in some modes). Whether a tagged frame crosses the link intact is **the first
  arm to run** (§5, arm M1).
- No proxy-STA iovar (the `psta` strings are MLO per-STA-profile parsing); `wet_enab` present. No 802.11s.

### 2.4 Stock (AiMesh / EasyMesh / Media Bridge) [READ from the Asuswrt-Merlin source of the BE models; daemons and `wl` are closed, so lines marked HYP come from their strings]

**AiMesh uses Broadcom DWDS, not Multi-AP or EasyMesh.**
- Build flags for GT-BE98 and RT-BE92U: `AMAS=y PROXYSTA=y DWB=y FRONTHAUL_DWB=y`, and `WBD` unset
  (`src-rt-5.04behnd.4916/target.mak:405-438`). The GT-BE98 router config has
  `# RTCONFIG_WBD is not set` and `RTCONFIG_MLO_BH=y`.
- `generate_wl_para()` sets `dwds=1` on the primary interface (`rc/sysdeps/init-broadcom.c:9793-9805`)
  and on every `wlX.Y` (`:10577-10589`), on the CAP and the RE alike.
- The driver makes one `wds<unit>.<bss>.<n>` interface per DWDS peer. The `rc` hotplug bridges it
  (`rc/lan.c:3295`, `:3366` `brctl addif`, `:3374` `wds_enable 1`).
- No ASUS code writes `wlX_map`. The `map` / `map_profile` / `map_8021q_settings` knobs exist in
  `wl`/`wlconf` but are unused on these models.
- Daemons: `cfg_server`/`cfg_client`, `amas_wlcconnect` (uplink choice by AiMesh cost/RSSI, with a
  vendor check), `amas_bhctrl` (Ethernet vs Wi-Fi backhaul), `amas_apg`, `obd`.

**Dedicated backhaul BSS (DWB).**
- It is a separate virtual BSS, `wlX.1` (or `.4`/`.5` with MLO) (`shared/sysdeps/amas/amas_dwb.h`,
  `cfg_mnt/cfg_dwb.h`).
- [HYP, strings] it is hidden, with its own random SSID and key (`amas_gen_random_backhaul_security`),
  SAE on 6 GHz and PSK2/SAE on 2.4/5 GHz, GCMP-256 between Wi-Fi 7 peers.
- ASUS vendor IEs are pushed into beacons (`/tmp/dwb_vsie`, `cfg_mnt/cfg_onboarding.h:10`).

**VLANs and guest networks across AiMesh** are ASUS's own 802.1Q sub-interfaces on the DWDS links.
- [HYP, strings of `amas_apg.o`]: `apg_create_wl_vlan`, `apg_wds_vlan_ifnames`, `vlan_trunk_rl`.
- `rc/lan.c:3350-3363` keeps those VLAN interfaces out of `br0`.
- EasyMesh traffic separation (`map_8021q`) is not used.

⇒ **This is the same shape as this design:** a hidden dedicated backhaul BSS, a 4-address link,
802.1Q per network on top.

**EasyMesh is in the SDK and not shipped.**
- Broadcom's `ieee1905/` and `wbd2/` (Wi-Fi Blanket) are present as sources.
- ASUS builds them only under `RTCONFIG_WBD` (`router/Makefile:1333`), which is off for these
  models. `rc/rc.c:197-262` even unsets the `wbd_*` keys.
- The GT-BE98 rootfs has no `wbd*` or `ieee1905` binary.

**Media Bridge and Repeater.**
- The wizard writes Media Bridge as `sw_mode=3 wlc_psta=1` and Repeater as `wlc_psta=2`
  (`www/.../QIS_V3/mobile/js/handler.js:3300-3303`, `:3237-3240`).
- Both become `wl<band>_mode=wet` plus `dwds=1` on HND (`init-broadcom.c:9742-9747`, `:9799`).
- Media Bridge disables the primary BSS and drops `wlX.1` from the LAN. Repeater bridges `wlX.1`
  as an AP with `psr_mrpt=1`.
- ASUS rc never writes `multi_ap=`, `multi_ap_backhaul_*` or `wds_sta=`.
- [HYP] Against a non-Broadcom (or non-DWDS) AP, a Media Bridge is one 3-address station with
  MAC-NAT. AiMesh will not form against a non-ASUS AP.

### 2.5 Gaps for a product backhaul (driver)

| # | gap | evidence | size |
|---|---|---|---|
| G1 | **AP_VLAN has no back-pressure.** A frame the ring refuses is dropped (`bca_busy_or_drop`, `driver/bca_netdev.c:2132-2146`: "an AP_VLAN … cannot take a BUSY back: drop"). Fine for ping; under a TCP flow that saturates the link it turns ring-full into loss. A backhaul carries **all** of the leaf's traffic. | [READ] | M: give the AP_VLAN a real queue that the link ring set stops and wakes (the station netdev's model) |
| G2 | **802.1Q-tagged frames over the link have never been sent.** `vlan_mode` / "short VLAN frame" suggest the firmware touches tags. | [READ], unmeasured | arm M1; S if the firmware leaves tags alone (set `vlan_mode` off on the link's bsscfg if needed) |
| G3 | **Backhaul BSS on a secondary bsscfg.** Every measured link was on bsscfg 0 (RL2B `WDS-LINK[bsscfg 0]`). A dedicated hidden backhaul BSS is normally a secondary BSS. The AP_VLAN takes the primary as its reference (`bca_cfg80211_iface.c:377-378`); the link records its own bsscfg. | [READ], unmeasured | arm M2 |
| G4 | **SAE / 6 GHz backhaul.** Measured links were WPA2. 6 GHz requires SAE, so a 6 GHz backhaul needs the SAE station on the 4-address path. | unmeasured | arm M3 |
| G5 | **Throughput.** Every link measurement was ping. Runner offload stays off the AP_VLAN RX (REPEATER-APHALF §RL2), so the CPU path carries the backhaul. | unmeasured | arm M4: iperf3 over the loop, both directions |
| G6 | **Disarm refused:** `dwds_config enable=0` returns -2 BADARG on leave (`RL2B-dmesg`: `IOVAR-FAIL … dwds_config … ret=-2`). Harmless per the repeater note (no SCB is left), but a link table that never frees is a defect at 8 links over time. | [MEAS] | S: read the disarm layout from the handler (ROM), or rely on WLC_E_IF del |
| G7 | **No regression since 11-05.** About 12 days of driver changes since then (S3.x refactor, MLO, DFS, Runner). The loop has not been re-run. | [READ] ORCH-STATUS | the first arm, M0 |
| G8 | Interface names: hostapd names the link `<bss>.sta<aid>` (`driver_nl80211.c:9329`). A VLAN on it (`bcawl1.sta1.4094`) can pass IFNAMSIZ 15. | [READ] | OS: create VLANs with short names `bh<k>.<vid>` (§3) |

None of G1-G8 needs a new module parameter: everything follows hostapd / wpa_supplicant config.

---

## 3. OS and web UI changes [PROPOSAL]

### 3.1 Generator (`gt-be98-wifi-gen`) and plan

- **Root:** a `backhaul=` block (or network flag `backhaul=1` on a dedicated network). It renders a
  hidden BSS (`ignore_broadcast_ssid=1`) on the chosen radio with:
  - `multi_ap=1`, `wds_sta=1`, `multi_ap_profile=2`, `multi_ap_vlanid=0` (no firmware default VLAN:
    Linux does the tagging);
  - SAE (WPA2/SAE mixed on 5 GHz, SAE only on 6 GHz).

  This replaces the reserved `wds=` key (`gt-be98-wifi-gen:355-358`) and sets `feature wds 1` /
  `feature backhaul 1` (now `feature wds 0`, `:548`). Optional: `multi_ap_backhaul_ssid` /
  `multi_ap_backhaul_wpa_psk` on a fronthaul BSS so WPS can onboard a leaf (phase C).
- **Leaf:** `station=` with `repeater=multiap` and a new `trunk=1`. The station becomes a *trunk*
  for every network instead of a port of one `repeated=` network. `repeated=1` stays for the
  single-network case (and the BE92U-style uplink to a third-party AP).
- New plan lines: `backhaul <bss> <radio>` (root) and `bhtrunk <stadev>` (leaf). The VID map is
  `network=<id> vlan=<vid>`, already present for VLAN networks, plus `bhvid=<vid>` for gateway
  networks.

### 3.2 L2 (`gt-be98-l2`), netguard and the hostapd event hook

- `gt-be98-l2` accepts a Wi-Fi trunk. Today `valid_trunk()` is `rnr[0-3]` only
  (`sbin/gt-be98-l2:88`). The change: a trunk name class `bh*` and a sub-interface created as
  `ip link add link <port> name bh<k>.<vid> type vlan id <vid>`, with short names (G8).
- **Root, dynamic:** the AP_VLAN exists only while the leaf is associated. hostapd announces it
  (`WDS-STA-INTERFACE-ADDED ifname=… sta_addr=…`, `wpa_ctrl.h:474`, emitted from
  `drv_callbacks.c:2423`). A small `hostapd_cli -a` action script (or the existing supervision in
  `init.d/gt-be98-wifi`) calls `gt-be98-l2 trunk-add <ap_vlan>` / `trunk-del`, which:
  - adds `bh<k>.<vid>` to every network bridge that has a backhaul VID;
  - puts the untagged AP_VLAN in the management bridge.

  hostapd's own `bridge=`/`wds_bridge=` must then be **unset** for the backhaul BSS, so that hostapd
  does not also enslave the untagged port.
- **netguard:** admit `bh<k>.<vid>` exactly as a listed trunk VLAN, and the untagged AP_VLAN only in
  the management bridge. Keep the loop guard: a network bridge has one uplink (wired trunk VLAN or
  backhaul VLAN), never both. Refuse an AP_VLAN whose peer is not the configured leaf MAC
  (`multi_ap_client_disallow` and the firmware's "normal sta to join backhaul BSS" refusal already
  keep non-Multi-AP stations out).
- **Leaf, static:** the 4-address station is the trunk. It must be in 4addr mode before the join
  (existing `gt-be98-wifi-sta:140-160`). The untagged station is a port of the management
  bridge only, and its `bhs.<vid>` sub-interfaces are ports of the network bridges. Linux delivers
  a tagged frame to the VLAN device before the bridge's rx handler sees it, the same as
  `rnr0` / `rnr0.<vid>` today. ⚠ wpa_supplicant `-b` must name the management bridge (EAPOL
  arrives untagged), as the repeater does today.
- **Leaf services:** no DHCP server, no NAT, no WAN. The management address comes from DHCP on the
  untagged link, and gateway networks are bridged. This is the existing "access point mode" plus
  the trunk. The leaf's fronthaul channel on the backhaul radio follows the root (AP+STA on one
  radio, STA-WDS §2). ⚠ If the root's backhaul is on a DFS channel, the leaf AP on that radio
  inherits the CAC/radar rules of the DFS-owner work.

### 3.3 Web UI (webui-go)

- A "Mesh" page with a role select: **Off / Root / Leaf**.
- **Root:**
  - backhaul radio (5 GHz or 6 GHz);
  - backhaul SSID and key, generated;
  - an "export leaf config" blob: backhaul SSID/key/band, the network list with SSIDs, security,
    VIDs and bands;
  - the list of associated leaves from `iw dev <ap_vlan> station dump` (signal, rate, rx/tx).
- **Leaf:** "import" of that blob. It writes the station block (`repeater=multiap trunk=1`) and
  the networks (same SSIDs and security, `vlan=` / `bhvid=`, no subnets). It disables the WAN and
  gateway services and shows the uplink's link state.
- The existing station page's repeater select (`internal/api/wifista_actions.go:42-89`) stays for
  the single-network repeater and the third-party case.
- Effort is mostly the import/export model and its validation. The UI already gates features on
  the generator's `-F` (`repeater_supported`).

### 3.4 The OS ↔ web UI contract (phase B; fixed by the web UI lane 11-17) [PROPOSAL, binding for both lanes]

Owner decisions adopted: D-MESH1..7 as recommended in §7. The web UI lane (webui-go branch
`wu-mesh-2026-11-17`) writes exactly the keys below and nothing else; the OS lane renders them.
Where §3.1/§3.2 left a choice open, this section decides it. Any change goes through this section
first (a new key is appended, an existing one never changes meaning).

**C0. Handshake.** `gt-be98-wifi-gen -F` prints `feature mesh 1` once the generator renders C1 and
C2 and `gt-be98-l2`/netguard honour C3. Until then it prints `feature mesh 0` (or nothing). Without
`feature mesh 1` the web UI writes none of C1-C3, whatever its store holds, and refuses every mesh
action. The network-level `wds=` key stays reserved and refused (`feature wds 0`): the mesh does not
use it.

**C1. Root: the `backhaul=` block of the network list** (`/etc/hostapd/networks.conf`). At most one,
after `station=`, before the first `network=`:

```
backhaul=5gl              2g | 5gl | 6g (5gh refused: all its channels are DFS)
ssid=gtbe98-bh-xxxxxxxxxx 1-32 bytes, generated by the web UI
security=sae              sae | psk2sae (6g: sae only)
passphrase=...            8-63 printable ASCII, generated (32 characters)
```

- The generator renders a BSS on that radio: `ignore_broadcast_ssid=1`, `multi_ap=1`, `wds_sta=1`,
  `multi_ap_profile=2`, `multi_ap_vlanid=0` (Linux does the tagging), SAE (or WPA2/SAE mixed),
  PMF as for any SAE BSS, **no `bridge=` and no `wds_bridge=`** (§3.2: the AP_VLAN is enslaved by
  the OS hook, untagged into management, `bh<k>.<vid>` into the network bridges).
- It is one BSS of the radio for the `-C` limit and takes a sticky slot like a network (state key
  `backhaul`). The web UI refuses a root whose backhaul radio is full, and later refuses a network
  that would overfill it; the generator refuses the same list.
- Its channel is the radio block's `channel=`/`width=`. The web UI writes the backhaul channel there
  (5gl: 36, 40, 44 or 48, width capped at 80; 2g: 1-13; 6g: any 20 MHz primary). The generator may
  warn on a DFS block; it does not move the channel.
- Refused by the generator: `backhaul=` on the radio of an enabled `station=` (the web UI refuses it
  too); `backhaul=` together with a `station=` that has `trunk=1` (a chain is out of scope, §1.3).
- New plan line, one per rendered backhaul: `backhaul <band> <dev> <ifname> <bssid>`. The web UI
  reads it to find the BSS and lists the leaves with `iw dev <ifname> station dump`, plus the same
  dump on every AP_VLAN netdev `<ifname>.sta<N>` (merged by MAC; which netdev lists a 4-address peer
  is the driver's business).

**C2. Leaf: `trunk=1` on the `station=` block.**

```
station=5gl
enabled=1
ssid=gtbe98-bh-xxxxxxxxxx     the root's backhaul SSID (hidden: the OS sets scan_ssid=1)
security=sae                  always SAE on a leaf
passphrase=...
repeater=multiap              required with trunk=1
trunk=1
```

- `trunk=1` requires `repeater=multiap` and `enabled=1`, and excludes `routed=` and `repeated=1`
  networks (the web UI refuses them too). No `bssid=`: the root may re-render its BSS.
- Every `network=` of the list with `vlan=<vid>` is bridged through `bhs.<vid>` on the station (in
  place of `<WIFI_TRUNK>.<vid>`); the untagged station is a port of the management bridge only;
  `wpa_supplicant -b` names the management bridge (§3.2).
- The leaf runs no WAN and no gateway network: the web UI refuses the leaf role while the box has a
  `mode=gateway` network, and the OS should refuse `mode=gateway` lines while a `trunk=1` station
  is in the list.
- New plan line: `bhtrunk <dev> <vid,vid,...|->` (the VIDs the trunk carries now). The web UI shows
  it with the station's `wpa_cli status`, its lease file and `iw dev <dev> station dump`.

**C2a. Leaf management: `mgmt_vid=<vid>` on the `station=` block (appended 11-17, D-MESH-OS1 adopted).** Only with
`trunk=1`. The value is the `vlan=` of one of the list's networks (the trunk carries those). Absent: the first `vlan=`
network of the list. The web UI's leaf import writes it, by default the first VLAN-only network's backhaul VID. The OS
then adds a plan line `bhmgmt <vid> <bridge>`. On it, `gt-be98-mesh mgmt` gives the leaf its management address:
- a veth `bhm0`/`bhm0p`, with `bhm0p` a port of that network's bridge;
- DHCP on `bhm0`, and a default route at metric 2500;
- `table inet gt_be98_mesh_mgmt`, which lets in on `bhm0` only replies, ICMP, DHCP replies and TCP 22/80/443.

sshd listens on every address. The web UI listens on `bhm0` through `MGMT_IF="eth0 rnr0 bhm0"` (the OS's
platform default). The address shows in `gt-be98-mesh status` as `mgmt bhm0 <bridge> <vid> <A.B.C.D/P|->`.

**C3. Gateway networks: `bhvid=` on `/etc/gt-be98-networks.conf`.** On a root only, every
`mode=gateway` line gets ` bhvid=<vid>` appended last (after the IPv6 keys): the VLAN the network
takes on the backhaul trunk. Default its own VLAN ID (D-MESH4; a gateway network's VLAN is not on
the wired trunk, so it is free on the backhaul), or one the admin set. The web UI keeps every VID on
the backhaul unique (each VLAN-only network's VLAN ID, each gateway network's bhvid), 2-4094.
Absent: the network does not cross the backhaul (not a root, or an older web UI). A VLAN-only line
never carries it: it crosses with its `vlan=`. Readers: `gt-be98-l2` (at trunk-add, `bh<k>.<bhvid>`
joins that gateway network's bridge), netguard (admits exactly those).

**C4. Services the web UI runs.** Nothing new: after a mesh change it writes the list and runs
`rc-service gt-be98-wifi reload` (as for any Wi-Fi change); when `/etc/gt-be98-networks.conf`
changed (C3) it also runs `rc-service gt-be98-lan reload` and `gt-be98-gw reload`, as for a network
change. It never runs hostapd, wpa_supplicant, `iw set`, `ip link` or brctl for the mesh.

**C5. Confirm-or-revert is the web UI's.** A role change (none/root/leaf) is applied at once and
reverted after 120 s unless kept, including across a webui restart or a reboot (the pre-change
store is kept). The OS sees ordinary C1-C4 writes and reloads both ways.

**C6. The leaf file (web UI ↔ web UI; the OS never reads it).** JSON
`{"format":"gt-be98-mesh-leaf","version":1,"backhaul":{band,channel,ssid,security,key},
"networks":[{name,vid,mode}],"ssids":[{id,ssid,security,passphrase,bands,hidden,isolate,
max_clients,vid}],"skipped":[...]}`. Every network but Default with its backhaul VID, and the SSIDs
bound to them. Enterprise SSIDs are skipped (their RADIUS server is the root's), as are routed and
repeated ones. The file holds the backhaul key and every passphrase. The leaf re-serves exactly
these SSIDs with the root's network ids; its own Wi-Fi networks and uplink are kept in its store
and not rendered while it is a leaf.

### 3.5 The OS side as built (lane mesh-os, buildroot `mesh-backhaul-os-2026-11-17`) [READ: the code on that branch]

This section implements §3.4 and §8.2. It does not change §3.4. Where the OS could not follow §3.4 as written, the
deviation is listed under "Open" and needs a decision.

**Implemented as §3.4 says (the names are the contract's):**

- **C0.** `gt-be98-wifi-gen -F` prints `feature mesh 1`. It still prints `feature wds 0`, and a network's `wds=` is
  still refused.
- **C1.** The `backhaul=2g|5gl|6g` block is accepted. 5gh is refused, and so is a block on the radio of an enabled
  `station=`. Its keys are `ssid=`, `security=sae|psk2sae` (psk2sae is written as SAE on 6g), `passphrase=` and
  `enabled=`. The generator renders:
  - a hidden BSS with `multi_ap=1 wds_sta=1 multi_ap_profile=2 multi_ap_vlanid=0`;
  - no `bridge=` and no `wds_bridge=`;
  - a sticky slot that counts in `-C`;
  - the plan line `backhaul <band> <dev> <ifname> <bssid>`.
- **§8.2, one leaf.** `leaf=<MAC>` is REQUIRED, exactly once. Without it, or with two, the block is refused (web UI:
  write it from the leaf's station address). The BSS gets `max_num_sta=1`, `macaddr_acl=1` and
  `accept_mac_file=<gen dir>/accept-<ifname>`, which holds that MAC. A second station is therefore refused at
  association: hostapd checks the ACL on the device-SME path too, `drv_callbacks.c` `hostapd_notif_assoc`. The
  hook also deauthenticates any other peer and gives it no trunk. netguard detaches a `bh<k>.<vid>` whose link
  peer is not that MAC.
- **C2.** The station takes `trunk=1`, which needs `repeater=multiap` and `enabled=1`. It is refused beside
  `repeated=1`, `routed=` or a `backhaul=` block. The station config carries `scan_ssid=1` and
  `multi_ap_backhaul_sta=1`. The plan line is `bhtrunk <dev> <vid,vid,...|->`, with the VIDs of the rendered
  `vlan=` networks. `gt-be98-gw` refuses every `mode=gateway` line while the plan has a `bhtrunk` line.
- **C3.** `gt-be98-l2` reads `bhvid=`, which counts only on a `mode=gateway` line (2..4094):
  - a gateway network without `bhvid=` does not cross the backhaul;
  - a VLAN-only network crosses on its `vlan=`;
  - if a backhaul VID is wanted twice, the second bridge is not carried, and this is logged.
- **C4.** Nothing new on the UI side. `rc-service gt-be98-wifi reload` does the following:
  - on a root, it starts `hostapd_cli -B -r -a /usr/sbin/gt-be98-mesh` on the backhaul BSS (pid
    `/run/gt-be98-mesh-<ifname>.pid`), then runs `gt-be98-mesh sync`;
  - on a leaf, it runs `gt-be98-l2 uplink <dev>`, and `l2.conf` gets `WIFI_TRUNK="bhs"`. gt-be98-lan's jacks
    and netguard follow that.
  - The station is brought up before the APs (§8.2), as for every station.
- **Interface names.**
  - Root: the AP_VLAN `<bss>.sta<aid>`, and `bh<k>.<vid>` for k = 0..7 (the alias `gt-be98-l2 trunks` lists).
  - Leaf: `bhs.<vid>` on the station.
- **State for the UI:** `gt-be98-mesh status` prints the following lines:
  - `role root|leaf|off`;
  - `backhaul <band> <ifname> <bssid> leaves=<mac>`;
  - `link bh<k> <ap_vlan> <peer> vids=<v,...>`;
  - `refused <mac>`;
  - `uplink bhs <dev> vids=<v,...>`.

  Syslog tag gt-be98-mesh: `MESH-LINK-UP` / `MESH-LINK-DOWN` / `MESH-LINK-REFUSED`.
- **Loops.**
  - A leaf bridge never holds a wired trunk VLAN (netguard rule 7).
  - The leaf's loop guard is the nft table `bridge gt_be98_bh_guard`. A frame with the station's own source
    address that enters a leaf bridge off `bhs.*` is dropped and counted. An ARP DAD probe goes out on each
    `bhs.<vid>` every 30 s. The jack the probe came back on is latched, as a BPDU trip is. Restart gt-be98-lan
    to clear it.

**D-MESH-OS1, ADOPTED 11-17 (option a): `mgmt_vid=` (§3.4 C2a), built as described there.**

What protects the other management paths, for comparison (read in code, `b399e31`+):
- **The wired management port `rnr0` (untagged):** no input filter in the OS. It is the owner's LAN.
- **The WAN** (`gt-be98-wan`, a VLAN/PPPoE WAN or router mode): replies, ICMP, DHCP client replies, an optional
  source allow-list, then drop. The web UI additionally drops its WAN_BLOCK_PORTS there.
- **A gateway network** (`gt-be98-gw`): replies, DHCP, DNS, ICMP, DHCPv6, plus 22/80/443 only on `mgmt=1`
  networks, then drop.

The leaf's `bhm0` follows the WAN's shape plus the gateway networks' management ports: replies, ICMP, DHCP client
replies, TCP 22/80/443, then drop. netguard admits `bhm0p` only in the bridge of the `bhmgmt` line and `bhm0` in no
bridge. `bhm0`'s MAC is `06:` + the station's last five octets, never the station's own address, because the loop
guard drops every frame sourced by the station that enters off `bhs.*`.

**Former open point (kept for the record):**

- **D-MESH-OS1, management over the untagged link.** §3.2 and §3.4 C1/C2 put the untagged AP_VLAN and the leaf's
  untagged station "into the management bridge", and run `wpa_supplicant -b <mgmt bridge>`. This OS has no
  management bridge. The box's management is `rnr0` untagged, and bridging `rnr0` is a hardware no-go. So the
  untagged link is bridged on neither end:
  - EAPOL stays on the BSS netdev and the station (§8.2), and `wpa_supplicant` runs without `-b`.
  - A leaf's management address comes from its own wired `rnr0` when it is cabled. That is safe, because `rnr0`
    is never bridged, so there is no loop.
  - A wireless-only leaf has no management address yet.

  Options:
  - (a) a DHCP client on the bridge of one network chosen as the leaf's management VLAN (a new station key, e.g.
    `mgmt_vid=`);
  - (b) the root serves a link-local management subnet on the untagged link;
  - (c) accept IPv6 link-local only (the root reaches the leaf as `fe80::…%<ap_vlan>`).

  Recommendation: (a).
- **C6 vs the OS's own CLI.** The leaf file is the web UI's JSON, and the OS never reads it. The OS also ships
  `gt-be98-mesh export|import`, a CLI round trip in the network-list text format with the same content rules.
  The web UI need not use it.
- **The slot state** stores the backhaul under the pseudo network id `100000` (the slot file is numeric), not
  the key `backhaul`. Nothing outside the generator reads it.

### 3.6 Box runs of the OS lane (q296..q299) and the M6 leaf half [MEAS, orch logs; for the driver lane]

| run | cell | verdict | reading |
|---|---|---|---|
| q296 (imgmesh2) | M1 / M2 | PASS / VOID | M2 = the arm's gate (hostapd logs AP-ENABLED for a config's first BSS only). The readings: `WDS-LINK[bsscfg 1]`, ping 20/20 both VLANs, tags 10/20 |
| q296 | M3 / M4 / M6 | VOID | `CTRL-EVENT-SCAN-FAILED ret=-22` 72/72/92x: no same-box 5 GHz loop since DFS5GH-BAND (§8.4) |
| q298 (imgint5b) | MR (the OS root, the RTL as leaf) | REFUTED-LEAVE | the arm read the trunk too early (the AP_VLAN goes before hostapd's REMOVED event). The later status had no link, so this is VOID-UNREAD-LEAVE in r3. LINK, DATA, DHCP, CROSS, NETGUARD and ONELEAF were ok |
| q299 (imgint5b, `band5_full=1`) | M3 / M4 | PASS / PASS | M4 over the box loop's 4-address link: TCP up 432.5, TCP down 624.6, UDP up 526-539 (2.4 % loss), UDP down 427.8 Mbit/s; AP_VLAN drop 0, mismatch 0 |
| q299 | M6 | VOID-LEAF-L2 | the ARM: it ran `gt-be98-l2 up m6 ...`, and gt-be98-l2 accepts lower-case letters only as a user (`user 'm6' refused`). Nothing of the OS leaf path ran. r4 uses `meshleaf` |

**The driver lane's M6L-LOOP (q299: REFUTED, link armed, ping 0, neighbour INCOMPLETE) is the same leaf half built by
hand, without the OS.** So the M6 leaf path is still unproven on our driver, whatever the OS does. The two loop cells
that pass (M3, M4) carry UNTAGGED traffic through the leaf station. What M6/M6L add is a 3-address client on the leaf's
fronthaul AP, whose frames leave the leaf station TAGGED (bhs.20) with a FOREIGN source address. [HYP] The failing hop
is the leaf station's 4-address TX of a tagged foreign-SA frame, or the root's tagged reply to it. M1/M2 (tags in both
directions, the RTL as a mac80211 leaf, the box as root) and RL2B (foreign SA, untagged, the box as leaf) each passed
one half of that.

**q300 settled both (imgint6).** Results: M1, M2, MR and MRA PASS, so a stranger is refused by the accept list. M3 and
M4 PASS. M6 VOID-LEAF-L2 again ("bhs.20 is not a port of brwifi120").

- **The OS M6:** `gt-be98-l2` applied the two-gateway rule to the leaf's bridge. The one box's VLAN 20 is the root's
  gateway network, so `up ... brwifi120 bhs 20` got "trunk -", and `bhs.20` was never made. That is a product defect:
  a leaf whose list keeps a `mode=gateway` line would lose that network the same way. Fixed on this branch (`951e9af`):
  - the rule acts on the WIRED trunks only;
  - a bridge on `bhs` carries every VID;
  - `gt-be98-gw` never takes a `bhs` bridge as a gateway bridge. On the one box, `brwifi120` sorts before the root's
    `brwifi20`.

  Tests: `gt-be98-l2-test.sh`, `gt-be98-gw-test.sh` (with a positive control), and hwsim T8.
- **The driver lane's tagged M6L-LOOP and M6L-NS (DROP-AT=leaf_front):** netguard rule 7 detached the hand-made
  `bhs.20` from `brl20`. Both runs' dmesg have "gt-be98-netguard: detached bhs.20 from bridge brl20 (a mesh backhaul
  VLAN: a port only of the network bridge gt-be98-l2 runs it for ...)". `bhs.<vid>` and `bh[0-7].<vid>` are the OS's
  names: netguard admits them only in a `brwifi` bridge that `gt-be98-l2` records. M6L-UNTAG had no `bhs.*` and passed.
  This is not the driver, the firmware or the leaf bridge itself. A hand-built bench leaf must use other names (as
  `mbh0.*` already does on the root side), e.g. `mbhs.<vid>`, or build the leaf with `gt-be98-l2 uplink` / `up`.

r4 of the OS arm (`orch/bin/mesh-arms-r4.sh`) reads, in M6:
- the rx/tx/drop counters of bcawl1, bhs.20, brwifi120, bcawl3, the AP_VLAN, bh0.20 and brwifi20, before and after
  the client phase;
- a capture on the leaf's `bhs.20`, beside the one on the AP_VLAN.

So it names the hop that drops. No OS change is needed for M6.

---

## 4. EasyMesh controller/agent (prplMesh) or a static backhaul

| | static backhaul (this design) | EasyMesh (prplMesh controller + agent) |
|---|---|---|
| what it gives | an L2 extension with all VLANs, same SSIDs, 802.11r/k/v per box | the same, plus auto-onboarding (1905 AP-autoconfig, WSC M1-M8 over the backhaul), central SSID config, topology, steering, channel planning, and in theory interop with other vendors' EasyMesh agents |
| what our stack must add | the OS work in §3, driver G1-G7 | §3's L2 trunk anyway (EasyMesh R2 traffic separation is 802.1Q on the backhaul), **plus** an IEEE 1905.1 stack (ethertype 0x893a on the bridge) and a large C++ daemon set to package for Buildroot, **plus** driver features EasyMesh agents rely on that we lack or have bench-gated: unassociated-STA metrics / probe reporting (PARITY R4; ⛔ event 200 `PROBREQ_MSG_RX_EXT` traps both radios, q227), BTM steering (bench-gated), client association control, channel scan reports, beacon metrics (STA-WDS §4 table) |
| interop gained | none that matters here. Stock ASUS BE firmware does not ship EasyMesh (§2.4: `RTCONFIG_WBD` off, no `ieee1905` binary), so the RT-BE92U could not join an EasyMesh controller. A second GT-BE98 runs our OS on both ends | |
| test cost | arms M0-M6 | the same, plus a 1905 conformance surface with no second agent in the lab |
| effort | ~7-9 days to a usable root+leaf (§6) | ~4-6 weeks on top, with open driver risk |

**Recommendation: static backhaul.** It is the subset of EasyMesh that carries data, built on the
same pieces EasyMesh R2 would use (Multi-AP backhaul BSS, 802.1Q traffic separation). Nothing in it
has to be thrown away if a controller comes later. The decision is reversible: prplMesh can sit on
top of phase B unchanged.

### 4.1 Multi-AP profile 2 and onboarding without a controller (lane multiap 12-08)

Two EasyMesh pieces that need no 1905 stack, added to the static backhaul:

- **Primary VLAN (`backhaul=` … `primary_vid=V`).** hostapd writes `multi_ap_vlanid=V` (was fixed 0) and advertises it
  in the Multi-AP element's Default 802.1Q Settings. V must be the `vlan=` of a bridged network of the list: Linux
  tags every carried VLAN itself, V included, as profile-2 traffic separation expects. The old reason for 0 (§8.1 G2:
  the leaf's firmware then tags its own EAPOL) is handled in the driver: open-wifi `om-multiap-2026-12-08`
  `bca_rx_untag_map_eapol` removes the tag of an EAPOL frame addressed to the netdev's own MAC, on both ends
  (open-wifi `docs/MESH-BACKHAUL-DRIVER.md` §2b). ⚠Needs that driver: with an older ko the 4-way stalls.
- **The leaf is a profile-1 station** (since 12-17). It got `multi_ap_profile=2` before; the firmware then added a VLAN ID 0
  subelement that hostapd refuses, on every join. The generator writes no profile on a station, and the driver joins as
  profile 1 whatever is asked for (open-wifi 1ff89540). The leaf's trunk tags its VLANs itself.
- **Onboarding (`network=` … `wps=1 onboard=1`).** The WPS network becomes a Multi-AP fronthaul BSS (`multi_ap=2`,
  or 3 with `wds=1`) with `multi_ap_backhaul_ssid` / `multi_ap_backhaul_wpa_passphrase`: hostapd's registrar gives a
  Multi-AP backhaul STA enrollee (`wpa_supplicant wps_pbc multi_ap=1`, an EasyMesh agent) the backhaul BSS instead of
  the network. hostapd 2.12 hands that passphrase out as a WPA2-PSK credential, so the backhaul must be
  `security=psk2sae`. The one-leaf rule still applies: only the `leaf=` address is admitted to the backhaul BSS.
  A GT-BE98 / RT-BE86U leaf onboards itself since lane wps-sta (12-08): `gt-be98-wps join backhaul` (or the WPS
  button on a box whose plan has `bhtrunk`) runs `wpa_cli wps_pbc multi_ap=1` on its station and writes the credential
  into the list's `station=` block (ssid/security/passphrase, `repeater=multiap`), then reloads. The open-wifi half
  (probe-request WPS element, the WPS join's wsec) is `om-wps-sta-2026-12-08`.
- **Single-radio agent (RT-BE86U).** The generator side needs nothing new: one `station=` (`trunk=1`) plus the
  fronthaul networks on the same radio is already accepted (the radio carries one network less), and the band→netdev
  map is `-d`. The AP+STA order of §8.2 is enforced by the service since lane wps-sta (12-08): a 4-address /
  Multi-AP station about to (re)join on a radio whose APs beacon makes hostapd leave that radio first (`gt-be98-wifi`
  `sta_prepare`, `gt-be98-wifi-sta joins`); the AP phase brings the APs back after the join. Not done: the RT-BE86U
  image passing its own `-d` [unmeasured, no box].

---

## 5. Box test plan with one box + PVE clients

### 5.1 What the lab can and cannot be

- **MT7925 (PVE, mt7925u): neither end of a 4-address link.** The mt76 driver clears
  `WIPHY_FLAG_4ADDR_AP | WIPHY_FLAG_4ADDR_STATION` (Linux `mt792x_core.c:695-696`), so
  `iw … set 4addr on` returns -95 (open-wifi `docs/REPEATER-2026-11-03.md` §1a on
  `om-repeater-2026-11-03`; W2's ten failures). [MEAS] arm P0 on the hypervisor's own kernel:
  MT -95, RTL rc 0 with `4addr: on`. The suggestion of "the PVE MT7925 as a 4-address
  station" is not possible without patching mt76 on the hypervisor, which the owner declined (D23).
  It remains the fronthaul client on every band, the leaf's "laptop".
- **RTL8188 (PVE, rtl8xxxu): a 4-address *station*, 2.4 GHz only.** mac80211 sets the flags and
  rtl8xxxu keeps them. With wpa_supplicant `multi_ap_backhaul_sta=1` it is **an independent,
  non-Broadcom leaf** for the root half, and it already passed A1/A1B/A1F. A PVE-side bridge with
  `rtl.<vid>` sub-interfaces and one netns per VID ("leaf clients") turns it into a VLAN-trunk leaf.
- **The box itself:** one radio as the root's backhaul AP, another radio as the leaf station. RL2B
  passed this way. ⚠ One IP stack spans both ends. Every "leaf client" must sit in its own netns
  behind a veth in the leaf bridge, and the root's targets must be reachable only via the link
  (RL2B's `arp_ignore=8`/`rp_filter=1` lesson). Channel: 5gl AP + 5gh station on a common 5 GHz
  channel (L0; the firmware keeps both radios on 36-140). The 2.4 GHz and 6 GHz bands have one radio each,
  so the box loop cannot test a 6 GHz backhaul; the loop's backhaul band is 5 GHz.

### 5.2 Arms (to pre-register when phase B code exists; endpoints fixed now)

| arm | setup | PASS | REFUTED | VOID |
|---|---|---|---|---|
| **M0** regression | RL2B as on 11-05, current integration image | ping ≥ 18/20, `wds.rx_link`/`tx_link` > 0, FDB RTL on the AP_VLAN | ping 0 with the link armed | RTL or loop setup fails its control (3-address join) |
| **M1** tagged frames | RTL leaf (`multi_ap_backhaul_sta=1`, 2.4 GHz root backhaul BSS), `rtl.10`/`rtl.20` → two netns; root `bh0.10`/`bh0.20` in two bridges with a gateway address each | both netns ping their own gateway 20/20 **and** a capture on the root's AP_VLAN shows `vlan 10`/`vlan 20` tags with the netns MACs | tags missing or stripped (frames arrive untagged or with PCP-only tag) ⇒ `vlan_mode` handling, G2 | RTL fails its untagged control ping |
| **M2** secondary backhaul BSS | M1 with the backhaul BSS as bsscfg ≥ 1 (hidden), the fronthaul as bsscfg 0 | as M1, `WDS-LINK[bsscfg ≥1]` | link armed, no RX on the AP_VLAN | M1 not PASS |
| **M3** SAE backhaul | box loop on 5 GHz, SAE-only backhaul BSS | COMPLETED, ping as M0 | SAE association fails with WPA2 control passing | WPA2 control fails |
| **M4** throughput | box loop, iperf3 netns↔root bridge address, 30 s each way, TCP and UDP | recorded (no bar: first reading), `tx_mq_mismatch`/AP_VLAN TX drops read | — | link drops mid-run |
| **M5** G1 fix | M4 on the back-pressure build | AP_VLAN TX drops ≈ 0 at saturation, TCP ≥ M4 | drops unchanged | M4 not read |
| **M6** full leaf | box loop with the phase B OS: root networks 10/20 + management, leaf networks re-served on the front radio, MT7925 joins the leaf SSID of VLAN 20 | MT gets a VLAN-20 DHCP lease from the root, pings its gateway, cannot reach VLAN 10 | lease from the wrong VLAN, or cross-VLAN reach | backhaul not COMPLETED |
| **M7** RT-BE92U as Media Bridge (when bought) | BE92U Media Bridge into a box fronthaul BSS (WPA2/SAE), a wired PC behind it | one association from the BE92U, the PC gets the network's lease and pings its gateway (WET MAC-NAT, §1.4) | the BE92U does not associate, or associates and passes no data from the PC | BE92U's own management address unreachable (its join failed for a non-mesh reason) |
| **M8** our leaf vs a Broadcom DWDS AP (when bought) | BE92U in AP/router mode (stock sets `dwds=1` on its BSSes); box station `repeater=4addr`; RTL behind the box's front AP | RTL pings the BE92U's LAN 20/20, and the BE92U shows a `wds*` peer for the box. This is the first third-party AP for our station half (REPEATER-2026-11-03 §2 had none) | box associates 3-address only (no `wds*` peer) with the RTL's ping 0 | box station fails its 3-address control join |

Each arm needs a bounded wait for COMPLETED / carrier, gates only the cells that depend on it,
restores the RTL to `type managed` (MTRESTORE-OK) and removes its PVE bridges and netns. M1 and M2
need a PVE bridge + netns on the host: the same class of state the A1F arm used. They still need
the orchestrator's approval as a PVE change.

### 5.3 Host tests (build host, no box)

- mac80211_hwsim (precedent `package/gt-be98-os/test/hostapd-mld-hwsim-test.sh`): two hwsim radios,
  hostapd `multi_ap=1 wds_sta=1`, wpa_supplicant `multi_ap_backhaul_sta=1` with 4addr, the phase-B
  `gt-be98-l2`/netguard/hook in two netns. This checks the OS plumbing (trunk add/remove on
  `WDS-STA-INTERFACE-ADDED/REMOVED`, VLAN isolation, loop guard) end to end. It cannot check our
  driver: hwsim is own-MLME.
- Generator/netguard/l2 offline tests in the existing style (gen checks, netguard `check` cases), and
  Go tests for the export/import model.

---

## 6. Phases and effort

| phase | content | effort |
|---|---|---|
| **A** (this doc) | design, feasibility, decisions | done |
| **B0** | M0 regression on the integration image (no code) | 1 box slot |
| **B1** driver | G1 AP_VLAN back-pressure (OO: the link ring set owns its queue state), G6 disarm layout, witnesses at notice level; host/QEMU gates; arms M1-M5 | 2-3 days + 2 box slots |
| **B2** OS | generator `backhaul=` / `trunk=1`, `gt-be98-l2` Wi-Fi trunk + short VLAN names, hostapd WDS event hook, netguard rules, leaf "AP mode" services; offline tests + hwsim test | 3-4 days |
| **B3** web UI | Mesh page, root/leaf roles, export/import, leaf list | 2 days |
| **B4** | M6 full-leaf arm on one image (driver + OS + UI), 30-min soak per the owner's rule | 1 box slot |
| **C** (optional) | ASUS DWDS interop on the root (firmware-native DWDS links + driver-made per-link netdevs, if D-MESH8 says yes; ~3-4 days + arms), WPS onboarding of a leaf (`multi_ap_backhaul_*` on a fronthaul), cross-box 802.11k neighbour sync, a second hop, a leaf with a wired uplink as an alternative trunk | 2-3 days |
| **D** (optional, not recommended now) | prplMesh / EasyMesh | 4-6 weeks |

**Total to a usable root + leaf: about 7-9 working days plus 4 box slots**, before a second
GT-BE98 exists. With a second box, M6 becomes the real two-box test and the loop arms stay as regression.

---

## 7. Decisions for the owner

| # | Question | Recommendation |
|---|---|---|
| D-MESH1 | Static backhaul now, EasyMesh (prplMesh) later or never? | Static (§4). |
| D-MESH2 | Backhaul band | 5 GHz on a non-DFS channel (36-48: no CAC in the EU domains the box runs) as the default, because the box loop can test it today. 6 GHz (no DFS, 320 MHz, SAE) as the target once M3 passes and a second box exists: the loop cannot test 6 GHz (one 6 GHz radio). |
| D-MESH3 | Dedicated hidden backhaul BSS, or backhaul on a fronthaul BSS (`multi_ap=3`)? | Dedicated, hidden, `multi_ap=1` (firmware blocks non-Multi-AP STAs on it; one BSS slot). |
| D-MESH4 | Gateway (routed) networks over the backhaul: allocate a backhaul VID per gateway network? | Yes, explicit `bhvid=` (default its VLAN ID if set, else allocated from a reserved range shown in the UI). |
| D-MESH5 | Leaf onboarding | Export/import blob in phase B. WPS in phase C. |
| D-MESH6 | Accept that plain 4-address (non-Multi-AP) peers cannot use our root? | Yes. The firmware drops them before the host. A Multi-AP backhaul STA is the supported peer (any recent wpa_supplicant). |
| D-MESH7 | PVE bridge + netns for arms M1/M2 (RTL as a VLAN-trunk leaf) | Allow: same class as A1F's veth, restored by the arm. |
| D-MESH8 | RT-BE92U role, and ASUS (DWDS/AiMesh) interop | A Media Bridge for one network (M7). In AP mode, the first third-party 4-address AP for our station half (M8). Interop with ASUS DWDS on our root (firmware-native links, driver-made `wds*` netdevs) goes in phase C only if the owner wants a stock ASUS node in the mesh. AiMesh itself (ASUS vendor IEs, `cfg_server` protocol) is out of scope. |

---

## 8. Driver part, built (lane mesh-bh, 2026-11-17) — for the mesh OS lane

Driver branch: open-wifi `om-mesh-bh-2026-11-17` (base `om-int-2026-11-17`). Details, citations and the root causes are in
open-wifi `docs/MESH-BACKHAUL-DRIVER.md`. Nothing below has run on silicon yet: arms M0 and M1 are pre-registered.
Decisions D-MESH1..7 were adopted as recommended. **No module parameter was added**: everything follows hostapd and
wpa_supplicant config.

### 8.1 What changed against §2.5

| gap | result |
|---|---|
| G1 back-pressure | On shipped defaults (`tx_sbf=1`) the AP_VLAN already behaves like the main netdev: its frames wait in the link ring set's host queue (SBF + CoDel, stock's per-flow model). The drop at `bca_netdev.c:2132` is reachable only at `tx_sbf=0`. There, it is now a real stop/wake of the AP_VLAN's own queue. ⇒ M4/M5 at shipped defaults read AQM drops, not a driver defect |
| G2 tags | The firmware passes host 802.1Q tags untouched both ways by default (ROM read: `vlan_mode` 0 and never strips; `map_8021q_settings` 0). **The OS must keep `multi_ap_vlanid=0`**: with a non-zero value the firmware tags the backhaul's EAPOL. New: a tag's PCP now picks the Wi-Fi TID, so an `egress-qos-map` on `bh<k>.<vid>` is honoured. Before, every tagged frame rode best effort |
| G3 secondary BSS | Two defects, both fixed. (1) A link's WLC_E_IF re-pointed a secondary BSS's own firmware interface. (2) The AP_VLAN took bsscfg 0 as its parent, which put the link's group frames on the fronthaul's ring. The AP_VLAN's parent is now the BSS whose address it carries |
| G6 -2 on leave | The firmware frees the link itself when the leaf's SCB goes (WLC_E_IF del comes first). The -2 meant "no SCB", and nothing leaked. The driver now sends no disarm for a link the firmware already freed |
| G4 SAE | Nothing on the 4-address path depends on the AKM (read end to end). The firmware side is M3 |

### 8.2 Interface names and behaviour the OS can rely on

- **Root backhaul BSS:** any AP netdev of the radio, primary or `bss=` secondary. hostapd needs `multi_ap=1`, `wds_sta=1`
  and `multi_ap_vlanid=0`. Leave `bridge=`/`wds_bridge=` unset if the hook enslaves the link itself (§3.2).
- **Root link netdev:** hostapd's AP_VLAN `<bss-ifname>.sta<aid>`, e.g. `bcawl0.sta1`.
  - Lifetime: from the leaf's association to its leave. hostapd announces it with `WDS-STA-INTERFACE-ADDED` and
    `WDS-STA-INTERFACE-REMOVED`.
  - TX: one queue. Unicast TX goes to the leaf whatever the destination address.
  - RX: the leaf's frames and everything behind it. EAPOL stays on the BSS netdev, where hostapd reads it.
  - Carrier is on while the interface exists.
  - Its name plus `.<vid>` can pass IFNAMSIZ, so use short names: `ip link add link <ap_vlan> name bh<k>.<vid> type vlan id <vid>` (G8).
- **Group frames:** they go out on the backhaul BSS's broadcast ring, so they reach every station of that BSS.
  ⚠ **With two leaves on one backhaul BSS, leaf A gets its own broadcasts back** (open-wifi ledger MESH-N1, open).
  **Decided 11-17: one leaf per backhaul BSS; the OS lane must ENFORCE it** (the minimal feature, §1.3, has one):
  - the generator accepts exactly one `leaf=<MAC>` per backhaul block;
  - the backhaul BSS gets `max_num_sta=1` and a MAC accept list holding only that leaf (`macaddr_acl=1` +
    `accept_mac_file`), so a second Multi-AP station is refused at association, not just by convention;
  - netguard refuses an AP_VLAN whose peer is not the configured leaf (§3.2 already proposes it).
  The rule lifts only when the driver sends a link's group frames 4-address unicast on its own ring (MESH-N1).
- **Leaf station:** `iw dev <sta> set 4addr on` before the join, then `wpa_supplicant -b <mgmt bridge>` with
  `multi_ap_backhaul_sta=1`. `bhs.<vid>` sub-interfaces on the station netdev are the network bridges' uplinks.
  ⚠ **If the leaf also serves APs on the backhaul radio (AP+STA), bring the station up before the APs.** `map_profile`
  and `dwds` need the radio's core-down window, which an already-beaconing AP closes. The driver logs `NOT applied` in
  that case.
- **Limits:** 8 links per radio; the ninth leaf is refused and logged. Runner offload stays off the link's RX (CPU path).
- **State for the UI:**
  - `iw dev <ap_vlan> station dump` now lists the backhaul BSS's stations.
  - `/sys/kernel/debug/bca/domN/wds` has the counters and one line per link (`wds.link bsscfg B <mac> ifidx I vlan
    <ap_vlan> rx R tx T fw_freed F txq_stop M`).

### 8.3 Arms (orch, pre-registered: `logs/prereg/PREREG-mesh-bh-2026-11-17.txt`)

- **M0:** the 11-05 loop on the current image's driver and on the new ko, plus a station-ended leave. Predicted: PASS
  on both; LEAVE=OLD (the -2) on the image, FIXED on the new ko.
- **M1:** tagged VLANs 10/20 over a 4-address link with the RTL as the leaf, two netns with their own MACs.
  Predicted: PASS, and VLAN 20's PCP-5 replies ride a TID-5 link ring.
- M2, M3 and M5 remain as §5.2 specifies (not written by this lane).

### 8.4 From silicon, run 1117-1807 (q295, imgvj2b), 11-17 — what the OS lane must know before its arms

- ⛔ **No same-box 5 GHz loop on an image with DFS5GH-BAND.** bcawl1 (5gh, PCI dom3) has 5180 MHz and every 5 GHz-low
  channel DISABLED, and bcawl0 (5gl) has no 5 GHz-high channel. The two 5 GHz radios share no channel, so a box station on
  bcawl1 cannot join a backhaul AP on bcawl0. The box station's scan with `scan_freq=5180` was refused -22 sixty times,
  on the image's driver and ours alike. §5.1's box loop, and every arm built on it (driver M0/M3/M5 r2, and mesh-os
  M3/M4/M6 as written), VOIDs on this image. Options, all needing a decision:
  - the RTL as the leaf (2.4 GHz; the driver's r3 arms do this for SAE and back-pressure);
  - a second box;
  - a bench-only knob that keeps both halves on the bench ko (not built).
- ✅ The root half works with a non-Broadcom leaf on bsscfg 0 and on a hidden secondary bsscfg (driver M1/M2):
  - tagged VLANs pass with their VIDs and source MACs;
  - a VLAN-20 `egress-qos-map` reached TID 5 on air;
  - leaves are clean (no -2).
- ⛔→✅ **Group frames:** until open-wifi 8cfc85b7, the root's broadcasts (ARP requests, DHCP offers to new clients) never
  reached a mac80211 leaf, so the root could not start a flow towards the leaf (GRP 0/5). The fix makes them go 4-address
  on the link. Until r3 reads GRP=ok, assume root-initiated traffic to the leaf fails on older kos.
- The AP_VLAN's bsscfg now follows the address hostapd sets on it. Nothing changes for the OS.
