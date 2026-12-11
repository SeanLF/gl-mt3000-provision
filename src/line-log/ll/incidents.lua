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

local function is_shared_loss(ev)
    local modem_ok, isp_ok, far_ok, nfar = false, false, true, 0
    for _, h in ipairs(ev.hosts or {}) do
        if h.role == "modem" then
            if h.lost and h.lost >= 2 then modem_ok = true end
        elseif h.role == "isp-gw" then
            if h.lost and h.lost >= 2 then isp_ok = true end
        elseif h.role == "far" then
            nfar = nfar + 1
            if not h.lost or h.lost < 2 then far_ok = false end
        end
    end
    return modem_ok and isp_ok and far_ok and nfar > 0
end

local function modem_all_lost(ev)
    for _, h in ipairs(ev.hosts or {}) do
        if h.role == "modem" and h.sent and h.sent > 0 and h.lost >= h.sent then return true end
    end
    return false
end

local function loss_above_bar(ev)
    local n, big = 0, false
    for _, h in ipairs(ev.hosts or {}) do
        if h.lost and h.lost > 0 then n = n + 1 end
        if h.lost and h.lost >= 4 then big = true end
    end
    return n >= 3 or big
end

local function loss_evidence_parts(ev)
    local parts = {}
    if is_isp_core(ev) then
        parts[#parts + 1] = "every far host lost at least half, gateways at most a quarter"
    else
        if is_line_loss(ev) then parts[#parts + 1] = "isp-gw and every far host lost at least a quarter" end
        if is_shared_loss(ev) then parts[#parts + 1] = "modem, isp-gw and every far host each lost at least 2 pings" end
    end
    if #parts == 0 then
        local bits = {}
        for _, h in ipairs(ev.hosts or {}) do
            bits[#bits + 1] = string.format("%s %s/%s", h.role or "far", h.lost or "?", h.sent or "?")
        end
        parts[#parts + 1] = "loss " .. table.concat(bits, ", ")
    end
    return parts
end

local function attach_loss_evidence(inc, ev)
    for _, p in ipairs(loss_evidence_parts(ev)) do
        local dup = false
        for _, q in ipairs(inc.parts) do if q == p then dup = true end end
        if not dup then inc.parts[#inc.parts + 1] = p end
    end
end

local function take_losses_in_window(wrappers, consumed, lo_e, hi_e)
    local taken = {}
    if not lo_e or not hi_e then return taken end
    for _, x in ipairs(wrappers) do
        if x.ev.kind == "loss" and not consumed[x] and x.epoch >= lo_e and x.epoch <= hi_e then
            consumed[x] = true
            taken[#taken + 1] = x
        end
    end
    return taken
end

local function consume_losses_for_incident(wrappers, consumed, inc)
    if not inc then return end
    for _, x in ipairs(take_losses_in_window(wrappers, consumed, inc.start_e, inc.end_e + 90)) do
        attach_loss_evidence(inc, x.ev)
    end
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
    local inc = { cls = cls, start_t = start_t, start_e = start_e, end_t = end_t, end_e = end_e, parts = parts }
    list[#list + 1] = inc
    return inc
end

local finish
local MODEM_CLOCK_FLOOR = 1577836800

function M.project(input, since)
    local seen_boot_epochs = {}
    for _, ev in ipairs(input or {}) do
        if type(ev) == "table" and ev.kind == "modem-boot" and type(ev.boot_epoch) == "number" then
            seen_boot_epochs[#seen_boot_epochs + 1] = ev.boot_epoch
        end
    end
    local since_epoch = since and M.parse_epoch(since) or nil
    local wrappers = {}
    for i, ev in ipairs(input or {}) do
        if type(ev) == "table" and ev.t then
            local epoch = nil
            local display_t = ev.t
            local t_epoch = M.parse_epoch(ev.t)
            if ev.kind == "modem-log" and ev.modem_time then
                local mt_epoch = M.parse_epoch(ev.modem_time)
                if mt_epoch and t_epoch and mt_epoch >= MODEM_CLOCK_FLOOR and mt_epoch <= t_epoch + 300 then
                    local preceding = nil
                    for _, be in ipairs(seen_boot_epochs) do
                        if be <= t_epoch and (not preceding or be > preceding) then preceding = be end
                    end
                    if not preceding or mt_epoch >= preceding then
                        epoch = mt_epoch
                        display_t = M.format_epoch(epoch, ev.t)
                    end
                end
            end
            if not epoch then epoch = t_epoch end
            if epoch and since_epoch and epoch < since_epoch then
                epoch = nil
            elseif epoch and since and not since_epoch and ev.t < since then
                epoch = nil
            end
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
    local boots = {}
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "modem-boot" then boots[#boots + 1] = w end
    end
    for _, w in ipairs(boots) do
        if not consumed[w] then
            local base_e = w.ev.boot_epoch or w.epoch
            local downs = {}
            for _, x in ipairs(wrappers) do
                if x.ev.kind == "wan" and x.ev.action == "ifdown" and not consumed[x]
                    and x.epoch >= base_e - 120 and x.epoch <= base_e + 60 then
                    downs[#downs + 1] = x
                end
            end
            local down_w = downs[1]
            local start_e = base_e
            if down_w then start_e = down_w.epoch end
            local loss_w = nil
            for _, x in ipairs(wrappers) do
                if x.ev.kind == "loss" and not consumed[x]
                    and x.epoch >= start_e - 120 and x.epoch <= start_e and modem_all_lost(x.ev) then
                    loss_w = x
                    break
                end
            end
            local start_t = w.ev.t
            if loss_w then
                start_e = loss_w.epoch
                start_t = loss_w.display_t or loss_w.ev.t
            elseif down_w then
                start_t = M.format_epoch(start_e, w.ev.t)
            elseif w.ev.boot_epoch or start_e < w.epoch then
                start_t = M.format_epoch(start_e, w.ev.t)
            end
            local end_lo = base_e
            if down_w and down_w.epoch > end_lo then end_lo = down_w.epoch end
            local end_w = find_first(function(x)
                return (x.ev.kind == "wan" and x.ev.action == "ifup" or x.ev.kind == "modem-reachable")
                    and not consumed[x]
            end, end_lo, base_e + 300)
            for _, d in ipairs(downs) do consumed[d] = true end
            if loss_w then consumed[loss_w] = true end
            if end_w then consumed[end_w] = true end
            local end_t, end_e = start_t, start_e
            if end_w then end_t, end_e = end_w.ev.t, end_w.epoch end
            local parts = { string.format("modem-boot epoch=%s uptime=%ss", w.ev.boot_epoch or "?", w.ev.uptime_s or "?") }
            if loss_w then parts[#parts + 1] = "modem lost all pings" end
            local inc = add_incident(incidents, "modem-crash", start_t, start_e, end_t, end_e, parts)
            consume_losses_for_incident(wrappers, consumed, inc)
            consumed[w] = true
        end
    end
    local recovery = {}
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "wan" and w.ev.action == "ifdown" and not consumed[w] then
            local act = nil
            for _, x in ipairs(wrappers) do
                if x.ev.kind == "internet-action" and x.epoch <= w.epoch and w.epoch - x.epoch <= 60 then
                    if not act or x.epoch >= act.epoch then act = x end
                end
            end
            if act then
                local up = nil
                for _, x in ipairs(wrappers) do
                    if x.ev.kind == "wan" and x.ev.action == "ifup" and not consumed[x]
                        and x.epoch >= w.epoch and x.epoch - w.epoch <= 60 then
                        up = x
                        break
                    end
                end
                if up then
                    recovery[#recovery + 1] = { action = act, down = w, up = up }
                    consumed[w] = true
                    consumed[up] = true
                end
            end
        end
    end
    for _, w in ipairs(wrappers) do
        if w.ev.kind == "loss" and not consumed[w] then
            if modem_all_lost(w.ev) then
                local down = find_first(function(x)
                    return x.ev.kind == "wan" and x.ev.action == "ifdown" and not consumed[x]
                end, w.epoch, w.epoch + 120)
                if down then
                    local inc = add_incident(incidents, "modem-crash", w.ev.t, w.epoch, down.ev.t, down.epoch,
                        { string.format("modem lost all pings; wan ifdown after %s", M.format_duration(down.epoch - w.epoch)) })
                    consumed[w] = true
                    consumed[down] = true
                    consume_losses_for_incident(wrappers, consumed, inc)
                end
            end
        end
    end
    return finish(wrappers, consumed, incidents, find_first, boots, recovery)
end

finish = function(wrappers, consumed, incidents, find_first, boots, recovery)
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
                    elseif back.ev.action and back.ev.action ~= "" then
                        action_t = implied
                        action_name = back.ev.action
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
                    local inc = add_incident(incidents, "lease-stuck", start_t, start_e, back.ev.t, back.epoch, parts)
                    consumed[w] = true
                    consumed[back] = true
                    if action_ev then consumed[action_ev] = true end
                    consume_losses_for_incident(wrappers, consumed, inc)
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
                    local inc = add_incident(incidents, "modem-lan-flap", w.ev.t, w.epoch, up.ev.t, up.epoch,
                        { string.format("wan ifdown then ifup after %s", M.format_duration(up.epoch - w.epoch)) })
                    consumed[w] = true
                    consumed[up] = true
                    consume_losses_for_incident(wrappers, consumed, inc)
                end
            end
        end
    end
    for _, pair in ipairs(recovery or {}) do
        pair.following = take_losses_in_window(wrappers, consumed, pair.action.epoch, pair.up.epoch + 90)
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
        local core, line_loss, shared_loss = false, false, false
        for _, w in ipairs(bucket.loss) do
            if not consumed[w] then
                if is_isp_core(w.ev) then core = true end
                if is_line_loss(w.ev) then line_loss = true end
                if is_shared_loss(w.ev) then shared_loss = true end
            end
        end
        local cls = nil
        if core then cls = "isp-core"
        elseif line_loss or shared_loss or #bucket.modemlog > 0 then cls = "line" end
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
                    if shared_loss then parts[#parts + 1] = "modem, isp-gw and every far host each lost at least 2 pings" end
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
    for _, pair in ipairs(recovery or {}) do
        local best, best_contains = nil, false
        for _, inc in ipairs(incidents) do
            if (inc.cls == "isp-core" or inc.cls == "lease-stuck")
                and inc.start_e <= pair.action.epoch
                and pair.action.epoch <= inc.end_e + 120 then
                local contains = pair.action.epoch >= inc.start_e and pair.action.epoch <= inc.end_e
                if not best
                    or (contains and not best_contains)
                    or (contains == best_contains and inc.start_e > best.start_e)
                    or (contains == best_contains and inc.start_e == best.start_e and inc.end_e > best.end_e) then
                    best, best_contains = inc, contains
                end
            end
        end
        if best then
            if pair.up.epoch > best.end_e then
                best.end_e = pair.up.epoch
                best.end_t = pair.up.display_t or pair.up.ev.t
            end
            local note = string.format("recovery action '%s'", pair.action.ev.action or "?")
            local dup = false
            for _, p in ipairs(best.parts) do if p == note then dup = true end end
            if not dup then best.parts[#best.parts + 1] = note end
            consume_losses_for_incident(wrappers, consumed, best)
            for _, lw in ipairs(pair.following or {}) do attach_loss_evidence(best, lw.ev) end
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
        if w.ev.kind == "loss" and not consumed[w] and loss_above_bar(w.ev) then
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
