#!/bin/bash

set -euo pipefail

ROUTER="${ROUTER:-root@192.168.8.1}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CHECK_ONLY=false

if [ "${1:-}" = "--check" ]; then
    CHECK_ONLY=true
    echo "=== DRY RUN (check only) ==="
    echo ""
fi

ssh_cmd() {
    ssh "$ROUTER" "$1" 2>/dev/null
}

FIXES=0
UNRESOLVED=0
fix() {
    echo "  FIX $*"
    FIXES=$((FIXES + 1))
}
unresolved() {
    echo "  $*" >&2
    UNRESOLVED=$((UNRESOLVED + 1))
}
ssh_do() {
    ssh_cmd "$1" || unresolved "ERROR: remote command failed: $1"
}

UCI_SETTINGS="
repeater.@main[0].auto=2
repeater.@main[0].disabled=0
mtkhnat.global.enable=0
kmwan.modem_1_1_2.disabled=1
kmwan.modem_1_1_2_6.disabled=1
kmwan.global.sensitivity=10000
firewall.@defaults[0].tcp_ecn=2
gl_timer.reboot.enable=0
system.@system[0].log_size=1024
firewall.modem_syslog=rule
firewall.modem_syslog.name=Allow-Modem-Syslog
firewall.modem_syslog.src=wan
firewall.modem_syslog.src_ip=192.168.0.1
firewall.modem_syslog.proto=udp
firewall.modem_syslog.dest_port=514
firewall.modem_syslog.target=ACCEPT
"

DAT_SETTINGS="
AMSDU_NUM=8
TWTSupport=0
VOW_Airtime_Fairness_En=0
BSSColorValue=1
"

echo "=== Checking connectivity ==="
if ! grep -q ok <<<"$(ssh_cmd "echo ok")"; then
    echo "Cannot SSH to $ROUTER."
    echo ""
    echo "First-time setup? Enable SSH in GL.iNet web UI (System > Security),"
    echo "then install your SSH key:"
    echo "  ssh-copy-id $ROUTER"
    echo ""
    echo "Then re-run this script."
    exit 1
fi
echo "  Connected to $(ssh_cmd 'cat /proc/sys/kernel/hostname')"
echo ""

echo "=== Firmware Version ==="
GLVERSION=$(ssh_cmd "cat /etc/glversion 2>/dev/null" | tr -d '\r\n') || true
case "$GLVERSION" in
    4.7.* | 4.8.* | 4.9.* | 4.11.*) echo "  OK  glversion $GLVERSION (tested)" ;;
    "") echo "  WARN /etc/glversion missing; proceeding anyway" ;;
    *) echo "  WARN glversion $GLVERSION not in tested set (4.7/4.8/4.9/4.11). UCI schema may have shifted; review provision output before commit." ;;
esac
latest_fw=$(curl -s --max-time 5 'https://firmware-api.gl-inet.com/cloud-api/model/info?model=mt3000' 2>/dev/null |
    grep -o '"version":"[^"]*","stage":"RELEASE"' | head -1 | cut -d'"' -f4 || true)
GLTYPE=$(ssh_cmd "cat /etc/version.type 2>/dev/null" | tr -d '\r\n') || true
if [ -n "$latest_fw" ] && [ -n "$GLVERSION" ] &&
    [ "$(printf '%s\n%s\n' "$GLVERSION" "$latest_fw" | sort -V | tail -1)" = "$latest_fw" ] &&
    { [ "$latest_fw" != "$GLVERSION" ] || { [ -n "$GLTYPE" ] && [ "${GLTYPE#release}" = "$GLTYPE" ]; }; }; then
    echo "  INFO stable firmware $latest_fw available (running $GLVERSION ${GLTYPE:-?}); see README-config.txt upgrade checklist"
fi
echo ""

echo "=== SSH Key ==="
PUBKEY_FILE="$HOME/.ssh/id_ed25519.pub"
if [ -f "$PUBKEY_FILE" ]; then
    pubkey=$(cat "$PUBKEY_FILE")
    if ssh_cmd "grep -qF '$(echo "$pubkey" | awk '{print $2}')' /etc/dropbear/authorized_keys 2>/dev/null"; then
        echo "  OK  SSH key installed"
    else
        fix "SSH key not in authorized_keys"
        if ! $CHECK_ONLY; then
            echo "$pubkey" | ssh "$ROUTER" "cat >> /etc/dropbear/authorized_keys" 2>/dev/null || unresolved "ERROR: installing the SSH key failed"
            echo "  Installed"
        fi
    fi
