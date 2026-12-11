import os
import sys
import tomllib
from pathlib import Path

__all__ = ["hc_url", "modem_mac", "modem_pass", "modem_user", "nextdns_id"]


def _load(directory, filename, keys, missing):
    path = directory / filename
    if not path.is_file():
        missing.append(filename)
        return {}
    try:
        with path.open("rb") as f:
            data = tomllib.load(f)
    except (OSError, tomllib.TOMLDecodeError):
        missing.append(f"{filename} (unreadable)")
        return {}
    values = {}
    for key in keys:
        if data.get(key) is None:
            missing.append(f"{filename}: {key}")
        else:
            values[key] = str(data[key])
    return values


_missing = []
_private_dir = Path(os.environ.get("PRIVATE_DIR") or Path(__file__).resolve().parents[2] / "private")
_data = {
    **_load(_private_dir, "parents.toml", ("modem_user", "modem_pass", "modem_mac"), _missing),
    **_load(_private_dir, "secrets.toml", ("hc_url", "nextdns_id"), _missing),
}
if _missing and os.environ.get("ALLOW_MISSING_SITE") != "1":
    raise RuntimeError(
        f"site data missing at {_private_dir}: {', '.join(_missing)} "
        "(set ALLOW_MISSING_SITE=1 to run with that part unmanaged)"
    )
if _missing:
    print(f"warning: site data missing, leaving unmanaged: {', '.join(_missing)}", file=sys.stderr)
modem_user = _data.get("modem_user")
modem_pass = _data.get("modem_pass")
modem_mac = _data.get("modem_mac")
hc_url = _data.get("hc_url")
nextdns_id = _data.get("nextdns_id")
