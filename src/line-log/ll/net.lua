local sys = require "ll.sys"

local M = {}

local function sh_ok(cmd)
    return sys.execute(cmd .. " >/dev/null 2>&1") == true
end

local function sh_out(cmd)
    return (sys.popen_read(cmd .. " 2>/dev/null"):gsub("%s+$", ""))
end

function M.ping(host)
    return sh_ok("ping -c 1 -W 2 -I eth0 " .. sys.q(host))
end

function M.internet_ok(targets)
    for _, t in ipairs(targets) do
        if M.ping(t) then return true end
    end
    return false
end

function M.wan_gateway()
    return sh_out("ifstatus wan | jsonfilter -e '@.route[@.target=\"0.0.0.0\"].nexthop'")
end

function M.wan_up()
    return sh_out("ifstatus wan | jsonfilter -e @.up") == "true"
end

function M.wan_address()
    return sh_out("ifstatus wan | jsonfilter -e '@[\"ipv4-address\"][0].address'")
end

function M.default_route()
    return sh_out("ip route show default")
end

function M.parse_neigh(text)
    return (text or ""):match("lladdr%s+(%S+)")
end

function M.gateway_mac(gw)
    if not gw or gw == "" then return nil end
    return M.parse_neigh(sh_out("ip neigh show " .. sys.q(gw) .. " dev eth0"))
end

function M.mac_matches(expected, actual)
    if not expected or not actual then return false end
    return expected:lower() == actual:lower()
end

local function gateway_and_expected()
    local gw = M.wan_gateway()
    if gw == "" then return nil end
    local expected = ((sys.read_file(sys.dir .. "/modem.mac") or ""):gsub("^%s+", ""):gsub("%s+$", ""))
    if expected == "" then return nil end
    return gw, expected
end

function M.modem_address()
    local gw, expected = gateway_and_expected()
    if gw and M.mac_matches(expected, M.gateway_mac(gw)) then return gw end
    return nil
end

function M.modem_gate_state()
    local gw, expected = gateway_and_expected()
    if not gw then return "unknown", nil end
    local actual = M.gateway_mac(gw)
    if actual == nil then return "no-lladdr", gw end
    if M.mac_matches(expected, actual) then return "match", gw end
    return "different", gw
end

function M.ping_modem_address()
    local gw, expected = gateway_and_expected()
    if not gw then return nil end
    local actual = M.gateway_mac(gw)
    if actual == nil or M.mac_matches(expected, actual) then return gw end
    return nil
end

function M.isp_gateway()
    local cache = sys.tmp .. "/line-log.isp-gw"
    local at, ip = (sys.read_file(cache) or ""):match("^(%d+) (%S+)")
    if ip and sys.time() - tonumber(at) < 3600 then return ip end
    local hop = sh_out("traceroute -n -f 2 -m 2 -q 1 -w 2 -i eth0 1.1.1.1"):match("\n%s*2%s+(%d+%.%d+%.%d+%.%d+)")
    if hop then
        pcall(sys.write_file, cache, sys.time() .. " " .. hop)
        return hop
    end
    return ip
end

return M
