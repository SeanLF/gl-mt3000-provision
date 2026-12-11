import hashlib

from glrouter import operations


class FakeHost:
    def __init__(self, command_outputs=None, which=None, md5=None):
        self.command_outputs = command_outputs or {}
        self.which = which
        self.md5 = md5
        self.logs = []
        self.noops = []

    def get_fact(self, cls, *args, **kwargs):
        if cls.__name__ == "Which":
            return self.which
        if cls.__name__ == "Md5File":
            return self.md5
        if cls.__name__ == "Command":
            command = args[0] if args else kwargs.get("command", "")
            for marker, output in self.command_outputs.items():
                if marker in command:
                    return output
            return ""
        return {}

    def log(self, message):
        self.logs.append(message)

    def noop(self, description):
        self.noops.append(description)


def run_op(monkeypatch, fake, op, *args):
    monkeypatch.setattr(operations, "host", fake)
    return list(op._inner(*args))


def assert_failing(commands, reason_part):
    assert len(commands) == 1
    assert reason_part in commands[0]
    assert commands[0].endswith(">&2; exit 1")


def test_repeater_daemon_running_yields_no_command(monkeypatch):
    fake = FakeHost({"ubus": "0\n"})
    assert run_op(monkeypatch, fake, operations.repeater_daemon) == []
    assert fake.noops == ["gl-repeater running"]


def test_repeater_daemon_down_yields_start_command(monkeypatch):
    fake = FakeHost({"ubus": "1\n"})
    assert run_op(monkeypatch, fake, operations.repeater_daemon) == [
        "/etc/init.d/repeater enable; /etc/init.d/repeater start; sleep 3"
    ]


def test_modem_syslog_listening_yields_no_command(monkeypatch):
    fake = FakeHost({"netstat": "0\n"})
    assert run_op(monkeypatch, fake, operations.modem_syslog_listening) == []


def test_modem_syslog_not_listening_yields_restart(monkeypatch):
    fake = FakeHost({"netstat": "1\n"})
    assert run_op(monkeypatch, fake, operations.modem_syslog_listening) == ["/etc/init.d/modem-syslog restart"]


def test_tailscale_running_yields_no_command(monkeypatch):
    fake = FakeHost({"status --json": "Running\n", "tailscale ip": "100.64.1.2\n"}, which="/usr/sbin/tailscaled")
    assert run_op(monkeypatch, fake, operations.tailscale_running) == []


def test_tailscale_not_installed_yields_no_command(monkeypatch):
    fake = FakeHost({"status --json": "Running\n"}, which=None)
    assert run_op(monkeypatch, fake, operations.tailscale_running) == []


def test_tailscale_running_needs_login_yields_no_start_command(monkeypatch):
    fake = FakeHost({"status --json": "NeedsLogin\n"}, which="/usr/sbin/tailscaled")
    assert run_op(monkeypatch, fake, operations.tailscale_running) == []


def test_tailscale_needs_login_yields_failing_command(monkeypatch):
    fake = FakeHost({"status --json": "NeedsLogin\n"}, which="/usr/sbin/tailscaled")
    result = run_op(monkeypatch, fake, operations.tailscale_needs_login)
    assert_failing(result, "Tailscale needs login")
    assert any("needs login" in message for message in fake.logs)


def test_tailscale_logged_in_yields_no_command(monkeypatch):
    fake = FakeHost({"status --json": "Running\n"}, which="/usr/sbin/tailscaled")
    assert run_op(monkeypatch, fake, operations.tailscale_needs_login) == []


def test_tailscale_stopped_yields_start_command(monkeypatch):
    fake = FakeHost({"status --json": "Stopped\n"}, which="/usr/sbin/tailscaled")
    assert run_op(monkeypatch, fake, operations.tailscale_running) == ["/etc/init.d/tailscale start 2>/dev/null"]


def tailscale_fake(daemon, cli, alt):
    return FakeHost(
        {
            "/usr/bin/tailscale version": f"{alt}\n",
            "tailscaled --version": f"{daemon}\n",
            "tailscale version": f"{cli}\n",
        },
        which="/usr/sbin/tailscaled",
    )


def test_tailscale_cli_matching_versions_yield_no_command(monkeypatch):
    fake = tailscale_fake("1.92.5", "1.92.5", "1.92.5")
    assert run_op(monkeypatch, fake, operations.tailscale_cli_match) == []


