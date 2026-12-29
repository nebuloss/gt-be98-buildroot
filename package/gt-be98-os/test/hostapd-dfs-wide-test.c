// SPDX-License-Identifier: GPL-2.0
/*
 * hostapd-dfs-wide-test: zero-wait DFS at the CONFIGURED width (board patch
 * 0010 on top of 0004 + 0005), driven on the host like hostapd-dfs-bg-test
 * (the objects of a host build of the tree, the driver calls wrapped with
 * -Wl,--wrap: hostapd_start_dfs_cac recorded and refused like nl80211 over a
 * disabled piece; hostapd_switch_channel recorded, with
 * hostapd_change_config_freq()'s old-frequency check; disable/enable_iface
 * recorded as an AP stop).
 *
 *   hostapd-dfs-wide-test lo CONF   CONF = channel=36, 160 MHz (seg0 50),
 *                                   enable_background_radar=1, US
 *     the 5 GHz-low radio's table: 36-48 no radar, 52-64 radar, the rest
 *     disabled (the other radio's half).
 *     L1 the start serves at once on 36/80 (the configured block's half with
 *        no radar) and the background chain clears 52/80 (the half with every
 *        radar channel); no CAC on the main chain, no CAC of a
 *        block that overlaps the serving one;
 *     L2 that CAC completes: one CSA, to 36/160 (5180, cf1 5250), that passes
 *        the old-frequency check; no AP stop;
 *     L3 (the way back after a radar moved the AP to 36/80): when the NOP of
 *        52-64 ends, the chain clears 52/80 again (widen), and its completion
 *        switches to 36/160 again.
 *   hostapd-dfs-wide-test hi CONF   CONF = channel=100, 160 MHz (seg0 114),
 *                                   enable_background_radar=1, US
 *     the 5 GHz-high radio's table: 100-144 radar, 149-165 no radar, 36-64
 *     disabled.
 *     H1 the start serves at once on a narrower block outside 100-128 (149/80:
 *        no available 160 MHz block) and the background chain clears the whole
 *        100/160 (5500, cf1 5570); no CAC on the main chain;
 *     H2 that CAC completes: one CSA, to 100/160 (5500, cf1 5570), that passes
 *        the old-frequency check; no AP stop.
 *   hostapd-dfs-wide-test nop1..nop7 CONF   (board patch 0022) CONF = channel=100,
 *                                   80 MHz (seg0 106), DE, chanlist=100-112
 *                                   132-136; nop5, nop7: enable_background_radar=1
 *     a start while 100/80 is in its non-occupancy period, 144-165 disabled.
 *     nop1 132/40 ready: served at once, no CAC;
 *     nop2 132/40 not cleared: its full CAC on the main chain;
 *     nop3 everything out of service: it waits with its width kept; the period
 *          ends channel by channel: one CAC, of the whole 100/80;
 *     nop4 the same, but the period of 132-136 ends first: CAC of 132/40;
 *     nop5 as nop1 with a background chain: the way back to 100/80;
 *     nop6 a wait that ends on a ready channel: the setup continues.
 *     nop7 a radar in the first CAC of 100/80, with a background chain: 132/40,
 *          and the way back to 100/80 after the period.
 *     Without 0022 all but nop3 are RED.
 * Without 0010 every lo / hi scenario is RED: L1/H1 run the CAC on the main chain
 * (0004's fallback: the AP silent for the CAC).
 * Exit 0 GREEN, 1 RED.
 */
#include "utils/includes.h"
#include "utils/common.h"
#include "common/ieee802_11_common.h"
#include "common/hw_features_common.h"
#include "drivers/driver.h"
#include "ap/hostapd.h"
#include "ap/ap_config.h"
#include "ap/dfs.h"
#include "config_file.h"
#include "utils/eloop.h"

static const struct wpa_driver_ops test_nl80211 = { .name = "nl80211", .desc = "name only" };
const struct wpa_driver_ops *const wpa_drivers[] = { &test_nl80211, NULL };

struct rec { int freq, bw, cf1, bg, refused; };
static struct rec cac[32], csa[16];
static int ncac, ncsa, nstop, bad;
static struct hostapd_hw_modes mode;
static struct hostapd_channel_data ch[40];

