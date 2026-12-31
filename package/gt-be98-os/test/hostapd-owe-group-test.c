// SPDX-License-Identifier: GPL-2.0
/*
 * hostapd-owe-group-test: board patch 0026 (CVE-2026-151535) on the BUILD host, linked against the objects of a host
 * build of the OS's hostapd tree (build-hostapd-owe-group-test.sh). A test driver stands in for open-wifi, which owns
 * the login: its question about an OWE association comes as EVENT_UPDATE_DH, the answer goes to update_dh_ie, then
 * the association is reported. The station here does its half for real: ECDH, PMK, PTK, MIC.
 *   A  a station joins an OWE network with group 19, through the whole 4-way handshake
 *   B  the same station comes back without having left, with group 21 (and 20): a message 2 of 100 octets (one octet of
 *      key data behind a MIC of group 19's length) is refused and touches no octet behind its buffer (the address check of
 *      the compiler ends the test if it does)
 *   C  its proper message 2 then completes the login: message 1 already has the MIC length of the new group
 *   D  back to the smaller group: joins too
 *   E  the check holds on its own, when the two lengths differ for another reason than an earlier login
 * Exit 0 GREEN, 1 RED (or the exit code of the address check).
 */
#include "utils/includes.h"
#include "utils/common.h"
#include "utils/eloop.h"
#include "utils/wpabuf.h"
#include "common/ieee802_11_defs.h"
#include "common/ieee802_1x_defs.h"
#include "common/eapol_common.h"
#include "common/wpa_common.h"
#include "crypto/crypto.h"
#include "crypto/random.h"
#include "crypto/sha256.h"
#include "crypto/sha384.h"
#include "crypto/sha512.h"
#include "drivers/driver.h"
#include "ap/hostapd.h"
#include "ap/ap_config.h"
#include "ap/sta_info.h"
#include "ap/wpa_auth.h"
#include "ap/wpa_auth_i.h"
#include "ap/wpa_auth_glue.h"

struct hostapd_config * hostapd_config_read(const char *fname);

static int bad;
#define CHECK(c, ...) do { if (c) { printf("ok   "); } else { printf("RED  "); bad++; } printf(__VA_ARGS__); printf("\n"); } while (0)

/* ── the driver ── */
static u8 dh_ans[600], tx[1024];
static size_t dh_ans_len, tx_len;
static int dh_status, n_tx, n_gone;

static int t_update_dh_ie(void *priv, const u8 *peer, u16 status, const u8 *ie, size_t len)
{
	dh_status = status;
	dh_ans_len = ie && len <= sizeof(dh_ans) ? len : 0;
	os_memcpy(dh_ans, ie, dh_ans_len);
	return 0;
}

static int t_send_eapol(void *priv, const u8 *addr, const u8 *d, size_t len, int enc, const u8 *own, u32 flags, int link)
{
	if (len <= sizeof(tx)) {
		os_memcpy(tx, d, len);
		tx_len = len;
		n_tx++;
	}
	return 0;
}

static int t_gone(void *priv, const u8 *own, const u8 *addr, u16 reason, int link)
{
	n_gone++;
	return 0;
}

static const struct wpa_driver_ops t_drv = {
	.name = "none",
	.desc = "test device SME",
	.update_dh_ie = t_update_dh_ie,
	.hapd_send_eapol = t_send_eapol,
	.sta_disassoc = t_gone,
	.sta_deauth = t_gone,
};
const struct wpa_driver_ops *const wpa_drivers[] = { &t_drv, NULL };

/* ── the station ── */
static struct hostapd_data h;
static struct hostapd_iface iface;
static struct hostapd_iface *ifaces[1] = { &iface };
static struct hapd_interfaces interfaces;
static const char ssid[] = "owe-test";
static u8 rsn[32], pmk[64], snonce[32];
static size_t rsn_len, pmk_len;
static struct wpa_ptk ptk;

static size_t miclen(int group)
{
	return group == 19 ? 16 : group == 20 ? 24 : 32;
}

