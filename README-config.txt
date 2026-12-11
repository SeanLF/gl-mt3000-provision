GL-MT3000 - Configuration Notes
====================================================
Last updated: 2026-11-22 (running 4.11.1 release3)

LOCATION-SPECIFIC (example: FTTH via ISP router -- update when travelling)
---------------------------------------------------------
Upstream: FTTH ~330/430 Mbps via ISP all-in-one router.
  Uplinks: ethernet WAN into the ISP LAN (primary, metric 10) and
  repeater on the ISP 5GHz SSID (failover, metric 20).
  kmwan swaps the default route automatically when ethernet unplugs.

SQM/CAKE (managed by setup-link script):
  Decision rule (2026-09-10): <50 Mbps CAKE 85%; 50-100 CAKE 92%; >100 shape
  at 92% if ping under load rises >10 ms over idle (BLOAT_OK_MS) OR the
  latency could not be measured (shape rather than gamble), unshaped only when
  measured clean; >300 (CAKE_MAX_KBPS, an unmeasured estimate of the mt7981
  CAKE ceiling) always unshaped. Latency is one instrument for idle and load:
  fping (busybox ping before 4.11) to 1.1.1.1, sampled in 2 s windows for the
  whole transfer, worst window wins; gl_speedtest's own ping lines target
  Cloudflare's edge and are not mixed in. Rates are the 10 s averages, not the
  peak, capped at 100 MB down / 50 MB up per phase for tethered phones. A
  parsed rate under 1 Mbps is a stalled transfer and is rejected. gl_speedtest
  failing falls back to the Ookla CLI when present. Link type is remembered
  from the last apply/off at this place and offered as the interactive
  default; without a tty arrive assumes ethernet (an ADSL profile must not
  follow you to a hotel).
  Why: this DOCSIS 3.1 line (the modem then, the modem since 2026-11-14; PIE AQM on the modem's
  upstream) bloats a moderate +25-47 ms unshaped and delivers ~100-105 Mbps,
  so the old ">100 = unshaped" rule chose wrong here; a clean fibre line
  still goes unshaped. Measured on the router, 18 pings to 1.1.1.1 during a
  20 s saturating transfer: unshaped avg 46 / max 73 ms; CAKE 92/92 avg 16 /
  max 28 ms (idle 20.6). Tests: tests/setup-link.bats (mise run test).
  setup-link apply <down> <up> dsl       -- ADSL locations (ATM, MTU 1450)
  setup-link apply <down> <up> docsis    -- behind a cable modem (overhead 18)
  setup-link apply <down> <up> ethernet  -- hotel/tether (overhead 34)
  setup-link off                         -- fast links >100 Mbps
  setup-link test                        -- speed test + suggestion
  setup-link timezone [zone]             -- IANA zone -> POSIX with DST rules

  Current (home, 100/100 plan, ethernet WAN into a DOCSIS cable gateway):
    setup-link off  (since 2026-10-01). The line rarely saturates (avg ~1 Mbps
    over 11 h), and CAKE's 8 Mbps tax shows on every big download while its
    latency win only shows when the line is full. Re-shape with:
    setup-link apply 100 100 docsis  -- CAKE 92/92 Mbit, overhead 18, MTU 1500
    Use the plan rate, not one speedtest: measured 99/85 on 2026-09-10 but
    upload varies with the server. Not 'dsl': DOCSIS has no ATM cells.
  Fast links >100 Mbps get 'setup-link off' (no SQM, HW offload on, MTU 1500).
  The 'dsl' flag sets: ATM linklayer, overhead 40, ack-filter-aggressive, rtt 50ms
  The 'ethernet' flag sets: ethernet linklayer, overhead 34, rtt 50ms
  Both use: layer_cake.qos, diffserv4, nat, split-gso

MTU: managed by setup-link (1450 for dsl, 1500 otherwise).
  1450 is ATM cell alignment (31 cells, zero padding waste); fw3 clamps
  TCP MSS via "clamp to PMTU".

ROUTER-WIDE (keep everywhere)
---------------------------------------------------------

