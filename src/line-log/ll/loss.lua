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
    local parts = {}
    local lost_any = false
    local far_all_down, isp_up, nfar = true, true, 0
    for _, e in ipairs(entries) do
        local sent, got = e.sent, e.got
        local lost = sent - got
        if got < sent then lost_any = true end
        parts[#parts + 1] = string.format("%s%s %d/%d", e.host, e.label or "", lost, sent)
        if e.label then
            if lost * 4 > sent then isp_up = false end
        else
            nfar = nfar + 1
            if lost * 2 < sent then far_all_down = false end
        end
    end
    local result = {
        parts = parts,
        lost_any = lost_any,
        far_all_down = far_all_down,
        isp_up = isp_up,
        nfar = nfar,
        trace = far_all_down and isp_up and nfar > 0,
    }
    if lost_any then
        result.line = table.concat(parts, ", ") .. " lost"
    end
    return result
end

function M.sample(modem_host)
    local hosts, labels = {}, {}
    local gw = net.wan_gateway()
    if gw ~= "" then hosts[#hosts + 1] = gw end
    if gw == modem_host then
        labels[gw] = " (modem)"
        local isp = net.isp_gateway()
        if isp then
            hosts[#hosts + 1] = isp
            labels[isp] = " (isp-gw)"
        end
    elseif gw ~= "" then
        labels[gw] = " (isp-gw)"
    end
    for h in (sys.getenv("LINE_LOG_LOSS_HOSTS") or "1.1.1.1 8.8.8.8"):gmatch("%S+") do
        hosts[#hosts + 1] = h
    end
    local count = tonumber(sys.getenv("LINE_LOG_LOSS_COUNT")) or 22
    local cmds = {}
    for i, h in ipairs(hosts) do
        cmds[i] = string.format("ping -q -c %d -i 2 -W 1 -I eth0 %s > %s/line-log.loss.%d 2>&1 &", count, sys.q(h), sys.tmp, i)
    end
    sys.execute(table.concat(cmds, " ") .. " wait")
    local entries = {}
    for i, h in ipairs(hosts) do
        local path = sys.tmp .. "/line-log.loss." .. i
        local out = sys.read_file(path) or ""
        sys.remove(path)
        local sent, got = M.parse_ping(out, count)
        entries[#entries + 1] = { host = h, label = labels[h], sent = sent, got = got }
    end
    local summary = M.summarize(entries)
    if summary.lost_any then events.append("loss", summary.line) end
    if summary.trace then trace.run(hosts, labels) end
    return summary
end

return M
