// SPDX-License-Identifier: GPL-2.0
/*
 * hostapd-ft-pmf-test: board patches 0024 and 0025 (802.11r on a device-SME driver), on the BUILD host, linked
 * against the objects of a host build of the OS's hostapd tree (build-hostapd-ft-pmf-test.sh). A test driver stands
 * in for open-wifi: no AP_SME flag, the vendor command FT_AUTH_RESP is caught, keys and disconnects are counted.
 * A station on a WPA2/FT-PSK network with optional PMF:
 *   A  an FT Authentication frame in the name of an associated PMF station (a replay: nothing in it is protected)
 *      changes nothing of its association: same state machine, same PTK, same login algorithm (CVE-2026-156772);
 *      the firmware still gets its answer, with the keys of the new exchange
 *   B  a Reassociation Request with a wrong MIC, or without an FTE, gets SA Query; the association stays
 *   C  the station's own request (right MIC) replaces the association, with the PTK of the new exchange
 *   D  after C: the same request again, without a new FT Authentication, gets SA Query and installs no key
 *   E  a station without PMF roams as before
 *   F  the GTK in the first FT answer of a network is the one the network keeps (0025)
 *   G  with ft_over_ds=0 a frame of the wired "over the DS" protocol adds no station (0025)
 * Exit 0 GREEN, 1 RED.
 */
#include "utils/includes.h"
#include "utils/common.h"
#include "utils/eloop.h"
#include "common/ieee802_11_defs.h"
#include "common/ieee802_11_common.h"
#include "common/wpa_common.h"
#include "crypto/random.h"
#include "drivers/driver.h"
#include "eapol_auth/eapol_auth_sm.h"
#include "ap/hostapd.h"
#include "ap/ap_config.h"
#include "ap/sta_info.h"
#include "ap/ieee802_11.h"
#include "ap/ieee802_1x.h"
#include "ap/wpa_auth.h"
#include "ap/wpa_auth_i.h"
#include "ap/wpa_auth_glue.h"

struct hostapd_config * hostapd_config_read(const char *fname);

static int bad;
#define CHECK(c, ...) do { if (c) { printf("ok   "); } else { printf("RED  "); bad++; } printf(__VA_ARGS__); printf("\n"); } while (0)

/* the driver: wlc_fbt_auth_resp_t as patch 0008 sends it */
static u8 ans[1024];
static size_t ans_len;
static int n_ans, n_key, n_disassoc, n_saq;
static u8 last_tk[32];

static int t_vendor_cmd(void *priv, unsigned int vid, unsigned int cmd, const u8 *data, size_t len,
			enum nested_attr n, struct wpabuf *buf)
{
	if (vid == 0x001018 && cmd == 0x4601 && len <= sizeof(ans)) {
		os_memcpy(ans, data, len);
		ans_len = len;
		n_ans++;
	}
	return 0;
}

static int t_set_key(void *priv, struct wpa_driver_set_key_params *p)
{
	if (p->addr && !is_broadcast_ether_addr(p->addr) && p->key_len) {
		n_key++;
		os_memcpy(last_tk, p->key, p->key_len > 32 ? 32 : p->key_len);
	}
	return 0;
}

static int t_gone(void *priv, const u8 *own, const u8 *addr, u16 reason, int link)
{
	n_disassoc++;
	return 0;
}

static int t_send_mlme(void *priv, const u8 *d, size_t len, int noack, unsigned int freq, const u16 *csa, size_t ncsa,
		       int no_enc, unsigned int wait, int link)
{
	if (len >= 26 && (d[0] & 0xfc) == 0xd0 && d[24] == WLAN_ACTION_SA_QUERY)
		n_saq++;
	return 0;
}

static const struct wpa_driver_ops t_drv = {
	.name = "none",
	.desc = "test device SME",
	.vendor_cmd = t_vendor_cmd,
	.set_key = t_set_key,
	.sta_disassoc = t_gone,
	.sta_deauth = t_gone,
	.send_mlme = t_send_mlme,
};
const struct wpa_driver_ops *const wpa_drivers[] = { &t_drv, NULL };

