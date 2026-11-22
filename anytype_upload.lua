-- anytype_upload.lua: Anytype upload integration for mpv-videoclip
local mp = require 'mp'
local utils = require 'mp.utils'
local msg = require 'mp.msg'
local h = require 'helpers'
local p = require 'platform'

local anytype_upload = {}

local function get_config()
    local config = {
        thaumcraft_url = 'http://127.0.0.1:31100/api/v1/capture/media',
        anytype_space_id = '',
    }
    require('mp.options').read_options(config, "videoclip")
    return config
end

local function resolve_space_id(cfg)
    local env_space_id = os.getenv('ANYTYPE_SPACE_ID')
    return (env_space_id and env_space_id ~= '') and env_space_id or cfg.anytype_space_id
end

-- Parse curl output formatted with --write-out "\n%{http_code}"
local function parse_curl_output(stdout)
    if not stdout or stdout == "" then
        return "", nil
    end
    local trimmed = stdout:gsub("%s+$", "")
    local body, status_str = trimmed:match("^(.-)\r?\n(%d%d%d)$")
    if body and status_str then
        return body, tonumber(status_str)
    end
    status_str = trimmed:match("^(%d%d%d)$")
    if status_str then
        return "", tonumber(status_str)
    end
    return trimmed, nil
end

local function execute_request(args, endpoint, file_path, action_name, notification_key)
    local r = h.subprocess(args)
    local body, status_code = parse_curl_output(r.stdout)

    -- A failed transfer cannot certify a response, even if headers already arrived.
    if r.status ~= 0 then
        local err_text = string.format("Could not reach Anytype endpoint %s", endpoint)
        if file_path then
            err_text = err_text .. string.format("\nFile kept: %s", file_path)
        end
        msg.error(string.format("Anytype %s request failed (curl exit %s)", action_name, tostring(r.status)))
        h.notify_error(err_text, "error", 6, nil, notification_key)
        return false, nil, status_code
    end

    -- Case 2: HTTP status is not 2xx
    if not status_code or status_code < 200 or status_code >= 300 then
        local detail = status_code and string.format("HTTP %d", status_code) or "missing HTTP status"
        if status_code == 501 and action_name == "thaumcraft media capture" then
            detail = "Thaumcraft does not support this capture request (HTTP 501)"
        end
        local err_text = string.format("Anytype %s failed: %s", action_name, detail)
        if file_path then
            err_text = err_text .. string.format("\nFile kept: %s", file_path)
        end
        msg.error(err_text)
        h.notify_error(err_text, "error", 6, nil, notification_key)
        return false, body, status_code
    end

    return true, body, status_code
end

-- Upload media file and create a Clip object in Anytype.
-- The fourth argument is reserved for existing callers; files stay local until server read-back is supported.
local function upload_to_anytype(file_path, source_url, content_from_id, _, note, media_type, caption, attempt_id)
    local notification_key = file_path and ('upload:' .. file_path) or nil
    if not file_path or file_path == "" then
        msg.error("Anytype upload failed: no file path specified")
        h.notify_error("Anytype upload failed: no file path specified", "error", 4, nil, notification_key)
        return false
    end

    local cfg = get_config()
    local space_id = resolve_space_id(cfg)

    -- Resolve title / clip_name
    local clip_name = caption
    if not clip_name or clip_name == "" then
        clip_name = h.clean_forbidden_characters(
            mp.get_property("media-title", "clip")
        )
    end
    if not clip_name or clip_name == "" then
        clip_name = "clip"
    end

    -- Infer media_type if not supplied
    if not media_type or media_type == "" then
        local lower = file_path:lower()
        if lower:match("%.png$") or lower:match("%.jpg$") or lower:match("%.jpeg$") or lower:match("%.webp$") then
            media_type = "image"
        elseif lower:match("%.opus$") or lower:match("%.aac$") or lower:match("%.mp3$") or lower:match("%.flac$") or lower:match("%.wav$") then
            media_type = "audio"
        else
            media_type = "video"
        end
    end

    -- Try Thaumcraft daemon Capture Ingestion API (default 127.0.0.1:31100) first
    local thaumcraft_url = (cfg.thaumcraft_url and cfg.thaumcraft_url ~= '') and cfg.thaumcraft_url or "http://127.0.0.1:31100/api/v1/capture/media"

    local daemon_cmd = {
        p.curl_exe, "-s", "-S",
        "-w", "\n%{http_code}",
        "-X", "POST",
        thaumcraft_url,
        "-F", "file=@" .. file_path,
        "-F", "caption=" .. clip_name,
        "-F", "mediaType=" .. media_type,
    }
    if source_url and source_url ~= "" then
        table.insert(daemon_cmd, "-F")
        table.insert(daemon_cmd, "sourceMedia=" .. source_url)
    end
    if content_from_id and content_from_id ~= "" then
        table.insert(daemon_cmd, "-F")
        table.insert(daemon_cmd, "contentFromId=" .. content_from_id)
    end
    if note and note ~= "" then
        table.insert(daemon_cmd, "-F")
        table.insert(daemon_cmd, "note=" .. note)
    end
    if attempt_id and attempt_id ~= "" then
        table.insert(daemon_cmd, "-F")
        table.insert(daemon_cmd, "attemptId=" .. attempt_id)
    end
    if space_id and space_id ~= "" then
        table.insert(daemon_cmd, "-F")
        table.insert(daemon_cmd, "spaceId=" .. space_id)
    end

    msg.info("Attempting upload via Thaumcraft daemon: " .. thaumcraft_url)
    h.notify("Uploading media via Thaumcraft daemon...", "info", 9999, nil, notification_key)
    local ok, body = execute_request(daemon_cmd, thaumcraft_url, file_path, "thaumcraft media capture", notification_key)
    if not ok then return false end

    local result = utils.parse_json(body)
    local object_id = type(result) == 'table' and result.objectId
    if type(object_id) ~= 'string' or not object_id:match('%S') or result.status ~= 'completed' then
        h.notify_error('Thaumcraft did not confirm a completed capture.\nFile kept: ' .. file_path,
            'error', 6, nil, notification_key)
        return false
    end

    local link = string.format('anytype://object?objectId=%s&spaceId=%s', object_id, space_id or '')
    p.clipboard.copy(link)
    h.notify('Thaumcraft reported capture complete.\nFile kept: ' .. file_path, 'info', 5, link, notification_key)
    -- The daemon does not yet certify Clip and metadata read-back; even generated media stays local.
    return true, object_id, link
