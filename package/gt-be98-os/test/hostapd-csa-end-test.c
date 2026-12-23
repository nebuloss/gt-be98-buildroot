// SPDX-License-Identifier: GPL-2.0
/*
 * hostapd-csa-end-test: how a channel switch ENDS in the OS's hostapd (src/ap/drv_callbacks.c and
 * src/ap/dfs.c with board patches 0020 + 0021), driven on the host with the 5 GHz-high channel table of the
 * device in an ETSI country (DE): 100-140 radar, 144 and the other bands disabled. Linked against the objects
 * of a host build of that tree (build-hostapd-csa-end-test.sh) with the driver and beacon calls wrapped
 * (-Wl,--wrap). The nl80211 events are the calls hostapd_event_ch_switch() gets for them.
 *   E1 a switch the radio did not make (both BSSes told the OLD channel): the switch is over on both, the
 *      channel, width, centre and PHY modes are the old ones, AP-CSA-FAILED twice, no AP-CSA-FINISHED;
 *   E2 the switch made: AP-CSA-FINISHED, no AP-CSA-FAILED;
 *   E3 only the width was to change and did not; E4 the asked channel, narrower: made;
 *   E5 the radio went to a third channel: over, and hostapd is there;
 *   E6 not made, and a radar came on the old channel meanwhile: the AP is restarted, once;
 *   E7 only the puncturing was to change: not made with the old bitmap, made with the asked one;
 *   E8 as E6 on 36/160, whose primary needs no radar check: a radar on 52-64 counts, a block hostapd cannot
 *      place does not;
 *   C1 a user's switch onto the background chain's own channel: the chain is picked again elsewhere and the
 *      way back is the user's channel; C2 a radar there makes the AP leave;
 *   C3 a move the driver made keeps the way back; C4 the AP taken down: the chain is off, so the next start
 *      picks one;
 *   S1 the driver stops the AP: one restart 2 s later; S2 not a parked or a disabled BSS; S3 bounded;
 *   S4 a stopped AP MLD link alone restarts nothing, with a plain BSS stopped too the radio restarts once;
 *   S5 a stop that was queued before the last start is ignored, a real one and a later one are not.
 * Exit 0 GREEN, 1 RED.
 */
#include "utils/includes.h"
#include "utils/common.h"
#include "common/ieee802_11_defs.h"
#include "common/hw_features_common.h"
#include "common/wpa_ctrl.h"
#include "drivers/driver.h"
#include "ap/hostapd.h"
#include "ap/ap_config.h"
#include "ap/ap_drv_ops.h"
#include "ap/dfs.h"
#include "utils/eloop.h"

#ifdef CSA_END_TEST_DRIVERS	/* the full link needs the table; the small one takes it from elsewhere */
static const struct wpa_driver_ops test_nl80211 = { .name = "nl80211", .desc = "name only" };
const struct wpa_driver_ops *const wpa_drivers[] = { &test_nl80211, NULL };
#endif

static struct { int freq, bw, bg; } cac[32], csa[16];
static int ncac, ncsa, nstop, nstart, bad, nfail, nfin;
static char last_msg[256];
static struct hostapd_hw_modes mode;
static struct hostapd_channel_data ch[40];

#define CHECK(c, ...) do { if (c) { printf("ok   "); } else { printf("RED  "); bad++; } printf(__VA_ARGS__); printf("\n"); } while (0)

int __wrap_hostapd_start_dfs_cac(struct hostapd_iface *iface, enum hostapd_hw_mode m, int freq, int channel,
				 int ht, int vht, int he, bool eht, int sec, int oper_chwidth, int seg0, int seg1,
				 bool background);
int __wrap_hostapd_start_dfs_cac(struct hostapd_iface *iface, enum hostapd_hw_mode m, int freq, int channel,
				 int ht, int vht, int he, bool eht, int sec, int oper_chwidth, int seg0, int seg1,
				 bool background)
{
	int i = ncac < 32 ? ncac++ : 31;

	cac[i].freq = freq;
	cac[i].bw = oper_chwidth == CONF_OPER_CHWIDTH_80MHZ ? 80 : sec ? 40 : 20;
	cac[i].bg = background;
	if (background)
		iface->radar_background.cac_started = 1;
	return 0;
}

