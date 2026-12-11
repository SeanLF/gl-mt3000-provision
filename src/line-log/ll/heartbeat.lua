local sys = require "ll.sys"
local events = require "ll.events"

local M = {}

M.MAX_BODY = 20000

function M.run()
    local url_file = sys.dir .. "/hc.url"
    local offset_file = sys.dir .. "/hc.offset"
    local url = (sys.read_file(url_file) or ""):match("^%s*(%S+)")
    if not url then return end
    local log = sys.read_file(events.path()) or ""
    local offset = tonumber(sys.read_file(offset_file) or "") or 0
    if offset > #log then offset = 0 end
    local body = log:sub(offset + 1)
    if #body > M.MAX_BODY then body = "[...]\n" .. body:sub(-M.MAX_BODY) end
    local tmp = sys.tmp .. "/line-log.hc.body"
    sys.write_file(tmp, body)
    local ok = sys.execute("curl -fsS -m 15 --retry 2 -o /dev/null --data-binary @" .. sys.q(tmp) .. " " .. sys.q(url) .. " 2>/dev/null")
    sys.remove(tmp)
    if ok and #log ~= offset then
        sys.write_file(offset_file, tostring(#log))
    end
end

return M
