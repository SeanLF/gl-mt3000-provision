local sys = require "ll.sys"
local events = require "ll.events"
local net = require "ll.net"

local M = {}

function M.pbkdf2_hex(pass, salt, iter, len)
    local hmac = require "eco.hash.hmac"
    local sha256 = require "eco.hash.sha256"
    local u = hmac.sum(sha256, pass, salt .. "\0\0\0\1")
    local t = { u:byte(1, -1) }
    for _ = 2, iter do
        u = hmac.sum(sha256, pass, u)
        for i = 1, #t do t[i] = t[i] ~ u:byte(i) end
    end
    local hex = string.char(table.unpack(t)):gsub(".", function(c) return string.format("%02x", c:byte()) end)
    return hex:sub(1, len * 2)
end

function M.final_password(pass, salt, saltwebui, hash)
    if salt == "none" then return pass end
    local h = hash or M.pbkdf2_hex
    return h(h(pass, salt, 1000, 16), saltwebui, 1000, 16)
end

function M.cookie_token(jar_text)
    for line in (jar_text or ""):gmatch("[^\n]+") do
        local token = line:match("\tauth\t(%S+)$")
        if token then return token end
    end
end

function M.request(modem_host, jar, path, form, timeout)
    local cjson = require "cjson.safe"
    local cmd = { "curl -s --max-time", timeout or 20, "-b", jar, "-c", jar,
        "-H", sys.q("Referer: http://" .. modem_host .. "/"), "-H", sys.q("Origin: http://" .. modem_host),
        "-H", sys.q("Accept: application/json"), "-H", sys.q("X-Requested-With: XMLHttpRequest") }
    local token = M.cookie_token(sys.read_file(jar) or "")
    if token then cmd[#cmd + 1] = "-H " .. sys.q("X-CSRF-TOKEN: " .. token) end
    if form then
        local parts = {}
        for k, v in pairs(form) do parts[#parts + 1] = k .. "=" .. v end
        cmd[#cmd + 1] = "--data " .. sys.q(table.concat(parts, "&"))
    end
    cmd[#cmd + 1] = sys.q("http://" .. modem_host .. path)
    local body = sys.popen_read(table.concat(cmd, " "))
    if not body or body == "" then return nil, "no response" end
    local data = cjson.decode(body)
    if not data then return nil, "bad json" end
    return data
end

local function ensure_remote_log(modem_host, jar)
    local want = net.wan_address()
    if want == "" then return end
    local r = M.request(modem_host, jar, "/api/v1/remotelog")
    local d = r and r.data
    if not d then return end
    if d.enable == "true" and d.host == want and d.port == "514" then return end
    local res = M.request(modem_host, jar, "/api/v1/remotelog", { enable = "true", level = "255", module = "3",
        host = want, port = "514" })
    events.append({ kind = "modem-remotelog", msg = string.format("set to %s:%s (was enable=%s %s:%s)%s", want, "514",
        tostring(d.enable), tostring(d.host), tostring(d.port),
        (res and res.error == "ok") and "" or " - modem did not confirm") })
end

function M.step(state, obs)
    if state.phase == "init" then
        if obs.login_failed then
            return { phase = "done", down = state.down or false, login_failed = true }, {}
        end
        if not obs.salts or not obs.salts.salt then
            local actions = {}
            if not state.down then
                actions = {
                    { type = "log", kind = "modem-unreachable", msg = obs.err or "no salt" },
                    { type = "create_down" },
                }
            end
            return { phase = "done", down = true }, actions
        end
        local actions = {}
        if state.down then
            actions = {
                { type = "clear_down" },
                { type = "log", kind = "modem-reachable", msg = "" },
            }
        end
        if obs.salts.salt == "none" and obs.pass ~= "" then
            actions[#actions + 1] = { type = "log", kind = "modem-api-error",
                msg = "modem offers plaintext login for a non-blank password; refusing to send it" }
            return { phase = "done", down = false }, actions
        end
        actions[#actions + 1] = { type = "request_login" }
        return { phase = "want_login", down = false, salt = obs.salts.salt,
            saltwebui = obs.salts.saltwebui, pass = obs.pass }, actions
    elseif state.phase == "want_login" then
        if not obs.login then
            return { phase = "done", down = true }, {
                { type = "log", kind = "modem-unreachable", msg = obs.err },
                { type = "create_down" },
            }
        end
        if obs.login.message ~= "MSG_LOGIN_0" then
            return { phase = "done", down = false, login_failed = true }, {
                { type = "log", kind = "modem-login-failed",
                    msg = "stopping until mise run apply resets " .. obs.login_failed_path },
                { type = "create_login_failed" },
            }
        end
        return { phase = "logged_in", down = false }, {}
    end
    return state, {}
end

local function modem_time_of(raw)
    local t = (raw or ""):gsub("%s+$", "")
    if t ~= "" and not t:match("UTC$") then t = t .. " UTC" end
    return t
end

local function log_key(mtime, id, level, text)
    return table.concat({ mtime or "", tostring(id or ""), tostring(level or ""), ((text or ""):gsub("\n", " ")) }, "\0")
end

local function bare_firmware(value)
    if not value then return nil end
    return value:match("^(.-) %(was .-%)$") or value
end

function M.plan_entries(obs)
    local seen, last_boot, last_fw = {}, nil, nil
    for line in (obs.events_text or ""):gmatch("[^\n]+") do
        local mtime, id, level, text = line:match("^%S+ modem%-log %[(.-)%] (%S+) lvl(%S+) (.*)$")
        if mtime then seen[log_key(mtime, id, level, text)] = true end
        last_boot = tonumber(line:match("^%S+ modem%-boot (%d+)")) or last_boot
        local legacy_fw = line:match("^%S+ modem%-firmware (.*)$")
        if legacy_fw then last_fw = bare_firmware(legacy_fw) or last_fw end
    end
    for _, ev in ipairs(obs.events or {}) do
        if ev.kind == "modem-log" then
            seen[log_key(ev.modem_time, ev.id, ev.level, ev.text)] = true
        elseif ev.kind == "modem-boot" and ev.boot_epoch then
            last_boot = ev.boot_epoch
        elseif ev.kind == "modem-firmware" and ev.firmware then
            last_fw = bare_firmware(ev.firmware) or last_fw
        end
    end
    local planned = {}
    local fw = obs.firmware
    if fw and fw ~= "" and fw ~= "NA" and fw ~= last_fw then
        planned[#planned + 1] = { kind = "modem-firmware", firmware = fw, was = last_fw }
    end
    if obs.boot then
        if not last_boot or math.abs(obs.boot - tonumber(last_boot)) > 120 then
            planned[#planned + 1] = { kind = "modem-boot", boot_epoch = obs.boot, uptime_s = obs.uptime }
        end
    end
    local data = obs.data or {}
    for _, e in ipairs(data.LogTbl or {}) do
        local mtime = modem_time_of(e.time)
        local text = e.text or ""
        local key = log_key(mtime, e.id, e.level, text)
        if not seen[key] then
            planned[#planned + 1] = { kind = "modem-log", modem_time = mtime,
                id = tostring(e.id), level = tostring(e.level), text = text }
            seen[key] = true
        end
    end
    return planned
end

function M.poll_reachability()
    local down_flag = sys.tmp .. "/line-log.modem-down"
    local state = { phase = "init", down = sys.read_file(down_flag) ~= nil }
    local _, actions = M.step(state, { salts = nil, err = "no response" })
    for _, a in ipairs(actions) do
        if a.type == "log" then
            local ev = {}
            for k, v in pairs(a) do
                if k ~= "type" then ev[k] = v end
            end
            events.append(ev)
        elseif a.type == "create_down" then
            sys.write_file(down_flag, "")
        elseif a.type == "clear_down" then
            sys.remove(down_flag)
        end
    end
end

function M.poll(modem_host)
    if not modem_host then return end
    local jar = sys.tmp .. "/line-log.cookies"
    local down_flag = sys.tmp .. "/line-log.modem-down"
    local login_failed_path = sys.dir .. "/login-failed"
    local pass_file = sys.dir .. "/modem.pass"
    local user_file = sys.dir .. "/modem.user"
    local state = { phase = "init", down = sys.read_file(down_flag) ~= nil }
    local user
    local function execute(actions)
        local follow
        for _, a in ipairs(actions) do
            if a.type == "log" then
                local ev = {}
                for k, v in pairs(a) do
                    if k ~= "type" then ev[k] = v end
                end
                events.append(ev)
            elseif a.type == "create_down" then
                sys.write_file(down_flag, "")
            elseif a.type == "clear_down" then
                sys.remove(down_flag)
            elseif a.type == "create_login_failed" then
                sys.write_file(login_failed_path, "")
            elseif a.type == "request_login" then
                local final = M.final_password(state.pass, state.salt, state.saltwebui)
                local login, lerr = M.request(modem_host, jar, "/api/v1/session/login",
                    { username = user, password = final })
                follow = { login = login, err = lerr, login_failed_path = login_failed_path }
            end
        end
        return follow
    end
    if sys.read_file(login_failed_path) then
        local actions
        state, actions = M.step(state, { login_failed = true })
        execute(actions)
        return
    end
    local pass = sys.read_file(pass_file)
    if not pass then
        sys.write_err("line-log: " .. pass_file .. " missing\n")
        sys.exit(1)
    end
    pass = pass:gsub("%s+$", "")
    user = (sys.read_file(user_file) or "user"):gsub("%s+$", "")
    sys.remove(jar)
    local salts, err = M.request(modem_host, jar, "/api/v1/session/login",
        { username = user, password = "seeksalthash" })
    local actions
    state, actions = M.step(state, { salts = salts, err = err, pass = pass,
        login_failed_path = login_failed_path })
    local follow = execute(actions)
    if state.phase == "done" then return end
    state, actions = M.step(state, follow)
    execute(actions)
    if state.phase == "done" then return end
    M.request(modem_host, jar, "/api/v1/session/menu")
    ensure_remote_log(modem_host, jar)
    local m = M.request(modem_host, jar, "/api/v1/modem", nil, 90)
    local system_resp = M.request(modem_host, jar, "/api/v1/system", nil, 90)
    M.request(modem_host, jar, "/api/v1/session/logout", {})
    local d = m and m.data
    if not d then
        events.append({ kind = "modem-api-error", msg = "no data from /api/v1/modem" })
        return
    end
    local uptime = tonumber(d.UpTime)
    local boot
    if uptime then boot = sys.time() - uptime end
    local fw = system_resp and system_resp.data and system_resp.data.FirmwareName
    local planned = M.plan_entries({
        events = events.decode_lines(sys.read_file(events.path()) or ""),
        events_text = sys.read_file(events.legacy_path()) or "",
        data = d,
        firmware = fw,
        boot = boot,
        uptime = uptime,
    })
    for _, e in ipairs(planned) do
        events.append(e)
    end
end

return M
