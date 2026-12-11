import importlib.util
import itertools
import sys
from pathlib import Path

import pytest

PARENTS_PY = Path(__file__).resolve().parent.parent / "group_data" / "parents.py"
_counter = itertools.count()


def load_parents(private_dir=None, monkeypatch=None):
    if private_dir is not None and monkeypatch is not None:
        monkeypatch.setenv("PRIVATE_DIR", str(private_dir))
    name = f"parents_group_data_{next(_counter)}"
    spec = importlib.util.spec_from_file_location(name, PARENTS_PY)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def write_parents(tmp_path, body):
    (tmp_path / "parents.toml").write_text(body)


def write_secrets(tmp_path, body):
    (tmp_path / "secrets.toml").write_text(body)


def test_missing_files_raise_with_path(tmp_path, monkeypatch):
    with pytest.raises(RuntimeError) as error:
        load_parents(tmp_path, monkeypatch)
    message = str(error.value)
    assert str(tmp_path) in message
    assert "parents.toml" in message
    assert "secrets.toml" in message


def test_missing_files_unmanaged_with_one_warning_when_allowed(tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("ALLOW_MISSING_SITE", "1")
    module = load_parents(tmp_path, monkeypatch)
    assert module.modem_user is None
    assert module.modem_pass is None
    assert module.modem_mac is None
    assert module.hc_url is None
    assert module.nextdns_id is None
    err = capsys.readouterr().err
    assert err.count("\n") == 1
    assert "parents.toml" in err
    assert "secrets.toml" in err


def test_missing_keys_raise_with_path_and_key_names(tmp_path, monkeypatch):
    write_parents(tmp_path, 'modem_user = "user"\n')
    write_secrets(tmp_path, 'hc_url = "https://example.invalid/ping"\nnextdns_id = "abc123"\n')
    with pytest.raises(RuntimeError) as error:
        load_parents(tmp_path, monkeypatch)
    message = str(error.value)
    assert str(tmp_path) in message
    assert "parents.toml: modem_pass" in message
    assert "parents.toml: modem_mac" in message


def test_missing_keys_leave_only_those_names_none_when_allowed(tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("ALLOW_MISSING_SITE", "1")
    write_parents(tmp_path, 'modem_user = "user"\n')
    write_secrets(tmp_path, 'hc_url = "https://example.invalid/ping"\nnextdns_id = "abc123"\n')
    module = load_parents(tmp_path, monkeypatch)
    assert module.modem_user == "user"
    assert module.modem_pass is None
    assert module.modem_mac is None
    assert module.hc_url == "https://example.invalid/ping"
    assert module.nextdns_id == "abc123"
    err = capsys.readouterr().err
    assert err.count("\n") == 1
    assert "parents.toml: modem_pass" in err
    assert "parents.toml: modem_mac" in err
    assert "hc_url" not in err


def test_complete_files_load_without_warning(tmp_path, monkeypatch, capsys):
    write_parents(
        tmp_path,
        'modem_user = "user"\nmodem_pass = "secretpw"\nmodem_mac = "AA:BB:CC:DD:EE:FF"\n',
    )
    write_secrets(
        tmp_path,
        'hc_url = "https://example.invalid/ping"\nnextdns_id = "abc123"\n',
    )
    module = load_parents(tmp_path, monkeypatch)
    assert module.modem_user == "user"
    assert module.modem_pass == "secretpw"
    assert module.modem_mac == "AA:BB:CC:DD:EE:FF"
    assert module.hc_url == "https://example.invalid/ping"
    assert module.nextdns_id == "abc123"
    assert capsys.readouterr().err == ""


def test_empty_string_value_counts_as_present(tmp_path, monkeypatch, capsys):
    write_parents(
        tmp_path,
        'modem_user = "user"\nmodem_pass = ""\nmodem_mac = "AA:BB:CC:DD:EE:FF"\n',
    )
    write_secrets(tmp_path, 'hc_url = "https://example.invalid/ping"\nnextdns_id = "x"\n')
    module = load_parents(tmp_path, monkeypatch)
    assert module.modem_pass == ""
    assert capsys.readouterr().err == ""


def test_non_string_value_is_coerced_to_string(tmp_path, monkeypatch):
    write_parents(
        tmp_path,
        'modem_user = "user"\nmodem_pass = "pw"\nmodem_mac = "AA:BB:CC:DD:EE:FF"\n',
    )
    write_secrets(tmp_path, 'hc_url = "https://example.invalid/ping"\nnextdns_id = 12345\n')
    module = load_parents(tmp_path, monkeypatch)
    assert module.nextdns_id == "12345"
