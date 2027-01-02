extends "res://tests/framework/test_case.gd"
## The guard against the engine's audio race (AudioMix.leave_mix, docs/engine-audio-race.md): the engine
## frees the bus details of a player one frame after they were replaced, even while the audio thread reads
## them. So the main loop must never finish a whole frame within one mix.

const BUS := &"MixGuardTest"
const STEP_MS := 20


## Takes its time on the audio thread, in the middle of a mix, and counts the frames that pass meanwhile.
class SlowInstance extends AudioEffectInstance:
	var steps := 0
	var most_frames := 0

	func _process_silence() -> bool:
		var before := Engine.get_process_frames()
		OS.delay_msec(STEP_MS)
		most_frames = maxi(most_frames, Engine.get_process_frames() - before)
		steps += 1
		return false


class SlowEffect extends AudioEffect:
	var instance := SlowInstance.new()

	func _instantiate() -> AudioEffectInstance:
		return instance


func test_no_whole_frame_passes_during_a_mix() -> void:
	var effect := SlowEffect.new()
	var index := AudioServer.bus_count
	AudioServer.lock()  # add_bus changes the bus list without it
	AudioServer.add_bus()
	AudioServer.unlock()
	AudioServer.set_bus_name(index, BUS)
	AudioServer.add_bus_effect(index, effect)
	var end := Time.get_ticks_msec() + 5000
	while effect.instance.steps < 12 and Time.get_ticks_msec() < end:
		await tree.process_frame
	AudioServer.remove_bus(AudioServer.get_bus_index(BUS))
	assert_true(effect.instance.steps >= 12, "the audio thread mixes (%d steps)" % effect.instance.steps)
	# 1 = the frame that was under way when the mix began ends; the next one waits for the mix.
	assert_true(effect.instance.most_frames <= 1, "%d frames passed during one mix step" % effect.instance.most_frames)


func test_guard_runs_while_the_game_is_paused() -> void:
	assert_true(tree.process_frame.is_connected(AudioMix.leave_mix), "once per frame, also in the pause menu and while loading")
