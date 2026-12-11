package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local events = require "ll.events"

local T = "2026-01-02T03:04:05+0000"

local function samples()
    return {
        wan = { t = T, kind = "wan", action = "ifup" },
        loss = { t = T, kind = "loss", hosts = {
            { host = "192.168.0.1", role = "modem", lost = 0, sent = 22 },
            { host = "203.0.113.1", role = "isp-gw", lost = 1, sent = 22 },
            { host = "1.1.1.1", role = "far", lost = 3, sent = 22 },
        } },
        trace = { t = T, kind = "trace", host = "1.1.1.1", hops = {
            { n = 1, ip = "192.168.0.1" }, { n = 2, ip = "203.0.113.254" }, { n = 3 },
        } },
        ["internet-down"] = { t = T, kind = "internet-down", since = "2026-01-02T03:02:00+0000",
            gateway = "203.0.113.1", gateway_answers = false, modem = "192.168.0.1",
            modem_answers = false, route = "default via 203.0.113.1 dev eth0" },
        ["internet-action"] = { t = T, kind = "internet-action", action = "ifup wan" },
        internet = { t = T, kind = "internet", state = "back", since = "2026-01-02T03:02:00+0000", after_s = 45, action = "ifup wan" },
        ["modem-log"] = { t = T, kind = "modem-log", modem_time = "2026-01-02 03:04:05 UTC", id = "1", level = "5", text = "synthetic one" },
        ["modem-boot"] = { t = T, kind = "modem-boot", boot_epoch = 1700000000, uptime_s = 60 },
        ["modem-firmware"] = { t = T, kind = "modem-firmware", firmware = "19.3A01-00", was = "19.3A00-00" },
        ["modem-unreachable"] = { t = T, kind = "modem-unreachable", msg = "no response" },
        ["modem-reachable"] = { t = T, kind = "modem-reachable", msg = "" },
        ["modem-api-error"] = { t = T, kind = "modem-api-error", msg = "no data from /api/v1/modem" },
        ["modem-login-failed"] = { t = T, kind = "modem-login-failed", msg = "stopping until mise run apply resets /etc/line-log/login-failed" },
        ["modem-remotelog"] = { t = T, kind = "modem-remotelog", msg = "set to 203.0.113.10:514 (was enable=false 0:0)" },
        note = { t = T, kind = "note", msg = "synthetic context" },
        legacy = { t = T, kind = "legacy", text = "synthetic legacy remainder" },
    }
end

describe("events samples", function()
    before_each(function() fake.reset() end)

    it("writes one sample event of every kind for schema validation", function()
        os.execute("mkdir -p build/sample-events")
        for kind, ev in pairs(samples()) do
            local line = events.encode(ev)
            assert.is_false(line:find("\n", 1, true) ~= nil)
            local f = assert(io.open("build/sample-events/" .. kind .. ".json", "w"))
            f:write(line .. "\n")
            f:close()
        end
    end)

    it("encodes nulls for trace hops, the gated modem and a plain return", function()
        local down = { t = T, kind = "internet-down", since = T, gateway_answers = false, route = "" }
        local decoded = events.decode(events.encode(down))
        assert.are.same({ t = T, kind = "internet-down", since = T, gateway_answers = false, route = "" }, decoded)
        local line = events.encode({ t = T, kind = "trace", host = "1.1.1.1", hops = { { n = 1 } } })
        assert.truthy(line:find('"ip":null', 1, true))
        local back = events.decode(events.encode({ t = T, kind = "internet", state = "back", since = T }))
        assert.are.same({ t = T, kind = "internet", state = "back", since = T }, back)
    end)

    it("keeps an event whose text contains a newline on one line", function()
        local ev = { t = T, kind = "modem-log", modem_time = "2026-01-02 03:04:05 UTC",
            id = "9", level = "5", text = "synthetic\nforged-looking second line" }
        local line = events.encode(ev)
        assert.is_nil(line:find("\n", 1, true))
        local round = events.decode(line)
        assert.are.equal("synthetic\nforged-looking second line", round.text)
        events.append({ kind = "modem-log", modem_time = ev.modem_time, id = "9", level = "5", text = ev.text })
        local stored = fake.files["/fake-line-log/events.jsonl"]
        assert.truthy(stored)
        local count = 0
        for _ in stored:gmatch("\n") do count = count + 1 end
        assert.are.equal(1, count)
    end)

    it("formats every sample as one human-readable line", function()
        for kind, ev in pairs(samples()) do
            local line = events.format(ev)
            assert.is_nil(line:find("\n", 1, true), kind)
            assert.truthy(line:find(kind, 1, true) ~= nil or kind == "legacy", kind)
        end
        assert.are.equal(T .. " wan ifup", events.format(samples().wan))
        assert.are.equal(T .. " loss 192.168.0.1 (modem) 0/22, 203.0.113.1 (isp-gw) 1/22, 1.1.1.1 3/22 lost",
            events.format(samples().loss))
        assert.are.equal(T .. " trace 1.1.1.1: 1 192.168.0.1, 2 203.0.113.254, 3 *",
            events.format(samples().trace))
        assert.are.equal(T .. " modem-boot 1700000000 uptime=60", events.format(samples()["modem-boot"]))
        assert.are.equal(T .. " modem-firmware 19.3A01-00 (was 19.3A00-00)", events.format(samples()["modem-firmware"]))
    end)

    it("formats a modem log text with a newline onto one line", function()
        local line = events.format({ t = T, kind = "modem-log", modem_time = "2026-01-02 03:04:05 UTC",
            id = "1", level = "5", text = "synthetic\nsecond" })
        assert.are.equal(T .. " modem-log [2026-01-02 03:04:05 UTC] 1 lvl5 synthetic second", line)
    end)

    it("rejects undecodable lines", function()
        assert.is_nil(events.decode(""))
        assert.is_nil(events.decode("not json"))
        assert.is_nil(events.decode(nil))
    end)
end)
