local M = {}

local function escape(value)
    local slash = string.char(92)
    local replacements = {
        ['"'] = slash .. '"', ['\\'] = slash .. slash,
        ['\b'] = slash .. 'b', ['\f'] = slash .. 'f',
        ['\n'] = slash .. 'n', ['\r'] = slash .. 'r', ['\t'] = slash .. 't',
    }
    local parts = { '"' }
    for index = 1, #value do
        local char = value:sub(index, index)
        local byte = value:byte(index)
        if replacements[char] then
            parts[#parts + 1] = replacements[char]
        elseif byte < 32 then
            parts[#parts + 1] = slash .. 'u' .. string.format('%04x', byte)
        else
            parts[#parts + 1] = char
        end
    end
    parts[#parts + 1] = '"'
    return table.concat(parts)
end

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) ~= math.huge
end

local function arrayLength(value)
    local max, count = 0, 0
    for key in pairs(value) do
        if type(key) ~= 'number' or key < 1 or key % 1 ~= 0 then return nil end
        max, count = math.max(max, key), count + 1
    end
    if max ~= count or count == 0 then return nil end
    return max
end

local function encodeValue(value, seen, depth)
    local kind = type(value)
    if value == nil then return 'null' end
    if kind == 'boolean' then return value and 'true' or 'false' end
    if kind == 'number' then
        if not finite(value) then error('non_finite_number') end
        return string.format('%.10g', value)
    end
    if kind == 'string' then return escape(value) end
    if kind ~= 'table' then error('unsupported_json_type') end
    if depth > 16 then error('json_depth_limit') end
    if seen[value] then error('json_cycle') end
    seen[value] = true

    local length = arrayLength(value)
    local items = {}
    if length then
        for index = 1, length do items[#items + 1] = encodeValue(value[index], seen, depth + 1) end
        seen[value] = nil
        return '[' .. table.concat(items, ',') .. ']'
    end

    local keys = {}
    for key in pairs(value) do
        if type(key) ~= 'string' then error('json_object_key_must_be_string') end
        keys[#keys + 1] = key
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        items[#items + 1] = escape(key) .. ':' .. encodeValue(value[key], seen, depth + 1)
    end
    seen[value] = nil
    return '{' .. table.concat(items, ',') .. '}'
end

function M.encode(value)
    return encodeValue(value, {}, 0)
end

local function boundedString(value, limit)
    if #value <= limit then return value end
    local marker = '...[truncated]'
    if limit <= #marker then return value:sub(1, limit) end
    return value:sub(1, limit - #marker) .. marker
end

local function safeUserdataString(value, limit)
    local ok, result = pcall(tostring, value)
    if ok and type(result) == 'string' then
        return boundedString('[userdata] ' .. result, limit)
    end
    return '[userdata]'
end

function M.sanitize(value, options)
    options = type(options) == 'table' and options or {}
    local maxDepth = options.maxDepth or 16
    local maxStringBytes = options.maxStringBytes or 4096
    local maxArrayItems = options.maxArrayItems or 2048
    local maxObjectFields = options.maxObjectFields or 512
    local seen = {}

    local function visit(current, depth)
        local kind = type(current)
        if current == nil or kind == 'boolean' then return current end
        if kind == 'number' then
            if finite(current) then return current end
            return '[non_finite_number]'
        end
        if kind == 'string' then return boundedString(current, maxStringBytes) end
        if kind == 'userdata' then return safeUserdataString(current, maxStringBytes) end
        if kind ~= 'table' then return '[unsupported_' .. kind .. ']' end
        if depth > maxDepth then return '[json_depth_limit]' end
        if seen[current] then return '[cycle]' end
        seen[current] = true

        local lengthOk, length = pcall(arrayLength, current)
        if lengthOk and length then
            local result = {}
            local count = math.min(length, maxArrayItems)
            for index = 1, count do
                local itemOk, item = pcall(function() return current[index] end)
                if itemOk then
                    result[#result + 1] = visit(item, depth + 1)
                else
                    result[#result + 1] = '[unreadable]'
                end
            end
            if length > count then
                result[#result + 1] = '[truncated ' .. tostring(length - count) .. ' array items]'
            end
            seen[current] = nil
            return result
        end

        local keysOk, keys = pcall(function()
            local result = {}
            for key in pairs(current) do result[#result + 1] = key end
            return result
        end)
        if not keysOk then
            seen[current] = nil
            return '[unreadable_table]'
        end
        table.sort(keys, function(left, right)
            local leftKey, rightKey = tostring(left), tostring(right)
            if type(left) == type(right) then return leftKey < rightKey end
            return type(left) < type(right)
        end)
        local result, used = {}, 0
        for _, key in ipairs(keys) do
            if used >= maxObjectFields then break end
            local keyOk, keyName = pcall(function()
                if type(key) == 'string' then return boundedString(key, maxStringBytes) end
                if type(key) == 'number' and finite(key) then return tostring(key) end
                return '[key:' .. type(key) .. ']'
            end)
            if keyOk then
                local uniqueName, suffix = keyName, 1
                while result[uniqueName] ~= nil do
                    suffix = suffix + 1
                    uniqueName = keyName .. '#' .. tostring(suffix)
                end
                local itemOk, item = pcall(function() return current[key] end)
                if itemOk then
                    result[uniqueName] = visit(item, depth + 1)
                else
                    result[uniqueName] = '[unreadable]'
                end
                used = used + 1
            end
        end
        if #keys > used then result.__truncatedFields = #keys - used end
        seen[current] = nil
        return result
    end

    return visit(value, 0)
end

function M.encodeRecord(value, maxBytes, options)
    if not finite(maxBytes) or maxBytes < 1 then maxBytes = 32768 end
    local sanitized, safe = pcall(M.sanitize, value, options)
    if not sanitized then safe = { event = '[unknown]', payload = {} } end
    local ok, encoded = pcall(M.encode, safe)
    if sanitized and ok and #encoded <= maxBytes then return encoded, 'ok', #encoded end

    local reason = not sanitized and 'sanitization_error' or (ok and 'size_limit' or 'encoding_error')
    local originalBytes = ok and #encoded or nil
    local fallback = {
        schemaVersion = type(safe) == 'table' and safe.schemaVersion or 1,
        runId = type(safe) == 'table' and safe.runId or nil,
        sequence = type(safe) == 'table' and safe.sequence or nil,
        monotonicSeconds = type(safe) == 'table' and safe.monotonicSeconds or nil,
        clockSource = type(safe) == 'table' and safe.clockSource or nil,
        event = 'record_truncated',
        payload = {
            originalEvent = type(safe) == 'table' and safe.event or '[unknown]',
            reason = reason,
            originalBytes = originalBytes,
            maxBytes = maxBytes,
        },
    }
    local payload = type(safe) == 'table' and type(safe.payload) == 'table' and safe.payload or nil
    if payload then
        fallback.payload.status = payload.status
        fallback.payload.reasonDetail = payload.reason
        local profiler = type(payload.profiler) == 'table' and payload.profiler or nil
        if profiler then
            fallback.payload.profiler = {
                sampleCount = profiler.sampleCount,
                totalAcceptedSamples = profiler.totalAcceptedSamples,
                samplingMode = profiler.samplingMode,
                frameTiming = profiler.frameTiming,
                pollIntervalCount = profiler.pollIntervalCount,
                latestPollIntervalMs = profiler.latestPollIntervalMs,
                p95PollIntervalMs = profiler.p95PollIntervalMs,
            }
        end
    end
    local fallbackOk, fallbackEncoded = pcall(M.encode, fallback)
    if not fallbackOk then
        fallbackEncoded = '{"event":"record_truncated","payload":{"reason":"fallback_encoding_error"}}'
    end
    return fallbackEncoded, reason, originalBytes
end

return M
