local sys = require "ll.sys"
local events = require "ll.events"

local M = {}

M.MAX_BODY = 20000

function M.run()
    local url_file = sys.dir .. "/hc.url"
    local offset_file = sys.dir .. "/hc.offset"
    local url = (sys.read_file(url_file) or ""):match("^%s*(%S+)")
    if not url then return end
    local offset = tonumber(sys.read_file(offset_file) or "") or 0
    local f = sys.open_read(events.path())
    local endpos = 0
    if f then endpos = f:seek("end") or 0 end
    if offset > endpos then offset = 0 end
    local content = ""
    if f then
        f:seek("set", offset)
        content = f:read("a") or ""
        f:close()
    end
    local new_end = endpos
    if content ~= "" and content:sub(-1) ~= "\n" then
        local cut = content:match("^(.*\n)")
        if cut then
            content = cut
            new_end = offset + #cut
        else
            content = ""
            new_end = offset
        end
    end
    local parts = {}
    for line in content:gmatch("[^\n]+") do
        local ev = events.decode(line)
        if ev then
            parts[#parts + 1] = events.format(ev)
        else
            parts[#parts + 1] = line:gsub("\r", "")
        end
    end
    local body = ""
    if #parts > 0 then body = table.concat(parts, "\n") .. "\n" end
    if #body > M.MAX_BODY then body = "[...]\n" .. body:sub(-M.MAX_BODY) end
    local tmp = sys.tmp .. "/line-log.hc.body"
    sys.write_file(tmp, body)
    local ok = sys.execute("curl -fsS -m 15 --retry 2 -o /dev/null --data-binary @" .. sys.q(tmp) .. " " .. sys.q(url) .. " 2>/dev/null")
    sys.remove(tmp)
    if ok and new_end ~= offset then
        sys.write_file(offset_file, tostring(new_end))
    end
end

return M
