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
    stdin_text = "",
    execute_ok = true,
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
    fake.stdin_text = ""
    fake.execute_ok = true
end

function fake.getenv(name)
    return fake.env[name]
end

function fake.execute(cmd)
    fake.commands[#fake.commands + 1] = cmd
    return fake.execute_ok
end

function fake.open_read(path)
    local content = fake.files[path]
    if content == nil then return nil end
    local pos = { value = 0 }
    local handle = {}
    function handle.seek(_self, whence, offset)
        if whence == "set" then
            pos.value = offset or 0
        elseif whence == "end" then
            pos.value = #content + (offset or 0)
        elseif whence == "cur" then
            pos.value = pos.value + (offset or 0)
        end
        return pos.value
    end
    function handle.read(_self, what)
        if what == "a" then
            local s = content:sub(pos.value + 1)
            pos.value = #content
            return s
        end
        local nl = content:find("\n", pos.value + 1, true)
        local line
        if nl then
            line = content:sub(pos.value + 1, nl - 1)
            pos.value = nl
        else
            line = content:sub(pos.value + 1)
            pos.value = #content
        end
        if line == "" and pos.value >= #content then return nil end
        return line
    end
    function handle.close(_self) return true end
    function handle.lines(_self)
        return function()
            return handle.read(handle)
        end
    end
    return handle
end

function fake.stdin_lines()
    local text = fake.stdin_text or ""
    local i = 1
    return function()
        if i > #text then return nil end
        local nl = text:find("\n", i, true)
        if nl then
            local line = text:sub(i, nl - 1)
            i = nl + 1
            return line
        end
        local line = text:sub(i)
        i = #text + 1
        return line
    end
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
