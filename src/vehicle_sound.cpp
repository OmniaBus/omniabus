#include "vehicle_sound.h"

#include <algorithm>
#include <cmath>
#include <vector>

#include <godot_cpp/classes/audio_server.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>

namespace godot {

namespace {

float num(const Dictionary &d, const char *key, float fallback) {
	if (!d.has(key)) {
		return fallback;
	}
	const Variant v = d[key];
	if (v.get_type() == Variant::FLOAT || v.get_type() == Variant::INT) {
		const double x = v;
		return std::isfinite(x) ? static_cast<float>(x) : fallback;
	}
	return fallback;
}

// Engine inputs from 10 floats (VehicleSoundShared::params order) into the chosen model.
void render_engine(int model, omnia::audio::EngineVoice &engine, omnia::audio::DieselVoice &diesel,
		omnia::audio::BusDieselVoice &bus_diesel, const float *q, float *out, int frames) {
	if (model == 0) {
		const omnia::audio::EngineParams p{ q[0], q[1], q[2], q[3], q[4], q[5], q[6], q[7] };
		engine.render(p, out, frames);
		return;
	}
	omnia::audio::DieselParams p;
	p.rpm = q[0];
	p.fuel = q[1];
	p.running = q[2];
	p.turbine_rpm = q[3];
	p.axle_rpm = q[4];
	p.drive_torque = q[5];
	p.converter_slip = q[6];
	p.compressor = q[7];
	p.gear = static_cast<int>(std::lround(q[8]));
	p.pedal = q[9];
	if (model >= 3) {
		bus_diesel.render(p, out, frames);
	} else {
		diesel.render(p, out, frames);
	}
}

float mix_rate() {
	AudioServer *server = AudioServer::get_singleton();
	const float r = server ? server->get_mix_rate() : 0.0f;
	return r > 1000.0f ? r : 44100.0f;
}

} // namespace

void VehicleSoundStream::_bind_methods() {
	ClassDB::bind_method(D_METHOD("configure", "voice", "config"), &VehicleSoundStream::configure);
	ClassDB::bind_method(D_METHOD("get_voice"), &VehicleSoundStream::get_voice);
	ClassDB::bind_method(D_METHOD("set_engine", "rpm", "load", "running", "turbine_rpm", "axle_rpm", "drive_torque",
								 "converter_slip", "compressor"),
			&VehicleSoundStream::set_engine);
	ClassDB::bind_method(D_METHOD("set_road", "speed", "wet", "slip", "wind"), &VehicleSoundStream::set_road);
	ClassDB::bind_method(D_METHOD("set_engine_drive", "gear", "pedal"), &VehicleSoundStream::set_engine_drive);
	ClassDB::bind_method(D_METHOD("render_offline", "params", "block_frames", "mix_rate"),
			&VehicleSoundStream::render_offline);
	ClassDB::bind_static_method("VehicleSoundStream", D_METHOD("render_effect", "name", "seed", "mix_rate"),
			&VehicleSoundStream::render_effect);
	ClassDB::bind_static_method("VehicleSoundStream", D_METHOD("effect_names"), &VehicleSoundStream::effect_names);
}

VehicleSoundStream::VehicleSoundStream() : shared_(std::make_shared<VehicleSoundShared>()) {
	set_engine(600.0, 0.1, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0);
}

void VehicleSoundStream::configure(const String &p_voice, const Dictionary &p_config) {
	// A fresh shared state: playbacks already running keep the old one (no data race).
	auto s = std::make_shared<VehicleSoundShared>();
	s->voice = p_voice == "road" ? 1 : 0;
	omnia::audio::EngineConfig &e = s->engine;
	e.cylinders = static_cast<int>(std::clamp(num(p_config, "cylinders", 6.0f), 1.0f, 16.0f));
	e.idle_rpm = std::clamp(num(p_config, "idle_rpm", e.idle_rpm), 100.0f, 3000.0f);
	e.max_rpm = std::clamp(num(p_config, "max_rpm", e.max_rpm), 500.0f, 8000.0f);
	e.engine_gain = std::clamp(num(p_config, "engine_gain", 1.0f), 0.0f, 4.0f);
	e.turbo_gain = std::clamp(num(p_config, "turbo_gain", 1.0f), 0.0f, 4.0f);
	e.drivetrain_gain = std::clamp(num(p_config, "drivetrain_gain", 1.0f), 0.0f, 4.0f);
	e.seed = static_cast<uint32_t>(num(p_config, "seed", 1.0f));
	const String model = p_config.get("model", "procedural");
	s->engine_model = model == "diesel_original" ? 1 : (model == "diesel" ? 2
			: model == "bus_calm" ? 3 : model == "bus_character" ? 4 : 0);
	s->bus_diesel = s->engine_model == 4 ? omnia::audio::BusDieselConfig::character() : omnia::audio::BusDieselConfig::calm();
	s->bus_diesel.cylinders = e.cylinders;
	s->bus_diesel.idle_rpm = e.idle_rpm;
	s->bus_diesel.max_rpm = e.max_rpm;
	s->bus_diesel.gain = e.engine_gain;
	s->bus_diesel.turbo_volume = e.turbo_gain;
	s->bus_diesel.drivetrain_gain = e.drivetrain_gain;
	s->bus_diesel.seed = e.seed;
	omnia::audio::DieselConfig &d = s->diesel;
	d.adapted = s->engine_model == 2;
	d.cylinders = e.cylinders;
	d.idle_rpm = e.idle_rpm;
	d.max_rpm = e.max_rpm;
	if (d.adapted) { // the original tuning keeps its own levels; the adaptation honours [sound]
		d.gain = e.engine_gain;
		d.turbo_volume = e.turbo_gain;
		d.drivetrain_gain = e.drivetrain_gain;
	}
	d.seed = e.seed;
	omnia::audio::RoadConfig &r = s->road;
	r.tyre_gain = std::clamp(num(p_config, "tyre_gain", 1.0f), 0.0f, 4.0f);
	r.wind_gain = std::clamp(num(p_config, "wind_gain", 1.0f), 0.0f, 4.0f);
	r.seed = static_cast<uint32_t>(num(p_config, "seed", 7.0f));
	for (int i = 0; i < VehicleSoundShared::PARAMS; ++i) {
		s->params[i].store(shared_->params[i].load(std::memory_order_relaxed), std::memory_order_relaxed);
	}
	shared_ = s;
}

String VehicleSoundStream::get_voice() const {
	return shared_->voice == 1 ? "road" : "engine";
}

void VehicleSoundStream::set_engine(double p_rpm, double p_load, double p_running, double p_turbine_rpm,
		double p_axle_rpm, double p_drive_torque, double p_converter_slip, double p_compressor) {
	const double v[8] = { p_rpm, p_load, p_running, p_turbine_rpm, p_axle_rpm, p_drive_torque, p_converter_slip,
		p_compressor };
	for (int i = 0; i < 8; ++i) {
		shared_->params[i].store(std::isfinite(v[i]) ? static_cast<float>(v[i]) : 0.0f, std::memory_order_relaxed);
	}
}

void VehicleSoundStream::set_engine_drive(int64_t p_gear, double p_pedal) {
	shared_->params[8].store(static_cast<float>(std::clamp<int64_t>(p_gear, -16, 16)), std::memory_order_relaxed);
	shared_->params[9].store(std::isfinite(p_pedal) ? static_cast<float>(p_pedal) : 0.0f, std::memory_order_relaxed);
}

void VehicleSoundStream::set_road(double p_speed, double p_wet, double p_slip, double p_wind) {
	const double v[4] = { p_speed, p_wet, p_slip, p_wind };
	for (int i = 0; i < 4; ++i) {
		shared_->params[i].store(std::isfinite(v[i]) ? static_cast<float>(v[i]) : 0.0f, std::memory_order_relaxed);
	}
}

Ref<AudioStreamPlayback> VehicleSoundStream::_instantiate_playback() const {
	Ref<VehicleSoundPlayback> p;
	p.instantiate();
	p->setup(shared_, mix_rate());
	return p;
}

Ref<AudioStreamWAV> VehicleSoundStream::render_effect(const String &p_name, int64_t p_seed, int64_t p_mix_rate) {
	const float rate = static_cast<float>(std::clamp<int64_t>(p_mix_rate, 8000, 192000));
	const std::string name = p_name.utf8().get_data();
	const std::vector<float> s = omnia::audio::render_effect(name, rate, static_cast<uint32_t>(p_seed));
	if (s.empty()) {
		return Ref<AudioStreamWAV>();
	}
	bool loop = false;
	for (const auto &[n, l] : omnia::audio::effect_names()) {
		if (n == name) {
			loop = l;
		}
	}
	PackedByteArray data;
	data.resize(static_cast<int64_t>(s.size() * 2));
	uint8_t *w = data.ptrw();
	for (std::size_t i = 0; i < s.size(); ++i) {
		const int v = static_cast<int>(std::lround(std::clamp(s[i], -1.0f, 1.0f) * 32767.0f));
		w[2 * i] = static_cast<uint8_t>(v & 0xff);
		w[2 * i + 1] = static_cast<uint8_t>((v >> 8) & 0xff);
	}
	Ref<AudioStreamWAV> wav;
	wav.instantiate();
	wav->set_format(AudioStreamWAV::FORMAT_16_BITS);
	wav->set_mix_rate(static_cast<int32_t>(rate));
	wav->set_stereo(false);
	wav->set_data(data);
	if (loop) {
		wav->set_loop_mode(AudioStreamWAV::LOOP_FORWARD);
		wav->set_loop_begin(0);
		wav->set_loop_end(static_cast<int32_t>(s.size()));
	}
	return wav;
}

PackedStringArray VehicleSoundStream::effect_names() {
	PackedStringArray out;
	for (const auto &[n, l] : omnia::audio::effect_names()) {
		out.push_back(String(n.c_str()));
	}
	return out;
}

PackedFloat32Array VehicleSoundStream::render_offline(const PackedFloat32Array &p_params, int64_t p_block_frames,
		int64_t p_mix_rate) const {
	PackedFloat32Array out;
	const float rate = static_cast<float>(std::clamp<int64_t>(p_mix_rate, 8000, 192000));
	const int block = static_cast<int>(std::clamp<int64_t>(p_block_frames, 1, 1 << 20));
	const int stride = shared_->voice == 1 ? 4 : VehicleSoundShared::ENGINE_PARAMS;
	const int64_t blocks = p_params.size() / stride;
	if (blocks <= 0 || blocks * block > (int64_t(1) << 28)) {
		return out;
	}
	out.resize(blocks * block);
	float *w = out.ptrw();
	const float *in = p_params.ptr();
	if (shared_->voice == 1) {
		omnia::audio::RoadVoice v;
		v.configure(shared_->road, rate);
		for (int64_t b = 0; b < blocks; ++b) {
			const float *q = in + b * stride;
			const omnia::audio::RoadParams p{ q[0], q[1], q[2], q[3] };
			v.render(p, w + b * block, block);
		}
	} else {
		auto engine = std::make_unique<omnia::audio::EngineVoice>();
		auto diesel = std::make_unique<omnia::audio::DieselVoice>();
		engine->configure(shared_->engine, rate);
		diesel->configure(shared_->diesel, rate);
		auto bus_diesel = std::make_unique<omnia::audio::BusDieselVoice>();
		bus_diesel->configure(shared_->bus_diesel, rate);
		for (int64_t b = 0; b < blocks; ++b) {
			render_engine(shared_->engine_model, *engine, *diesel, *bus_diesel, in + b * stride, w + b * block, block);
		}
	}
	return out;
}

void VehicleSoundPlayback::setup(const std::shared_ptr<VehicleSoundShared> &p_shared, float p_rate) {
	shared_ = p_shared;
	if (shared_->voice == 1) {
		road_.configure(shared_->road, p_rate);
	} else {
		engine_.configure(shared_->engine, p_rate);
		diesel_.configure(shared_->diesel, p_rate);
		bus_diesel_.configure(shared_->bus_diesel, p_rate);
	}
}

int32_t VehicleSoundPlayback::_mix(AudioFrame *p_buffer, float p_rate_scale, int32_t p_frames) {
	if (!active_ || !shared_) {
		for (int32_t i = 0; i < p_frames; ++i) {
			p_buffer[i].left = 0.0f;
			p_buffer[i].right = 0.0f;
		}
		return p_frames;
	}
	const auto &q = shared_->params;
	auto get = [&](int i) { return q[i].load(std::memory_order_relaxed); };
	int32_t done = 0;
	while (done < p_frames) {
		const int n = std::min<int32_t>(CHUNK, p_frames - done);
		if (shared_->voice == 1) {
			const omnia::audio::RoadParams p{ get(0), get(1), get(2), get(3) };
			road_.render(p, buf_, n);
		} else {
			float q[VehicleSoundShared::ENGINE_PARAMS];
			for (int k = 0; k < VehicleSoundShared::ENGINE_PARAMS; ++k) {
				q[k] = get(k);
			}
			render_engine(shared_->engine_model, engine_, diesel_, bus_diesel_, q, buf_, n);
		}
		for (int i = 0; i < n; ++i) {
			p_buffer[done + i].left = buf_[i];
			p_buffer[done + i].right = buf_[i];
		}
		done += n;
	}
	return p_frames;
}

} // namespace godot
