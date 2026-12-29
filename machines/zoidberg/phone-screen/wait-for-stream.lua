-- Plays the phone's stream whenever it is there and waits when it is not, so
-- the app can be opened before the phone starts streaming and survives the
-- phone stopping and starting again.
--
-- While a stream plays, an idle inhibitor keeps autosleep from suspending the
-- machine (a silent screen plays no audio for it to notice); while waiting,
-- nothing is held and the normal idle window applies.

local opts = { ["url"] = "", ["publish"] = "", ["inhibit"] = "" }
require("mp.options").read_options(opts, "phone")

local retry_seconds = 2
local inhibitor = nil
local waiting = nil

local function show_waiting()
    mp.osd_message("Waiting for the phone\nStart ScreenStream (RTSP) to " .. opts.publish, retry_seconds + 1)
end

local function release()
    if inhibitor then
        mp.abort_async_command(inhibitor)
        inhibitor = nil
    end
end

local function hold()
    if inhibitor or opts.inhibit == "" then return end
    inhibitor = mp.command_native_async({
        name = "subprocess",
        playback_only = false,
        args = {
            opts.inhibit, "--what=idle", "--who=Phone Screen",
            "--why=Phone screen on the TV", "sleep", "infinity",
        },
    }, function() end)
end

local function try()
    waiting = nil
    mp.commandv("loadfile", opts.url)
end

mp.register_event("file-loaded", function()
    mp.osd_message("")
    hold()
end)

mp.register_event("end-file", function()
    release()
    show_waiting()
    if not waiting then
        waiting = mp.add_timeout(retry_seconds, try)
    end
end)

mp.register_event("shutdown", release)

show_waiting()
try()
