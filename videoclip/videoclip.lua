--[[
Videoclip - mp4/webm clips creator for mpv.

Copyright (C) 2021 Ren Tatsumoto

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.
]]

local NAME = 'videoclip'
local mp = require('mp')
local mpopt = require('mp.options')
local utils = require('mp.utils')
local p = require('platform')
local h = require('helpers')
local make_encoder = require('encoder.encoder')
local Timings = require('timings_mgr')
local cfg_mgr = require('config.config')
local cropper = require('cropper')
local anytype_upload = require('anytype_upload')

local config = cfg_mgr.read_config_file()
local encoder = make_encoder.new()

------------------------------------------------------------
-- System-dependent variables

-- Options can be changed here or in a separate config file.
-- Config path: ~/.config/mpv/script-opts/videoclip.conf
local config = {
    -- absolute paths
    -- relative paths (e.g. ~ for home dir) do NOT work.
    video_folder_path = p.default_video_folder,
    audio_folder_path = p.default_audio_folder,
    -- The range of the CRF scale is 0–51, where 0 is lossless,
    -- 23 is the default, and 51 is worst quality possible.
    -- Insane values like 9999 still work but produce the worst quality.
    video_quality = 23,
    -- Use the slowest preset that you have patience for.
    -- https://trac.ffmpeg.org/wiki/Encode/H.264
    preset = 'faster',
    video_format = 'mp4', -- mp4, vp9, vp8
    video_bitrate = '1M',
    video_width = -2,
    video_height = 480,
    video_fps = 'auto',
    audio_format = 'opus', -- aac, opus
    audio_bitrate = '32k', -- 32k, 64k, 128k, 256k. aac requires higher bitrates.
    -- Corner of the video the menu card is anchored to: ASS \an tag.
    -- 7 = top left (the default), 9 = top right, 1 = bottom left.
    -- The card sizes, colours and font follow uosc's own configuration, so
    -- restyling uosc restyles the card. https://aegisub.org/docs/3.2/ASS_Tags/#\an
    osd_align = 7,
    annotation_binding = 'Alt+c',
    clean_filename = true,
    -- Whether to upload to catbox (permanent) or litterbox (temporary)
    litterbox = true,
    -- Determines expire time of files uploaded to litterbox
    litterbox_expire = '72h', -- 1h, 12h, 24h, 72h
    sub_font = 'Noto Sans CJK JP',

    -- Custom upload command. %f will be replaced with the file path.
    -- Example for 0x0.st: curl -F'file=@%f' https://0x0.st
    custom_upload_command = '',

    -- Filename format
    -- Available tags: %n = filename, %t = title, %s = start, %e = end, %d = duration,
    --                 %Y = year, %M = months, %D = day, %H = hours (24), %I = hours (12),
    --                 %P = am/pm %N = minutes, %S = seconds
    filename_template = '%n_%s-%e',

    video_codec = '',
    audio_codec = '',
    -- Upload destination settings
    upload_dest = 'litterbox', -- litterbox, catbox, anytype
    anytype_api_url = 'http://127.0.0.1:31009',
    anytype_api_key = '',
    anytype_space_id = '',
    anytype_version = '2025-11-08',
    use_ffmpeg = true,
    ffmpeg_path = 'ffmpeg',
    ffmpeg_video_codec = 'libsvtav1',
    ffmpeg_video_crf = '24',
    ffmpeg_preset = '5',
    ffmpeg_audio_codec = 'libopus',
    ffmpeg_audio_bitrate = '128k',
}

mpopt.read_options(config, NAME)

local allowed_presets = {
    ultrafast = true,
    superfast = true,
    veryfast = true,
    faster = true,
    fast = true,
    medium = true,
    slow = true,
    slower = true,
    veryslow = true,
}

------------------------------------------------------------
-- Utility functions

local function force_resolution(width, height, clip_fn, ...)
    local cached_prefs = {
        video_width = config.video_width,
        video_height = config.video_height,
    }
    config.video_width = width
    config.video_height = height
    clip_fn(...)
    config.video_width = cached_prefs.video_width
    config.video_height = cached_prefs.video_height
end

local function set_encoding_settings()
    if config.video_codec == '' then
        if config.video_format == 'mp4' then
            config.video_codec = p.platform == p.Platform.windows and 'h264_mf' or 'libx264'
        elseif config.video_format == 'vp9' then
            config.video_codec = 'libvpx-vp9'
        else
            config.video_codec = 'libvpx'
        end
    end

    if config.video_format == 'mp4' then
        config.video_extension = '.mp4'
    elseif config.video_format == 'vp9' then
        config.video_extension = '.webm'
    else
        config.video_extension = '.webm'
    end

    if config.audio_codec == '' then
        if config.audio_format == 'aac' then
            config.audio_codec = 'aac'
        else
            config.audio_codec = p.platform == p.Platform.windows and 'opus' or 'libopus'
        end
    end

    if config.audio_format == 'aac' then
        config.audio_extension = '.aac'
    else
        config.audio_extension = '.opus'
    end
end

local function validate_config()
    -- Migration: if legacy litterbox=false and upload_dest is default 'litterbox', switch to catbox
    if config.litterbox == false and config.upload_dest == 'litterbox' then
        config.upload_dest = 'catbox'
    end

    if not config.audio_bitrate:match('^%d+[kK]$') then
        config.audio_bitrate = (tonumber(config.audio_bitrate) or 32) .. 'k'
    end

    if not config.video_bitrate:match('^%d+[kKmM]$') then
        config.video_bitrate = '1M'
    end

    if not allowed_presets[config.preset] then
        config.preset = 'faster'
    end

    set_encoding_settings()
end

local function upload_to_catbox(outfile)
    local endpoint = config.litterbox and 'https://litterbox.catbox.moe/resources/internals/api.php' or 'https://catbox.moe/user/api.php'
    h.notify("Uploading to " .. (config.litterbox and "litterbox.catbox.moe..." or "catbox.moe..."), "info", 9999)

    -- This uses cURL to send a request to the cat-/litterbox API.
    -- cURL is included on Windows 10 and up, most Linux distributions and macOS.

    local r = h.subprocess({ -- This is technically blocking, but I don't think it has any real consequences ..?
        p.curl_exe, '-s',
        '-F', 'reqtype=fileupload',
        '-F', 'time=' .. config['litterbox_expire'],
        '-F', 'fileToUpload=@"' .. outfile .. '"',
        endpoint
    })

    -- Exit codes in the range [0, 99] are returned by cURL itself.
    -- Any other exit code means the shell failed to execute cURL.
    if r.status < 0 or r.status > 99 then
        h.notify_error("Error: Failed to upload. Make sure cURL is installed and in your PATH.", "error", 3)
        return
    elseif r.status ~= 0 then
        h.notify_error("Error: Failed to upload to " .. (config.litterbox and "litterbox.catbox.moe" or "catbox.moe"), "error", 2)
        return
    end

    mp.msg.info("Catbox URL: " .. r.stdout)
    -- Copy to clipboard
    p.copy_or_open_url(r.stdout)
end

local function parse_command_args(cmd_str)
    local args = {}

    local buffer = ""
    local in_quote = false
    for i = 1, #cmd_str do
        local c = cmd_str:sub(i, i)

        if c == '"' then
            in_quote = not in_quote
        elseif c:match("%s") and not in_quote then
            if buffer ~= "" then
                table.insert(args, buffer)
                buffer = ""
            end
        else
            buffer = buffer .. c
        end
    end

    if buffer ~= "" then
        table.insert(args, buffer)
    end

    return args
end

local function upload_to_custom(outfile)
    h.notify("Upload to custom destination", "info", 9999)

    local raw_args = parse_command_args(config.custom_upload_command)
    local exec_args = {}

    for _, arg in ipairs(raw_args) do
        local clean_arg = arg:gsub('%%f', function()
            return outfile
        end)
        table.insert(exec_args, clean_arg)
    end

    local r = h.subprocess(exec_args)

    if r.status ~= 0 then
        h.notify_error("Error: Upload failed with exit code " .. r.status, "error", 2)
        mp.msg.error("Upload stderr: " .. (r.stderr or ""))
        return
    end

    -- Assumes the command outputs the URL to stdout
    mp.msg.info("Upload URL: " .. r.stdout)
    local url = h.strip(r.stdout)
    p.copy_or_open_url(url)
