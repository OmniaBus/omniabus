# Engine race between the audio thread and the main loop (Godot 4.7.2)

Upstream: [godot#124217](https://github.com/godotengine/godot/issues/124217), open, not fixed in 4.7.2
(also reported on 4.8).

About 1 % of the headless drives ended with signal 11 in a thread without any frame of ours. It is the
audio thread, not a worker: `Thread::callback` → `AudioDriverDummy::thread_func` →
`AudioServer::_driver_process` → `_mix_step` → copy of a `StringName`.

## Mechanism

- `AudioServer::_mix_step` loads the pointer `playback->bus_details` and then copies the struct (six bus
  names and volumes). Nothing protects the struct between the two.
- The main loop replaces that struct on every volume change. Every playing `AudioStreamPlayer3D` does so
  in every physics step (godot#125219), `volume_db` on an `AudioStreamPlayer` at once.
- `AudioServer::_cleanup_lists` (end of every main-loop iteration) frees a replaced struct one iteration
  later, without looking at the audio thread.

If the scheduler takes the CPU from the audio thread between load and copy for longer than that, it reads
freed memory: a crash there, or a damaged heap that crashes the main thread later
(`_cleanup_lists` → `delete bus_details`). Headless iterations take about a millisecond or less, so
a busy machine is enough. At 60 fps the audio thread has to stand still for more than a frame (16 ms):
rarer, but the code is the same with every audio driver, and a
game on Android crashed this way (godot#126635, a fix that was closed without a merge).

## Workaround

`AudioMix.leave_mix()` runs once per frame (`SceneTree.process_frame`, also while paused): it takes the audio
driver's lock and releases it. Every driver holds that lock during a mix, so a mix that could have seen a struct
replaced in the previous frame has ended before the engine frees it at the end of this one.

Cost, accepted:

- The main loop waits when a mix is under way at that moment. The drivers also hold the lock for work on the device:
  PulseAudio for a round trip to its server once per second, PulseAudio, WASAPI and ALSA while they open a new output
  device. A frame can take longer then.
- CoreAudio (macOS) does not wait for the lock: if a mix is due in the instant the game holds it, it plays one silent
  buffer. The game holds it for about a microsecond per frame, so this should be rare; not measured on a Mac.

Code that runs its own main loop or `SceneTree` with sound but without the autoload `Game` is not covered.
Guarded by `game/tests/unit/test_audio_mix_guard.gd` (at most one frame ends during a mix).
Remove it when godot#124217 is fixed in the pinned engine (ADR 0008).
