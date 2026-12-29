class_name FrameSteps
## Main-thread work of the world streaming per frame, for the join probe (tools/join_probe.sh):
## TileWorld reports each step it times ("join job 'Gelände' 14/x/y", "ground collision job", …)
## with its duration; the probe takes the steps of every frame and puts them next to the frame
## time. Off (one bool test per step) unless `enabled` is set (OMNIABUS_STEP_LOG=1 or the probe).

static var enabled := OS.has_environment("OMNIABUS_STEP_LOG")
static var _steps: Array = []  # [what, ms]
const MIN_MS := 0.5  # shorter steps are not kept


static func add(what: String, usec: int) -> void:
	if enabled and usec >= MIN_MS * 1000.0:
		_steps.append([what, usec / 1000.0])


## The steps recorded since the last call ([what, ms] each), oldest first.
static func take() -> Array:
	var out := _steps
	_steps = []
	return out
