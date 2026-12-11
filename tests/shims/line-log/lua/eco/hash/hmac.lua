local function sum(algo, key, msg)
    if #key > 64 then key = algo(key) end
    key = key .. string.rep("\0", 64 - #key)
    local ipad, opad = {}, {}
    for i = 1, 64 do
        local b = key:byte(i)
        ipad[i] = string.char(b ~ 0x36)
        opad[i] = string.char(b ~ 0x5c)
    end
    return algo(table.concat(opad) .. algo(table.concat(ipad) .. msg))
end

return { sum = sum }
