import shlex

from glrouter import operations
from glrouter.facts import UciShow, parse_uci_show
from glrouter.operations import changed_keys, plan_commands


class FakeHost:
    def __init__(self, current):
        self.current = current
        self.logs = []
        self.noops = []

    def get_fact(self, cls, package=None):
        assert cls is UciShow
        return dict(self.current)

    def log(self, message):
        self.logs.append(message)

    def noop(self, description):
        self.noops.append(description)


def test_parse_simple_unquoted():
    output = ["firewall.@defaults[0].tcp_ecn=2", "firewall.modem_syslog=rule"]
    assert parse_uci_show(output) == {
        "firewall.@defaults[0].tcp_ecn": "2",
        "firewall.modem_syslog": "rule",
    }


def test_parse_quoted_value_with_spaces():
    output = ["pkg.sec.opt='hello world again'"]
    assert parse_uci_show(output) == {"pkg.sec.opt": "hello world again"}


def test_parse_value_with_double_quotes_inside_single_quotes():
    output = ["pkg.sec.opt='say \"hi\" now'"]
    assert parse_uci_show(output) == {"pkg.sec.opt": 'say "hi" now'}


def test_parse_value_with_escaped_single_quote():
    output = [r"pkg.sec.opt='it'\''s'"]
    assert parse_uci_show(output) == {"pkg.sec.opt": "it's"}


def test_parse_missing_package_is_empty_dict():
    assert parse_uci_show([]) == {}
    assert UciShow().process([]) == {}


def test_parse_skips_blank_and_noise_lines():
    output = ["", "no equals here", "pkg.sec.opt='1'"]
    assert parse_uci_show(output) == {"pkg.sec.opt": "1"}


def test_fact_command_quotes_package():
    command = UciShow().command("gl-dns-v2")
    assert command == f"uci -q show {shlex.quote('gl-dns-v2')} 2>/dev/null || true"


def test_changed_keys_reports_old_and_missing():
    current = {"pkg.sec.a": "1"}
    settings = {"pkg.sec.a": "2", "pkg.sec.b": "3"}
    assert changed_keys(current, settings) == [
        ("pkg.sec.a", "1", "2"),
        ("pkg.sec.b", None, "3"),
    ]
    assert changed_keys(current, {"pkg.sec.a": "1"}) == []
    assert changed_keys(None, {"pkg.sec.a": "1"}) == [("pkg.sec.a", None, "1")]


def test_plan_unchanged_yields_no_command():
    current = {"pkg.sec.a": "1", "pkg.sec.b": "two words"}
    settings = {"pkg.sec.a": "1", "pkg.sec.b": "two words"}
    assert plan_commands("pkg", current, settings) == []


def test_plan_missing_package_sets_each_key_and_commits_once():
    settings = {"pkg.sec.a": "1", "pkg.sec.b": "2"}
    assert plan_commands("pkg", {}, settings) == [
        "uci set pkg.sec.a=1",
        "uci set pkg.sec.b=2",
        "uci commit pkg",
    ]


def test_plan_quotes_value_with_spaces():
    commands = plan_commands("pkg", {}, {"pkg.sec.opt": "hello world"})
    assert commands[0] == "uci set 'pkg.sec.opt=hello world'"


def test_plan_quotes_value_with_single_quote():
    commands = plan_commands("pkg", {}, {"pkg.sec.opt": "it's"})
    assert commands[0] == "uci set 'pkg.sec.opt=it'\"'\"'s'"


def test_plan_quotes_value_with_double_quotes():
    commands = plan_commands("pkg", {}, {"pkg.sec.opt": 'say "hi"'})
    assert commands[0] == "uci set 'pkg.sec.opt=say \"hi\"'"


def test_plan_only_changed_keys_get_a_set_command():
    current = {"pkg.sec.a": "1", "pkg.sec.b": "old"}
    settings = {"pkg.sec.a": "1", "pkg.sec.b": "new"}
    assert plan_commands("pkg", current, settings) == [
        "uci set pkg.sec.b=new",
        "uci commit pkg",
    ]


def test_operation_unchanged_yields_no_command(monkeypatch):
    fake = FakeHost({"pkg.sec.a": "1"})
    monkeypatch.setattr(operations, "host", fake)
    result = list(operations.uci_ensure._inner("pkg", {"pkg.sec.a": "1"}))
    assert result == []
    assert fake.noops == ["uci pkg already matches"]


def test_operation_changed_sets_commits_and_logs_old_new(monkeypatch):
    fake = FakeHost({"pkg.sec.a": "old"})
    monkeypatch.setattr(operations, "host", fake)
    result = list(operations.uci_ensure._inner("pkg", {"pkg.sec.a": "new", "pkg.sec.b": "2"}))
    assert result == [
        "uci set pkg.sec.a=new",
        "uci set pkg.sec.b=2",
        "uci commit pkg",
    ]
    assert fake.logs == ["pkg.sec.a: old -> new", "pkg.sec.b: UNSET -> 2"]


def test_operation_missing_package(monkeypatch):
    fake = FakeHost({})
    monkeypatch.setattr(operations, "host", fake)
    result = list(operations.uci_ensure._inner("pkg", {"pkg.sec.a": "1"}))
    assert result == ["uci set pkg.sec.a=1", "uci commit pkg"]
