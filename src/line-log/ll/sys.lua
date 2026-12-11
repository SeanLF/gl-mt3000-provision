local M = {}

M.dir = os.getenv("LINE_LOG_DIR") or "/etc/line-log"
M.tmp = os.getenv("LINE_LOG_TMP") or "/tmp"
M.carrier = os.getenv("LINE_LOG_CARRIER") or "/sys/class/net/eth0/carrier"

function M.getenv(name)
    return os.getenv(name)
end

function M.execute(cmd)
    return os.execute(cmd)
end

function M.popen_read(cmd)
    local p = assert(io.popen(cmd))
    local s = p:read("a")
    p:close()
    return s or ""
end

function M.read_file(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("a")
    f:close()
    return s
end

function M.open_read(path)
    return io.open(path, "r")
end

function M.stdin_lines()
    return io.lines()
end

function M.write_file(path, content)
    local f = assert(io.open(path, "w"))
    f:write(content)
    f:close()
    return true
end

function M.append_file(path, content)
    local f = assert(io.open(path, "a"))
    f:write(content)
    f:close()
    return true
end

function M.remove(path)
    return os.remove(path)
end

function M.time()
    return os.time()
end

function M.date(fmt, when)
    return os.date(fmt, when)
end

function M.q(value)
    return "'" .. tostring(value):gsub("'", "'\\''") .. "'"
end

function M.print_line(s)
    print(s)
end

function M.write_err(s)
    io.stderr:write(s)
end

function M.exit(code)
    return os.exit(code)
end

return M
