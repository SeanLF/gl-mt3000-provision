package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local incidents = require "ll.incidents"

local function T(time)
    return "2026-01-02T" .. time .. "+0000"
end

local function hosts(modem_lost, isp_lost, far1, far2)
    return {
        { host = "192.168.0.1", role = "modem", lost = modem_lost, sent = 22 },
        { host = "203.0.113.1", role = "isp-gw", lost = isp_lost, sent = 22 },
        { host = "1.1.1.1", role = "far", lost = far1, sent = 22 },
        { host = "8.8.8.8", role = "far", lost = far2, sent = 22 },
    }
end

local function loss(time, h)
    return { t = T(time), kind = "loss", hosts = h }
end

local function joined(lines)
    return table.concat(lines, "\n")
end

local function has(lines, needle)
    return joined(lines):find(needle, 1, true) ~= nil
end

describe("incidents modem-crash", function()
    setup(function() fake.reset() end)

    it("classifies a modem-boot event", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "modem-boot", boot_epoch = 1767322800, uptime_s = 60 },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "modem-crash"))
        assert.truthy(has(lines, T("03:00:00") .. " " .. T("03:00:00") .. " 0s"))
    end)

    it("classifies the modem losing all pings followed by a wan ifdown", function()
        local lines = incidents.project({
            loss("03:10:00", hosts(22, 0, 0, 0)),
            { t = T("03:11:00"), kind = "wan", action = "ifdown" },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "modem-crash"))
        assert.truthy(has(lines, "1m"))
        assert.is_false(has(lines, "noise"))
    end)

    it("does not use a wan ifdown more than two minutes later", function()
        local lines = incidents.project({
            loss("03:10:00", hosts(22, 0, 0, 0)),
            { t = T("03:13:00"), kind = "wan", action = "ifdown" },
        })
        assert.is_false(has(lines, "modem-crash"))
        assert.truthy(has(lines, "noise: 1 loss event unmatched"))
    end)
end)

describe("incidents lease-stuck", function()
    setup(function() fake.reset() end)

    it("classifies a silent gateway internet-down ending back after the action", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "internet-down", since = T("02:58:00"), gateway = "203.0.113.1",
                gateway_answers = false, modem = "192.168.0.1", modem_answers = false, route = "default via 203.0.113.1 dev eth0" },
            { t = T("03:00:05"), kind = "internet-action", action = "ifup wan" },
            { t = T("03:01:00"), kind = "internet", state = "back", since = T("02:58:00"), after_s = 45, action = "ifup wan" },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("02:58:00") .. " " .. T("03:01:00") .. " 3m lease-stuck"))
        assert.truthy(has(lines, "gateway silent"))
        assert.truthy(has(lines, "back after 45s via 'ifup wan'"))
    end)

    it("ignores an internet-down whose gateway still answers", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "internet-down", since = T("02:58:00"), gateway = "203.0.113.1",
                gateway_answers = true, modem = "192.168.0.1", modem_answers = true, route = "default via 203.0.113.1 dev eth0" },
            { t = T("03:00:05"), kind = "internet-action", action = "ifup wan" },
            { t = T("03:01:00"), kind = "internet", state = "back", since = T("02:58:00"), after_s = 45, action = "ifup wan" },
        })
        assert.are.equal(0, #lines)
    end)
end)

describe("incidents modem-lan-flap", function()
    setup(function() fake.reset() end)

    it("classifies a wan ifdown then ifup within thirty seconds", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "wan", action = "ifdown" },
            { t = T("03:00:20"), kind = "wan", action = "ifup" },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "20s modem-lan-flap"))
    end)

    it("does not flap when a modem-boot is within five minutes", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "wan", action = "ifdown" },
            { t = T("03:00:20"), kind = "wan", action = "ifup" },
            { t = T("03:02:00"), kind = "modem-boot", boot_epoch = 1767322920, uptime_s = 60 },
        })
        assert.is_false(has(lines, "modem-lan-flap"))
        assert.truthy(has(lines, "modem-crash"))
    end)
end)