1. REPEATER auto=2 (WAN_ONLY mode), disabled=0
   uci set repeater.@main[0].auto='2' && uci commit repeater
   When ethernet WAN is online, the repeater daemon idles (no scanning).
   When ethernet disconnects, scanning resumes for hotel WiFi.
   Prevents 100-130ms WiFi latency spikes every 5-10s.
   Values: 0=never auto-switch, 1=always scan (default), 2=WAN-only
   disabled MUST stay 0: the web UI off-toggle sets disabled=1, which stops
   the gl-repeater daemon and removes its ubus API -- repeater join then
   fails silently everywhere (found 2026-06-10; provision.sh now enforces 0).
   auto=2 already makes "off while wired" automatic; never hard-disable.
   WARNING: 4.9.x's /etc/uci-defaults/gl-repeater explicitly forces auto=2
   back to 1 on first boot. Re-run provision.sh after any firmware upgrade.
   Daemon binary still appears to honor value 2 (verified via static diff
   of gl-sdk4-repeater-v2 between 4.8.1 and 4.9.0_beta1: no opcode removed),
   but this is unconfirmed at runtime. Watch logread for repeater behavior
   after re-applying.

2. HARDWARE OFFLOAD DISABLED
   uci set mtkhnat.global.enable='0' && uci commit mtkhnat
   mtkhnat bypasses SQM/CAKE when offloading flows.
   MUST stay disabled whenever SQM is active. Re-enable if SQM is off.

3. WIFI .dat TUNING (/etc/wireless/mediatek/mt7981.dbdc.b0,1.dat)
   AMSDU_NUM=8        (default: max aggregation, no meaningful latency cost)
   TWTSupport=0       (was 1: eliminates TWT buffering)
   VOW_Airtime_Fairness_En=0  (was 1: unnecessary with few clients)
   BSSColorValue=1    (was 255: enables proper 802.11ax spatial reuse)
   BssidNum             not managed: mtk-wifi-configurator overwrites from UCI interface count
   Changes require: wifi reload (briefly drops WiFi)

4. SYSCTL TUNING (/etc/sysctl.d/99-latency-tuning.conf)
   tcp_rmem/wmem max=524288    (cap TCP buffers, prevents bloat)
   tcp_limit_output_bytes=131072  (reduce batching on slow links)
   tcp_slow_start_after_idle=0 (keep connections warm)
   tcp_ecn=2                   (request ECN, works with CAKE)
   tcp_fastopen=3              (client + server TFO)
   conntrack established=3600  (1h vs 5d default)
   conntrack time_wait=30      (30s vs 120s default)
   ECN GOTCHA (found 2026-09-10): fw3 writes /proc/sys/net/ipv4/tcp_ecn from
   firewall.@defaults[0].tcp_ecn (default 0) on every firewall reload, which
   runs after sysctl at boot and again on each ifup. The sysctl line was
   silently 0 at runtime for months. provision.sh now sets the firewall
   option to 2 and compares live sysctl values, not just the file.

5. KMWAN HEALTH CHECK
   Sensitivity=10000 (was 3000), pings every 10s not 1s.
   Per-interface disable via kmwan.<iface>.disabled='1' (NOT 'enabled' --
   kmwan ignores that key).
     - modem_1_1_2 / modem_1_1_2_6: disabled. Phantom interfaces, MT3000 has
       no cellular slot.
     - wan6 / wwan6 / tethering6: stay at firmware default (disabled). We
       don't currently use IPv6 over multi-WAN.
     - wwan / tethering: LEFT TRACKED. Repeater (auto=2) handles WHEN to
       bring them up; kmwan handles HOW to route once they're active.
       Disabling them in kmwan would break automatic default-route handoff
       when ethernet drops and repeater connects to hotel WiFi.