else
    echo "  SKIP $PUBKEY_FILE not found"
fi
echo ""

echo "=== UCI Settings ==="
CHANGED_PACKAGES=""
for line in $UCI_SETTINGS; do
    [ -z "$line" ] && continue
    key="${line%%=*}"
    want="${line#*=}"
    current=$(ssh_cmd "uci -q get $key" || echo "UNSET")

    if [ "$current" = "$want" ]; then
        echo "  OK  $key = $want"
    elif [ "$key" = "mtkhnat.global.enable" ] && ssh_cmd "test -f /etc/setup-link.last"; then
        echo "  OK  $key = $current (managed by setup-link)"
    else
        fix "$key: $current -> $want"
        if ! $CHECK_ONLY; then
            ssh_do "uci set $key='$want'"
            pkg="${key%%.*}"
            grep -q "$pkg" <<<"$CHANGED_PACKAGES" || CHANGED_PACKAGES="$CHANGED_PACKAGES $pkg"
        fi
    fi
done

if ! $CHECK_ONLY && [ -n "$CHANGED_PACKAGES" ]; then
    for pkg in $CHANGED_PACKAGES; do
        ssh_do "uci commit $pkg"
        echo "  Committed: $pkg"
        case "$pkg" in
            firewall)
                ssh_do "/etc/init.d/firewall reload >/dev/null 2>&1"
                echo "  Reloaded: firewall"
                ;;
            gl_timer)
                ssh_do "/etc/init.d/gl_timer restart >/dev/null 2>&1"
                echo "  Reloaded: gl_timer"
                ;;
            system)
                ssh_do "/etc/init.d/log restart >/dev/null 2>&1"
                echo "  Reloaded: log"
                ;;
        esac
    done
fi
echo ""

echo "=== Repeater Daemon ==="
if ssh_cmd "ubus -t 3 call repeater status >/dev/null 2>&1"; then
    echo "  OK  gl-repeater running"
else
    fix "gl-repeater not running"
    if ! $CHECK_ONLY; then
        ssh_cmd "/etc/init.d/repeater enable; /etc/init.d/repeater start; sleep 3"
        if ssh_cmd "ubus -t 3 call repeater status >/dev/null 2>&1"; then
            echo "  Enabled and started"
        else
            echo "  ERROR: daemon still not responding after start. On router: logread | grep repeater" >&2
        fi
    fi
fi
echo ""

echo "=== WiFi .dat Tuning ==="
dat_changed=false
for band in b0 b1; do
    dat="/etc/wireless/mediatek/mt7981.dbdc.${band}.dat"
    echo "  --- $band ---"
    for line in $DAT_SETTINGS; do
        [ -z "$line" ] && continue
        key="${line%%=*}"
        want="${line#*=}"
        current=$(ssh_cmd "grep ^${key}= $dat" | head -1 | cut -d= -f2 || true)

        if [ "$current" = "$want" ]; then
            echo "  OK  $key = $want"
        else
            fix "$key: ${current:-UNSET} -> $want"
            if ! $CHECK_ONLY; then
                if [ -n "$current" ]; then
                    ssh_do "sed -i 's/^${key}=.*/${key}=${want}/' $dat"
                else
                    ssh_do "echo '${key}=${want}' >> $dat"
                fi
                dat_changed=true
            fi
        fi
    done
done
if $dat_changed; then
    ssh_cmd "wifi reload" || true
    echo "  Reloaded: wifi (brief WiFi drop)"
fi
echo ""

echo "=== Sysctl Config ==="
SYSCTL_FILE="/etc/sysctl.d/99-latency-tuning.conf"
SYSCTL_CONTENT='# GL-MT3000 latency tuning
net.ipv4.tcp_rmem = 4096 32768 524288
net.ipv4.tcp_wmem = 4096 16384 524288
net.ipv4.tcp_limit_output_bytes = 131072
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_ecn = 2
net.ipv4.tcp_fastopen = 3
net.netfilter.nf_conntrack_tcp_timeout_established = 3600
net.netfilter.nf_conntrack_tcp_timeout_time_wait = 30'