int __wrap_hostapd_switch_channel(struct hostapd_data *hapd, struct csa_settings *s);
int __wrap_hostapd_switch_channel(struct hostapd_data *hapd, struct csa_settings *s)
{
	int i = ncsa < 16 ? ncsa++ : 15;

	csa[i].freq = s->freq_params.freq;
	csa[i].bw = s->freq_params.bandwidth;
	hapd->cs_freq_params = s->freq_params;
	hapd->csa_in_progress = 1;
	return 0;
}

static eloop_timeout_handler tmo_h;
static void *tmo_ctx;
static unsigned int tmo_s;
int __wrap_eloop_register_timeout(unsigned int secs, unsigned int usecs, eloop_timeout_handler h, void *e, void *u);
int __wrap_eloop_register_timeout(unsigned int secs, unsigned int usecs, eloop_timeout_handler h, void *e, void *u)
{
	tmo_h = h;
	tmo_ctx = e;
	tmo_s = secs;
	return 0;
}
int __wrap_eloop_cancel_timeout(eloop_timeout_handler h, void *e, void *u);
int __wrap_eloop_cancel_timeout(eloop_timeout_handler h, void *e, void *u)
{
	if (h == tmo_h)
		tmo_h = NULL;
	return 0;
}
int __wrap_eloop_is_timeout_registered(eloop_timeout_handler h, void *e, void *u);
int __wrap_eloop_is_timeout_registered(eloop_timeout_handler h, void *e, void *u) { return h == tmo_h; }
int __wrap_hostapd_disable_iface(struct hostapd_iface *iface);
int __wrap_hostapd_disable_iface(struct hostapd_iface *iface) { nstop++; return 0; }
int __wrap_hostapd_enable_iface(struct hostapd_iface *iface);
int __wrap_hostapd_enable_iface(struct hostapd_iface *iface) { nstart++; return 0; }
int __wrap_ieee802_11_set_beacon(struct hostapd_data *hapd);
int __wrap_ieee802_11_set_beacon(struct hostapd_data *hapd) { return 0; }
void __wrap_hostapd_neighbor_set_own_report(struct hostapd_data *hapd);
void __wrap_hostapd_neighbor_set_own_report(struct hostapd_data *hapd) { }
int __wrap_hostapd_refresh_all_iface_beacons(struct hostapd_iface *iface);
int __wrap_hostapd_refresh_all_iface_beacons(struct hostapd_iface *iface) { return 0; }
void __wrap_hostapd_logger(void *ctx, const u8 *addr, unsigned int module, int level, const char *fmt, ...);
void __wrap_hostapd_logger(void *ctx, const u8 *addr, unsigned int module, int level, const char *fmt, ...) { }
void __wrap_wpa_msg(void *ctx, int level, const char *fmt, ...);
void __wrap_wpa_msg(void *ctx, int level, const char *fmt, ...)
{
	char b[256];
	va_list ap;

	va_start(ap, fmt);
	vsnprintf(b, sizeof(b), fmt, ap);
	va_end(ap);
	if (os_strncmp(b, "AP-CSA-F", 8))
		return;
	os_strlcpy(last_msg, b, sizeof(last_msg));
	nfail += !os_strncmp(b, "AP-CSA-FAILED ", 14);
	nfin += !os_strncmp(b, "AP-CSA-FINISHED ", 16);
}

static void set_dfs(int lo, int hi, int state)
{
	int i;

	for (i = 0; i < mode.num_channels; i++)
		if (ch[i].freq >= lo && ch[i].freq <= hi && (ch[i].flag & HOSTAPD_CHAN_RADAR))
			ch[i].flag = (ch[i].flag & ~HOSTAPD_CHAN_DFS_MASK) | state;
}

static struct hostapd_iface *iface;
static struct hostapd_config *conf;

