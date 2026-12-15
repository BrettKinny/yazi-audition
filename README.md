# yazi-audition

Audition audio files without leaving [yazi](https://github.com/sxyazi/yazi):
play, pause, seek and jump around the file under the cursor in a background
[mpv](https://mpv.io), with a waveform preview and a now-playing readout in the
status bar. Built for working through sample libraries and long recordings.

![yazi-audition demo: playing, jumping and play-as-you-move with the waveform preview](demo/demo-foot.gif)

Two plugins live in this repo, and you can install either on its own:

| Plugin | What it does |
| --- | --- |
| `audition.yazi` | The player: one windowless mpv per yazi, with play/pause, stop, ±10s/±30s seek, jump to any tenth of the track, loop, volume, and play-as-you-move. |
| `waveform.yazi` | An audio previewer showing a waveform with 10% gridlines (matching the jump keys), duration, codec, bitrate, sample rate, channels, tags and a key hint. |

## Requirements

- yazi 26.9.1 or newer, with its `ya` command on `PATH` (normal installs put it
  there). `ya` must be the same version as the running yazi.
- `mpv` on `PATH` for `audition.yazi`
- `ffmpeg` and `ffprobe` on `PATH` for `waveform.yazi`. The waveform image needs a
  terminal yazi can show images in; without one you get the details and hint only.

Tested on Linux and on Windows 11 (Windows Terminal, winget's yazi, mpv and
ffmpeg), with yazi 26.9.1. The code also handles the API changes in yazi's next
release. macOS should work but hasn't been tested yet; reports are welcome. On
macOS, use Homebrew's `mpv` formula rather than the `mpv` cask, which shows a Dock
icon for every background player.

## Install

```sh
ya pkg add BrettKinny/yazi-audition:audition
ya pkg add BrettKinny/yazi-audition:waveform
```

In `init.lua` (`~/.config/yazi/init.lua`, or `%AppData%\yazi\config\init.lua`
on Windows):

```lua
require("audition"):setup()
require("waveform"):setup() -- optional, only for its options
```

In `yazi.toml`, use the waveform previewer for audio:

```toml
[[plugin.prepend_previewers]]
mime = "audio/*"
run  = "waveform"
```

In `keymap.toml`, add the bindings below. If you already have a `[mgr]` table
with a `prepend_keymap` list, put just the `{ ... }` lines inside your list.
None of these keys are bound by default in yazi; change them to taste.

```toml
[mgr]
prepend_keymap = [
{ on = "<C-p>",      run = "plugin audition -- play",     desc = "Audition: play hovered / pause" },
{ on = "<C-x>",      run = "plugin audition -- stop",     desc = "Audition: stop" },
{ on = "M",          run = "plugin audition -- auto",     desc = "Audition: play as you move" },
{ on = "<S-Left>",   run = "plugin audition -- rew 10",   desc = "Audition: back 10s" },
{ on = "<S-Right>",  run = "plugin audition -- ff 10",    desc = "Audition: forward 10s" },
{ on = "<C-Left>",   run = "plugin audition -- rew 30",   desc = "Audition: back 30s" },
{ on = "<C-Right>",  run = "plugin audition -- ff 30",    desc = "Audition: forward 30s" },
{ on = [ "'", "0" ], run = "plugin audition -- jump 0",   desc = "Audition: jump to start" },
{ on = [ "'", "1" ], run = "plugin audition -- jump 10",  desc = "Audition: jump to 10%" },
{ on = [ "'", "2" ], run = "plugin audition -- jump 20",  desc = "Audition: jump to 20%" },
{ on = [ "'", "3" ], run = "plugin audition -- jump 30",  desc = "Audition: jump to 30%" },
{ on = [ "'", "4" ], run = "plugin audition -- jump 40",  desc = "Audition: jump to 40%" },
{ on = [ "'", "5" ], run = "plugin audition -- jump 50",  desc = "Audition: jump to 50%" },
{ on = [ "'", "6" ], run = "plugin audition -- jump 60",  desc = "Audition: jump to 60%" },
{ on = [ "'", "7" ], run = "plugin audition -- jump 70",  desc = "Audition: jump to 70%" },
{ on = [ "'", "8" ], run = "plugin audition -- jump 80",  desc = "Audition: jump to 80%" },
{ on = [ "'", "9" ], run = "plugin audition -- jump 90",  desc = "Audition: jump to 90%" },
{ on = [ "'", "l" ], run = "plugin audition -- loop",     desc = "Audition: toggle loop" },
{ on = [ "'", "=" ], run = "plugin audition -- vol up",   desc = "Audition: volume up" },
{ on = [ "'", "-" ], run = "plugin audition -- vol down", desc = "Audition: volume down" },
{ on = [ "'", "p" ], run = "plugin audition -- pause",    desc = "Audition: pause/resume" },
]
```

Not every terminal (or tmux, or macOS, where Ctrl+arrows switch Spaces) passes
Shift and Ctrl with arrow keys through. If those don't work, bind the seeks to
other keys, such as `<A-,>` and `<A-.>`.

The actions are `play`, `pause`, `stop`, `auto`, `rew <seconds>`, `ff <seconds>`,
`jump <percent>`, `loop` and `vol up|down`.

## Usage

- **Play:** hover an audio file and press `Ctrl+p`. Press it again on the same
  file to pause or resume; press it on another file to switch to that one.
- **Play as you move:** press `Shift+m` (`M` in the keymap) and every audio file
  the cursor lands on starts playing, which makes comparing takes quick. An
  **AUTO** tag shows in the status bar. Press `Shift+m` again to turn it off and
  stop.
- **Jump:** `'` is a prefix: press it, then a digit. `' 5` jumps to the middle of
  the track, `' 0` to the start. The waveform's gridlines mark the same points.
- **Seek, loop, volume, stop:** see the keymap above.

The status bar shows `▶`/`⏸`, the file name, position and length, `⟳` when
looping, and the volume when it isn't 100%. mpv lives as long as the yazi that
started it and quits by itself a few seconds after that yazi exits.

There is one player per yazi, so loop and volume carry over from track to track
until you change them. Like yazi's own previewers, auditioning hands every file
you play or preview to mpv and ffmpeg, so treat folders of untrusted media with
the same care as opening them in a media player.

## Options

```lua
require("audition"):setup {
  mpv = "mpv",          -- mpv executable, if it isn't on PATH
  mpv_args = {},        -- extra mpv flags, e.g. { "--audio-device=..." }
  ya = nil,             -- `ya` executable, if it isn't on PATH
  dir = nil,            -- folder for the spool files, instead of the temp folder
  status = true,        -- false hides the now-playing readout in the status bar
}

require("waveform"):setup {
  color = "0x7aa2f7",   -- waveform colour (ffmpeg colour syntax)
  hint = nil,           -- key hint under the details; false hides it
}
```

`hint` is a list of `{ key, action }` pairs shown as two columns (plain strings
are shown as whole lines). Set it to match your own keys if you remap them:

```lua
require("waveform"):setup {
  hint = {
    { "Space", "play / pause" },
    { "g 0–9", "jump to 0–90%" },
  },
}
```

The waveform is cached per file, so a new colour shows on files you haven't
previewed yet. mpv runs with `--no-config`, so your `mpv.conf` and mpv scripts
don't affect auditioning. That includes any audio device set there: pass it with
`mpv_args`, e.g. `{ "--audio-device=pipewire" }`.

Use `dir` on Windows if your temp folder path has non-ASCII characters in it
(some user names do), since Lua there can't open such paths.

For silent testing, set `AUDITION_MPV_ARGS=--ao=null` before starting yazi. It is
split on spaces and added after `mpv_args`; use `mpv_args` for values with spaces.

## How it works

There are no sockets and no helper programs, which is what makes it portable.

- **yazi → mpv:** each command is written as a small JSON file into a spool
  folder, which an mpv script (embedded in the plugin) checks every 40 ms. The
  script only runs the handful of commands the plugin sends.
- **mpv → yazi:** the same script pushes state to its yazi with `ya pub-to`,
  at least every 2 seconds. When that fails because the yazi has exited, mpv quits.
- mpv is started from yazi's sync context so it outlives the keypress that
  started it (children of async plugin calls are killed when the call returns).

The spool folder is `yazi-audition-<uid>` in `$XDG_RUNTIME_DIR`, `$TMPDIR`,
`%TEMP%` or `/tmp` (just `yazi-audition` on Windows), or in `dir` if you set it.
On Linux and macOS it is made owner-only, and the plugin refuses to use it if it
belongs to someone else or is a symlink. Each yazi's files are named after it and
removed when its player quits. Files a player couldn't remove (on Windows the
player is closed together with yazi, and on any system yazi may be killed) are
cleaned up by the next yazi once they are 10 minutes old.

## Licence

[MIT](LICENSE)
