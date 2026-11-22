local mp = require('mp')
local Toast = require('toast')

local this = {}

function this.run_tests()
    local ready_name = 'videoclip-uosc-ready-v1'
    local request_name = 'videoclip-uosc-capabilities-v1'
    local protocol = 'videoclip-uosc-notify-v1'
    local ready_handler = mp.script_messages[ready_name]
    assert(type(ready_handler) == 'function', 'uosc readiness reply listener must be registered')

    local request = mp.commandv_history[#mp.commandv_history]
    assert(request[1] == 'script-message-to' and request[2] == 'uosc' and request[3] == request_name,
        'adapter must request capabilities after installing readiness listener')

    local create_overlay = mp.create_osd_overlay
    mp.create_osd_overlay = function() error("toast adapter must not allocate a private overlay") end
    ready_handler('1')
    local sent = Toast:show('Capturing', 'info', 2, nil, 'capture')
    assert(sent == true, 'ready adapter sends natively')
    local command = mp.commandv_history[#mp.commandv_history]
    assert(command[1] == 'script-message-to' and command[2] == 'uosc' and command[3] == protocol,
        'ready adapter routes notification through uosc')
    assert(command[4]:find('"key":"capture"', 1, true), 'notification key must be transported')
    Toast:show('雪 {\\an8} "quoted"', 'info', 2, nil, 'unicode')
    command = mp.commandv_history[#mp.commandv_history]
    assert(command[4]:find('雪', 1, true) and command[4]:find('\\\\an8', 1, true),
        'Unicode and backslashes survive JSON transport')

    Toast:show('Capture failed', 'error', 5, nil, 'capture')
    command = mp.commandv_history[#mp.commandv_history]
    assert(command[4]:find('"level":"error"', 1, true), 'terminal error state must retain replacement key and level')
    Toast:clear()
    command = mp.commandv_history[#mp.commandv_history]
    assert(command[1] == 'script-message-to' and command[3] == 'videoclip-uosc-clear-v1', 'clear is routed to uosc')

    mp.create_osd_overlay = create_overlay

    -- Load the extension source in a private uosc host fixture.
    local dir = debug.getinfo(1, 'S').source:match('^@(.*[/\\])')
    local messages, elements, rendered, render_requests = {}, {}, {}, 0
    local clock, advertised = 10, nil
    local element = {
        init = function(self, id) elements[id] = self end,
        destroy = function(self) elements[self.id] = nil end,
    }
    local env = setmetatable({
        require = function(name) return name == 'elements/Element' and element or {} end,
        class = function(base) return setmetatable({}, {__index = base}) end,
        Class = {new = function(cls, id)
            local obj = setmetatable({id = id}, {__index = cls})
            obj:init(id)
            return obj
        end},
        config = {version = '5.12.0', color = {}, opacity = {menu = 0.5}},
        utils = {parse_json = function(value) return value end},
        state = {scale = 1}, display = {width = 1000, height = 700}, round = math.floor,
        options = {text_border = 1},
        request_render = function() render_requests = render_requests + 1 end,
        ass_escape = function(text) return 'escaped:' .. text end,
        assdraw = {ass_new = function()
            return {rect = function() end, txt = function(_, _, _, _, text) rendered[#rendered + 1] = text end}
        end},
        mp = {
            register_script_message = function(name, cb) messages[name] = cb end,
            commandv = function(...) advertised = {...} end,
            register_event = function() end,
            get_time = function() return clock end,
            add_periodic_timer = function(_, callback)
                return {callback = callback, kill = function(self) self.killed = true end}
            end,
            create_osd_overlay = function() error('native Element must not allocate an mpv overlay') end,
        },
    }, {__index = _G})
    assert(loadfile(dir .. '../uosc-videoclip.lua', 't', env))()
    local native = assert(elements.videoclip_notifications, 'toast registers in uosc Element lifecycle')
    messages[request_name]()
    assert(advertised[1] == 'script-message' and advertised[2] == ready_name and advertised[3] == '1')
    local notify = messages[protocol]
    for i = 1, 6 do notify({message = 'notice ' .. i, duration = 3, key = 'k' .. i}) end
    local unicode = 'completed 雪 {\\an8}'
    notify({message = unicode, duration = 4, key = 'k6'})
    assert(render_requests == 7, 'each update requests one render')
    assert(native:render(), 'native Element provides ASS to the host render lifecycle')
    assert(#rendered == 4 and rendered[1] == 'escaped:' .. unicode and rendered[4] == 'escaped:notice 3',
        'queue drops its oldest entries, replaces progress in place, and passes Unicode through uosc escaping')
    clock = 15
    local timer = native.timer
    timer.callback()
    assert(native:render() == nil and timer.killed, 'expiry clears entries and stops the timer')
    notify({message = 'pending'})
    messages['videoclip-uosc-clear-v1']()
    assert(native:render() == nil, 'clear removes native notification text')
    notify({message = 'pending'})
    timer = native.timer
    native:destroy()
    assert(not elements.videoclip_notifications and timer.killed, 'destruction unregisters the Element and stops the timer')
end

return this
