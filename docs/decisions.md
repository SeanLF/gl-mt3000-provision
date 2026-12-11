# Decisions

Append-only. A change adds a new entry that names the entry it supersedes.

## 2026-06-10: Provision from a single idempotent desired state

provision.sh is the source of truth for router-wide config and is safe to re-run after a flash or a drift, while setup-link holds the per-location choices. Re-running it compares current and desired values and repairs only what differs.

## 2026-06-10: Keep the repeater daemon enabled and in WAN-only mode

Repeater auto=2 idles the daemon while ethernet WAN is up and resumes scanning when it drops, preventing 100-130 ms WiFi latency spikes every 5-10 s. disabled must stay 0 because the web UI off-toggle sets disabled=1, which stops the gl-repeater daemon entirely, removes its ubus API, and silently breaks WiFi joining (found 2026-06-10). Flipping the UCI key back is not enough, the service must actually run, and auto=2 already makes off-while-wired automatic so hard-disabling it is never useful.

## 2026-06-10: Scan for WiFi through the repeater survey

Nearby networks are listed from the repeater daemon survey, strongest first and one line per SSID and band. Auth is shown for information only because repeater connect auto-detects encryption and only SSID and key are needed to join. A disabled radio cannot scan, so its band silently vanishes from the list and the user is told to enable it.

## 2026-06-10: Tune WiFi .dat keys, omit BssidNum, and reload the driver

AMSDU_NUM, TWT, airtime fairness and BSS colour are tuned in both .dat files, but BssidNum is omitted because mtk-wifi-configurator overwrites it from the UCI interface count. The driver reads the .dat only at (re)load, so an edit without a wifi reload is inert until the next reboot, and the reload drops WiFi for a few seconds. Sed on an absent key would be a silent no-op, so an absent key is appended instead.

## 2026-06-10: Track wwan and tethering in kmwan, disable phantom modem interfaces

wwan and tethering stay tracked because the repeater decides when to bring them up and kmwan decides how to route once they exist, and disabling them in kmwan would break the default-route handoff when ethernet drops. The modem_1_1_2 interfaces are disabled because the MT3000 has no cellular slot and they are phantom interfaces inherited from the shared GL.iNet SDK config. Global sensitivity=10000 drops the rest of the health-check ping rate from 1 s to 10 s, and wan6, wwan6 and tethering6 stay at their firmware default of disabled.

## 2026-06-10: Warn before trusting an untested firmware major

Only tested firmware versions are treated as known-good. Adding a new major version without re-validating the UCI schema risks silent no-ops on renamed packages.

## 2026-06-10: Shape below 100 Mbps, run unshaped above it

Links under 50 Mbps get CAKE at 85% and links at 50-100 Mbps get CAKE at 92%, while links above 100 Mbps run unshaped with hardware offload. This entry is superseded by the 2026-09-10 entry on shaping by latency under load.

## 2026-07-07: Get timezone POSIX rules from LuCI tzdata

LuCI ships the canonical IANA to POSIX timezone map, and using it gives real DST rules (for example America/Toronto to EST5EDT,M3.2.0,M11.1.0) instead of a bare offset that would not follow daylight saving. The tzdata.lua lines look like `{ 'America/Toronto', 'EST5EDT,M3.2.0,M11.1.0' },`, and the zone is detected from the same WAN-IP geolocation basis as the country.

## 2026-09-10: Measure latency under load with one instrument

Idle and loaded latency use the same instrument, fping on 4.11+ or busybox ping before it, to the latency target. gl_speedtest's own ping lines go to Cloudflare's edge, so mixing the two would fake the threshold. Ping is sampled in 2 s windows for the whole transfer, the worst window wins, sampling starts a second in so the transfer is already saturating, and a 2000 ms timeout lets the slow, bloated replies count instead of being dropped as lost.

## 2026-09-10: Use 10-second average rates, capped per phase

