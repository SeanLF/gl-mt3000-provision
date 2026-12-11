local sys = require "ll.sys"
local events = require "ll.events"

local M = {}

function M.parse(output)
    local hops = {}
    for n, rest in (output or ""):gmatch("\n%s*(%d+)%s+([^\n]*)") do
        hops[#hops + 1] = n .. " " .. (rest:match("^(%d+%.%d+%.%d+%.%d+)") or "*")
    end
    return hops
end

function M.format(output)
    local hops = M.parse(output)
    if #hops == 0 then return "no output" end
    return table.concat(hops, ", ")
end

function M.run(hosts, labels)
    local cmds, far = {}, {}
    for _, h in ipairs(hosts) do
        if not labels[h] then
            far[#far + 1] = h
            cmds[#cmds + 1] = string.format("traceroute -n -q 1 -w 1 -m 10 -i eth0 %s > %s/line-log.trace.%d 2>&1 &", sys.q(h), sys.tmp, #far)
        end
    end
    sys.execute(table.concat(cmds, " ") .. " wait")
    for i, h in ipairs(far) do
        local path = sys.tmp .. "/line-log.trace." .. i
        local out = sys.read_file(path) or ""
        sys.remove(path)
        events.append("trace", string.format("%s: %s", h, M.format(out)))
    end
    return far
end

return M
