package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local legacy = require "ll.legacy"

local T = "2026-01-02T03:04:05+0000"

describe("legacy.parse_line", function()
    setup(function() fake.reset() end)

    it("parses a loss line fully", function()
        local ev = legacy.parse_line(T .. " loss 192.168.0.1 (modem) 0/22, 203.0.113.1 (isp-gw) 1/22, 1.1.1.1 3/22, 8.8.8.8 0/22 lost")
        assert.are.same({
            t = T, kind = "loss", hosts = {
                { host = "192.168.0.1", role = "modem", lost = 0, sent = 22 },
                { host = "203.0.113.1", role = "isp-gw", lost = 1, sent = 22 },
                { host = "1.1.1.1", role = "far", lost = 3, sent = 22 },
                { host = "8.8.8.8", role = "far", lost = 0, sent = 22 },
            },
        }, ev)
    end)

    it("parses a trace line fully", function()
        local ev = legacy.parse_line(T .. " trace 1.1.1.1: 1 192.168.0.1, 2 203.0.113.254, 3 *")
        assert.are.same({
            t = T, kind = "trace", host = "1.1.1.1", hops = {
                { n = 1, ip = "192.168.0.1" }, { n = 2, ip = "203.0.113.254" }, { n = 3 },
            },
        }, ev)
        local none = legacy.parse_line(T .. " trace 8.8.8.8: no output")
        assert.are.same({ t = T, kind = "trace", host = "8.8.8.8", hops = {} }, none)
    end)

    it("parses wan, internet-action and note", function()
        assert.are.same({ t = T, kind = "wan", action = "ifdown" }, legacy.parse_line(T .. " wan ifdown"))
        assert.are.same({ t = T, kind = "internet-action", action = "ifup wan" }, legacy.parse_line(T .. " internet-action ifup wan"))
        assert.are.same({ t = T, kind = "note", msg = "synthetic context" }, legacy.parse_line(T .. " note synthetic context"))
        assert.are.same({ t = T, kind = "modem-unreachable", msg = "no response" }, legacy.parse_line(T .. " modem-unreachable no response"))
    end)

    it("parses internet-down answers and silent gateways", function()
        local ev = legacy.parse_line(T .. " internet-down since 2026-01-02T03:02:00+0000; link up, lease up; gateway 203.0.113.1 silent; modem 192.168.0.1 answers; route: default via 203.0.113.1 dev eth0 | proto static")
        assert.are.same({
            t = T, kind = "internet-down", since = "2026-01-02T03:02:00+0000",
            gateway = "203.0.113.1", gateway_answers = false, modem = "192.168.0.1",
            modem_answers = true, route = "default via 203.0.113.1 dev eth0 | proto static",
        }, ev)
    end)

    it("parses internet-down lines with empty gateway and modem hosts", function()
        local ev = legacy.parse_line(T .. " internet-down since 2026-01-02T03:02:00+0000; link up, lease up; gateway  silent; modem  silent; route: default via 203.0.113.1 dev eth0")
        assert.are.same({
            t = T, kind = "internet-down", since = "2026-01-02T03:02:00+0000",
            gateway_answers = false, modem_answers = false, route = "default via 203.0.113.1 dev eth0",
        }, ev)
    end)

    it("parses internet back and still-down lines", function()
        assert.are.same({ t = T, kind = "internet", state = "back", since = "2026-01-02T03:02:00+0000" },
            legacy.parse_line(T .. " internet back (down since 2026-01-02T03:02:00+0000)"))
        assert.are.same({ t = T, kind = "internet", state = "back", since = "2026-01-02T03:02:00+0000", after_s = 45, action = "ifup wan" },
            legacy.parse_line(T .. " internet back 45s after 'ifup wan' (down since 2026-01-02T03:02:00+0000)"))
        assert.are.same({ t = T, kind = "internet", state = "still-down", after_s = 90, action = "ifup wan" },
            legacy.parse_line(T .. " internet still down 90s after 'ifup wan'; not retrying this outage"))
    end)

    it("parses modem-log, modem-boot and modem-firmware", function()
        assert.are.same({ t = T, kind = "modem-log", modem_time = "2026-01-02 03:04:05 UTC", id = "7", level = "5", text = "synthetic entry" },
            legacy.parse_line(T .. " modem-log [2026-01-02 03:04:05 UTC] 7 lvl5 synthetic entry"))
        assert.are.same({ t = T, kind = "modem-boot", boot_epoch = 1700000000, uptime_s = 60 },
            legacy.parse_line(T .. " modem-boot 1700000000 (2023-11-14T22:13+0000) uptime=60"))
        assert.are.same({ t = T, kind = "modem-firmware", firmware = "fw9", was = "fw8" },
            legacy.parse_line(T .. " modem-firmware fw9 (was fw8)"))
    end)

    it("falls back to a legacy event for anything it cannot parse", function()
        assert.are.same({ t = T, kind = "legacy", text = T .. " mystery-kind something happened" },
            legacy.parse_line(T .. " mystery-kind something happened"))
        assert.are.same({ t = T, kind = "legacy", text = T .. " loss not-a-loss-line" },
            legacy.parse_line(T .. " loss not-a-loss-line"))
        local garbage = legacy.parse_line("just some garbage")
        assert.are.equal("legacy", garbage.kind)
        assert.are.equal("just some garbage", garbage.text)
        assert.is_nil(legacy.parse_line(""))
        assert.is_nil(legacy.parse_line(nil))
    end)

    it("parse_text skips blank lines", function()
        local out = legacy.parse_text(T .. " wan ifup\n\n" .. T .. " wan ifdown\n")
        assert.are.equal(2, #out)
        assert.are.equal("ifup", out[1].action)
        assert.are.equal("ifdown", out[2].action)
    end)
end)
