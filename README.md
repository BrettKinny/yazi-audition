# yazi-audition

Audition audio files without leaving [yazi](https://github.com/sxyazi/yazi):
play, pause, seek and jump around the file under the cursor in a background
[mpv](https://mpv.io), with a waveform preview and a now-playing readout in the
status bar. Built for working through sample libraries and long recordings.

![yazi-audition](assets/screenshot.png)

Two plugins live in this repo, and you can install either on its own:

| Plugin | What it does |
| --- | --- |
| `audition.yazi` | The player: one windowless mpv per yazi, with play/pause, stop, ±10s/±30s seek, jump to any tenth of the track, loop, volume, and play-as-you-move. |
| `waveform.yazi` | An audio previewer showing a waveform with 10% gridlines (matching the jump keys), duration, codec, bitrate, sample rate, channels, tags and a key hint. |

## Requirements

- yazi 26.9.1 or newer (`ya` must be on `PATH`, which it is for normal installs)
- `mpv` on `PATH` for `audition.yazi`
- `ffmpeg` and `ffprobe` on `PATH`, and a terminal that can show images, for `waveform.yazi`

Linux, macOS and Windows are supported. It has been tested on Linux and on
Windows 11 (Windows Terminal, winget's yazi, mpv and ffmpeg). macOS is expected
to work but hasn't been tested yet; reports are welcome.

## Install

```sh
ya pkg add BrettKinny/yazi-audition:audition
ya pkg add BrettKinny/yazi-audition:waveform
```

In `init.lua`:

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

In `keymap.toml`, add these to `[mgr] prepend_keymap` (change keys to taste):

```toml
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
```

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

## Options

```lua
require("audition"):setup {
  mpv = "mpv",          -- mpv executable, if it isn't on PATH
  mpv_args = {},        -- extra mpv flags, e.g. { "--audio-device=..." }
  ya = nil,             -- `ya` executable for mpv to use, if it isn't on PATH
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
previewed yet. mpv runs with `--no-config`, so your `mpv.conf` doesn't change
how auditioning behaves; use `mpv_args` instead.

For silent testing, set `AUDITION_MPV_ARGS=--ao=null` before starting yazi.

## How it works

There are no sockets and no helper programs, which is what makes it portable.

- **yazi → mpv:** each command is written as a small JSON file into a spool
  folder (`$XDG_RUNTIME_DIR`, `$TMPDIR` or `%TEMP%`, under `yazi-audition/`).
  An mpv script, embedded in the plugin, picks the files up every 40 ms.
- **mpv → yazi:** the same script pushes state to its yazi with `ya pub-to`,
  at least every 2 seconds. When that fails because the yazi has exited, mpv quits.
- mpv is started from yazi's sync context so it outlives the keypress that
  started it (children of async plugin calls are killed when the call returns).

## Licence

[MIT](LICENSE)
