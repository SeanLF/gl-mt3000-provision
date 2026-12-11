local events = require "ll.events"
local legacy = require "ll.legacy"
local trace = require "ll.trace"

local M = {}

local function days_from_civil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = math.floor((y >= 0 and y or y - 399) / 400)
    local yoe = y - era * 400
    local mp = m + (m > 2 and -3 or 9)
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

function M.parse_epoch(t)
    if type(t) ~= "string" then return nil end
    local y, mo, d, h, mi, s, rest = t:match("^(%d+)%-(%d+)%-(%d+)[T ](%d+):(%d+):(%d+)(.*)$")
    if not y then
        local yy, mm, dd = t:match("^(%d+)%-(%d+)%-(%d+)$")
        if not yy then return nil end
        return days_from_civil(tonumber(yy), tonumber(mm), tonumber(dd)) * 86400
    end
    local offset = 0
    local sign, th, tm = (rest or ""):match("^([%+%-])(%d%d):?(%d%d)$")
    if sign then
        offset = tonumber(th) * 3600 + tonumber(tm) * 60
        if sign == "-" then offset = -offset end
    end
    local days = days_from_civil(tonumber(y), tonumber(mo), tonumber(d))
    return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s) - offset
end

local function tz_parts(t)
    if type(t) == "string" then
        local sign, th, tm = t:match("([%+%-])(%d%d):?(%d%d)$")
        if sign then
            local offset = tonumber(th) * 3600 + tonumber(tm) * 60
            if sign == "-" then offset = -offset end
            return offset, string.format("%s%02d%02d", sign, tonumber(th), tonumber(tm))
        end
    end
    return 0, "+0000"
end

function M.format_epoch(epoch, tz_t)
    local offset, suffix = tz_parts(tz_t)
    local local_e = math.floor(epoch) + offset
    local days = math.floor(local_e / 86400)
    local secs = local_e - days * 86400
    local z = days + 719468
    local era = math.floor(z / 146097)
    local doe = z - era * 146097
    local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
    local mp = math.floor((5 * doy + 2) / 153)
    local d = doy - math.floor((153 * mp + 2) / 5) + 1
    local m = mp + (mp < 10 and 3 or -9)
    if m <= 2 then y = y + 1 end
    return string.format("%04d-%02d-%02dT%02d:%02d:%02d%s", y, m, d,
        math.floor(secs / 3600), math.floor(secs % 3600 / 60), secs % 60, suffix)
end

function M.format_duration(sec)
    sec = math.max(0, math.floor(sec or 0))
    if sec < 60 then return sec .. "s" end
    local m = math.floor(sec / 60)
    local s = sec % 60
    if m < 60 then
        if s == 0 then return m .. "m" end
        return string.format("%dm%02ds", m, s)
    end
    local h = math.floor(m / 60)
    m = m % 60
    if s == 0 and m == 0 then return h .. "h" end
    if s == 0 then return h .. "h" .. m .. "m" end
    return string.format("%dh%dm%02ds", h, m, s)
end

