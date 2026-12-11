import importlib.util
import itertools
import sys
from pathlib import Path

INVENTORY_PY = Path(__file__).resolve().parent.parent / "inventories" / "parents.py"
_counter = itertools.count()


def load_parents(router, monkeypatch):
    if router is None:
        monkeypatch.delenv("ROUTER", raising=False)
    else:
        monkeypatch.setenv("ROUTER", router)
    name = f"parents_inventory_{next(_counter)}"
    spec = importlib.util.spec_from_file_location(name, INVENTORY_PY)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module.parents


def test_default_router(monkeypatch):
    assert load_parents(None, monkeypatch) == [
        ("192.168.8.1", {"ssh_user": "root", "ssh_file_transfer_protocol": "scp"})
    ]


def test_bare_host_defaults_user_root(monkeypatch):
    assert load_parents("10.0.0.2", monkeypatch) == [
        ("10.0.0.2", {"ssh_user": "root", "ssh_file_transfer_protocol": "scp"})
    ]


def test_user_at_host(monkeypatch):
    assert load_parents("alice@10.0.0.3", monkeypatch) == [
        ("10.0.0.3", {"ssh_user": "alice", "ssh_file_transfer_protocol": "scp"})
    ]


def test_root_at_host(monkeypatch):
    assert load_parents("root@100.64.0.1", monkeypatch) == [
        ("100.64.0.1", {"ssh_user": "root", "ssh_file_transfer_protocol": "scp"})
    ]