static int hm(int group, const u8 *key, size_t klen, const u8 *d, size_t len, u8 *mac)
{
	return group == 19 ? hmac_sha256(key, klen, d, len, mac) :
		group == 20 ? hmac_sha384(key, klen, d, len, mac) : hmac_sha512(key, klen, d, len, mac);
}

static struct wpabuf * pad(struct wpabuf *b, size_t n)
{
	return wpabuf_zeropad(b, n);
}

/* associate with GROUP: the driver's question, hostapd's element, the PMK, the driver's report */
static struct sta_info * assoc(const u8 *sta, int group)
{
	size_t prime = group == 19 ? 32 : group == 20 ? 48 : 66;
	struct crypto_ecdh *ec = crypto_ecdh_init(group);
	struct wpabuf *pub, *z;
	union wpa_event_data ev;
	u8 b[256], *p = b, c[66], prk[64], hk[2 * 66 + 2];
	const u8 *a;
	struct sta_info *s;

	pub = ec ? pad(crypto_ecdh_get_pubkey(ec, 0), prime) : NULL;
	if (!pub)
		return NULL;
	os_memcpy(c, wpabuf_head(pub), prime);
	wpabuf_free(pub);
	*p++ = WLAN_EID_SSID; *p++ = os_strlen(ssid); os_memcpy(p, ssid, os_strlen(ssid)); p += os_strlen(ssid);
	*p++ = WLAN_EID_SUPP_RATES; *p++ = 1; *p++ = 0x8c;
	os_memcpy(p, rsn, rsn_len); p += rsn_len;
	*p++ = WLAN_EID_EXTENSION; *p++ = 3 + prime; *p++ = WLAN_EID_EXT_OWE_DH_PARAM;
	WPA_PUT_LE16(p, group); p += 2;
	os_memcpy(p, c, prime); p += prime;

	os_memset(&ev, 0, sizeof(ev));
	ev.update_dh.peer = sta;
	ev.update_dh.ie = b;
	ev.update_dh.ie_len = p - b;
	ev.update_dh.assoc_link_id = -1;
	dh_status = -1;
	wpa_supplicant_event(&h, EVENT_UPDATE_DH, &ev);
	a = dh_ans_len ? get_ie_ext(dh_ans, dh_ans_len, WLAN_EID_EXT_OWE_DH_PARAM) : NULL;
	if (dh_status || !a || a[1] != 3 + prime || WPA_GET_LE16(a + 3) != group)
		return NULL;
	z = pad(crypto_ecdh_set_peerkey(ec, 0, a + 5, prime), prime);
	crypto_ecdh_deinit(ec);
	if (!z)
		return NULL;
	os_memcpy(hk, c, prime);
	os_memcpy(hk + prime, a + 5, prime);
	WPA_PUT_LE16(hk + 2 * prime, group);
	pmk_len = 2 * miclen(group);
	if (hm(group, hk, 2 * prime + 2, wpabuf_head(z), prime, prk))
		return NULL;
	wpabuf_free(z);
	if (group == 19)
		hmac_sha256_kdf(prk, pmk_len, NULL, (const u8 *) "OWE Key Generation", 18, pmk, pmk_len);
	else if (group == 20)
		hmac_sha384_kdf(prk, pmk_len, NULL, (const u8 *) "OWE Key Generation", 18, pmk, pmk_len);
	else
		hmac_sha512_kdf(prk, pmk_len, NULL, (const u8 *) "OWE Key Generation", 18, pmk, pmk_len);
	n_tx = 0;
	tx_len = 0;
	if (hostapd_notif_assoc(&h, sta, b, p - b, NULL, 0, NULL, 0) != 0)
		return NULL;
	s = ap_get_sta(&h, sta);
	return s && s->wpa_sm ? s : NULL;
}

/* hostapd's last EAPOL-Key frame has a MIC of N octets */
static bool tx_mic_is(size_t n)
{
	size_t kd = sizeof(struct ieee802_1x_hdr) + sizeof(struct wpa_eapol_key) + n;

	return tx_len >= kd + 2 && tx_len == kd + 2 + WPA_GET_BE16(tx + kd);
}

