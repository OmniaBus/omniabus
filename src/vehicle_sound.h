#pragma once

#include <atomic>
#include <memory>

#include <godot_cpp/classes/audio_frame.hpp>
#include <godot_cpp/classes/audio_stream.hpp>
#include <godot_cpp/classes/audio_stream_playback.hpp>
#include <godot_cpp/classes/audio_stream_wav.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

#include "audio/engine_voice.h"
#include "audio/loop_voice.h"
#include "audio/vehicle_synth.h"

namespace godot {

// Live state shared by a VehicleSoundStream (main thread writes) and its playbacks (the audio
// thread reads): parameters as atomics, so neither side waits for the other.
struct VehicleSoundShared {
	// Engine: rpm, fuel, running, turbine_rpm, axle_rpm, drive_torque, converter_slip,
	// compressor, gear, pedal. Road: speed, wet, slip, wind.
	static constexpr int PARAMS = 10;
	static constexpr int ENGINE_PARAMS = 10;
	std::atomic<float> params[PARAMS];
	enum { ENGINE = 0, ROAD = 1, LOOPS = 2 };
	int voice = ENGINE; // fixed once a playback exists
	omnia::audio::EngineConfig engine;
	omnia::audio::RoadConfig road;
	std::shared_ptr<const omnia::audio::LoopSet> loops;
	VehicleSoundShared() {
		for (auto &p : params) {
			p.store(0.0f, std::memory_order_relaxed);
		}
	}
};

// A procedural, endless vehicle sound (src/audio/vehicle_synth.h) for an AudioStreamPlayer(3D):
// voice "engine" (diesel + drivetrain), "loops" (an engine from recordings, src/audio/loop_voice.h) or
// "road" (tyres + wind). The synthesis runs on the audio
// thread, so a stalled main thread (tile loading) never starves it; the game sets parameters
// whenever the simulation steps.
class VehicleSoundStream : public AudioStream {
	GDCLASS(VehicleSoundStream, AudioStream)

protected:
	static void _bind_methods();

public:
	VehicleSoundStream();

	// "engine", "loops" or "road" plus the voice's character, before the stream plays. Engine keys:
	// cylinders, idle_rpm, max_rpm, engine_gain, turbo_gain, drivetrain_gain, compressor_gain, seed, the
	// traits hum, growl, clatter, roughness, muffling, fan, whine (omnia::audio::EngineTraits) and
	// recorded (true = only what a recorded engine leaves: turbo, drivetrain, compressor). Loops key:
	// loops ([{samples: PackedFloat32Array, rate, rpm, load: 0 | 1 | -1, volume}]), driven by
	// set_engine(). Road keys: tyre_gain, wind_gain, seed. Unknown keys are ignored.
	void configure(const String &p_voice, const Dictionary &p_config);
	String get_voice() const;

	// Engine voice inputs (see omnia::audio::EngineParams).
	void set_engine(double p_rpm, double p_fuel, double p_running, double p_turbine_rpm, double p_axle_rpm,
			double p_drive_torque, double p_converter_slip, double p_compressor, int64_t p_gear, double p_pedal);
	// Road voice inputs (see omnia::audio::RoadParams).
	void set_road(double p_speed, double p_wet, double p_slip, double p_wind);

	Ref<AudioStreamPlayback> _instantiate_playback() const override;
	String _get_stream_name() const override { return "VehicleSound"; }
	double _get_length() const override { return 0.0; }
	bool _is_monophonic() const override { return true; }

	// One-shot or loop effect (omnia::audio::render_effect) as a 16-bit mono AudioStreamWAV at
	// `mix_rate`; loops loop forward over the whole buffer. Null for an unknown name.
	static Ref<AudioStreamWAV> render_effect(const String &p_name, int64_t p_seed, int64_t p_mix_rate);
	static PackedStringArray effect_names();
	static bool is_loop_effect(const String &p_name);

	// Decodes an untrusted WAV file of a package (limits: src/audio/sample_file.h) to mono:
	// {"samples": PackedFloat32Array, "rate": Hz, "seam": step across the loop point (> 1.5 clicks; such a loop
	// comes back crossfaded), "peak": loudest sample} or {"error": String}. `loop` picks the length limits.
	static Dictionary decode_sound(const PackedByteArray &p_data, bool p_loop);
	// Length of a sound file from its header, without decoding it; 0 if decode_sound() refuses it.
	static int64_t sound_frames(const PackedByteArray &p_data, bool p_loop);
	// Samples as a 16-bit mono AudioStreamWAV, looping over the whole buffer if `loop`.
	static Ref<AudioStreamWAV> to_wav(const PackedFloat32Array &p_samples, int64_t p_mix_rate, bool p_loop);

	// Offline rendering for tools/tests: `params` holds blocks of 10 (engine, loops) or 4 (road) floats,
	// one block per `block_frames` output frames. Returns mono samples at `mix_rate`.
	PackedFloat32Array render_offline(const PackedFloat32Array &p_params, int64_t p_block_frames, int64_t p_mix_rate) const;

private:
	std::shared_ptr<VehicleSoundShared> shared_;
};

class VehicleSoundPlayback : public AudioStreamPlayback {
	GDCLASS(VehicleSoundPlayback, AudioStreamPlayback)

protected:
	static void _bind_methods() {}

public:
	void setup(const std::shared_ptr<VehicleSoundShared> &p_shared, float p_rate);

	void _start(double p_from_pos) override { active_ = true; }
	void _stop() override { active_ = false; }
	bool _is_playing() const override { return active_; }
	int32_t _get_loop_count() const override { return 0; }
	double _get_playback_position() const override { return 0.0; }
	void _seek(double p_position) override {}
	int32_t _mix(AudioFrame *p_buffer, float p_rate_scale, int32_t p_frames) override;

private:
	std::shared_ptr<VehicleSoundShared> shared_;
	omnia::audio::EngineVoice engine_;
	omnia::audio::RoadVoice road_;
	omnia::audio::LoopVoice loops_;
	bool active_ = false;
	static constexpr int CHUNK = 256;
	float buf_[CHUNK];
};

} // namespace godot
