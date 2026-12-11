package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local heartbeat = require "ll.heartbeat"

local EVENTS = "/fake-line-log/events.jsonl"
local OFFSET = "/fake-line-log/hc.offset"
local BODY = "/fake-tmp/line-log.hc.body"

local function line1()
    return '{"t":"2026-01-02T03:00:00+0000","kind":"wan","action":"ifup"}\n'
end

local function line2()
    return '{"t":"2026-01-02T03:01:00+0000","kind":"wan","action":"ifdown"}\n'
end

local captured
local original_execute

local function install_capture()
    original_execute = fake.execute
    fake.execute = function(cmd)
        fake.commands[#fake.commands + 1] = cmd
        captured = fake.files[BODY]
        return fake.execute_ok
    end
end

local function restore_capture()
    fake.execute = original_execute
end

describe("heartbeat seek and offset", function()
    before_each(function()
        fake.reset()
        captured = nil
        install_capture()
        fake.files["/fake-line-log/hc.url"] = "https://example.invalid/ping\n"
    end)

    after_each(function()
        restore_capture()
    end)

    it("sends only events past the saved offset and advances on success", function()
        fake.files[EVENTS] = line1()
        fake.files[OFFSET] = tostring(#line1())
        fake.files[EVENTS] = fake.files[EVENTS] .. line2()
        heartbeat.run()
        assert.are.equal("2026-01-02T03:01:00+0000 wan ifdown\n", captured)
        assert.are.equal(tostring(#(line1() .. line2())), fake.files[OFFSET])
        heartbeat.run()
        assert.are.equal("", captured)
    end)

    it("does not advance the offset when the ping fails", function()
        fake.files[EVENTS] = line1() .. line2()
        fake.files[OFFSET] = tostring(#line1())
        fake.execute_ok = false
        heartbeat.run()
        assert.are.equal("2026-01-02T03:01:00+0000 wan ifdown\n", captured)
        assert.are.equal(tostring(#line1()), fake.files[OFFSET])
        fake.execute_ok = true
        heartbeat.run()
        assert.are.equal(tostring(#(line1() .. line2())), fake.files[OFFSET])
    end)

    it("resets the offset to the start when it is past the end of the file", function()
        fake.files[EVENTS] = line1() .. line2()
        fake.files[OFFSET] = "999999"
        heartbeat.run()
        assert.are.equal("2026-01-02T03:00:00+0000 wan ifup\n2026-01-02T03:01:00+0000 wan ifdown\n", captured)
        assert.are.equal(tostring(#(line1() .. line2())), fake.files[OFFSET])
    end)

    it("renders a modem log line with a newline as one formatted line", function()
        local line = '{"t":"2026-01-02T03:02:00+0000","kind":"modem-log","modem_time":"2026-01-02 03:02:00 UTC","id":"3","level":"5","text":"synthetic\\ntwo"}\n'
        fake.files[EVENTS] = line
        fake.files[OFFSET] = "0"
        heartbeat.run()
        assert.are.equal("2026-01-02T03:02:00+0000 modem-log [2026-01-02 03:02:00 UTC] 3 lvl5 synthetic two\n", captured)
    end)
end)
