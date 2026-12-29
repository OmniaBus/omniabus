-- Door control and stop request of the default bus (script API 0, docs/formats/bus-package-v0.md).
--
-- O (switch "doors") opens all doors at a standstill; pressing it again flashes the door
-- warning lamp and beeps for a second, then closes them. The game asks for the same with the events
-- "service.doors_open" / "service.doors_close" (automatic doors, autopilot).
-- A stop request (a passenger, or B = switch "stop_request") rings the chime once and lights the
-- stop request lamp until the doors open.

local DOORS = { "front", "middle", "rear" }
local MAX_OPEN_SPEED = 0.5 -- m/s
local WARNING_TIME = 1.0 -- s before the doors start to close
local BLINK = 0.25 -- s

local doors_open = false
local warning_on = false

local function command_doors(open)
	doors_open = open
	for _, name in ipairs(DOORS) do
		vehicle.set("door." .. name, open)
	end
end

local function set_stop_request(on)
	vehicle.set("lamp.stop_request", on and 1 or 0)
	vehicle.set("sound.stop_chime", on) -- rings when it turns true
end

local function set_warning(on)
	warning_on = on
	vehicle.set("lamp.door_warning", on and 1 or 0)
	vehicle.set("sound.door_warning", on)
end

local function start_closing()
	if doors_open and not timer.active("close") then
		timer.start("close", WARNING_TIME)
		timer.start("blink", BLINK, true)
		set_warning(true)
	end
end

local function stop_warning()
	timer.stop("close")
	timer.stop("blink")
	set_warning(false)
end

local function open_doors()
	if doors_open then
		stop_warning() -- somebody is still boarding
	elseif math.abs(vehicle.get("speed") or 0) < MAX_OPEN_SPEED then
		command_doors(true)
		set_stop_request(false)
	end
end

function on_event(name, value)
	if value ~= true then
		return
	end
	if name == "service.doors_open" then
		open_doors()
	elseif name == "service.doors_close" then
		start_closing()
	elseif name == "switch.doors" then
		if doors_open then
			start_closing()
		else
			open_doors()
		end
	elseif (name == "switch.stop_request" or name == "passenger.stop_request") and not doors_open then
		set_stop_request(true)
	end
end

function on_timer(name)
	if name == "blink" then
		set_warning(not warning_on)
	elseif name == "close" then
		stop_warning()
		command_doors(false)
	end
end

function on_tick(dt)
	-- Telltale: lit while any door is not fully closed.
	local any_open = false
	for _, name in ipairs(DOORS) do
		if (vehicle.get("door." .. name .. ".position") or 0) > 0 then
			any_open = true
		end
	end
	vehicle.set("lamp.door_open", any_open and 1 or 0)
end