/* ── the station's half of FT ── */
static struct hostapd_data h;
static struct hostapd_iface iface;
static struct hostapd_iface *ifaces[1] = { &iface };
static struct hapd_interfaces interfaces;
static const char ssid[] = "ft-test";
static u8 r1kh[6], r0kh[32], pmk_r0[64], r0name[16], pmk_r1[64], r1name[16], snonce[32];
static size_t r0kh_len;
static struct wpa_ptk ptk;

static size_t rsne(u8 *b, const u8 *pmkid, int mfp)
{
	u8 *p = b;

	*p++ = WLAN_EID_RSN;
	*p++ = 0;
	WPA_PUT_LE16(p, 1); p += 2;
	WPA_PUT_BE32(p, RSN_CIPHER_SUITE_CCMP); p += 4;
	WPA_PUT_LE16(p, 1); p += 2;
	WPA_PUT_BE32(p, RSN_CIPHER_SUITE_CCMP); p += 4;
	WPA_PUT_LE16(p, 1); p += 2;
	WPA_PUT_BE32(p, RSN_AUTH_KEY_MGMT_FT_PSK); p += 4;
	WPA_PUT_LE16(p, mfp ? WPA_CAPABILITY_MFPC : 0); p += 2;
	if (pmkid) {
		WPA_PUT_LE16(p, 1); p += 2;
		os_memcpy(p, pmkid, 16); p += 16;
	}
	b[1] = p - b - 2;
	return p - b;
}

static size_t mdie(u8 *b)
{
	b[0] = WLAN_EID_MOBILITY_DOMAIN;
	b[1] = 3;
	os_memcpy(b + 2, h.conf->mobility_domain, 2);
	b[4] = 0;	/* over the air */
	return 5;
}

/* the FTE; anonce NULL = the Authentication frame (no MIC, no R1KH-ID) */
static size_t ftie(u8 *b, const u8 *anonce, u8 **mic)
{
	u8 *p = b;

	*p++ = WLAN_EID_FAST_BSS_TRANSITION;
	*p++ = 0;
	*p++ = 0; *p++ = anonce ? 3 : 0;	/* MIC control: element count */
	*mic = p;
	os_memset(p, 0, 16); p += 16;
	if (anonce)
		os_memcpy(p, anonce, 32);
	else
		os_memset(p, 0, 32);
	p += 32;
	os_memcpy(p, snonce, 32); p += 32;
	if (anonce) {
		*p++ = FTIE_SUBELEM_R1KH_ID; *p++ = 6;
		os_memcpy(p, r1kh, 6); p += 6;
	}
	*p++ = FTIE_SUBELEM_R0KH_ID; *p++ = r0kh_len;
	os_memcpy(p, r0kh, r0kh_len); p += r0kh_len;
	b[1] = p - b - 2;
	return p - b;
}

/* the FT Authentication frame as the driver hands it on (WLC_E_FBT: algorithm 2, transaction 1, status 0) */
static void ft_auth(const u8 *sta, int mfp)
{
	u8 f[512], *p, *mic;
	struct ieee80211_mgmt *m = (struct ieee80211_mgmt *) f;
	struct hostapd_frame_info fi;
	static u16 seq;

	os_memset(&fi, 0, sizeof(fi));
	os_memset(f, 0, sizeof(f));
	random_get_bytes(snonce, 32);
	m->frame_control = IEEE80211_FC(WLAN_FC_TYPE_MGMT, WLAN_FC_STYPE_AUTH);
	os_memcpy(m->da, h.own_addr, 6);
	os_memcpy(m->sa, sta, 6);
	os_memcpy(m->bssid, h.own_addr, 6);
	m->seq_ctrl = host_to_le16(++seq << 4);
	m->u.auth.auth_alg = host_to_le16(WLAN_AUTH_FT);
	m->u.auth.auth_transaction = host_to_le16(1);
	p = m->u.auth.variable;
	wpa_derive_pmk_r0(h.conf->ssid.wpa_psk->psk, PMK_LEN, (const u8 *) ssid, os_strlen(ssid),
			  h.conf->mobility_domain, r0kh, r0kh_len, sta, pmk_r0, r0name, WPA_KEY_MGMT_FT_PSK);
	wpa_derive_pmk_r1(pmk_r0, PMK_LEN, r0name, r1kh, sta, pmk_r1, r1name);
	p += rsne(p, r0name, mfp);
	p += mdie(p);
	p += ftie(p, NULL, &mic);
	ans_len = 0;
	ieee802_11_mgmt(&h, f, p - f, &fi);
}