if grep -q "tcp_ecn = 2" <<<"$(ssh_cmd "cat $SYSCTL_FILE 2>/dev/null")"; then
    echo "  OK  $SYSCTL_FILE exists and looks correct"
else
    fix "$SYSCTL_FILE needs creating/updating"
    if ! $CHECK_ONLY; then
        echo "$SYSCTL_CONTENT" | ssh "$ROUTER" "cat > $SYSCTL_FILE" 2>/dev/null || unresolved "ERROR: writing $SYSCTL_FILE failed"
        ssh_do "sysctl -p $SYSCTL_FILE" >/dev/null
        echo "  Written and applied"
    fi
fi

SYSCTL_LIVE="
net.ipv4.tcp_slow_start_after_idle=0
net.ipv4.tcp_ecn=2
net.ipv4.tcp_fastopen=3
net.netfilter.nf_conntrack_tcp_timeout_established=3600
net.netfilter.nf_conntrack_tcp_timeout_time_wait=30
"
for line in $SYSCTL_LIVE; do
    [ -z "$line" ] && continue
    key="${line%%=*}"
    want="${line#*=}"
    current=$(ssh_cmd "sysctl -n $key" | tr -d '\r' || echo "UNSET")
    if [ "$current" = "$want" ]; then
        echo "  OK  live $key = $want"
    else
        fix "live $key: ${current:-UNSET} -> $want"
        if ! $CHECK_ONLY; then
            ssh_do "sysctl -qw $key=$want"
            echo "  Applied"
        fi
    fi
done
echo ""

echo "=== DNS (NextDNS-over-TLS) ==="
if ssh_cmd "test -f /etc/config/gl-dns-v2"; then
    DNS_PKG=gl-dns-v2
    DECLS="mode=secure proto=dot provider=nextdns force_dns=1 override_vpn=1"
elif ssh_cmd "test -f /etc/config/gl-dns"; then
    DNS_PKG=gl-dns
    DECLS="mode=secure proto=DoT dot_provider=1 force_dns=1 override_vpn=1"
else
    echo "  ERROR: no gl-dns or gl-dns-v2 config found on router (or ssh dropped mid-run)" >&2
    exit 1
fi
echo "  Using package: $DNS_PKG"

if [ "$DNS_PKG" = "gl-dns" ]; then
    current=$(ssh_cmd "uci -q get dhcp.@dnsmasq[0].cachesize" || echo "UNSET")
    if [ "$current" = "1000" ]; then
        echo "  OK  dhcp.@dnsmasq[0].cachesize = 1000"
    else
        fix "dhcp.@dnsmasq[0].cachesize: $current -> 1000"
        if ! $CHECK_ONLY; then
            ssh_cmd "uci set dhcp.@dnsmasq[0].cachesize='1000'; uci commit dhcp"
        fi
    fi
else
    echo "  SKIP dnsmasq cachesize ($DNS_PKG firmware re-applies DNS at boot and deletes it)"
fi

dns_changed=false
for line in $DECLS; do
    key="${line%%=*}"
    want="${line#*=}"
    current=$(ssh_cmd "uci -q get $DNS_PKG.@dns[0].$key" || echo "UNSET")
    if [ "$current" = "$want" ]; then
        echo "  OK  $DNS_PKG.@dns[0].$key = $want"
    else
        fix "$DNS_PKG.@dns[0].$key: $current -> $want"
        if ! $CHECK_ONLY; then
            ssh_cmd "uci set $DNS_PKG.@dns[0].$key='$want'"
            dns_changed=true
        fi
    fi
done

nextdns_id=$(ssh_cmd "uci -q get $DNS_PKG.@dns[0].nextdns_id" || echo "")
if [ -n "$nextdns_id" ]; then
    echo "  OK  NextDNS ID = $nextdns_id"
else
    fix "NextDNS ID not set"
    if ! $CHECK_ONLY; then
        read -rp "  Enter NextDNS profile ID: " nextdns_id
        if [ -z "$nextdns_id" ]; then
            echo "  ERROR: NextDNS ID is required" >&2
            exit 1
        fi
        ssh_cmd "uci set $DNS_PKG.@dns[0].nextdns_id='$nextdns_id'"
        dns_changed=true
    fi