describe("incidents isp-core", function()
    setup(function() fake.reset() end)

    it("classifies far hosts down while gateways answer and attaches traces", function()
        local lines = incidents.project({
            loss("03:00:00", hosts(0, 1, 20, 18)),
            { t = T("03:00:20"), kind = "trace", host = "1.1.1.1", hops = {
                { n = 1, ip = "192.168.0.1" }, { n = 2, ip = "203.0.113.254" }, { n = 3 },
            } },
            { t = T("03:00:21"), kind = "trace", host = "8.8.8.8", hops = {
                { n = 1, ip = "192.168.0.1" }, { n = 2, ip = "203.0.113.254" }, { n = 3 },
            } },
            loss("03:01:00", hosts(0, 0, 11, 22)),
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "isp-core"))
        assert.truthy(has(lines, "trace 1.1.1.1 last hop 2 203.0.113.254"))
        assert.truthy(has(lines, "trace 8.8.8.8 last hop 2 203.0.113.254"))
        assert.truthy(has(lines, T("03:00:00")))
        assert.truthy(has(lines, T("03:01:00")))
    end)

    it("wins over line when a minute qualifies for both", function()
        local lines = incidents.project({
            loss("03:00:00", hosts(0, 5, 11, 11)),
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "isp-core"))
    end)
end)

describe("incidents line", function()
    setup(function() fake.reset() end)

    it("classifies minutes where the isp gateway and far hosts each lose a quarter", function()
        local lines = incidents.project({
            loss("03:00:00", hosts(0, 6, 6, 6)),
            loss("03:01:00", hosts(1, 6, 10, 6)),
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "1m line"))
        assert.truthy(has(lines, "isp-gw and every far host lost at least a quarter"))
    end)

    it("classifies a modem-log T3 timeout minute as line", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "modem-log", modem_time = "2026-01-02 03:00:00 UTC",
                id = "4", level = "5", text = "T3 time-out occurred while sending" },
            loss("03:01:00", hosts(0, 6, 6, 6)),
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "line"))
        assert.truthy(has(lines, "modem-log: T3 time-out"))
    end)

    it("classifies a modem-log loss of sync minute as line", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "modem-log", modem_time = "2026-01-02 03:00:00 UTC",
                id = "5", level = "4", text = "Loss of Sync occurred" },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "line"))
    end)
end)

