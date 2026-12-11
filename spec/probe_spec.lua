package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local probe = require "ll.probe"

local function make_obs(overrides)
    local obs = {
        carrier_ok = true,
        wan_up = true,
        internet_ok = true,
        now = "now0",
        action = "ifup wan",
        modem_host = "192.168.0.1",
        down_details = {
            gateway = "198.51.100.1",
            gateway_answers = true,
            modem_answers = true,
            route = "default via 198.51.100.1 dev eth0",
        },
    }
    for k, v in pairs(overrides or {}) do obs[k] = v end
    if overrides and overrides.no_modem then obs.modem_host = nil end
    return obs
end

describe("probe.step", function()
    setup(function() fake.reset() end)

    local cases = {
        {
            name = "carrier down clears an up state with no actions",
            state = { phase = "up", fails = 0 },
            obs = make_obs({ carrier_ok = false, internet_ok = false }),
            expected_state = nil,
            expected_actions = {},
        },
        {
            name = "lease down clears a suspect state with no actions",
            state = { phase = "suspect", fails = 2, since = "since0" },
            obs = make_obs({ wan_up = false, internet_ok = false }),
            expected_state = nil,
            expected_actions = {},
        },
        {
            name = "link down clears a down state with no actions",
            state = { phase = "down", fails = 3, since = "since0" },
            obs = make_obs({ carrier_ok = false, internet_ok = true }),
            expected_state = nil,
            expected_actions = {},
        },
        {
            name = "up and internet answering stays up",
            state = { phase = "up", fails = 0 },
            obs = make_obs({ internet_ok = true }),
            expected_state = nil,
            expected_actions = {},
        },
        {
            name = "suspect and internet answering returns to up",
            state = { phase = "suspect", fails = 2, since = "since0" },
            obs = make_obs({ internet_ok = true }),
            expected_state = nil,
            expected_actions = {},
        },
        {
            name = "down and internet answering logs the return since the outage began",
            state = { phase = "down", fails = 3, since = "since0" },
            obs = make_obs({ internet_ok = true }),
            expected_state = nil,
            expected_actions = {
                { type = "log", kind = "internet", state = "back", since = "since0" },
            },
        },
        {
            name = "down and internet still failing stays down with no actions",
            state = { phase = "down", fails = 3, since = "since0" },
            obs = make_obs({ internet_ok = false }),
            expected_state = { phase = "down", fails = 3, since = "since0" },
            expected_actions = {},
        },
        {
            name = "first failure from up becomes suspect with the current time",
            state = { phase = "up", fails = 0 },
            obs = make_obs({ internet_ok = false }),
            expected_state = { phase = "suspect", fails = 1, since = "now0" },
            expected_actions = {},
        },
        {
            name = "second failure stays suspect and keeps the first failure time",
            state = { phase = "suspect", fails = 1, since = "since0" },
            obs = make_obs({ internet_ok = false }),
            expected_state = { phase = "suspect", fails = 2, since = "since0" },
            expected_actions = {},
        },
        {
            name = "third failure goes down and logs both lines and the action",
            state = { phase = "suspect", fails = 2, since = "since0" },
            obs = make_obs({ internet_ok = false }),
            expected_state = { phase = "down", fails = 3, since = "since0" },
            expected_actions = {
                { type = "log", kind = "internet-down", since = "since0", gateway = "198.51.100.1", gateway_answers = true, modem = "192.168.0.1", modem_answers = true, route = "default via 198.51.100.1 dev eth0" },
                { type = "log", kind = "internet-action", action = "ifup wan" },
                { type = "run_action", command = "ifup wan" },
            },
        },
        {
            name = "third failure reports silent gateway and modem and joins route lines",
            state = { phase = "suspect", fails = 2, since = "since0" },
            obs = make_obs({
                internet_ok = false,
                down_details = {
                    gateway = "198.51.100.1",
                    gateway_answers = false,
                    modem_answers = false,
                    route = "default via 198.51.100.1 dev eth0\nproto static",
                },
            }),
            expected_state = { phase = "down", fails = 3, since = "since0" },
            expected_actions = {
                { type = "log", kind = "internet-down", since = "since0", gateway = "198.51.100.1", gateway_answers = false, modem = "192.168.0.1", modem_answers = false, route = "default via 198.51.100.1 dev eth0 | proto static" },
                { type = "log", kind = "internet-action", action = "ifup wan" },
                { type = "run_action", command = "ifup wan" },
            },
        },
        {
            name = "third failure resolves down details supplied as a function",
            state = { phase = "suspect", fails = 2, since = "since0" },
            obs = make_obs({
                internet_ok = false,
                down_details = function()
                    return {
                        gateway = "198.51.100.1",
                        gateway_answers = true,
                        modem_answers = false,
                        route = "default via 198.51.100.1 dev eth0",
                    }
                end,
            }),
            expected_state = { phase = "down", fails = 3, since = "since0" },
            expected_actions = {
                { type = "log", kind = "internet-down", since = "since0", gateway = "198.51.100.1", gateway_answers = true, modem = "192.168.0.1", modem_answers = false, route = "default via 198.51.100.1 dev eth0" },
                { type = "log", kind = "internet-action", action = "ifup wan" },
                { type = "run_action", command = "ifup wan" },
            },
        },
        {
            name = "third failure with no known modem reports a nil modem",
            state = { phase = "suspect", fails = 2, since = "since0" },
            obs = make_obs({
                internet_ok = false,
                no_modem = true,
                down_details = {
                    gateway = "198.51.100.1",
                    gateway_answers = false,
                    modem_answers = false,
                    route = "default via 198.51.100.1 dev eth0",
                },
            }),
            expected_state = { phase = "down", fails = 3, since = "since0" },
            expected_actions = {
                { type = "log", kind = "internet-down", since = "since0", gateway = "198.51.100.1", gateway_answers = false, route = "default via 198.51.100.1 dev eth0" },
                { type = "log", kind = "internet-action", action = "ifup wan" },
                { type = "run_action", command = "ifup wan" },
            },
        },
    }

    for _, c in ipairs(cases) do
        it(c.name, function()
            local state, actions = probe.step(c.state, c.obs)
            if c.expected_state then
                assert.are.same(c.expected_state, state)
            else
                assert.is_nil(state)
            end
            assert.are.same(c.expected_actions, actions)
        end)
    end
end)

describe("probe state file format", function()
    setup(function() fake.reset() end)

    it("parses empty, suspect, down and garbage state text", function()
        assert.are.same({ phase = "up", fails = 0 }, probe.parse_state(""))
        assert.are.same({ phase = "up", fails = 0 }, probe.parse_state(nil))
        assert.are.same({ phase = "up", fails = 0 }, probe.parse_state("garbage"))
        assert.are.same({ phase = "suspect", fails = 2, since = "since0" }, probe.parse_state("2 since0"))
        assert.are.same({ phase = "down", fails = 3, since = "since0" }, probe.parse_state("down since since0"))
    end)

    it("encodes state in the persisted text shapes", function()
        assert.is_nil(probe.encode_state(nil))
        assert.is_nil(probe.encode_state({ phase = "up", fails = 0 }))
        assert.are.equal("1 since0", probe.encode_state({ phase = "suspect", fails = 1, since = "since0" }))
        assert.are.equal("down since since0", probe.encode_state({ phase = "down", fails = 3, since = "since0" }))
    end)
end)
