-- Door control for the default bus (script API 0, docs/formats/bus-package-v0.md).
--
-- O (switch "doors") opens all doors at a standstill; pressing it again flashes the door
-- warning lamp for a second, then closes them (a beep follows once the game has sound).
-- B (switch "stop_request") lights the stop request lamp until the doors open.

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

local function start_closing()
	timer.start("close", WARNING_TIME)
	timer.start("blink", BLINK, true)
	warning_on = true
	vehicle.set("lamp.door_warning", 1)
end

function on_event(name, pressed)
	if not pressed then
		return
	end
	if name == "switch.doors" then
		if doors_open then
			if not timer.active("close") then
				start_closing()
			end
		elseif math.abs(vehicle.get("speed") or 0) < MAX_OPEN_SPEED then
			command_doors(true)
			vehicle.set("lamp.stop_request", 0)
		end
	elseif name == "switch.stop_request" and not doors_open then
		vehicle.set("lamp.stop_request", 1)
	end
end

function on_timer(name)
	if name == "blink" then
		warning_on = not warning_on
		vehicle.set("lamp.door_warning", warning_on and 1 or 0)
	elseif name == "close" then
		timer.stop("blink")
		vehicle.set("lamp.door_warning", 0)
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
