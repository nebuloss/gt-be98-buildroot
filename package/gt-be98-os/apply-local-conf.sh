#!/bin/sh
# SPDX-License-Identifier: GPL-2.0
# Apply the lab-specific values of the local configuration file to the
# rootfs (gt-be98-os target-finalize hook). Nothing lab-specific is in git:
# keys, addresses and host names come only from $GT_BE98_LOCAL_CONF.
#
# Keys used here (all optional):
#   SSH_AUTHORIZED_KEYS  file of public keys for root (one per line)
#   SSH_HOSTKEY_DIR      directory with ssh_host_{ed25519,ecdsa,rsa}_key[.pub]
#                        (stable host keys across rebuilds and reboots;
#                        build.sh creates it). Empty: new keys every boot.
#   TELNET_LIFELINE      auto (default: enabled only without an SSH key),
#                        yes, no
#   RNR0_FALLBACK        A.B.C.D/NN: static address dhcpcd falls back to on
#                        rnr0 when no DHCP server answers
#   USB_FALLBACK         the same for the USB lifeline
#   SYSLOG_REMOTE        host[:port]: forward all logs (UDP)
#   NETCONSOLE           netconsole= target (@/rnr0,6666@A.B.C.D/): written
#                        to /etc/conf.d/gt-be98-netconsole (kernel log over
#                        UDP, incl. oops/panic). Empty: netconsole off.
#   LAB_OVERLAY          directory of a lab's first-boot settings: each file
#                        (DIR/etc/...) REPLACES the image's default of the same
#                        path, keeping that file's mode; a path the image does
#                        not have, a non-file or a path outside etc/ is
#                        refused. Applied before BRIDGE_* (which then fills
#                        the station's ssid/security/passphrase). Refused in
#                        a release.
#   WEBUI_PASSWORD       web UI admin password (>= 6 characters), or
#   WEBUI_PASSWORD_HASH  SALT:HASH as the webui stores it (HASH =
#                        sha256(SALT || password), hex). Either one writes
#                        /etc/webui/auth.conf and ENABLES the webui service;
#                        neither: enabled with the first-login setup token
#                        when the binary has it (lab and release alike), else
#                        disabled (never first-run open setup on the LAN).
#   BRIDGE_SSID          RT-BE86U (the first-boot client Wi-Fi bridge,
#   BRIDGE_SECURITY      /etc/hostapd/networks.conf of board/rt-be86u): the
#   BRIDGE_PASSPHRASE    upstream network the station joins: its SSID (1-32
#                        bytes), security psk2sae (default) | psk2 | sae, and
#                        passphrase. Checked by the image's own generator
#                        (gt-be98-wifi-gen, -d 5gl=bcawl1) at build time; a
#                        refused value fails the build. Empty: the station
#                        only scans (set it in the web UI). Refused on any
#                        other board's image (no first-boot bridge there).
#
# GT_BE98_RELEASE=y (BR2_PACKAGE_GT_BE98_OS_RELEASE, build.sh RELEASE=1): a
# release image. Every key above that would put a lab secret or a lab
# address into the image is refused (SSH_HOSTKEY_DIR, WEBUI_PASSWORD[_HASH],
# SYSLOG_REMOTE, NETCONSOLE, RNR0_FALLBACK, USB_FALLBACK; ROOTFS_URL in
# post-image.sh); SSH_AUTHORIZED_KEYS keeps only "type base64" (no comment,
# no options); BRIDGE_SSID/BRIDGE_PASSPHRASE too (a lab network's name and
# secret); no host keys (gt-be98-hostkeys makes them on the box); the
# web UI, when installed, is enabled without a password and asks for the
# first-login setup token (gt-be98-webui-guard checks that the binary has it).
set -eu
: "${TARGET_DIR:?}"
CONF=${GT_BE98_LOCAL_CONF:-}
SSH_AUTHORIZED_KEYS=
SSH_HOSTKEY_DIR=
TELNET_LIFELINE=auto
RNR0_FALLBACK=
USB_FALLBACK=
SYSLOG_REMOTE=
NETCONSOLE=
LAB_OVERLAY=
WEBUI_PASSWORD=
WEBUI_PASSWORD_HASH=
BRIDGE_SSID=
BRIDGE_SECURITY=
BRIDGE_PASSPHRASE=
if [ -n "$CONF" ]; then
	[ -f "$CONF" ] || { echo "gt-be98-os: local configuration $CONF missing" >&2; exit 1; }
	. "$CONF"
