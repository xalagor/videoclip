package.path = "videoclip/?.lua;" .. package.path

local mp_properties = {
    path = '/tmp/input.mkv',
    filename = 'input.mkv',
    ['media-title'] = 'input.mkv',
    aid = '1',
    mute = 'no',
    volume = '100',
    ['ytdl-format'] = '',
    sid = 'no',
    ['secondary-sid'] = 'no',
    ['sub-delay'] = '0',
    ['sub-visibility'] = 'yes',
    ['secondary-sub-visibility'] = 'no',
    ['sub-back-color'] = '#00000000',
    ['current-tracks/video/ff-index'] = 0,
    ['current-tracks/audio/ff-index'] = 1,
    ['current-tracks/audio/codec'] = 'aac',
    ['track-list'] = {},
    platform = 'windows',
}

local function get_property(name, default)
    local value = mp_properties[name]
    if value == nil then
        return default
    end
    return value
end

local function get_property_native(name)
    return mp_properties[name]
end

local function set_property(name, value)
    mp_properties[name] = value
end

local function command_native(command)
    local args = command.args or command or {}
    if args[1] == 'expand-path' then
        return nil
    elseif args[1] == 'mpv' and args[2] == '--version' then
        return { status = 0, stdout = 'mpv 0.40.0', stderr = '' }
    elseif args[1] == 'ffmpeg' and args[2] == '-version' then
        return { status = 0, stdout = 'ffmpeg version n8.1.2', stderr = '' }
    end
    return { status = 0, stdout = '', stderr = '' }
end

local function command_native_async(_, callback)
    if callback then
        callback(nil, { status = 0, stdout = '', stderr = '' }, nil)
    end
end

local function noop()
    return
end

local mp_script_messages = {}
local mp_last_commandv = {}
local mp_timers = {}

local mp_stub = {
    _videoclip_test_stub = true,
    get_property = get_property,
    get_property_native = get_property_native,
    set_property = set_property,
    get_property_number = function(name, default)
        local v = tonumber(get_property(name, default))
        return v ~= nil and v or default
    end,
    get_property_bool = function(name, default)
        local v = get_property(name, default)
        if v == 'yes' or v == true then return true end
        if v == 'no' or v == false then return false end
        return default
    end,
    get_osd_size = function()
        return 1920, 1080
    end,
    create_osd_overlay = function(format)
        return {
            data = '',
            update = noop,
            remove = noop,
        }
    end,
    command_native = command_native,
    command_native_async = command_native_async,
    commandv = function(...)
        table.insert(mp_last_commandv, { ... })
    end,
    add_timeout = function(_, callback)
        local timer = { callback = callback, killed = false }
        function timer:kill() self.killed = true end
        table.insert(mp_timers, timer)
        return timer
    end,
    _run_timers = function()
        local timers = mp_timers
        mp_timers = {}
        for _, timer in ipairs(timers) do if not timer.killed then timer.callback() end end
    end,
    add_forced_key_binding = noop,
    remove_key_binding = noop,
    add_key_binding = noop,
    register_event = noop,
    register_script_message = function(name, fn)
        mp_script_messages[name] = fn
    end,
    get_mouse_pos = function()
        return 100, 100
    end,
    get_time = function()
        return os.time()
    end,
    script_messages = mp_script_messages,
    commandv_history = mp_last_commandv,
    msg = {
        info = noop,
        warn = noop,
        error = noop,
    },
    osd_message = noop,
    get_property_osd = function()
        return ''
    end,
}

local function json_escape_string(s)
    local replacements = {
        ['"'] = '\\"',
        ['\\'] = '\\\\',
        ['\n'] = '\\n',
        ['\r'] = '\\r',
        ['\t'] = '\\t',
    }
    return '"' .. s:gsub('["\\\n\r\t]', replacements) .. '"'
end

local function is_array(t)
    local n = #t
    for k, _ in pairs(t) do
        if type(k) ~= "number" or k < 1 or k > n or k ~= math.floor(k) then
            return false
        end
    end
    return true