end

local function upload_video(outfile)
    if config.upload_dest == 'anytype' then
        anytype_upload.upload_to_anytype(outfile, nil, nil)
    elseif config.upload_dest == 'custom' or config.custom_upload_command ~= '' then
        upload_to_custom(outfile)
    elseif config.upload_dest == 'catbox' then
        local old_litterbox = config.litterbox
        config.litterbox = false
        upload_to_catbox(outfile)
        config.litterbox = old_litterbox
    else
        local old_litterbox = config.litterbox
        config.litterbox = true
        upload_to_catbox(outfile)
        config.litterbox = old_litterbox
    end
end

local function fmt_upload_dest()
    local upload_dest
    if config.upload_dest == 'custom' then
        upload_dest = 'custom upload'
    elseif config.upload_dest == 'anytype' then
        upload_dest = 'Anytype'
    elseif config.upload_dest == 'litterbox' then
        upload_dest = 'litterbox.catbox.moe (' .. config.litterbox_expire .. ')'
    else
        upload_dest = 'catbox.moe'
    end

    return upload_dest
end


------------------------------------------------------------
-- Card styling, matched to uosc
--
-- uosc 5.x exposes no API for a caller-supplied corner text layer: its menu is
-- always a window and this version has no flash-overlay element. What it does
-- offer is a look, so the card is our own ASS overlay drawn with uosc's own
-- values -- its font, its menu font-size formula, its palette, its text border.
-- With `top_bar=no-border` uosc draws its title straight onto the video that
-- way, and the card sits in the corner next to it.

-- uosc's own defaults for the keys the card cares about. Options overridden on
-- the command line (`script-opts-uosc=`) are not visible here, but they are rare
-- and these match uosc's built-in values.
local uosc_config = {
    scale = 1,
    scale_fullscreen = 1.3,
    font_scale = 1,
    font_bold = false,
    text_border = 1.2,
    menu_item_height = 36,
    top_bar_size = 40,
    color = '',
}

-- uosc.conf is parsed by hand rather than through mp.options: mp.options treats
-- every key absent from our table as unknown and warns about it, which floods
-- the log with warnings for all of uosc's other options.
do
    local path = mp.command_native({ 'expand-path', '~~/script-opts/uosc.conf' })
    local handle = (type(path) == 'string') and io.open(path, 'r') or nil
    if handle then
        for line in handle:lines() do
            local key, value = line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
            local default = key and uosc_config[key]
            if default ~= nil then
                if type(default) == 'number' then
                    uosc_config[key] = tonumber(value) or default
                elseif type(default) == 'boolean' then
                    uosc_config[key] = value == 'yes'
                else
                    uosc_config[key] = value
                end
            end
        end
        handle:close()
    end
end

-- uosc's `color` override is a positional list; these are its documented slots.
local COLOR_SLOTS = {
    foreground = 1,
    background = 3,
    success = 6,
    error = 7,
    accent = 9,
}

local palette = {
    foreground = 'ffffff',
    background = '161616',
    border = '3d3d3d',
    success = 'a5e075',
    error = 'ff616e',
    accent = '00adee',
    dim = '9a9a9a',
}

