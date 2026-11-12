-- Videoclip's optional native notification element for uosc 5.12.0.
local Element = require('elements/Element')
local Elements = require('elements/Elements')
local NativeToast = class(Element)
if not config or config.version ~= '5.12.0' then
    msg.warn('[videoclip] uosc notification extension requires uosc 5.12.0')
    return
end

local READY, NOTIFY, CLEAR, REQUEST = 'videoclip-uosc-ready-v1', 'videoclip-uosc-notify-v1', 'videoclip-uosc-clear-v1', 'videoclip-uosc-capabilities-v1'

function NativeToast:new() return Class.new(self, 'videoclip_notifications') end
function NativeToast:init(id)
    self.items = {}
    Element.init(self, id, { render_order = 1000, ignores_curtain = true })
    mp.register_script_message(NOTIFY, function(json)
        local item = utils.parse_json(json)
        if type(item) ~= 'table' or type(item.message) ~= 'string' then return end
        local now = mp.get_time()
        local duration = math.max(0.5, math.min(15, tonumber(item.duration) or 3.5))
        local key = item.key and tostring(item.key)
        if key then
            for _, old in ipairs(self.items) do
                if old.key == key then
                    old.message, old.level, old.link = item.message, item.level, item.link
                    old.expires = now + duration
                    self:update_timer()
                    request_render()
                    return
                end
            end
        end
        self.items[#self.items + 1] = { message = item.message, level = item.level, link = item.link, key = key, expires = now + duration }
        while #self.items > 4 do table.remove(self.items, 1) end
        self:update_timer()
        request_render()
    end)
    mp.register_script_message(CLEAR, function() self.items = {}; self:update_timer(); request_render() end)
    mp.register_script_message(REQUEST, function() mp.commandv('script-message', READY, '1') end)
    mp.commandv('script-message', READY, '1')
end

function NativeToast:update_timer()
    if self.timer then self.timer:kill(); self.timer = nil end
    if #self.items > 0 then
        self.timer = mp.add_periodic_timer(0.25, function()
            local now = mp.get_time()
            for i = #self.items, 1, -1 do if self.items[i].expires <= now then table.remove(self.items, i) end end
            request_render()
            if #self.items == 0 then self.timer:kill(); self.timer = nil end
        end)
    end
end

function NativeToast:on_display()
    local margin = round(20 * state.scale)
    local width = math.min(round(420 * state.scale), display.width - margin * 2)
    self:set_coordinates(display.width - margin - width, margin, display.width - margin, display.height - margin)
end

function NativeToast:render()
    if #self.items == 0 then return end
    local ass = assdraw.ass_new()
    local scale = state.scale
    local margin, width = round(20 * scale), math.min(round(420 * scale), display.width - round(40 * scale))
    local y = margin
    for i = #self.items, math.max(1, #self.items - 3), -1 do
        local item = self.items[i]
        local text = item.message:gsub('[\r\n]+', ' ')
        local chars, p = {}, 1
        while p <= #text do
            local b = text:byte(p)
            local count = b < 0x80 and 1 or (b < 0xE0 and 2 or (b < 0xF0 and 3 or 4))
            chars[#chars + 1] = text:sub(p, p + count - 1)
            p = p + count
        end
        local size, lines = round(16 * scale), {}
        local limit = math.max(12, math.floor(width / (size * 0.58)))
        for start = 1, #chars, limit do
            lines[#lines + 1] = ass_escape(table.concat(chars, '', start, math.min(#chars, start + limit - 1)))
            if #lines == 4 then break end
        end
        if #lines == 0 then lines[1] = '' end
        local max_height = math.max(1, math.floor((display.height - margin * 2 - round(8 * scale) * 3) / math.min(#self.items, 4)))
        local h = math.min(math.max(round(48 * scale), #lines * round(size * 1.25) + round(20 * scale)), max_height)
        local top, left = y, display.width - margin - width
        local color = item.level == 'error' and config.color.error or item.level == 'warn' and config.color.match or config.color.success
        ass:rect(left, top, left + width, top + h, { color = bg, opacity = config.opacity.menu, radius = state.radius })
        ass:rect(left, top, left + round(4 * scale), top + h, { color = color, opacity = 1, radius = state.radius })
        for n, line in ipairs(lines) do ass:txt(left + round(14 * scale), top + round(10 * scale) + (n - 1) * round(size * 1.25), 7, line, { size = size, color = fg, border = options.text_border * scale, border_color = bg }) end
        y = y + h + round(8 * scale)
    end
    return ass
end

function NativeToast:destroy()
    if self.timer then self.timer:kill(); self.timer = nil end
    Element.destroy(self)
end

NativeToast:new()

-- Compact left-side capture panel; never opens uosc's modal Menu.
local NativePanel = class(Element)
local PANEL, PANEL_CLOSED = 'videoclip-uosc-panel-v1', 'videoclip-uosc-panel-closed-v1'
local PANEL_READY, PANEL_REQUEST = 'videoclip-uosc-panel-ready-v1', 'videoclip-uosc-panel-capabilities-v1'
function NativePanel:new() return Class.new(self, 'videoclip_panel') end
function NativePanel:init(id)
    self.rows, self.page, self.opened = {}, 1, false
    Element.init(self, id, { render_order = 1002, ignores_curtain = true })
    mp.register_script_message(PANEL_REQUEST, function() mp.commandv('script-message', PANEL_READY, '1') end)
    mp.commandv('script-message', PANEL_READY, '1')
    mp.register_script_message(PANEL, function(json)
        local data = utils.parse_json(json)
        if type(data) ~= 'table' or type(data.rows) ~= 'table' then return end
        self.title, self.rows, self.page = tostring(data.title or 'Videoclip'), data.rows, 1
        self.opened, self.enabled = data.open == true, data.open == true
        self:on_display(); request_render()
    end)
end
function NativePanel:on_display()
    local s, margin = state.scale, round(14 * state.scale)
    local w = math.min(round(290 * s), math.max(1, math.floor(display.width * 0.4)))
    local h = math.min(round(360 * s), math.max(round(70 * s), math.floor(display.height * 0.5)))
    self:set_coordinates(margin, margin, margin + w, margin + h)
    self.width, self.height = w, h
end
function NativePanel:render()
    if not self.opened then return end
    local s, x, y, w, h = state.scale, self.ax, self.ay, self.width, self.height
    local header, row_h, footer = round(30*s), round(19*s), round(24*s)
    local capacity = math.max(1, math.floor((h-header-footer)/row_h))
    local pages = math.max(1, math.ceil(#self.rows/capacity))
    self.page = math.max(1, math.min(self.page,pages))
    cursor:zone('primary_down', self, function()
        local mx,my=cursor.x,cursor.y
        if my >= y+h-footer then
            if mx < x+w/3 then self.page=math.max(1,self.page-1)
            elseif mx >= x+w*2/3 then self.page=math.min(pages,self.page+1)
            else return end
            request_render(); return
        end
        if my < y+header then
              if mx >= x+w-round(30*s) then self.opened=false; self.enabled=false; mp.commandv('script-message-to','videoclip','panel-closed'); request_render() end
              return
          end
        local row_index=math.floor((my-y-header)/row_h)
        if row_index < 0 or row_index >= capacity then return end
        local row=self.rows[(self.page-1)*capacity+row_index+1]
        if row and type(row.action)=='string' then mp.commandv('script-message-to','videoclip','panel-action',row.action) end
    end)
    local ass=assdraw.ass_new()
    ass:rect(x,y,x+w,y+h,{color=bg,opacity=config.opacity.menu,radius=state.radius})
    ass:txt(x+round(9*s),y+round(header/2),7,ass_escape(self.title),{size=round(14*s),color=fg,border=options.text_border*s,border_color=bg,clip=string.format('\\clip(%d,%d,%d,%d)',x,y,x+w-round(36*s),y+h)})
    ass:txt(x+w-round(18*s),y+round(header/2),9,'×',{size=round(13*s),color=fg,border=options.text_border*s,border_color=bg})
    ass:rect(x,y+h-footer,x+w,y+h,{color=bg,opacity=config.opacity.menu,radius=state.radius})
    ass:txt(x+round(8*s),y+h-round(footer/2),7,'‹ Prev',{size=round(11*s),color=fg})
    ass:txt(x+w/2,y+h-round(footer/2),8,string.format('%d/%d',self.page,pages),{size=round(11*s),color=fg})
    ass:txt(x+w-round(8*s),y+h-round(footer/2),9,'Next ›',{size=round(11*s),color=fg})
    local first=(self.page-1)*capacity+1
    for n=first,math.min(#self.rows,first+capacity-1) do
        local row=self.rows[n]; local yy=y+header+(n-first)*row_h
        if cursor.x>=x and cursor.x<=x+w and cursor.y>=yy and cursor.y<yy+row_h then ass:rect(x+2,yy,x+w-2,yy+row_h,{color=fg,opacity=0.12,radius=state.radius}) end
        local title_right = row.hint and (x+w*0.70) or (x+w-round(7*s))
        ass:txt(x+round(8*s),yy+round(row_h/2),7,ass_escape(tostring(row.title or '')),{size=round(12*s),color=fg,border=options.text_border*s,border_color=bg,clip=string.format('\\clip(%d,%d,%d,%d)',x,y,title_right,yy+row_h)})
        if row.hint then ass:txt(x+w-round(7*s),yy+round(row_h/2),9,ass_escape(tostring(row.hint)),{size=round(10*s),color=config.color.match,border=options.text_border*s,border_color=bg,clip=string.format('\\clip(%d,%d,%d,%d)',x+w*0.75,yy,x+w,yy+row_h)}) end
    end
    return ass
end
NativePanel:new()
return NativeToast
