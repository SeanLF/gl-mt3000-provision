import hashlib
import shlex

from pyinfra import host
from pyinfra.api import operation
from pyinfra.facts.files import File, Md5File
from pyinfra.facts.server import Command, Which

from . import ROOT
from .facts import UciShow


def first_line(command):
    for line in (host.get_fact(Command, command) or "").splitlines():
        if line.strip():
            return line.strip()
    return ""


def failing_command(reason):
    return f"echo {shlex.quote(reason)} >&2; exit 1"


def tailscale_status():
    command = 'tailscale status --json 2>/dev/null | grep -o \'"BackendState": *"[^"]*"\' | cut -d\'"\' -f4 || true'
    return (host.get_fact(Command, command) or "").strip()


def changed_keys(current, settings):
    current = current or {}
    return [(k, current.get(k), v) for k, v in settings.items() if current.get(k) != v]


def plan_commands(package, current, settings):
    commands = [f"uci set {shlex.quote(f'{k}={v}')}" for k, _old, v in changed_keys(current, settings)]
    if commands:
        commands.append(f"uci commit {shlex.quote(package)}")
    return commands


@operation()
def uci_ensure(package, settings):
    current = host.get_fact(UciShow, package=package)
    changes = changed_keys(current, settings)
    if not changes:
        host.noop(f"uci {package} already matches")
        return
    for key, old, want in changes:
        host.log(f"{key}: {old if old is not None else 'UNSET'} -> {want}")
    yield from plan_commands(package, current, settings)


@operation()
def sqm_eth1_first():
    current = host.get_fact(UciShow, package="sqm") or {}
    sections = []
    for key in current:
        parts = key.split(".")
        if len(parts) >= 2 and parts[1] not in sections:
            sections.append(parts[1])
    if not sections:
        host.noop("no sqm queues yet")
        return
    first = sections[0]
    if first == "eth0" or current.get(f"sqm.{first}.interface") == "eth0":
        host.log("sqm.@queue[0] is the eth0 queue: putting eth1 in slot 0")
        yield "uci -q get sqm.eth1 >/dev/null || { uci set sqm.eth1=queue; uci set sqm.eth1.enabled=0; uci set sqm.eth1.interface=eth1; }; uci reorder sqm.eth1=0; uci commit sqm"
        return
    host.noop(f"sqm.@queue[0] is {first} (eth0 shielded)")


@operation()
def repeater_daemon():
    output = (host.get_fact(Command, "ubus -t 3 call repeater status >/dev/null 2>&1; echo $?") or "1\n").splitlines()
    if output[-1].strip() == "0":
        host.noop("gl-repeater running")
        return
    host.log("gl-repeater not running: enabling and starting")
    yield "/etc/init.d/repeater enable; /etc/init.d/repeater start; sleep 3"


@operation()
def modem_syslog_listening():
    probe = "for i in 1 2 3 4 5; do netstat -lnu 2>/dev/null | grep -q ':514 ' && break; sleep 1; done"
    output = (
        host.get_fact(Command, f"{probe}; netstat -lnu 2>/dev/null | grep -q ':514 '; echo $?") or "1\n"
    ).splitlines()
    if output[-1].strip() == "0":
        host.noop("modem-syslog listening on UDP 514")
        return
    host.log("modem-syslog not listening on UDP 514: restarting")
    yield "/etc/init.d/modem-syslog restart"


@operation()
def unresolved(reason):
    host.log(reason)
    yield failing_command(reason)


@operation()
def modem_login_not_failed():
    creds_will_change = any(
        host.data.get(key) is not None
        and host.get_fact(Md5File, path=f"/etc/line-log/{name}") != hashlib.md5(host.data.get(key).encode()).hexdigest()
        for key, name in (("modem_pass", "modem.pass"), ("modem_user", "modem.user"))
    )
    if creds_will_change:
        host.noop("modem credentials change in this run; login-failed is cleared")
        return
    if not host.get_fact(File, path="/etc/line-log/login-failed"):
        host.noop("modem login not marked failed")
        return
    reason = (
        "the modem rejected line-log's login and polling is stopped: fix private/parents.toml and apply, "
        "or remove /etc/line-log/login-failed if the login is right"
    )
    host.log(reason)
    yield failing_command(reason)


@operation()
def speedtest_binary():
    command = "test -x /usr/bin/gl_speedtest || test -x /usr/bin/speedtest; echo $?"
    output = (host.get_fact(Command, command) or "1\n").splitlines()
    if output[-1].strip() == "0":
        host.noop("speed test binary present")
        return
    reason = "no speed test binary: fetch the Ookla aarch64 musl tarball and copy speedtest to /usr/bin"
    host.log(reason)
    yield failing_command(reason)


@operation()
def line_log_selftest(local_md5=None):
    if local_md5 is None:
        local_md5 = hashlib.md5((ROOT / "build" / "line-log").read_bytes()).hexdigest()
    if host.get_fact(Md5File, path="/usr/bin/line-log") != local_md5:
        host.log("new line-log bundle: selftest after upload")
        yield "/usr/bin/line-log selftest"
        return
    output = (host.get_fact(Command, "/usr/bin/line-log selftest >/dev/null; echo $?") or "1\n").splitlines()
    if output[-1].strip() == "0":
        host.noop("line-log selftest passed")
        return
    reason = "line-log selftest failed (lua-eco eco.hash missing from this firmware?)"
    host.log(reason)
    yield failing_command(reason)


@operation()
def tailscale_needs_login():
    if not host.get_fact(Which, command="tailscaled"):
        host.noop("Tailscale not installed")
        return
    if tailscale_status() == "NeedsLogin":
        reason = "Tailscale needs login from the web UI (Applications > Tailscale)"
        host.log(reason)
        yield failing_command(reason)
        return
    host.noop("Tailscale does not need login")


@operation()
def tailscale_running():
    if not host.get_fact(Which, command="tailscaled"):
        host.noop("Tailscale not installed")
        return
    status = tailscale_status()
    if status == "Running":
        host.noop(f"Tailscale running ({first_line('tailscale ip -4 2>/dev/null || true')})")
        return
    if status == "NeedsLogin":
        host.noop("Tailscale needs login (see the login check)")
        return
    host.log(f"Tailscale not running (state: {status or 'unknown'}): starting")
    yield "/etc/init.d/tailscale start 2>/dev/null"


@operation()
def tailscale_cli_match():
    if not host.get_fact(Which, command="tailscaled"):
        host.noop("Tailscale not installed")
        return
    daemon = first_line("tailscaled --version 2>/dev/null || true")
    cli = first_line("tailscale version 2>/dev/null || true")
    if daemon and cli == daemon:
        host.noop(f"tailscale CLI and daemon both {daemon}")
        return
    alt = first_line("/usr/bin/tailscale version 2>/dev/null || true")
    if alt and daemon and alt == daemon:
        host.log(f"linking /usr/sbin/tailscale to /usr/bin/tailscale ({alt})")
        yield "ln -sf /usr/bin/tailscale /usr/sbin/tailscale"
        return
    reason = (
        f"Tailscale CLI {cli or 'missing'} != daemon {daemon or 'unknown'}: "
        "no matching CLI on the router; update Tailscale from the web UI (Applications > Tailscale)"
    )
    host.log(reason)
    yield failing_command(reason)
