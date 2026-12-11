import re

from pyinfra import host
from pyinfra.facts.opkg import OpkgPackages
from pyinfra.operations import files, opkg

from glrouter import ROOT
from glrouter.operations import (
    line_log_selftest,
    modem_login_not_failed,
    speedtest_binary,
    sqm_eth1_first,
    tailscale_cli_match,
    tailscale_needs_login,
    tailscale_running,
    unresolved,
)

files.put(name="/root/README-config.txt", src=str(ROOT / "README-config.txt"), dest="/root/README-config.txt")
installed = host.get_fact(OpkgPackages) or {}
wanted = ["luci-base", *host.data.sqm_packages, *host.data.packages]
if any(name not in installed for name in wanted):
    opkg.update(name="update opkg lists")
opkg.packages(name="install luci-base", packages=["luci-base"], update=False)
opkg.packages(name="install sqm-scripts and kmod-sched-cake", packages=host.data.sqm_packages, update=False)
opkg.packages(name="install tcpdump and mtr", packages=host.data.packages, update=False)
sqm_eth1_first(name="sqm eth1 in slot 0")
for keep_path in host.data.keep_paths:
    files.line(
        name=f"sysupgrade keep {keep_path}",
        path="/etc/sysupgrade.conf",
        line=f"^{re.escape(keep_path)}$",
        replace=keep_path,
        ensure_newline=True,
    )
tailscale_cli_match(name="Tailscale CLI matches daemon")
tailscale_needs_login(name="Tailscale logged in")
tailscale_running(name="Tailscale running")
speedtest_binary(name="speed test binary present")
line_log_selftest(name="line-log selftest passes")
modem_login_not_failed(name="modem login not marked failed")
if host.data.get("dns_missing"):
    unresolved(name="DNS package present", reason=host.data.dns_missing)
