local sys = require "ll.sys"

local M = {}

function M.path()
    return sys.dir .. "/events.jsonl"
end

function M.legacy_path()
    return sys.dir .. "/events.log"
end

function M.now()
    return sys.date("%Y-%m-%dT%H:%M:%S%z")
end

local function cjson()
    return require "cjson"
end

local function normalize(ev)
    local cj = cjson()
    if ev.kind == "trace" then
        ev.hops = ev.hops or {}
        for _, hop in ipairs(ev.hops) do
            if hop.ip == nil then hop.ip = cj.null end
        end
        if #ev.hops == 0 and cj.array_mt then setmetatable(ev.hops, cj.array_mt) end
    elseif ev.kind == "loss" then
        ev.hosts = ev.hosts or {}
        if #ev.hosts == 0 and cj.array_mt then setmetatable(ev.hosts, cj.array_mt) end
    elseif ev.kind == "internet-down" then
        if ev.gateway == nil then ev.gateway = cj.null end
        if ev.gateway_answers == nil then ev.gateway_answers = false end
        if ev.modem == nil then ev.modem = cj.null end
        if ev.modem_answers == nil then ev.modem_answers = cj.null end
    elseif ev.kind == "internet" then
        if ev.after_s == nil then ev.after_s = cj.null end
        if ev.action == nil then ev.action = cj.null end
    end
    return ev
end

function M.encode(ev)
    ev.t = ev.t or M.now()
    return cjson().encode(normalize(ev))
end

local function denull(value, cj)
    if value == cj.null then return nil end
    if type(value) == "number" and value % 1 == 0 then return math.floor(value) end
    if type(value) == "table" then
        for k, v in pairs(value) do value[k] = denull(v, cj) end
    end
    return value
end

function M.decode(line)
    if not line or line == "" then return nil end
    local cj = cjson()
    local ok, data = pcall(cj.decode, line)
    if not ok or type(data) ~= "table" then return nil end
    return denull(data, cj)
end

function M.decode_lines(text)
    local out = {}
    for line in (text or ""):gmatch("[^\n]+") do
        local ev = M.decode(line)
        if ev then out[#out + 1] = ev end
    end
    return out
end

function M.append(ev)
    sys.append_file(M.path(), M.encode(ev) .. "\n")
end

local function one_line(s)
    return (tostring(s):gsub("[\r\n]+", " "))
end

local function answers_word(value)
    if value == true then return "answers" end
    if value == false then return "silent" end
    return "unknown"
end

function M.format(ev)
    local t = ev.t or "?"
    local kind = ev.kind or "?"
    local rest = ""
    if kind == "wan" then
        rest = ev.action or ""
    elseif kind == "loss" then
        local parts = {}
        for _, h in ipairs(ev.hosts or {}) do
            local label = ""
            if h.role == "modem" or h.role == "isp-gw" then label = " (" .. h.role .. ")" end
            parts[#parts + 1] = string.format("%s%s %s/%s", h.host, label, h.lost, h.sent)
        end
        rest = table.concat(parts, ", ")
        if rest ~= "" then rest = rest .. " lost" end
    elseif kind == "trace" then
        local parts = {}
        for _, hop in ipairs(ev.hops or {}) do
            parts[#parts + 1] = tostring(hop.n) .. " " .. (hop.ip or "*")
        end
        rest = tostring(ev.host) .. ": "
        if #parts == 0 then
            rest = rest .. "no output"
        else
            rest = rest .. table.concat(parts, ", ")
        end
    elseif kind == "internet-down" then
        rest = string.format("since %s; link up, lease up; gateway %s %s; modem %s %s; route: %s",
            ev.since or "?", ev.gateway or "-", answers_word(ev.gateway_answers),
            ev.modem or "-", answers_word(ev.modem_answers), ev.route or "")
    elseif kind == "internet-action" then
        rest = ev.action or ""
    elseif kind == "internet" then
        if ev.state == "still-down" then
            if ev.after_s ~= nil then
                rest = string.format("still down %ss after '%s'; not retrying this outage", ev.after_s, ev.action or "")
            else
                rest = string.format("still down (down since %s)", ev.since or "?")
            end
        else
            if ev.after_s ~= nil then
                rest = string.format("back %ss after '%s' (down since %s)", ev.after_s, ev.action or "", ev.since or "?")
            else
                rest = string.format("back (down since %s)", ev.since or "?")
            end
        end
    elseif kind == "modem-log" then
        rest = string.format("[%s] %s lvl%s %s", ev.modem_time or "", ev.id or "", ev.level or "", ev.text or "")
    elseif kind == "modem-boot" then
        rest = string.format("%s uptime=%s", ev.boot_epoch or "?", ev.uptime_s or "?")
    elseif kind == "modem-firmware" then
        rest = ev.firmware or ""
        if ev.was then rest = rest .. " (was " .. ev.was .. ")" end
    elseif kind == "legacy" then
        rest = ev.text or ""
    else
        rest = ev.msg or ev.text or ""
    end
    local line = t .. " " .. kind
    if rest ~= "" then line = line .. " " .. rest end
    return one_line(line)
end

return M