end

-- Search linkable Anytype objects for Content From
local function search_sources(query, limit)
    query = query or ""
    limit = limit or 10
    local thaumcraft_url = "http://127.0.0.1:31100/api/v1/capture/sources"
    local encoded_query = query:gsub("([^%w%-%_%.%~])", function(c)
        return string.format("%%%02X", string.byte(c))
    end)
    local search_url = string.format("%s?q=%s&limit=%d", thaumcraft_url, encoded_query, limit)

    local cmd = {
        p.curl_exe, "-s", "-S",
        "-w", "\n%{http_code}",
        "-X", "GET",
        search_url,
    }
    local r = h.subprocess(cmd)
    local body, status = parse_curl_output(r.stdout)
    if status == 200 and body and body ~= "" then
        local parsed = utils.parse_json(body)
        if parsed and parsed.sources then
            return parsed.sources
        end
    end
    return {}
end

local function upload_current_file()
    local filepath = mp.get_property("path")
    if not filepath or filepath == "" then
        mp.osd_message("No open file to upload", 3)
        return
    end

    -- Skip network streams
    if filepath:find("://") and not filepath:find("file://") then
        mp.osd_message("Cannot upload network streams to Anytype", 3)
        return
    end

    upload_to_anytype(filepath, nil, nil, false)
end

if mp.add_key_binding then
    mp.add_key_binding("u", "anytype_upload", upload_current_file)
end

anytype_upload.upload_to_anytype = upload_to_anytype
anytype_upload.search_sources = search_sources
anytype_upload.parse_curl_output = parse_curl_output

anytype_upload.run_tests = function()
    -- 1. Test parse_curl_output
    local body, status = parse_curl_output('{"ok":true}\n200')
    h.assert_equals(body, '{"ok":true}')
    h.assert_equals(status, 200)

    local body400, status400 = parse_curl_output('{"error":"bad request"}\n400')
    h.assert_equals(body400, '{"error":"bad request"}')
    h.assert_equals(status400, 400)

    -- 2. Test search_sources with mocked subprocess
    local old_sub = h.subprocess
    h.subprocess = function(cmd)
        return { status = 0, stdout = '{"sources":[{"id":"src_1","name":"Haderoth","type":"game"}]}\n200', stderr = '' }
    end
    local sources = search_sources("Haderoth")
    h.assert_equals(#sources, 1)
    h.assert_equals(sources[1].id, "src_1")
    h.assert_equals(sources[1].name, "Haderoth")

    local complete = '{"jobId":"job_1","status":"completed","objectId":"obj_clip_123"}'
    local processing = '{"status":"processing","objectId":"partial"}'

    -- 3. Test upload_to_anytype via Thaumcraft endpoint (mocked)
    h.subprocess = function(cmd)
        return { status = 0, stdout = '{"jobId":"job_1","status":"completed","objectId":"obj_clip_123"}\n200', stderr = '' }
    end
    local ok, obj_id = upload_to_anytype("sample.mp4", "https://youtube.com/watch?v=123", "src_1", false, "Test note", "video", "Test clip", "attempt_1")
    h.assert_equals(ok, true)
    h.assert_equals(obj_id, "obj_clip_123")

    -- A failing or unverified daemon response must not trigger desktop writes or delete media.
    local options = require('mp.options')
    local old_read_options, old_remove = options.read_options, os.remove
    options.read_options = function(cfg)
        cfg.anytype_api_key = 'fixture-key'
        cfg.anytype_space_id = 'fixture-space'
    end
    local calls, deleted = 0, 0
    os.remove = function() deleted = deleted + 1; return true end
    for _, response in ipairs({
        {status = 0, stdout = '{}\n404'},
        {status = 0, stdout = '{}\n403'},
        {status = 0, stdout = '{}\n501'},
        {status = 7, stdout = '000'},
        {status = 18, stdout = complete .. '\n200'},
        {status = 0, stdout = 'malformed\n200'},
        {status = 0, stdout = '{"status":"processing","objectId":"partial"}\n200'},
    }) do
        calls = 0
        h.subprocess = function() calls = calls + 1; return response end
        h.assert_equals(upload_to_anytype('sample.mp4'), false)
        h.assert_equals(calls, 1)
        h.assert_equals(deleted, 0)
    end
    h.subprocess = function() return {status = 0, stdout = complete .. "\n200"} end
    h.assert_equals(upload_to_anytype("sample.mp4", nil, nil, true), true)
    h.assert_equals(deleted, 0)
    options.read_options, os.remove = old_read_options, old_remove

    h.subprocess = old_sub
end

return anytype_upload