function M.parse_lines(lines)
    local out = {}
    for _, line in ipairs(lines or {}) do
        if type(line) == "string" and line ~= "" then
            local ev = nil
            if line:sub(1, 1) == "{" then
                ev = events.decode(line)
            else
                ev = legacy.parse_line(line)
            end
            if ev then out[#out + 1] = ev end
        end
    end
    return out
end

local class_order = {
    ["modem-crash"] = 1,
    ["lease-stuck"] = 2,
    ["modem-lan-flap"] = 3,
    ["isp-core"] = 4,
    line = 5,
}
M.CLASS_ORDER = class_order

local function is_isp_core(ev)
    local nfar = 0
    for _, h in ipairs(ev.hosts or {}) do
        if h.role == "far" then
            nfar = nfar + 1
            if not h.sent or h.sent <= 0 or h.lost * 2 < h.sent then return false end
        elseif h.role == "modem" or h.role == "isp-gw" then
            if h.sent and h.sent > 0 and h.lost * 4 > h.sent then return false end
        end
    end
    return nfar > 0
end

local function is_line_loss(ev)
    local nfar, isp_ok = 0, false
    for _, h in ipairs(ev.hosts or {}) do
        if h.role == "far" then
            nfar = nfar + 1
            if not h.sent or h.sent <= 0 or h.lost * 4 < h.sent then return false end
        elseif h.role == "isp-gw" then
            if h.sent and h.sent > 0 and h.lost * 4 >= h.sent then isp_ok = true end
        end
    end
    return isp_ok and nfar > 0
end

local function modem_log_is_line(ev)
    local s = (ev.text or ""):lower()
    if s:find("loss%-of%-sync", 1, false) or s:find("loss of sync", 1, false) then return true end
    local has_t = s:find("t3", 1, false) or s:find("t4", 1, false)
    local has_timeout = s:find("timeout", 1, false) or s:find("time%-%s*out") or s:find("timed out", 1, false)
    return has_t and has_timeout or false
end

local function snippet(text, limit)
    local s = (text or ""):gsub("[\r\n]+", " ")
    if #s > limit then s = s:sub(1, limit) .. "..." end
    return s
end

local function add_incident(list, cls, start_t, start_e, end_t, end_e, parts)
    if not start_e or not end_e then return end
    list[#list + 1] = { cls = cls, start_t = start_t, start_e = start_e, end_t = end_t, end_e = end_e, parts = parts }
end

local finish
local MODEM_CLOCK_FLOOR = 1577836800

function M.project(input, since)
    local wrappers = {}
    for i, ev in ipairs(input or {}) do
        if type(ev) == "table" and ev.t and not (since and ev.t < since) then
            local epoch = nil
            local display_t = ev.t
            local t_epoch = M.parse_epoch(ev.t)
            if ev.kind == "modem-log" and ev.modem_time then
                local mt_epoch = M.parse_epoch(ev.modem_time)
                if mt_epoch and t_epoch and mt_epoch >= MODEM_CLOCK_FLOOR and mt_epoch <= t_epoch + 300 then
                    epoch = mt_epoch
                    display_t = M.format_epoch(epoch, ev.t)
                end
            end
            if not epoch then epoch = M.parse_epoch(ev.t) end
            if epoch then wrappers[#wrappers + 1] = { ev = ev, epoch = epoch, idx = i, display_t = display_t } end
        end
    end
    table.sort(wrappers, function(a, b)
        if a.epoch ~= b.epoch then return a.epoch < b.epoch end
        return a.idx < b.idx
    end)
    local consumed = {}
    local incidents = {}
    local function find_first(pred, lo, hi)
        for _, w in ipairs(wrappers) do
            if w.epoch >= lo and (not hi or w.epoch <= hi) and pred(w) then return w end
        end
        return nil
    end
    local function find_last(pred, lo, hi)
        local found = nil
        for _, w in ipairs(wrappers) do
            if w.epoch >= lo and w.epoch <= hi and pred(w) then found = w end
        end
        return found
    end
    local boots = {}
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "modem-boot" then boots[#boots + 1] = w end
    end
    for _, w in ipairs(boots) do
        if not consumed[w] then
            local base_e = w.ev.boot_epoch or w.epoch
            local down_w = find_last(function(x)
                return x.ev.kind == "wan" and x.ev.action == "ifdown" and not consumed[x]
            end, base_e - 120, base_e)
            local start_e = base_e
            if down_w then start_e = down_w.epoch end
            local start_t = w.ev.t
            if w.ev.boot_epoch or start_e < w.epoch then start_t = M.format_epoch(start_e, w.ev.t) end
            local end_w = find_first(function(x)
                return (x.ev.kind == "wan" and x.ev.action == "ifup" or x.ev.kind == "modem-reachable")
                    and not consumed[x]
            end, base_e, base_e + 300)
            if down_w then consumed[down_w] = true end
            if end_w then consumed[end_w] = true end
            local end_t, end_e = start_t, start_e
            if end_w then end_t, end_e = end_w.ev.t, end_w.epoch end
            add_incident(incidents, "modem-crash", start_t, start_e, end_t, end_e,
                { string.format("modem-boot epoch=%s uptime=%ss", w.ev.boot_epoch or "?", w.ev.uptime_s or "?") })
            consumed[w] = true
        end
    end
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "loss" and not consumed[w] then
            local modem_down = false
            for _, h in ipairs(w.ev.hosts or {}) do
                if h.role == "modem" and h.sent and h.sent > 0 and h.lost >= h.sent then modem_down = true end
            end
            if modem_down then
                local down = find_first(function(x)
                    return x.ev.kind == "wan" and x.ev.action == "ifdown" and not consumed[x]
                end, w.epoch, w.epoch + 120)
                if down then
                    add_incident(incidents, "modem-crash", w.ev.t, w.epoch, down.ev.t, down.epoch,
                        { string.format("modem lost all pings; wan ifdown after %s", M.format_duration(down.epoch - w.epoch)) })
                    consumed[w] = true
                    consumed[down] = true
                end
            end
        end
    end
    return finish(wrappers, consumed, incidents, find_first, boots)
end

finish = function(wrappers, consumed, incidents, find_first, boots)
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "internet-down" and not consumed[w] and w.ev.gateway_answers == false then
            local back, blocked = nil, false
            local actions = {}
            local seen_w = false
            for _, x in ipairs(wrappers) do
                if x == w then
                    seen_w = true
                elseif seen_w and not back and not blocked then
                    if x.ev.kind == "internet-down" then
                        blocked = true
                    elseif x.ev.kind == "internet" and x.ev.state == "still-down" then
                        blocked = true
                    else
                        if x.ev.kind == "internet-action" and not consumed[x] then actions[#actions + 1] = x end
                        if x.ev.kind == "internet" and x.ev.state == "back" and not consumed[x] then back = x end
                    end
                end
            end
            if back and not blocked then
                local action_ev, action_t, action_name
                if back.ev.after_s ~= nil then
                    local implied = back.epoch - back.ev.after_s
                    for _, a in ipairs(actions) do
                        if math.abs(a.epoch - implied) <= 30 then action_ev = a end
                    end
                    if action_ev then
                        action_t = implied
                        action_name = back.ev.action or action_ev.ev.action
                    end
                elseif actions[1] then
                    action_ev = actions[1]
                    action_t = action_ev.epoch
                    action_name = action_ev.ev.action
                end
                if action_t and back.epoch >= action_t and back.epoch <= action_t + 120 then
                    local start_t = w.ev.since or w.ev.t
                    local start_e = M.parse_epoch(start_t) or w.epoch
                    local parts = { "gateway silent" }
                    if w.ev.modem_answers ~= nil then
                        parts[#parts + 1] = "modem " .. (w.ev.modem_answers and "answers" or "silent")
                    end
                    local after_s = back.ev.after_s
                    local action = action_name or back.ev.action
                    if after_s ~= nil and action then
                        parts[#parts + 1] = string.format("back after %ss via '%s'", after_s, action)
                    elseif action then
                        parts[#parts + 1] = string.format("back after '%s'", action)
                    else
                        parts[#parts + 1] = "back after action"
                    end
                    add_incident(incidents, "lease-stuck", start_t, start_e, back.ev.t, back.epoch, parts)
                    consumed[w] = true
                    consumed[back] = true
                    if action_ev then consumed[action_ev] = true end
                end
            end
        end
    end
    local boot_epochs = {}
    for _, b in ipairs(boots) do
        boot_epochs[#boot_epochs + 1] = b.epoch
        if b.ev.boot_epoch then boot_epochs[#boot_epochs + 1] = b.ev.boot_epoch end
    end
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "wan" and w.ev.action == "ifdown" and not consumed[w] then
            local up = find_first(function(x)
                return x.ev.kind == "wan" and x.ev.action == "ifup" and not consumed[x]
            end, w.epoch, w.epoch + 30)
            if up then
                local has_boot = false
                for _, be in ipairs(boot_epochs) do
                    if be >= w.epoch - 300 and be <= up.epoch + 300 then has_boot = true end
                end
                if not has_boot then
                    add_incident(incidents, "modem-lan-flap", w.ev.t, w.epoch, up.ev.t, up.epoch,
                        { string.format("wan ifdown then ifup after %s", M.format_duration(up.epoch - w.epoch)) })
                    consumed[w] = true
                    consumed[up] = true
                end
            end
        end
    end
    local by_minute = {}
    local minutes = {}
    local function minute_of(epoch) return math.floor(epoch / 60) * 60 end
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "loss" or w.ev.kind == "trace" or (w.ev.kind == "modem-log" and modem_log_is_line(w.ev)) then
            local m = minute_of(w.epoch)
            if not by_minute[m] then
                by_minute[m] = { loss = {}, trace = {}, modemlog = {} }
                minutes[#minutes + 1] = m
            end
            local bucket = by_minute[m]
            if w.ev.kind == "loss" then bucket.loss[#bucket.loss + 1] = w
            elseif w.ev.kind == "trace" then bucket.trace[#bucket.trace + 1] = w
            else bucket.modemlog[#bucket.modemlog + 1] = w end
        end
    end
    table.sort(minutes)
    for _, m in ipairs(minutes) do
        local bucket = by_minute[m]
        local core, line_loss = false, false
        for _, w in ipairs(bucket.loss) do
            if not consumed[w] then
                if is_isp_core(w.ev) then core = true end
                if is_line_loss(w.ev) then line_loss = true end
            end
        end
        local cls = nil
        if core then cls = "isp-core"
        elseif line_loss or #bucket.modemlog > 0 then cls = "line" end
        if cls then
            local primary = {}
            for _, w in ipairs(bucket.loss) do primary[#primary + 1] = w end
            if cls == "line" then
                for _, w in ipairs(bucket.modemlog) do primary[#primary + 1] = w end
            end
            table.sort(primary, function(a, b) return a.epoch < b.epoch end)
            local first_w, last_w = primary[1], primary[#primary]
            if first_w then
                local parts = {}
                if cls == "isp-core" then
                    parts[#parts + 1] = "every far host lost at least half, gateways at most a quarter"
                    for _, tw in ipairs(bucket.trace) do
                        local last = trace.last_answering(tw.ev.hops)
                        if last then
                            parts[#parts + 1] = string.format("trace %s last hop %s %s", tw.ev.host, last.n, last.ip)
                        else
                            parts[#parts + 1] = string.format("trace %s no answering hop", tw.ev.host)
                        end
                    end
                else
                    if line_loss then parts[#parts + 1] = "isp-gw and every far host lost at least a quarter" end
                    for _, mw in ipairs(bucket.modemlog) do
                        parts[#parts + 1] = "modem-log: " .. snippet(mw.ev.text, 80)
                    end
                end
                add_incident(incidents, cls, first_w.display_t or first_w.ev.t, first_w.epoch, last_w.display_t or last_w.ev.t, last_w.epoch, parts)
                for _, w in ipairs(bucket.loss) do consumed[w] = true end
                if cls == "line" then
                    for _, w in ipairs(bucket.modemlog) do consumed[w] = true end
                end
            end
        end
    end
    table.sort(incidents, function(a, b)
        if a.start_e ~= b.start_e then return a.start_e < b.start_e end
        local oa, ob = class_order[a.cls] or 99, class_order[b.cls] or 99
        if oa ~= ob then return oa < ob end
        return a.end_e < b.end_e
    end)
    local merged = {}
    for _, inc in ipairs(incidents) do
        local prev = merged[#merged]
        if prev and prev.cls == inc.cls and inc.start_e - prev.end_e <= 120 then
            if inc.end_e > prev.end_e then
                prev.end_e, prev.end_t = inc.end_e, inc.end_t
            end
            for _, p in ipairs(inc.parts) do
                local dup = false
                for _, q in ipairs(prev.parts) do if q == p then dup = true end end
                if not dup then prev.parts[#prev.parts + 1] = p end
            end
        else
            local copy = { cls = inc.cls, start_t = inc.start_t, start_e = inc.start_e,
                end_t = inc.end_t, end_e = inc.end_e, parts = {} }
            for _, p in ipairs(inc.parts) do copy.parts[#copy.parts + 1] = p end
            merged[#merged + 1] = copy
        end
    end
    local lines = {}
    for _, inc in ipairs(merged) do
        local evidence = table.concat(inc.parts, "; ")
        if evidence == "" then evidence = "-" end
        lines[#lines + 1] = string.format("%s %s %s %s %s", inc.start_t, inc.end_t,
            M.format_duration(inc.end_e - inc.start_e), inc.cls, evidence)
    end
    local noise = {}
    local noise_days = {}
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "loss" and not consumed[w] then
            local day = w.ev.t:sub(1, 10)
            if not noise[day] then noise[day] = 0; noise_days[#noise_days + 1] = day end
            noise[day] = noise[day] + 1
        end
    end
    table.sort(noise_days)
    for _, day in ipairs(noise_days) do
        local n = noise[day]
        local word = n == 1 and "loss event" or "loss events"
        lines[#lines + 1] = string.format("%s noise: %d %s unmatched", day, n, word)
    end
    return lines
end

return M