6. DNS (NextDNS over TLS)
   dnsmasq cache=1000 (was 150) -- 4.8.x only. On gl-dns-v2 firmware (4.9+)
   /etc/init.d/gl_dns boot() re-applies the DNS config through the dns RPC
   whenever mode != auto, and that rewrite deletes dhcp cachesize, so it is
   back to dnsmasq's default 150 after every boot (verified on 4.11.0: it
   survives service restarts, not boot). The forwarder behind dnsmasq on
   4.11 is AdGuard dnsproxy started WITHOUT --cache. provision.sh skips the
   key on v2 rather than fight the firmware; if the 150-entry cache ever
   shows up as latency, the S99 setup-link boot hook runs after gl_dns (S95)
   and could reinstate it.
   NextDNS via GL.iNet encrypted DNS, override all clients + override VPN DNS.
   NextDNS ID set per-profile (not stored in provision script).

   Backend stack changed in 4.9.x:
     4.8.x: gl-dns package + Stubby (DoT only).
            keys: mode=secure / proto=DoT / dot_provider=1 (NextDNS)
     4.9.x: gl-dns-v2 package + dnscrypt-proxy2 (DoT/DoH/DoQ/DNSCrypt).
            keys: mode=secure / proto=dot / provider=nextdns
   provision.sh detects the live package and writes the right schema.
   On a 4.8 -> 4.9 upgrade WITH config retention, /etc/uci-defaults/99-dns
   migrates old gl-dns config to gl-dns-v2 then deletes /etc/config/gl-dns.

7. TAILSCALE
   Managed by GL's gl-sdk4-tailscale: /etc/init.d/tailscale runs
   /usr/sbin/tailscaled, and /usr/bin/gl_tailscale runs
   'tailscale up --reset --accept-routes ... --accept-dns=false' on every
   reload. Anything passed to 'tailscale up' by hand (exit node, routes) is
   wiped on the next reload: set those in the web UI (Applications > Tailscale).
   The in-UI updater writes the new daemon to /usr/sbin/tailscaled and the
   CLI to /usr/bin/tailscale but leaves an older /usr/sbin/tailscale behind,
   which wins on PATH. provision.sh checks CLI == daemon version and symlinks
   /usr/sbin/tailscale -> /usr/bin/tailscale when they differ.

JOINING WIFI (travel/hotel WiFi)
---------------------------------------------------------
CLI (from laptop or router):  setup-link wifi <ssid> <key>
  Re-enables the repeater if the web UI toggle disabled it, starts the
  daemon, joins via ubus, polls until connected, prints band + signal.
  Status only: setup-link wifi
Web UI alternative: Internet > Repeater.
auto=2 means it only scans when ethernet WAN is down.
When you plug ethernet back in, it idles automatically.

FLASH RECORD: 4.11.0 release3 -> 4.11.1 release3 (2026-11-22, at home, sysupgrade keep-settings)
---------------------------------------------------------
Why: GL.iNet security notice 2026-11-20 (cloud remote-management abuse
  installed malware on some routers; GoodCloud was never bound here). Image
  from fw.gl-inet.com/firmware/mt3000/release/list-sha256.txt, sha256
  d511cc5c...795da, 'sysupgrade -T' OK. Down 21:01:27 -> wan ifup 21:03:10.
Pre-flash indicators all clean (from the notice and 4.11.1's own cleanup,
  /etc/uci-defaults/00-system-check): no 'crond -i /tmp/.log' process, no
  /etc/config/.gl/boot.sh, no /etc/glinet/.cache/{watch,wake,rtty_keep}.sh
  in cron or rc.local, /etc/init.d/urandom_seed identical to /rom.
Static diff vs 4.11.0: same kernel 5.4.211 and OpenWrt base; adds HaLow
  (morse) drivers, wpad, umdns, mdns refresh in rc.local; gl-repeater
  uci-defaults only changes MAC selection. lua5.4, eco.hash.hmac, fping,
  gl_speedtest all still present; keep list carried line-log, modem-syslog,
  setup-link and the crontab through untouched.
First boot reset, put back by provision.sh: WiFi .dat tuning (TWT,
  airtime fairness, BSS colour), opkg tcpdump/mtr, repeater auto 2 -> 1.
  Tailscale fell back to the ROM's 1.92.5 (overlay 1.104.7 not kept). The
  admin console's Update then failed: "failed to find cmd/tailscale binary:
  tailscale executable not found in expected place". tailscaled's remote
  update only looks for /usr/bin/tailscale next to /usr/sbin/tailscaled, and
  the ROM ships one combined binary with /usr/sbin/tailscale -> tailscaled.
  Don't just symlink /usr/bin/tailscale to tailscaled for it: the updater
  resolves its own path through the link and could overwrite the daemon.
  Fixed by hand like GL's updater: pkgs.tailscale.com tailscale_1.104.7_arm64
  .tgz (sha256 checked), CLI -> /usr/bin/tailscale, daemon ->
  /usr/sbin/tailscaled, ln -sf /usr/bin/tailscale /usr/sbin/tailscale.
  Admin-console updates should work from then on (until the next flash).
  provision.sh sets repeater disabled=0; set back to 1 by hand (known drift).