Speed-test rates are the 10 s averages, not the peak, because the average is the shaped rate. Per-phase byte caps and a 10 s max_time bound slow links by time and fast links by bytes, because tethered phones pay per byte and one arrive should transfer at most about 150 MB.

## 2026-09-10: Shape above 100 Mbps only when the link bloats, or latency is unmeasured

This supersedes the 2026-06-10 entry that ran every link above 100 Mbps unshaped. Below 100 Mbps CAKE always pays for itself, above it the question is whether the link bloats, so ping under load is measured and shaping happens only if measured bloat exceeds 10 ms. Unmeasured latency on a fast link shapes rather than gambles, because the tax is about 8% throughput and the alternative is a bloated link persisted at every boot. Above CAKE_MAX_KBPS the MT3000 CPU is the bottleneck, so the link runs unshaped, and that ceiling is an estimate, not measured. On the DOCSIS line this decision was measured on, unshaped latency rose by a moderate +25-47 ms and the old rule chose wrong, while a clean fibre line still goes unshaped.

## 2026-09-10: Prefer gl_speedtest and fall back to Ookla

Firmware 4.11+ ships gl_speedtest against Cloudflare's nearest PoP with no server roulette, so it is preferred, with the hand-copied Ookla CLI as fallback when gl_speedtest is absent or gives nothing usable. Its arguments are bytes, interval, max_time, connect_timeout and concurrency. The output was captured from 4.11.0 beta1 on 2026-09-10, where the average line read 100.51 Mbps and the following peak line read 105.16 Mbps, and the average is the shaped rate. One phase is retried once because a dropped connection to the edge would otherwise cost the whole arrive, and Ookla runs both directions inside one process so the worst 2 s window stands for both.

## 2026-09-10: Reject implausible speed-test rates instead of persisting them

A parsed rate below 1 Mbps is a stalled transfer, such as a captive portal or a dying LTE link, not a link. An unparseable or stalled result must fail loudly because it would otherwise be applied as an SQM rate and persisted for replay at every boot.

## 2026-09-10: Use DOCSIS overhead 18 on cable links

DOCSIS frames carry 18 bytes of overhead per packet, which is CAKE's own docsis keyword. The generic 34 is safe but wastes about 1% on cable.

## 2026-09-10: Keep the stock eth1 SQM stanza in slot 0

GL's first-boot SQM script acts on sqm.@queue[0] without checking what it is, rewriting it on 4.9.0 and deleting it on 4.11.0, so the stock disabled eth1 stanza stays in slot 0 and setup-link's eth0 queue is never the one it touches. The hazard is setup-link's own queue sitting in slot 0, and anything else there, the named eth1 stanza or the anonymous one 4.11 recreates, is fine.

## 2026-09-10: Create the sqm.eth0 section before setting it

GL's first-boot scripts can delete the section, and setting options on a missing section is an error that would abort the boot replay, so apply creates the section when it is absent. On a fresh router, or one where a GL first-boot script deleted it, there is likewise nothing to disable in the off path.

## 2026-09-10: Remember the last link type for arrive

The link type from the last apply is kept so re-runs at the same place keep it and an interactive arrive can offer it as the default. Without a tty arrive assumes ethernet rather than carry an ADSL profile to a hotel, because a link type belongs to a place.

## 2026-09-10: Set tcp_ecn in firewall defaults and compare live sysctl values

fw3 writes /proc/sys/net/ipv4/tcp_ecn from firewall.@defaults[0].tcp_ecn (default 0) on every firewall reload, at boot and on each ifup, after /etc/sysctl.d has run, so the tcp_ecn line in the sysctl file alone never held (found 2026-09-10). The value 2 requests ECN when the peer asks for it and pairs with CAKE. The file being right is not the same as the kernel agreeing, because something later in boot can rewrite a key, so live values are compared, and only the keys setup-link leaves alone are checked in provision.sh because setup-link retunes tcp_rmem, tcp_wmem and tcp_limit_output_bytes per link tier.

