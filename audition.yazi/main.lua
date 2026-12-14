--- @since 26.9.1
--- audition.yazi: play, pause, seek and cue the hovered audio file in a background
--- mpv without leaving yazi, with an optional play-as-you-move mode and a
--- now-playing readout in the status bar. Works on Linux, macOS and Windows.
---
--- How it talks to mpv, with no sockets or helper tools:
---   yazi -> mpv  each command is a small JSON file dropped into a spool folder,
---                which an mpv script (embedded below) picks up every 40 ms.
---   mpv -> yazi  that script pushes now-playing state with `ya pub-to`; when that
---                fails because this yazi has exited, mpv quits itself.

-- The mpv side. Written next to the spool folder and loaded with --script.
local MPV_SCRIPT = [==[
local utils = require("mp.utils")
local dir, id = os.getenv("AUDITION_DIR"), os.getenv("YAZI_ID")
local ya = os.getenv("AUDITION_YA") or "ya"
if not dir or not id then return end

-- Run every command file in the spool folder, oldest first.
local function drain()
	local files = utils.readdir(dir, "files")
	if not files or #files == 0 then return end
	table.sort(files)
	for _, name in ipairs(files) do
		if name:sub(-5) == ".json" then
			local path = utils.join_path(dir, name)
			local f = io.open(path, "rb")
			local body = f and f:read("*a")
			if f then f:close() end
			os.remove(path)
			local cmds = body and utils.parse_json(body)
			if type(cmds) == "table" then
				for _, c in ipairs(cmds) do mp.command_native(c) end
			end
		end
	end
end
mp.add_periodic_timer(0.04, drain)

-- Push state to yazi on every change, and at least every 2 s as a heartbeat.
-- Two failed pushes in a row mean the owning yazi has gone, so quit.
local last, last_at, fails, watchdog = "", 0, 0, true

local function state()
	if mp.get_property_bool("idle-active", true) then return { idle = true } end
	return {
		idle = false,
		path = mp.get_property("path", ""),
		pos = math.floor(mp.get_property_number("time-pos", 0)),
		dur = math.floor(mp.get_property_number("duration", 0)),
		paused = mp.get_property_bool("pause", false),
		loop = mp.get_property("loop-file", "no") ~= "no",
		vol = math.floor(mp.get_property_number("volume", 100) + 0.5),
	}
end

local function publish()
	local json = utils.format_json(state())
	local now = mp.get_time()
	if json == last and now - last_at < 2 then return end
	last, last_at = json, now
	mp.command_native_async({
		name = "subprocess", playback_only = false, capture_stdout = true, capture_stderr = true,
		args = { ya, "pub-to", id, "audition", "--json", json },
	}, function(_, res)
		if not watchdog then return end
		if res and res.error_string == "init" then
			-- `ya` is not on PATH: no status bar and no watchdog, but keep playing.
			watchdog = false
			mp.msg.warn("audition: could not run '" .. ya .. "'; set AUDITION_YA")
		elseif res and res.status == 0 then
			fails = 0
		else
			fails = fails + 1
			if fails >= 2 then mp.command("quit") end
		end
	end)
end

for _, p in ipairs({ "idle-active", "path", "pause", "loop-file", "volume", "duration" }) do
	mp.observe_property(p, "native", publish)
end
mp.add_periodic_timer(0.5, publish)

mp.register_event("shutdown", function()
	for _, name in ipairs(utils.readdir(dir, "files") or {}) do
		os.remove(utils.join_path(dir, name))
	end
	os.remove(dir) -- fails on Windows (Lua can't rmdir there); the next yazi sweeps it
end)
]==]

local AUDIO = {}
for e in ("mp3 flac wav aif aiff aifc m4a aac alac ogg oga opus wma wv ape mka mpc ac3 dsf dff caf w64"):gmatch("%S+") do
	AUDIO[e] = true
end

local function is_audio(file)
	if not file or file.cha.is_dir then return false end
	local ext = file.name:match("%.([^.]+)$")
	return ext ~= nil and AUDIO[ext:lower()] == true
end

local function fmt(s)
	s = math.max(0, math.floor(s or 0))
	return string.format("%d:%02d", s // 60, s % 60)
end

local function tmpdir()
	for _, k in ipairs { "XDG_RUNTIME_DIR", "TMPDIR", "TEMP", "TMP" } do
		local v = os.getenv(k)
		if v and v ~= "" then return v end
	end
	return "/tmp"
end

local function split_args(s)
	local t = {}
	for a in (s or ""):gmatch("%S+") do t[#t + 1] = a end
	return t
end

-- Start mpv if it isn't running. Runs in sync context: a Child kept in plugin state
-- survives the keypress that started it (one spawned from an async entry is killed
-- when the entry returns). mpv's own watchdog ends it when yazi exits.
local function ensure_mpv(st)
	local now = ya.time()
	-- Alive = spawned and has reported in recently (it heartbeats every 2 s).
	if st.child and now - math.max(st.seen or 0, st.started or 0) < 6 then return true end
	if st.child then st.child:start_kill() end

	local script = tostring(Url(st.root):join("audition-mpv.lua"))
	local f = io.open(script, "wb")
	if not f then return false, "cannot write " .. script end
	f:write(MPV_SCRIPT)
	f:close()

	local args = {
		"--no-config", "--idle=yes", "--no-video", "--force-window=no", "--audio-display=no",
		"--no-terminal", "--keep-open=no", "--gapless-audio=no", "--hr-seek=yes",
		"--script=" .. script,
	}
	for _, a in ipairs(st.opts.mpv_args) do args[#args + 1] = a end

	local cmd = Command(st.opts.mpv)
		:arg(args)
		:env("AUDITION_DIR", st.dir)
		:stdin(Command.NULL)
		:stdout(Command.NULL)
		:stderr(Command.NULL)
	if st.opts.ya then cmd = cmd:env("AUDITION_YA", st.opts.ya) end
	local child, err = cmd:spawn()
	if not child then return false, "cannot start " .. st.opts.mpv .. ": " .. tostring(err) end
	st.child, st.started, st.seen = child, now, nil
	return true
end

-- Queue mpv commands (each a list, as in mpv's JSON IPC) as one spool file.
-- Written under a temporary name and renamed, so mpv never reads half a file.
local function send(st, cmds)
	local ok, err = ensure_mpv(st)
	if not ok then return false, err end
	st.seq = (st.seq or 0) + 1
	local name = string.format("%017.6f-%06d", ya.time(), st.seq)
	local tmp = tostring(Url(st.dir):join(name .. ".tmp"))
	local dst = tostring(Url(st.dir):join(name .. ".json"))
	local f = io.open(tmp, "wb")
	if not f then return false, "cannot write to " .. st.dir end
	f:write(ya.json_encode(cmds))
	f:close()
	os.rename(tmp, dst)
	return true
end

local function load(st, url)
	return send(st, { { "set", "pause", "no" }, { "loadfile", url, "replace" } })
end

local function playing(st)
	local n = st.now
	return st.child and n and not n.idle and n.path
end

-- Everything below that touches state or mpv runs in sync context.
local run = ya.sync(function(st, action, arg)
	local h = cx.active.current.hovered
	local url = h and is_audio(h) and tostring(h.url) or nil

	if action == "auto" then
		st.auto = not st.auto
		st.last = nil
		local ok, err = true, nil
		if st.auto and url then
			st.last = url
			ok, err = load(st, url)
		elseif not st.auto and st.child then
			ok, err = send(st, { { "stop" } })
		end
		ui.render()
		return ok and (st.auto and "Play-as-you-move on" or "Play-as-you-move off") or nil, err
	end

	if action == "play" or action == "load" then
		if not url then return nil, "Not an audio file" end
		if action == "play" and playing(st) == url then
			return nil, select(2, send(st, { { "cycle", "pause" } }))
		end
		return nil, select(2, load(st, url))
	end

	-- The rest only act on a running player.
	if not playing(st) and action ~= "stop" then return end
	if not st.child then return end
	local cmd = ({
		pause = { "cycle", "pause" },
		stop = { "stop" },
		loop = { "cycle-values", "loop-file", "inf", "no" },
		quit = { "quit" },
		rew = { "seek", "-" .. tostring(arg or 10), "relative+exact" },
		ff = { "seek", tostring(arg or 10), "relative+exact" },
		jump = { "seek", tostring(arg or 0), "absolute-percent+exact" },
		vol = { "add", "volume", arg == "down" and "-5" or "5" },
	})[action]
	if not cmd then return nil, "Unknown action: " .. tostring(action) end
	return nil, select(2, send(st, { cmd }))
end)

-- Returns the folders, and true the first time it's called in this yazi.
local dirs = ya.sync(function(st)
	local first = not st.swept
	st.swept = true
	return st.root, st.dir, first
end)

local function setup(st, opts)
	opts = opts or {}
	st.opts = {
		mpv = opts.mpv or "mpv",
		mpv_args = opts.mpv_args or {},
		ya = opts.ya,
	}
	for _, a in ipairs(split_args(os.getenv("AUDITION_MPV_ARGS"))) do
		st.opts.mpv_args[#st.opts.mpv_args + 1] = a
	end
	-- Only names the spool folder. mpv inherits the real YAZI_ID from yazi's
	-- environment; on Windows Lua's os.getenv can't see it, so don't pass this one on.
	st.id = os.getenv("YAZI_ID") or tostring(math.floor(ya.time() * 1e6))
	-- <tmp>/yazi-audition/ holds the mpv script and one spool folder per yazi.
	st.root = tostring(Url(tmpdir()):join("yazi-audition"))
	st.dir = tostring(Url(st.root):join(st.id))
	st.auto, st.now = false, nil

	-- Play-as-you-move: every audio file the cursor lands on starts playing.
	ps.sub("hover", function()
		if not st.auto then return end
		local h = cx.active.current.hovered
		if not is_audio(h) then return end
		local url = tostring(h.url)
		if url == st.last then return end
		st.last = url
		load(st, url)
	end)

	-- State pushed from mpv.
	ps.sub_remote("audition", function(body)
		st.now, st.seen = body, ya.time()
		ui.render()
	end)

	if opts.status == false then return end
	Status:children_add(function()
		local n, spans = st.now, {}
		if st.auto then
			spans[#spans + 1] = ui.Span(" AUTO "):style(ui.Style():fg("black"):bg("yellow"):bold())
			spans[#spans + 1] = ui.Span(" ")
		end
		if st.child and n and not n.idle and n.path then
			local name = n.path:match("([^/\\]+)$") or n.path
			if (utf8.len(name) or #name) > 36 then name = name:sub(1, (utf8.offset(name, 34) or 34) - 1) .. "…" end
			local icon = n.paused and "⏸ " or "▶ "
			spans[#spans + 1] = ui.Span(icon .. name .. " "):style(ui.Style():fg("cyan"))
			spans[#spans + 1] = ui.Span(fmt(n.pos) .. "/" .. fmt(n.dur)):style(ui.Style():fg("yellow"))
			if n.loop then spans[#spans + 1] = ui.Span(" ⟳"):style(ui.Style():fg("magenta")) end
			if n.vol and n.vol ~= 100 then spans[#spans + 1] = ui.Span(" " .. n.vol .. "%"):style(ui.Style():fg("blue")) end
			spans[#spans + 1] = ui.Span("  ")
		end
		return ui.Line(spans)
	end, 50, Status.RIGHT)
end

local function entry(_, job)
	-- Folders are made here, in async context; the sync side can't mkdir. On the
	-- first keypress, also clear empty spool folders left by yazis that were killed.
	local root, own, first = dirs()
	if first then fs.remove("dir_clean", Url(root)) end
	fs.create("dir_all", Url(own))
	local msg, err = run(job.args[1], job.args[2])
	if err then
		ya.notify { title = "Audition", content = err, timeout = 2, level = "warn" }
	elseif msg then
		ya.notify { title = "Audition", content = msg, timeout = 1.5 }
	end
end

return { setup = setup, entry = entry }