fi

if ! $CHECK_ONLY && $dns_changed; then
    ssh_do "uci commit $DNS_PKG"
    echo "  Committed: $DNS_PKG"
fi
echo ""

echo "=== setup-link Script ==="
LOCAL_SCRIPT="$SCRIPT_DIR/setup-link"
if [ -f "$LOCAL_SCRIPT" ]; then
    local_hash=$(md5 -r "$LOCAL_SCRIPT" | cut -d' ' -f1)
    remote_hash=$(ssh_cmd "md5sum /usr/bin/setup-link" | cut -d' ' -f1 || true)

    if [ "$local_hash" = "$remote_hash" ]; then
        echo "  OK  /usr/bin/setup-link is current"
    else
        fix "setup-link differs (local: ${local_hash:0:8}, remote: ${remote_hash:0:8})"
        if ! $CHECK_ONLY; then
            scp -O "$LOCAL_SCRIPT" "$ROUTER:/usr/bin/setup-link" 2>/dev/null || unresolved "ERROR: copying setup-link failed"
            ssh_do "chmod +x /usr/bin/setup-link"
            echo "  Deployed"
        fi
    fi
else
    echo "  SKIP $LOCAL_SCRIPT not found locally"
fi
echo ""

echo "=== setup-link Boot Service ==="
INIT_SCRIPT="/etc/init.d/setup-link"
INIT_CONTENT='#!/bin/sh /etc/rc.common
START=99
start() {
    /usr/bin/setup-link boot
}'
remote_init=$(ssh_cmd "cat $INIT_SCRIPT 2>/dev/null" || true)
if [ "$remote_init" = "$INIT_CONTENT" ]; then
    if ssh_cmd "test -L /etc/rc.d/S99setup-link"; then
        echo "  OK  Init script installed and enabled"
    else
        fix "Init script exists but not enabled"
        if ! $CHECK_ONLY; then
            ssh_do "$INIT_SCRIPT enable"
            echo "  Enabled"
        fi
    fi
else
    fix "Init script missing or outdated"
    if ! $CHECK_ONLY; then
        echo "$INIT_CONTENT" | ssh "$ROUTER" "cat > $INIT_SCRIPT && chmod +x $INIT_SCRIPT" 2>/dev/null || unresolved "ERROR: writing $INIT_SCRIPT failed"
        ssh_do "$INIT_SCRIPT enable"
        echo "  Installed and enabled"
    fi
fi
echo ""

echo "=== line-log ==="
LOCAL_LINELOG="$SCRIPT_DIR/build/line-log"
local_hash=""
if build_err=$(cd "$SCRIPT_DIR" && mise run build 2>&1 >/dev/null); then
    local_hash=$(md5 -r "$LOCAL_LINELOG" 2>/dev/null | cut -d' ' -f1 || true)
else
    printf '%s\n' "$build_err" | tail -5 >&2
fi
remote_hash=$(ssh_cmd "md5sum /usr/bin/line-log" | cut -d' ' -f1 || true)
if [ -z "$local_hash" ]; then
    unresolved "ERROR: line-log bundle not built (mise run build failed or build/line-log missing); not checked or deployed"
elif [ "$local_hash" = "$remote_hash" ]; then
    echo "  OK  /usr/bin/line-log is current"
else
    fix "line-log differs (local: ${local_hash:0:8}, remote: ${remote_hash:0:8})"
    if ! $CHECK_ONLY; then
        { scp -O "$LOCAL_LINELOG" "$ROUTER:/usr/bin/line-log" 2>/dev/null && ssh_do "chmod +x /usr/bin/line-log" && echo "  Deployed"; } || unresolved "ERROR: copying line-log failed"
    fi
fi
if ! $CHECK_ONLY || [ "$local_hash" = "$remote_hash" ]; then
    ssh_cmd "line-log selftest" >/dev/null || unresolved "ERROR: line-log selftest failed (eco.hash missing from this firmware?)"