def test_tailscale_cli_alt_matching_yields_symlink(monkeypatch):
    fake = tailscale_fake("1.92.5", "1.90.0", "1.92.5")
    assert run_op(monkeypatch, fake, operations.tailscale_cli_match) == [
        "ln -sf /usr/bin/tailscale /usr/sbin/tailscale"
    ]


def test_tailscale_cli_mismatch_yields_failing_command(monkeypatch):
    fake = tailscale_fake("1.92.5", "1.90.0", "1.90.0")
    result = run_op(monkeypatch, fake, operations.tailscale_cli_match)
    assert_failing(result, "no matching CLI")


def test_speedtest_binary_present_yields_no_command(monkeypatch):
    fake = FakeHost({"test -x /usr/bin/gl_speedtest": "0\n"})
    assert run_op(monkeypatch, fake, operations.speedtest_binary) == []


def test_speedtest_binary_missing_yields_failing_command(monkeypatch):
    fake = FakeHost({"test -x /usr/bin/gl_speedtest": "1\n"})
    result = run_op(monkeypatch, fake, operations.speedtest_binary)
    assert_failing(result, "no speed test binary")


def test_line_log_selftest_passes_when_bundle_unchanged(monkeypatch):
    fake = FakeHost({"selftest": "0\n"}, md5="abc123")
    assert run_op(monkeypatch, fake, operations.line_log_selftest, "abc123") == []


def test_line_log_selftest_fails_when_bundle_unchanged(monkeypatch):
    fake = FakeHost({"selftest": "1\n"}, md5="abc123")
    result = run_op(monkeypatch, fake, operations.line_log_selftest, "abc123")
    assert_failing(result, "lua-eco")


def test_line_log_selftest_runs_after_upload_when_bundle_differs(monkeypatch):
    fake = FakeHost({"selftest": "1\n"}, md5="different")
    assert run_op(monkeypatch, fake, operations.line_log_selftest, "abc123") == ["/usr/bin/line-log selftest"]


def test_line_log_selftest_runs_after_upload_when_bundle_absent(monkeypatch):
    fake = FakeHost({"selftest": "1\n"}, md5=None)
    assert run_op(monkeypatch, fake, operations.line_log_selftest, "abc123") == ["/usr/bin/line-log selftest"]


class FakeLoginHost(FakeHost):
    def __init__(self, failed, remote, data):
        super().__init__()
        self.failed = failed
        self.remote = remote
        self.data = data

    def get_fact(self, cls, *args, **kwargs):
        if cls.__name__ == "File":
            return {"size": 0} if self.failed else False
        if cls.__name__ == "Md5File":
            value = self.remote.get(kwargs["path"].rsplit("/", 1)[1])
            return None if value is None else hashlib.md5(value.encode()).hexdigest()
        return super().get_fact(cls, *args, **kwargs)


def test_modem_login_failed_fails_when_creds_unchanged(monkeypatch):
    fake = FakeLoginHost(True, {"modem.pass": "pw", "modem.user": "user"}, {"modem_pass": "pw", "modem_user": "user"})
    assert_failing(run_op(monkeypatch, fake, operations.modem_login_not_failed), "rejected")


def test_modem_login_failed_clears_when_creds_change(monkeypatch):
    fake = FakeLoginHost(True, {"modem.pass": "old", "modem.user": "user"}, {"modem_pass": "new", "modem_user": "user"})
    assert run_op(monkeypatch, fake, operations.modem_login_not_failed) == []


def test_modem_login_failed_fails_with_blank_password_unchanged(monkeypatch):
    fake = FakeLoginHost(True, {"modem.pass": "", "modem.user": "user"}, {"modem_pass": "", "modem_user": "user"})
    assert_failing(run_op(monkeypatch, fake, operations.modem_login_not_failed), "rejected")


def test_modem_login_failed_clears_when_only_a_trailing_newline_differs(monkeypatch):
    fake = FakeLoginHost(True, {"modem.pass": "pw\n", "modem.user": "user"}, {"modem_pass": "pw", "modem_user": "user"})
    assert run_op(monkeypatch, fake, operations.modem_login_not_failed) == []


def test_modem_login_not_failed_yields_nothing(monkeypatch):
    fake = FakeLoginHost(False, {"modem.pass": "pw"}, {"modem_pass": "pw"})
    assert run_op(monkeypatch, fake, operations.modem_login_not_failed) == []


def test_unresolved_yields_failing_command(monkeypatch):
    fake = FakeHost()
    result = run_op(monkeypatch, fake, operations.unresolved, "some reason here")
    assert_failing(result, "some reason here")
    assert fake.logs == ["some reason here"]
