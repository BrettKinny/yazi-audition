--- @since 26.9.1
--- audition.yazi: play, pause, seek and jump around the hovered audio file in a
--- background mpv without leaving yazi, with an optional play-as-you-move mode and
--- a now-playing readout in the status bar. Tested on Linux and Windows.
---
--- How it talks to mpv, with no sockets or helper tools:
---   yazi -> mpv  each command is a small JSON file dropped into a private spool
---                folder, which an mpv script (embedded below) picks up every 40 ms.
---   mpv -> yazi  that script pushes now-playing state with `ya pub-to`; when that
---                fails because this yazi has exited, mpv quits itself.
---
--- Spool folder: <XDG_RUNTIME_DIR|TMPDIR|TEMP|TMP|/tmp>/yazi-audition-<uid> (no uid
--- on Windows), owner-only. Every file in it is named after the yazi instance it
--- belongs to: <id>.lua (the mpv script), <id>.alive (heartbeat), <id>-*.json.

-- The mpv side, written to <spool>/<id>.lua and loaded with --script.
local MPV_SCRIPT = [==[
local utils = require("mp.utils")
local dir, id = os.getenv("AUDITION_DIR"), os.getenv("AUDITION_ID")
local yazi_id = os.getenv("YAZI_ID")
local ya = os.getenv("AUDITION_YA") or "ya"
if not dir or not id or not yazi_id then return end

-- Only the commands the plugin sends are run; anything else is ignored.
local PROPS = { pause = true, ["loop-file"] = true, volume = true }
local SEEK = { ["relative+exact"] = true, ["absolute-percent+exact"] = true }
local function allowed(c)
	if type(c) ~= "table" then return false end
	local name, a, b = c[1], c[2], c[3]
	if name == "loadfile" then return #c == 3 and type(a) == "string" and b == "replace" end
	if name == "set" or name == "cycle" or name == "cycle-values" or name == "add" then
		return PROPS[a] == true
	end
	if name == "seek" then return #c == 3 and tonumber(a) ~= nil and SEEK[b] == true end
	return name == "stop" and #c == 1
end

local function own_files(suffix)
	local out = {}
	for _, name in ipairs(utils.readdir(dir, "files") or {}) do
		if name:sub(1, #id + 1) == id .. "-" and name:sub(-#suffix) == suffix then out[#out + 1] = name end
	end
	table.sort(out)
	return out
end

-- Run this instance's command files, oldest first.
local function drain()
	for _, name in ipairs(own_files(".json")) do
		local path = utils.join_path(dir, name)
		local f = io.open(path, "rb")
		local body = f and f:read("*a")
		if f then f:close() end
		os.remove(path)
		local cmds = body and utils.parse_json(body)
		for _, c in ipairs(type(cmds) == "table" and cmds or {}) do
			if allowed(c) then
				mp.command_native(c)
			else
				mp.msg.warn("audition: ignored command " .. utils.format_json(c))
			end
		end
	end
end
mp.add_periodic_timer(0.04, drain)

-- Heartbeat file, so another yazi's cleanup knows this instance is alive.
local alive = utils.join_path(dir, id .. ".alive")
local function touch()
	local f = io.open(alive, "w")
	if f then f:write(tostring(os.time())); f:close() end
end
touch()
mp.add_periodic_timer(30, touch)

-- Push state to yazi on every change, and at least every 2 s. Two failed pushes in
-- a row mean the owning yazi has gone; not being able to run `ya` at all means we
-- could never tell, so quit in both cases rather than linger.
local last, last_at, fails = "", -1e9, 0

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
		args = { ya, "pub-to", yazi_id, "audition", "--json", json },
	}, function(_, res)
		if res and res.error_string == "init" then
			mp.msg.error("audition: could not run '" .. ya .. "'; quitting")
			mp.command("quit")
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
	for _, name in ipairs(own_files(".json")) do os.remove(utils.join_path(dir, name)) end
	os.remove(alive)
	os.remove(utils.join_path(dir, id .. ".lua"))
end)
]==]

