--- @since 26.9.1
--- waveform.yazi: audio previewer with a waveform (10% gridlines, matching
--- audition.yazi's ' 0-9 jump keys), a details table from ffprobe, and a key hint.
--- Needs ffmpeg and ffprobe on PATH; the waveform needs a terminal that can show images.
local M = {}

local DEFAULT_COLOR = "0x7aa2f7"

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
	-- The colour goes into an ffmpeg filter graph, so allow only colour syntax
	-- (names, 0xRRGGBB, #RRGGBB, an optional @alpha).
	local color = opts.color
	if type(color) ~= "string" or not color:match("^[%w#]+@?[%d.]*$") then color = DEFAULT_COLOR end
	self.color = color
	if opts.hint == false then self.hint = {} else self.hint = opts.hint or DEFAULT_HINT end
end

local get_opts = ya.sync(function(st)
	return { color = st.color or DEFAULT_COLOR, hint = st.hint or DEFAULT_HINT }
end)

-- yazi after 26.9.1 renames File.cha / fs.cha to File.stat / fs.stat. Accept both.
local function stat_of(file)
	local ok, s = pcall(function() return file.stat end)
	if ok and s then return s end
	return file.cha
end
local fs_stat = fs.stat or fs.cha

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

local function cached(cache)
	local c = fs_stat(cache)
	return c and c.len > 0
end

-- Waveform (mono, 10% gridlines = audition's ' 0-9 jump keys) cached per file.
-- Rendered on hover only, not as a preloader, so whole folders on network mounts
-- aren't read. Written under a temporary name and renamed, so a cancelled preview
-- can't leave a broken image in the cache. Returns ok, error message.
local function waveform(job, cache, color)
	if cached(cache) then return true end
	local part = tostring(cache) .. ".part"
	local out, err = Command("ffmpeg")
		:arg({
			"-v", "error", "-nostdin", "-i", tostring(job.file.url), "-vn", "-sn", "-dn",
			"-filter_complex",
			"aformat=channel_layouts=mono,showwavespic=s=1600x300:colors=" .. color .. ":scale=sqrt,"
				.. "drawgrid=w=iw/10:h=ih:t=2:c=white@0.22",
			"-frames:v", "1", "-f", "image2", "-c:v", "png", "-y", part,
		})
		:stderr(Command.PIPED)
		:output()
	if not out then return false, "ffmpeg not found: " .. tostring(err) end
	if not out.status.success then
		fs.remove("file", Url(part))
		return false
	end
	return fs.rename(Url(part), cache)
end

-- Runs ffprobe once and keeps the plain results; build_lines turns them into
-- UI elements. The split matters: ui.Text and ui.Line take (consume) the
-- userdata they are given, so a table of Lines can only ever be passed to one
-- of them, and peek shows its text more than once per file.
local function details(job)
	local out, err = Command("ffprobe")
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
	return {
		out = out,
		err = err,
		ext = ext,
		rows = {
			{ "Title", tag("title") }, { "Artist", tag("artist") }, { "Album", tag("album") },
			{ "Duration", fmt.duration and fmt_dur(fmt.duration) },
			{ "Codec", codec },
			{ "Bitrate", fmt_rate(fmt.bit_rate) },
			{ "Sample Rate", st.sample_rate and string.format("%g kHz", tonumber(st.sample_rate) / 1000) },
			{ "Channels", channels(st.channels) },
			{ "File Size", fmt_size(stat_of(job.file).len) },
		},
	}
end

-- Fresh UI elements on every call; see the note above details.
local function build_lines(info, hint, wave_err)
	local key_style = ui.Style():fg("blue")
	local val_style = ui.Style():fg("yellow")
	local hint_style = ui.Style():fg("darkgray")

	local lines = {
		ui.Line { ui.Span("Audio"):style(ui.Style():fg("blue"):bold()), ui.Span("  " .. info.ext .. " audio"):style(key_style) },
		ui.Line(ui.Span("Details"):style(key_style)),
	}
	if not info.out then
		lines[#lines + 1] = ui.Line(ui.Span("ffprobe not found: " .. tostring(info.err)):style(ui.Style():fg("red")))
	end
	for _, r in ipairs(info.rows) do
		if r[2] and r[2] ~= "" then
			lines[#lines + 1] = ui.Line {
				ui.Span(string.format("%-14s", r[1])):style(key_style),
				ui.Span(tostring(r[2])):style(val_style),
			}
		end
	end

	if #hint > 0 then
		local width = 0 -- key column width, in characters (keys contain arrows)
		for _, h in ipairs(hint) do
			if type(h) == "table" then width = math.max(width, utf8.len(h[1]) or #h[1]) end
		end
		lines[#lines + 1] = ui.Line("")
		for _, h in ipairs(hint) do
			if type(h) == "table" then
				local pad = string.rep(" ", width + 2 - (utf8.len(h[1]) or #h[1]))
				lines[#lines + 1] = ui.Line {
					ui.Span(h[1] .. pad):style(key_style),
					ui.Span(h[2] or ""):style(hint_style),
				}
			else
				lines[#lines + 1] = ui.Line(ui.Span(tostring(h)):style(hint_style))
			end
		end
	end

	if wave_err then
		lines[#lines + 1] = ui.Line("")
		lines[#lines + 1] = ui.Line(ui.Span(wave_err):style(ui.Style():fg("red")))
	end
	return lines
end

local function show_text(job, info, hint, top, wave_err)
	local a = job.area
	top = math.min(top, a.h)
	ya.preview_widget(job, ui.Text(build_lines(info, hint, wave_err)):area(ui.Rect { x = a.x, y = a.y + top, w = a.w, h = a.h - top }))
end

-- Rows the waveform (1600x300) should take at this width, from the terminal's cell
-- size; used to place the text before the image is drawn.
local function guess_rows(a, max_h)
	local ok, cw, ch = pcall(function() return rt.term.cell_size() end)
	if not ok or not cw or not ch or ch == 0 then return max_h end
	return math.max(1, math.min(max_h, math.ceil(a.w * cw * 300 / 1600 / ch)))
end

function M:peek(job)
	local o = get_opts()
	local info = details(job)
	local a = job.area
	local cache = ya.file_cache(job)
	if not cache then return show_text(job, info, o.hint, 0) end

	-- Text first, so it shows while a new waveform is drawn: at the top while
	-- ffmpeg runs, then under where the image will go. image_show can take a while
	-- (or never draw, without image support), so the text never waits for it; once
	-- it returns, the text moves to just under the image it actually drew. Each
	-- show_text builds its own elements: ui.Text consumes what it is given.
	local max_h = math.max(1, math.min(9, a.h // 3))
	if not cached(cache) then show_text(job, info, o.hint, 0) end
	local ok, err = waveform(job, cache, o.color)
	if not ok then return show_text(job, info, o.hint, 0, err) end

	local guess = guess_rows(a, max_h) + 1
	show_text(job, info, o.hint, guess)
	local shown = ya.image_show(cache, ui.Rect { x = a.x, y = a.y, w = a.w, h = max_h })
	local top = shown and shown.y - a.y + shown.h + 1 or 0
	if top ~= guess then show_text(job, info, o.hint, top) end
end

function M:seek() end

return M