## 2026-09-10: Handle DNS by live package and skip cachesize on gl-dns-v2

DNS is handled separately because the schema changed between firmware 4.8.x (gl-dns with mode/proto=DoT/dot_provider=1/nextdns_id) and 4.9.x (gl-dns-v2 with mode/proto=dot/provider=nextdns/nextdns_id). The 4.9 migration auto-translates the old config on first boot and deletes /etc/config/gl-dns, but provision.sh still writes the new schema directly on 4.9+ so a clean reflash also works. The dnsmasq cache only matters on the 4.8 stack, because from 4.9 the forwarder behind dnsmasq keeps its own cache and the firmware strips the dnsmasq cachesize key on every boot (seen on 4.11.0, where it survives service restarts but not boot), so provision.sh does not fight it.

## 2026-09-10: Make --check exit nonzero on any drift

Every drift goes through fix() so --check can exit non-zero when anything needs fixing, because a dry run that always exits 0 is not an instrument. A fix the script cannot or did not repair stays unresolved, and apply mode exits 1 if any remain. Remote mutations report a non-zero exit and count it, never a silent abort, and remote command substitutions are guarded because a missing remote file aborted a run during the 2026-09-10 flash.

## 2026-09-10: Nag about firmware only when stable is actually newer

The newest RELEASE entry from the same API the download centre uses comes first, and a nag is shown only when stable is actually newer, because a beta ahead of stable is fine. A beta shares its number with the stable that follows it (4.11.0 beta1 versus 4.11.0 release3), so /etc/version.type decides the tie.

## 2026-09-10: Re-run provision.sh after a firmware upgrade

First boot resets router-wide settings, including forcing repeater auto=2 back to 1 in 4.9.0 and 4.11.0, so the daemon keeping its kmwan-status hooks in the static diff still needs provision.sh re-applied and logread watched afterwards.

## 2026-09-10: Keep the sysupgrade keep list in provision.sh

Sysupgrade keeps /etc/config and a fixed list, and everything else on the overlay is gone after a flash, so /etc/sysupgrade.conf is itself on the keep list and any path in it rides along in the config backup. This was verified on the 4.8.1 to 4.11.0 flash, where setup-link, its boot state and the Ookla binary all vanished. The file is made to end in a newline before appending, or the first path glues onto the last line.

## 2026-09-10: Keep router extras short and reinstall them after a flash

The Ookla CLI was copied by hand with no package, luci-base provides the tzdata.lua that gives setup-link timezone its IANA to POSIX map, and sqm-scripts with kmod-sched-cake were user-installed on 4.8.x but ship in the image from 4.9.0. The opkg list is kept short, with tcpdump and mtr as the two tools that earned their place debugging hotel links, and a flash drops them so re-provisioning puts them back.

## 2026-09-10: Match the Tailscale CLI to the daemon and set flags in the web UI

GL's in-UI updater writes a new daemon to /usr/sbin/tailscaled and its CLI to /usr/bin/tailscale but leaves any older /usr/sbin/tailscale in place, which shadows the new CLI on PATH and is the binary /usr/bin/gl_tailscale calls. gl_tailscale also runs tailscale up --reset on every reload, so flags passed by hand such as an exit node or routes never survive and are set in the web UI instead.

## 2026-09-10: Leave cake-autorate and the network-quality probe disabled

The cake-autorate trial on 2026-09-10 matched static CAKE on latency with more throughput and ramped to its 100 Mbit ceiling, but it was left disabled with its section in place because its bounds are static numbers too and would fight setup-link's tiers on a hotel link. Its ul_if must be the device eth0 and dl_if the sqm ifb, because with ul_if=wan it waits forever for a nonexistent ifb. Firmware 4.11.0 also adds a disabled network-quality probe, and both overlap setup-link, so both stay off.

## 2026-10-01: Keep timestamped line-dropout evidence on flash