local STALE = 6 -- seconds without a report before mpv counts as gone
local ORPHAN = 600 -- seconds before another instance's leftover files are swept

local AUDIO = {}
for e in ([[
	mp3 mp2 flac wav aif aiff aifc m4a m4b aac alac ogg oga opus spx wma wv ape mka
	mpc ac3 eac3 dts dsf dff caf w64 au snd amr tta tak ra weba
]]):gmatch("%S+") do
	AUDIO[e] = true
end

-- yazi after 26.9.1 returns Time userdata from ya.time() and Stat.mtime, and
-- renames File.cha / fs.cha to File.stat / fs.stat. Accept both.
local function secs(t)
	if type(t) == "number" then return t end
	local ok, u = pcall(function() return t.unix end)
	if ok and type(u) == "function" then u = u(t) end
	return tonumber(u) or 0
end
local function now() return secs(ya.time()) end
local function stat_of(file)
	local ok, s = pcall(function() return file.stat end)
	if ok and s then return s end
	return file.cha
end
local fs_stat = fs.stat or fs.cha

local WINDOWS = ya.target_family() == "windows"

local function is_audio(file)
	if not file or stat_of(file).is_dir then return false end
	local ext = file.name:match("%.([^.]+)$")
	if ext and AUDIO[ext:lower()] then return true end
	local ok, mime = pcall(function() return file:mime() end)
	return ok and type(mime) == "string" and mime:sub(1, 6) == "audio/"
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

local function spool(st, name) return tostring(Url(st.root):join(name)) end

-- Write a file under a temporary name, then rename it into place, so readers never
-- see half of it.
local function write_atomic(path, data)
	local tmp = path .. ".part"
	local f = io.open(tmp, "wb")
	if not f then return false end
	f:write(data)
	f:close()
	if WINDOWS then os.remove(path) end -- rename doesn't replace on Windows
	return os.rename(tmp, path) ~= nil
end

-- mpv counts as alive once spawned until it has been quiet for STALE seconds.
local function alive(st)
	return st.child ~= nil and now() - (st.seen or st.started or 0) < STALE
end

local function playing(st)
	local n = st.now
	return alive(st) and st.seen and n and not n.idle and n.path or nil
end

