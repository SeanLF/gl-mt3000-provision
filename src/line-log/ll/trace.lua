local sys = require "ll.sys"
local events = require "ll.events"

local M = {}

function M.parse(output)
    local hops = {}
    for n, rest in (output or ""):gmatch("\n%s*(%d+)%s+([^\n]*)") do
        hops[#hops + 1] = { n = tonumber(n), ip = rest:match("^(%d+%.%d+%.%d+%.%d+)") }
    end
    return hops
end

function M.last_answering(hops)
    local last = nil
    for _, hop in ipairs(hops or {}) do
        if hop.ip then last = hop end
    end
    return last
end

function M.format(output)
    local hops = M.parse(output)
    if #hops == 0 then return "no output" end
    local parts = {}
    for _, hop in ipairs(hops) do
        parts[#parts + 1] = hop.n .. " " .. (hop.ip or "*")
    end
    return table.concat(parts, ", ")
end

function M.run(far_hosts)
    local cmds = {}
    for i, h in ipairs(far_hosts or {}) do
        cmds[i] = string.format("traceroute -n -q 1 -w 1 -m 10 -i eth0 %s > %s/line-log.trace.%d 2>&1 &", sys.q(h), sys.tmp, i)
    end
    if #cmds > 0 then sys.execute(table.concat(cmds, " ") .. " wait") end
    for i, h in ipairs(far_hosts or {}) do
        local path = sys.tmp .. "/line-log.trace." .. i
        local out = sys.read_file(path) or ""
        sys.remove(path)
        events.append({ kind = "trace", host = h, hops = M.parse(out) })
    end
    return far_hosts
end

return M
