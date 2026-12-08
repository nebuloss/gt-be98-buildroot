# Wi-Fi previous settings (RESTORE-LAST-GOOD, RC17)

When a radio's newly saved settings fail to start, the OS service
`gt-be98-wifi` puts that radio's last working settings back, instead of
leaving the radio down while it retries the failed ones. This page defines
what the service exposes so the web UI can say so and offer to revert the
stored value. The implementation is in
`package/gt-be98-os/src/init.d/gt-be98-wifi` (header: "Previous settings").

## When it applies

- A radio's settings are **good** once the radio has been seen `ENABLED`
  with them (kept in `/run/gt-be98-wifi/good/<dev>`).
- Settings that were **never tried before** fail: hostapd refused the radio
  (`ADD-FAILED`), or left it `DISABLED` after taking it.
- The radio has good settings that **differ** from the failed ones, every
  bridge they use still exists, and their AP MLD (if any) is the one the
  current network list plans. A restore never adds or removes an MLD: after
  the last MLO network is deleted (RC16: the Wi-Fi module is reloaded), a
  former link radio is not put back on settings that carried the MLD.
- Then the previous settings are put back **once**: the radio alone, or,
  for an AP MLD link radio (5 GHz-high, 6 GHz on the MLO build), the whole
  hostapd is restarted with both links on their previous settings.
- The failed settings are **retried once**, 10 minutes later
  (`WIFI_PREV_RETRY_S`, 600 s: a passing firmware fault). If that retry
  fails too, the previous settings come back and stay until the settings
  are saved again. An AP MLD link radio gets **no** automatic retry: it
  would restart the whole hostapd and drop the clients on the MLD (the
  record says so). Otherwise (no good settings, same settings, a bridge gone, a
  different MLD) the bounded retries of `/run/gt-be98-wifi/failed/<dev>`
  apply as before.

## The interface

### `/run/gt-be98-wifi/previous/<dev>`

One file per radio running its previous settings, `<dev>` the radio netdev
(`bcawl0`..`bcawl3`). Written atomically (`<dev>.new`, then renamed: skip
names ending in `.new`). `key=value` lines, one line each, printable ASCII:

| key | value |
|---|---|
| `dev` | the radio netdev (equals the file name) |
| `band` | `2g`, `5gl`, `5gh` or `6g` |
| `since` | when the previous settings were put back (unix seconds) |
| `state` | how the saved settings failed: `ADD-FAILED` (hostapd refused them) or `DISABLED` (hostapd took them, the setup failed) |
| `reason` | hostapd's last lines about the failure, one line, at most 200 characters ("" = none logged). For the other link of an AP MLD: `its AP MLD link <dev> failed: <that reason>` |
| `saved` | the settings that failed, as the network list stores them: `country=XX` then the `radio=<band>` block's `key=value` lines, space-separated (e.g. `country=DE enabled=1 channel=132 width=80`) |
| `running` | the settings now running, in the same form (what reverting writes back) |
| `saved_key` | the service's checksum of the failed settings (opaque) |
| `running_key` | the service's checksum of the running settings (opaque) |
| `retry` | the one automatic retry of the saved settings: `pending` (due at `retry_at`), `running` (under way), `failed` (it failed too: no more), `skipped` (an AP MLD link radio: none) |
| `retry_at` | when the pending retry is due (unix seconds), empty otherwise |
| `retry_note` | why there is no (further) retry, one line ("" when pending or running) |

No secret is ever in the file (a radio block holds none). An unknown key
must be ignored (later versions may add some).

The file goes when:

- the stored settings change to other ones (a new save: they are tried;
  if they fail too, a new record follows),
- the stored settings are set back to the running ones (`running`),
- the radio leaves the network list, or the service stops,
- the previous settings stop running too (then the saved ones are retried
  with the bounded retries, `/run/gt-be98-wifi/failed/<dev>`),
- the automatic retry works (the saved settings run `ENABLED`).

While a radio has this record it has **no** `failed/<dev>` record: it runs.

### Service output

- The `rc-service gt-be98-wifi start` / `reload` that **puts the previous
  settings back** ends, per such radio, with the error line
  `radio <dev> (<band>): previous settings running (<running>); the saved settings (<saved>) failed: <reason>`
  and returns non-zero (the web UI's "saved, but apply failed:" shows that
  last line).
- Later starts/reloads print the same line as a **warning** and return 0
  (unless something else fails): an unrelated save is not "apply failed".
- `rc-service gt-be98-wifi status` prints the same line as an error and
  answers non-zero.
- syslog (`gt-be98-wifi`): `radio <dev>: its saved settings failed (hostapd: <state>): <reason>; running its previous settings (RESTORE-LAST-GOOD)[; one retry of the saved settings at <unix s>]`;
  the retry: `radio <dev>: the automatic retry of its saved settings (once)`,
  then `... worked (ENABLED)` or `... failed (hostapd: <state>): <reason>; back on its previous settings, no further retry`.

## Lab fault hook (for the box test only)

A box test needs settings that pass the generator's checks yet fail in
hostapd. Lab images honour `/etc/gt-be98-wifi-fault` (never shipped; the
service's `WIFI_FAULT_FILE`): lines `<dev> <key>=<value>`, e.g.
`bcawl0 channel=44`. When radio `<dev>` is started with a config holding
the line `<key>=<value>`, the service appends `gt_be98_fault_injected=1` to
that config, which hostapd refuses (unknown configuration item): a real
failed ADD. Each use is said (`LAB FAULT HOOK`, console and syslog). An
image built with `RELEASE=1` (`/etc/gt-be98-release`: `release-mode yes`)
ignores the file and says so.

## What the web UI is expected to do (separate lane)

- Read `/run/gt-be98-wifi/previous/*` like `failed/*` (same parsing rules)
  and show, per radio: "previous settings running", the saved settings that
  failed (`saved`), why (`reason`), and since when.
- Offer **Revert**: store the `running` settings for that band (the keys of
  the radio block; `country=` only if it differs from the stored country),
  then apply as usual. The service then sees the running settings saved
  again and clears the record without restarting the radio.
- Show the automatic retry (`retry`, `retry_at`, `retry_note`). A manual
  retry: apply again without a change is not enough (the same settings are
  not retried beyond the one automatic retry); the admin changes and saves
  the settings.
