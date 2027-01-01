################################################################################
#
# gt-be98-open-wifi
#
################################################################################

# main 2026-11-03 49d3137a (box-verified: CB-NOTAIL beacon tail kept on a tail-less change_beacon, per-peer power-save answer counters, ledger triage; on top of 1341a24f)
# main 2026-11-02 1341a24f (box-verified: HE/EHT follow hostapd - he/eht features+enab sent to the firmware in the radio-down window; 6 GHz keeps HE)
# main 2026-10-30 71e8f7ce (box-verified 300 cycles: RMDOWN fix A - a remove-time control timeout makes no device access, an unanswered radio-down takes the dead-firmware unwind; on top of 09fbee8b)
# main 2026-10-30 09fbee8b (box-verified: airtime fairness follows hostapd (fw ATM percentages), bridged Wi-Fi->trunk frames offered to an ABI-3 Runner; on top of 9079dde9)
#  radio + later station no longer steals a client ring), Multi-AP backhaul map/dwds re-applied per connect)
# main 2026-11-03 18e96ed2 (box-verified: TX doorbells from a dirty-ring list instead of a full scan per run - 6 GHz Runner-offload CPU ratio 0.52; on top of 49d3137a)
# main 2026-11-04 e0f00e1a (box-verified: BSS0-MAC - the radio's first BSS takes hostapd's bssid= (custom
#  first-network MAC, the 6 GHz LA anchor block: 8 networks on 6 GHz, B0/B0s/B2 PASS); RUNNER-G2 client: secondary
#  BSS netdevs bind to their radio's Runner WLAN slot (provider ABI 4, needs open-ethernet 816dc90); on top of 18e96ed2)
# main 2026-11-09 eead8fbb (img38: INV-MLE, MLO R1/R3/R4 step 1, int-1109k (bcnprot, evt-defects, KEY-110 b),
#  TXPWR-AUTO, INV-C2C, BSSDEL, UAPSD; on top of cb1c8952)
# main 2026-11-10 b2a70da3 (img39: PUNCT (bench), CSA notices, INV-BCME-ERRNO, INV-6G-MBSSID-GUARD, RX-LOOKUP, MLO R4 step 2
#  (bench/group only); on top of eead8fbb)
# main 2026-11-11 24edcb68 (img40: INV-PAGER-RACE (shipped fix), ledger/docs; MLO R4 step 3 + R5 bench/group only;
#  on top of b2a70da3)
# main 2026-11-11 20ef74c9 (img42: RXPOLL-IDLE: bcawl_rxpoll/evwr sleep TASK_IDLE, box-verified idle load
#  4.0 -> 0.16; on top of 24edcb68)
# main 2026-11-13 4ec3bcd6 (img44: DFS-CAC-ABORT-WARN (shipped fix): a firmware CAC abort inside hostapd's
#  radar-detection start no longer WARNs in cfg80211 and leaves the 5 GHz radio without an AP; MLO R5-2 v3-r3
#  bench/group only; on top of 20ef74c9)
# main 2026-11-13 7c78601a (img47: WMM-EDCA: hostapd's EDCA parameters (tx_queue_* / wmm_ac_*) reach the
#  firmware, box-verified q212/q217; INV-RECOVERY rebind give-up and trap-poll fixes, active only when
#  radio_rebind > 0 (default stays 0); MLO r5-3 bench/group only; on top of 4ec3bcd6)
# main 2026-11-15 5378a951 (img48/RC8: WPS PBC (a9df21e0: probe-request event 44 to hostapd; overlap
#  detection probabilistic, documented UNTESTED) + 802.11k/v (BSS-transition / action frames to and from
#  hostapd, box-verified q249: BTM moved the client in 2 s; neighbour report blocked on fw RM-cap); on top
#  of 7c78601a)
# main 2026-11-15 2456cda8 (RC9: DFS5GH-BAND: each 5 GHz radio advertises only its own half (dom0 5150-5350,
#  dom3 5470-5895), so a post-radar firmware move can no longer land the 5 GHz-high AP on channel 36;
#  box-verified q258 (CTL moved to 5180, FIX back up in band at 5580); on top of 5378a951)
# om-int-2026-11-17 2026-11-17 6f86ecab (imgint2: main 55013e13 (802.11k option (b): rrm moved to Phase D, the
#  Neighbor Report bit not sent; box-verified q287) + om-dfs-owner-2026-11-17 be929950 (DFS-OWNER: one owner of
#  the move after an in-service radar, hostapd CSA owns it; box-verified q289) + the ledger row RUNNER-E2E-ONETAG
#  (doc-only); no module parameter added)
# om-int-2026-11-17 2026-11-17 8c565b68 (imgint4: 6f86ecab + the index regeneration e9d3da38 + om-rebind-ch40 69384cb3
#  (radio_rebind's default named in one place, the G4 V2 move declaration; no behaviour change, default still 0)
#  + the RUNNER-L3-FDB ledger rows c17d40ac (doc-only))
# om-mesh-int-2026-11-17 2026-11-17 6dbad8c1 (imgmesh1: om-int 8c565b68 + om-mesh-bh-2026-11-17 9aa121bc (MESH-BH: the
#  4-address link on a secondary BSS, its AP_VLAN back-pressure, the leave the firmware is owed; no module parameter))
# om-mesh-int-2026-11-17 2026-11-17 83cb2973 (imgint5: + om-mesh-bh bca7f518: R2 at address-set (the AP_VLAN parent chosen
#  again when hostapd sets the MAC), R6 (a bound AP_VLAN's group frames on the link's own ring, 4-address))
# om-mesh-int-2026-11-17 2026-11-17 8137daeb (imgint5b: 83cb2973 + om-int 74526e96 = om-rebind-ch40 7c216637 (ledger) +
#  om-rebind-flip-r 67b5c4b6: radio_rebind DEFAULT 1 (INV-RECOVERY; q296 rebind-ch40-arm-r2 PASS both cells, 6/6))
# om-mesh-int-2026-11-17 2026-11-17 4040667a (imgint7: 8137daeb (radio_rebind=1 kept) + om-mesh-bh a65722d4: the MESH-G1 ledger
#  AND the bench knob band5_full (class B: bench build only, folded to 0 in the shipped ko) with its census / declared rows)
# om-dfs5gh-bgcac-r2-2026-11-19 2026-11-19 0a7588d3 (imgint12b: main 38e7be78 + ZW-ETSI: background CAC in ETSI on the 5 GHz-high
#  radio, the timer-wheel abort fix; gates GREEN 0a7588d3 vs 38e7be78, 36 shipped params unchanged; q336 BG PASS with its bench ko)
# rfscan-2026-11-23 2026-11-23 aca26928 (imgint14a: 0a7588d3 = RC13 + the RF-environment survey/scan; gates GREEN aca26928, 36 shipped
#  params unchanged)
# om-zw80-int-2026-11-24 2026-11-24 b3a483c1 (imgint15a: aca26928 + ZW-ARM-UP (a pending background CAC is not armed while
#  hostapd's START_AP has no AP up yet) + DFS-NOP-END (the firmware's end-of-NOP event 160 handled, not read as a radar); gates GREEN,
#  shipped params unchanged; with hostapd 0005 r4: q402 W1/W2 PASS)
# fix-pmf-deauth-order-2026-11-25 2026-11-25 0dcc9043 (imgint16a / RC15 candidate: RC14 b3a483c1 + PMF-DEAUTH-ORDER: an AP-initiated
#  disconnect sends the deauth while the station still holds its keys (protected on a PMF BSS), then deauthorizes; q442 K0 dropped /
#  K1 taken; gates GREEN, no module parameter)
# om-mlo-product-2026-11-26 2d17800b (imgint17a, MLO: RC15 0dcc9043 + the MLO product path; driver tree = 9d1fada4, gates GREEN
#  at 9ca8ab17; q467 FULL PASS with its MLO build mlo 234fdb5f). The image ships the MLO build when BR2_PACKAGE_GT_BE98_OPEN_WIFI_MLO
#  (local conf WIFI_MLO=1), else the shipped build as before.
# om-mlo-product-2026-11-26 8bbfa315 (imgint17b: 2d17800b + ZW-FG-DUE e074903f (the placeholder's CAC_FINISHED held until
#  cfg80211's own CAC end: the cfg80211_cac_event WARNING of q468/q472) + MLO-MEMBER-CORE-UP 8bbfa315 (a member radio with no AP
#  counts for the group after 10 s when its netdev is up; q475 F2A, q476 r48 PASS with no MLD and a member band empty); gates GREEN).
#  imgint17b ships this ONE module, the MLO build (orchestrator 2026-11-26 after q476), WIFI_MLO=1.
# om-mlo-product-2026-11-26 9abe2dbd (imgint17c; driver code = 1b6911e3, gates GREEN): 8bbfa315 + ZW-CYCLE (no background-CAC arm
#  while an MLO whole-group cycle is open; the background margin 15 s in the group build, 5 s shipped) + JOIN-SDK52 (the directed
#  join's wl_join_params in the SDK's 52-byte layout) + MLO-REBIND-FUTILE (a HALTED group's member is not rebound into our own
#  probe refusal: it stays bound, latched dead, its netdev kept; the OS reloads the module, gt-be98-wifi-reprobe)
# om-mlo-product-2026-11-26 eb7662dd (imgint17d): 9abe2dbd + MLO-REBIND-FUTILE r2 (ask the teardown's own question, not
#  "HALTED": q478's psm-watchdog MAP death vanished bcawl2 because the r1 test covered a trapped group only)
# om-mlo-product-2026-11-26 91b92cb1 (imgint17e): eb7662dd + MLO-TWO-MEMBERS (the firmware MLO group = 6 GHz + 5 GHz-high;
#  2.4 GHz boots as a plain radio) + AP-PMKSA-STALE (status 53 to a PMKID the AP cannot know) + S16-TAKEOVER +
#  MLO-REBIND-FUTILE r3 (the kernel line mlo_recover keys on unchanged)
# om-mlo-product-2026-11-26 2ac5aefa (imgint17f): 91b92cb1 + MLO-MAP-NO-UPR 3b093eca (no unsolicited probe responses / FILS
#  discovery on the MLO MAP radio: the driver backstop) + CYCLE-CAC-ABORT (a whole-group cycle ABORT_CAC on a member)
# om-mlo-product-2026-11-26 d7eb8a50 (imgint17g): 2ac5aefa + LED-TEARDOWN-ORDER 2d98c087 (the LED stops first in a radio stop)
#  + MLO-MAP-NO-UPR r2 6b06feb5 (the refusal holds once an MLD table was provisioned this load) + the AP-DISC notice log
# om-mlo-product-2026-11-26 c204efd1 (int lane 17h): d7eb8a50 + WLC-GET-UP-162 66e9ed93 (WLC_GET_UP is ioctl 162, not 57)
#  + CYCLE-IDLE-MEMBER 048acd7c (an idle member is not re-inited; per-member restart-first latch); c204efd1 adds gate
#  declarations only (driver/ identical to 048acd7c)
# om-mlo-product-2026-11-26 b1572415 (int lane 17i): c204efd1 + CAC-RERUN 90ce8123 (the host CAC proof and deadline
#  follow a firmware re-entry into PREISM_CAC after a whole-group cycle); b1572415 adds gate declarations only
#  (driver/ identical to 90ce8123)
# om-mlo-rc17-2026-12-07 d7402ec5 (int lane 18c, RC17): b1572415 + S16-TAKEOVER r2 (the takeover gate compares with the
#  rows the firmware keeps; DFS state and beacon read after the takeover) + MLO-STALE-MLD-DELETE-TRAP fix (an MLD link's
#  bsscfg is freed with interface_remove), rebased on main d936b346 (RC16)
# om-mlo-rc17d-2026-12-08 b40f1242 (int lane 18d, RC17 d): d7402ec5 + PMF-DEAUTH-ORDER on an MLD (q532 C6U: no firmware
#  DEAUTHORIZE before the deauth of an MLD station) + bca_wait_abort aborts a wait on a FATAL signal only; b40f1242 adds
#  gate declarations
# [dev-int 12-08] RC17 d's two driver fixes (b436ad58, 4b0d1ace) are ports of om-mlo-linkloss 8868acf2 and d066d6a9, already in
#  om-dev-int (every added line present); the dev line keeps its own pin.
# dev-int 2026-12-08 (imgdev1): om-dev-int-2026-12-08 e4973120 = RC17 d7402ec5 + MLO 4-addr (D1-D3, AAP),
#  MLO link loss (C6U, wait-abort), MLO security modes (+ 3-link 2.4 GHz, Suite-B-192), Wi-Fi 7 (a, b),
#  cfgpass, fast roaming, STA lane (5c597142), multi-MLD 77628887, gate declarations. Feature integration for the test
#  phase, not a release pin.
# dev-int 2026-12-08 (imgdev3): om-dev-int-2026-12-08 6dc9b7f2 = imgdev1 e4973120 + mcopt, wfd-flush, coredump,
#  wpa3r3 (OCV), twt-sr, steer, wps-sta, stastats, qos + mscs, zwdfs-wide, atf, afc, sta-roam, monitor, thermal
#  (with d225b952, the iovar table back in order), the iovar census in gate G6, G2 RED-known on an inherited
#  base RED, gate declarations (tools/om/declared/dev-int3-2026-12-08.txt) and the param census of the merged
#  make bench (395+4). Driver identical to df6e5ae4 (tools only since).
# dev-int 2026-12-11 (imgdev6): om-imgdev6-2026-12-11 11df8def = om-scan-stall-2026-12-11 14b33cb1 (over
#  dev-int 84e0ea7f) + KTHR-LOCK hand-ported from RC17.1 cb8ef3d3 (rx_poll/evwr kthread start/stop under
#  bd->kthr_lock) + the bench-only rebind downrace command (not in shipped builds).
# dev-int 2026-12-12 (imgdev7): om-imgdev7-2026-12-12 45884c91 = imgdev6 11df8def + RINGDEL-ORDER 171e076f
#  (an AP stop deletes its peers' flow rings after the bss down) + 6G-CHAN from RC17.2 (93a3484c).
# imgdev8 2026-12-14: om-thermal-start-2026-12-14 33f610cb = imgdev7 45884c91 + THERMAL-START (thermal object started once the endpoint gate opens)
# ow-unified-2026-12-16 a1d6c01b (be86u-bridge): imgdev9 33f610cb + the RT-BE86U board/product line (board table,
#  per-build firmware selection, 67263 voltage step, one-radio board, SCAN-STALL, MAC-FROM-BOARD gated on the board):
#  the int side's FW-LAYOUT GATE and per-load MLO member set kept; a board with < 2 MLO members forms no group.
# ow-unified-cqm-2026-12-18 12d15330 (be86u-bridge, TEST): a1d6c01b + CQM-K67 (the 4.19-only cqm_config guard dropped every
#  CQM notify on v7.2: WARN bca_cfg80211_cqm.c:428; ow main fix 3bd2a151). For the RT-BE86U STA arm (prod86lab7).
# ow-unified-cqm-2026-12-18 5b979995 (TEST): + CQM-INIT-EDGE (LOW on arm when already under the band). prod86lab8.
# ow-rc17.4-int-2026-12-17 446547d9 (int lane, RC17.4): RC17.3 33f610cb + leak scrub (docs) + main 43ea40f5 census re-record
#  + G9 helper bca_probe_registered() + ADDBA-GUARD (fw_fix_addba_burst keeps the firmware's ADDBA guard clear, drops only the
#  forced resend: a second TID gets its Block Ack; qim16)
# ow-rc17.5-cand-2026-12-18 208fd269 (int lane, RC17.5 candidate): RC17.4 446547d9 + CQM-K67 (3bd2a151 cherry-picked: the
#  4.19-only cqm_config guard dropped every CQM RSSI notify on v7.2, so a station's bgscan never saw a signal edge)
# ow-rc17.5-cand-2026-12-18 42dbca66 (int lane, RC17.5 candidate b): 208fd269 + CQM-INIT-EDGE (80701868 cherry-picked: report
#  LOW on arm when the signal is already under the threshold; the firmware reports band changes only)
# om-be86u-int-2026-12-22: RC17.5 42dbca66 + the RT-BE86U line 5b979995 merged (driver/ without conflict)
# ow-be86u-int7-2026-12-29 (86int7): d01dc0b8 + STA-SCAN-1CH (one-channel scan for a station, as in imgint22l); needs wpa_supplicant 0001
# br-mlo-legacy-fix 2026-12-22 084d09be (42dbca66 RC17.5 + MLO-LEGACY-AUTH: a non-ML auth on an AAP link is answered on that link)
# br-mlo-legacy-fix 2026-12-22 65e6427a (+ MLO-LEGACY-AUTH-2: an AAP-raised auth without event 91 stays on its link)
# br-feat-mlo 2026-12-23 03fe6269 (+ MLO-FIRST-ASSOC-KICK: event 91 pairs with its event 3 by station and raising link, a station
#  record that is neither authenticated nor associated moves nothing; + MLO-AAP-OWN-ML: three witness lines, no route changed)
# ow-int22f-2026-12-23 e9cdee5f (integration for imgint22f): 03fe6269 + client steering on an AP MLD with its review fixes
#  (73946bdb) + the channel-width fixes up to 2866c377 (bw_cap band number, refused start, narrowed and punctured switch)
# ow-int22f-2026-12-23 d7ab5508 (imgint22f): e9cdee5f + STA-M2-FLUSH (a station's first message 2 of the 4-way is sent when its TX ring opens)
# ow-int22g-2026-12-23 b32311e0 (the image after imgint22f): d7ab5508 + four merges: the stale-record sweep on an AP MLD
#  with its review fixes (b0d7a2a9), the rest of the channel-width lane (5e5d5706), the QoS lane (4636d1b2) and the client
#  lane's driver part (bf97797b). Three module flavours build with the base's 8 warnings. Not run on a router.
# ow-int22h-2026-12-23 3de9e918 (imgint22h): b32311e0 + six merges: flow-ring answers matched to their request and an
#  unanswered ring kept (93caa0e9), the channel lane (51b0c0e1), the firmware's real answer for a station without a record
#  (7c465e3d), a client link that takes unencrypted key-exchange frames only and then encrypted frames only (dbcc1f83), and
#  a test-stub fix (c62e3756). The MLO and single-radio flavours build with the base's 8 warnings. Not run on a router.
#  Sixth merge (7159c322): a shipped client join names its channel on 6 GHz only, as before the client lane; the named
#  5 GHz join stays in the bench build until it has a passed box run (every join to an access point on a radar channel
#  was followed by a firmware halt, with the unnamed join too: cause open).
# ow-int22i-cand-2026-12-23 fac8b9f1 (imgint22i): 3de9e918 + four merges: TWT and spatial reuse, with posted frames freed
#  by their completion or with their ring (3200328e); additional networks and the multi-link network attached to the
#  hardware offload (a90ae1d5), with that lane's isolation rule (11e27cff); and the reply take-over fix with the retry
#  limit after a firmware halt (43983964): the host no longer takes over a control reply unless a bench switch asks for
#  it, and after two halts within 25 s of a client join on one channel and radio, client joins there are refused until
#  the module is loaded again. The MLO, single-radio and bench flavours build. Not run on a router.
# 2026-12-28 8f727207 (imgint22j): one-channel scan for a station's request, the router as a client starts to rejoin
#  after 0.16 s instead of 3.26 s; on top of fac8b9f1 (imgint22i)
# 2026-12-29 0dbc8afd (imgint22n) = 8f727207 + what the static checkers found: update_ft_ies had no guard on the shared
#  wiphy (9034e7c1), LED, airtime and thermal code took a lock before its init when stopped early (48e5116f), 2.5 KB of
#  stack in one frame of the post-up probe (d3126a61); the rest is tools and tests. Not run on a router.
# 2026-12-29 80f4c105 (ow-rvfix-2026-12-29, imgint22n) = 0dbc8afd + the review fixes: a client reaches no network of the
#  radio but its own (a0493e08), the broadcast ring of a link waits for the link's BSS (8072eed5), a secured network whose
#  security the firmware refused does not start (8814cf60), a station dump of a multi-link network loses no memory
#  (56dc209b), the station table is keyed by network and MAC (3fc7dbf4), no WLC_DOWN to a radio whose group the firmware
#  holds active (3213d02b), an MLO member that leaves a ring delete unanswered is taken down as a dead one (6ed9d6a1), a
#  link that leaves is not counted among the links the MLD waits for (80f4c105); their tests.
# 2026-12-30 6bbfac44 (ow-img22o-2026-12-30, imgint22o) = 80f4c105 + the Wi-Fi half of "full" (fc_wlan=2: the Runner writes
#  the TX flow rings, driver/bca_dor.c, built in by BCA_DOR=y, see below) + e2e448d2 (a time limit for every TX ring, the
#  association link of a two-link client, the module root says whether the module exits). Speaks interface number 9 with
#  the Runner driver (80f4c105: 5): only together with open-ethernet ae89e21.
#  On top of c27e5885: a multi-link link that stops (switched off, radar) with a client without multi-link on a member
#  radio no longer kills the 6 GHz firmware (87a23cfb: the group cycle at once, no countdown); a two-link client that
#  leaves within 1 s of its join is taken out (f3e549d9).
# 2026-12-30 f62d48ec (ow-next22p2-2026-12-30, imgint22p) = 6bbfac44 + with "full" the frames of a slow station go through our
#  own queue (faceee82, 40747091); a two-link login on the second link is announced with both its links (c224833e, 8320d942),
#  a management frame goes to the link the client is awake on (c901b9fd), a leave the anchor radio reports is the whole
#  station (6d83a347); a kick carries a packet number a multi-link station accepts (bd98880b). Interface number 9, as before.
#  Its child fd0c63a2 (600 ms of wait before the group goes down) is left out: not needed (qwf135).
# 2026-12-31 039ff0af (ow-wdsring-order-2026-12-30, imgint22p) = f62d48ec + the rings of a 4-address station (a repeater) are
#  deleted before its WDS interface is taken away: sending such a station away no longer restarts the radio (d8006b69; run on
#  the router as a module: old order 2 restarts in 2 kicks, new order 0 in 20). Interface number 9, as before.
# 2026-12-31 461ce2e3 (ow-22q-wds-2026-12-31, not in an image) = 039ff0af + a control request the firmware may still read keeps its
#  buffer (5aa3c8a7), a radio that dies while its interface is down is brought back (740edc41), a station's rings stop and wake
#  on the queue its frames wait in (0d8dd7a8), the multi-link block has a device of its own (a7c75e72, 15a832d4), a reused
#  network slot starts from what the firmware holds (695ed887), small ones (786582f7, 7c8db9b8, a49544f5) + the link to a mesh
#  leaf gets a ring of the Runner (389ffe15). Interface number 10: only together with open-ethernet 713abe4.
# 2026-12-31 27e923d5 (ow-txpower-vif-2026-12-31, imgint22q, never flashed) = 461ce2e3 + a transmit power order reaches the radio it names; until
#  now every one changed 5 GHz low, the per-band power of the web UI too. Run on the router as a module. Number 10, as 461ce2e3.
# 2026-12-31 f8d7c3f6 (ow-22q-bcast-2026-12-31, imgint22q2) = 27e923d5 + broadcast and multicast of a radio's first network are sent
#  again: since 3fc7dbf4 (imgint22n, 22o, 22p) every such frame was dropped. Number 10, as 27e923d5.
# 2026-12-31 27205319 (ow-23k-2026-12-31, imgint23k on Linux 7.3) = f8d7c3f6 + the multi-link wrappers of the 7.3 interface (aa273cc2):
#  without them a multi-link network answers no SAE frame on 7.3. The code for 7.2 is the same byte for byte. Number 10.
# 2026-12-31 eb60f3ba (ow-feat-2026-12-31, imgint24f, the features) = 27205319 + 802.11r and its key suites, tagged and PPPoE
#  traffic through the chip, the multi-link block's owner, a puncturing bitmap set without a channel switch, flow queues per
#  connection (off until `iw phy X set txq limit 8192`), clients on open networks, the group key counter. Number 10.
# 2027-01-01 eedfb720 (ow-24g-r2-2027-01-01, imgint24g) = eb60f3ba + the broadcasts of each radio's first network, a client that
#  leaves, 802.11r beside a multi-link network (key-holder names kept), a link added to a running multi-link network starts at
#  once. Without 790824f7 (several passwords: its devices still heard the main network's broadcasts). Number 10.
# 2027-01-01 d4ed347e (ow-24i-2027-01-01, imgint24i) = eedfb720 + the Wi-Fi client joins an Enhanced Open (OWE) network, a colliding
#  BSS colour is reported while there is a colour (off by default), and one WPA2 name with several passwords, each on its own VLAN. Number 10.
# 2027-01-01 62d68b10 (ow-24h-2027-01-01, 86int8): eedfb720 + the RT-BE86U line merged (one driver for both boards, a client's join
#  names its channel) + the 160 MHz link to a mesh leaf with its power limit. Without several passwords (d4ed347e). Number 10.
GT_BE98_OPEN_WIFI_VERSION = 62d68b107fecbbeb027a458cbb8e973a19609dce
GT_BE98_OPEN_WIFI_SITE = git@github.com:nebuloss/gt-be98-open-wifi.git
GT_BE98_OPEN_WIFI_SITE_METHOD = git
GT_BE98_OPEN_WIFI_LICENSE = GPL-2.0-only
GT_BE98_OPEN_WIFI_MODULE_SUBDIRS = driver

