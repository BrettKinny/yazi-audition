--- @since 26.9.1
--- waveform.yazi: audio previewer with a waveform (10% gridlines, matching
--- audition.yazi's ' 0-9 jump keys) and a details table from ffprobe.
--- Needs ffmpeg/ffprobe on PATH and a terminal that can show images.
local M = {}

-- Two columns, key then action, like the details table above it. Keys are
-- written as typed: lowercase letters, with Shift spelled out where it's needed.
-- Each entry is { key, action }; a plain string is shown as a whole line.
local DEFAULT_HINT = {
  { "Ctrl+p", "play / pause" },
  { "Ctrl+x", "stop" },
  { "Shift+m", "play as you move" },
  { "Shift+← →", "back / forward 10s" },
  { "Ctrl+← →", "back / forward 30s" },
  { "' then 0–9", "jump to 0–90%" },
  { "' then l", "loop on / off" },
  { "' then = / -", "volume up / down" },
}

function M:setup(opts)
  opts = opts or {}
  self.color = opts.color or "0x7aa2f7"
  if opts.hint == false then self.hint = {} else self.hint = opts.hint or DEFAULT_HINT end
end

local get_opts = ya.sync(function(st)
  return { color = st.color or "0x7aa2f7", hint = st.hint or DEFAULT_HINT }
end)

local function fmt_dur(s)
  s = math.floor(tonumber(s) or 0)
  local h, m, sec = s // 3600, (s % 3600) // 60, s % 60
  if h > 0 then return string.format("%d:%02d:%02d", h, m, sec) end
  return string.format("%d:%02d", m, sec)
end

local function fmt_rate(b)
  b = tonumber(b)
  if not b then return nil end
  if b >= 1e6 then return string.format("%.1f Mbps", b / 1e6) end
  return string.format("%d kbps", math.floor(b / 1e3 + 0.5))
end

local function fmt_size(n)
  n = tonumber(n) or 0
  local units = { "B", "KB", "MB", "GB" }
  local i = 1
  while n >= 1000 and i < #units do n, i = n / 1000, i + 1 end
  return i == 1 and string.format("%d B", n) or string.format("%.2f %s", n, units[i])
end

local function channels(c)
  c = tonumber(c)
  if c == 1 then return "1 (mono)" elseif c == 2 then return "2 (stereo)" end
  return c and tostring(c) or nil
end

-- Waveform (mono, 10% gridlines = audition's ' 0-9 jump keys) cached per file. Rendered on
-- hover only, not as a preloader, so whole folders on network mounts aren't read.
local function waveform(job, cache, color)
  if fs.cha(cache) then return true end
  local out = Command("ffmpeg")
    :arg({
      "-v", "error", "-nostdin", "-i", tostring(job.file.url), "-vn", "-sn", "-dn",
      "-filter_complex",
      "aformat=channel_layouts=mono,showwavespic=s=1600x300:colors=" .. color .. ":scale=sqrt,"
        .. "drawgrid=w=iw/10:h=ih:t=2:c=white@0.22",
      "-frames:v", "1", "-f", "image2", "-c:v", "png", "-y", tostring(cache),
    })
    :stderr(Command.PIPED)
    :output()
  return out and out.status.success
end

function M:peek(job)
  local o = get_opts()
  local out = Command("ffprobe")
    :arg({ "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", tostring(job.file.url) })
    :stdout(Command.PIPED)
    :output()
  local data = out and out.status.success and ya.json_decode(out.stdout) or nil
  local fmt = data and data.format or {}
  local st = {}
  for _, s in ipairs(data and data.streams or {}) do
    if s.codec_type == "audio" then st = s; break end
  end
  local tags = fmt.tags or {}
  local function tag(k) return tags[k] or tags[k:upper()] end

  local ext = (job.file.name:match("%.([^.]+)$") or ""):upper()
  local codec = st.codec_name and st.codec_name:gsub("^pcm_.*", "pcm") or nil
  local rows = {
    { "Title", tag("title") }, { "Artist", tag("artist") }, { "Album", tag("album") },
    { "Duration", fmt.duration and fmt_dur(fmt.duration) },
    { "Codec", codec },
    { "Bitrate", fmt_rate(fmt.bit_rate) },
    { "Sample Rate", st.sample_rate and string.format("%g kHz", tonumber(st.sample_rate) / 1000) },
    { "Channels", channels(st.channels) },
    { "File Size", fmt_size(job.file.cha.len) },
  }

  local key_style = ui.Style():fg("blue")
  local val_style = ui.Style():fg("yellow")
  local lines = {
    ui.Line { ui.Span("Audio"):style(ui.Style():fg("blue"):bold()), ui.Span("  " .. ext .. " audio"):style(key_style) },
    ui.Line(ui.Span("Details"):style(key_style)),
  }
  for _, r in ipairs(rows) do
    if r[2] and r[2] ~= "" then
      lines[#lines + 1] = ui.Line {
        ui.Span(string.format("%-14s", r[1])):style(key_style),
        ui.Span(tostring(r[2])):style(val_style),
      }
    end
  end
  if #o.hint > 0 then
    local hint = ui.Style():fg("darkgray")
    local width = 0 -- key column width, in characters (keys contain arrows)
    for _, h in ipairs(o.hint) do
      if type(h) == "table" then width = math.max(width, utf8.len(h[1]) or #h[1]) end
    end
    lines[#lines + 1] = ui.Line("")
    for _, h in ipairs(o.hint) do
      if type(h) == "table" then
        local pad = string.rep(" ", width + 2 - (utf8.len(h[1]) or #h[1]))
        lines[#lines + 1] = ui.Line {
          ui.Span(h[1] .. pad):style(key_style),
          ui.Span(h[2] or ""):style(hint),
        }
      else
        lines[#lines + 1] = ui.Line(ui.Span(tostring(h)):style(hint))
      end
    end
  end

  local a = job.area
  local cache = ya.file_cache(job)
  local wave_h = cache and math.max(4, math.min(9, a.h // 3)) or 0
  local text_area = ui.Rect { x = a.x, y = a.y + wave_h + (wave_h > 0 and 1 or 0), w = a.w, h = math.max(0, a.h - wave_h - 1) }
  ya.preview_widget(job, ui.Text(lines):area(text_area))

  if cache and waveform(job, cache, o.color) then
    ya.image_show(cache, ui.Rect { x = a.x, y = a.y, w = a.w, h = wave_h })
  end
end

function M:seek() end

return M