fi
warn() { echo "gt-be98-os: WARNING: $*" >&2; }
REL=${GT_BE98_RELEASE:-}
if [ "$REL" = y ]; then
	bad=
	for k in SSH_HOSTKEY_DIR WEBUI_PASSWORD WEBUI_PASSWORD_HASH SYSLOG_REMOTE NETCONSOLE \
		RNR0_FALLBACK USB_FALLBACK BRIDGE_SSID BRIDGE_PASSPHRASE LAB_OVERLAY; do
		eval "v=\${$k}"
		[ -z "$v" ] || bad="$bad $k"
	done
	[ -z "$bad" ] || { echo "gt-be98-os: RELEASE=1: these local-configuration keys must be empty in a release image:$bad" >&2; exit 1; }
fi

# root: no password login at all (sshd keys only; "*" is not "locked" for sshd)
if [ -f "$TARGET_DIR/etc/shadow" ]; then
	sed -i 's/^root:[^:]*:/root:*:/' "$TARGET_DIR/etc/shadow"
fi

# --- SSH authorized keys ----------------------------------------------------------
AK=$TARGET_DIR/etc/ssh/authorized_keys/root
mkdir -p "$TARGET_DIR/etc/ssh/authorized_keys"
rm -f "$AK"
nkeys=0
if [ -n "$SSH_AUTHORIZED_KEYS" ]; then
	[ -f "$SSH_AUTHORIZED_KEYS" ] || { echo "gt-be98-os: $SSH_AUTHORIZED_KEYS missing" >&2; exit 1; }
	if [ "$REL" = y ]; then
		# public keys only, without the comment (user@host of whoever made it)
		grep -E '^(ssh-|ecdsa-|sk-)' "$SSH_AUTHORIZED_KEYS" | awk '{ print $1, $2 }' > "$AK" || true
	else
		grep -E '^(ssh-|ecdsa-|sk-)' "$SSH_AUTHORIZED_KEYS" > "$AK" || true
	fi
	nkeys=$(wc -l < "$AK")
	chmod 0644 "$AK"
fi
[ "$nkeys" -gt 0 ] || { warn "no SSH authorized key: ssh login impossible"; rm -f "$AK"; }

# --- SSH host keys ----------------------------------------------------------------
rm -f "$TARGET_DIR"/etc/ssh/ssh_host_*
if [ "$REL" = y ]; then
	echo "gt-be98-os: release: no SSH host keys in the image (gt-be98-hostkeys makes them at first boot, kept in /jffs)"
elif [ -n "$SSH_HOSTKEY_DIR" ]; then
	for t in ed25519 ecdsa rsa; do
		k=$SSH_HOSTKEY_DIR/ssh_host_${t}_key
		[ -f "$k" ] && [ -f "$k.pub" ] || { warn "$k missing"; continue; }
		install -m 0600 "$k" "$TARGET_DIR/etc/ssh/ssh_host_${t}_key"
		install -m 0644 "$k.pub" "$TARGET_DIR/etc/ssh/ssh_host_${t}_key.pub"
	done
else
	warn "no SSH_HOSTKEY_DIR: sshd generates new host keys at every boot"
fi

# --- telnet lifeline --------------------------------------------------------------
RL=$TARGET_DIR/etc/runlevels/default
rm -f "$RL/gt-be98-telnet"
case "$TELNET_LIFELINE" in
yes) en=1 ;;
no) en=0 ;;
*) [ "$nkeys" -gt 0 ] && en=0 || en=1 ;;
esac
if [ $en = 1 ]; then
	ln -s /etc/init.d/gt-be98-telnet "$RL/gt-be98-telnet"
	warn "gt-be98-telnet enabled: passwordless root telnet on the USB lifeline"
fi

