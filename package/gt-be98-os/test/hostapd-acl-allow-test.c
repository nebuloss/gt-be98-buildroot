// SPDX-License-Identifier: GPL-2.0
/*
 * hostapd-acl-allow-test: board patch 0034 (macaddr_acl=1, "only these devices"), on the BUILD host, linked against the
 * objects of a host build of the OS's hostapd tree (build-hostapd-acl-allow-test.sh), hostapd_drv_send_mlme wrapped.
 * The driver offers the ACL offload (drv_max_acl_mac_addrs), as open-wifi does. Two ways in: the association that the
 * driver reports (hostapd_notif_assoc) and an Authentication frame (ieee802_11_mgmt).
 *   P  a plain BSS: a device that is not on the list is refused by hostapd too; deny mode stays with the driver
 *   M  an AP MLD: the device's MLD address decides; the address of its link is on no list and refuses nobody, unless it
 *      is on the deny list
 * Exit 0 GREEN, 1 RED.
 */
#include "utils/includes.h"
#include "utils/common.h"
#include "utils/eloop.h"
#include "common/ieee802_11_defs.h"
#include "drivers/driver.h"
#include "radius/radius_client.h"
#include "ap/hostapd.h"
#include "ap/ap_config.h"
#include "ap/ap_drv_ops.h"
#include "ap/ieee802_11.h"
#include "ap/sta_info.h"

static const struct wpa_driver_ops test_nl80211 = { .name = "nl80211", .desc = "name only" };
const struct wpa_driver_ops *const wpa_drivers[] = { &test_nl80211, NULL };

static int bad, auth_status;
#define CHECK(c, ...) do { if (c) { printf("ok   "); } else { printf("RED  "); bad++; } printf(__VA_ARGS__); printf("\n"); } while (0)

int __wrap_hostapd_drv_send_mlme(struct hostapd_data *hapd, const void *msg, size_t len, int noack,
				 const u16 *csa_offs, size_t csa_offs_len, int no_encrypt)
{
	const struct ieee80211_mgmt *m = msg;

	if (WLAN_FC_GET_STYPE(le_to_host16(m->frame_control)) == WLAN_FC_STYPE_AUTH)
		auth_status = le_to_host16(m->u.auth.status_code);
	return 0;
}

static const u8 ap[ETH_ALEN] = { 0x02, 0, 0x5e, 0, 0x53, 0xa0 };
static u8 dev[ETH_ALEN] = { 0x02, 0, 0x5e, 0, 0x53, 0x01 };	/* listed */
static u8 dlink[ETH_ALEN] = { 0x02, 0, 0x5e, 0, 0x53, 0x11 };	/* the address of its link */
static u8 other[ETH_ALEN] = { 0x02, 0, 0x5e, 0, 0x53, 0x02 };	/* not listed */

static struct hostapd_config iconf;
static struct hostapd_bss_config bss;
static struct hostapd_bss_config *bssp = &bss;
static struct hostapd_iface iface, *ifp = &iface;
static struct hapd_interfaces ifs;
static struct hostapd_data h;
static struct hostapd_data *hp = &h;
static struct hostapd_mld mld;
static struct hostapd_radius_servers radius;
static struct mac_acl_entry acc[2], den[1];

/* the Basic Multi-Link element of a station: type 0, MLD capabilities present, its MLD address */
static size_t mle(u8 *b, const u8 *mldaddr)
{
	static const u8 head[] = { 255, 12, 107, 0x00, 0x01, 9 };	/* ext element; control 0x0100; common info length */

	os_memcpy(b, head, 6);
	os_memcpy(b + 6, mldaddr, ETH_ALEN);
	b[12] = b[13] = 0;
	return 14;
}

static void gone(void)
{
	hostapd_free_stas(&h);
}

static int assoc(const u8 *sa, const u8 *link)
{
	u8 b[64] = { 0, 1, 'x', 1, 1, 0x8c };	/* SSID, one rate */
	size_t n = 6;
	int r;

	if (link)
		n += mle(b + n, sa);
	r = hostapd_notif_assoc(&h, sa, b, n, NULL, 0, link, 0);
	gone();
	return r == 0;
}