do
    local overrides = {}
    for value in tostring(uosc_config.color or ''):gmatch('[^,]+') do
        overrides[#overrides + 1] = value:gsub('^#', '')
    end
    for key, slot in pairs(COLOR_SLOTS) do
        local hex = overrides[slot]
        if hex and #hex == 6 then
            palette[key] = hex
        end
    end
end

local function ui_scale()
    if mp.get_property_native('fullscreen') or mp.get_property_native('maximized') then
        return uosc_config.scale_fullscreen
    end
    return uosc_config.scale
end

-- The same formula uosc uses for its own menu items, so the card's type matches
-- the menus and the top bar around it.
local function card_font_size()
    return math.floor(uosc_config.menu_item_height * ui_scale() * 0.48 * uosc_config.font_scale + 0.5)
end

-- ASS colours are &Hbbggrr&.
local function bgr(hex)
    hex = tostring(hex):gsub('#', '')
    return hex:sub(5, 6) .. hex:sub(3, 4) .. hex:sub(1, 2)
end

-- Anchor to the configured corner, keeping clear of uosc's top bar when the card
-- sits at the top.
local function card_anchor(align)
    local width, height = mp.get_osd_size()
    if not width or not height or width <= 0 or height <= 0 then
        return nil
    end
    local margin_x = mp.get_property_number('osd-margin-x') or 24
    local margin_y = mp.get_property_number('osd-margin-y') or 24
    if align == 1 then
        return string.format('{\\pos(%.0f,%.0f)', margin_x, height - margin_y)
    end
    local y = margin_y + uosc_config.top_bar_size * ui_scale()
    if align == 7 then
        return string.format('{\\pos(%.0f,%.0f)', margin_x, y)
    end
    return string.format('{\\pos(%.0f,%.0f)', width - margin_x, y)
end

-- `lines` is a list of rows, each a list of { text, color, bold, size } spans.
-- Renders a styled left card with filled background box, border, padding, and clear text.
local function render_card(lines, align)
    align = align or config.osd_align or 7
    local scale = ui_scale()
    local fs = card_font_size()

    local osd_w, osd_h = 1920, 1080
    if mp.get_osd_size then
        local w, h = mp.get_osd_size()
        if w and w > 0 and h and h > 0 then
            osd_w, osd_h = w, h
        end
    end

    local margin_x = mp.get_property_number('osd-margin-x') or 24
    local margin_y = mp.get_property_number('osd-margin-y') or 24
    local top_y = margin_y + (uosc_config.top_bar_size or 40) * scale

    local pad_x = math.floor(18 * scale)
    local pad_y = math.floor(16 * scale)
    local line_h = math.floor(fs * 1.4)
    local card_w = math.floor(380 * scale)
    if card_w > osd_w - margin_x * 2 then
        card_w = osd_w - margin_x * 2
    end

    local num_rows = #lines
    local card_h = pad_y * 2 + num_rows * line_h
    if top_y + card_h > osd_h - margin_y then
        top_y = math.max(margin_y, osd_h - margin_y - card_h)
    end

    local pos_x = margin_x
    local pos_y = top_y
    if align == 9 then
        pos_x = osd_w - margin_x - card_w
    elseif align == 1 then
        pos_y = osd_h - margin_y - card_h
    end

    local bg_color = palette.background or '161616'
    if bg_color == '000000' then bg_color = '161616' end
    local border_color = palette.border or '3d3d3d'
    local border_w = math.max(1.0, math.floor(1.2 * scale + 0.5))

    -- 1. Background card with filled box (\p1), border and padding
    local bg_tag = string.format(
        "{\\an7\\pos(%d,%d)\\bord%.1f\\3c&H%s&\\1c&H%s&\\1a&H18&\\p1}m 0 0 l %d 0 l %d %d l 0 %d{\\p0}",
        pos_x, pos_y,
        border_w,
        bgr(border_color),
        bgr(bg_color),
        card_w, card_w, card_h, card_h
    )

    -- 2. Clear text on top with padding
    local text_x = pos_x + pad_x
    local text_y = pos_y + pad_y

    local text_tags = {}
    local font_opt = mp.get_property('options/osd-font')
    local fn_part = (font_opt and font_opt ~= '') and string.format('\\fn%s', font_opt) or ''
    local bold_part = uosc_config.font_bold and '\\b1' or '\\b0'
    table.insert(text_tags, string.format('{\\an7\\pos(%d,%d)\\fs%d%s%s\\bord0\\shad0}', text_x, text_y, fs, fn_part, bold_part))

    for i, row in ipairs(lines) do
        if i > 1 then
            table.insert(text_tags, '\\N')
        end
        for _, span in ipairs(row) do
            local span_fs = span.size or fs
            local span_bold = span.bold and 1 or 0
            local span_col = bgr(span.color or palette.foreground)
            table.insert(text_tags, string.format('{\\1c&H%s&\\b%d\\fs%d}%s', span_col, span_bold, span_fs, span.text))
        end
    end

    local bounds = {
        x = pos_x,
        y = pos_y,
        w = card_w,
        h = card_h,
        text_x = text_x,
        text_y = text_y,
        line_h = line_h,
    }

    return bg_tag .. '\n' .. table.concat(text_tags), bounds
end

local function card_section(lines, title)
    if #lines > 0 then
        table.insert(lines, { { text = "", size = math.floor(card_font_size() * 0.4) } })
    end
    if title and title ~= "" then
        table.insert(lines, {
            { text = string.upper(title), color = palette.accent, bold = true, size = card_font_size() - 1 }
        })
    end
end

-- `value` is rendered as a hint, with clear pointer/key hints.
local function card_item(lines, key, text, value, value_color)
    local row = {}
    if key and key ~= "" then
        table.insert(row, { text = "[" .. key .. "]", color = palette.accent, bold = true })
        table.insert(row, { text = '\\h ' .. text, color = palette.foreground })
    else
        table.insert(row, { text = text, color = palette.foreground })
    end
    if value then
        table.insert(row, { text = '\\h ' .. value, color = value_color or palette.dim, size = card_font_size() - 1 })
    end
    table.insert(lines, row)
end

------------------------------------------------------------
-- Menu interface
--
-- Menus bind their hotkeys with mp.add_forced_key_binding only while visible.
-- Closing releases them, so the plugin keeps the original single-key UX and
-- the user's own mpv bindings come back on ESC.

local Menu = {}
Menu.__index = Menu

local main_menu, pref_menu
local panel_extension_ready = false
local pending_panel_open = nil
local panel_retry_timer = nil
local function request_panel_capability()
    mp.commandv('script-message-to', 'uosc', 'videoclip-uosc-panel-capabilities-v1')
end
local function cancel_panel_retry()
    if panel_retry_timer then panel_retry_timer:kill(); panel_retry_timer = nil end
    pending_panel_open = nil
end
local function retry_panel_open(attempts)
    if not pending_panel_open then return end
    if attempts <= 0 then
        cancel_panel_retry()
        local message = 'Videoclip panel unavailable: install or update the uosc extension, then restart mpv.'
        mp.msg.warn(message)
        mp.osd_message(message, 4)
        return
    end
    request_panel_capability()
    panel_retry_timer = mp.add_timeout(0.2, function()
        panel_retry_timer = nil
        retry_panel_open(attempts - 1)
    end)
end

function Menu:new(parent, menu_type)
    return setmetatable({ parent = parent, menu_type = menu_type, keybindings = {}, menu_open = false, generation = 0 }, self)
end

local function binding_name(menu, key)
    return 'videoclip-' .. menu.menu_type .. '-' .. key
end

function Menu:release_keys()
    if not self.menu_open then return end
    self.menu_open = false
    for _, binding in ipairs(self.keybindings) do
        mp.remove_key_binding(binding_name(self, binding.key))
    end
end

local function menu_closed(menu_type, generation)
    for _, menu in ipairs({ main_menu, pref_menu }) do
        if menu.menu_type == menu_type and tostring(menu.generation) == generation then
            menu:release_keys()
            return
        end
    end
end

function Menu:open()
    if not panel_extension_ready then
        cancel_panel_retry()
        pending_panel_open = self
        retry_panel_open(10)
        return
    end
    cancel_panel_retry()
    for _, menu in ipairs({ main_menu, pref_menu }) do
        if menu ~= self and menu.menu_open then menu:close() end
    end
    if not self.menu_open then
        self.generation = self.generation + 1
        self.menu_open = true
        for _, binding in ipairs(self.keybindings) do
            if binding.key ~= '' then
                mp.add_forced_key_binding(binding.key, binding_name(self, binding.key), function()
                    if self.menu_open then binding.fn() end
                end)
            end
        end
    end
    self:update(true)
end

function Menu:close()
    if pending_panel_open == self then cancel_panel_retry() end
    if not self.menu_open then return end
    self:release_keys()
    mp.commandv('script-message-to', 'uosc', 'videoclip-uosc-panel-v1', utils.format_json({open=false, rows={}}))
end

function Menu:show(menu, opening)
    if not self.menu_open then return end
    local rows = {}
    for _, item in ipairs(menu.items or {}) do
        local value = item.value
        local action
        if type(value) == 'table' and value[1] == 'script-message-to' and value[2] == 'videoclip' then
            local expected = self == pref_menu and 'preferences-action' or 'main-action'
            if value[3] == expected and type(value[4]) == 'string' then action = value[4] end
        end
        if action then rows[#rows + 1] = {title=item.title or '', action=action, hint=item.key} end
    end
    mp.commandv('script-message-to', 'uosc', 'videoclip-uosc-panel-v1', utils.format_json({open=true, title=menu.title, rows=rows, menu_type=self.menu_type, generation=self.generation}))
end

------------------------------------------------------------
-- Media generation callbacks

-- Keep the result locally. The encoder already reported where it saved the file.
local function save_locally(_) end

-- Upload to the configured destination. Anytype gets the embedded file and
-- the source URL; no Content From relation is set, because the media search
-- that used to supply it is disabled.
local function upload_to_dest(file_path)
    if config.upload_dest == 'anytype' then
        anytype_upload.upload_to_anytype(file_path, encoder.get_youtube_url(), nil)
    else
        upload_video(file_path)
    end
end

------------------------------------------------------------
-- Draft Annotation Workflow

local drafts = {}
local active_draft_id = nil
local draft_sequence = 0

local function generate_draft_id()
    local now = os.time()
    draft_sequence = draft_sequence + 1
    return string.format("draft_%d_%d", now, draft_sequence)
end

local function generate_attempt_id()
    local now = os.time()
    return string.format("att_%d_%d_%04d", now, draft_sequence, math.random(1000, 9999))
end

local function find_draft(draft_id)
    if not draft_id then return nil end
    for _, d in ipairs(drafts) do
        if d.id == draft_id then
            return d
        end
    end
    return nil
end

local function remove_draft(draft_id)
    for i, d in ipairs(drafts) do
        if d.id == draft_id then
            table.remove(drafts, i)
            return d
        end
    end
    return nil
end

local function get_newest_draft()
    if #drafts > 0 then
        return drafts[#drafts]
    end
    return nil
end

local function create_draft(kind, file_path, source_url, title)
    kind = kind or "screenshot"
    local default_title = title
    if not default_title or default_title == "" then
        default_title = h.clean_forbidden_characters(
            mp.get_property("media-title", "clip")
        )
    end
    if not default_title or default_title == "" then
        default_title = "clip"
    end

    local draft = {
        id = generate_draft_id(),
        kind = kind,
        file_path = file_path,
        source_url = source_url or encoder.get_youtube_url(),
        title = default_title,
        note = "",
        content_from_id = nil,
        content_from_name = nil,
        timestamp = mp.get_property_number("time-pos") or 0,
        created_at = os.time(),
        status = "draft",
        attempt_id = generate_attempt_id(),
    }
    table.insert(drafts, draft)
    active_draft_id = draft.id
    return draft
end

local function capture_pending_screenshot(mode)
    local context = {
        source_url = encoder.get_youtube_url(),
        title = h.clean_forbidden_characters(mp.get_property('media-title', 'clip')),
        timestamp = mp.get_property_number('time-pos') or 0,
    }
    if not context.title or context.title == '' then context.title = 'clip' end
    encoder.extract_screenshot(mode, function(file_path)
        if type(file_path) ~= 'string' or file_path == '' then return end
        local draft = create_draft('screenshot', file_path, context.source_url, context.title)
        -- Preserve an intentionally absent URL too; never infer context after capture.
        draft.source_url, draft.timestamp = context.source_url, context.timestamp
        draft.pending_screenshot = true
        h.notify('Screenshot saved: ' .. file_path .. ' (pending explicit upload)', 'info', 2)
    end)
end

local function open_draft_menu(draft)
    if not draft then return end
    cancel_panel_retry()
    if main_menu and main_menu.menu_open then main_menu:close() end
    if pref_menu and pref_menu.menu_open then pref_menu:close() end
    active_draft_id = draft.id

    local items = {
        {
            title = "Title: " .. (draft.title ~= "" and draft.title or "<none>"),
            hint = "Enter to edit",
            value = { "script-message-to", "videoclip", "annotate-edit-field", draft.id, "title" },
        },
        {
            title = "Note: " .. (draft.note ~= "" and draft.note or "<empty>"),
            hint = "Enter to edit / paste",
            value = { "script-message-to", "videoclip", "annotate-edit-field", draft.id, "note" },
        },
        {
            title = "Content From: " .. (draft.content_from_name or draft.content_from_id or "<unset>"),
            hint = "Enter to search",
            value = { "script-message-to", "videoclip", "annotate-search-sources", draft.id, "" },
        },
    }

    if draft.content_from_id and draft.content_from_id ~= "" then
        table.insert(items, {
            title = "Clear Content From",
            hint = "Unlink source",
            value = { "script-message-to", "videoclip", "annotate-clear-source", draft.id },
        })
    end

    if #drafts > 1 then
        table.insert(items, {
            title = string.format("Switch Draft (%d pending)...", #drafts),
            hint = "Select another capture",
            value = { "script-message-to", "videoclip", "annotate-pick-draft" },
        })
    end

    table.insert(items, {
        title = "Submit to Anytype",
        hint = "Upload clip with metadata",
        value = { "script-message-to", "videoclip", "annotate-submit", draft.id },
    })

    table.insert(items, {
        title = "Cancel Draft",
        hint = "Keep local file, discard draft",
        value = { "script-message-to", "videoclip", "annotate-cancel", draft.id },
    })

    local menu = {
        type = "videoclip-annotate",
        title = "Annotate " .. draft.kind:gsub("^%l", string.upper) .. ": " .. (draft.title ~= "" and draft.title or "<untitled>"),
        footnote = "ESC: Close menu (keeps draft) | Submit: Save to Anytype",
        items = items,
    }

    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json(menu))
    h.notify(string.format("Draft [%s]: %s\n(uosc menu opened)", draft.kind, draft.title), "info", 2)
end

local function handle_edit_field(draft_id, field)
    local draft = find_draft(draft_id)
    if not draft then return end
    local current_val = draft[field] or ""
    local label = field:gsub("^%l", string.upper)

    local menu = {
        type = "videoclip-edit-" .. field,
        title = "Edit " .. label,
        search_style = "palette",
        search_debounce = "submit",
        search_suggestion = current_val,
        footnote = "Type and press Enter to save | ESC to cancel",
        on_search = { "script-message-to", "videoclip", "annotate-save-field", draft_id, field },
        on_paste = { "script-message-to", "videoclip", "annotate-save-field", draft_id, field },
        items = {
            {
                title = "Keep current: " .. (current_val ~= "" and current_val or "<empty>"),
                hint = "Return to draft",
                value = { "script-message-to", "videoclip", "annotate-open", draft_id },
            },
            {
                title = "Paste from clipboard",
                hint = "Insert clipboard text",
                value = { "script-message-to", "videoclip", "annotate-paste-field", draft_id, field },
            },
            {
                title = "Clear " .. label,
                hint = "Set to empty",
                value = { "script-message-to", "videoclip", "annotate-save-field", draft_id, field, "" },
            },
            {
                title = "Back to Draft",
                hint = "Return without changing",
                value = { "script-message-to", "videoclip", "annotate-open", draft_id },
            },
        },
    }
    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json(menu))
end

local function handle_save_field(draft_id, field, value)
    local draft = find_draft(draft_id)
    if not draft then return end
    draft[field] = value or ""
    open_draft_menu(draft)
end

local function handle_paste_field(draft_id, field)
    local draft = find_draft(draft_id)
    if not draft then return end
    local pasted = p.clipboard.paste and p.clipboard.paste() or ""
    if pasted ~= "" then
        draft[field] = pasted
    end
    open_draft_menu(draft)
end

local function handle_search_sources(draft_id, query)
    local draft = find_draft(draft_id)
    if not draft then return end
    query = query or ""

    local ok, sources = pcall(anytype_upload.search_sources, query, 15)
    if not ok or not sources then
        sources = {}
    end

    local items = {}
    for _, src in ipairs(sources) do
        table.insert(items, {
            title = src.name or src.id,
            hint = src.type or "source",
            value = { "script-message-to", "videoclip", "annotate-select-source", draft_id, src.id, src.name or src.id },
        })
    end

    if #items == 0 then
        table.insert(items, {
            title = query ~= "" and ("No sources found for: " .. query) or "No sources found",
            hint = "Type a different search term",
            value = { "script-message-to", "videoclip", "annotate-search-sources", draft_id, "" },
        })
    end

    table.insert(items, {
        title = "Back to Draft",
        hint = "Return without changing source",
        value = { "script-message-to", "videoclip", "annotate-open", draft_id },
    })

    local menu = {
        type = "videoclip-sources",
        title = "Link Content From" .. (query ~= "" and (" (" .. query .. ")") or ""),
        search_style = "palette",
        search_debounce = "submit",
        footnote = "Type to search linkable objects | Enter to choose | ESC to cancel",
        on_search = { "script-message-to", "videoclip", "annotate-do-search", draft_id },
        items = items,
    }
    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json(menu))
end

local function handle_select_source(draft_id, source_id, source_name)
    local draft = find_draft(draft_id)
    if not draft then return end
    draft.content_from_id = source_id
    draft.content_from_name = source_name or source_id
    open_draft_menu(draft)
end

local function handle_clear_source(draft_id)
    local draft = find_draft(draft_id)
    if not draft then return end
    draft.content_from_id = nil
    draft.content_from_name = nil
    open_draft_menu(draft)
end

local function handle_submit_draft(draft_id)
    local draft = find_draft(draft_id)
    if not draft then
        h.notify_error("Draft not found: " .. tostring(draft_id), "error", 3)
        return false
    end
    if draft.pending_screenshot then
        local info = utils.file_info(draft.file_path)
        if not info or not info.is_file or type(info.size) ~= 'number' or info.size <= 0 then
            h.notify_error('Pending screenshot file is unavailable; no upload attempted.', 'warn', 3)
            return false
        end
    end
    if draft.status == 'submitting' then return false end
    draft.status = 'submitting'
    mp.commandv("script-message-to", "uosc", "close-menu", "videoclip-annotate")
    local media_type = draft.kind == "audio" and "audio" or (draft.kind == "screenshot" and "image" or "video")
    local ok, submitted = pcall(anytype_upload.upload_to_anytype,
        draft.file_path, draft.source_url, draft.content_from_id,
        not draft.pending_screenshot, draft.note, media_type, draft.title, draft.attempt_id)
    if ok and submitted == true then
        draft.status = 'submitted'
        remove_draft(draft_id)
        return true
    end
    draft.status = 'failed'
    if not ok then h.notify_error('Upload failed; local file and retry identity retained.', 'error', 4) end
    return false
end

local function handle_cancel_draft(draft_id)
    local draft = find_draft(draft_id)
    if draft and draft.status == 'submitting' then return false end
    if draft and draft.pending_screenshot then draft.status = 'draft'
    else draft = remove_draft(draft_id) end
    if not draft then return false end

    mp.commandv("script-message-to", "uosc", "close-menu", "videoclip-annotate")

    local msg = "Annotation cancelled."
    if draft.file_path and draft.file_path ~= "" then
        msg = msg .. "\nLocal file retained: " .. draft.file_path
    end
    h.notify(msg, "info", 4)
    return true
end

local function handle_pick_draft()
    if #drafts == 0 then
        h.notify("No pending drafts", "info", 2)
        return
    end

    local items = {}
    for _, d in ipairs(drafts) do
        table.insert(items, {
            title = string.format("[%s] %s", d.kind:upper(), d.title ~= "" and d.title or "<untitled>"),
            hint = string.format("Time: %s", h.human_readable_time(d.timestamp)),
            value = { "script-message-to", "videoclip", "annotate-open", d.id },
        })
    end

    table.insert(items, {
        title = "Cancel",
        hint = "Return to player",
        value = { "script-message-to", "uosc", "close-menu", "videoclip-draft-picker" },
    })

    local menu = {
        type = "videoclip-draft-picker",
        title = "Select Pending Capture Draft",
        footnote = "Choose a draft to edit or submit",
        items = items,
    }
    mp.commandv("script-message-to", "uosc", "open-menu", utils.format_json(menu))
end

local function handle_annotate_command(mode)
    cancel_panel_retry()
    if main_menu and main_menu.menu_open then main_menu:close() end
    if pref_menu and pref_menu.menu_open then pref_menu:close() end
    if #drafts > 0 then
        open_draft_menu(drafts[#drafts])
    else
        mode = (mode and mode ~= "") and mode or "video"
        h.notify("Capturing frame for annotation...", "info", 2)
        encoder.extract_screenshot(mode, function(file_path)
            local draft = create_draft("screenshot", file_path)
            open_draft_menu(draft)
        end)
    end
end

------------------------------------------------------------
-- Main menu

main_menu = Menu:new(nil, 'videoclip-main')
main_menu.timings = Timings:new()

local function current_crop_text()
    local vf_table = mp.get_property_native("vf") or {}
    for _, filter in ipairs(vf_table) do
        if filter.name == "crop" and filter.params then
            local cp = filter.params
            return string.format('%sx%s at %s,%s', cp.w or '?', cp.h or '?', cp.x or '0', cp.y or '0')
        end
    end
    return 'none'
end

main_menu.keybindings = {
    { key = 's', fn = function()
        main_menu:set_time('start')
    end },
    { key = 'e', fn = function()
        main_menu:set_time('end')
    end },
    { key = 'S', fn = function()
        main_menu:set_time_sub('start')
    end },
    { key = 'E', fn = function()
        main_menu:set_time_sub('end')
    end },
    { key = 'r', fn = function()
        main_menu:reset_timings()
    end },
    { key = 'c', fn = function()
        main_menu:create_clip('video')
    end },
    { key = 'C', fn = function()
        main_menu:create_clip('video-fullhd')
    end },
    { key = 'a', fn = function()
        main_menu:create_clip('audio')
    end },
    { key = 'u', fn = function() main_menu:upload_pending_screenshot() end },
    { key = 'x', fn = function()
        main_menu:create_clip('video', true)
    end },
    { key = config.annotation_binding or 'Alt+c', fn = function()
        if main_menu.timings and (main_menu.timings['start'] or main_menu.timings['end']) then
            main_menu:create_annotated_clip('video')
        else
            main_menu:close()
            handle_annotate_command('video')
        end
    end },
    { key = 'f', fn = function()
        main_menu:take_screenshot()
    end },
    { key = 'k', fn = function()
        main_menu:start_crop()
    end },
    { key = 'd', fn = function()
        main_menu:clear_crop()
    end },
    { key = 'p', fn = function()
        pref_menu:open()
    end },
    { key = 'o', fn = function()
        p.open('https://streamable.com/')
    end },
    { key = 'ESC', fn = function()
        main_menu:close()
    end },
}

function main_menu:set_time(property)
    local time_pos = mp.get_property_number('time-pos')
    if time_pos == nil then
        h.notify_error("Warning: No media loaded.", "warn", 2)
        return
    end
    self.timings[property] = math.max(0, time_pos)
    self:update()
end

function main_menu:set_time_sub(property)
    local sub_delay = mp.get_property_native("sub-delay") or 0
    local time_pos = mp.get_property_number(string.format("sub-%s", property))

    if time_pos == nil then
        h.notify_error("Warning: No subtitles visible.", "warn", 2)
        return
    end

    self.timings[property] = math.max(0, time_pos + sub_delay)
    self:update()
end

function main_menu:reset_timings()
    self.timings:reset()
    self:update()
end

-- clip_type is 'video', 'audio' or 'video-fullhd'. When upload is true the
-- result is sent to the configured destination instead of only being saved.
function main_menu:create_clip(clip_type, upload)
    local on_complete = upload and upload_to_dest or save_locally
    self:close()

    if clip_type == 'video-fullhd' then
        force_resolution(1920, -2, encoder.create_clip, "video", on_complete)
    else
        encoder.create_clip(clip_type, on_complete)
    end
end

function main_menu:create_annotated_clip(clip_type)
    clip_type = clip_type or 'video'
    self:close()
    encoder.create_clip(clip_type, function(file_path)
        local draft = create_draft(clip_type, file_path)
        open_draft_menu(draft)
    end)
end

function main_menu:take_screenshot()
    self:close()
    capture_pending_screenshot('video')
end

function main_menu:upload_pending_screenshot()
    for i = #drafts, 1, -1 do
        if drafts[i].pending_screenshot then
            self:close()
            return handle_submit_draft(drafts[i].id)
        end
    end
    h.notify_error('No pending screenshot; capture locally first.', 'warn', 2)
    return false
end

function main_menu:start_crop()
    self:close()
    cropper.start()
end

function main_menu:clear_crop()
    cropper.clear_crop()
    self:update()
end

main_menu.open = function()
    Menu.open(main_menu)
end

function main_menu:update(opening)
    local items = {}
    local keys = {start='s', ['end']='e', reset='r', video='c', ['video-fullhd']='C', audio='a',
        screenshot='f', ['upload-screenshot']='u', upload='x', annotate=config.annotation_binding,
        crop='k', ['clear-crop']='d', preferences='p', streamable='o'}
    local function add(title, _, action)
        items[#items + 1] = {title=title, key=keys[action], value={'script-message-to', 'videoclip', 'main-action', action}}
    end
    local function heading(title)
        items[#items + 1] = { title = title, selectable = false, muted = true }
    end
    if encoder.alive == false then add('Encoder unavailable', 'mpv is not found in PATH', 'noop') end
    heading('TIMINGS')
    add('Start: ' .. h.human_readable_time(self.timings.start), 's', 'start')
    add('End: ' .. h.human_readable_time(self.timings['end']), 'e', 'end')
    add('Reset timings', 'r', 'reset')
    heading('CREATE CLIP')
    add('Video clip', 'Create video clip', 'video')
    add('Video clip 1080p', 'Create 1080p video clip', 'video-fullhd')
    add('Audio clip', 'Create audio clip', 'audio')
    add('Screenshot', 'Capture locally', 'screenshot')
    add('Upload pending screenshot', 'Existing local capture only', 'upload-screenshot')
    add('Upload video clip', 'Destination: ' .. fmt_upload_dest(), 'upload')
    add('Annotate capture', config.annotation_binding or 'Alt+c', 'annotate')
    heading('CROP')
    add('Select crop zone', current_crop_text(), 'crop')
    add('Clear crop', 'Remove crop filter', 'clear-crop')
    heading('OPTIONS')
    add('Preferences', 'Configure videoclip', 'preferences')
    add('Open streamable.com', 'Open website', 'streamable')
    self:show({ title = 'Videoclip', footnote = 'ESC: Close | Select an item to run', items = items }, opening == true)
end

------------------------------------------------------------
-- Preferences

pref_menu = Menu:new(main_menu, 'videoclip-preferences')

pref_menu.resolutions = {
    { w = -2, h = -2 },
    { w = -2, h = 240 },
    { w = -2, h = 360 },
    { w = -2, h = 480 },
    { w = -2, h = 720 },
    { w = -2, h = 1080 },
    { w = -2, h = 1440 },
    { w = -2, h = 2160 },
    selected = 1,
}
pref_menu.video_bitrates = { '500k', '1M', '2M', '4M', '8M', '16M', selected = 1 }
pref_menu.audio_bitrates = { '32k', '64k', '128k', '192k', '256k', '384k', selected = 1 }
pref_menu.vid_formats = { 'mp4', 'vp9', 'vp8' }
pref_menu.aud_formats = { 'aac', 'opus' }
pref_menu.upload_dests = { 'litterbox', 'catbox', 'anytype' }
pref_menu.litterbox_expirations = { '1h', '12h', '24h', '72h' }

pref_menu.keybindings = {
    { key = 'r', fn = function()
        pref_menu:cycle_resolutions()
    end },
    { key = 'f', fn = function()
        pref_menu:cycle_formats('video_format')
    end },
    { key = 'a', fn = function()
        pref_menu:cycle_formats('audio_format')
    end },
    { key = 'b', fn = function()
        pref_menu:cycle_list('video_bitrates', 'video_bitrate')
    end },
    { key = 'B', fn = function()
        pref_menu:cycle_list('audio_bitrates', 'audio_bitrate')
    end },
    { key = 'm', fn = function()
        mp.commandv("cycle", "mute")
        pref_menu:update()
    end },
    { key = 'e', fn = function()
        mp.commandv("cycle", "sub-visibility")
        pref_menu:update()
    end },
    { key = 'u', fn = function()
        pref_menu:cycle_upload_dests()
    end },
    { key = 'z', fn = function()
        pref_menu:cycle_litterbox_expirations()
    end },
    { key = 's', fn = function()
        pref_menu:save()
    end },
    { key = 'q', fn = function() main_menu:open() end },
    { key = 'ESC', fn = function() pref_menu:close() end }
}

-- Select the entry that matches the current config value, so the card always
-- opens showing the value that is actually in effect.
local function sync_selected(list, list_name, current)
    for i, value in ipairs(list) do
        if value == current then
            list.selected = i
            return
        end
    end
    list.selected = 1
end

function pref_menu:sync_from_config()
    local res = pref_menu.resolutions
    for i, r in ipairs(res) do
        if r.w == config.video_width and r.h == config.video_height then
            res.selected = i
            break
        end
    end
    sync_selected(pref_menu.vid_formats, 'vid_formats', config.video_format)
    sync_selected(pref_menu.aud_formats, 'aud_formats', config.audio_format)
    sync_selected(pref_menu.video_bitrates, 'video_bitrates', config.video_bitrate)
    sync_selected(pref_menu.audio_bitrates, 'audio_bitrates', config.audio_bitrate)
    sync_selected(pref_menu.upload_dests, 'upload_dests', config.upload_dest)
    sync_selected(pref_menu.litterbox_expirations, 'litterbox_expirations', config.litterbox_expire)
end

function pref_menu:get_selected_resolution()
    local res = self.resolutions[self.resolutions.selected]
    return string.format(
        '%s x %s',
        res.w == -2 and 'auto' or tostring(res.w),
        res.h == -2 and 'auto' or tostring(res.h)
    )
end

function pref_menu:cycle_resolutions()
    local res = self.resolutions
    res.selected = res.selected + 1 > #res and 1 or res.selected + 1
    config.video_width = res[res.selected].w
    config.video_height = res[res.selected].h
    self:update()
end

-- Advance a list-based setting, writing the new value into config_key.
function pref_menu:cycle_list(list_name, config_key)
    local list = self[list_name]
    list.selected = list.selected + 1 > #list and 1 or list.selected + 1
    config[config_key] = list[list.selected]
    if config_key == 'video_format' or config_key == 'audio_format' then
        set_encoding_settings()
    end
    self:update()
end

function pref_menu:cycle_formats(config_key)
    self:cycle_list(config_key == 'video_format' and 'vid_formats' or 'aud_formats', config_key)
end

function pref_menu:cycle_upload_dests()
    local dests = self.upload_dests
    dests.selected = dests.selected + 1 > #dests and 1 or dests.selected + 1
    config.upload_dest = dests[dests.selected]
    self:update()
end

function pref_menu:cycle_litterbox_expirations()
    local expirations = self.litterbox_expirations
    expirations.selected = expirations.selected + 1 > #expirations and 1 or expirations.selected + 1
    config.litterbox_expire = expirations[expirations.selected]
    self:update()
end

function pref_menu:save()
    local result, err = cfg_mgr.save_config_file(config)
    if h.is_empty(err) then
        h.notify(result or "Settings saved.", "info", 2)
    else
        h.notify_error(err, "error", 4)
    end
    self:update()
end

function pref_menu:update(opening)
    self:sync_from_config()
    local items = {}
    local keys = {resolution='r', ['video-format']='f', ['audio-format']='a', ['video-bitrate']='b',
        ['audio-bitrate']='B', mute='m', subtitles='e', destination='u', expiration='z', save='s', back='q'}
    local function add(title, description, action)
        if action ~= 'back' and action ~= 'save' then title = title .. ': ' .. tostring(description) end
        items[#items + 1] = {title=title, key=keys[action], value={'script-message-to', 'videoclip', 'preferences-action', action}}
    end
    add('Video resolution', self:get_selected_resolution(), 'resolution')
    add('Video format', config.video_format, 'video-format')
    add('Audio format', config.audio_format, 'audio-format')
    add('Video bitrate', config.video_bitrate, 'video-bitrate')
    add('Audio bitrate', config.audio_bitrate, 'audio-bitrate')
    add('Mute audio', mp.get_property('mute'), 'mute')
    add('Embed subtitles', mp.get_property('sub-visibility'), 'subtitles')
    add('Upload destination', fmt_upload_dest(), 'destination')
    add('Litterbox expiration', config.upload_dest == 'litterbox' and config.litterbox_expire or 'N/A', 'expiration')
    add('Save preferences', 'Write settings to disk', 'save')
    add('Back to Videoclip', 'q', 'back')
    self:show({ title = 'Videoclip Preferences', footnote = 'ESC: Back | Select an item to change', items = items }, opening == true)
end

------------------------------------------------------------
-- Entry point

local main = (function()
    local main_executed = false
    return function()
        if main_executed then
            main_menu.timings:reset()
            return
        else
            main_executed = true
        end

        mp.commandv('script-message-to', 'uosc', 'videoclip-uosc-panel-capabilities-v1')
        cfg_mgr.validate_config(config)
        encoder.init(config, main_menu.timings)
        mp.add_key_binding('c', 'videoclip-menu-open', main_menu.open)
        if config.annotation_binding and config.annotation_binding ~= '' then
            mp.add_key_binding(config.annotation_binding, 'videoclip-annotate-key', function()
                handle_annotate_command('video')
            end)
        end
        mp.msg.warn("Press 'c' to open the videoclip menu.")
    end
end)()

mp.register_event("file-loaded", main)

mp.register_script_message('menu-closed', menu_closed)
mp.register_script_message('videoclip-uosc-panel-ready-v1', function(version)
    panel_extension_ready = version == '1'
    if panel_extension_ready then
        if pending_panel_open then pending_panel_open:open() end
    else
        cancel_panel_retry()
        main_menu:release_keys()
        pref_menu:release_keys()
    end
end)
request_panel_capability()
mp.register_script_message('panel-closed', function()
    main_menu:release_keys()
    pref_menu:release_keys()
end)
mp.register_script_message('panel-action', function(action)
    if not main_menu.menu_open and not pref_menu.menu_open then return end
    mp.commandv('script-message', pref_menu.menu_open and 'preferences-action' or 'main-action', action)
end)
mp.register_script_message('main-action', function(action)
    local actions = {
        noop = function() end,
        start = function() main_menu:set_time('start') end,
        ['end'] = function() main_menu:set_time('end') end,
        reset = function() main_menu:reset_timings() end,
        video = function() main_menu:create_clip('video') end,
        ['video-fullhd'] = function() main_menu:create_clip('video-fullhd') end,
        audio = function() main_menu:create_clip('audio') end,
        screenshot = function() main_menu:take_screenshot() end,
        ['upload-screenshot'] = function() main_menu:upload_pending_screenshot() end,
        upload = function() main_menu:create_clip('video', true) end,
        annotate = function()
            if main_menu.timings.start or main_menu.timings['end'] then main_menu:create_annotated_clip('video')
            else main_menu:close(); handle_annotate_command('video') end
        end,
        crop = function() main_menu:start_crop() end,
        ['clear-crop'] = function() main_menu:clear_crop() end,
        preferences = function() pref_menu:open() end,
        streamable = function() p.open('https://streamable.com/') end,
    }
    if actions[action] then actions[action]() end
end)
mp.register_script_message('preferences-action', function(action)
    local actions = {
        resolution = function() pref_menu:cycle_resolutions() end,
        ['video-format'] = function() pref_menu:cycle_formats('video_format') end,
        ['audio-format'] = function() pref_menu:cycle_formats('audio_format') end,
        ['video-bitrate'] = function() pref_menu:cycle_list('video_bitrates', 'video_bitrate') end,
        ['audio-bitrate'] = function() pref_menu:cycle_list('audio_bitrates', 'audio_bitrate') end,
        mute = function() mp.commandv('cycle', 'mute'); pref_menu:update() end,
        subtitles = function() mp.commandv('cycle', 'sub-visibility'); pref_menu:update() end,
        destination = function() pref_menu:cycle_upload_dests() end,
        expiration = function() pref_menu:cycle_litterbox_expirations() end,
        save = function() pref_menu:save() end,
        back = function() main_menu:open() end,
    }
    if actions[action] then actions[action]() end
end)

mp.register_script_message("videoclip-screenshot", function(mode)
    mode = (mode and mode ~= "") and mode or "video"
    capture_pending_screenshot(mode)
end)

mp.register_script_message("videoclip-annotate", handle_annotate_command)
mp.register_script_message("annotate-open", function(draft_id)
    local draft = find_draft(draft_id)
    if draft then open_draft_menu(draft) end
end)
mp.register_script_message("annotate-edit-field", handle_edit_field)
mp.register_script_message("annotate-save-field", handle_save_field)
mp.register_script_message("annotate-paste-field", handle_paste_field)
mp.register_script_message("annotate-search-sources", handle_search_sources)
mp.register_script_message("annotate-do-search", handle_search_sources)
mp.register_script_message("annotate-select-source", handle_select_source)
mp.register_script_message("annotate-clear-source", handle_clear_source)
mp.register_script_message("annotate-submit", handle_submit_draft)
mp.register_script_message("annotate-cancel", handle_cancel_draft)
mp.register_script_message("annotate-pick-draft", handle_pick_draft)

local videoclip = {
    config = config,
    main_menu = main_menu,
    pref_menu = pref_menu,

    create_draft = create_draft,
    find_draft = find_draft,
    remove_draft = remove_draft,
    get_newest_draft = get_newest_draft,
    get_drafts = function() return drafts end,
    reset_drafts = function() drafts = {} end,
    open_draft_menu = open_draft_menu,
    handle_edit_field = handle_edit_field,
    handle_save_field = handle_save_field,
    handle_paste_field = handle_paste_field,
    handle_search_sources = handle_search_sources,
    handle_select_source = handle_select_source,
    handle_clear_source = handle_clear_source,
    handle_submit_draft = handle_submit_draft,
    handle_cancel_draft = handle_cancel_draft,
    handle_annotate_command = handle_annotate_command,
    handle_pick_draft = handle_pick_draft,
}

videoclip.run_tests = function()
    -- 1. Test default configuration
    h.assert_equals(config.osd_align, 7)
    h.assert_equals(config.annotation_binding, 'Alt+c')

    -- Native main and preferences menus are identified for uosc.
    h.assert_equals(main_menu.menu_type, 'videoclip-main')
    h.assert_equals(pref_menu.menu_type, 'videoclip-preferences')
    -- Without the native extension, opening the panel must not register forced keys or open a modal menu.
    local command_count = #mp.commandv_history
    main_menu:open()
    h.assert_equals(main_menu.menu_open, false)
    for i = command_count + 1, #mp.commandv_history do
        h.assert_equals(mp.commandv_history[i][3] ~= 'open-menu', true)
    end

    -- Local screenshot entry points must never cross an upload/HTTP seam.
    local old_extract = encoder.extract_screenshot
    local old_upload = anytype_upload.upload_to_anytype
    local old_process = h.subprocess
    local old_notify = h.notify
    local old_dest = config.upload_dest
    local modes, uploads, requests, notices = {}, 0, 0, 0
    encoder.extract_screenshot = function(mode, callback)
        modes[#modes + 1] = mode
        callback("/tmp/local-screen.png")
    end
    anytype_upload.upload_to_anytype = function() uploads = uploads + 1 end
    h.subprocess = function() requests = requests + 1; return { status = 0, stdout = '' } end
    h.notify = function(message) notices = notices + 1 end
    config.upload_dest = 'anytype'
    local ok, err = pcall(function()
        main_menu:take_screenshot()
        for _, mode in ipairs({ 'video', 'subtitles', 'window' }) do
            mp.script_messages['videoclip-screenshot'](mode)
        end
        mp.script_messages['videoclip-screenshot']('')
        h.assert_equals(table.concat(modes, ','), 'video,video,subtitles,window,video')
        h.assert_equals(uploads, 0)
        h.assert_equals(requests, 0)
        h.assert_equals(notices, 5)
    end)
    encoder.extract_screenshot = old_extract
    anytype_upload.upload_to_anytype = old_upload
    h.subprocess = old_process
    h.notify = old_notify
    config.upload_dest = old_dest
    if not ok then error(err) end

    -- 3. Test card item and section helpers
    local lines = {
        { { text = "[s]", color = "00adee", bold = true }, { text = " start time", color = "ffffff" } },
        { { text = "[c]", color = "00adee", bold = true }, { text = " video clip", color = "ffffff" } },
        { { text = "[Alt+c]", color = "00adee", bold = true }, { text = " annotate capture", color = "ffffff" } },
    }
    local card_str, bounds = render_card(lines, 7)
    h.assert_equals(card_str:find("\\an7") ~= nil, true)
    h.assert_equals(card_str:find("\\p1") ~= nil, true)
    h.assert_equals(card_str:find("m 0 0 l") ~= nil, true)
    h.assert_equals(card_str:find("\\1a&H18&") ~= nil, true)
    h.assert_equals(card_str:find("%[Alt%+c%]") ~= nil, true)
    h.assert_equals(bounds ~= nil, true)
    h.assert_equals(bounds.w > 0 and bounds.h > 0, true)

    -- 3. Test card item and section helpers
    local test_lines = {}
    card_section(test_lines, "Test Section")
    h.assert_equals(#test_lines >= 1, true)
    card_item(test_lines, "Alt+c", "annotate capture", "hint")
    h.assert_equals(#test_lines >= 2, true)
    h.assert_equals(test_lines[#test_lines][1].text, "[Alt+c]")

    -- Explicit pending screenshot submission uses the saved file/context once.
    videoclip.reset_drafts()
    local saved_extract, saved_upload = encoder.extract_screenshot, anytype_upload.upload_to_anytype
    local saved_url = encoder.get_youtube_url
    local saved_info = utils.file_info
    local file_available = true
    utils.file_info = function(path)
        if file_available and path == '/tmp/pending-local.png' then return {is_file=true, size=1} end
        return nil
    end
    local old_title, old_time = mp.get_property('media-title'), mp.get_property('time-pos')
    local callback, captures, uploads, attempts = nil, 0, 0, {}
    encoder.extract_screenshot = function(mode, done) captures = captures + 1; callback = done end
    encoder.get_youtube_url = function() return 'https://capture.test/before' end
    mp.set_property('media-title', 'Before capture')
    mp.set_property('time-pos', 17)
    local pending_ok, pending_err = pcall(function()
        h.assert_equals(main_menu:upload_pending_screenshot(), false)
        main_menu:take_screenshot()
        encoder.get_youtube_url = function() return 'https://capture.test/after' end
        mp.set_property('media-title', 'After capture')
        mp.set_property('time-pos', 99)
        callback('/tmp/pending-local.png')
        local pending = get_newest_draft()
        h.assert_equals(pending.file_path, '/tmp/pending-local.png')
        h.assert_equals(pending.source_url, 'https://capture.test/before')
        h.assert_equals(pending.title, 'Before capture')
        h.assert_equals(pending.timestamp, 17)
        h.assert_equals(handle_cancel_draft(pending.id), true)
        h.assert_equals(find_draft(pending.id), pending)
        anytype_upload.upload_to_anytype = function() error('simulated transport exception') end
        h.assert_equals(main_menu:upload_pending_screenshot(), false)
        h.assert_equals(find_draft(pending.id), pending)
        anytype_upload.upload_to_anytype = function(path, url, _, delete_after, _, kind, title, attempt)
            uploads = uploads + 1
            attempts[#attempts + 1] = attempt
            h.assert_equals(path, pending.file_path)
            h.assert_equals(url, pending.source_url)
            h.assert_equals(kind, 'image')
            h.assert_equals(delete_after, false)
            h.assert_equals(main_menu:upload_pending_screenshot(), false) -- in-flight duplicate
            h.assert_equals(handle_cancel_draft(pending.id), false)
            return uploads > 1
        end
        file_available = false
        h.assert_equals(main_menu:upload_pending_screenshot(), false)
        h.assert_equals(uploads, 0)
        file_available = true
        h.assert_equals(main_menu:upload_pending_screenshot(), false)
        h.assert_equals(find_draft(pending.id), pending)
        h.assert_equals(main_menu:upload_pending_screenshot(), true)
        h.assert_equals(find_draft(pending.id), nil)
        h.assert_equals(main_menu:upload_pending_screenshot(), false)
        h.assert_equals(captures, 1)
        h.assert_equals(uploads, 2)
        h.assert_equals(attempts[1], attempts[2])
    end)
    encoder.extract_screenshot, anytype_upload.upload_to_anytype = saved_extract, saved_upload
    encoder.get_youtube_url = saved_url
    utils.file_info = saved_info
    mp.set_property('media-title', old_title)
    mp.set_property('time-pos', old_time)
    videoclip.reset_drafts()
    if not pending_ok then error(pending_err) end

    -- The screenshot upload key exists only while the main menu owns focus.
    local old_add_key, old_remove_key = mp.add_forced_key_binding, mp.remove_key_binding
    local bound = {}
    mp.add_forced_key_binding = function(key, name, callback) bound[name] = {key=key, callback=callback} end
    mp.remove_key_binding = function(name) bound[name] = nil end
    local key_ok, key_err = pcall(function()
        mp.script_messages['videoclip-uosc-panel-ready-v1']('0')
        main_menu:open()
        h.assert_equals(main_menu.menu_open, false)
        h.assert_equals(mp.commandv_history[#mp.commandv_history][3], 'videoclip-uosc-panel-capabilities-v1')
        mp.script_messages['videoclip-uosc-panel-ready-v1']('1')
        mp._run_timers()
        h.assert_equals(main_menu.menu_open, true)
        h.assert_equals(bound['videoclip-videoclip-main-u'].key, 'u')
        h.assert_equals(bound['videoclip-videoclip-main-s'] ~= nil, true)
        h.assert_equals(bound['videoclip-videoclip-main-ESC'] ~= nil, true)
        local payload = mp.commandv_history[#mp.commandv_history][4]
        h.assert_equals(payload:find('"hint":"u"', 1, true) ~= nil, true)
        h.assert_equals(payload:find('"hint":"x"', 1, true) ~= nil, true)
        bound['videoclip-videoclip-main-ESC'].callback()
        h.assert_equals(next(bound), nil)
        h.assert_equals(bound['videoclip-videoclip-main-u'], nil)
        main_menu:open()
        mp.script_messages['menu-closed'](main_menu.menu_type, tostring(main_menu.generation - 1))
        h.assert_equals(main_menu.menu_open, true)
        mp.script_messages['menu-closed'](main_menu.menu_type, tostring(main_menu.generation))
        h.assert_equals(next(bound), nil)
        h.assert_equals(bound['videoclip-videoclip-main-u'], nil)
        main_menu:open()
        pref_menu:open()
        h.assert_equals(bound['videoclip-videoclip-main-u'], nil)
        h.assert_equals(bound['videoclip-videoclip-preferences-u'].key, 'u')
        bound['videoclip-videoclip-preferences-ESC'].callback()
        h.assert_equals(next(bound), nil)
        main_menu:open()
        local draft = create_draft('screenshot', '/tmp/annotation.png')
        open_draft_menu(draft)
        h.assert_equals(next(bound), nil)
        videoclip.reset_drafts()
        main_menu:open()
        mp.script_messages['videoclip-uosc-panel-ready-v1']('0')
        h.assert_equals(next(bound), nil)
        main_menu:open()
        open_draft_menu(draft)
        mp.script_messages['videoclip-uosc-panel-ready-v1']('1')
        mp._run_timers()
        h.assert_equals(next(bound), nil)
    end)
    main_menu:close()
    pref_menu:close()
    mp.script_messages['videoclip-uosc-panel-ready-v1']('0')
    mp.add_forced_key_binding, mp.remove_key_binding = old_add_key, old_remove_key
    if not key_ok then error(key_err) end

    -- 4. Test draft lifecycle: create, find, isolate
    videoclip.reset_drafts()
    local d1 = create_draft("screenshot", "/tmp/shot1.png", "https://video.test/1", "Frame 1")
    local d2 = create_draft("video", "/tmp/clip2.mp4", "https://video.test/2", "Clip 2")
    h.assert_equals(d1.id ~= d2.id, true)
    h.assert_equals(d1.attempt_id ~= d2.attempt_id, true)
    h.assert_equals(d1.title, "Frame 1")
    h.assert_equals(d2.title, "Clip 2")
    h.assert_equals(d1.kind, "screenshot")
    h.assert_equals(d2.kind, "video")
    h.assert_equals(get_newest_draft().id, d2.id)

    -- 5. Test field editing (title, note, unicode)
    handle_save_field(d1.id, "title", "Annotated Frame 1 - 画面")
    h.assert_equals(d1.title, "Annotated Frame 1 - 画面")
    handle_save_field(d1.id, "note", "Multi-line note\nwith unicode ★")
    h.assert_equals(d1.note, "Multi-line note\nwith unicode ★")

    -- 6. Test source linking and clearing
    handle_select_source(d1.id, "src_game_99", "Honkai: Star Rail")
    h.assert_equals(d1.content_from_id, "src_game_99")
    h.assert_equals(d1.content_from_name, "Honkai: Star Rail")
    handle_clear_source(d1.id)
    h.assert_equals(d1.content_from_id, nil)
    h.assert_equals(d1.content_from_name, nil)

    -- 7. Test draft cancel (retains local file, discards draft)
    local cancel_ok = handle_cancel_draft(d1.id)
    h.assert_equals(cancel_ok, true)
    h.assert_equals(find_draft(d1.id), nil)
    -- d2 should still be intact
    h.assert_equals(find_draft(d2.id) ~= nil, true)

    -- 8. Test draft submit
    local old_sub = h.subprocess
    h.subprocess = function(cmd)
        return { status = 0, stdout = '{"jobId":"j1","status":"completed","objectId":"obj_draft_123"}\n200', stderr = '' }
    end
    local submit_ok = handle_submit_draft(d2.id)
    h.assert_equals(submit_ok, true)
    h.assert_equals(find_draft(d2.id), nil)
    h.subprocess = old_sub

    -- Native-menu navigation owns input; no forced mouse interception.
    h.assert_equals(main_menu.menu_open, false)

    videoclip.reset_drafts()
end

return videoclip