/* send an EAPOL-Key frame in a buffer of exactly its size. SMALL: the attack, a MIC of 16 octets whatever the group
 * and one octet of key data (without key data it would count as a message 4): 100 octets */
static void eapol(const u8 *sta, int group, u16 info, const u8 *kd, size_t kd_len, bool small)
{
	size_t ml = small ? 16 : miclen(group), n = sizeof(struct ieee802_1x_hdr) + sizeof(struct wpa_eapol_key) + ml + 2 + kd_len;
	u8 *f = os_zalloc(n);
	struct ieee802_1x_hdr *eh = (struct ieee802_1x_hdr *) f;
	struct wpa_eapol_key *k = (struct wpa_eapol_key *) (eh + 1);
	const struct wpa_eapol_key *m = (const struct wpa_eapol_key *) (tx + sizeof(*eh));
	union wpa_event_data ev;
	u8 *mic;

	eh->version = 2;
	eh->type = IEEE802_1X_TYPE_EAPOL_KEY;
	eh->length = host_to_be16(n - sizeof(*eh));
	k->type = EAPOL_KEY_TYPE_RSN;
	WPA_PUT_BE16(k->key_info, info);
	os_memcpy(k->replay_counter, m->replay_counter, 8);
	os_memcpy(k->key_nonce, snonce, 32);
	mic = (u8 *) (k + 1);
	WPA_PUT_BE16(mic + ml, kd_len);
	if (kd_len)
		os_memcpy(mic + ml + 2, kd, kd_len);
	if (!small)
		wpa_eapol_key_mic(ptk.kck, ptk.kck_len, WPA_KEY_MGMT_OWE, ptk.hash_alg, 0, f, n, mic);
	os_memset(&ev, 0, sizeof(ev));
	ev.eapol_rx.src = sta;
	ev.eapol_rx.data = f;
	ev.eapol_rx.data_len = n;
	ev.eapol_rx.link_id = -1;
	wpa_supplicant_event(&h, EVENT_EAPOL_RX, &ev);
	os_free(f);
}

/* the station's PTK from message 1 */
static void keys(const u8 *sta)
{
	const struct wpa_eapol_key *m = (const struct wpa_eapol_key *) (tx + sizeof(struct ieee802_1x_hdr));

	random_get_bytes(snonce, 32);
	os_memset(&ptk, 0, sizeof(ptk));
	wpa_pmk_to_ptk(pmk, pmk_len, "Pairwise key expansion", h.own_addr, sta, m->key_nonce, snonce, &ptk,
		       WPA_KEY_MGMT_OWE, WPA_CIPHER_CCMP, NULL, 0, 0);
}

/* messages 2 to 4 after a message 1; true = authorized */
static bool shake(const u8 *sta, struct sta_info *s, int group)
{
	int n = n_tx;

	keys(sta);
	eapol(sta, group, WPA_KEY_INFO_KEY_TYPE | WPA_KEY_INFO_MIC, rsn, rsn_len, false);
	if (n_tx == n || !(WPA_GET_BE16(tx + sizeof(struct ieee802_1x_hdr) + 1) & WPA_KEY_INFO_INSTALL))
		return false;	/* no message 3 */
	eapol(sta, group, WPA_KEY_INFO_KEY_TYPE | WPA_KEY_INFO_MIC | WPA_KEY_INFO_SECURE, NULL, 0, false);
	return ap_sta_is_authorized(s) && s->wpa_sm->PTK_valid && os_memcmp(s->wpa_sm->PTK.tk, ptk.tk, 16) == 0;
}

/* back without having left: SA Query stayed without an answer, as from a station that lost its keys */
static struct sta_info * again(const u8 *sta, int group)
{
	struct sta_info *s = ap_get_sta(&h, sta);

	if (s)
		s->sa_query_timed_out = 1;
	return assoc(sta, group);
}

