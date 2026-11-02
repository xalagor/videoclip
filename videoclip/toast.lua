-- toast.lua: Compact corner cards for notifications
local mp = require('mp')

local Toast = {
    queue = {},
    max_queue = 4,
    overlay = nil,
    timer = nil,
    enabled = true,
}

local ICONS = {
    info = "✓ ",
    warn = "! ",
    error = "✕ ",
}

local COLORS = {
    info_border = "4caf50", -- Green
    warn_border = "ff9800", -- Orange
    error_border = "f44336", -- Red
    bg = "1a1a1a",
    text = "ffffff",
    dim = "aaaaaa",
}

local function bgr(hex)
    hex = tostring(hex):gsub('#', '')
    if #hex ~= 6 then return "ffffff" end
    return hex:sub(5, 6) .. hex:sub(3, 4) .. hex:sub(1, 2)
end

function Toast:init()
    if not self.overlay and mp.create_osd_overlay then
        self.overlay = mp.create_osd_overlay('ass-events')
    end
end

function Toast:show(message, level, duration, link)
    self:init()
    level = level or 'info'
    duration = duration or 3.5
    local now = mp.get_time and mp.get_time() or os.time()

    local item = {
        id = tostring(now) .. "_" .. tostring(#self.queue + 1),
        message = message or "",
        level = level,
        expires_at = now + duration,
        link = link,
    }

    table.insert(self.queue, item)
    while #self.queue > self.max_queue do
        table.remove(self.queue, 1)
    end

    self:render()

    if not self.timer and mp.add_timeout then
        self.timer = mp.add_periodic_timer(0.5, function()
            self:on_tick()
        end)
    end
end

function Toast:on_tick()
    local now = mp.get_time and mp.get_time() or os.time()
    local i = 1
    local changed = false
    while i <= #self.queue do
        if self.queue[i].expires_at <= now then
            table.remove(self.queue, i)
            changed = true
        else
            i = i + 1
        end
    end

    if changed then
        self:render()
    end

    if #self.queue == 0 and self.timer then
        self.timer:kill()
        self.timer = nil
    end
end

function Toast:render()
    if not self.overlay then return end
    if #self.queue == 0 then
        self.overlay.data = ""
        self.overlay:update()
        return
    end

    local width, height = 1920, 1080
    if mp.get_osd_size then
        local w, h = mp.get_osd_size()
        if w and w > 0 then width, height = w, h end
    end

    local tags = {}
    local card_width = 320
    local card_height = 54
    local margin_x = 24
    local start_y = 30
    local spacing = 10

    for idx, item in ipairs(self.queue) do
        local y = start_y + (idx - 1) * (card_height + spacing)
        local x = width - margin_x - card_width

        -- 1. Background card with filled box
        local borderColor = COLORS[item.level .. "_border"] or COLORS.info_border
        table.insert(tags, string.format(
            "{\\an7\\pos(%d,%d)\\bord1.5\\3c&H%s&\\1c&H%s&\\1a&H20&\\p1}m 0 0 l %d 0 l %d %d l 0 %d{\\p0}",
            x, y, bgr(borderColor), bgr(COLORS.bg), card_width, card_width, card_height, card_height
        ))

        -- 2. Icon and Text content
        local icon = ICONS[item.level] or ICONS.info
        local text_x = x + 12
        local text_y = y + 10
        -- Shorten multi-line or long messages
        local display_text = item.message:gsub("\n", " "):sub(1, 70)
        table.insert(tags, string.format(
            "{\\an7\\pos(%d,%d)\\fs15\\bord0\\shad0\\1c&H%s&}%s{\\1c&H%s&}%s",
            text_x, text_y, bgr(borderColor), icon, bgr(COLORS.text), display_text
        ))

        if item.link and item.link ~= "" then
            table.insert(tags, string.format(
                "{\\an7\\pos(%d,%d)\\fs11\\bord0\\shad0\\1c&H%s&}[Link Copied]",
                text_x + 18, text_y + 22, bgr(COLORS.dim)
            ))
        end
    end

    self.overlay.data = table.concat(tags, "\n")
    self.overlay:update()
end

function Toast:clear()
    self.queue = {}
    if self.overlay then
        self.overlay.data = ""
        self.overlay:update()
    end
    if self.timer then
        self.timer:kill()
        self.timer = nil
    end
end

return Toast