#define CHECK(c, ...) do { if (c) { printf("ok   "); } else { printf("RED  "); bad++; } printf(__VA_ARGS__); printf("\n"); } while (0)

static struct hostapd_channel_data *chan_of(int f)
{
	int i;

	for (i = 0; i < mode.num_channels; i++)
		if (ch[i].freq == f)
			return &ch[i];
	return NULL;
}

static int bw_of(int oper_chwidth, int sec)
{
	switch (oper_chwidth) {
	case CONF_OPER_CHWIDTH_80MHZ: return 80;
	case CONF_OPER_CHWIDTH_160MHZ: return 160;
	default: return sec ? 40 : 20;
	}
}

int __wrap_hostapd_start_dfs_cac(struct hostapd_iface *iface, enum hostapd_hw_mode m, int freq, int channel,
				 int ht, int vht, int he, bool eht, int sec, int oper_chwidth, int seg0, int seg1,
				 bool background);
int __wrap_hostapd_start_dfs_cac(struct hostapd_iface *iface, enum hostapd_hw_mode m, int freq, int channel,
				 int ht, int vht, int he, bool eht, int sec, int oper_chwidth, int seg0, int seg1,
				 bool background)
{
	struct rec *r = &cac[ncac < 32 ? ncac++ : 31];
	int f, lo, hi;

	r->freq = freq;
	r->bw = bw_of(oper_chwidth, sec);
	r->cf1 = (oper_chwidth == CONF_OPER_CHWIDTH_USE_HT) ? freq + sec * 10 : 5000 + 5 * seg0;
	r->bg = background;
	lo = r->cf1 - r->bw / 2;
	hi = r->cf1 + r->bw / 2;
	for (f = lo + 10; f < hi; f += 20) {	/* nl80211: every piece enabled */
		struct hostapd_channel_data *c = chan_of(f);

		if (!c || (c->flag & HOSTAPD_CHAN_DISABLED)) {
			r->refused = 1;
			return -22;
		}
	}
	if (background)
		iface->radar_background.cac_started = 1;
	else
		iface->cac_started = 1;
	return 0;
}

int __wrap_hostapd_switch_channel(struct hostapd_data *hapd, struct csa_settings *s);
int __wrap_hostapd_switch_channel(struct hostapd_data *hapd, struct csa_settings *s)
{
	struct rec *r = &csa[ncsa < 16 ? ncsa++ : 15];
	struct hostapd_config *conf = hapd->iconf;
	struct hostapd_freq_params old;

	r->freq = s->freq_params.freq;
	r->bw = s->freq_params.bandwidth;
	r->cf1 = s->freq_params.center_freq1;
	os_memset(&old, 0, sizeof(old));
	if (hostapd_set_freq_params(&old, conf->hw_mode, 5000 + 5 * conf->channel, conf->channel,
				    conf->enable_edmg, conf->edmg_channel, conf->ieee80211n,
				    conf->ieee80211ac, conf->ieee80211ax, conf->ieee80211be,
				    conf->secondary_channel, hostapd_get_oper_chwidth(conf),
				    hostapd_get_oper_centr_freq_seg0_idx(conf),
				    hostapd_get_oper_centr_freq_seg1_idx(conf), conf->vht_capab,
				    &mode.he_capab[IEEE80211_MODE_AP], &mode.eht_capab[IEEE80211_MODE_AP], 0)) {
		r->refused = 1;
		return -1;
	}
	return 0;
}

static eloop_timeout_handler tmo_h;
int __wrap_eloop_register_timeout(unsigned int secs, unsigned int usecs, eloop_timeout_handler h, void *e, void *u);
int __wrap_eloop_register_timeout(unsigned int secs, unsigned int usecs, eloop_timeout_handler h, void *e, void *u)
{
	tmo_h = h;
	return 0;
}
int __wrap_eloop_cancel_timeout(eloop_timeout_handler h, void *e, void *u);
int __wrap_eloop_cancel_timeout(eloop_timeout_handler h, void *e, void *u)
{
	if (h == tmo_h)
		tmo_h = NULL;
	return 0;
}

int __wrap_hostapd_disable_iface(struct hostapd_iface *iface);
int __wrap_hostapd_disable_iface(struct hostapd_iface *iface) { nstop++; return 0; }
int __wrap_hostapd_enable_iface(struct hostapd_iface *iface);
int __wrap_hostapd_enable_iface(struct hostapd_iface *iface) { return 0; }

