package.path = "spec/?.lua;" .. package.path
local fake = require "fake_sys"
package.loaded["ll.sys"] = fake
local trace = require "ll.trace"

local function hop(n, ip)
    return { n = n, ip = ip }
end

describe("trace.parse", function()
    setup(function() fake.reset() end)

    local cases = {
        {
            name = "parses hops and starred hops",
            output = "traceroute to 1.1.1.1 (1.1.1.1)\n 1 192.168.0.1 1.0 ms\n 2 198.51.100.254 2.0 ms\n 3 * * *\n",
            expected = { hop(1, "192.168.0.1"), hop(2, "198.51.100.254"), hop(3, nil) },
        },
        {
            name = "empty output has no hops",
            output = "",
            expected = {},
        },
        {
            name = "garbage output has no hops",
            output = "garbage\nmore garbage\n",
            expected = {},
        },
        {
            name = "a header alone has no hops",
            output = "traceroute to 1.1.1.1 (1.1.1.1)\n",
            expected = {},
        },
        {
            name = "a hop line needs a preceding newline as before",
            output = " 1 192.168.0.1 1.0 ms\n",
            expected = {},
        },
        {
            name = "extra whitespace between hop number and address is tolerated",
            output = "traceroute to 8.8.8.8\n  1\t203.0.113.1 1.0 ms\n",
            expected = { hop(1, "203.0.113.1") },
        },
    }
    for _, c in ipairs(cases) do
        it(c.name, function()
            assert.are.same(c.expected, trace.parse(c.output))
        end)
    end
end)

describe("trace.format and last_answering", function()
    setup(function() fake.reset() end)

    it("joins parsed hops and reports no output when there are none", function()
        assert.are.equal("1 192.168.0.1, 2 *", trace.format("traceroute\n 1 192.168.0.1 1 ms\n 2 * * *\n"))
        assert.are.equal("no output", trace.format(""))
        assert.are.equal("no output", trace.format("garbage\n"))
    end)

    it("finds the last answering hop", function()
        local hops = trace.parse("traceroute\n 1 192.168.0.1 1 ms\n 2 * * *\n 3 203.0.113.9 1 ms\n 4 * * *\n")
        assert.are.same({ n = 3, ip = "203.0.113.9" }, trace.last_answering(hops))
        assert.is_nil(trace.last_answering({}))
        assert.is_nil(trace.last_answering({ hop(1, nil) }))
    end)
end)
