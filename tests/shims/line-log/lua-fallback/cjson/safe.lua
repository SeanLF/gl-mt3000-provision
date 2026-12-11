local function decode(body)
    if type(body) ~= "string" then return nil end
    local pos, len = 1, #body
    local parse_value
    local function fail() error("bad json", 0) end
    local function ws()
        while pos <= len and body:sub(pos, pos):match("%s") do pos = pos + 1 end
    end
    local function parse_string()
        pos = pos + 1
        local parts = {}
        while pos <= len do
            local c = body:sub(pos, pos)
            if c == '"' then
                pos = pos + 1
                return table.concat(parts)
            elseif c == "\\" then
                local n = body:sub(pos + 1, pos + 1)
                pos = pos + 2
                if n == '"' then parts[#parts + 1] = '"'
                elseif n == "\\" then parts[#parts + 1] = "\\"
                elseif n == "/" then parts[#parts + 1] = "/"
                elseif n == "b" then parts[#parts + 1] = "\b"
                elseif n == "f" then parts[#parts + 1] = "\f"
                elseif n == "n" then parts[#parts + 1] = "\n"
                elseif n == "r" then parts[#parts + 1] = "\r"
                elseif n == "t" then parts[#parts + 1] = "\t"
                elseif n == "u" then
                    local hex = body:sub(pos, pos + 3)
                    if not hex:match("^%x%x%x%x$") then fail() end
                    local cp = tonumber(hex, 16)
                    pos = pos + 4
                    if cp < 128 then
                        parts[#parts + 1] = string.char(cp)
                    elseif utf8 and utf8.char then
                        parts[#parts + 1] = utf8.char(cp)
                    else
                        parts[#parts + 1] = string.char(cp)
                    end
                else
                    fail()
                end
            else
                parts[#parts + 1] = c
                pos = pos + 1
            end
        end
        fail()
    end
    local function parse_number()
        local start = pos
        if body:sub(pos, pos) == "-" then pos = pos + 1 end
        local digits = 0
        while pos <= len and body:sub(pos, pos):match("%d") do
            pos = pos + 1
            digits = digits + 1
        end
        if digits == 0 then fail() end
        if body:sub(pos, pos) == "." then
            pos = pos + 1
            while pos <= len and body:sub(pos, pos):match("%d") do pos = pos + 1 end
        end
        local c = body:sub(pos, pos)
        if c == "e" or c == "E" then
            pos = pos + 1
            c = body:sub(pos, pos)
            if c == "+" or c == "-" then pos = pos + 1 end
            while pos <= len and body:sub(pos, pos):match("%d") do pos = pos + 1 end
        end
        local v = tonumber(body:sub(start, pos - 1))
        if not v then fail() end
        return v
    end
    local function parse_literal(word, val)
        if body:sub(pos, pos + #word - 1) ~= word then fail() end
        pos = pos + #word
        return val
    end
    local function parse_array()
        pos = pos + 1
        local arr = {}
        ws()
        if body:sub(pos, pos) == "]" then
            pos = pos + 1
            return arr
        end
        while true do
            arr[#arr + 1] = parse_value()
            ws()
            local c = body:sub(pos, pos)
            if c == "," then
                pos = pos + 1
            elseif c == "]" then
                pos = pos + 1
                return arr
            else
                fail()
            end
        end
    end
    local function parse_object()
        pos = pos + 1
        local obj = {}
        ws()
        if body:sub(pos, pos) == "}" then
            pos = pos + 1
            return obj
        end
        while true do
            ws()
            if body:sub(pos, pos) ~= '"' then fail() end
            local k = parse_string()
            ws()
            if body:sub(pos, pos) ~= ":" then fail() end
            pos = pos + 1
            obj[k] = parse_value()
            ws()
            local c = body:sub(pos, pos)
            if c == "," then
                pos = pos + 1
            elseif c == "}" then
                pos = pos + 1
                return obj
            else
                fail()
            end
        end
    end
    parse_value = function()
        ws()
        local c = body:sub(pos, pos)
        if c == "{" then return parse_object()
        elseif c == "[" then return parse_array()
        elseif c == '"' then return parse_string()
        elseif c == "t" then return parse_literal("true", true)
        elseif c == "f" then return parse_literal("false", false)
        elseif c == "n" then return parse_literal("null", nil)
        else return parse_number() end
    end
    local ok, result = pcall(function()
        local v = parse_value()
        ws()
        if pos <= len then fail() end
        return v
    end)
    if not ok then return nil end
    return result
end

return { decode = decode }