static int ndone;
int __wrap_hostapd_setup_interface_complete(struct hostapd_iface *iface, int err);
int __wrap_hostapd_setup_interface_complete(struct hostapd_iface *iface, int err) { ndone += !err; return 0; }

static void set_dfs(int lo, int hi, int state)
{
	int f;

	for (f = lo; f <= hi; f += 20) {
		struct hostapd_channel_data *c = chan_of(f);

		if (c && (c->flag & HOSTAPD_CHAN_RADAR))
			c->flag = (c->flag & ~HOSTAPD_CHAN_DFS_MASK) | state;
	}
}

/* the switch notified (what hostapd_event_ch_switch() writes) */
static void notify(struct hostapd_iface *iface, int freq, int bw, int cf1)
{
	iface->freq = freq;
	iface->conf->channel = (freq - 5000) / 5;
	iface->conf->secondary_channel = bw >= 40 ? 1 : 0;
	hostapd_set_oper_chwidth(iface->conf, bw == 160 ? CONF_OPER_CHWIDTH_160MHZ :
				 bw == 80 ? CONF_OPER_CHWIDTH_80MHZ : CONF_OPER_CHWIDTH_USE_HT);
	hostapd_set_oper_centr_freq_seg0_idx(iface->conf, (cf1 - 5000) / 5);
}

static int n_main_cac(int from)
{
	int i, n = 0;

	for (i = from; i < ncac; i++)
		n += !cac[i].bg;
	return n;
}

static int last_bg(int freq, int bw, int cf1)
{
	return ncac && cac[ncac - 1].bg && !cac[ncac - 1].refused && cac[ncac - 1].freq == freq &&
	       cac[ncac - 1].bw == bw && cac[ncac - 1].cf1 == cf1;
}

static int conf_is(struct hostapd_config *conf, int channel, int bw, int seg0)
{
	return conf->channel == channel && bw_of(hostapd_get_oper_chwidth(conf), conf->secondary_channel) == bw &&
	       hostapd_get_oper_centr_freq_seg0_idx(conf) == seg0;
}

static void table(int hi)
{
	static const int chans[] = { 36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124,
				     128, 132, 136, 140, 144, 149, 153, 157, 161, 165 };
	unsigned int k;
	int n = 0;

	for (k = 0; k < ARRAY_SIZE(chans); k++) {
		struct hostapd_channel_data *c = &ch[n++];

		c->chan = chans[k];
		c->freq = 5000 + 5 * chans[k];
		c->allowed_bw = HOSTAPD_CHAN_WIDTH_20 | HOSTAPD_CHAN_WIDTH_40P | HOSTAPD_CHAN_WIDTH_40M |
				HOSTAPD_CHAN_WIDTH_80 | HOSTAPD_CHAN_WIDTH_160;
		c->max_tx_power = 20;
		if ((chans[k] >= 52 && chans[k] <= 64) || (chans[k] >= 100 && chans[k] <= 144))
			c->flag = HOSTAPD_CHAN_RADAR | HOSTAPD_CHAN_DFS_USABLE;
		if (hi ? chans[k] < 100 : chans[k] > 64)	/* the other radio's half */
			c->flag |= HOSTAPD_CHAN_DISABLED;
	}
	mode.mode = HOSTAPD_MODE_IEEE80211A;
	mode.channels = ch;
	mode.num_channels = n;
	mode.vht_capab = VHT_CAP_SUPP_CHAN_WIDTH_160MHZ;
	mode.ht_capab = HT_CAP_INFO_SUPP_CHANNEL_WIDTH_SET;
}

static int run_timer(struct hostapd_iface *iface)
{
	eloop_timeout_handler h = tmo_h;

	tmo_h = NULL;
	if (h)
		h(iface, NULL);
	return h != NULL;
}

static void nop_ends(struct hostapd_iface *iface, int lo, int hi)
{
	int f;

	for (f = lo; f <= hi; f += 20)
		hostapd_dfs_nop_finished(iface, f, 0, 0, CHAN_WIDTH_20_NOHT, f, 0);
}

