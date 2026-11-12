local script_dir = debug.getinfo(1).source:match("@?(.*[/\\])") or ""
local root_dir = script_dir .. "../"
package.path = string.format("%s?.lua;%s?.lua;%svideoclip/?.lua;%s", script_dir, root_dir, root_dir, package.path)

require('tests.setup')

local h = require('helpers')
local cfg_mgr = require('config.config')
local eutils = require('encoder.utils')
local mpv_encoder = require('encoder.mpv')
local ffmpeg_encoder = require('encoder.ffmpeg')
local encoder = require('encoder.encoder')
local anytype_upload = require('anytype_upload')
local videoclip = require('videoclip.videoclip')
local uosc_adapter = require('uosc_adapter')

print("Running helpers tests...")
h.run_tests()
print("helpers tests passed.")

print("Running config tests...")
cfg_mgr.run_tests()
print("config tests passed.")

print("Running encoder utility tests...")
eutils.run_tests()
print("encoder utility tests passed.")

print("Running mpv encoder tests...")
mpv_encoder.run_tests()
print("mpv encoder tests passed.")

print("Running ffmpeg encoder tests...")
ffmpeg_encoder.run_tests()
print("ffmpeg encoder tests passed.")

print("Running encoder facade tests...")
encoder.run_tests()
print("encoder facade tests passed.")

print("Running anytype_upload tests...")
anytype_upload.run_tests()
print("anytype_upload tests passed.")

print("Running videoclip tests...")
videoclip.run_tests()
print("videoclip tests passed.")

print("Running uosc adapter tests...")
uosc_adapter.run_tests()
print("uosc adapter tests passed.")

print("ALL TESTS PASSED")
os.exit(0)
