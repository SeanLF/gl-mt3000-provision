GL-MT3000 - Configuration Notes
====================================================
Running: 4.11.1 release3

LOCATION-SPECIFIC (example: FTTH via ISP router -- update when travelling)
---------------------------------------------------------
Upstream: FTTH ~330/430 Mbps via ISP all-in-one router.
  Uplinks: ethernet WAN into the ISP LAN (primary, metric 10) and
  repeater on the ISP 5GHz SSID (failover, metric 20).
  kmwan swaps the default route automatically when ethernet unplugs.

SQM/CAKE (managed by setup-link script):
  Decision rule: <50 Mbps CAKE 85%; 50-100 CAKE 92%; >100 shape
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
  setup-link apply <down> <up> dsl       -- ADSL locations (ATM, MTU 1450)
  setup-link apply <down> <up> docsis    -- behind a cable modem (overhead 18)
  setup-link apply <down> <up> ethernet  -- hotel/tether (overhead 34)
  setup-link off                         -- fast links >100 Mbps
  setup-link test                        -- speed test + suggestion
  setup-link timezone [zone]             -- IANA zone -> POSIX with DST rules

  Current (home, 100/100 plan, ethernet WAN into a DOCSIS cable gateway):
    setup-link off
    The line rarely saturates, and CAKE's 8 Mbps tax shows on every big
    download while its latency win only shows when the line is full.
    Re-shape with:
    setup-link apply 100 100 docsis  -- CAKE 92/92 Mbit, overhead 18, MTU 1500
    Use the plan rate, not one speedtest: upload varies with the server.
    Not 'dsl': DOCSIS has no ATM cells.
  Fast links >100 Mbps get 'setup-link off' (no SQM, HW offload on, MTU 1500).
  The 'dsl' flag sets: ATM linklayer, overhead 40, ack-filter-aggressive, rtt 50ms
  The 'ethernet' flag sets: ethernet linklayer, overhead 34, rtt 50ms
  Both use: layer_cake.qos, diffserv4, nat, split-gso

MTU: managed by setup-link (1450 for dsl, 1500 otherwise).
  1450 is ATM cell alignment (31 cells, zero padding waste); fw3 clamps
  TCP MSS via "clamp to PMTU".

ROUTER-WIDE (keep everywhere)
---------------------------------------------------------

1. REPEATER auto=2 (WAN_ONLY mode)
   uci set repeater.@main[0].auto='2' && uci commit repeater
   When ethernet WAN is online, the repeater daemon idles (no scanning).
   When ethernet disconnects, scanning resumes for hotel WiFi.
   Prevents 100-130ms WiFi latency spikes every 5-10s.
   Values: 0=never auto-switch, 1=always scan (default), 2=WAN-only
   disabled is no longer managed by the deploy: the web UI off-toggle sets
   disabled=1, which stops the gl-repeater daemon and removes its ubus API,
   but setup-link wifi clears it again when joining Wi-Fi.
   auto=2 already makes "off while wired" automatic; never hard-disable.
   WARNING: 4.9.x's /etc/uci-defaults/gl-repeater explicitly forces auto=2
   back to 1 on first boot. Re-run mise run apply after any firmware upgrade.
   Watch logread for repeater behavior after re-applying.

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
   ECN GOTCHA: fw3 writes /proc/sys/net/ipv4/tcp_ecn from
   firewall.@defaults[0].tcp_ecn (default 0) on every firewall reload, which
   runs after sysctl at boot and again on each ifup. The sysctl line alone
   does not hold at runtime. The deploy sets the firewall option to 2 and
   compares live sysctl values, not just the file.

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
   back to dnsmasq's default 150 after every boot. The forwarder behind
   dnsmasq on 4.11 is AdGuard dnsproxy started WITHOUT --cache.
   The deploy skips the key on v2 rather than fight the firmware; if the
   150-entry cache ever shows up as latency, the S99 setup-link boot hook
   runs after gl_dns (S95) and could reinstate it.
   NextDNS via GL.iNet encrypted DNS, override all clients + override VPN DNS.
   NextDNS ID comes from private/secrets.toml on the laptop (private/ is
   never committed) and the deploy writes it.

   Backend stack changed in 4.9.x:
     4.8.x: gl-dns package + Stubby (DoT only).
            keys: mode=secure / proto=DoT / dot_provider=1 (NextDNS)
     4.9.x: gl-dns-v2 package + dnscrypt-proxy2 (DoT/DoH/DoQ/DNSCrypt).
            keys: mode=secure / proto=dot / provider=nextdns
   The deploy detects the live package and writes the right schema.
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
   which wins on PATH. The deploy checks CLI == daemon version and symlinks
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

