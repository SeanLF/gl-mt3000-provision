local sys = require "ll.sys"

local M = {}

function M.path()
    return sys.dir .. "/events.log"
end

function M.append(kind, msg)
    sys.append_file(M.path(), sys.date("%Y-%m-%dT%H:%M:%S%z") .. " " .. kind .. " " .. msg .. "\n")
end

return M
