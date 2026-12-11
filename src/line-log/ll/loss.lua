local sys = require "ll.sys"
local events = require "ll.events"
local net = require "ll.net"
local trace = require "ll.trace"

local M = {}

function M.parse_ping(output, default_sent)
    local sent, got = (output or ""):match("(%d+) packets transmitted, (%d+) packets received")
    return tonumber(sent) or default_sent, tonumber(got) or 0
end

function M.summarize(entries)
    local hosts = {}
    local lost_any = false
    local far_all_down, isp_up, nfar = true, true, 0
    local far_hosts = {}
    for _, e in ipairs(entries) do
        local sent, got = e.sent, e.got
        local lost = sent - got
        if got < sent then lost_any = true end
        local role = e.role or "far"
        hosts[#hosts + 1] = { host = e.host, role = role, lost = lost, sent = sent }
        if role == "far" then
            nfar = nfar + 1
            far_hosts[#far_hosts + 1] = e.host
            if lost * 2 < sent then far_all_down = false end
        else
            if lost * 4 > sent then isp_up = false end
        end
    end
    return {
        hosts = hosts,
        far_hosts = far_hosts,
        lost_any = lost_any,
        far_all_down = far_all_down,
        isp_up = isp_up,
        nfar = nfar,
        trace = far_all_down and isp_up and nfar > 0,
    }
end

function M.sample(modem_host)
    local specs = {}
    local gw = net.wan_gateway()
    if gw ~= "" then
        local role = "isp-gw"
        if modem_host and gw == modem_host then role = "modem" end
        specs[#specs + 1] = { host = gw, role = role }
    end
    if modem_host and gw == modem_host then
        local isp = net.isp_gateway()
        if isp and isp ~= gw then specs[#specs + 1] = { host = isp, role = "isp-gw" } end
    end
    for h in (sys.getenv("LINE_LOG_LOSS_HOSTS") or "1.1.1.1 8.8.8.8"):gmatch("%S+") do
        specs[#specs + 1] = { host = h, role = "far" }
    end
    local count = tonumber(sys.getenv("LINE_LOG_LOSS_COUNT")) or 22
    local cmds = {}
    for i, sp in ipairs(specs) do
        cmds[i] = string.format("ping -q -c %d -i 2 -W 1 -I eth0 %s > %s/line-log.loss.%d 2>&1 &", count, sys.q(sp.host), sys.tmp, i)
    end
    sys.execute(table.concat(cmds, " ") .. " wait")
    local entries = {}
    for i, sp in ipairs(specs) do
        local path = sys.tmp .. "/line-log.loss." .. i
        local out = sys.read_file(path) or ""
        sys.remove(path)
        local sent, got = M.parse_ping(out, count)
        entries[#entries + 1] = { host = sp.host, role = sp.role, sent = sent, got = got }
    end
    local summary = M.summarize(entries)
    if summary.lost_any then events.append({ kind = "loss", hosts = summary.hosts }) end
    if summary.trace then trace.run(summary.far_hosts) end
    return summary
end

return M