FLASH RECORD: 4.8.1 -> 4.11.0 beta1 (2026-09-10, at home, sysupgrade keep-settings)
---------------------------------------------------------
What first boot did, as predicted by the static diff below:
  repeater auto 2 -> 1; sqm.@queue[0] (eth1) deleted and recreated last, so
  eth0 became queue[0] (setup-link's queue survived because eth1 was first);
  gl-dns migrated to gl-dns-v2 provider=nextdns proto=dot with the ID intact;
  dhcp cachesize removed by the DNS migration; WiFi .dat tuning reset;
  /etc/sysctl.d/99-latency-tuning.conf gone; setup-link, its init script,
  /etc/setup-link.last, /usr/bin/speedtest and the Tailscale 1.102.3 binaries
  gone (overlay is not kept). Two provision.sh runs put everything back; the
  first run exposed that a missing remote file aborted the script (fixed:
  every remote command substitution is now guarded).
Keep list: provision.sh now appends setup-link, its state, the sysctl file
  and speedtest to /etc/sysupgrade.conf, verified present in 'sysupgrade -b'.
WiFi: SKU tables unchanged, Tx-Power still 20 dBm / 100 mW on ch36 CA.
  Driver TEST-23 reports client signal in iwinfo assoclist ~47 dB lower for
  every client (-34 -> -81, -40 -> -91) while the Mac's own RSSI is unchanged
  (-57 -> -59) and the tuned .dat keys are back. Treat assoclist dBm on this
  driver as a different scale, not a power change.
cake-autorate trial (Mac on 5 GHz, networkQuality -v, same afternoon):
  no SQM (HW offload)    up 39 / down 98 Mbps   idle 1246 RPM   loaded 168 RPM (356 ms)
  static CAKE 92/92      up 75 / down 79        idle 1203       loaded 485 RPM (123 ms)
  CAKE + cake-autorate   up 83 / down 81        idle 1324       loaded 462 RPM (130 ms)
  Autorate matched static on latency with more throughput and ramped to its
  100 Mbit ceiling. GOTCHA: cake-autorate.<section>.ul_if must be the device
  (eth0) and dl_if the sqm ifb (ifb4eth0); with ul_if=wan it waits forever for
  'ifb-wan'. Left DISABLED with the section in place: its bounds are static
  numbers too, so on a hotel link setup-link's tiers and autorate's min/max
  would fight. Next step if wanted: have 'setup-link apply' write autorate
  bounds from the measured rate (min 25%, base 85%, max 100%) and enable it,
  replacing the fixed 85/92% tiers. Re-enable for testing:
    uci set cake-autorate.wan.enabled=1 && uci commit cake-autorate && /etc/init.d/cake-autorate start
gl_speedtest (4.11+): /usr/bin/gl_speedtest ping|download|upload against
  speed.cloudflare.com, one result line per phase, max_time bounds each run.
  SQM paused, back to back: Cloudflare 110.5 down / 112.7 up, idle ping 30 ms;
  Ookla 98.4 / 99.2, ping 21 ms. setup-link prefers gl_speedtest when present
  and falls back to the Ookla CLI, so the hand-copied binary is only needed on
  firmware before 4.11. Both measure the cable burst above the 100/100 plan;
  keep shaping on the plan rate at home.
Unshaped uplink measured 39 Mbps vs 75-83 shaped: the cable gateway's own
  upstream buffer throttles ACKs; SQM is worth keeping at home.

FIRMWARE 4.9.0 / 4.11.0 STATIC DIFF (done 2026-09-10 against 4.8.1)
---------------------------------------------------------
Extracted the three sysupgrade images (root squashfs) and compared. Same
kernel 5.4.211 and MTK SDK in all three. What touches this setup:
  - repeater: /etc/uci-defaults/gl-repeater in 4.9.0 AND 4.11.0 forces
    auto=2 back to 1 on first boot. The daemon (Lua bytecode run by eco)
    keeps its kmwan-status hooks in all three, nothing removed, so mode 2
    should still work; re-run provision.sh after the flash and watch logread.
  - DNS: stubby/gl-dns gone in 4.9.0; dnscrypt-proxy2/gl-dns-v2 replaces it.
    99-dns migration maps proto=DoT + dot_provider=1 -> provider=nextdns,
    proto=dot and carries nextdns_id. provision.sh writes the same schema.
  - SQM: sqm-scripts + kmod-sched-cake ship in the image from 4.9.0 (they are
    user-installed on 4.8.x). GL's own SQM UI appears; on first boot
    03_gl_sqm adds a 'service' section and rewrites sqm.@queue[0]. In 4.11.0
    it DELETES sqm.@queue[0] and recreates sqm.eth1. KEEP the stock disabled
    'eth1' stanza first in /etc/config/sqm so queue[0] is eth1, not our eth0.
  - 4.11.0 adds cake-autorate (disabled by default) and a network-quality
    probe (disabled). Both overlap setup-link; leave them off.
  - WiFi: SKU power tables (mt7981-sku.dat, sku_01_config.dat) are byte-
    identical across 4.8.1/4.9.0/4.11.0, so no regulatory power cut for us.
    Only default-profile change is HideSSID=1 in the shipped .dat, which does
    not affect the tuned keys. Driver kmod-mt_wifi TEST-16 -> TEST-23 in 4.11.
    Radio section names mt798111/mt798112 unchanged.
  - Tailscale: image ships 1.92.5 (was 1.80.3). gl_tailscale still runs
    'tailscale up --reset' but gains uci tailscale.settings.run_exit_node=1
    -> --advertise-exit-node, i.e. exit node is a UI/uci setting now.
  - ca-bundle 20210119 -> 20260601. dnsmasq 2.92. dropbear still 2024.86
    with classical kex only. OpenSSL 1.1.1q and curl 7.83 unchanged.
  - firewall/kmwan/mtkhnat defaults unchanged: tcp_ecn fix still needed.
  - Not in any image, so re-add after a flash: /usr/bin/speedtest (Ookla
    binary copied by hand) and luci-base (tzdata.lua for setup-link
    timezone). provision.sh --check reports both under Router Extras.

5 GHz BASELINE (2026-09-10, 4.8.1, country CA, ch36 HE80, txpower 100%)
  Router reports Tx-Power 20 dBm; txpowerlist tops out at 20 dBm (100 mW).
  Router sees this Mac at -34 dBm; Mac sees router at RSSI -57 / noise -94,
  HE-MCS 6, NSS 2, 648 Mbps. Re-measure after any flash:
    iwinfo rax0 info | grep Tx-Power; iwinfo rax0 txpowerlist | tail -1
    iwinfo rax0 assoclist            (router side)
    sudo wdutil info | grep -E "RSSI|Noise|Tx Rate"   (Mac side)

LINE-LOG (dropout evidence for the ISP, since 2026-10-01)
---------------------------------------------------------
/etc/line-log/events.log on flash, kept across sysupgrade. Sources:
  wan ifup/ifdown    /etc/hotplug.d/iface/90-line-log
  modem-log/-boot    cron */5: 'line-log modem' logs in to the modem (the
                     WAN gateway in router mode, else 192.168.100.1), copies
                     new event log entries (modem UTC time kept verbatim) and
                     notes a changed boot time and firmware version (ISP-pushed;
                     modem-firmware lines). The modem wipes its log on reboot,
                     so polling is the only way to keep what led up to one.
                     Modem since 2026-11-14: the modem, user login,
                     ROUTER mode (double NAT, on purpose). Its DOCSIS log is
                     hidden in bridge mode and with MAC passthrough (blank
                     login sees System/WAN only; Remote Log syslog also stops
                     in bridge mode). Go back to bridge once the line is fixed.
                     Before: the modem, bridge mode, 'user' + sticker password.
  internet-*         cron every minute: 'line-log probe' pings 1.1.1.1/8.8.8.8/
                     9.9.9.9 via eth0 while link and lease are up. After 3 misses
                     it logs whether the gateway and modem answer, runs
                     'ifup wan' once, and logs whether that brought it back
                     (yes = ISP wanted a fresh lease; no = modem/plant).
  loss               same probe, first ~42 s of each minute: 22 pings every
                     2 s to the ISP gateway (first hop past the modem),
                     1.1.1.1 and 8.8.8.8 in parallel; a line only when any
                     are lost, e.g. "203.0.113.1 (isp-gw) 0/22, 1.1.1.1
                     4/22, ...". Catches on-and-off loss the 3-miss rule
                     can't. Lost at the gateway too = cable segment. In
                     router mode the WAN gateway is the modem ("(modem)");
                     the ISP gateway is then hop 2 by traceroute, cached 1 h.
  note               hand-added context (deliberate reboots, reconstructions)
  modem-remotelog    the poll re-pointed the modem's remote log at us
Modem syslog: the the modem wipes its own log on restart and records no reason
(2026-11-19 it hung ~45 s and restarted, leaving nothing). So the 5-min poll
keeps the modem's remote log (/api/v1/remotelog) on, sent to our WAN address
on UDP 514, and modem-syslog (procd service, runs under /usr/bin/eco) writes
what arrives to /etc/line-log/modem-syslog.log, rotated to .1 at 256 KiB.
Firewall rule Allow-Modem-Syslog admits 192.168.0.1 only. The modem's config
library logs ~280 B/s of lock/lookup chatter (UTOPIA); that is dropped, so
the file stays empty while the modem is quiet. After a crash, read its tail.
Alerts: cron every minute, 'line-log heartbeat' pings the healthchecks.io
check 'gl-mt3000 line' (seanfloyd-infra tofu/healthchecks.tf; 60 s period +
60 s grace, email). No ping for ~2 min = an email while the line is still
down. Each ping's body is the events.log lines added since the last ping that
got through, so the first ping after an outage carries what happened; the
check's page on healthchecks.io shows it. The ping URL is a secret:
provision.sh writes HC_URL to /etc/line-log/hc.url (0600). The delivered
offset is /etc/line-log/hc.offset.
Read it: ssh root@192.168.8.1 cat /etc/line-log/events.log
Login: provision.sh writes MODEM_USER/MODEM_PASS to /etc/line-log/modem.user
and modem.pass (0600); never in this repo. the modem: MODEM_USER= MODEM_PASS=
.
One rejected login (not a timeout) creates /etc/line-log/login-failed and
polling stops (the modem counts failures toward a lockout) until provision.sh
runs again with the right login.
Hashing: PBKDF2 via GL's lua-eco (eco.hash.hmac/sha256) under lua5.4;
openssl 1.1.1q has no 'kdf'. 'line-log selftest' runs the RFC 7914 vector
and provision.sh flags a firmware that drops eco.

FIRMWARE UPGRADE CHECKLIST
---------------------------------------------------------
Easiest: re-run provision.sh from the laptop. It is idempotent and version-aware.
Manual checks if provisioning by hand:
  1. uci get repeater.@main[0].auto           (should be 2)
     uci get repeater.@main[0].disabled       (should be 0)
  2. uci get mtkhnat.global.enable             (should be 0)
  3. grep AMSDU_NUM /etc/wireless/mediatek/mt7981.dbdc.b1.dat  (should be 8)
  4. cat /etc/sysctl.d/99-latency-tuning.conf  (should exist)
     sysctl -n net.ipv4.tcp_ecn                 (should be 2; if 0, see ECN GOTCHA)
     uci get firewall.@defaults[0].tcp_ecn      (should be 2)
  5. grep rtt /usr/bin/setup-link              (should show rtt 50ms)
  6. NextDNS ID present:
       4.8.x:  uci get gl-dns.@dns[0].nextdns_id
       4.9.x+: uci get gl-dns-v2.@dns[0].nextdns_id
  7. uci show kmwan | grep disabled  (modem_1_1_2{,_6} should be 1)
  8. tailscale version | head -1; tailscaled --version   (should match)
  9. ls /usr/bin/speedtest /usr/lib/lua/luci/sys/zoneinfo/tzdata.lua  (extras)
 10. uci get sqm.@queue[0].interface   (eth1; provision.sh reorders if not)