fi
HOTPLUG_FILE="/etc/hotplug.d/iface/90-line-log"
HOTPLUG_CONTENT='[ "$INTERFACE" = wan ] || exit 0
case "$ACTION" in ifup | ifdown) /usr/bin/line-log wan "$ACTION" ;; esac'
if [ "$(ssh_cmd "cat $HOTPLUG_FILE 2>/dev/null" || true)" = "$HOTPLUG_CONTENT" ]; then
    echo "  OK  WAN hotplug hook installed"
else
    fix "WAN hotplug hook missing or outdated"
    $CHECK_ONLY || { { echo "$HOTPLUG_CONTENT" | ssh "$ROUTER" "cat > $HOTPLUG_FILE" 2>/dev/null && echo "  Installed"; } || unresolved "ERROR: writing $HOTPLUG_FILE failed"; }
fi
CRON_LINE="*/5 * * * * /usr/bin/line-log modem"
if ssh_cmd "grep -qxF '$CRON_LINE' /etc/crontabs/root"; then
    echo "  OK  modem poll in crontab"
else
    fix "modem poll missing from crontab"
    $CHECK_ONLY || { ssh_do "echo '$CRON_LINE' >> /etc/crontabs/root && /etc/init.d/cron enable && /etc/init.d/cron restart" && echo "  Added"; }
fi
PROBE_CRON_LINE="* * * * * flock -n /tmp/line-log.probe.lock /usr/bin/line-log probe"
if ssh_cmd "grep -qxF '$PROBE_CRON_LINE' /etc/crontabs/root"; then
    echo "  OK  internet probe in crontab"
else
    fix "internet probe missing from crontab"
    $CHECK_ONLY || { ssh_do "echo '$PROBE_CRON_LINE' >> /etc/crontabs/root && /etc/init.d/cron restart" && echo "  Added"; }
fi
if [ -n "${MODEM_PASS+x}" ]; then
    want_user="${MODEM_USER-user}"
    have_user=$(ssh_cmd "cat /etc/line-log/modem.user 2>/dev/null || echo user" || true)
    if [ "$(ssh_cmd "cat /etc/line-log/modem.pass 2>/dev/null" || echo "<missing>")" = "$MODEM_PASS" ] &&
        [ "$have_user" = "$want_user" ] && ! ssh_cmd "test -e /etc/line-log/login-failed"; then
        echo "  OK  modem login set (user '${want_user}')"
    else
        fix "modem login unset, changed, or locked out after a failed login"
        if ! $CHECK_ONLY; then
            printf %s "$MODEM_PASS" | ssh "$ROUTER" "mkdir -p /etc/line-log && umask 077 && cat > /etc/line-log/modem.pass" 2>/dev/null &&
                printf %s "$want_user" | ssh "$ROUTER" "umask 077 && cat > /etc/line-log/modem.user && rm -f /etc/line-log/login-failed" 2>/dev/null &&
                echo "  Written" || unresolved "ERROR: writing the modem login failed"
        fi
    fi
elif ssh_cmd "test -e /etc/line-log/modem.pass"; then
    echo "  OK  modem login present (MODEM_PASS unset, not compared)"
else
    fix "no modem login on the router"
    $CHECK_ONLY || unresolved "re-run with MODEM_USER=<user> MODEM_PASS=<password> to enable modem polling"
fi
ssh_cmd "test -e /etc/line-log/login-failed" && unresolved "line-log stopped after a failed modem login; re-run with the right MODEM_USER/MODEM_PASS"
LOCAL_MSYSLOG="$SCRIPT_DIR/modem-syslog"
local_hash=$(md5 -r "$LOCAL_MSYSLOG" | cut -d' ' -f1)
remote_hash=$(ssh_cmd "md5sum /usr/bin/modem-syslog" | cut -d' ' -f1 || true)
MSYSLOG_INIT="/etc/init.d/modem-syslog"
MSYSLOG_INIT_CONTENT='#!/bin/sh /etc/rc.common
START=95
USE_PROCD=1
start_service() {
    procd_open_instance
    procd_set_param command /usr/bin/eco /usr/bin/modem-syslog
    procd_set_param respawn
    procd_close_instance
}'
msyslog_restart=false
if [ "$local_hash" = "$remote_hash" ]; then
    echo "  OK  /usr/bin/modem-syslog is current"