Since 2026-10-01, line-log keeps timestamped evidence of line dropouts on flash, because the modem's own log drops entries across its reboots and polling copies them out while they exist. Times are router local, and modem entries also carry the modem's UTC timestamp verbatim. A changed boot time is noted to the minute, so uptime jitter between polls stays inside the tolerance, and the first failure of a modem-unreachable streak is logged only, because the streak itself is the evidence.

## 2026-10-01: Run the home link unshaped with setup-link off

At home on the 100/100 DOCSIS plan, setup-link off has been the state since 2026-10-01 because the line rarely saturates (average about 1 Mbps over 11 h), so CAKE's 8 Mbps tax shows on every big download while its latency win only shows when the line is full. Re-shaping uses the plan rate with apply 100 100 docsis, not one speedtest, because a measurement of 99/85 on 2026-09-10 still left upload varying with the server, and not dsl because DOCSIS has no ATM cells.

## 2026-10-07: Treat only an answered login as a rejected modem password

A modem going down mid-login returns nothing, so only an answer counts as a rejected password, after 2026-10-07 stopped polling for 18 days when a timeout was read as a rejection. A wrong password increments the modem's lockout counter, so after one failure polling stops until provision.sh rewrites the password and clears the login-failed marker.

## 2026-10-25: Disable the GL scheduled reboot

The UI's scheduled reboot was on at 03:00 daily (found 2026-10-25), and each reboot cost 6-10 minutes of WAN while the ISP DHCP lease came back, so gl_timer reboot is disabled.

## 2026-10-26: Log modem firmware changes

On 2026-10-26 the modem firmware was found to have gone from 19.3A54-58 to an older 19.3A42-94 with no record of when. The ISP pushes modem firmware, not the router owner, so a changed firmware version is logged when the modem is polled.

## 2026-10-26: Probe for internet-down with link and lease up, then renew once

On 2026-10-26 the modem re-registered in 80 s but nothing flowed for 20 minutes while eth0 stayed up with a valid lease, so hotplug logged nothing. The probe catches that case, records whether the gateway and modem still answer, and tries one lease renewal, because coming back after it means the ISP side wanted a fresh DHCP and still being down points at the modem or plant. It acts after three failed minutes, link or lease down is left to the WAN events hotplug already logs, and once an outage is logged its lines say enough without adding one a minute.

## 2026-10-30: Raise the logread buffer to 1024

logread is a RAM ring buffer of 64 KiB by default, so system log_size is raised to 1024. A TP-Link AP on the LAN renews DHCP every 34 s (a firmware bug that ignores lease time), which rolled the buffer over in about 1-2 hours and lost outage evidence (found 2026-10-30). Restarting logd empties the ring buffer, which is the cost of committing that package.

## 2026-10-30: Sample loss every two seconds for most of each minute

On 2026-10-30 a Mac lost internet on and off for 5 minutes and nothing noticed, because one ping per target per minute rarely misses three minutes running. The probe therefore pings the ISP gateway and two internet hosts every 2 s for most of the minute and logs any loss, with a baseline that day of 0 lost out of 360, so a loss line is never noise. Loss at the gateway too means the cable segment, and loss only further out means deeper in.

## 2026-10-30: Validate apply rates before writing any SQM state

Rates are validated before anything is written because awk reads a non-numeric rate as 0, which would persist a 0 kbps shaper for every boot.

## 2026-10-30: Gate line-log deployment on its lua-eco selftest

lua-eco is GL's library, not a project dependency, and a firmware that drops it breaks modem login, so provisioning runs the line-log selftest. The selftest runs the RFC 7914 section 11 PBKDF2 vector, truncated to the 16 bytes the modem uses, hashed through eco.hash.hmac and eco.hash.sha256.

## 2026-10-30: Run the probe under flock in cron

A probe that acts runs about 90 s, longer than the one-minute cron interval, so cron runs it under flock.