static int auth(const u8 *sa, const u8 *mldaddr)
{
	u8 b[128];
	struct ieee80211_mgmt *m = (struct ieee80211_mgmt *) b;
	struct hostapd_frame_info fi;
	size_t n = offsetof(struct ieee80211_mgmt, u.auth.variable);

	os_memset(b, 0, sizeof(b));
	os_memset(&fi, 0, sizeof(fi));
	m->frame_control = IEEE80211_FC(WLAN_FC_TYPE_MGMT, WLAN_FC_STYPE_AUTH);
	os_memcpy(m->da, ap, ETH_ALEN);
	os_memcpy(m->bssid, ap, ETH_ALEN);
	os_memcpy(m->sa, sa, ETH_ALEN);
	m->u.auth.auth_transaction = host_to_le16(1);
	if (mldaddr)
		n += mle(m->u.auth.variable, mldaddr);
	auth_status = -1;
	ieee802_11_mgmt(&h, b, n, &fi);
	gone();
	return auth_status;
}

static void lists(int mode, const u8 *a, const u8 *d)
{
	bss.macaddr_acl = mode;
	bss.num_accept_mac = a ? 1 : 0;
	if (a)
		os_memcpy(acc[0].addr, a, ETH_ALEN);
	bss.num_deny_mac = d ? 1 : 0;
	if (d)
		os_memcpy(den[0].addr, d, ETH_ALEN);
}

int main(void)
{
	setvbuf(stdout, NULL, _IOLBF, 0);	/* a crash keeps the lines before it */
	if (eloop_init())
		return 1;
	bss.max_num_sta = 8;
	bss.auth_algs = WPA_AUTH_ALG_OPEN;
	bss.accept_mac = acc;
	bss.deny_mac = den;
	bss.radius = &radius;
	iconf.beacon_int = 100;
	iconf.bss = &bssp;
	iconf.num_bss = 1;
	ifs.iface = &ifp;
	ifs.count = 1;
	iface.interfaces = &ifs;
	iface.conf = &iconf;
	iface.bss = &hp;
	iface.num_bss = 1;
	iface.drv_max_acl_mac_addrs = 96;
	iface.state = HAPD_IFACE_ENABLED;
	h.conf = &bss;
	h.iconf = &iconf;
	h.iface = &iface;
	h.msg_ctx = &h;
	h.started = 1;
	h.drv_priv = &h;	/* a BSS without one is no link of the MLD for hostapd; there is no driver to use it */
	os_memcpy(h.own_addr, ap, ETH_ALEN);

	lists(DENY_UNLESS_ACCEPTED, dev, NULL);
	CHECK(assoc(dev, NULL), "P1 allow: the listed device associates");
	CHECK(!assoc(other, NULL), "P2 allow: another device the driver let in is refused");
	lists(DENY_UNLESS_ACCEPTED, NULL, NULL);
	CHECK(!assoc(dev, NULL), "P3 allow, an empty list: nobody");
	lists(ACCEPT_UNLESS_DENIED, NULL, other);
	CHECK(assoc(dev, NULL) && assoc(other, NULL), "P4 deny mode: as before, the driver's filter alone");

	bss.mld_ap = 1;
	h.mld = &mld;
	dl_list_init(&mld.links);
	dl_list_add_tail(&mld.links, &h.link);
	mld.num_links = 1;
	os_memcpy(mld.mld_addr, ap, ETH_ALEN);
	lists(DENY_UNLESS_ACCEPTED, dev, NULL);
	CHECK(assoc(dev, dlink), "M1 MLD, allow: the listed device associates, the address of its link is on no list");
	CHECK(!assoc(other, dlink), "M2 MLD, allow: another device is refused");
	CHECK(!assoc(other, dev), "M3 MLD, allow: a link with a listed address does not open it");
	CHECK(auth(dlink, dev) == 0, "M4 MLD, allow: the login of the listed device: status %d (want 0)", auth_status);
	CHECK(auth(dlink, other) == 1, "M5 MLD, allow: the login of another device: status %d (want 1)", auth_status);
	CHECK(auth(dev, NULL) == 0, "M6 MLD, allow: the listed device without a multi-link element: status %d (want 0)", auth_status);
	lists(DENY_UNLESS_ACCEPTED, dev, dlink);
	CHECK(!assoc(dev, dlink), "M7 MLD, allow: a denied link address is refused");
	CHECK(auth(dlink, dev) == 1, "M8 MLD, allow: ... at the login too: status %d (want 1)", auth_status);
	lists(ACCEPT_UNLESS_DENIED, NULL, dlink);
	CHECK(!assoc(dev, dlink) && assoc(dev, other), "M9 MLD, deny mode: as before, a denied link address is refused, another not");
	eloop_destroy();
	printf("%s (%d red)\n", bad ? "RED" : "GREEN", bad);
	return bad ? 1 : 0;
}
