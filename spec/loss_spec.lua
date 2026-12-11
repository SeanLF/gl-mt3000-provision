package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local loss = require "ll.loss"

local function entry(host, role, sent, got)
    return { host = host, role = role, sent = sent, got = got }
end

local function host(hostname, role, lost, sent)
    return { host = hostname, role = role, lost = lost, sent = sent }
end

describe("loss.parse_ping", function()
    setup(function() fake.reset() end)

    local cases = {
        { name = "parses a good ping summary", output = "22 packets transmitted, 20 packets received, 9% packet loss", wanted_sent = 22, wanted_got = 20 },
        { name = "parses a complete loss summary", output = "4 packets transmitted, 0 packets received, 100% packet loss", wanted_sent = 4, wanted_got = 0 },
        { name = "empty output counts as the default sent and none received", output = "", wanted_sent = 4, wanted_got = 0 },
        { name = "garbage output counts as the default sent and none received", output = "garbage\n", wanted_sent = 4, wanted_got = 0 },
        { name = "a partial summary falls back to the defaults", output = "4 packets transmitted, ", wanted_sent = 4, wanted_got = 0 },
    }
    for _, c in ipairs(cases) do
        it(c.name, function()
            local sent, got = loss.parse_ping(c.output, 4)
            assert.are.equal(c.wanted_sent, sent)
            assert.are.equal(c.wanted_got, got)
        end)
    end
end)

describe("loss.summarize", function()
    setup(function() fake.reset() end)

    local gw = "198.51.100.1"
    local cases = {
        {
            name = "no loss anywhere",
            entries = {
                entry(gw, "isp-gw", 4, 4),
                entry("1.1.1.1", "far", 4, 4),
                entry("8.8.8.8", "far", 4, 4),
            },
            lost_any = false,
            hosts = { host(gw, "isp-gw", 0, 4), host("1.1.1.1", "far", 0, 4), host("8.8.8.8", "far", 0, 4) },
            trace = false,
            nfar = 2,
        },
        {
            name = "loss on one far host only does not trace",
            entries = {
                entry(gw, "isp-gw", 4, 4),
                entry("1.1.1.1", "far", 4, 2),
                entry("8.8.8.8", "far", 4, 4),
            },
            lost_any = true,
            hosts = { host(gw, "isp-gw", 0, 4), host("1.1.1.1", "far", 2, 4), host("8.8.8.8", "far", 0, 4) },
            trace = false,
            nfar = 2,
        },
        {
            name = "every far host down at least half and gateways clean traces",
            entries = {
                entry(gw, "isp-gw", 4, 4),
                entry("1.1.1.1", "far", 4, 0),
                entry("8.8.8.8", "far", 4, 1),
            },
            lost_any = true,
            hosts = { host(gw, "isp-gw", 0, 4), host("1.1.1.1", "far", 4, 4), host("8.8.8.8", "far", 3, 4) },
            trace = true,
            nfar = 2,
        },
        {
            name = "far hosts losing exactly half traces",
            entries = {
                entry(gw, "isp-gw", 4, 4),
                entry("1.1.1.1", "far", 4, 2),
                entry("8.8.8.8", "far", 4, 2),
            },
            lost_any = true,
            hosts = { host(gw, "isp-gw", 0, 4), host("1.1.1.1", "far", 2, 4), host("8.8.8.8", "far", 2, 4) },
            trace = true,
            nfar = 2,
        },
        {
            name = "gateway losing exactly a quarter still traces",
            entries = {
                entry(gw, "isp-gw", 4, 3),
                entry("1.1.1.1", "far", 4, 0),
                entry("8.8.8.8", "far", 4, 0),
            },
            lost_any = true,
            hosts = { host(gw, "isp-gw", 1, 4), host("1.1.1.1", "far", 4, 4), host("8.8.8.8", "far", 4, 4) },
            trace = true,
            nfar = 2,
        },
        {
            name = "gateway losing more than a quarter does not trace",
            entries = {
                entry(gw, "isp-gw", 4, 2),
                entry("1.1.1.1", "far", 4, 0),
                entry("8.8.8.8", "far", 4, 0),
            },
            lost_any = true,
            hosts = { host(gw, "isp-gw", 2, 4), host("1.1.1.1", "far", 4, 4), host("8.8.8.8", "far", 4, 4) },
            trace = false,
            nfar = 2,
        },
        {
            name = "modem and isp gateway roles both count as gateways",
            entries = {
                entry("192.168.0.1", "modem", 4, 4),
                entry(gw, "isp-gw", 4, 3),
                entry("1.1.1.1", "far", 4, 0),
            },
            lost_any = true,
            hosts = { host("192.168.0.1", "modem", 0, 4), host(gw, "isp-gw", 1, 4), host("1.1.1.1", "far", 4, 4) },
            trace = true,
            nfar = 1,
        },
        {
            name = "no far hosts never traces",
            entries = {
                entry(gw, "isp-gw", 4, 0),
            },
            lost_any = true,
            hosts = { host(gw, "isp-gw", 4, 4) },
            trace = false,
            nfar = 0,
        },
    }
    for _, c in ipairs(cases) do
        it(c.name, function()
            local summary = loss.summarize(c.entries)
            assert.are.equal(c.lost_any, summary.lost_any)
            assert.are.same(c.hosts, summary.hosts)
            assert.are.equal(c.trace, summary.trace)
            assert.are.equal(c.nfar, summary.nfar)
        end)
    end
end)