## 2026-11-01: Heartbeat as a dead-man's switch

A heartbeat pings healthchecks.io every minute over the WAN, so a dropout sends an email about 2 minutes in, while the modem can still be looked at. Each ping carries the events.log lines added since the last ping that got through, so the first ping after an outage says what happened, and the offset only advances on a delivered ping. The body is capped at 20000 bytes because healthchecks.io keeps up to 100 kB of a ping body, the offset resets if the log was cleared or replaced, and cron runs the heartbeat under flock because a ping that retries through an outage can outlast the minute.

## 2026-11-14: Read the modem log in router mode

Since 2026-11-14 the modem runs in router mode (double NAT, on purpose), where before it ran in bridge mode. In bridge mode the modem answers at 192.168.100.1 and in router mode it is the WAN gateway at 192.168.0.1, set at dispatch from the live route. This modem only serves its DOCSIS log in router mode, because in bridge mode or with MAC passthrough its user login sees System and WAN only and its remote log also stops, so the plan is to go back to bridge mode once the line is fixed. Salt none means an unsalted account whose web UI sends the password as typed, and provisioning treats an empty MODEM_PASS as a value rather than as unset. In router mode the WAN gateway is the modem, so loss sampling adds the ISP's own gateway, which is hop 2 past the modem.

## 2026-11-14: Take the cron flock for manual probe runs

Running line-log probe by hand without the cron's flock raced cron for the same temp files and logged fake 22/22 loss (seen 2026-11-14), so manual probe runs take the same lock.

## 2026-11-19: Send modem log messages to modem-syslog as they happen

The modem forgets its log on restart, so it is pointed at modem-syslog on the router to send each message as it happens, after a crash on 2026-11-19 left no trace in the modem's own log. The setting is re-applied whenever it drifts because a reset or replaced modem starts with it off, it is router-mode only because our WAN address comes from the modem's DHCP and in bridge mode the modem cannot reach our public address, and the firewall admits only the modem at 192.168.0.1 on UDP 514 because the wan zone rejects input by default. Level 255 (critical to inform) with module 3 (system and event) is used because module 4, firewall, would log every dropped probe from the internet. modem-syslog runs under eco rather than lua5.4 because eco.socket needs its loop, and its file rotates once to .1 at 256 KiB, at most about 512 KiB of flash.

## 2026-11-19: Drop the modem config library's chatter in modem-syslog

The modem's config library logs every lock and lookup, about 280 B/s idle on 2026-11-19, which would roll the modem-syslog file every about 15 minutes, so that chatter is dropped and the file stays empty while the modem is quiet.

## 2026-11-22: Install a matching Tailscale CLI and daemon after the 4.11.1 flash

After the 2026-11-22 flash the ROM's Tailscale 1.92.5 replaced the overlay copy and the admin console update failed to find the tailscale binary, because the remote updater only looks for /usr/bin/tailscale next to /usr/sbin/tailscaled and the ROM ships one combined binary. A matching checked CLI and daemon pair was installed by hand instead of symlinking /usr/bin/tailscale to the daemon, because the updater resolves its own path through such a link and could overwrite the daemon.

## 2026-12-11: Cache the ISP gateway discovered at hop 2 for an hour

Router mode hides the ISP gateway behind the modem's NAT, where it is hop 2. It is cached for an hour as an epoch and IP pair, and a failed lookup mid-outage keeps the old one, so loss sampling still covers the gateway while it matters.

## 2026-12-11: Restrict modem dispatch and plaintext login

A private gateway is the modem routing for the router and a public one is the ISP's, and the modem address is taken from the live WAN route only when that gateway is 192.168.0.1. A plaintext login is only sent when the password is blank, because the modem offers plaintext login for a non-blank password under salt none and it is refused rather than sent.

## 2026-12-11: Traceroute when far hosts die but the ISP gateway answers