/* the station's (Re)Association Request elements after the answer; badmic = somebody else's */
static size_t reassoc_ies(u8 *b, const u8 *sta, int mfp, int badmic)
{
	struct wpa_ft_ies parse;
	u8 *p = b, *r, *md, *ft, *mic, name[16];
	size_t rl, ml, fl;
	const u8 *anonce;

	os_memset(&parse, 0, sizeof(parse));
	if (ans_len < 0x85 || ans[0x84] ||
	    wpa_ft_parse_ies(ans + 0x85, ans_len - 0x85, &parse, WPA_KEY_MGMT_FT_PSK, false) < 0 || !parse.fte_anonce)
		return 0;
	anonce = parse.fte_anonce;
	wpa_pmk_r1_to_ptk(pmk_r1, PMK_LEN, snonce, anonce, sta, h.own_addr, r1name, &ptk, name,
			  WPA_KEY_MGMT_FT_PSK, WPA_CIPHER_CCMP, 0);
	*p++ = WLAN_EID_SSID; *p++ = os_strlen(ssid); os_memcpy(p, ssid, os_strlen(ssid)); p += os_strlen(ssid);
	*p++ = WLAN_EID_SUPP_RATES; *p++ = 1; *p++ = 0x8c;
	r = p; rl = rsne(p, r1name, mfp); p += rl;
	md = p; ml = mdie(p); p += ml;
	ft = p; fl = ftie(p, anonce, &mic); p += fl;
	if (wpa_ft_mic(WPA_KEY_MGMT_FT_PSK, ptk.kck, ptk.kck_len, sta, h.own_addr, 5, md, ml, ft, fl, r, rl, NULL, 0,
		       NULL, 0, NULL, mic) < 0)
		return 0;
	if (badmic)
		mic[0] ^= 1;
	wpa_ft_parse_ies_free(&parse);
	return p - b;
}

/* an associated, authorized station with a PTK of its own, as after the 4-way handshake */
static struct sta_info * join(const u8 *sta, int mfp)
{
	u8 b[128], *p = b;
	struct sta_info *s;

	*p++ = WLAN_EID_SSID; *p++ = os_strlen(ssid); os_memcpy(p, ssid, os_strlen(ssid)); p += os_strlen(ssid);
	*p++ = WLAN_EID_SUPP_RATES; *p++ = 1; *p++ = 0x8c;
	p += rsne(p, NULL, mfp);
	p += mdie(p);
	if (hostapd_notif_assoc(&h, sta, b, p - b, NULL, 0, NULL, 0) != 0)
		return NULL;
	s = ap_get_sta(&h, sta);
	if (!s || !s->wpa_sm)
		return NULL;
	os_memset(&s->wpa_sm->PTK, 0x5a, sizeof(s->wpa_sm->PTK));
	s->wpa_sm->PTK_valid = true;
	s->wpa_sm->pairwise_set = true;
	s->wpa_sm->wpa_ptk_state = WPA_PTK_PTKINITDONE;
	ap_sta_set_authorized(&h, s, 1);
	return s;
}

static bool ptk_is(struct wpa_state_machine *sm, u8 v)
{
	size_t i;

	for (i = 0; sm && i < 16; i++)
		if (sm->PTK.tk[i] != v)
			return false;
	return sm != NULL;
}

