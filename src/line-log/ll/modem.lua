local sys = require "ll.sys"
local events = require "ll.events"
local net = require "ll.net"

local M = {}

M.BRIDGE = "192.168.100.1"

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
    if modem_host == M.BRIDGE then return end
    local want = net.wan_address()
    if want == "" then return end
    local r = M.request(modem_host, jar, "/api/v1/remotelog")
    local d = r and r.data
    if not d then return end
    if d.enable == "true" and d.host == want and d.port == "514" then return end
    local res = M.request(modem_host, jar, "/api/v1/remotelog", { enable = "true", level = "255", module = "3",
        host = want, port = "514" })
    events.append("modem-remotelog", string.format("set to %s:%s (was enable=%s %s:%s)%s", want, "514",
        tostring(d.enable), tostring(d.host), tostring(d.port),
        (res and res.error == "ok") and "" or " - modem did not confirm"))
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
                    msg = "stopping until provision.sh resets " .. obs.login_failed_path },
                { type = "create_login_failed" },
            }
        end
        return { phase = "logged_in", down = false }, {}
    end
    return state, {}
end

function M.plan_entries(obs)
    local seen, last_boot, last_fw = {}, nil, nil
    for line in (obs.events_text or ""):gmatch("[^\n]+") do
        local key = line:match("^%S+ modem%-log (.*)$")
        if key then seen[key] = true end
        last_boot = line:match("^%S+ modem%-boot (%d+)") or last_boot
        last_fw = line:match("^%S+ modem%-firmware (%S+)") or last_fw
    end
    local planned = {}
    local fw = obs.firmware
    if fw and fw ~= "" and fw ~= "NA" and fw ~= last_fw then
        planned[#planned + 1] = { kind = "modem-firmware",
            msg = fw .. (last_fw and (" (was " .. last_fw .. ")") or "") }
    end
    if obs.boot then
        if not last_boot or math.abs(obs.boot - tonumber(last_boot)) > 120 then
            planned[#planned + 1] = { kind = "modem-boot",
                msg = string.format("%d (%s) uptime=%d", obs.boot, obs.boot_date, obs.uptime) }
        end
    end
    local data = obs.data or {}
    for _, e in ipairs(data.LogTbl or {}) do
        local key = string.format("[%s UTC] %s lvl%s %s", (e.time or ""):gsub("%s+$", ""), e.id, e.level, (e.text or ""):gsub("\n", " "))
        if not seen[key] then
            planned[#planned + 1] = { kind = "modem-log", msg = key }
            seen[key] = true
        end
    end
    return planned
end

function M.poll(modem_host)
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
                events.append(a.kind, a.msg)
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
        events.append("modem-api-error", "no data from /api/v1/modem")
        return
    end
    local uptime = tonumber(d.UpTime)
    local boot, boot_date
    if uptime then
        boot = sys.time() - uptime
        boot_date = sys.date("%Y-%m-%dT%H:%M%z", boot)
    end
    local fw = system_resp and system_resp.data and system_resp.data.FirmwareName
    local planned = M.plan_entries({
        events_text = sys.read_file(events.path()) or "",
        data = d,
        firmware = fw,
        boot = boot,
        boot_date = boot_date,
        uptime = uptime,
    })
    for _, e in ipairs(planned) do
        events.append(e.kind, e.msg)
    end
end

return M
