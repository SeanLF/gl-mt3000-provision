import os

_router = os.environ.get("ROUTER", "192.168.8.1")
_user, _at, _host = _router.rpartition("@")
parents = [(_host if _at else _router, {"ssh_user": _user or "root", "ssh_file_transfer_protocol": "scp"})]
