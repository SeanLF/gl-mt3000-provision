from io import StringIO

from pyinfra import host
from pyinfra.operations import files, server
from pyinfra.operations.util import any_changed

from glrouter import ROOT
from glrouter.operations import modem_syslog_listening


def cron_line(name):
    return files.line(
        name=f"crontab {name}",
        path="/etc/crontabs/root",
        line=host.data.cron_lines[name],
        escape_regex_characters=True,
        ensure_newline=True,
    )


files.put(name="/usr/bin/setup-link", src=str(ROOT / "router/setup-link"), dest="/usr/bin/setup-link", mode="755")
files.put(
    name="/etc/init.d/setup-link", src=str(ROOT / "router/init.d/setup-link"), dest="/etc/init.d/setup-link", mode="755"
)
files.link(name="/etc/rc.d/S99setup-link", path="/etc/rc.d/S99setup-link", target="../init.d/setup-link")
line_log_op = files.put(
    name="/usr/bin/line-log", src=str(ROOT / "build/line-log"), dest="/usr/bin/line-log", mode="755"
)
server.shell(name="line-log selftest", commands="/usr/bin/line-log selftest", _if=line_log_op.did_change)
files.put(
    name="/etc/hotplug.d/iface/90-line-log",
    src=str(ROOT / "router/hotplug.d/90-line-log"),
    dest="/etc/hotplug.d/iface/90-line-log",
)
cron_ops = [cron_line("modem"), cron_line("probe")]
files.directory(name="/etc/line-log", path="/etc/line-log", mode="700")
modem_puts = {}
for data_name, filename in (("modem_pass", "modem.pass"), ("modem_user", "modem.user"), ("modem_mac", "modem.mac")):
    value = host.data.get(data_name)
    if value is not None:
        modem_puts[filename] = files.put(
            name=f"/etc/line-log/{filename}", src=StringIO(value), dest=f"/etc/line-log/{filename}", mode="600"
        )
login_failed_ops = [modem_puts[name] for name in ("modem.pass", "modem.user") if name in modem_puts]
if login_failed_ops:
    files.file(
        name="remove /etc/line-log/login-failed",
        path="/etc/line-log/login-failed",
        present=False,
        _if=any_changed(*login_failed_ops),
    )
binary_op = files.put(
    name="/usr/bin/modem-syslog", src=str(ROOT / "router/modem-syslog"), dest="/usr/bin/modem-syslog", mode="755"
)
init_op = files.put(
    name="/etc/init.d/modem-syslog",
    src=str(ROOT / "router/init.d/modem-syslog"),
    dest="/etc/init.d/modem-syslog",
    mode="755",
)
link_op = files.link(
    name="/etc/rc.d/S95modem-syslog", path="/etc/rc.d/S95modem-syslog", target="../init.d/modem-syslog"
)
server.shell(
    name="restart modem-syslog",
    commands="/etc/init.d/modem-syslog restart",
    _if=any_changed(binary_op, init_op, link_op),
)
modem_syslog_listening(name="modem-syslog listening on UDP 514")
cron_ops.append(cron_line("heartbeat"))
server.shell(name="enable cron", commands="/etc/init.d/cron enable", _if=cron_ops[0].did_change)
server.shell(name="restart cron", commands="/etc/init.d/cron restart", _if=any_changed(*cron_ops))
if host.data.hc_url is not None:
    files.put(name="/etc/line-log/hc.url", src=StringIO(host.data.hc_url), dest="/etc/line-log/hc.url", mode="600")