else
    fix "modem-syslog differs (local: ${local_hash:0:8}, remote: ${remote_hash:0:8})"
    if ! $CHECK_ONLY; then
        { scp -O "$LOCAL_MSYSLOG" "$ROUTER:/usr/bin/modem-syslog" 2>/dev/null && ssh_do "chmod +x /usr/bin/modem-syslog" && echo "  Deployed"; } || unresolved "ERROR: copying modem-syslog failed"
        msyslog_restart=true
    fi
fi
if [ "$(ssh_cmd "cat $MSYSLOG_INIT 2>/dev/null" || true)" = "$MSYSLOG_INIT_CONTENT" ] && ssh_cmd "test -L /etc/rc.d/S95modem-syslog"; then
    echo "  OK  modem-syslog service installed and enabled"
else
    fix "modem-syslog service missing, outdated or not enabled"
    if ! $CHECK_ONLY; then
        echo "$MSYSLOG_INIT_CONTENT" | ssh "$ROUTER" "cat > $MSYSLOG_INIT && chmod +x $MSYSLOG_INIT" 2>/dev/null || unresolved "ERROR: writing $MSYSLOG_INIT failed"
        ssh_do "$MSYSLOG_INIT enable" && echo "  Installed and enabled"
        msyslog_restart=true
    fi
fi
if $msyslog_restart; then
    ssh_do "$MSYSLOG_INIT restart" && echo "  Restarted"
elif ssh_cmd "netstat -lnu 2>/dev/null | grep -q ':514 '"; then
    echo "  OK  modem-syslog listening on UDP 514"
else
    fix "modem-syslog not listening on UDP 514"
    $CHECK_ONLY || { ssh_do "$MSYSLOG_INIT restart" && echo "  Restarted"; }
fi
HB_CRON_LINE="* * * * * flock -n /tmp/line-log.hb.lock /usr/bin/line-log heartbeat"
if ssh_cmd "grep -qxF '$HB_CRON_LINE' /etc/crontabs/root"; then
    echo "  OK  heartbeat in crontab"
else
    fix "heartbeat missing from crontab"
    $CHECK_ONLY || { ssh_do "echo '$HB_CRON_LINE' >> /etc/crontabs/root && /etc/init.d/cron restart" && echo "  Added"; }
fi
if [ -n "${HC_URL:-}" ]; then
    if [ "$(ssh_cmd "cat /etc/line-log/hc.url 2>/dev/null" || true)" = "$HC_URL" ]; then
        echo "  OK  heartbeat URL set"
    else
        fix "heartbeat URL unset or changed"
        $CHECK_ONLY || { { printf %s "$HC_URL" | ssh "$ROUTER" "mkdir -p /etc/line-log && umask 077 && cat > /etc/line-log/hc.url" 2>/dev/null && echo "  Written"; } || unresolved "ERROR: writing hc.url failed"; }
    fi
elif ssh_cmd "test -s /etc/line-log/hc.url"; then
    echo "  OK  heartbeat URL present (HC_URL unset, not compared)"
else
    fix "no heartbeat URL on the router"
    $CHECK_ONLY || unresolved "re-run with HC_URL=<ping URL of the 'gl-mt3000 line' check> to enable dropout emails"
fi
echo ""

echo "=== README ==="
LOCAL_README="$SCRIPT_DIR/README-config.txt"
if [ -f "$LOCAL_README" ]; then
    local_hash=$(md5 -r "$LOCAL_README" | cut -d' ' -f1)
    remote_hash=$(ssh_cmd "md5sum /root/README-config.txt" | cut -d' ' -f1 || true)
    if [ "$local_hash" = "$remote_hash" ]; then
        echo "  OK  /root/README-config.txt is current"
    else
        fix "README-config.txt differs (local: ${local_hash:0:8}, remote: ${remote_hash:0:8})"
        if ! $CHECK_ONLY; then
            scp -O "$LOCAL_README" "$ROUTER:/root/README-config.txt" 2>/dev/null || unresolved "ERROR: copying README-config.txt failed"
            echo "  Synced /root/README-config.txt"
        fi
    fi
else
    echo "  SKIP $LOCAL_README not found locally"
fi
echo ""

echo "=== Router Extras ==="
if ssh_cmd "test -x /usr/bin/gl_speedtest"; then
    echo "  OK  gl_speedtest present (4.11+ Cloudflare test; Ookla CLI is the optional fallback)"