static void config(const char *path)
{
	FILE *f = fopen(path, "w");

	if (!f)
		exit(1);
	fprintf(f, "interface=owe0\ndriver=none\nssid=%s\nhw_mode=a\nchannel=36\nwpa=2\nwpa_key_mgmt=OWE\n"
		"rsn_pairwise=CCMP\nieee80211w=2\ndisable_pmksa_caching=1\n", ssid);
	fclose(f);
	iface.conf = hostapd_config_read(path);
	if (!iface.conf)
		exit(1);
	iface.interfaces = &interfaces;
	interfaces.iface = ifaces;
	interfaces.count = 1;
	interfaces.for_each_interface = hostapd_for_each_interface;
	h.iconf = iface.conf;
	h.conf = iface.conf->bss[0];
	h.iface = &iface;
	h.driver = &t_drv;
	h.drv_priv = &h;
	h.msg_ctx = &h;
	iface.bss = os_zalloc(sizeof(void *));
	iface.bss[0] = &h;
	iface.num_bss = 1;
	iface.state = HAPD_IFACE_ENABLED;
	h.started = 1;
	os_memcpy(h.own_addr, "\x02\xaa\xaa\xaa\xaa\x01", 6);
}

int main(int argc, char **argv)
{
	static const u8 r[] = { WLAN_EID_RSN, 20, 1, 0, 0, 0x0f, 0xac, 4, 1, 0, 0, 0x0f, 0xac, 4, 1, 0, 0, 0x0f, 0xac, 18,
				0xc0, 0 };	/* CCMP, CCMP, OWE, PMF capable and required */
	static const int next[] = { 21, 20 };
	struct sta_info *s;
	int i, n;

	setvbuf(stdout, NULL, _IOLBF, 0);
	if (argc > 2)
		wpa_debug_level = MSG_DEBUG;
	if (eloop_init() || argc < 2)
		return 1;
	os_memcpy(rsn, r, sizeof(r));
	rsn_len = sizeof(r);
	config(argv[1]);
	if (hostapd_setup_wpa(&h)) {
		printf("RED  setup\n");
		return 1;
	}
	wpa_init_keys(h.wpa_auth);

	for (i = 0; i < 2; i++) {
		const u8 sta[6] = { 2, 0, 0, 0, 0, 1 + i };
		struct wpa_state_machine *sm;
		int g = next[i];

		s = assoc(sta, 19);
		CHECK(s && n_tx == 1 && tx_mic_is(16), "A group 19: associated, message 1 has a MIC of 16 octets");
		if (!s)
			return 1;
		CHECK(shake(sta, s, 19), "A group 19: the 4-way handshake ends authorized, both sides with the same key");
		sm = s->wpa_sm;

		s = again(sta, g);
		CHECK(s && s->wpa_sm == sm && n_tx == 1, "B back with group %d without having left: the same state machine, a new message 1", g);
		if (!s)
			return 1;
		CHECK(tx_mic_is(miclen(g)), "C message 1 has the MIC length of group %d (%zu octets)", g, miclen(g));
		n = n_tx;
		keys(sta);
		eapol(sta, g, WPA_KEY_INFO_KEY_TYPE | WPA_KEY_INFO_MIC, (const u8 *) "", 1, true);
		CHECK(n_tx == n && !sm->PTK_valid, "B a message 2 of 100 octets is refused, nothing written behind it");
		CHECK(shake(sta, s, g), "C group %d: the proper message 2 completes the login", g);

		s = again(sta, 19);
		CHECK(s && tx_mic_is(16) && shake(sta, s, 19), "D back to group 19: joins");

		s = again(sta, g);
		if (!s)
			return 1;
		n = n_tx;
		s->wpa_sm->hash_alg = RSN_HASH_SHA256;	/* the first length check of wpa_receive() is the wrong one */
		keys(sta);
		eapol(sta, g, WPA_KEY_INFO_KEY_TYPE | WPA_KEY_INFO_MIC, (const u8 *) "", 1, true);
		CHECK(n_tx == n && !s->wpa_sm->PTK_valid, "E group %d, the first check wrong: refused, nothing written behind it", g);
	}
	CHECK(n_gone == 0, "no station was sent away (%d)", n_gone);
	printf("%s\n", bad ? "RED" : "GREEN");
	return bad ? 1 : 0;
}
