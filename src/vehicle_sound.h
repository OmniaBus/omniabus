#pragma once

#include <atomic>
#include <memory>

#include <godot_cpp/classes/audio_frame.hpp>
#include <godot_cpp/classes/audio_stream.hpp>
#include <godot_cpp/classes/audio_stream_playback.hpp>
#include <godot_cpp/classes/audio_stream_wav.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

#include "audio/bus_diesel_voice.h"
#include "audio/diesel_voice.h"
#include "audio/vehicle_synth.h"

namespace godot {

// Live state shared by a VehicleSoundStream (main thread writes) and its playbacks (the audio
// thread reads): parameters as atomics, so neither side waits for the other.
struct VehicleSoundShared {
	// Engine: rpm, load (fuel), running, turbine_rpm, axle_rpm, drive_torque, converter_slip,
	// compressor, gear, pedal. Road: speed, wet, slip, wind.
	static constexpr int PARAMS = 10;
	static constexpr int ENGINE_PARAMS = 10;
	std::atomic<float> params[PARAMS];
	int voice = 0; // 0 engine, 1 road; fixed once a playback exists
	omnia::audio::EngineConfig engine;
	omnia::audio::RoadConfig road;
	// 0 = procedural EngineVoice, 1 = the maintainer's diesel with its original tuning,
	// 2 = that diesel adapted to the bus (DieselConfig::adapted), 3 / 4 = its city-bus version, calm /
	// with more character (BusDieselConfig).
	int engine_model = 0;
	omnia::audio::DieselConfig diesel;
	omnia::audio::BusDieselConfig bus_diesel;
	VehicleSoundShared() {
		for (auto &p : params) {
			p.store(0.0f, std::memory_order_relaxed);
		}
	}
};

// A procedural, endless vehicle sound (src/audio/vehicle_synth.h) for an AudioStreamPlayer(3D):
// voice "engine" (diesel + drivetrain) or "road" (tyres + wind). The synthesis runs on the audio
// thread, so a stalled main thread (tile loading) never starves it; the game sets parameters
// whenever the simulation steps.
class VehicleSoundStream : public AudioStream {
	GDCLASS(VehicleSoundStream, AudioStream)

protected:
	static void _bind_methods();

public:
	VehicleSoundStream();

	// "engine" or "road" plus the voice's character, before the stream plays. Engine keys:
	// cylinders, idle_rpm, max_rpm, engine_gain, turbo_gain, drivetrain_gain, seed. Road keys:
	// tyre_gain, wind_gain, seed. Unknown keys are ignored.
	void configure(const String &p_voice, const Dictionary &p_config);
	String get_voice() const;

	// Engine voice inputs (see omnia::audio::EngineParams).
	void set_engine(double p_rpm, double p_load, double p_running, double p_turbine_rpm, double p_axle_rpm,
			double p_drive_torque, double p_converter_slip, double p_compressor);
	// Gear (0 = neutral) and accelerator after limiter/governor, for the diesel engine models.
	void set_engine_drive(int64_t p_gear, double p_pedal);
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

	// Offline rendering for tools/tests: `params` holds blocks of 10 (engine) or 4 (road) floats,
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
	omnia::audio::DieselVoice diesel_;
	omnia::audio::BusDieselVoice bus_diesel_;
	omnia::audio::RoadVoice road_;
	bool active_ = false;
	static constexpr int CHUNK = 256;
	float buf_[CHUNK];
};

} // namespace godot