elif ssh_cmd "test -x /usr/bin/speedtest"; then
    echo "  OK  speedtest CLI present ($(ssh_cmd 'speedtest --version 2>/dev/null | head -1' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' || echo '?'))"
else
    fix "no speed test binary: fetch the Ookla aarch64 musl tarball and copy speedtest to /usr/bin"
    $CHECK_ONLY || unresolved "no remedy here for the speed test binary"
fi
if ssh_cmd "test -f /usr/lib/lua/luci/sys/zoneinfo/tzdata.lua"; then
    echo "  OK  tzdata.lua present (setup-link timezone)"
else
    fix "tzdata.lua missing"
    if ! $CHECK_ONLY; then
        ssh_cmd "opkg update >/dev/null 2>&1; opkg install luci-base >/dev/null 2>&1" && echo "  Installed: luci-base" || unresolved "ERROR: opkg install luci-base failed"
    fi
fi
if ssh_cmd "test -x /etc/init.d/sqm && test -f /usr/lib/sqm/layer_cake.qos"; then
    echo "  OK  sqm-scripts present"
else
    fix "sqm-scripts missing"
    if ! $CHECK_ONLY; then
        ssh_cmd "opkg update >/dev/null 2>&1; opkg install sqm-scripts kmod-sched-cake >/dev/null 2>&1" && echo "  Installed: sqm-scripts kmod-sched-cake" || unresolved "ERROR: opkg install sqm-scripts failed"
    fi
fi

OPKG_PKGS="tcpdump mtr"
pkg_missing=""
for pk in $OPKG_PKGS; do
    ssh_cmd "opkg list-installed 2>/dev/null | grep -q '^$pk '" || pkg_missing="$pkg_missing $pk"
done
if [ -z "$pkg_missing" ]; then
    echo "  OK  opkg packages present: $OPKG_PKGS"
else
    fix "opkg packages missing:$pkg_missing"
    if ! $CHECK_ONLY; then
        ssh_cmd "opkg update >/dev/null 2>&1; opkg install$pkg_missing >/dev/null 2>&1" && echo "  Installed:$pkg_missing" || unresolved "ERROR: opkg install failed; on router run 'opkg update && opkg install$pkg_missing'"
    fi
fi

first_name=$(ssh_cmd "uci -q show sqm.@queue[0] | head -1 | cut -d= -f1 | cut -d. -f2" | tr -d '\r' || true)
first_if=$(ssh_cmd "uci -q get sqm.@queue[0].interface" | tr -d '\r' || true)
if [ -z "$first_name" ]; then
    echo "  SKIP no sqm queues yet (setup-link apply creates eth0)"
elif [ "$first_name" = "eth0" ] || [ "$first_if" = "eth0" ]; then
    fix "sqm.@queue[0] is setup-link's eth0 queue; a GL first-boot script would delete it"
    if ! $CHECK_ONLY; then
        ssh_do "uci -q get sqm.eth1 >/dev/null || { uci set sqm.eth1=queue; uci set sqm.eth1.enabled=0; uci set sqm.eth1.interface=eth1; }; uci reorder sqm.eth1=0; uci commit sqm"
        echo "  Reordered: sqm.eth1 -> slot 0"
    fi
else
    echo "  OK  sqm.@queue[0] is $first_name (eth0 shielded from GL first-boot scripts)"
fi
echo ""

echo "=== Sysupgrade Keep List ==="
KEEP_PATHS="/usr/bin/setup-link /etc/init.d/setup-link /etc/rc.d/S99setup-link /etc/setup-link.last /etc/sysctl.d/99-latency-tuning.conf /usr/bin/speedtest /root/README-config.txt /usr/bin/line-log /etc/hotplug.d/iface/90-line-log /etc/line-log/ /etc/crontabs/root /usr/bin/modem-syslog /etc/init.d/modem-syslog /etc/rc.d/S95modem-syslog"
keep_missing=""
for kp in $KEEP_PATHS; do
    ssh_cmd "grep -qxF '$kp' /etc/sysupgrade.conf 2>/dev/null" || keep_missing="$keep_missing $kp"
done
if [ -z "$keep_missing" ]; then
    echo "  OK  /etc/sysupgrade.conf lists setup-link, its state, sysctl file, speedtest, line-log, modem-syslog"