static void at(int freq, int bw, int cf1)	/* the AP serves here */
{
	iface->freq = freq;
	conf->channel = (freq - 5000) / 5;
	conf->secondary_channel = bw >= 40 ? 1 : 0;
	conf->ieee80211n = conf->ieee80211ac = conf->ieee80211ax = conf->ieee80211be = 1;
	hostapd_set_oper_chwidth(conf, bw == 80 ? CONF_OPER_CHWIDTH_80MHZ : CONF_OPER_CHWIDTH_USE_HT);
	hostapd_set_oper_centr_freq_seg0_idx(conf, bw == 80 ? (cf1 - 5000) / 5 : 0);
	nfail = nfin = ncac = ncsa = nstop = nstart = 0;
	last_msg[0] = 0;
}

static int cw(int bw) { return bw == 160 ? CHAN_WIDTH_160 : bw == 80 ? CHAN_WIDTH_80 : bw == 40 ? CHAN_WIDTH_40 : CHAN_WIDTH_20; }

/* CHAN_SWITCH from the control interface: the request, then CH_SWITCH_STARTED on every BSS; eht = 0 asks for a
 * switch without EHT, as a chan_switch line with no "eht" does */
static void ask_p(int freq, int bw, int cf1, int eht, int punct)
{
	size_t i;

	for (i = 0; i < iface->num_bss; i++) {
		struct hostapd_data *h = iface->bss[i];

		os_memset(&h->cs_freq_params, 0, sizeof(h->cs_freq_params));
		h->cs_freq_params.freq = freq;
		h->cs_freq_params.bandwidth = bw;
		h->cs_freq_params.center_freq1 = cf1;
		h->cs_freq_params.punct_bitmap = punct;
		h->csa_in_progress = 1;
	}
	conf->ch_switch_vht_config = CH_SWITCH_VHT_ENABLED;
	conf->ch_switch_he_config = CH_SWITCH_HE_ENABLED;
	conf->ch_switch_eht_config = eht ? CH_SWITCH_EHT_ENABLED : CH_SWITCH_EHT_DISABLED;
	for (i = 0; i < iface->num_bss; i++)
		hostapd_event_ch_switch(iface->bss[i], freq, 1, 1, cw(bw), cf1, 0, punct, 0);
}
static void ask(int freq, int bw, int cf1, int eht) { ask_p(freq, bw, cf1, eht, 0); }

static void done_p(int freq, int bw, int cf1, int punct)	/* CH_SWITCH_NOTIFY on every BSS */
{
	size_t i;

	for (i = 0; i < iface->num_bss; i++)
		hostapd_event_ch_switch(iface->bss[i], freq, 1, bw >= 40 ? 1 : 0, cw(bw), cf1, 0, punct, 1);
}
static void done(int freq, int bw, int cf1) { done_p(freq, bw, cf1, 0); }

static int open_csa(void) { return iface->bss[0]->csa_in_progress + iface->bss[1]->csa_in_progress; }

static void chain(int freq, int bw, int running)	/* the background chain's state */
{
	iface->radar_background.channel = freq ? (freq - 5000) / 5 : -1;
	iface->radar_background.freq = freq;
	iface->radar_background.secondary_channel = 1;
	iface->radar_background.oper_chwidth = bw == 80 ? CONF_OPER_CHWIDTH_80MHZ : CONF_OPER_CHWIDTH_USE_HT;
	iface->radar_background.centr_freq_seg0_idx = bw == 80 ? (freq + 30 - 5000) / 5 : 0;
	iface->radar_background.cac_started = running;
	iface->radar_background.temp_ch = iface->radar_background.upgrade = iface->radar_background.widen = 0;
	iface->radar_background.cfg_chwidth_set = 1;	/* configured: 100/80 */
	iface->radar_background.cfg_chwidth = CONF_OPER_CHWIDTH_80MHZ;
	iface->radar_background.cfg_seg0 = 106;
	iface->radar_background.cfg_freq = 5500;
	iface->radar_background.cfg_sec = 1;
}

static int kernel_freq;	/* what the kernel says the AP is on (0: it has no channel) */
static int fake_channel_info(void *priv, struct wpa_channel_info *ci)
{
	os_memset(ci, 0, sizeof(*ci));
	ci->frequency = kernel_freq;
	return 0;
}
static const struct wpa_driver_ops fake_driver = { .name = "fake", .channel_info = fake_channel_info };

