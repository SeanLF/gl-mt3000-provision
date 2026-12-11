local sys = require "ll.sys"
local events = require "ll.events"
local net = require "ll.net"
local loss = require "ll.loss"

local M = {}

M.FAILS = 3

local function state_path()
    return sys.tmp .. "/line-log.probe"
end

function M.parse_state(text)
    text = text or ""
    local since = text:match("^down since (%S+)")
    if since then
        return { phase = "down", fails = M.FAILS, since = since }
    end
    local fails, since0 = text:match("^(%d+) (%S+)")
    if fails then
        return { phase = "suspect", fails = tonumber(fails), since = since0 }
    end
    return { phase = "up", fails = 0 }
end

function M.encode_state(state)
    if not state or state.phase == "up" then return nil end
    if state.phase == "down" then return "down since " .. state.since end
    return state.fails .. " " .. state.since
end

function M.step(state, obs)
    state = state or { phase = "up", fails = 0 }
    local phase = state.phase or "up"
    if not (obs.carrier_ok and obs.wan_up) then
        return nil, {}
    end
    if obs.internet_ok then
        if phase == "down" then
            return nil, {
                { type = "log", kind = "internet", state = "back", since = state.since },
            }
        end
        return nil, {}
    end
    if phase == "down" then
        return { phase = "down", fails = state.fails or M.FAILS, since = state.since }, {}
    end
    local fails = (state.fails or 0) + 1
    local since = state.since or obs.now
    if fails < M.FAILS then
        return { phase = "suspect", fails = fails, since = since }, {}
    end
    local details = obs.down_details
    if type(details) == "function" then details = details() end
    details = details or {}
    local gw = details.gateway
    if gw == "" then gw = nil end
    local modem = obs.modem_host or details.modem or details.modem_host
    local modem_answers = details.modem_answers
    if modem == nil then modem_answers = nil end
    local route = (details.route or ""):gsub("\n", " | ")
    return { phase = "down", fails = fails, since = since }, {
        { type = "log", kind = "internet-down", since = since, gateway = gw,
            gateway_answers = details.gateway_answers == true, modem = modem,
            modem_answers = modem_answers, route = route },
        { type = "log", kind = "internet-action", action = obs.action },
        { type = "run_action", command = obs.action },
    }
end

local function run_action(command, since, targets)
    local started = sys.time()
    sys.execute(command .. " >/dev/null 2>&1")
    while sys.time() - started < 90 do
        sys.execute("sleep 5")
        if net.internet_ok(targets) then
            events.append({ kind = "internet", state = "back", since = since, after_s = sys.time() - started, action = command })
            sys.remove(state_path())
            return true
        end
    end
    events.append({ kind = "internet", state = "still-down", since = since, after_s = sys.time() - started, action = command })
    return false
end

function M.run(modem_host)
    local targets = {}
    for t in (sys.getenv("LINE_LOG_PROBE_TARGETS") or "1.1.1.1 8.8.8.8 9.9.9.9"):gmatch("%S+") do
        targets[#targets + 1] = t
    end
    local action = sys.getenv("LINE_LOG_PROBE_ACTION") or "ifup wan"
    local state = M.parse_state(sys.read_file(state_path()) or "")
    local carrier_ok = sys.read_file(sys.carrier) == "1\n"
    local wan_up = net.wan_up()
    if carrier_ok and wan_up and state.phase ~= "down" then
        loss.sample(modem_host)
    end
    local internet_ok = false
    if carrier_ok and wan_up then
        internet_ok = net.internet_ok(targets)
    end
    local obs = {
        carrier_ok = carrier_ok,
        wan_up = wan_up,
        internet_ok = internet_ok,
        action = action,
        modem_host = modem_host,
        now = sys.date("%Y-%m-%dT%H:%M:%S%z"),
        down_details = function()
            local gw = net.wan_gateway()
            local modem_answers
            if modem_host then modem_answers = net.ping(modem_host) end
            return {
                gateway = gw ~= "" and gw or nil,
                gateway_answers = gw ~= "" and net.ping(gw) or false,
                modem = modem_host,
                modem_answers = modem_answers,
                route = net.default_route(),
            }
        end,
    }
    local new_state, actions = M.step(state, obs)
    local encoded = M.encode_state(new_state)
    if encoded then
        sys.write_file(state_path(), encoded)
    else
        sys.remove(state_path())
    end
    for _, a in ipairs(actions) do
        if a.type == "log" then
            local ev = {}
            for k, v in pairs(a) do
                if k ~= "type" then ev[k] = v end
            end
            events.append(ev)
        elseif a.type == "run_action" then
            run_action(a.command, new_state.since, targets)
        end
    end
end

return M