ifeq ($(BR2_PACKAGE_GT_BE98_OPEN_WIFI_BENCH),y)
GT_BE98_OPEN_WIFI_MODULE_MAKE_OPTS = BCA_BENCH_CFLAGS=-DBCA_BENCH_PARAMS
endif
# the Wi-Fi half of "full" (fc_wlan=2 of the Runner driver), in the single-radio
# build too: one option for both drivers, package/gt-be98-open-ethernet/Config.in
ifeq ($(BR2_PACKAGE_GT_BE98_OPEN_ETHERNET_WLAN_FULL),y)
GT_BE98_OPEN_WIFI_MODULE_MAKE_OPTS += BCA_DOR=y
endif
# the MLO build (driver/Makefile `mlo`): one multi-radio wiphy, the MLO group on, the shipped parameter set
# the single-radio build's options (no BCA_MLO_CFLAGS), taken before the MLO flag is added
GT_BE98_OPEN_WIFI_SINGLE_MAKE_OPTS := $(GT_BE98_OPEN_WIFI_MODULE_MAKE_OPTS)
ifeq ($(BR2_PACKAGE_GT_BE98_OPEN_WIFI_MLO),y)
GT_BE98_OPEN_WIFI_MODULE_MAKE_OPTS += BCA_MLO_CFLAGS=-DBCA_MLO_BUILD

