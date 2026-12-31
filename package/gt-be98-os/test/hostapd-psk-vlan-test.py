#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
# hostapd-psk-vlan-test.py HOSTAPD_SRC: patch hostapd/0026, the real hostapd_wpa_auth_update_vlan cut out of the tree
# over a model of ap_sta_set_vlan / ap_sta_bind_vlan. Exit 0 = the table is right and each mutant is refused.
import re,subprocess,sys,tempfile
s=open(sys.argv[1]+'/src/ap/wpa_auth_glue.c').read()
i=s.index('static int hostapd_wpa_auth_update_vlan('); f=s[i:s.index('\n}\n',i)+3]
C=r'''
#include <stdio.h>
#include <stdbool.h>
#include <string.h>
#include <stdint.h>
typedef uint8_t u8;
struct vlan_description{int notempty,untagged;};
struct cfg{void*vlan;}; struct ifc{unsigned drv_flags;};
struct hostapd_data{struct ifc*iface;struct cfg*conf;};
struct sta_info{u8 addr[6];int vlan_id;bool vlan_from_psk;int flags;};
#define WPA_DRIVER_FLAGS_VLAN_OFFLOAD 1
#define WLAN_STA_ASSOC 2
#define wpa_printf(...) ((void)0)
#define os_memset memset
static struct sta_info S; static int bound=-1,binds;
static struct sta_info*ap_get_sta(struct hostapd_data*h,const u8*a){return &S;}
static int hostapd_vlan_valid(void*v,struct vlan_description*d){return d->notempty&&(d->untagged==5||d->untagged==6);}
static int ap_sta_set_vlan(struct hostapd_data*h,struct sta_info*s,struct vlan_description*d){s->vlan_id=d&&d->notempty?d->untagged:0;return 0;}
static int ap_sta_bind_vlan(struct hostapd_data*h,struct sta_info*s){bound=s->vlan_id;binds++;return 0;}
'''+f+r'''
int main(void){struct ifc i={0};struct cfg c={0};struct hostapd_data h={&i,&c};int bad=0;u8 a[6]={0};
#define T(e) do{if(!(e)){bad++;printf("FALSE %s (offload %u)\n",#e,i.drv_flags);}}while(0)
for(i.drv_flags=0;i.drv_flags<2;i.drv_flags++){memset(&S,0,sizeof(S));S.flags=WLAN_STA_ASSOC;bound=-1;binds=0;
T(!hostapd_wpa_auth_update_vlan(&h,a,0)&&binds==0);			/* main password, nothing to undo: as before */
T(!hostapd_wpa_auth_update_vlan(&h,a,5)&&bound==5&&S.vlan_id==5);
T(!hostapd_wpa_auth_update_vlan(&h,a,6)&&bound==6);
T(!hostapd_wpa_auth_update_vlan(&h,a,0)&&bound==0&&S.vlan_id==0&&binds==3);	/* back */
T(!hostapd_wpa_auth_update_vlan(&h,a,0)&&binds==3);
S.vlan_id=7;S.vlan_from_psk=false;T(!hostapd_wpa_auth_update_vlan(&h,a,0)&&S.vlan_id==7&&binds==3);	/* RADIUS's stays */
if(!i.drv_flags)T(hostapd_wpa_auth_update_vlan(&h,a,9)<0);}
return bad!=0;}'''
def run(c):
    with tempfile.TemporaryDirectory() as t:
        open(t+'/t.c','w').write(c); subprocess.run(['cc','-w','-o',t+'/t',t+'/t.c'],check=True)
        r=subprocess.run([t+'/t'],capture_output=True,text=True); return r.returncode,r.stdout
rc,o=run(C); print('table', 'PASS' if not rc else 'FAIL\n'+o); bad=rc
for a,b in (("if (!sta->vlan_from_psk)\n			return 0;",""),("	sta->vlan_from_psk = true;",""),("ap_sta_set_vlan(hapd, sta, NULL)","0")):
    assert C.count(a)==1; r,_=run(C.replace(a,b)); bad|=not r; print('mutant refused' if r else 'MUTANT PASSES',repr(a[:40]))
sys.exit(1 if bad else 0)
