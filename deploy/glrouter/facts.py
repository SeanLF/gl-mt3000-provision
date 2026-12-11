import shlex

from pyinfra.api import FactBase


def parse_uci_show(output):
    values = {}
    for line in output or []:
        if "=" not in line:
            continue
        key, raw = line.split("=", 1)
        raw = raw.strip()
        if len(raw) > 1 and raw[0] == raw[-1] and raw[0] in "'\"":
            raw = raw[1:-1].replace("'\\''", "'").replace('\\"', '"')
        values[key.strip()] = raw
    return values


class UciShow(FactBase):
    default = dict

    def requires_command(self, package):
        return "uci"

    def command(self, package):
        return f"[ -e /etc/config/{shlex.quote(package)} ] || exit 0; uci -q show {shlex.quote(package)}"

    def process(self, output):
        return parse_uci_show(output)
