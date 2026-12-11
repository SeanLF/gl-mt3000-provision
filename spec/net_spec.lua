package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local net = require "ll.net"

local GW_CMD = "ifstatus wan | jsonfilter -e '@.route[@.target=\"0.0.0.0\"].nexthop' 2>/dev/null"
local NEIGH_CMD = "ip neigh show '192.168.0.1' dev eth0 2>/dev/null"

local function set_gw(gw)
    fake.popen_outputs[GW_CMD] = gw .. "\n"
end

local function set_neigh(mac)
    if mac then
        fake.popen_outputs[NEIGH_CMD] = "192.168.0.1 dev eth0 lladdr " .. mac .. " REACHABLE\n"
    else
        fake.popen_outputs[NEIGH_CMD] = ""
    end
end

describe("net.parse_neigh", function()
    before_each(function() fake.reset() end)

    it("extracts the lladdr field", function()
        assert.are.equal("02:00:00:00:00:01", net.parse_neigh("192.168.0.1 dev eth0 lladdr 02:00:00:00:00:01 REACHABLE\n"))
        assert.is_nil(net.parse_neigh("192.168.0.1 dev eth0 FAILED\n"))
        assert.is_nil(net.parse_neigh(""))
        assert.is_nil(net.parse_neigh(nil))
    end)
end)

describe("net.modem_address gate", function()
    before_each(function() fake.reset() end)

    it("accepts the gateway when its MAC matches modem.mac case-insensitively", function()
        set_gw("192.168.0.1")
        set_neigh("02:00:00:00:00:ab")
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:AB\n"
        assert.are.equal("192.168.0.1", net.modem_address())
    end)

    it("rejects the gateway when its MAC differs", function()
        set_gw("192.168.0.1")
        set_neigh("02:00:00:00:00:02")
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.is_nil(net.modem_address())
    end)

    it("rejects when modem.mac is missing or blank", function()
        set_gw("192.168.0.1")
        set_neigh("02:00:00:00:00:01")
        assert.is_nil(net.modem_address())
        fake.files["/fake-line-log/modem.mac"] = "\n"
        assert.is_nil(net.modem_address())
    end)

    it("rejects when there is no neighbour entry", function()
        set_gw("192.168.0.1")
        set_neigh(nil)
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.is_nil(net.modem_address())
    end)

    it("rejects when there is no WAN gateway", function()
        set_gw("")
        set_neigh("02:00:00:00:00:01")
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.is_nil(net.modem_address())
    end)
end)

describe("net.ping_modem_address", function()
    before_each(function() fake.reset() end)

    it("keeps the modem when its neighbour entry has no MAC, as while it is down", function()
        set_gw("192.168.0.1")
        set_neigh(nil)
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.are.equal("192.168.0.1", net.ping_modem_address())
    end)

    it("accepts a matching MAC", function()
        set_gw("192.168.0.1")
        set_neigh("02:00:00:00:00:01")
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.are.equal("192.168.0.1", net.ping_modem_address())
    end)

    it("rejects a different MAC", function()
        set_gw("192.168.0.1")
        set_neigh("02:00:00:00:00:02")
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.is_nil(net.ping_modem_address())
    end)

    it("rejects when modem.mac is missing", function()
        set_gw("192.168.0.1")
        set_neigh(nil)
        assert.is_nil(net.ping_modem_address())
    end)
end)

describe("net.modem_gate_state", function()
    before_each(function() fake.reset() end)

    local function gate()
        local state, gw = net.modem_gate_state()
        return state, gw
    end

    it("reports match when the MAC matches", function()
        set_gw("192.168.0.1")
        set_neigh("02:00:00:00:00:01")
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.are.same({ "match", "192.168.0.1" }, { gate() })
    end)

    it("reports no-lladdr when modem.mac is set but the neighbour entry has no lladdr", function()
        set_gw("192.168.0.1")
        set_neigh(nil)
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.are.same({ "no-lladdr", "192.168.0.1" }, { gate() })
    end)

    it("reports different when the MAC differs", function()
        set_gw("192.168.0.1")
        set_neigh("02:00:00:00:00:02")
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        local state = gate()
        assert.are.equal("different", state)
    end)

    it("reports unknown when modem.mac is missing or there is no gateway", function()
        set_gw("192.168.0.1")
        set_neigh("02:00:00:00:00:01")
        assert.are.equal("unknown", gate())
        set_gw("")
        fake.files["/fake-line-log/modem.mac"] = "02:00:00:00:00:01\n"
        assert.are.equal("unknown", gate())
    end)
end)
