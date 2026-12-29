#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# GT-BE98 dev OS defaults for /etc/webui/platform.conf (on top of the
# delivered example): WAN_IF=rnr0 (the LAN port, a plain DHCP client, never
# bridged), MGMT_IF="eth0 rnr0 bhm0" (the UI on the USB lifeline, on the LAN
# port and on a mesh leaf's management address, gt-be98-mesh mgmt; needs a
# webui whose MGMT_IF takes a list), DNSMASQ_DNS=0, and no
# ALLOW_MULTI_PORT_BRIDGE (multi-port bridging stays off). The result is also
# installed as /usr/share/webui/platform.conf: a changed line here reaches a box
# that is updated, unless its owner set the key in platform.local.conf.
set -eu
f=${1:?platform.conf}
sed -i -E '/^(WAN_IF|MGMT_IF|DNSMASQ_DNS|ALLOW_MULTI_PORT_BRIDGE)=/d' "$f"
cat >> "$f" <<'CONF'

# --- GT-BE98 mainline dev OS defaults (gt-be98-webui package) ---------------
WAN_IF=rnr0
MGMT_IF="eth0 rnr0 bhm0"
DNSMASQ_DNS=0
CONF
