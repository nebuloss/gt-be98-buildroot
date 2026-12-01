# GT-BE98 mainline OS 1.0-rc15.1 - release notes

Date: 2026-12-01 · Status: **release candidate 15.1**, tagged `gt-be98-rc15.1`.

Evidence is named by the orchestrator's queue (`qNNN`). The run directories
stay on the orchestrator's machine and are not in this repository.

RC15.1 is a **defect-fix release** on top of RC15. It changes one thing, in
the Wi-Fi driver (open-wifi `0dcc9043` -> `9fb39905`):

- **Fix: WPA3 clients were locked out after a Wi-Fi restart
  (AP-PMKSA-STALE-LOCKOUT).** A WPA3-SAE client that reconnects with a cached
  key (PMKSA caching, used by most phones) after the access point lost that
  key (a Wi-Fi restart, a reboot, a network re-created) was accepted by the
  firmware, then disconnected by hostapd (reason 49), and retried the dead key
  until it expired (12 h by default): it never got back on. The access point
  now answers such an association with status 53 (invalid PMKID), so the
  client drops its cached key and does a fresh SAE authentication.
  - q487: the defect on the RC15-class driver: the client never rejoined
    (6 attempts rejected); after flushing its cached key it joined in 1.0 s.
  - q488: with the fix, on the RC15.1 driver: both test clients back within
    2.5 s of a Wi-Fi restart, 0 reason-49 disconnects; normal PMKSA caching
    still works (a reconnect without a restart reuses the cached key, no SAE).

## Images

| File | sha256 |
|---|---|
| `rootfs.squashfs` | `cf6b9d52f15e7d5e3448174095b13b9ff7cbea62c9d2ef02b9c4b08d8342a210` |
| `ml-bootfs.itb` | `865d3ba2c455a5dd8f62f9e31dd007ed4848819e94afaec49603052e75a88575` |

Build id (DT): `20261201T140607Z-c7062fe56fe6-rw-jffs`

Built with `RELEASE=1` from `br-rc15-1-2026-12-01` `56b2b33a`. Later commits
of that branch change only `docs/`.

- **Release check:** `release-check.sh` PASS (selftest 21/21); the exact-pattern
  list finds only the lab public key, as in RC7-RC15.
- **Driver identity:** in-image `bca_pcie_ipc.ko` `9cc25bf1` = the tested
  module `8ab6ce7f` by `kocmp` (34/37 sections identical, the rest differ only
  by the compiled-in build path), the identity rule of RC12-RC15.
- **Release-image phases (q490):** first boot 16/16, a watched reboot into the
  release slot (booted on attempt 1, 78 s), second boot 6/6 (host keys kept,
  web UI still configured, login works), 0 failures.
- **Leak gate:** 0 (username, email, lab passphrases) on every changed branch.

Everything else is unchanged from RC15: see `RELEASE-NOTES-rc15.md`.