# --- dhcpcd static fallbacks ------------------------------------------------------
DC=$TARGET_DIR/etc/dhcpcd.conf
sed -i '/^# --- local fallbacks/,$d' "$DC"
valid_cidr() { echo "$1" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$'; }
if [ -n "$RNR0_FALLBACK$USB_FALLBACK" ]; then
	echo "# --- local fallbacks (build time, local configuration) ---" >> "$DC"
	if [ -n "$RNR0_FALLBACK" ]; then
		valid_cidr "$RNR0_FALLBACK" || { echo "RNR0_FALLBACK: A.B.C.D/NN" >&2; exit 1; }
		printf 'profile fb_rnr0\nstatic ip_address=%s\n\ninterface rnr0\nfallback fb_rnr0\n\n' \
			"$RNR0_FALLBACK" >> "$DC"
	fi
	if [ -n "$USB_FALLBACK" ]; then
		valid_cidr "$USB_FALLBACK" || { echo "USB_FALLBACK: A.B.C.D/NN" >&2; exit 1; }
		for i in eth0 usb0; do
			printf 'profile fb_%s\nstatic ip_address=%s\n\ninterface %s\nfallback fb_%s\n\n' \
				"$i" "$USB_FALLBACK" "$i" "$i" >> "$DC"
		done
	fi
fi

# --- remote syslog ----------------------------------------------------------------
rm -f "$TARGET_DIR/etc/syslog.d/60-remote.conf"
if [ -n "$SYSLOG_REMOTE" ]; then
	echo "*.*	@$SYSLOG_REMOTE" > "$TARGET_DIR/etc/syslog.d/60-remote.conf"
fi
# --- netconsole target (gt-be98-netconsole) ---------------------------------------
# always rewritten: a target left by an earlier build of the same output
# directory must not survive into this one
NCF=$TARGET_DIR/etc/conf.d/gt-be98-netconsole
[ ! -f "$NCF" ] || sed -i 's|^NETCONSOLE=.*|NETCONSOLE=|' "$NCF"
if [ -n "$NETCONSOLE" ]; then
	case "$NETCONSOLE" in
	*[!A-Za-z0-9.:/@,+\;_-]*) echo "NETCONSOLE: unexpected characters" >&2; exit 1 ;;
	*@*/*,*@*) ;;
	*) echo "NETCONSOLE: [+][sport]@[sip]/[dev],[tport]@A.B.C.D/[mac]" >&2; exit 1 ;;
	esac
	sed -i "s|^NETCONSOLE=.*|NETCONSOLE=\"$NETCONSOLE\"|" "$TARGET_DIR/etc/conf.d/gt-be98-netconsole"
fi
# --- a lab's first-boot settings (LAB_OVERLAY): replace existing defaults only ---
overlay=none
if [ -n "$LAB_OVERLAY" ]; then
	[ -d "$LAB_OVERLAY" ] || { echo "gt-be98-os: LAB_OVERLAY=$LAB_OVERLAY: not a directory" >&2; exit 1; }
	bad=$(cd "$LAB_OVERLAY" && { find . ! -type d ! -type f; find . -type f ! -path './etc/*'; })
	[ -z "$bad" ] || { echo "gt-be98-os: LAB_OVERLAY: only regular files under etc/:" $bad >&2; exit 1; }
	n=0
	for f in $(cd "$LAB_OVERLAY" && find etc -type f | sort); do
		case "$f" in *[!A-Za-z0-9._/-]*) echo "gt-be98-os: LAB_OVERLAY: $f: unexpected characters" >&2; exit 1 ;; esac
		[ -f "$TARGET_DIR/$f" ] && [ ! -L "$TARGET_DIR/$f" ] ||
			{ echo "gt-be98-os: LAB_OVERLAY: $f: the image has no such default to replace" >&2; exit 1; }
		cat "$LAB_OVERLAY/$f" > "$TARGET_DIR/$f"
		n=$((n + 1))
	done
	overlay="$n file(s)"
fi
# --- the client Wi-Fi bridge's upstream (RT-BE86U first-boot default) -----------
NC=$TARGET_DIR/etc/hostapd/networks.conf
bridge=none
if [ -n "$BRIDGE_SSID$BRIDGE_PASSPHRASE$BRIDGE_SECURITY" ]; then
	grep -q 'FIRST-BOOT DEFAULT' "$NC" 2>/dev/null && grep -qx 'station=5gl' "$NC" ||
		{ echo "gt-be98-os: BRIDGE_*: this image has no first-boot client bridge ($NC; RT-BE86U only)" >&2; exit 1; }
	[ -n "$BRIDGE_SSID" ] || { echo "gt-be98-os: BRIDGE_PASSPHRASE/BRIDGE_SECURITY without BRIDGE_SSID" >&2; exit 1; }
	case "$BRIDGE_SSID$BRIDGE_PASSPHRASE" in *"
"*) echo "gt-be98-os: BRIDGE_SSID/BRIDGE_PASSPHRASE: one line each" >&2; exit 1 ;; esac
	case "${BRIDGE_SECURITY:-psk2sae}" in psk2sae|psk2|sae) ;; *)
		echo "gt-be98-os: BRIDGE_SECURITY=$BRIDGE_SECURITY: psk2sae, psk2 or sae" >&2; exit 1 ;; esac
	# the station block's own lines, right after station=5gl (ENVIRON: the
	# values are never parsed as awk escapes or sed patterns)
	BS=$BRIDGE_SSID BP=$BRIDGE_PASSPHRASE BY=${BRIDGE_SECURITY:-psk2sae} \
	awk '/^(ssid|security|passphrase)=/ { next }
		{ print }
		$0 == "station=5gl" { print "ssid=" ENVIRON["BS"]; print "security=" ENVIRON["BY"]
			if (ENVIRON["BP"] != "") print "passphrase=" ENVIRON["BP"] }' "$NC" > "$NC.new"
	mv "$NC.new" "$NC"
	chmod 0600 "$NC"
	# the image's own generator, as the box will run it
	G=$TARGET_DIR/usr/sbin/gt-be98-wifi-gen
	if [ -f "$G" ]; then
		GT=$(mktemp -d)
		# [BOARD-GATE] the board line the image's /etc/gt-be98-release will carry
		# (written after this script, so not read from the target): GT_BE98_BOARD
		# from gt-be98-os.mk, empty on a GT-BE98
		: > "$GT/release"; [ -z "${GT_BE98_BOARD:-}" ] || echo "board $GT_BE98_BOARD" > "$GT/release"
		GT_BE98_RELEASE_FILE=$GT/release sh "$G" -n "$NC" -o "$GT/o" -s "$GT/slots" -m "5gl=00:00:5e:00:53:a4" -C 4 -d "5gl=bcawl1" \
			-L "$TARGET_DIR/etc/gt-be98-networks.conf" > "$GT/err" 2>&1 ||
			{ echo "gt-be98-os: BRIDGE_*: refused by gt-be98-wifi-gen:" >&2; sed 's/^/  /' "$GT/err" >&2; rm -rf "$GT"; exit 1; }
		rm -rf "$GT"
	fi
	bridge="upstream set (${BRIDGE_SECURITY:-psk2sae})"
fi

# --- web UI password -> /etc/webui/auth.conf, enable the service -------------------
AUTH=$TARGET_DIR/etc/webui/auth.conf
rm -f "$AUTH" "$RL/webui" "$RL/gt-be98-webui-guard"
webui=no
if [ -x "$TARGET_DIR/usr/sbin/webui" ]; then
	salt= hash=
	if [ -n "$WEBUI_PASSWORD_HASH" ]; then
		salt=${WEBUI_PASSWORD_HASH%%:*}; hash=${WEBUI_PASSWORD_HASH#*:}
		echo "$hash" | grep -qE '^[0-9a-f]{64}$' && [ -n "$salt" ] && [ "$salt" != "$WEBUI_PASSWORD_HASH" ] ||
			{ echo "WEBUI_PASSWORD_HASH: SALT:HASH (HASH = 64 hex)" >&2; exit 1; }
	elif [ -n "$WEBUI_PASSWORD" ]; then
		[ ${#WEBUI_PASSWORD} -ge 6 ] || { echo "WEBUI_PASSWORD: at least 6 characters" >&2; exit 1; }
		salt=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
		hash=$(printf '%s%s' "$salt" "$WEBUI_PASSWORD" | sha256sum | cut -d' ' -f1)
	fi
	if [ -n "$hash" ]; then
		mkdir -p "$TARGET_DIR/etc/webui"
		( umask 077; printf 'SALT=%s\nHASH=%s\n' "$salt" "$hash" > "$AUTH" )
		ln -s /etc/init.d/gt-be98-webui-guard "$RL/gt-be98-webui-guard"
		ln -s /etc/init.d/webui "$RL/webui"
		webui=enabled
	elif [ "$REL" = y ] || grep -aq 'setup-token' "$TARGET_DIR/usr/sbin/webui"; then
		# first login with the setup token; the guard refuses a binary
		# without it at boot (it would be open to the LAN). A lab image
		# without a password starts the same way as a release (it used to
		# leave the webui disabled: "stopped" on every lab twin of a release)
		grep -aq 'setup-token' "$TARGET_DIR/usr/sbin/webui" ||
			warn "release: this webui binary has no first-login setup token: gt-be98-webui-guard will not start it"
		ln -s /etc/init.d/gt-be98-webui-guard "$RL/gt-be98-webui-guard"
		ln -s /etc/init.d/webui "$RL/webui"
		webui="enabled, no password (first login: setup token in /run/webui/setup-token)"
	else
		webui="installed, disabled (no WEBUI_PASSWORD, and this webui has no setup token)"
	fi
fi
echo "gt-be98-os: local configuration applied (release: ${REL:-n}, keys: $nkeys, telnet: $en, webui: $webui, bridge: $bridge, overlay: $overlay)"