On Nov 5, Nov 25, Dec 5 and Dec 10, 1.1.1.1 and 8.8.8.8 went dark for about 2 minutes while the modem and the ISP gateway kept answering. The break was inside the ISP's core (hops 3-6 on 2026-11-26), and too short for the probe's 3-minute internet-down. So in any minute where every far host lost at least half its pings and the gateways at most a quarter, the probe logs one traceroute per far host, naming the last hop that still answers.

## 2026-12-11: Bundle line-log from Lua modules under src/line-log

line-log was one file that could only be exercised against a router, so its behaviour is now pinned first by characterization tests through command shims on the Mac and then split into modules under src/line-log (main dispatch, ll/sys as the only operating-system boundary, events, modem, net, loss, trace, probe and heartbeat). The probe's outage decision is a pure step over a persisted up/suspect/down state and the modem login flags follow the same pattern, because those state transitions are where this script can quietly change meaning, while the state and flag files keep their names and text formats so a deploy mid-outage keeps working. amalg bundles the modules into the single build/line-log file the router runs under lua5.4 (lua-cjson and GL's lua-eco stay router-provided libraries, with test-only stubs on the Mac), which keeps deployment as one executable copy while letting busted specs cover the pure decisions and the bats suite cover the whole script through shims. This supersedes no earlier entry: every recorded line-log behaviour above is meant to be unchanged.

## 2026-12-11: Write line-log events as JSON lines, gate modem polling on the modem MAC, and project incidents

line-log now appends one cjson object per line to /etc/line-log/events.jsonl (always with the same ISO8601 "t" and a "kind"), described branch-by-branch in docs/events.schema.json, which supersedes the free-text events.log format; events.log is no longer appended to and stays on the router as a frozen archive that the projection still parses. Free text could forge a log line because a newline in modem-supplied text landed verbatim, so closing that review finding is why the format changed rather than adding escaping checks at each writer, and the heartbeat now seeks events.jsonl from its saved offset and renders each new event as one human-readable line into the capped ping body. Modem polling and the probe's modem fields also needed closing: trying a login on any network whose gateway happens to be 192.168.0.1 sends modem credentials to a stranger's router, so a known modem is now only the WAN gateway when /etc/line-log/modem.mac exists and the gateway MAC from ip neigh matches it, and bridge-mode support at 192.168.100.1 is dropped outright (this modem only serves its DOCSIS log in router mode anyway). Finally 'line-log outages' / 'mise run outages' projects the raw events into classified incidents (modem-crash, lease-stuck, modem-lan-flap, isp-core, line, plus a daily count of unmatched loss), because the text filter could only drop routine chatter and left a human to re-derive "what kind of outage was that" from loss counts every time. The modem login requires the gateway's MAC to match modem.mac exactly; labelling the gateway's pings as the modem also accepts a neighbour entry with no MAC, because a crashed modem's entry goes FAILED exactly when its loss is the evidence, and pings carry no credentials.

## 2026-12-11: Replace provision.sh with a pyinfra deploy and per-site data in private/

provision.sh is deleted and its place is taken by the pyinfra deploy under deploy/ (mise run check is the dry run and exits non-zero when anything would change, mise run apply applies), with the router-side scripts moved to router/. The deploy keeps every provision.sh behaviour (connectivity and firmware checks, SSH key, UCI settings with per-package commit and reloads, repeater daemon, Wi-Fi .dat tuning, sysctl file and live values, DNS by live package, setup-link and its boot service, line-log with its hotplug hook, cron lines, modem login files, modem-syslog service and firewall rule, heartbeat URL, README sync, router extras and the sqm slot-0 shield, the sysupgrade keep list, and Tailscale), except the dropped behaviours named next. Per-site secrets now live in the main checkout's gitignored private/ (parents.toml: modem_user, modem_pass, modem_mac; secrets.toml: hc_url, nextdns_id), are loaded only by the deploy, and a missing file or key leaves that part unmanaged with one warning instead of failing. Dropped: repeater.@main[0].disabled is no longer managed (setup-link wifi clears it when joining Wi-Fi; auto=2 stays managed); the interactive NextDNS prompt (nextdns_id comes from secrets.toml); the MODEM_USER, MODEM_PASS and HC_URL environment variables (the private/ files instead); and provision.sh itself. New: the deploy writes modem_mac to /etc/line-log/modem.mac (0600) next to modem.user and modem.pass, for line-log to poll the modem only when the gateway MAC matches. This supersedes the 2026-06-10 entry on provision.sh as the source of truth, the disabled=0 part of the 2026-06-10 repeater entry, the NextDNS prompting in the 2026-09-10 DNS entry, and the MODEM_USER/MODEM_PASS and HC_URL wording in the 2026-11-14 modem entry and the 2026-11-01 heartbeat entry.