# [STA-MLO-MEMBER] The MLO image also carries the single-radio build, as
# /usr/lib/gt-be98-open-wifi/bca_pcie_ipc-single.ko: gt-be98-wifi loads it
# (insmod) when the network list has no AP MLD (no mld_ap=1). The firmware's
# MLO group membership is fixed at firmware download (the MLO build's TLV),
# and a STATION on a member radio (5 GHz-high, 6 GHz) finds no network
# there (open-wifi docs/STA-CLIENT-2026-12-07.md section 7, bench S0
# 11-27: the same station with no TLV joins). So a client Wi-Fi bridge on
# 5gh/6g needs the single-radio build; an AP MLD needs the MLO one.
define GT_BE98_OPEN_WIFI_SINGLE_COPY
	rm -rf $(@D)/driver-single
	cp -a $(@D)/driver $(@D)/driver-single
endef
GT_BE98_OPEN_WIFI_PRE_BUILD_HOOKS += GT_BE98_OPEN_WIFI_SINGLE_COPY

define GT_BE98_OPEN_WIFI_SINGLE_BUILD
	$(LINUX_MAKE_ENV) $(MAKE) -C $(LINUX_DIR) $(LINUX_MAKE_FLAGS) \
		$(GT_BE98_OPEN_WIFI_SINGLE_MAKE_OPTS) \
		PWD=$(@D)/driver-single M=$(@D)/driver-single modules
endef
GT_BE98_OPEN_WIFI_POST_BUILD_HOOKS += GT_BE98_OPEN_WIFI_SINGLE_BUILD

define GT_BE98_OPEN_WIFI_SINGLE_INSTALL
	$(INSTALL) -D -m 0644 $(@D)/driver-single/bca_pcie_ipc.ko \
		$(TARGET_DIR)/usr/lib/gt-be98-open-wifi/bca_pcie_ipc-single.ko
endef
GT_BE98_OPEN_WIFI_POST_INSTALL_TARGET_HOOKS += GT_BE98_OPEN_WIFI_SINGLE_INSTALL
endif

# bca_barpeek.ko (bench builds only) is a reverse-engineering tool: never ship
# (removed after the kernel-module install, in a target-finalize hook)
define GT_BE98_OPEN_WIFI_REMOVE_BARPEEK
	find $(TARGET_DIR)/lib/modules -name bca_barpeek.ko -delete
endef
GT_BE98_OPEN_WIFI_TARGET_FINALIZE_HOOKS += GT_BE98_OPEN_WIFI_REMOVE_BARPEEK

$(eval $(kernel-module))
$(eval $(generic-package))
