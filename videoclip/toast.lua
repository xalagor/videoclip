-- Adapter for the optional, native uosc Videoclip notification element.
-- It deliberately creates no ASS overlay: all presentation belongs to uosc.
local mp = require('mp')
local utils = require('mp.utils')

local Toast = { enabled = true, warned = false }
local PROTOCOL = 'videoclip-uosc-notify-v1'
local READY = 'videoclip-uosc-ready-v1'
local REQUEST = 'videoclip-uosc-capabilities-v1'
local ready = false
local pending = {}

local function send(item)
    mp.commandv('script-message-to', 'uosc', PROTOCOL, utils.format_json(item))
end

mp.register_script_message(READY, function(version)
    ready = version == '1'
    if ready then
        for _, entry in ipairs(pending) do
            if entry.timer then entry.timer:kill() end
            send(entry.item)
        end
        pending = {}
    end
end)
-- The reply listener is installed before asking, avoiding the startup broadcast race.
mp.commandv('script-message-to', 'uosc', REQUEST)

function Toast:show(message, level, duration, link, key)
    local item = {
        message = tostring(message or ''),
        level = level or 'info',
        duration = math.max(0.5, math.min(15, tonumber(duration) or 3.5)),
        link = type(link) == 'string' and link or '',
        key = type(key) == 'string' and key or nil,
    }
    if ready then
        send(item)
        return true
    end
    mp.commandv('script-message-to', 'uosc', REQUEST)
    if mp.add_timeout then
        local entry = { item = item }
        entry.timer = mp.add_timeout(0.5, function()
            if ready then return end
            if mp.osd_message then mp.osd_message(item.message, item.duration) end
            for i, queued in ipairs(pending) do if queued == entry then table.remove(pending, i); break end end
        end)
        pending[#pending + 1] = entry
        return false
    end
    if not self.warned then
        self.warned = true
        mp.msg.warn('[videoclip] native uosc notification extension unavailable; using plain mpv OSD')
    end
    if mp.osd_message then mp.osd_message(item.message, item.duration) end
    return false
end

function Toast:clear()
    if ready then
        mp.commandv('script-message-to', 'uosc', 'videoclip-uosc-clear-v1')
    end
end

return Toast