static void enabled_s_ago(int s)	/* the AP became ENABLED s seconds ago */
{
#ifdef AP_CSA_FAILED	/* absent in the control tree without 0020 */
	os_get_reltime(&iface->enabled_at);
	iface->enabled_at.sec -= s;
	iface->stopped_restarts = 0;
	iface->bss[0]->drv_stopped = iface->bss[1]->drv_stopped = false;
#endif
	tmo_h = NULL;
	nstop = nstart = 0;
}

static void fire(void)
{
	eloop_timeout_handler h = tmo_h;

	tmo_h = NULL;
	if (h)
		h(tmo_ctx, NULL);
}

int main(void)
{
	static struct hostapd_iface ifc;
	static const int chans[] = { 36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144, 149 };
	struct hostapd_data *bss[2];
	unsigned int k;
	int n = 0, i;

	wpa_debug_level = MSG_ERROR;
	conf = hostapd_config_defaults();
	if (!conf)
		return 2;
	for (k = 0; k < ARRAY_SIZE(chans); k++) {
		struct hostapd_channel_data *c = &ch[n++];

		c->chan = chans[k];
		c->freq = 5000 + 5 * chans[k];
		c->allowed_bw = HOSTAPD_CHAN_WIDTH_20 | HOSTAPD_CHAN_WIDTH_40P | HOSTAPD_CHAN_WIDTH_40M | HOSTAPD_CHAN_WIDTH_80;
		c->max_tx_power = 20;
		if (chans[k] >= 100 && chans[k] <= 144)
			c->flag = HOSTAPD_CHAN_RADAR | HOSTAPD_CHAN_DFS_USABLE;
		if (chans[k] < 100 || chans[k] >= 144)
			c->flag |= HOSTAPD_CHAN_DISABLED;
	}
	mode.mode = HOSTAPD_MODE_IEEE80211A;
	mode.channels = ch;
	mode.num_channels = n;
	mode.ht_capab = HT_CAP_INFO_SUPP_CHANNEL_WIDTH_SET;
	conf->hw_mode = HOSTAPD_MODE_IEEE80211A;
	conf->ieee80211h = 1;
	conf->enable_background_radar = 1;

	iface = &ifc;
	dl_list_init(&iface->sta_seen);
	iface->conf = conf;
	iface->num_bss = 2;
	iface->bss = os_calloc(2, sizeof(*iface->bss));
	for (i = 0; i < 2; i++) {
		bss[i] = iface->bss[i] = os_zalloc(sizeof(struct hostapd_data));
		bss[i]->iface = iface;
		bss[i]->iconf = conf;
		bss[i]->conf = conf->bss[0];
		bss[i]->msg_ctx = bss[i];
		bss[i]->started = 1;
	}
	iface->current_mode = &mode;
	iface->hw_features = &mode;
	iface->num_hw_features = 1;
	iface->drv_flags2 = WPA_DRIVER_FLAGS2_RADAR_BACKGROUND;
	iface->dfs_domain = HOSTAPD_DFS_REGION_ETSI;
	iface->state = HAPD_IFACE_ENABLED;
	set_dfs(5500, 5560, HOSTAPD_CHAN_DFS_AVAILABLE);
	set_dfs(5660, 5680, HOSTAPD_CHAN_DFS_AVAILABLE);

	/* E1 */
	at(5500, 80, 5530);
	chain(5660, 40, 0);
	ask(5660, 40, 5670, 0);
	CHECK(iface->freq == 5660 && conf->ieee80211be == 0, "E1 (premise) STARTED alone moves hostapd's channel and modes (freq %d be %d)", iface->freq, conf->ieee80211be);
	done(5500, 80, 5530);
	CHECK(open_csa() == 0, "E1 a switch that was not made is over on both BSSes (%d still open)", open_csa());
	CHECK(iface->freq == 5500 && conf->channel == 100 && hostapd_get_oper_chwidth(conf) == CONF_OPER_CHWIDTH_80MHZ &&
	      hostapd_get_oper_centr_freq_seg0_idx(conf) == 106, "E1 hostapd is back on 100/80 (freq %d chan %d width %d seg0 %d)",
	      iface->freq, conf->channel, hostapd_get_oper_chwidth(conf), hostapd_get_oper_centr_freq_seg0_idx(conf));
	CHECK(conf->ieee80211ac == 1 && conf->ieee80211ax == 1 && conf->ieee80211be == 1, "E1 the PHY modes of before (ac %d ax %d be %d)",
	      conf->ieee80211ac, conf->ieee80211ax, conf->ieee80211be);
	CHECK(nfail == 2 && nfin == 0, "E1 AP-CSA-FAILED on both BSSes, no AP-CSA-FINISHED (%d / %d; \"%s\")", nfail, nfin, last_msg);
	CHECK(nstop == 0, "E1 the old channel is still available: the AP is not restarted (%d)", nstop);
	CHECK(ncac == 0 && iface->radar_background.channel == 132 && iface->radar_background.cfg_freq == 5500,
	      "E1 the standby on 132/40 and the way back stand (chan %d, %d new CAC)", iface->radar_background.channel, ncac);

	/* E2 */
	at(5500, 80, 5530);
	chain(0, 0, 0);
	ask(5580, 40, 5590, 1);
	done(5580, 40, 5590);
	CHECK(open_csa() == 0 && nfail == 0 && nfin == 2 && conf->channel == 116, "E2 a switch that was made: AP-CSA-FINISHED on both (%d / %d, chan %d)", nfin, nfail, conf->channel);

	/* E3, E4 */
	at(5660, 40, 5670);
	chain(0, 0, 0);
	ask(5660, 80, 5690, 1);
	done(5660, 40, 5670);
	CHECK(open_csa() == 0 && nfail == 2 && nfin == 0, "E3 only the width was to change, and it did not: AP-CSA-FAILED (%d / %d)", nfail, nfin);
	at(5660, 40, 5670);
	ask(5660, 80, 5690, 1);
	done(5660, 80, 5690);
	CHECK(open_csa() == 0 && nfail == 0 && nfin == 2, "E3 it did, with the puncturing as it was: AP-CSA-FINISHED (%d / %d)", nfin, nfail);
	at(5660, 40, 5670);
	ask(5500, 80, 5530, 1);
	done(5500, 40, 5510);
	CHECK(open_csa() == 0 && nfail == 0 && nfin == 2 && hostapd_get_oper_chwidth(conf) == CONF_OPER_CHWIDTH_USE_HT,
	      "E4 the asked channel with less width: made, and the width is the real one (%d / %d)", nfin, nfail);

	/* E5 */
	at(5500, 80, 5530);
	chain(0, 0, 0);
	set_dfs(5580, 5600, HOSTAPD_CHAN_DFS_AVAILABLE);	/* the driver reports only a channel the AP may serve on */
	ask(5660, 40, 5670, 1);
	done(5580, 40, 5590);
	CHECK(open_csa() == 0 && nfail == 2 && nfin == 0 && iface->freq == 5580 && conf->channel == 116 && nstop == 0,
	      "E5 the radio went to a third channel: over, and hostapd is there (freq %d chan %d, %d stop)", iface->freq, conf->channel, nstop);

	/* E6 */
	at(5500, 80, 5530);
	chain(5660, 40, 0);
	ask(5660, 40, 5670, 1);
	set_dfs(5500, 5560, HOSTAPD_CHAN_DFS_UNAVAILABLE);
	done(5500, 80, 5530);
	CHECK(open_csa() == 0 && nstop == 1 && nstart == 1,
	      "E6 a radar came on the old channel while the switch was open: the AP does not stay there (%d stop, %d start)", nstop, nstart);
	CHECK(ncac == 0, "E6 the restart picks the background chain, not the end of the switch (%d CAC)", ncac);
	set_dfs(5500, 5560, HOSTAPD_CHAN_DFS_AVAILABLE);

	/* E8: the low half enabled for once, 52-64 radar */
	for (i = 0; i < mode.num_channels; i++)
		if (ch[i].freq < 5400)
			ch[i].flag = ch[i].freq < 5250 ? 0 : HOSTAPD_CHAN_RADAR | HOSTAPD_CHAN_DFS_AVAILABLE;
	for (k = 0; k < 3; k++) {
		int cf1 = k == 2 ? 5245 : 5250;	/* 5245: no block starts there */

		at(5180, 80, 5210);
		hostapd_set_oper_chwidth(conf, CONF_OPER_CHWIDTH_160MHZ);
		hostapd_set_oper_centr_freq_seg0_idx(conf, 50);
		chain(0, 0, 0);
		conf->enable_background_radar = 0;
		set_dfs(5260, 5320, HOSTAPD_CHAN_DFS_AVAILABLE);
		ask(5180, 80, 5210, 1);
		if (k)
			set_dfs(5280, 5280, HOSTAPD_CHAN_DFS_UNAVAILABLE);
		done(5180, 160, cf1);
		CHECK(open_csa() == 0 && nfail == 2 && nstop == (k == 1),
		      "E8 36/160, not made, %s (%d restart)", k == 0 ? "52-64 clear: it stays" : k == 1 ? "a radar on 56: restarted" :
		      "a block hostapd cannot place: it stays", nstop);
	}
	conf->enable_background_radar = 1;
	for (i = 0; i < mode.num_channels; i++)
		if (ch[i].freq < 5400)
			ch[i].flag = HOSTAPD_CHAN_DISABLED;

	/* E7 */
	at(5500, 80, 5530);
	conf->punct_bitmap = 0;
	ask_p(5500, 80, 5530, 1, 8);
	done_p(5500, 80, 5530, 0);
	CHECK(open_csa() == 0 && nfail == 2 && nfin == 0 && conf->punct_bitmap == 0,
	      "E7 only the puncturing was to change, and it did not: AP-CSA-FAILED (%d / %d; \"%s\")", nfail, nfin, last_msg);
	at(5500, 80, 5530);
	conf->punct_bitmap = 0;
	ask_p(5500, 80, 5530, 1, 8);
	done_p(5500, 80, 5530, 8);
	CHECK(open_csa() == 0 && nfail == 0 && nfin == 2 && conf->punct_bitmap == 8, "E7 it did: AP-CSA-FINISHED (%d / %d)", nfin, nfail);
	conf->punct_bitmap = 0;

	/* C1: the user takes the standby's own channel */
	at(5500, 80, 5530);
	chain(5660, 40, 0);
	set_dfs(5500, 5560, HOSTAPD_CHAN_DFS_USABLE);
	set_dfs(5580, 5640, HOSTAPD_CHAN_DFS_UNAVAILABLE);
	ask(5660, 40, 5670, 1);
	done(5660, 40, 5670);
	CHECK(ncac == 1 && cac[0].bg && cac[0].freq >= 5500 && cac[0].freq <= 5560 && iface->radar_background.channel != 132,
	      "C1 the AP took the standby's channel: another standby is picked (chan %d, %d CAC, %d MHz)", iface->radar_background.channel, ncac, ncac ? cac[0].freq : 0);
	CHECK(iface->radar_background.cfg_freq == 5660 && !iface->radar_background.upgrade,
	      "C1 the channel the user chose is the one to come back to (%d MHz, upgrade %d)", iface->radar_background.cfg_freq, iface->radar_background.upgrade);

	/* C2: the radar on that channel; the chain's last channel is still it (its new pick refused, say) */
	at(5660, 40, 5670);
	chain(5660, 40, 0);
	set_dfs(5500, 5560, HOSTAPD_CHAN_DFS_AVAILABLE);
	hostapd_dfs_radar_detected(iface, 5660, 1, 1, CHAN_WIDTH_40, 5670, 0);
	CHECK(ncsa + nstop > 0, "C2 a radar on the AP's own channel makes the AP leave it (%d CSA, %d restart, %d CAC)", ncsa, nstop, ncac);
	for (i = 0; i < 2; i++)
		bss[i]->csa_in_progress = 0;
	set_dfs(5660, 5680, HOSTAPD_CHAN_DFS_AVAILABLE);

	/* C3: the driver moved the AP by itself onto the standby (no switch of hostapd's open) */
	at(5500, 80, 5530);
	chain(5660, 40, 0);
	set_dfs(5500, 5560, HOSTAPD_CHAN_DFS_USABLE);
	done(5660, 40, 5670);
	CHECK(iface->radar_background.cfg_freq == 5500 && iface->radar_background.cfg_chwidth == CONF_OPER_CHWIDTH_80MHZ,
	      "C3 a move the driver made keeps the way back to 100/80 (%d MHz)", iface->radar_background.cfg_freq);
	CHECK(iface->radar_background.channel != 132, "C3 the standby is no longer the home (chan %d)", iface->radar_background.channel);

	/* C4 */
	chain(5660, 40, 1);
	hostapd_dfs_background_deinit(iface);
	CHECK(iface->radar_background.channel == -1 && !iface->radar_background.cac_started && iface->radar_background.cfg_chwidth_set,
	      "C4 the AP taken down: the chain is off, the way back stands (chan %d)", iface->radar_background.channel);

	/* S1..S3 */
	at(5500, 80, 5530);
	tmo_h = NULL;
	wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
	wpa_supplicant_event(bss[1], EVENT_INTERFACE_UNAVAILABLE, NULL);
	CHECK(tmo_h && tmo_s <= 5 && nstop == 0, "S1 the driver stopped the AP: a restart is due in %u s", tmo_h ? tmo_s : 0);
	fire();
	CHECK(nstop == 1 && nstart == 1, "S1 one restart for both BSSes (%d down, %d up)", nstop, nstart);
	at(5500, 80, 5530);
	bss[0]->bss_parked = 1;
	wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
#ifdef AP_CSA_FAILED	/* absent in the control tree without 0020 */
	bss[1]->drv_stopped = 0;
#endif
	fire();
	bss[0]->bss_parked = 0;
	wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
	bss[0]->disabled = 1;
	fire();
	bss[0]->disabled = 0;
	CHECK(nstop == 0, "S2 a parked or a disabled BSS restarts nothing (%d)", nstop);
	for (i = 0; i < 12; i++) {
		wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
		fire();
	}
	CHECK(nstop > 0 && nstop < 6, "S3 a driver that keeps stopping the AP is not followed for ever (%d restarts of 12 stops)", nstop);

	/* S4 */
	{
		static struct hostapd_bss_config link;

		link = *conf->bss[0];
		link.mld_ap = 1;
		bss[1]->conf = &link;
		at(5500, 80, 5530);
		enabled_s_ago(100);
		wpa_supplicant_event(bss[1], EVENT_INTERFACE_UNAVAILABLE, NULL);
		CHECK(!tmo_h && nstop == 0, "S4 an AP MLD link stopped alone does not restart its radio (%d)", nstop);
#ifdef AP_CSA_FAILED
		wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
		bss[0]->drv_stopped = 0;	/* its beacon was set again before the 2 s were over */
#endif
		fire();
		CHECK(nstop == 0, "S4 the plain BSS is back, the link is not: no restart for it (%d)", nstop);
		for (i = 0; i < 4; i++) {
			wpa_supplicant_event(bss[1], EVENT_INTERFACE_UNAVAILABLE, NULL);
			wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
			fire();
		}
		CHECK(nstop == 1, "S4 with a plain BSS of the radio stopped too: one restart, not more (%d of 4 stops)", nstop);
		bss[1]->conf = conf->bss[0];
	}

	/* S5 */
	bss[0]->driver = bss[1]->driver = &fake_driver;
	enabled_s_ago(1);
	kernel_freq = 5500;
	wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
	fire();
	CHECK(nstop == 0, "S5 a stop from before the restart, read after it: the AP on air is left alone (%d)", nstop);
	enabled_s_ago(1);
	kernel_freq = 0;
	wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
	fire();
	CHECK(nstop == 1, "S5 a stop right after the start is still answered (%d)", nstop);
	enabled_s_ago(60);
	kernel_freq = 5500;	/* the radio's: its other BSS is up */
	wpa_supplicant_event(bss[0], EVENT_INTERFACE_UNAVAILABLE, NULL);
	fire();
	CHECK(nstop == 1, "S5 one BSS stopped later, with the other still up, is restarted (%d)", nstop);

	printf("%s: %d RED\n", bad ? "RED" : "GREEN", bad);
	return bad ? 1 : 0;
}
