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
- The failed settings are **not retried** (no 30 s / 2 min / 10 min retry
  of them). Otherwise (no good settings, same settings, a bridge gone, a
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

No secret is ever in the file (a radio block holds none). An unknown key
must be ignored (later versions may add some).

The file goes when:

- the stored settings change to other ones (a new save: they are tried;
  if they fail too, a new record follows),
- the stored settings are set back to the running ones (`running`),
- the radio leaves the network list, or the service stops,
- the previous settings stop running too (then the saved ones are retried
  with the bounded retries, `/run/gt-be98-wifi/failed/<dev>`).

While a radio has this record it has **no** `failed/<dev>` record: it runs.

### Service output

- Every `rc-service gt-be98-wifi start` / `reload` ends, per such radio,
  with the line
  `radio <dev> (<band>): previous settings running (<running>); the saved settings (<saved>) failed: <reason>`
  and the reload returns non-zero (the web UI's "saved, but apply failed:"
  shows that last line).
- `rc-service gt-be98-wifi status` prints the same line as an error and
  answers non-zero.
- syslog (`gt-be98-wifi`): `radio <dev>: its saved settings failed (hostapd: <state>): <reason>; running its previous settings (RESTORE-LAST-GOOD)`.

## What the web UI is expected to do (separate lane)

- Read `/run/gt-be98-wifi/previous/*` like `failed/*` (same parsing rules)
  and show, per radio: "previous settings running", the saved settings that
  failed (`saved`), why (`reason`), and since when.
- Offer **Revert**: store the `running` settings for that band (the keys of
  the radio block; `country=` only if it differs from the stored country),
  then apply as usual. The service then sees the running settings saved
  again and clears the record without restarting the radio.
- Offer **Retry**: apply again without a change is not enough (the same
  settings are never retried); the admin changes and saves the settings.
