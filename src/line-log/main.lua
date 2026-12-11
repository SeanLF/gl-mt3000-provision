local sys = require "ll.sys"
local events = require "ll.events"
local modem = require "ll.modem"
local net = require "ll.net"
local probe = require "ll.probe"
local heartbeat = require "ll.heartbeat"

local cmd = arg[1]
sys.execute("mkdir -p " .. sys.q(sys.dir))
local modem_host = modem.BRIDGE
if cmd == "modem" or cmd == "probe" then
    local gw = net.wan_gateway()
    if gw == "192.168.0.1" then modem_host = gw end
end
if cmd == "wan" then
    events.append("wan", arg[2] or "?")
elseif cmd == "modem" then
    modem.poll(modem_host)
elseif cmd == "probe" then
    probe.run(modem_host)
elseif cmd == "heartbeat" then
    heartbeat.run()
elseif cmd == "selftest" then
    local got = modem.pbkdf2_hex("passwd", "salt", 1, 16)
    if got ~= "55ac046e56e3089fec1691c22544b605" then
        sys.write_err("line-log selftest FAILED: " .. got .. "\n")
        sys.exit(1)
    end
    sys.print_line("line-log selftest ok")
else
    sys.write_err("usage: line-log wan <action> | modem | probe | heartbeat | selftest\n")
    sys.exit(2)
end
