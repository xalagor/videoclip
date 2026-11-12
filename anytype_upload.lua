-- anytype_upload.lua: Anytype upload integration for mpv-videoclip
local mp = require 'mp'
local utils = require 'mp.utils'
local msg = require 'mp.msg'
local h = require 'helpers'
local p = require 'platform'

local anytype_upload = {}
local logged_endpoint = false

local function get_config()
    local config = {
        anytype_api_url = 'http://127.0.0.1:31009',
        thaumcraft_url = 'http://127.0.0.1:31100/api/v1/capture/media',
        anytype_api_key = '',
        anytype_space_id = '',
        anytype_version = '2025-11-08',
    }
    require('mp.options').read_options(config, "videoclip")
    return config
end

-- Resolve endpoint, key, and space id.
-- Endpoint comes only from anytype_api_url option (default http://127.0.0.1:31009), never from ANYTYPE_API_URL.
-- Key and space id prefer environment variables first, then configuration options.
local function resolve_anytype_config(cfg)
    cfg = cfg or get_config()
    local endpoint = (cfg.anytype_api_url and cfg.anytype_api_url ~= '') and cfg.anytype_api_url or 'http://127.0.0.1:31009'
    endpoint = endpoint:gsub("/+$", "")

    local env_key = os.getenv("ANYTYPE_API_KEY")
    if not env_key or env_key == '' then
        env_key = os.getenv("ANYTYPE_APP_KEY")
    end
    local api_key = (env_key and env_key ~= '') and env_key or (cfg.anytype_api_key or '')

    local env_space_id = os.getenv("ANYTYPE_SPACE_ID")
    local space_id = (env_space_id and env_space_id ~= '') and env_space_id or (cfg.anytype_space_id or '')

    return endpoint, api_key, space_id
end

local function log_endpoint_once(endpoint)
    if not logged_endpoint then
        msg.info(string.format("Resolved Anytype endpoint: %s", endpoint))
        logged_endpoint = true
    end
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

    -- Case 1: curl failed to connect (unreachable endpoint / network failure)
    if r.status ~= 0 and (not status_code or status_code == 0) then
        local err_text = string.format("Could not reach Anytype endpoint %s", endpoint)
        if file_path then
            err_text = err_text .. string.format("\nFile kept: %s", file_path)
        end
        msg.error(string.format("Anytype %s failed: could not reach endpoint %s (exit %s): %s",
            action_name, endpoint, tostring(r.status), (r.stderr or ""):gsub("%s+$", "")))
        h.notify_error(err_text, "error", 6, nil, notification_key)
        return false, nil, status_code
    end

    -- Case 2: HTTP status is not 2xx
    if not status_code or status_code < 200 or status_code >= 300 then
        local api_msg = body:match('"message"%s*:%s*"([^"]+)"')
        local detail = api_msg and string.format("HTTP %d: %s", status_code or 0, api_msg)
            or string.format("HTTP %d", status_code or 0)
        local err_text = string.format("Anytype %s failed: %s", action_name, detail)
        if file_path then
            err_text = err_text .. string.format("\nFile kept: %s", file_path)
        end
        msg.error(string.format("Anytype %s failed (HTTP %s). Response body: %s",
            action_name, tostring(status_code), body))
        if r.stderr and r.stderr ~= "" then
            msg.error(string.format("Anytype %s stderr: %s", action_name, (r.stderr or ""):gsub("%s+$", "")))
        end
        h.notify_error(err_text, "error", 6)
        return false, body, status_code
    end

    return true, body, status_code
end

-- Upload media file and create a Clip object in Anytype.
-- delete_after controls whether file_path is removed upon successful completion (defaults to true).
-- On any failure, the file is retained and its path reported in the error message.
local function upload_to_anytype(file_path, source_url, content_from_id, delete_after, note, media_type, caption, attempt_id)
    local notification_key = file_path and ('upload:' .. file_path) or nil
    if delete_after == nil then
        delete_after = true
    end

    msg.info(string.format(
        "upload_to_anytype called: file_path=%s, source_url=%s, content_from_id=%s, delete_after=%s, note=%s, media_type=%s, caption=%s, attempt_id=%s",
        tostring(file_path), tostring(source_url), tostring(content_from_id), tostring(delete_after),
        tostring(note), tostring(media_type), tostring(caption), tostring(attempt_id)
    ))

    if not file_path or file_path == "" then
        msg.error("Anytype upload failed: no file path specified")
        h.notify_error("Anytype upload failed: no file path specified", "error", 4, nil, notification_key)
        return false
    end

    local cfg = get_config()
    local endpoint, api_key, space_id = resolve_anytype_config(cfg)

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
    local ok_daemon, daemon_out, status_daemon = execute_request(daemon_cmd, thaumcraft_url, file_path, "thaumcraft media capture", notification_key)
    if ok_daemon and status_daemon == 200 then
        local job_id = daemon_out:match('"jobId"%s*:%s*"([^"]+)"')
        local object_id = daemon_out:match('"objectId"%s*:%s*"([^"]+)"')
        msg.info(string.format("Thaumcraft capture completed: jobId=%s, objectId=%s", job_id or "unknown", object_id or "unknown"))
        local link = string.format("anytype://object?objectId=%s&spaceId=%s", object_id or "", space_id or "")
        p.clipboard.copy(link)
        h.notify(string.format("Captured to Anytype via Thaumcraft! Object ID: %s", (object_id and object_id:sub(1, 16) or "created")), "info", 5, link, notification_key)
        if delete_after then
            local deleted, err = os.remove(file_path)
            if not deleted then
                msg.error("Failed to delete local file: " .. (err or ""))
            end
        end
        return true, object_id, link
    end
    msg.info("Thaumcraft daemon capture endpoint not reachable or returned error; falling back to direct Anytype API v2.")

    -- Clean refusal if credentials are not configured
    if api_key == '' or space_id == '' then
        local missing = {}
        if api_key == '' then
            table.insert(missing, "anytype_api_key (or ANYTYPE_API_KEY/ANYTYPE_APP_KEY)")
        end
        if space_id == '' then
            table.insert(missing, "anytype_space_id (or ANYTYPE_SPACE_ID)")
        end
        local err_msg = "Anytype config missing: set " .. table.concat(missing, " and ")
        err_msg = err_msg .. string.format("\nFile kept: %s", file_path)
        msg.error(err_msg)
        h.notify_error(err_msg, "error", 6, nil, notification_key)
        return false
    end

    log_endpoint_once(endpoint)
    h.notify("Uploading to Anytype via REST API...", "info", 9999, nil, notification_key)

    local headers = {
        "-H", "Authorization: Bearer " .. api_key,
        "-H", "Anytype-Version: " .. (cfg.anytype_version or "2025-11-08"),
    }

    -- Step 1: Upload file to v2 API
    local upload_url = string.format("%s/v2/spaces/%s/files", endpoint, space_id)
    local upload_cmd = {
        p.curl_exe, "-s", "-S",
        "-w", "\n%{http_code}",
        "-X", "POST",
        upload_url,
    }
    for _, header in ipairs(headers) do
        table.insert(upload_cmd, header)
    end
    table.insert(upload_cmd, "-F")
    table.insert(upload_cmd, "file=@" .. file_path)

    local ok_upload, upload_out, _ = execute_request(upload_cmd, endpoint, file_path, "file upload", notification_key)
    if not ok_upload then
        return false
    end

    local file_id = upload_out:match('"file_id"%s*:%s*"([^"]+)"')
        or upload_out:match('"id"%s*:%s*"([^"]+)"')
    if not file_id then
        local err_msg = string.format("Anytype file upload failed: invalid response\nFile kept: %s", file_path)
        msg.error(string.format("Anytype file upload invalid response: %s", upload_out))
        h.notify_error(err_msg, "error", 6, nil, notification_key)
        return false
    end

    msg.info("Anytype file uploaded, file_id: " .. file_id)

    -- Step 2: Create Clip object with v2 API (NOT Bookmark!)
    local objects_url = string.format("%s/v2/spaces/%s/objects", endpoint, space_id)

    local properties = {}
    if source_url and source_url ~= "" then
        properties.source = source_url
    end
    if file_id then
        properties.files = { file_id }
    end
    if content_from_id and content_from_id ~= "" then
        properties.content_from = content_from_id
    end

    local markdown_body = ""
    if note and note ~= "" then
        markdown_body = "## Notes\n\n" .. note .. "\n\n"
    end

    local obj_body_table = {
        type = "clip",
        name = clip_name,
        properties = properties,
    }
    if markdown_body ~= "" then
        obj_body_table.markdown = markdown_body
    end

    local obj_body = utils.format_json(obj_body_table)

    local create_cmd = {
        p.curl_exe, "-s", "-S",
        "-w", "\n%{http_code}",
        "-X", "POST",
        objects_url,
    }
    for _, header in ipairs(headers) do
        table.insert(create_cmd, header)
    end
    table.insert(create_cmd, "-H")
    table.insert(create_cmd, "Content-Type: application/json")
    table.insert(create_cmd, "-d")
    table.insert(create_cmd, obj_body)

    local ok_create, create_out, status_create = execute_request(create_cmd, endpoint, file_path, "object creation", notification_key)
    if not ok_create then
        return false
    end

    local object_id = create_out:match('"id"%s*:%s*"([^"]+)"')
        or create_out:match('"object_id"%s*:%s*"([^"]+)"')
    if not object_id then
        local err_msg = string.format("Anytype Clip creation failed: invalid response\nFile kept: %s", file_path)
        msg.error(string.format("Anytype Clip creation invalid response: %s", create_out))
        h.notify_error(err_msg, "error", 6, nil, notification_key)
        return false
    end

    msg.info("Anytype Clip object created, object_id: " .. object_id)

    -- Step 3: Patch object with Content From relation if provided and not yet accepted in create
    if content_from_id and content_from_id ~= "" then
        local patch_url = string.format("%s/v2/spaces/%s/objects/%s", endpoint, space_id, object_id)
        local patch_body = utils.format_json({
            ops = {
                {
                    op = "set_properties",
                    set = {
                        content_from = content_from_id,
                        bafyreicpilm7gqo5day5uthmntj5iesdu6ynk4zj54gxotimtwbmyds534 = content_from_id,
                    },
                },
            },
        })

        local patch_cmd = {
            p.curl_exe, "-s", "-S",
            "-w", "\n%{http_code}",
            "-X", "PATCH",
            patch_url,
        }
        for _, header in ipairs(headers) do
            table.insert(patch_cmd, header)
        end
        table.insert(patch_cmd, "-H")
        table.insert(patch_cmd, "Content-Type: application/json")
        table.insert(patch_cmd, "-d")
        table.insert(patch_cmd, patch_body)

        local patch_r = h.subprocess(patch_cmd)
        if patch_r.status ~= 0 then
            msg.warn("Anytype object patch failed (content_from): " .. (patch_r.stderr or ""))
        else
            msg.info("Anytype Clip patched with content_from: " .. content_from_id)
        end
    end

    -- Copy link to clipboard
    local link = string.format("anytype://object?objectId=%s&spaceId=%s", object_id, space_id)
    local cb = p.clipboard.copy(link)
    if cb and cb.status ~= 0 then
        h.notify("Uploaded to Anytype!\nFailed to copy link to clipboard.", "warn", 4, link, notification_key)
    else
        h.notify("Uploaded to Anytype!\nLink copied to clipboard.", "info", 4, link, notification_key)
    end

    -- Delete local file only on complete success
    if delete_after then
        local deleted, err = os.remove(file_path)
        if not deleted then
            msg.error("Failed to delete local file: " .. (err or ""))
        end
    end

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

anytype_upload.resolve_anytype_config = resolve_anytype_config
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

    -- 3. Test upload_to_anytype via Thaumcraft endpoint (mocked)
    h.subprocess = function(cmd)
        return { status = 0, stdout = '{"jobId":"job_1","objectId":"obj_clip_123"}\n200', stderr = '' }
    end
    local ok, obj_id = upload_to_anytype("sample.mp4", "https://youtube.com/watch?v=123", "src_1", false, "Test note", "video", "Test clip", "attempt_1")
    h.assert_equals(ok, true)
    h.assert_equals(obj_id, "obj_clip_123")

    -- 4. Test upload_to_anytype failure retains file
    h.subprocess = function(cmd)
        return { status = 1, stdout = '{"error":"internal error"}\n500', stderr = 'error' }
    end
    local fail_ok = upload_to_anytype("sample.mp4", nil, nil, false)
    h.assert_equals(fail_ok, false)

    h.subprocess = old_sub
end

return anytype_upload