describe("incidents merge and noise", function()
    setup(function() fake.reset() end)

    it("merges adjacent minutes with a gap of at most two minutes only", function()
        local lines = incidents.project({
            loss("03:00:00", hosts(0, 6, 6, 6)),
            loss("03:02:00", hosts(0, 6, 6, 6)),
            loss("03:10:00", hosts(0, 6, 6, 6)),
        })
        assert.are.equal(2, #lines)
        assert.truthy(has(lines, T("03:00:00") .. " " .. T("03:02:00") .. " 2m line"))
        assert.truthy(has(lines, T("03:10:00") .. " " .. T("03:10:00") .. " 0s line"))
    end)

    it("counts unmatched loss events once per day as noise", function()
        local lines = incidents.project({
            loss("03:00:00", hosts(0, 0, 1, 0)),
            loss("03:05:00", hosts(0, 0, 0, 2)),
            { t = "2026-01-03T04:00:00+0000", kind = "loss", hosts = hosts(0, 0, 1, 0) },
        })
        assert.are.same({
            "2026-01-02 noise: 2 loss events unmatched",
            "2026-01-03 noise: 1 loss event unmatched",
        }, lines)
    end)

    it("filters events before the since date", function()
        local lines = incidents.project({
            loss("03:00:00", hosts(0, 6, 6, 6)),
        }, "2026-01-03")
        assert.are.equal(0, #lines)
    end)
end)

describe("incidents mixed legacy and JSON input", function()
    setup(function() fake.reset() end)

    it("parses legacy lines and JSON lines into the same projection", function()
        local raw = {
            "2026-01-02T03:00:00+0000 wan ifdown",
            "2026-01-02T03:00:20+0000 wan ifup",
            '{"t":"2026-01-02T03:10:00+0000","kind":"loss","hosts":[{"host":"192.168.0.1","role":"modem","lost":0,"sent":22},{"host":"203.0.113.1","role":"isp-gw","lost":6,"sent":22},{"host":"1.1.1.1","role":"far","lost":6,"sent":22},{"host":"8.8.8.8","role":"far","lost":6,"sent":22}]}',
            "2026-01-02T03:20:00+0000 loss 192.168.0.1 (modem) 0/22, 203.0.113.1 (isp-gw) 0/22, 1.1.1.1 1/22, 8.8.8.8 0/22 lost",
        }
        local lines = incidents.project(incidents.parse_lines(raw))
        assert.truthy(has(lines, "modem-lan-flap"))
        assert.truthy(has(lines, "line"))
        assert.truthy(has(lines, "noise: 1 loss event unmatched"))
        local flap_at = joined(lines):find("modem-lan-flap", 1, true)
        local line_at = joined(lines):find(" line ", 1, true)
        assert.truthy(flap_at < line_at)
    end)
end)

describe("incidents modem-crash boot window", function()
    setup(function() fake.reset() end)

    it("starts at boot_epoch and ends at the ifup inside the window around it", function()
        local lines = incidents.project({
            { t = T("03:57:00"), kind = "wan", action = "ifdown" },
            { t = T("03:59:00"), kind = "wan", action = "ifup" },
            { t = T("04:00:00"), kind = "modem-boot", boot_epoch = 1767326280, uptime_s = 120 },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("03:57:00") .. " " .. T("03:59:00") .. " 2m modem-crash"))
    end)

    it("ignores a wan ifup outside the window around boot_epoch", function()
        local lines = incidents.project({
            { t = T("04:30:00"), kind = "wan", action = "ifup" },
            { t = T("04:00:00"), kind = "modem-boot", boot_epoch = 1767326400, uptime_s = 120 },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("04:00:00") .. " " .. T("04:00:00") .. " 0s modem-crash"))
    end)
end)

local function down_ev(time, since)
    return { t = T(time), kind = "internet-down", since = T(since), gateway = "203.0.113.1",
        gateway_answers = false, modem = "192.168.0.1", modem_answers = false, route = "default via 203.0.113.1 dev eth0" }
end

local function action_ev(time)
    return { t = T(time), kind = "internet-action", action = "ifup wan" }
end

local function back_ev(time, since, after_s)
    return { t = T(time), kind = "internet", state = "back", since = T(since), after_s = after_s, action = "ifup wan" }
end

describe("incidents lease-stuck pairing", function()
    setup(function() fake.reset() end)

    it("does not pair across a still-down", function()
        local lines = incidents.project({
            down_ev("03:00:00", "02:58:00"),
            action_ev("03:00:05"),
            { t = T("03:01:35"), kind = "internet", state = "still-down", since = T("02:58:00"), after_s = 90, action = "ifup wan" },
            back_ev("03:02:00", "02:58:00", 115),
        })
        assert.is_false(has(lines, "lease-stuck"))
    end)

    it("pairs only with the back and action before the next internet-down", function()
        local lines = incidents.project({
            down_ev("03:00:00", "02:58:00"),
            action_ev("03:00:05"),
            down_ev("03:05:00", "03:03:00"),
            action_ev("03:05:05"),
            back_ev("03:06:00", "03:03:00", 50),
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("03:03:00") .. " " .. T("03:06:00") .. " 3m lease-stuck"))
    end)

    it("does not pair with a back more than 120 s after the action", function()
        local lines = incidents.project({
            down_ev("03:00:00", "02:58:00"),
            action_ev("03:00:05"),
            back_ev("03:03:00", "02:58:00", 175),
        })
        assert.is_false(has(lines, "lease-stuck"))
    end)
end)

describe("incidents modem-log epoch", function()
    setup(function() fake.reset() end)

    it("takes a modem-log epoch from modem_time rather than the poll time", function()
        local lines = incidents.project({
            { t = T("03:10:00"), kind = "modem-log", modem_time = "2026-01-02 03:00:00 UTC",
                id = "4", level = "5", text = "T3 time-out occurred while sending" },
            loss("03:01:00", hosts(0, 6, 6, 6)),
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("03:00:00") .. " " .. T("03:01:00") .. " 1m line"))
        assert.truthy(has(lines, "modem-log: T3 time-out"))
    end)

    it("falls back to t when modem_time does not parse", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "modem-log", modem_time = "unknown",
                id = "4", level = "5", text = "Loss of Sync occurred" },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("03:00:00") .. " " .. T("03:00:00") .. " 0s line"))
    end)