static int on(struct hostapd_iface *iface, int channel, int bw)
{
	return iface->freq == 5000 + 5 * channel && iface->conf->channel == channel &&
	       bw_of(hostapd_get_oper_chwidth(iface->conf), iface->conf->secondary_channel) == bw;
}

static int one_main_cac(int freq, int bw, int cf1)
{
	return ncac == 1 && !cac[0].bg && !cac[0].refused && cac[0].freq == freq && cac[0].bw == bw &&
	       cac[0].cf1 == cf1;
}

/* 0022: a radar in the first CAC: the way back is to the configured block */
static void radar_in_first_cac(struct hostapd_iface *iface)
{
	int r = hostapd_handle_dfs(iface);

	CHECK(r == 0 && one_main_cac(5500, 80, 5530), "nop7 the start clears 100/80 on the main chain (ret %d, %d CAC)", r, ncac);
	hostapd_dfs_radar_detected(iface, 5500, 1, 1, CHAN_WIDTH_80, 5530, 0);
	CHECK(ndone == 1 && on(iface, 132, 40), "nop7 the radar moves it to 132/40 (channel %d)", iface->conf->channel);
	r = hostapd_handle_dfs(iface);	/* the setup goes on there: its CAC, then the start */
	CHECK(r == 0 && ncac == 2 && !cac[1].bg && cac[1].freq == 5660, "nop7 132/40 gets its full CAC (ret %d, %d CAC)", r, ncac);
	set_dfs(5660, 5680, HOSTAPD_CHAN_DFS_AVAILABLE);
	iface->cac_started = 0;
	r = hostapd_handle_dfs(iface);
	CHECK(r == 1 && ncac == 2, "nop7 it serves on 132/40 (ret %d, %d CAC)", r, ncac);
	iface->state = HAPD_IFACE_ENABLED;
	nop_ends(iface, 5500, 5560);
	CHECK(last_bg(5500, 80, 5530) && iface->radar_background.upgrade,
	      "nop7 after the period the background chain clears 100/80, marked the way back (%d CAC)", ncac);
}

/* 0022: a start during the non-occupancy period of the configured block */
static void nop_case(struct hostapd_iface *iface, int k)
{
	int r, all_out = k == 3 || k == 4 || k == 6;

	set_dfs(5500, 5560, HOSTAPD_CHAN_DFS_UNAVAILABLE);
	if (k != 2)
		set_dfs(5660, 5680, all_out ? HOSTAPD_CHAN_DFS_UNAVAILABLE : HOSTAPD_CHAN_DFS_AVAILABLE);
	r = hostapd_handle_dfs(iface);
	if (k == 1 || k == 5) {
		CHECK(r == 1 && n_main_cac(0) == 0, "nop%d the setup continues at once, no CAC on the main chain (ret %d, %d CAC)", k, r, n_main_cac(0));
		CHECK(on(iface, 132, 40), "nop%d it serves on 132/40 (channel %d)", k, iface->conf->channel);
	} else if (k == 2) {
		CHECK(r == 0 && one_main_cac(5660, 40, 5670), "nop2 one full CAC on the main chain, of 132/40 (ret %d, %d CAC, %d MHz bw %d)",
		      r, ncac, cac[0].freq, cac[0].bw);
		CHECK(on(iface, 132, 40), "nop2 the configuration is on 132/40 (channel %d)", iface->conf->channel);
	} else {
		CHECK(r == 0 && ncac == 0 && iface->state == HAPD_IFACE_DFS && on(iface, 100, 80),
		      "nop%d nothing in service: it waits, still configured for 100/80 (ret %d, %d CAC, channel %d)", k, r, ncac, iface->conf->channel);
	}
	if (k == 3) {
		nop_ends(iface, 5500, 5560);
		run_timer(iface);
		CHECK(one_main_cac(5500, 80, 5530), "nop3 after the period: one CAC, of the whole 100/80 (%d CAC, %d MHz bw %d)",
		      ncac, cac[0].freq, cac[0].bw);
	} else if (k == 4) {
		nop_ends(iface, 5660, 5680);
		run_timer(iface);
		CHECK(one_main_cac(5660, 40, 5670), "nop4 132-136 free first: one CAC, of 132/40 (%d CAC, %d MHz bw %d)",
		      ncac, cac[0].freq, cac[0].bw);
	} else if (k == 5) {
		iface->state = HAPD_IFACE_ENABLED;
		CHECK(ncac == 0, "nop5 no background CAC on a channel out of service (%d)", ncac);
		nop_ends(iface, 5500, 5560);
		CHECK(last_bg(5500, 80, 5530) && iface->radar_background.upgrade,
		      "nop5 after the period the background chain clears 100/80, marked the way back (%d CAC)", ncac);
		hostapd_dfs_complete_cac(iface, 1, 5500, 1, 1, CHAN_WIDTH_80, 5530, 0);
		CHECK(ncsa == 1 && csa[0].freq == 5500 && csa[0].bw == 80 && csa[0].cf1 == 5530 && !csa[0].refused,
		      "nop5 one CSA, back to 100/80 (%d CSA)", ncsa);
	} else if (k == 6) {
		nop_ends(iface, 5660, 5680);
		set_dfs(5660, 5680, HOSTAPD_CHAN_DFS_AVAILABLE);
		run_timer(iface);
		CHECK(ndone == 1 && ncac == 0 && on(iface, 132, 40), "nop6 the setup continues on the ready 132/40 (%d, %d CAC)", ndone, ncac);
	}
	CHECK(nstop == 0, "nop%d no AP stop (%d)", k, nstop);
}