## 2026-12-11: Check line-log incident rules against the real outages

Checked against the real log on 2026-12-11, a wan ifdown/ifup pair within 60 s after an internet-action is the probe's own recovery action, never a modem-lan-flap: it is consumed, and the isp-core or lease-stuck incident it follows extends to the ifup with the evidence "recovery action '<action>'" (a gateway-answering internet-down with no classified incident just consumes the pair). Loss events below the old filter's bar, fewer than three targets losing a ping and none losing four or more, are not counted at all, and the daily noise line counts only unmatched loss events at or above that bar. The modem-crash boot pass searches for wan ifdowns over [boot_epoch-120, boot_epoch+60], starts at the earliest one, consumes every ifdown in the window, and a modem-lost-all-pings loss event in the 120 s before that start becomes the start with its evidence attached, so it cannot become a stray line incident or a second crash. The since date applies to an event's effective epoch after the modem_time choice, and modem_time is trusted only when it is after 2020-01-01, at most 300 s after t, and not before the most recent modem-boot's boot_epoch preceding t, so a clock restarted at a build date is caught. A lease-stuck back event carrying both after_s and action is accepted without a matching internet-action line, because events.append is best effort, and an internet-action within 30 s of back-after_s is consumed when present. A minute where the modem, the isp-gw and every far host each lost at least 2 pings is a line incident (the CMTS-side pattern). This supersedes the noise count and the lease-stuck action pairing in the 2026-12-11 projection entry above.

## 2026-12-11: The loss minute after a wan bounce belongs to the bounce

A loss event within 60 s after a modem-lan-flap's ifup, a modem-crash's end, or an isp-core/lease-stuck recovery ifup is consumed by that incident and attached to its evidence, never its own line incident or daily noise, because the per-minute loss sample covers the down seconds and is logged after the bounce. The incident's end does not move to the loss timestamp, which is when the sample was logged rather than when the loss stopped.

## 2026-12-11: Losses during and just after an incident belong to it

Loss samples are also logged during an incident and for a while after it ends while the line resyncs (a stray line 73 s after a modem-crash's end), so every incident (modem-lan-flap, modem-crash, isp-core recovery, lease-stuck) consumes loss events from its start_e through end_e+90 s and attaches them as evidence, replacing the after-the-end-only 60 s window above. The modem-boot pass now runs before the recovery-pair pass, so a crash's own wan bounce is consumed by the crash and never taken as a probe recovery pair.

## 2026-12-11: Read outages by eye; delete the incident classifier

The Mac-side classifier (ll/incidents.lua and ll/legacy.lua, about 750 lines plus 800 of specs) grew through review rounds to settle synthetic edge cases, for a home line with a handful of incidents a month. It supersedes the projection entry above. mise run outages goes back to fetching both logs and dropping chatter and single-ping loss; the new events.jsonl is rendered through line-log show, which uses the heartbeat's formatter and prints the same text format as the frozen events.log, so one awk filter covers both. The reading rules live in README-config.txt, and Claude or Sean reads the result. Alerting stays with the heartbeat.
