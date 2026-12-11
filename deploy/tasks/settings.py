from pathlib import Path

from pyinfra import host, logger
from pyinfra.facts.files import File
from pyinfra.facts.server import Command, Hostname
from pyinfra.operations import files, server
from pyinfra.operations.util import any_changed

from glrouter import ROOT
from glrouter.operations import repeater_daemon, uci_ensure

logger.info(f"Connected to {host.get_fact(Hostname) or 'router'}")
glversion = (host.get_fact(Command, "cat /etc/glversion 2>/dev/null || true") or "").strip()
if not glversion:
    logger.warning("/etc/glversion missing; proceeding anyway")
elif not glversion.startswith(("4.7.", "4.8.", "4.9.", "4.11.")):
    logger.warning(f"glversion {glversion} not in tested set (4.7/4.8/4.9/4.11); UCI schema may have shifted")
pubkey_path = Path.home() / ".ssh" / "id_ed25519.pub"
pubkey_lines = pubkey_path.read_text().strip().splitlines() if pubkey_path.is_file() else []
if pubkey_lines:
    files.line(
        name="SSH key in /etc/dropbear/authorized_keys",
        path="/etc/dropbear/authorized_keys",
        line=pubkey_lines[0].strip(),
        ensure_newline=True,
    )
else:
    logger.warning(f"SKIP {pubkey_path} not found")
setup_link_state = bool(host.get_fact(File, path="/etc/setup-link.last"))
for package, settings in host.data.uci_settings.items():
    if package == "mtkhnat" and setup_link_state:
        continue
    op = uci_ensure(name=f"UCI {package}", package=package, settings=settings)
    if package in host.data.uci_reloads:
        server.shell(name=f"reload {package}", commands=host.data.uci_reloads[package], _if=op.did_change)
repeater_daemon(name="gl-repeater running")
if bool(host.get_fact(File, path="/etc/config/gl-dns-v2")):
    dns_package = "gl-dns-v2"
elif bool(host.get_fact(File, path="/etc/config/gl-dns")):
    dns_package = "gl-dns"
    uci_ensure(name="UCI dhcp dnsmasq cache", package="dhcp", settings={"dhcp.@dnsmasq[0].cachesize": "1000"})
else:
    dns_package = None
    host.data.dns_missing = "no gl-dns or gl-dns-v2 config found on router"
if dns_package is not None:
    dns_settings = dict(host.data.dns_settings[dns_package])
    if host.data.nextdns_id is not None:
        dns_settings[f"{dns_package}.@dns[0].nextdns_id"] = host.data.nextdns_id
    uci_ensure(name=f"UCI {dns_package}", package=dns_package, settings=dns_settings)
dat_ops = [
    files.line(name=f"WiFi .dat {key} on {path}", path=path, line=f"^{key}=.*", replace=f"{key}={want}")
    for path in host.data.dat_paths
    for key, want in host.data.dat_settings.items()
]
server.shell(name="wifi reload", commands="wifi reload", _if=any_changed(*dat_ops))
put_op = files.put(
    name="/etc/sysctl.d/99-latency-tuning.conf",
    src=str(ROOT / "router/sysctl.d/99-latency-tuning.conf"),
    dest="/etc/sysctl.d/99-latency-tuning.conf",
)
server.shell(name="apply sysctl file", commands="sysctl -p /etc/sysctl.d/99-latency-tuning.conf", _if=put_op.did_change)
for key, value in host.data.sysctl_live.items():
    server.sysctl(name=f"sysctl {key}", key=key, value=value, persist=False)