-- Start mpv if it isn't running. Runs in sync context: a Child kept in plugin state
-- survives the keypress that started it (one spawned from an async entry is killed
-- when the entry returns). mpv's own watchdog ends it when yazi exits.
local function ensure_mpv(st)
	if alive(st) then return true end
	local warn
	if st.child then
		if not st.seen then
			warn = "mpv started but never reported back. Check the mpv_args option, and "
				.. "that `ya --version` matches your yazi."
		end
		st.child:start_kill()
	end
	st.child, st.now, st.seen = nil, nil, nil

	local script = spool(st, st.id .. ".lua")
	if not write_atomic(script, MPV_SCRIPT) then return false, "cannot write " .. script end

	local args = {
		"--no-config", "--idle=yes", "--no-video", "--force-window=no", "--audio-display=no",
		"--no-terminal", "--keep-open=no", "--gapless-audio=no", "--hr-seek=yes",
		"--script=" .. script,
	}
	for _, a in ipairs(st.opts.mpv_args) do args[#args + 1] = a end

	local cmd = Command(st.opts.mpv):arg(args):env("AUDITION_DIR", st.root):env("AUDITION_ID", st.id)
	if st.opts.ya then cmd = cmd:env("AUDITION_YA", st.opts.ya) end
	local child, err = cmd:stdin(Command.NULL):stdout(Command.NULL):stderr(Command.NULL):spawn()
	if not child then
		return false, string.format("cannot start %s (is mpv installed and on PATH? see the mpv option): %s",
			st.opts.mpv, tostring(err))
	end
	st.child, st.started = child, now()
	return true, warn
end

-- Queue mpv commands (each a list, as in mpv's JSON IPC) as one spool file.
local function send(st, cmds)
	local ok, err = ensure_mpv(st)
	if not ok then return false, err end
	st.seq = (st.seq or 0) + 1
	local name = string.format("%s-%017.6f-%06d.json", st.id, now(), st.seq)
	if not write_atomic(spool(st, name), ya.json_encode(cmds)) then
		return false, "cannot write to " .. st.root
	end
	return true, err -- err may carry a warning from ensure_mpv
end

local function load(st, url)
	return send(st, { { "set", "pause", "no" }, { "loadfile", url, "replace" } })
end

local function second(_, b) return b end

-- Everything below that touches state or mpv runs in sync context.
local run = ya.sync(function(st, action, arg)
	local h = cx.active.current.hovered
	local url = h and is_audio(h) and tostring(h.url) or nil

	if action == "auto" then
		st.auto = not st.auto
		st.last = nil
		local err
		if st.auto and url then
			st.last = url
			err = second(load(st, url))
		elseif not st.auto and alive(st) then
			err = second(send(st, { { "stop" } }))
		end
		ui.render()
		return st.auto and "Play-as-you-move on" or "Play-as-you-move off", err
	end

	if action == "play" then
		if not url then return nil, "Not an audio file" end
		if playing(st) == url then return nil, second(send(st, { { "cycle", "pause" } })) end
		return nil, second(load(st, url))
	end

	if action == "stop" then
		if alive(st) then return nil, second(send(st, { { "stop" } })) end
		return
	end

	local n = tonumber(arg)
	local cmd
	if action == "pause" then
		cmd = { "cycle", "pause" }
	elseif action == "loop" then
		cmd = { "cycle-values", "loop-file", "inf", "no" }
	elseif action == "vol" then
		if arg ~= "up" and arg ~= "down" then return nil, "vol takes up or down" end
		cmd = { "add", "volume", arg == "down" and "-5" or "5" }
	elseif action == "rew" or action == "ff" then
		n = n or (arg == nil and 10 or nil)
		if not n or n <= 0 then return nil, action .. " takes a number of seconds" end
		cmd = { "seek", tostring(action == "rew" and -n or n), "relative+exact" }
	elseif action == "jump" then
		if not n or n < 0 or n > 100 then return nil, "jump takes a percentage, 0 to 100" end
		cmd = { "seek", tostring(n), "absolute-percent+exact" }
	else
		return nil, "Unknown action: " .. tostring(action)
	end
	if not playing(st) then return end -- nothing to act on
	return nil, second(send(st, { cmd }))
end)

-- Returns the spool folder, this instance's id, and whether it still needs
-- preparing (first keypress in this yazi).
local session = ya.sync(function(st)
	if not st.root then return nil end
	return st.root, st.id, not st.ready, st.opts.ya or "ya"
end)
local mark_ready = ya.sync(function(st) st.ready = true end)

-- Create the spool folder, make sure it's ours and private, and check `ya` runs.
local function prepare(root, ya_bin)
	fs.create("dir_all", Url(root))
	local c = fs_stat(Url(root))
	if not c or not c.is_dir or c.is_link then return false, root .. " is not a folder" end
	if not WINDOWS then
		if c.uid ~= ya.uid() then return false, root .. " belongs to another user, not using it" end
		if math.floor(c.mode) % 64 ~= 0 then
			Command("chmod"):arg({ "700", root }):status()
			c = fs_stat(Url(root))
			if not c or math.floor(c.mode) % 64 ~= 0 then return false, "cannot make " .. root .. " private" end
		end
	end
	local out = Command(ya_bin):arg({ "--version" }):stdout(Command.PIPED):stderr(Command.PIPED):output()
	if not out or not out.status.success then
		return false, "cannot run `" .. ya_bin .. "`, which audition needs; is it on PATH? (see the ya option)"
	end
	return true
end

-- Remove files left by yazi instances that have been gone for ORPHAN seconds.
-- read_dir doesn't fill in mtime, so each file is stat'ed; a file whose age can't
-- be read is never removed.
local function sweep(root, own)
	local files = fs.read_dir(Url(root), {})
	if not files then return end
	local t, fresh, old = now(), {}, {}
	for _, f in ipairs(files) do
		local c = fs_stat(f.url)
		local age = c and c.mtime and t - secs(c.mtime)
		local id = f.name:match("^(%d+)[.-]") or f.name:match("^(%d+)$")
		if age and f.name:match("^%d+%.alive$") and age < ORPHAN then fresh[id] = true end
		if id and id ~= own and age and age > ORPHAN then old[#old + 1] = { id = id, url = f.url, dir = c.is_dir } end
	end
	for _, f in ipairs(old) do
		if not fresh[f.id] then fs.remove(f.dir and "dir_all" or "file", f.url) end
	end
end

local function setup(st, opts)
	opts = opts or {}
	local mpv_args = {}
	for _, a in ipairs(opts.mpv_args or {}) do mpv_args[#mpv_args + 1] = a end
	for _, a in ipairs(split_args(os.getenv("AUDITION_MPV_ARGS"))) do mpv_args[#mpv_args + 1] = a end
	st.opts = { mpv = opts.mpv or "mpv", mpv_args = mpv_args, ya = opts.ya }

	-- Only names this instance's spool files; mpv gets the real YAZI_ID from the
	-- environment it inherits.
	local ok, v = pcall(function() return ya.id("app").value end)
	st.id = ok and v and string.format("%.0f", v) or os.getenv("YAZI_ID") or string.format("%.0f", now() * 1e6)
	local name = WINDOWS and "yazi-audition" or ("yazi-audition-" .. ya.uid())
	st.root = tostring(Url(opts.dir or tmpdir()):join(name))
	st.auto, st.now = false, nil

	-- Play-as-you-move: every audio file the cursor lands on starts playing.
	ps.sub("hover", function()
		if not st.auto or not st.ready then return end
		local h = cx.active.current.hovered
		if not is_audio(h) then return end
		local url = tostring(h.url)
		if url == st.last then return end
		st.last = url
		local _, err = load(st, url)
		if err and err ~= st.last_err then ya.notify { title = "Audition", content = err, timeout = 3, level = "warn" } end
		st.last_err = err
	end)

	-- State pushed from mpv.
	ps.sub_remote("audition", function(body)
		st.now, st.seen = body, now()
		ui.render()
	end)

	if opts.status == false then return end
	local name_pat = WINDOWS and "([^/\\]+)$" or "([^/]+)$" -- file name, without folders
	Status:children_add(function()
		local n, spans = st.now, {}
		if st.auto then
			spans[#spans + 1] = ui.Span(" AUTO "):style(ui.Style():fg("black"):bg("yellow"):bold())
			spans[#spans + 1] = ui.Span(" ")
		end
		if playing(st) then
			local name = n.path:match(name_pat) or n.path
			if (utf8.len(name) or #name) > 36 then
				name = (utf8.len(name) and name:sub(1, utf8.offset(name, 34) - 1) or name:sub(1, 33)) .. "…"
			end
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

local function notify(content, level)
	ya.notify { title = "Audition", content = content, timeout = level and 4 or 1.5, level = level }
end

local function entry(_, job)
	local root, id, first, ya_bin = session()
	if not root then return notify("Add require(\"audition\"):setup() to your init.lua", "error") end
	if first then
		local ok, err = prepare(root, ya_bin)
		if not ok then return notify(err, "error") end
		sweep(root, id)
		mark_ready()
	end
	local msg, err = run(job.args[1], job.args[2])
	if err then
		notify(err, "warn")
	elseif msg then
		notify(msg)
	end
end

return { setup = setup, entry = entry }