end)

describe("incidents modem-crash end at or after start", function()
    setup(function() fake.reset() end)

    it("starts at the ifdown before boot_epoch and ends at the first ifup after it", function()
        local lines = incidents.project({
            { t = T("03:57:00"), kind = "wan", action = "ifdown" },
            { t = T("03:57:30"), kind = "wan", action = "ifup" },
            { t = T("03:59:00"), kind = "wan", action = "ifup" },
            { t = T("04:00:00"), kind = "modem-boot", boot_epoch = 1767326280, uptime_s = 120 },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("03:57:00") .. " " .. T("03:59:00") .. " 2m modem-crash"))
    end)

    it("lists one crash when the loss pass and the boot pass see the same ifdown", function()
        local lines = incidents.project({
            loss("03:56:50", hosts(22, 22, 22, 22)),
            { t = T("03:57:00"), kind = "wan", action = "ifdown" },
            { t = T("03:59:00"), kind = "wan", action = "ifup" },
            { t = T("04:00:00"), kind = "modem-boot", boot_epoch = 1767326280, uptime_s = 120 },
        })
        local crashes = 0
        for _, l in ipairs(lines) do
            if l:find("modem-crash", 1, true) then crashes = crashes + 1 end
        end
        assert.are.equal(1, crashes)
    end)

    it("does not end at an ifup before boot_epoch when there is no ifdown", function()
        local lines = incidents.project({
            { t = T("03:57:00"), kind = "wan", action = "ifup" },
            { t = T("04:00:00"), kind = "modem-boot", boot_epoch = 1767326280, uptime_s = 120 },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("03:58:00") .. " " .. T("03:58:00") .. " 0s modem-crash"))
    end)
end)

describe("incidents modem-log epoch window", function()
    setup(function() fake.reset() end)

    it("falls back to t for a 1970 modem_time from a just-reset modem", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "modem-log", modem_time = "1970-01-01 00:00:00 UTC",
                id = "4", level = "5", text = "T3 time-out occurred while sending" },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, T("03:00:00") .. " " .. T("03:00:00") .. " 0s line"))
    end)

    it("falls back to t for a modem_time more than five minutes ahead of t", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "modem-log", modem_time = "2026-01-02 03:10:00 UTC",
                id = "4", level = "5", text = "Loss of Sync occurred" },
            { t = T("03:01:00"), kind = "modem-log", modem_time = "2026-01-02 01:00:00 UTC",
                id = "5", level = "5", text = "T3 time-out occurred while sending" },
        })
        assert.are.equal(2, #lines)
        assert.truthy(has(lines, T("03:00:00") .. " " .. T("03:00:00") .. " 0s line"))
    end)
end)

describe("incidents modem-log old but valid time", function()
    setup(function() fake.reset() end)

    it("keeps a days-old modem_time copied by a late poll", function()
        local lines = incidents.project({
            { t = T("03:00:00"), kind = "modem-log", modem_time = "2025-12-28 10:00:00 UTC",
                id = "4", level = "5", text = "T3 time-out occurred while sending" },
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "2025-12-28"))
    end)
end)

describe("incidents lease-stuck action time from after_s", function()
    setup(function() fake.reset() end)

    it("rejects a back whose after_s matches no logged action", function()
        local lines = incidents.project({
            down_ev("03:00:00", "02:58:00"),
            action_ev("03:00:05"),
            back_ev("03:10:00", "02:58:00", 30),
        })
        assert.is_false(has(lines, "lease-stuck"))
    end)

    it("pairs with the logged action that after_s points at", function()
        local lines = incidents.project({
            down_ev("03:00:00", "02:58:00"),
            action_ev("03:00:05"),
            action_ev("03:04:00"),
            back_ev("03:04:30", "02:58:00", 30),
        })
        assert.are.equal(1, #lines)
        assert.truthy(has(lines, "lease-stuck"))
    end)

    it("rejects a back whose after_s puts the action more than 120 s back despite a late action event", function()
        local lines = incidents.project({
            down_ev("03:00:00", "02:58:00"),
            action_ev("03:09:50"),
            back_ev("03:10:00", "02:58:00", 600),
        })
        assert.is_false(has(lines, "lease-stuck"))
    end)
end)