int main(int argc, char **argv)
{
	const u8 s1[6] = { 2, 0, 0, 0, 0, 1 }, s2[6] = { 2, 0, 0, 0, 0, 2 }, s3[6] = { 2, 0, 0, 0, 0, 3 };
	const u8 s4[6] = { 2, 0, 0, 0, 0, 4 };
	struct wpa_state_machine *sm;
	struct sta_info *s;
	struct wpa_group *g;
	u8 b[512], rrb[128];
	size_t n;
	FILE *f;
	int k;

	setvbuf(stdout, NULL, _IOLBF, 0);
	if (argc > 2)
		wpa_debug_level = MSG_DEBUG;
	if (eloop_init() || argc < 2)
		return 1;
	f = fopen(argv[1], "w");
	if (!f)
		return 1;
	fprintf(f, "interface=ft0\ndriver=none\nssid=%s\nhw_mode=a\nchannel=36\nwpa=2\nwpa_passphrase=password1\n"
		"wpa_key_mgmt=WPA-PSK FT-PSK\nrsn_pairwise=CCMP\nieee80211w=1\nmobility_domain=a1b2\nft_over_ds=0\n"
		"ft_psk_generate_local=1\nnas_identifier=ft0\n", ssid);
	fclose(f);
	iface.conf = hostapd_config_read(argv[1]);
	if (!iface.conf)
		return 1;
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
	h.setup_complete_cb = NULL;
	iface.bss = os_zalloc(sizeof(void *));
	iface.bss[0] = &h;
	iface.num_bss = 1;
	iface.state = HAPD_IFACE_ENABLED;
	iface.drv_flags2 = 0;	/* device SME */
	os_memcpy(h.own_addr, "\x02\xaa\xaa\xaa\xaa\x01", 6);
	os_memcpy(h.conf->r1_key_holder, h.own_addr, 6);
	os_memcpy(r1kh, h.own_addr, 6);
	r0kh_len = 3;
	os_memcpy(r0kh, "ft0", 3);
	if (hostapd_setup_wpa_psk(h.conf) || hostapd_setup_wpa(&h)) {
		printf("RED  setup\n");
		return 1;
	}
	wpa_init_keys(h.wpa_auth);
	g = h.wpa_auth->group;

	/* F first: the first station of this network arrives by FT */
	ft_auth(s4, 0);
	CHECK(n_ans == 1 && ans_len > 0x85 && ans[0x84] == 0, "F the first station arrives by FT: answered, status %u", ans[0x84]);
	k = g->GN;
	CHECK(g->first_sta_seen && WPA_GET_LE32(ans + 0x58) == (u32) k && WPA_GET_LE32(ans + 0x5c) == g->GTK_len &&
	      os_memcmp(ans + 0x60, g->GTK[k - 1], g->GTK_len) == 0, "F its GTK is the one the network keeps (group keys made before the answer: %d)", g->first_sta_seen);

	/* E a station without PMF */
	s = join(s2, 0);
	CHECK(s && !(s->flags & WLAN_STA_MFP), "E a station without PMF joins");
	ft_auth(s2, 0);
	n = reassoc_ies(b, s2, 0, 0);
	n_disassoc = 0;
	CHECK(s && n && !s->ft_wpa_sm && s->auth_alg == WLAN_AUTH_FT, "E its FT Authentication uses its own state machine, as before");
	CHECK(n && hostapd_notif_assoc(&h, s2, b, n, NULL, 0, NULL, 0) == 0 && !n_disassoc && ap_get_sta(&h, s2) == s &&
	      ap_sta_is_authorized(s) && os_memcmp(last_tk, ptk.tk, 16) == 0, "E its roam ends authorized, with the new key set");

	/* A */
	s = join(s1, 1);
	CHECK(s && (s->flags & WLAN_STA_MFP) && ap_sta_is_authorized(s), "A a PMF station joins");
	if (!s)
		return 1;
	sm = s->wpa_sm;
	n_ans = n_key = n_disassoc = 0;
	k = s->auth_alg;
	ft_auth(s1, 1);
	CHECK(s->wpa_sm == sm && ptk_is(sm, 0x5a) && sm->PTK_valid, "A after an FT Authentication in its name: its association keeps its key");
	CHECK(s->auth_alg == k && ap_sta_is_authorized(s) && (s->flags & WLAN_STA_ASSOC) && !n_key && !n_disassoc,
	      "A ... its login algorithm (%d) and its state; no key set, no disconnect", s->auth_alg);
	n = reassoc_ies(b, s1, 1, 1);
	CHECK(n_ans == 1 && ans_len > 0x85 && ans[0x84] == 0 && n && os_memcmp(ans + 0x38, ptk.tk, 16) == 0,
	      "A the firmware got the answer with the new exchange's key");

	/* B */
	n_saq = 0;
	CHECK(n && hostapd_notif_assoc(&h, s1, b, n, NULL, 0, NULL, 1) == 0 && ap_get_sta(&h, s1) == s && s->wpa_sm == sm &&
	      ptk_is(sm, 0x5a) && ap_sta_is_authorized(s) && !n_disassoc && !n_key, "B a wrong MIC: the association stays");
	CHECK(s->sa_query_count > 0 && n_saq == 1, "B ... and SA Query asks the station (%d sent)", n_saq);
	ap_sta_stop_sa_query(&h, s);
	{
		u8 c[128], *p = c;

		*p++ = WLAN_EID_SSID; *p++ = os_strlen(ssid); os_memcpy(p, ssid, os_strlen(ssid)); p += os_strlen(ssid);
		*p++ = WLAN_EID_SUPP_RATES; *p++ = 1; *p++ = 0x8c;
		p += rsne(p, NULL, 1);
		p += mdie(p);
		CHECK(hostapd_notif_assoc(&h, s1, c, p - c, NULL, 0, NULL, 1) == 0 && s->wpa_sm == sm && ptk_is(sm, 0x5a) &&
		      s->sa_query_count > 0 && !n_disassoc, "B a request without an FTE: SA Query, the association stays");
	}
	/* C: with an SA Query of the old association still open */
	n = reassoc_ies(b, s1, 1, 0);
	CHECK(n && hostapd_notif_assoc(&h, s1, b, n, NULL, 0, NULL, 0) == 0 && ap_get_sta(&h, s1) == s && s->wpa_sm != sm &&
	      !s->ft_wpa_sm && os_memcmp(s->wpa_sm->PTK.tk, ptk.tk, 16) == 0, "C the station's own request replaces the association");
	CHECK(ap_sta_is_authorized(s) && (s->flags & WLAN_STA_MFP) && s->auth_alg == WLAN_AUTH_FT && !n_disassoc && n_key == 1 &&
	      os_memcmp(last_tk, ptk.tk, 16) == 0 && s->sa_query_count == 0, "C ... authorized, PMF, the new key set once, the old SA Query ended");

	/* D */
	sm = s->wpa_sm;
	n_key = n_saq = 0;
	CHECK(hostapd_notif_assoc(&h, s1, b, n, NULL, 0, NULL, 0) == 0 && ap_get_sta(&h, s1) == s && s->wpa_sm == sm && !n_key &&
	      n_saq == 1 && !n_disassoc && ap_sta_is_authorized(s), "D the same request again: SA Query, no key, no disconnect");
	ap_sta_stop_sa_query(&h, s);

	/* G: IEEE 802.11 13.10.3 remote request/response frame: type 1, packet type 0, le16 length, AP address, body */
	os_memset(rrb, 0, sizeof(rrb));
	rrb[0] = 1;
	WPA_PUT_LE16(rrb + 2, 14);
	os_memcpy(rrb + 4, "\x02\xbb\xbb\xbb\xbb\x01", 6);
	rrb[10] = WLAN_ACTION_FT;
	rrb[11] = 1;
	os_memcpy(rrb + 12, s3, 6);
	os_memcpy(rrb + 18, h.own_addr, 6);
	CHECK(wpa_ft_rrb_rx(h.wpa_auth, (const u8 *) "\x02\xbb\xbb\xbb\xbb\x01", rrb, 24) == -1 && !ap_get_sta(&h, s3),
	      "G ft_over_ds=0: a frame of the wired protocol adds no station");

	hostapd_free_stas(&h);
	CHECK(h.num_sta == 0, "every station freed");
	printf("%s (%d red)\n", bad ? "RED" : "GREEN", bad);
	return bad ? 1 : 0;
}
