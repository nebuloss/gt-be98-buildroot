#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""board-check.py BOARD_CONF [--driver bca_board.c] [--dts-text DTS]

The board descriptor (package/gt-be98-os/src/board/<board>/board.conf)
against the two places that cannot read it:
  --driver    open-wifi driver/bca_board.c, the Wi-Fi driver's board table
              (selected at probe by the device tree's root compatible): the
              row for BOARD_COMPATIBLE (or the default row, compatible NULL,
              when no row names it) must give exactly the descriptor's
              WIFI_RADIOS (role -> band, stock wl unit -> bcawl<unit>) and
              WIFI_MLO_MEMBERS (MLO index order)
  --dts-text  the compiled OS device tree as text (dtc -O dts): its root
              compatible must list BOARD_COMPATIBLE
Exit 1 with one line per disagreement; a driver without a board table
(an older pin) is reported and skipped.
"""
import re
import sys

ROLE_BAND = {'BCA_ROLE_2G': '2g', 'BCA_ROLE_5G': '5gl', 'BCA_ROLE_5G_LO': '5gl',
             'BCA_ROLE_5G_HI': '5gh', 'BCA_ROLE_6G': '6g'}


def conf(path):
    d = {}
    for line in open(path):
        m = re.match(r'^([A-Z0-9_]+)="?([A-Za-z0-9 =:,._+-]*)"?$', line.rstrip('\n'))
        if m:
            d[m.group(1)] = m.group(2)
    return d


def driver_rows(text):
    """[(compatible or None, {dom: (role, unit, mlo)})] in table order"""
    t = re.search(r'bca_boards\[\]\s*=\s*\{(.*?)\n\};', text, re.S)
    if not t:
        return None
    rows = []
    for blk in re.finditer(r'\{\s*\n?\s*\.compatible\s*=\s*(NULL|"[^"]*")(.*?)\n\t\},', t.group(1), re.S):
        comp = None if blk.group(1) == 'NULL' else blk.group(1).strip('"')
        doms = {}
        for m in re.finditer(r'\[(\d)\]\s*=\s*\{\s*(BCA_ROLE_[A-Z0-9_]+)\s*,\s*(?:\'.\'|0)\s*,\s*(-?\d+)\s*,\s*(-?\d+)', blk.group(2)):
            doms[int(m.group(1))] = (m.group(2), int(m.group(3)), int(m.group(4)))
        rows.append((comp, doms))
    return rows


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    c = conf(argv[1])
    args = dict(zip(argv[2::2], argv[3::2]))
    bad = []
    board, compat = c.get('BOARD', '?'), c.get('BOARD_COMPATIBLE', '')
    if '--driver' in args:
        rows = driver_rows(open(args['--driver']).read())
        if rows is None:
            print(f'board-check: {board}: {args["--driver"]}: no board table (an older driver): skipped')
        else:
            row = next((r for r in rows if r[0] == compat), None) or next((r for r in rows if r[0] is None), None)
            radios, mlo = {}, {}
            for dom, (role, unit, m) in sorted(row[1].items()):
                if role in ROLE_BAND and unit >= 0:
                    radios[ROLE_BAND[role]] = f'bcawl{unit}'
                    if m >= 0:
                        mlo[m] = f'bcawl{unit}'
            want = dict(p.split('=', 1) for p in c.get('WIFI_RADIOS', '').split())
            if radios != want:
                bad.append(f'WIFI_RADIOS {c.get("WIFI_RADIOS")!r} but the driver row '
                           f'({row[0] or "default"}) gives {" ".join(f"{b}={d}" for b, d in sorted(radios.items()))!r}')
            members = ' '.join(mlo[i] for i in sorted(mlo)) if len(mlo) >= 2 else ''
            if members != c.get('WIFI_MLO_MEMBERS', ''):
                bad.append(f'WIFI_MLO_MEMBERS {c.get("WIFI_MLO_MEMBERS")!r} but the driver row gives {members!r}')
    if '--dts-text' in args:
        t = open(args['--dts-text']).read()
        m = re.search(r'^/ \{.*?^\tcompatible = ([^;]*);', t, re.S | re.M)
        comps = re.findall(r'"([^"]*)"', m.group(1)) if m else []
        if compat not in comps:
            bad.append(f'BOARD_COMPATIBLE {compat!r} not in the device tree root compatible {comps}')
    for b in bad:
        print(f'board-check: {board}: {b}', file=sys.stderr)
    if not bad:
        print(f'board-check: {board}: descriptor agrees ({", ".join(k[2:] for k in args)})')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
