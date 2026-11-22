![screenshot](https://github.com/Lemmmy/videoclip/assets/858456/855bff15-b0cd-4c12-a9ac-40a5e01d3b83)

# videoclip

[![Chat](https://img.shields.io/badge/chat-join-green)](https://tatsumoto-ren.github.io/blog/join-our-community.html)
![GitHub](https://img.shields.io/github/license/Ajatt-Tools/videoclip)
![GitHub top language](https://img.shields.io/github/languages/top/Ajatt-Tools/videoclip)
[![Patreon](https://img.shields.io/badge/support-patreon-orange)](https://tatsumoto.neocities.org/blog/donating-to-tatsumoto.html)

Easily create video and audio clips with mpv in a few keypresses.
Videoclips are saved as `.mp4` or `.webm`.
Subtitles can be embedded into the clips.

## Prerequisites

1) [Install mpv](https://mpv.io/installation/).
2) Add the directory where `mpv` is installed
   to the [PATH](https://www.mojeek.com/search?q=path+variable).

   If you're using GNU/Linux, this step is likely unnecessary
   because package managers (`apt`, `pacman`, etc.)
   place executable files to `/usr/bin` which is already added to the `PATH`.
   If you have installed `mpv` to a non-standard location,
   or if you're not using the GNU operating system,
   you need to make sure that `mpv` is added to the `PATH`.

## Installation

### Using git

Clone the repository to the `mpv/scripts` directory.
The command below works on the GNU operating system with `git` installed.

``` bash
git clone 'https://github.com/Ajatt-Tools/videoclip.git' ~/.config/mpv/scripts/videoclip
```

To update the user-script on demand later, you can execute:

``` bash
cd ~/.config/mpv/scripts/videoclip && git pull
```

### Using make

Clone the repository first, then install to `~/.config/mpv` by running:

``` bash
git clone 'https://github.com/Ajatt-Tools/videoclip.git'
cd videoclip
make install
```

The installation target copies the `videoclip/` directory to `~/.config/mpv/scripts/`.
If none exists, installs the example config to `~/.config/mpv/script-opts/videoclip.conf`.

To uninstall, run:

``` bash
make uninstall
```

To install to a different mpv config directory, set `PREFIX`:

``` bash
make PREFIX="$HOME/.config/mpv" install
```

### Manually

1) Download
   [the latest release](https://github.com/Ajatt-Tools/videoclip/releases)
   or [the master branch (trunk)](https://github.com/Ajatt-Tools/videoclip/archive/refs/heads/master.zip)
2) Extract the `videoclip/` directory from the zip file
   to your [mpv scripts](https://github.com/mpv-player/mpv/wiki/User-Scripts) directory.

| OS | Location |
| --- | --- |
| GNU/Linux | `~/.config/mpv/scripts/` |
| Windows | `C:/Users/Username/AppData/Roaming/mpv/scripts/` |

Note: in [Celluloid](https://www.archlinux.org/packages/community/x86_64/celluloid/)
user scripts are installed by switching to the "Plugins" tab
in the preferences dialog and dropping the files there.

<details>

<summary>Expected directory tree</summary>

```
~/.config/mpv/scripts
|-- other_addon_1
|-- other_addon_2
`-- videoclip
    |-- main.lua
    |-- ...
    `-- videoclip.lua
```

</details>

## Native uosc capture panel and notifications

The native capture panel and notification elements require uosc 5.12.0 and must run inside uosc's Lua runtime; loading the extension as a separate mpv `--script` does not register them. If `c` reports that the panel is unavailable, update the extension and restart mpv. With mpv stopped, run from PowerShell:

```powershell
.\install-uosc-hook.ps1 -UoscDirectory 'C:\Users\<user>\scoop\apps\mpv\current\portable_config\scripts\uosc'
```

The installer verifies the exact uosc version before changing files, backs up `main.lua`, installs `uosc-videoclip.lua` beside it, and adds a `require` at the end of uosc's main script. It does not start/restart mpv. On uosc upgrades, do not assume the hook remains compatible: rerun the installer only after confirming the installed version is supported; unsupported versions are left untouched. Restore the printed backup and remove `uosc-videoclip.lua` to uninstall the hook.

## Configuration

The config file should be created by the user, if needed.

| OS | Config location |
| --- | --- |
| GNU/Linux | `~/.config/mpv/script-opts/videoclip.conf` |
| Windows | `C:/Users/Username/AppData/Roaming/mpv/script-opts/videoclip.conf` |

If a parameter is not specified in the config file, the default value will be used.
mpv doesn't tolerate spaces before and after `=`.

The example configuration file is stored in
[`videoclip/config/default_config.conf`](videoclip/config/default_config.conf).
Release pages also provide it as `videoclip.conf`.
Copy it to your `script-opts` directory and edit it as needed.

### Anytype Integration & Credentials

- **Live Configuration**: In portable or Scoop installations of mpv, the live configuration file is at `<mpv_dir>/portable_config/script-opts/videoclip.conf` (e.g. `C:\Users\Xalagor\scoop\persist\mpv\portable_config\script-opts\videoclip.conf`). Any unread config at `%APPDATA%\mpv\script-opts\videoclip.conf` is ignored.
- **Repository Junction**: The script directory (`…/portable_config/scripts/videoclip`) is deployed as a Windows directory junction pointing directly to the `mpv-videoclip` repository working tree (`C:\Projects\Arcanum\mpv-videoclip`), ensuring changes in the repo are loaded by mpv immediately.
- **Capture endpoint**: mpv submits uploads only to Thaumcraft: `thaumcraft_url` defaults to `http://127.0.0.1:31100/api/v1/capture/media`. The target space comes from `ANYTYPE_SPACE_ID` or `anytype_space_id` in `videoclip.conf`.
- **Desktop API**: Port 31009 is the desktop API, not a capture fallback. mpv does not send desktop credentials or attempt direct v2 writes. Failed and incomplete submissions keep the local file. Files are retained even when the daemon reports completion, until Clip and metadata read-back is supported.

### Repository & Remotes

- **Primary Remote & Branch**: Development takes place on the `main` branch of the fork (`https://github.com/xalagor/videoclip.git`), which is tracked as `origin/main`.
- **Upstream Protection**: The original repository (`https://github.com/Ajatt-Tools/videoclip.git`) is configured as `upstream` for fetching only (`pushURL = no_push`) to prevent accidental pushes to upstream.

### Key bindings

| OS | Config location |
| --- | --- |
| GNU/Linux | `~/.config/mpv/input.conf` |
| Windows | `C:/Users/Username/AppData/Roaming/mpv/input.conf` (or `portable_config/input.conf`) |

Add this line if you want to change the key that opens the script's menu:

```
c script-binding videoclip/videoclip-menu-open
```

#### Anytype Screenshot & Annotation Bindings

The script provides screenshot and annotation bindings that upload directly to Anytype:

```
s       script-message videoclip-screenshot subtitles
Shift+s script-message videoclip-screenshot video
Ctrl+s  script-message videoclip-screenshot window
Alt+c   script-binding videoclip/videoclip-annotate
```

### uosc Integration & Annotation

- **Compatibility**: The capture and preferences panels require the version-checked native uosc extension above. Annotation uses uosc's separate Menu API.
- **Capture panel**: `c` opens the compact left-side panel without pausing playback. Click a row or use its displayed shortcut; `p` opens preferences, `q` returns from preferences, and `Esc` or the mouse close button closes the panel and releases its shortcuts.
- **Draft Workflow**: `Alt+c` (or pressing `Alt+c` within the videoclip menu) invokes the uosc Menu API for draft capture metadata editing (title, notes, and Content From object linking).


## Usage

- Open a file in mpv and press `c` to open the script menu.
- Follow the onscreen instructions. You need to set the `start point`,
`end point`, and then press `c` to create the clip.

It is possible to create silent videoclips.
To do that, first mute audio in mpv.
The default key binding is `m`.

If a video has visible subtitles, they will be embedded automatically.
Toggle them off in mpv if you don't want any subtitles to be visible.
The default key binding is `v`.

## Running tests

Run tests without mpv or a media file:

```bash
lua tests/run.lua
luajit tests/run.lua
```

Run tests inside a real mpv instance with a local media file:

```bash
VIDEOCLIP_TEST=TRUE mpv --msg-level=all=no,videoclip=warn "/path/to/video.mkv"
```

### Pending screenshots and explicit upload

Menu and `videoclip-screenshot` captures (video/subtitles/window) save locally and retain capture-time title, URL and timestamp in a pending draft. Open the main menu and press **u**, or select **Upload pending screenshot [u]**, to submit the newest pending screenshot without recapturing it. This action uses Anytype image ingestion, not the clip upload destination. Missing captures are refused. Failed uploads and canceled annotation retain the saved screenshot and its attempt identity for retry; successful explicit screenshot upload also keeps the local file. The u binding is menu-only and released on close, preferences, annotation or loss of the native panel. Pending drafts are session-local, not restart-persistent. Transport/version compatibility and deployed runtime acceptance remain separate gates; no live upload was performed in fixture tests.