int main(int argc, char *argv[])
{
	struct hostapd_config *conf;
	struct hostapd_iface *iface;
	struct hostapd_data *hapd;
	int hi, r, c0, f, nop;

	if (argc != 3)
		return 2;
	nop = !strncmp(argv[1], "nop", 3) ? atoi(argv[1] + 3) : 0;
	hi = nop || !strcmp(argv[1], "hi");
	wpa_debug_level = MSG_ERROR;
	conf = hostapd_config_read(argv[2]);
	if (!conf) {
		printf("RED  the conf does not parse\n");
		return 1;
	}
	table(hi);
	iface = hostapd_alloc_iface();
	hapd = os_zalloc(sizeof(*hapd));
	iface->conf = conf;
	iface->num_bss = 1;
	iface->bss = os_calloc(1, sizeof(hapd));
	iface->bss[0] = hapd;
	hapd->iface = iface;
	hapd->iconf = conf;
	hapd->conf = conf->bss[0];
	hapd->msg_ctx = hapd;
	iface->current_mode = &mode;
	iface->freq = 5000 + 5 * conf->channel;
	iface->drv_flags2 = WPA_DRIVER_FLAGS2_RADAR_BACKGROUND;
	iface->dfs_domain = nop ? HOSTAPD_DFS_REGION_ETSI : HOSTAPD_DFS_REGION_FCC;

	if (nop) {
		for (f = 5720; f <= 5825; f += 5)	/* 144 and 149-165 are disabled in DE */
			if (chan_of(f))
				chan_of(f)->flag |= HOSTAPD_CHAN_DISABLED;
		if (nop == 7)
			radar_in_first_cac(iface);
		else
			nop_case(iface, nop);
	} else if (!hi) {
		/* L1: the cold start of 36/160 */
		r = hostapd_handle_dfs(iface);
		CHECK(r == 1, "L1 hostapd_handle_dfs continues the setup at once (ret %d; 0 = waits for a CAC)", r);
		CHECK(n_main_cac(0) == 0, "L1 no CAC on the main chain (%d)", n_main_cac(0));
		CHECK(last_bg(5260, 80, 5290),
		      "L1 the background chain clears 52/80 (last: %d MHz bw %d cf1 %d bg %d)",
		      ncac ? cac[ncac - 1].freq : 0, ncac ? cac[ncac - 1].bw : 0, ncac ? cac[ncac - 1].cf1 : 0,
		      ncac ? cac[ncac - 1].bg : 0);
		CHECK(conf_is(conf, 36, 80, 42) && iface->freq == 5180,
		      "L1 the AP serves on 36/80 (channel %d width %d seg0 %d freq %d)", conf->channel,
		      bw_of(hostapd_get_oper_chwidth(conf), conf->secondary_channel),
		      hostapd_get_oper_centr_freq_seg0_idx(conf), iface->freq);
		iface->state = HAPD_IFACE_ENABLED;

		/* L2: the half's CAC completes */
		hostapd_dfs_complete_cac(iface, 1, 5260, 1, 1, CHAN_WIDTH_80, 5290, 0);
		CHECK(ncsa == 1 && csa[0].freq == 5180 && csa[0].bw == 160 && csa[0].cf1 == 5250 && !csa[0].refused,
		      "L2 one CSA, to 36/160 (%d CSA, %d MHz bw %d cf1 %d%s)", ncsa, ncsa ? csa[0].freq : 0,
		      ncsa ? csa[0].bw : 0, ncsa ? csa[0].cf1 : 0,
		      ncsa && csa[0].refused ? ", REFUSED by the old-frequency check" : "");
		CHECK(nstop == 0, "L2 the AP was not stopped (%d)", nstop);
		if (ncsa == 1)
			notify(iface, 5180, 160, 5250);

		/* L3: a radar on 52 moved the AP to 36/80 (hostapd's radar path), the NOP ends */
		set_dfs(5260, 5320, HOSTAPD_CHAN_DFS_UNAVAILABLE);
		notify(iface, 5180, 80, 5210);
		iface->radar_background.channel = -1;
		c0 = ncac;
		for (f = 5260; f <= 5320; f += 20)
			hostapd_dfs_nop_finished(iface, f, 0, 0, CHAN_WIDTH_20_NOHT, f, 0);
		CHECK(ncac > c0 && last_bg(5260, 80, 5290) && iface->radar_background.upgrade,
		      "L3 after the NOP the chain clears 52/80 again, marked the way back (%d new, upgrade %d)",
		      ncac - c0, iface->radar_background.upgrade);
		c0 = ncsa;
		hostapd_dfs_complete_cac(iface, 1, 5260, 1, 1, CHAN_WIDTH_80, 5290, 0);
		CHECK(ncsa == c0 + 1 && csa[ncsa - 1].freq == 5180 && csa[ncsa - 1].bw == 160 &&
		      csa[ncsa - 1].cf1 == 5250 && !csa[ncsa - 1].refused,
		      "L3 its completion switches to 36/160 again (%d new CSA, bw %d cf1 %d)", ncsa - c0,
		      ncsa ? csa[ncsa - 1].bw : 0, ncsa ? csa[ncsa - 1].cf1 : 0);
		CHECK(nstop == 0, "L3 the AP was never stopped (%d)", nstop);
	} else {
		/* H1: the cold start of 100/160 */
		r = hostapd_handle_dfs(iface);
		CHECK(r == 1, "H1 hostapd_handle_dfs continues the setup at once (ret %d; 0 = waits for a CAC)", r);
		CHECK(n_main_cac(0) == 0, "H1 no CAC on the main chain (%d)", n_main_cac(0));
		CHECK(last_bg(5500, 160, 5570),
		      "H1 the background chain clears the whole 100/160 (last: %d MHz bw %d cf1 %d bg %d)",
		      ncac ? cac[ncac - 1].freq : 0, ncac ? cac[ncac - 1].bw : 0, ncac ? cac[ncac - 1].cf1 : 0,
		      ncac ? cac[ncac - 1].bg : 0);
		CHECK(conf_is(conf, 149, 80, 155) && iface->freq == 5745,
		      "H1 the AP serves on 149/80 (channel %d width %d seg0 %d)", conf->channel,
		      bw_of(hostapd_get_oper_chwidth(conf), conf->secondary_channel),
		      hostapd_get_oper_centr_freq_seg0_idx(conf));
		iface->state = HAPD_IFACE_ENABLED;

		/* H2 */
		hostapd_dfs_complete_cac(iface, 1, 5500, 1, 1, CHAN_WIDTH_160, 5570, 0);
		CHECK(ncsa == 1 && csa[0].freq == 5500 && csa[0].bw == 160 && csa[0].cf1 == 5570 && !csa[0].refused,
		      "H2 one CSA, to 100/160 (%d CSA, %d MHz bw %d cf1 %d%s)", ncsa, ncsa ? csa[0].freq : 0,
		      ncsa ? csa[0].bw : 0, ncsa ? csa[0].cf1 : 0,
		      ncsa && csa[0].refused ? ", REFUSED by the old-frequency check" : "");
		CHECK(nstop == 0, "H2 the AP was not stopped (%d)", nstop);
	}
	printf("%s: %d violation(s)\n", bad ? "RED" : "GREEN", bad);
	return bad ? 1 : 0;
}
