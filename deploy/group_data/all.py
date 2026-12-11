uci_settings = {
    "repeater": {"repeater.@main[0].auto": "2"},
    "mtkhnat": {"mtkhnat.global.enable": "0"},
    "kmwan": {
        "kmwan.modem_1_1_2.disabled": "1",
        "kmwan.modem_1_1_2_6.disabled": "1",
        "kmwan.global.sensitivity": "10000",
    },
    "firewall": {
        "firewall.@defaults[0].tcp_ecn": "2",
        "firewall.modem_syslog": "rule",
        "firewall.modem_syslog.name": "Allow-Modem-Syslog",
        "firewall.modem_syslog.src": "wan",
        "firewall.modem_syslog.src_ip": "192.168.0.1",
        "firewall.modem_syslog.proto": "udp",
        "firewall.modem_syslog.dest_port": "514",
        "firewall.modem_syslog.target": "ACCEPT",
    },
    "gl_timer": {"gl_timer.reboot.enable": "0"},
    "system": {"system.@system[0].log_size": "1024"},
}
uci_reloads = {
    "firewall": "/etc/init.d/firewall reload >/dev/null 2>&1",
    "gl_timer": "/etc/init.d/gl_timer restart >/dev/null 2>&1",
    "system": "/etc/init.d/log restart >/dev/null 2>&1",
}
dns_settings = {
    "gl-dns-v2": {
        "gl-dns-v2.@dns[0].mode": "secure",
        "gl-dns-v2.@dns[0].proto": "dot",
        "gl-dns-v2.@dns[0].provider": "nextdns",
        "gl-dns-v2.@dns[0].force_dns": "1",
        "gl-dns-v2.@dns[0].override_vpn": "1",
    },
    "gl-dns": {
        "gl-dns.@dns[0].mode": "secure",
        "gl-dns.@dns[0].proto": "DoT",
        "gl-dns.@dns[0].dot_provider": "1",
        "gl-dns.@dns[0].force_dns": "1",
        "gl-dns.@dns[0].override_vpn": "1",
    },
}
dat_settings = {"AMSDU_NUM": "8", "TWTSupport": "0", "VOW_Airtime_Fairness_En": "0", "BSSColorValue": "1"}
dat_paths = ["/etc/wireless/mediatek/mt7981.dbdc.b0.dat", "/etc/wireless/mediatek/mt7981.dbdc.b1.dat"]
sysctl_live = {
    "net.ipv4.tcp_slow_start_after_idle": "0",
    "net.ipv4.tcp_ecn": "2",
    "net.ipv4.tcp_fastopen": "3",
    "net.netfilter.nf_conntrack_tcp_timeout_established": "3600",
    "net.netfilter.nf_conntrack_tcp_timeout_time_wait": "30",
}
cron_lines = {
    "modem": "*/5 * * * * /usr/bin/line-log modem",
    "probe": "* * * * * flock -n /tmp/line-log.probe.lock /usr/bin/line-log probe",
    "heartbeat": "* * * * * flock -n /tmp/line-log.hb.lock /usr/bin/line-log heartbeat",
}
keep_paths = [
    "/usr/bin/setup-link",
    "/etc/init.d/setup-link",
    "/etc/rc.d/S99setup-link",
    "/etc/setup-link.last",
    "/etc/sysctl.d/99-latency-tuning.conf",
    "/usr/bin/speedtest",
    "/root/README-config.txt",
    "/usr/bin/line-log",
    "/etc/hotplug.d/iface/90-line-log",
    "/etc/line-log/",
    "/etc/crontabs/root",
    "/usr/bin/modem-syslog",
    "/etc/init.d/modem-syslog",
    "/etc/rc.d/S95modem-syslog",
]
packages = ["tcpdump", "mtr"]
sqm_packages = ["sqm-scripts", "kmod-sched-cake"]
