local M = {}

local msg_kinds = {
    ["modem-unreachable"] = true,
    ["modem-reachable"] = true,
    ["modem-api-error"] = true,
    ["modem-login-failed"] = true,
    ["modem-remotelog"] = true,
    note = true,
}

local function fallback(t, line)
    local ev = { kind = "legacy", text = line }
    if t then ev.t = t end
    return ev
end

local function parse_loss(t, rest)
    rest = rest:gsub("%s+lost$", "")
    local hosts = {}
    for entry in (rest .. ", "):gmatch("(.-),%s+") do
        local host, role, lost, sent = entry:match("^(%S+)%s+%(([%a%-]+)%)%s+(%d+)/(%d+)$")
        if not host then
            host, lost, sent = entry:match("^(%S+)%s+(%d+)/(%d+)$")
            role = "far"
        end
        if not host then return nil end
        if role ~= "modem" and role ~= "isp-gw" then role = "far" end
        hosts[#hosts + 1] = { host = host, role = role, lost = tonumber(lost), sent = tonumber(sent) }
    end
    if #hosts == 0 then return nil end
    return { t = t, kind = "loss", hosts = hosts }
end

local function parse_trace(t, rest)
    local host, tail = rest:match("^([^:]+):%s+(.*)$")
    if not host then return nil end
    local hops = {}
    if tail ~= "no output" then
        for entry in (tail .. ", "):gmatch("(.-),%s+") do
            local n, ip = entry:match("^(%d+)%s+(%S+)$")
            if not n then return nil end
            hops[#hops + 1] = { n = tonumber(n), ip = (ip ~= "*" and ip or nil) }
        end
    end
    return { t = t, kind = "trace", host = host, hops = hops }
end

local function word_answers(word)
    if word == "answers" then return true end
    if word == "silent" then return false end
    return nil
end

local function host_or_nil(token)
    if token == nil or token == "" or token == "-" or token == "?" then return nil end
    return token
end

local function parse_internet_down(t, rest)
    local since, gw, gwa, modem, ma, route = rest:match(
        "^since (%S+); link up, lease up; gateway (%S*) (%a+); modem (%S*) (%a+); route: (.*)$")
    if not since then return nil end
    return {
        t = t, kind = "internet-down", since = since,
        gateway = host_or_nil(gw), gateway_answers = word_answers(gwa),
        modem = host_or_nil(modem), modem_answers = word_answers(ma), route = route,
    }
end

local function parse_internet(t, rest)
    local after, action, since = rest:match("^back (%d+)s after '(.+)' %(down since (%S+)%)$")
    if after then
        return { t = t, kind = "internet", state = "back", since = since, after_s = tonumber(after), action = action }
    end
    since = rest:match("^back %(down since (%S+)%)$")
    if since then
        return { t = t, kind = "internet", state = "back", since = since }
    end
    after, action = rest:match("^still down (%d+)s after '(.+)'; not retrying this outage$")
    if after then
        return { t = t, kind = "internet", state = "still-down", after_s = tonumber(after), action = action }
    end
    return nil
end

function M.parse_line(line)
    if not line or line == "" then return nil end
    line = line:gsub("\r$", "")
    local t, kind, rest = line:match("^([^ ]+) ([^ ]+) (.*)$")
    if not t then return fallback(nil, line) end
    if not t:match("^%d%d%d%d%-%d%d%-%d%dT") then return fallback(nil, line) end
    if kind == "wan" then
        return { t = t, kind = "wan", action = rest }
    elseif kind == "loss" then
        return parse_loss(t, rest) or fallback(t, line)
    elseif kind == "trace" then
        return parse_trace(t, rest) or fallback(t, line)
    elseif kind == "internet-down" then
        return parse_internet_down(t, rest) or fallback(t, line)
    elseif kind == "internet-action" then
        return { t = t, kind = "internet-action", action = rest }
    elseif kind == "internet" then
        return parse_internet(t, rest) or fallback(t, line)
    elseif kind == "modem-log" then
        local mtime, id, level, text = rest:match("^%[(.-)%]%s+(%S+)%s+lvl(%S+)%s+(.*)$")
        if not mtime then
            mtime, id, level = rest:match("^%[(.-)%]%s+(%S+)%s+lvl(%S+)%s*$")
            text = ""
        end
        if not mtime then return fallback(t, line) end
        return { t = t, kind = "modem-log", modem_time = mtime, id = id, level = level, text = text }
    elseif kind == "modem-boot" then
        local epoch, uptime = rest:match("^(%d+) %([^)]*%) uptime=(%d+)$")
        if not epoch then epoch, uptime = rest:match("^(%d+) uptime=(%d+)$") end
        if not epoch then return fallback(t, line) end
        return { t = t, kind = "modem-boot", boot_epoch = tonumber(epoch), uptime_s = tonumber(uptime) }
    elseif kind == "modem-firmware" then
        local fw, was = rest:match("^(%S+)%s+%(was (%S+)%)$")
        if fw then return { t = t, kind = "modem-firmware", firmware = fw, was = was } end
        return { t = t, kind = "modem-firmware", firmware = rest }
    elseif msg_kinds[kind] then
        return { t = t, kind = kind, msg = rest }
    end
    return fallback(t, line)
end

function M.parse_text(text)
    local out = {}
    for line in (text or ""):gmatch("[^\n]+") do
        local ev = M.parse_line(line)
        if ev then out[#out + 1] = ev end
    end
    return out
end

return M