else
    fix "/etc/sysupgrade.conf missing:$keep_missing"
    if ! $CHECK_ONLY; then
        ssh_do "[ ! -s /etc/sysupgrade.conf ] || [ -z \"\$(tail -c1 /etc/sysupgrade.conf)\" ] || echo >> /etc/sysupgrade.conf"
        for kp in $keep_missing; do ssh_do "echo '$kp' >> /etc/sysupgrade.conf"; done
        echo "  Added"
    fi
fi
echo ""

echo "=== Tailscale ==="
if ssh_cmd "which tailscaled >/dev/null 2>&1"; then
    daemon_ver=$(ssh_cmd "tailscaled --version 2>/dev/null | head -1" | tr -d '\r' || true)
    cli_ver=$(ssh_cmd "tailscale version 2>/dev/null | head -1" | tr -d '\r' || true)
    if [ -n "$daemon_ver" ] && [ "$cli_ver" = "$daemon_ver" ]; then
        echo "  OK  tailscale CLI and daemon both $daemon_ver"
    else
        fix "tailscale CLI ${cli_ver:-missing} != tailscaled ${daemon_ver:-unknown}"
        if ! $CHECK_ONLY; then
            alt_ver=$(ssh_cmd "/usr/bin/tailscale version 2>/dev/null | head -1" | tr -d '\r' || true)
            if [ -n "$alt_ver" ] && [ "$alt_ver" = "$daemon_ver" ]; then
                ssh_do "ln -sf /usr/bin/tailscale /usr/sbin/tailscale"
                echo "  Linked /usr/sbin/tailscale -> /usr/bin/tailscale ($alt_ver)"
            else
                unresolved "No CLI matching the daemon on the router; update Tailscale from the web UI (Applications > Tailscale)"
            fi
        fi
    fi

    latest_ver=$(curl -s --max-time 5 'https://pkgs.tailscale.com/stable/?mode=json' 2>/dev/null | grep -o '"Version": *"[^"]*"' | cut -d'"' -f4 || true)
    if [ -n "$latest_ver" ] && [ -n "$daemon_ver" ] && [ "$latest_ver" != "$daemon_ver" ]; then
        echo "  INFO tailscale $daemon_ver installed, $latest_ver is current stable (update from the web UI)"
    fi

    ts_status=$(ssh_cmd "tailscale status --json 2>/dev/null" | grep -o '"BackendState": *"[^"]*"' | cut -d'"' -f4 || true)
    if [ "$ts_status" = "Running" ]; then
        ts_ip=$(ssh_cmd "tailscale ip -4 2>/dev/null" || true)
        echo "  OK  Tailscale running ($ts_ip)"
    elif [ "$ts_status" = "NeedsLogin" ]; then
        fix "Tailscale needs login"
        $CHECK_ONLY || unresolved "log in from the web UI (Applications > Tailscale)"
    else
        fix "Tailscale not running (state: ${ts_status:-unknown})"
        if ! $CHECK_ONLY; then
            ssh_cmd "/etc/init.d/tailscale start 2>/dev/null"
            echo "  Started. If it stays down, enable it from the web UI (Applications > Tailscale)"
        fi
    fi
else
    echo "  NOT INSTALLED"
    echo "  Install and enable via the web UI: Applications > Tailscale"
fi
echo ""

if $CHECK_ONLY; then
    if [ "$FIXES" -gt 0 ]; then
        echo "=== Dry run: $FIXES item(s) need fixing. Run without --check to apply. ==="
        exit 1
    fi
    if [ "$UNRESOLVED" -gt 0 ]; then
        echo "=== Dry run: $UNRESOLVED unresolved item(s); see ERROR lines above ==="
        exit 1
    fi
    echo "=== Dry run: everything OK. ==="
else
    if [ "$UNRESOLVED" -gt 0 ]; then
        echo "=== Provisioning finished with $UNRESOLVED unresolved item(s); see ERROR lines above ==="
        exit 1
    fi
    echo "=== Provisioning complete ==="
    echo ""
    echo "Next steps:"
    echo "  1. setup-link arrive    (on router, to configure for current location)"
    echo "  2. Verify: setup-link status"
fi