end

local function format_json(value)
    local t = type(value)
    if value == nil then
        return "null"
    elseif t == "boolean" then
        return value and "true" or "false"
    elseif t == "number" then
        if value ~= value then
            return "null"
        end -- NaN
        if value == math.huge then
            return "null"
        end
        if value == -math.huge then
            return "null"
        end
        -- Format integers without decimal point
        if value == math.floor(value) and math.abs(value) < 1e15 then
            return string.format("%d", value)
        end
        return tostring(value)
    elseif t == "string" then
        return json_escape_string(value)
    elseif t == "table" then
        if next(value) == nil then
            -- mpv's format_json treats empty tables as empty arrays.
            return "[]"
        end
        if is_array(value) then
            local parts = {}
            for i = 1, #value do
                parts[i] = format_json(value[i])
            end
            return "[" .. table.concat(parts, ",") .. "]"
        else
            -- Sort keys alphabetically for deterministic output.
            local keys = {}
            for k in pairs(value) do
                keys[#keys + 1] = k
            end
            table.sort(keys, function(a, b)
                return tostring(a) < tostring(b)
            end)
            local parts = {}
            for _, k in ipairs(keys) do
                parts[#parts + 1] = json_escape_string(tostring(k)) .. ":" .. format_json(value[k])
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end
    else
        error("format_json: unsupported type: " .. t)
    end
end

local mp_msg_stub = {
    info = noop,
    warn = noop,
    error = noop,
    fatal = noop,
    trace = noop,
    debug = noop,
    verbose = noop,
}

local mp_options_stub = {
    read_options = noop,
}

local native_mp_utils = package.loaded['mp.utils']

local mp_utils_stub = {
    format_json = format_json,
    parse_json = function(str)
        if not str or str == "" then return nil end
        if native_mp_utils and native_mp_utils.parse_json then
            local ok, res = pcall(native_mp_utils.parse_json, str)
            if ok and res ~= nil then return res end
        end
        if str:find('"sources"') then
            local sources = {}
            for id, name in str:gmatch('"id"%s*:%s*"([^"]+)"%s*,%s*"name"%s*:%s*"([^"]+)"') do
                table.insert(sources, { id = id, name = name, type = "game" })
            end
            return { sources = sources }
        end
        if str:match('^%b{}$') then
            return {
                status = str:match('"status"%s*:%s*"([%w_]+)"'),
                objectId = str:match('"objectId"%s*:%s*"([%w_%-]+)"'),
            }
        end
        return nil
    end,
    join_path = function(parent, child)
        return parent .. '/' .. child
    end,
    split_path = function(path)
        local dir, file = path:match("^(.*/)(.*)")
        return dir or '', file or path
    end,
    file_info = function(path)
        if path == '/tmp/' then
            return { is_dir = true }
        end
        return nil
    end,
}

-- Register stubs before any videoclip module is required.
package.loaded['mp'] = mp_stub
package.loaded['mp.msg'] = mp_msg_stub
package.loaded['mp.utils'] = mp_utils_stub
package.loaded['mp.options'] = mp_options_stub
package.loaded['mp.assdraw'] = {
    ass_new = function()
        return {}
    end,
}

local fixtures = require('test_fixtures')

local h = require('helpers')

h.subprocess = function(args)
    if args[1] == 'mpv' and args[2] == '--version' then
        return { status = 0, stdout = 'mpv 0.40.0', stderr = '' }
    elseif args[1] == 'ffmpeg' and args[2] == '-version' then
        return { status = 0, stdout = 'ffmpeg version n8.1.2', stderr = '' }
    end
    return { status = 0, stdout = '', stderr = '' }
end

h.subprocess_async = function(_, callback)
    if callback == nil then
        return
    end
    callback(nil, { status = 0, stdout = '', stderr = '' }, nil)
end

h.expand_path = function(path)
    return path
end

h.assert_equals(mp_utils_stub.format_json({ a = 1 }), '{"a":1}')

return fixtures