LINE-LOG (dropout evidence for the ISP)
---------------------------------------------------------
Source in the repo is src/line-log/, bundled by amalg into build/line-log;
mise run apply and the deploy-line-log mise task copy that bundle to
/usr/bin/line-log. Events are JSON lines(cjson) at
/etc/line-log/events.jsonl on flash, kept across sysupgrade, one object per
line with a "t" ISO8601 time and a "kind"; the shape per kind is in
docs/events.schema.json. The old /etc/line-log/events.log is no longer
appended to and stays as a frozen text archive; the outages projection reads
both files. Sources:
  wan ifup/ifdown    /etc/hotplug.d/iface/90-line-log
  modem-log/-boot    cron */5: 'line-log modem' logs in to the modem, copies
                     new event log entries (modem UTC time kept verbatim) and
                     notes a changed boot time and firmware version (ISP-pushed;
                     modem-firmware events). The modem wipes its log on reboot,
                     so polling is the only way to keep what led up to one.
                     Modem: ROUTER mode
                     (double NAT, on purpose). Its DOCSIS log is hidden in
                     bridge mode and with MAC passthrough (the user login sees
                     System/WAN only; Remote Log syslog also stops in bridge
                     mode). Bridge-mode support (192.168.100.1) is dropped:
                     login happens only when /etc/line-log/modem.mac exists
                     and the WAN gateway's MAC (ip neigh show <gw> dev eth0,
                     the lladdr field) equals it, case-insensitively. A
                     different MAC does nothing; a neighbour entry with no
                     lladdr logs modem-unreachable/reachable with no login
                     sent, and the probe then still labels the gateway modem.
  internet-*         cron every minute: 'line-log probe' pings 1.1.1.1/8.8.8.8/
                     9.9.9.9 via eth0 while link and lease are up. After 3 misses
                     it logs whether the gateway and modem answer, runs
                     'ifup wan' once, and logs whether that brought it back
                     (yes = ISP wanted a fresh lease; no = modem/plant).
  loss               same probe, first ~42 s of each minute: 22 pings every
                     2 s to the ISP gateway (first hop past the modem),
                     1.1.1.1 and 8.8.8.8 in parallel; an event only when any
                     are lost, with per-host lost/sent counts and a role
                     (modem, isp-gw or far). Catches on-and-off loss the 3-miss rule
                     can't. Lost at the gateway too = cable segment. In
                     router mode the WAN gateway is the modem (role "modem");
                     the ISP gateway is then hop 2 by traceroute, cached 1 h.
  note               hand-added context (deliberate reboots, reconstructions)
  modem-remotelog    the poll re-pointed the modem's remote log at us
Modem syslog: the modem wipes its own log on restart and records no reason.
So the 5-min poll keeps the modem's remote log (/api/v1/remotelog) on, sent
to our WAN address on UDP 514, and modem-syslog (procd service, runs under
/usr/bin/eco) writes what arrives to /etc/line-log/modem-syslog.log,
rotated to .1 at 256 KiB.
Firewall rule Allow-Modem-Syslog admits 192.168.0.1 only. The modem's config
library logs ~280 B/s of lock/lookup chatter (UTOPIA); that is dropped, so
the file stays empty while the modem is quiet. After a crash, read its tail.
Alerts: cron every minute, 'line-log heartbeat' pings the healthchecks.io
check (60 s period + 60 s grace, email). No ping for ~2 min = an email while
the line is still down. Each ping's body is the events.jsonl events added since
the last ping that got through, rendered as human-readable text lines, so
the first ping after an outage carries what happened; the
check's page on healthchecks.io shows it. The ping URL is a secret:
The deploy writes hc_url from private/secrets.toml to /etc/line-log/hc.url
(0600; private/ is never committed). The delivered
offset is /etc/line-log/hc.offset (a byte offset into events.jsonl; it
resets to 0 when past the end of the file).
Read it: 'mise run outages [YYYY-MM-DD]' prints both logs as text lines,
without routine modem chatter and without loss where fewer than 3 targets
dropped a ping and none dropped 4. Read the incidents off it:
- wan ifdown/ifup a few seconds apart, no modem-boot: the modem's LAN port
  flapped (one about 18 min after a modem boot is routine).
- modem-unreachable, wan down, then modem-reachable and modem-boot: the
  modem crashed and rebooted.
- far hosts losing pings while the modem and ISP gateway answer: the ISP's
  core; a trace line shows the last hop that answered. Blips at 03:00 are
  ISP maintenance.
- isp-gw and far hosts losing pings together, or T3/T4 time-outs and lost
  sync in modem-log: the cable line.
- only the ISP gateway losing pings: the CMTS deprioritising ping, harmless.
- wan ifdown/ifup right after internet-action: the probe's own recovery.
Login: the deploy writes modem_user/modem_pass from private/parents.toml to
/etc/line-log/modem.user and modem.pass (0600), and modem_mac to
/etc/line-log/modem.mac (0600); private/ is never committed. line-log logs in
only when the gateway's MAC matches modem.mac. An account the modem reports
with salt "none" logs in with the password as typed.
One rejected login (not a timeout) creates /etc/line-log/login-failed and
polling stops (the modem counts failures toward a lockout); mise run check
then fails on it. Fix the login in private/parents.toml and apply, or remove
the file when the login is right.
Hashing: PBKDF2 via GL's lua-eco (eco.hash.hmac/sha256) under lua5.4;
openssl 1.1.1q has no 'kdf'. 'line-log selftest' runs the RFC 7914 vector
and the deploy flags a firmware that drops eco.

FIRMWARE UPGRADE CHECKLIST
---------------------------------------------------------
Easiest: run mise run check, then mise run apply, from the laptop. The
deploy is idempotent and version-aware.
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
 10. uci get sqm.@queue[0].interface   (eth1; the deploy reorders if not)

WORKING ON THIS REPO
---------------------------------------------------------
Tools are pinned in mise.toml; tasks live in mise/tasks/ (mise tasks lists
them). The pre-commit hook needs a per-clone opt-in:
  git config --local hooks.lefthook true
