local existing = package.loaded["fake_sys"]
if existing then return existing end

local fake = {
    dir = "/fake-line-log",
    tmp = "/fake-tmp",
    carrier = "/fake-carrier",
    files = {},
    env = {},
    commands = {},
    popen_outputs = {},
    stderr = {},
    stdout = {},
    now_epoch = 1700000000,
    date_text = "2026-01-02T03:04:05+0000",
}

function fake.reset()
    fake.files = {}
    fake.env = {
        LINE_LOG_LOSS_COUNT = "4",
        LINE_LOG_LOSS_HOSTS = "1.1.1.1 8.8.8.8",
        LINE_LOG_PROBE_TARGETS = "1.1.1.1 8.8.8.8 9.9.9.9",
        LINE_LOG_PROBE_ACTION = "ifup wan",
    }
    fake.commands = {}
    fake.popen_outputs = {}
    fake.stderr = {}
    fake.stdout = {}
    fake.dir = "/fake-line-log"
    fake.tmp = "/fake-tmp"
    fake.carrier = "/fake-carrier"
    fake.now_epoch = 1700000000
    fake.date_text = "2026-01-02T03:04:05+0000"
end

function fake.getenv(name)
    return fake.env[name]
end

function fake.execute(cmd)
    fake.commands[#fake.commands + 1] = cmd
    return true
end

function fake.popen_read(cmd)
    fake.commands[#fake.commands + 1] = cmd
    return fake.popen_outputs[cmd] or ""
end

function fake.read_file(path)
    return fake.files[path]
end

function fake.write_file(path, content)
    fake.files[path] = content
    return true
end

function fake.append_file(path, content)
    fake.files[path] = (fake.files[path] or "") .. content
    return true
end

function fake.remove(path)
    fake.files[path] = nil
    return true
end

function fake.time()
    return fake.now_epoch
end

function fake.date(fmt, when)
    if when then return "date-" .. tostring(when) end
    return fake.date_text
end

function fake.q(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

function fake.print_line(s)
    fake.stdout[#fake.stdout + 1] = s
end

function fake.write_err(s)
    fake.stderr[#fake.stderr + 1] = s
end

function fake.exit(code)
    error("exit " .. tostring(code), 0)
end

package.loaded["fake_sys"] = fake
fake.reset()

return fake
