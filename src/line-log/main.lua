local sys = require "ll.sys"
local events = require "ll.events"
local modem = require "ll.modem"
local net = require "ll.net"
local probe = require "ll.probe"
local heartbeat = require "ll.heartbeat"

local cmd = arg[1]
if cmd ~= "show" then sys.execute("mkdir -p " .. sys.q(sys.dir)) end
if cmd == "wan" then
    events.append({ kind = "wan", action = arg[2] or "?" })
elseif cmd == "modem" then
    local gate, gw = net.modem_gate_state()
    if gate == "match" then
        modem.poll(gw)
    elseif gate == "no-lladdr" then
        modem.poll_reachability()
    end
elseif cmd == "probe" then
    probe.run(net.ping_modem_address())
elseif cmd == "heartbeat" then
    heartbeat.run()
elseif cmd == "show" then
    for line in sys.stdin_lines() do
        local ev = events.decode(line)
        if ev then sys.print_line(events.format(ev)) end
    end
elseif cmd == "selftest" then
    local got = modem.pbkdf2_hex("passwd", "salt", 1, 16)
    if got ~= "55ac046e56e3089fec1691c22544b605" then
        sys.write_err("line-log selftest FAILED: " .. got .. "\n")
        sys.exit(1)
    end
    sys.print_line("line-log selftest ok")
else
    sys.write_err("usage: line-log wan <action> | modem | probe | heartbeat | show | selftest\n")
    sys.exit(2)
end
