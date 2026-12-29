#include "vehicle_sound.h"

#include <algorithm>
#include <cmath>
#include <vector>

#include <godot_cpp/classes/audio_server.hpp>
#include <godot_cpp/classes/audio_stream_ogg_vorbis.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>

#include "audio/sample_file.h"

namespace godot {

namespace {

constexpr int OGG_DELAY = 2; // frames, see decode_ogg()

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

float finite(double v) {
	return std::isfinite(v) ? static_cast<float>(v) : 0.0f;
}

// Voice inputs from floats in the order of VehicleSoundShared::params. Not finite = 0: a NaN would
// end up as an index into the wavetable.
omnia::audio::EngineParams engine_params(const float *q) {
	return { finite(q[0]), finite(q[1]), finite(q[2]), finite(q[3]), finite(q[4]), finite(q[5]), finite(q[6]),
		finite(q[7]), static_cast<int>(std::lround(finite(q[8]))), finite(q[9]) };
}

omnia::audio::RoadParams road_params(const float *q) {
	return { finite(q[0]), finite(q[1]), finite(q[2]), finite(q[3]) };
}

// The recorded engine follows the accelerator like the synthesized one; in neutral it revs without load.
void render_loops(omnia::audio::LoopVoice &voice, const float *q, float *out, int frames) {
	const omnia::audio::EngineParams p = engine_params(q);
	voice.render(p.rpm, omnia::audio::clamp01(p.pedal) * (p.gear != 0 ? 1.0f : 0.25f), p.running, out, frames);
}

std::shared_ptr<const omnia::audio::LoopSet> loop_set(const Array &p_loops) {
	std::vector<omnia::audio::EngineLoop> loops;
	for (int64_t i = 0; i < p_loops.size(); ++i) {
		const Dictionary d = p_loops[i];
		const PackedFloat32Array samples = d.get("samples", PackedFloat32Array());
		omnia::audio::EngineLoop l;
		l.samples.assign(samples.ptr(), samples.ptr() + samples.size());
		l.rate = std::clamp(num(d, "rate", 48000.0f), 8000.0f, 192000.0f);
		l.rpm = std::clamp(num(d, "rpm", 600.0f), 100.0f, 8000.0f);
		l.load = num(d, "load", -1.0f);
		l.volume = std::clamp(num(d, "volume", 1.0f), 0.0f, 16.0f);
		loops.push_back(std::move(l));
	}
	return std::make_shared<const omnia::audio::LoopSet>(loops);
}

Ref<AudioStreamWAV> wav_stream(const float *s, std::size_t n, int rate, bool loop) {
	PackedByteArray data;
	data.resize(static_cast<int64_t>(n * 2));
	uint8_t *w = data.ptrw();
	for (std::size_t i = 0; i < n; ++i) {
		const int v = static_cast<int>(std::lround(std::clamp(s[i], -1.0f, 1.0f) * 32767.0f));
		w[2 * i] = static_cast<uint8_t>(v & 0xff);
		w[2 * i + 1] = static_cast<uint8_t>((v >> 8) & 0xff);
	}
	Ref<AudioStreamWAV> wav;
	wav.instantiate();
	wav->set_format(AudioStreamWAV::FORMAT_16_BITS);
	wav->set_mix_rate(rate);
	wav->set_stereo(false);
	wav->set_data(data);
	if (loop) {
		wav->set_loop_mode(AudioStreamWAV::LOOP_FORWARD);
		wav->set_loop_begin(0);
		wav->set_loop_end(static_cast<int32_t>(n));
	}
	return wav;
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
	ClassDB::bind_method(D_METHOD("set_engine", "rpm", "fuel", "running", "turbine_rpm", "axle_rpm", "drive_torque",
								 "converter_slip", "compressor", "gear", "pedal"),
			&VehicleSoundStream::set_engine);
	ClassDB::bind_method(D_METHOD("set_road", "speed", "wet", "slip", "wind"), &VehicleSoundStream::set_road);
	ClassDB::bind_method(D_METHOD("render_offline", "params", "block_frames", "mix_rate"),
			&VehicleSoundStream::render_offline);
	ClassDB::bind_static_method("VehicleSoundStream", D_METHOD("render_effect", "name", "seed", "mix_rate"),
			&VehicleSoundStream::render_effect);
	ClassDB::bind_static_method("VehicleSoundStream", D_METHOD("effect_names"), &VehicleSoundStream::effect_names);
	ClassDB::bind_static_method("VehicleSoundStream", D_METHOD("is_loop_effect", "name"), &VehicleSoundStream::is_loop_effect);
	ClassDB::bind_static_method("VehicleSoundStream", D_METHOD("decode_sound", "data", "loop"),
			&VehicleSoundStream::decode_sound);
	ClassDB::bind_static_method("VehicleSoundStream", D_METHOD("to_wav", "samples", "mix_rate", "loop"),
			&VehicleSoundStream::to_wav);
}

VehicleSoundStream::VehicleSoundStream() : shared_(std::make_shared<VehicleSoundShared>()) {
	set_engine(600.0, 0.1, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0, 0.0);
}

void VehicleSoundStream::configure(const String &p_voice, const Dictionary &p_config) {
	// A fresh shared state: playbacks already running keep the old one (no data race).
	auto s = std::make_shared<VehicleSoundShared>();
	s->voice = p_voice == "road" ? VehicleSoundShared::ROAD : (p_voice == "loops" ? VehicleSoundShared::LOOPS : VehicleSoundShared::ENGINE);
	if (s->voice == VehicleSoundShared::LOOPS) {
		s->loops = loop_set(p_config.get("loops", Array()));
	}
	omnia::audio::EngineConfig &e = s->engine;
	e.cylinders = static_cast<int>(std::clamp(num(p_config, "cylinders", 6.0f), 1.0f, 16.0f));
	e.idle_rpm = std::clamp(num(p_config, "idle_rpm", e.idle_rpm), 100.0f, 3000.0f);
	e.max_rpm = std::clamp(num(p_config, "max_rpm", e.max_rpm), 500.0f, 8000.0f);
	e.engine_gain = std::clamp(num(p_config, "engine_gain", 1.0f), 0.0f, 4.0f);
	const float turbo = std::clamp(num(p_config, "turbo_gain", 1.0f), 0.0f, 4.0f);
	e.turbo_gain = turbo * turbo; // like the whine: the default is close to inaudible, 3 = +19 dB
	e.drivetrain_gain = std::clamp(num(p_config, "drivetrain_gain", 1.0f), 0.0f, 4.0f);
	e.compressor_gain = std::clamp(num(p_config, "compressor_gain", 1.0f), 0.0f, 4.0f);
	e.seed = static_cast<uint32_t>(num(p_config, "seed", 1.0f));
	omnia::audio::EngineTraits t;
	const auto trait = [&](const char *key, float &value, float max) {
		value = std::clamp(num(p_config, key, value), 0.0f, max);
	};
	trait("hum", t.hum, 3.0f);
	trait("growl", t.growl, 3.0f);
	trait("clatter", t.clatter, 3.0f);
	trait("roughness", t.roughness, 3.0f);
	trait("muffling", t.muffling, 3.0f);
	trait("fan", t.fan, 3.0f);
	trait("whine", t.whine, 4.0f);
	e.character = e.character.shaped(t);
	if (static_cast<bool>(p_config.get("recorded", false))) {
		e.character = e.character.without_engine();
	}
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
	return shared_->voice == VehicleSoundShared::ROAD ? "road" : (shared_->voice == VehicleSoundShared::LOOPS ? "loops" : "engine");
}

void VehicleSoundStream::set_engine(double p_rpm, double p_fuel, double p_running, double p_turbine_rpm,
		double p_axle_rpm, double p_drive_torque, double p_converter_slip, double p_compressor, int64_t p_gear,
		double p_pedal) {
	const double v[VehicleSoundShared::ENGINE_PARAMS] = { p_rpm, p_fuel, p_running, p_turbine_rpm, p_axle_rpm,
		p_drive_torque, p_converter_slip, p_compressor, static_cast<double>(std::clamp<int64_t>(p_gear, -1, 32)), p_pedal };
	for (int i = 0; i < VehicleSoundShared::ENGINE_PARAMS; ++i) {
		shared_->params[i].store(finite(v[i]), std::memory_order_relaxed);
	}
}

void VehicleSoundStream::set_road(double p_speed, double p_wet, double p_slip, double p_wind) {
	const double v[4] = { p_speed, p_wet, p_slip, p_wind };
	for (int i = 0; i < 4; ++i) {
		shared_->params[i].store(finite(v[i]), std::memory_order_relaxed);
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
	return wav_stream(s.data(), s.size(), static_cast<int>(rate), is_loop_effect(p_name));
}

bool VehicleSoundStream::is_loop_effect(const String &p_name) {
	const std::string name = p_name.utf8().get_data();
	for (const auto &[n, loop] : omnia::audio::effect_names()) {
		if (n == name) {
			return loop;
		}
	}
	return false;
}

Ref<AudioStreamWAV> VehicleSoundStream::to_wav(const PackedFloat32Array &p_samples, int64_t p_mix_rate, bool p_loop) {
	return wav_stream(p_samples.ptr(), static_cast<std::size_t>(p_samples.size()),
			static_cast<int>(std::clamp<int64_t>(p_mix_rate, 8000, 192000)), p_loop);
}

namespace {

// Godot's Vorbis decoder at the file's own rate: the playback resamples to the mix rate, so it is
// asked for exactly one input frame per output frame.
bool decode_ogg(const PackedByteArray &p_data, bool p_loop, const omnia::audio::SoundInfo &info, std::vector<float> &out,
		std::string &error) {
	Ref<AudioStreamOggVorbis> stream = AudioStreamOggVorbis::load_from_buffer(p_data);
	Ref<AudioStreamPlayback> playback;
	if (stream.is_valid()) {
		playback = stream->instantiate_playback();
	}
	if (playback.is_null()) {
		error = "Ogg: cannot be decoded";
		return false;
	}
	AudioServer *server = AudioServer::get_singleton();
	const double unity = static_cast<double>(server->get_mix_rate()) * server->get_playback_speed_scale() / info.rate;
	playback->start(0.0);
	// The resampler's history delays the sound by OGG_DELAY frames. It counts in 1/65536 frames and
	// rounds down: ask for a hair more than one.
	const int64_t want = static_cast<int64_t>(info.frames);
	out.reserve(static_cast<std::size_t>(want));
	while (static_cast<int64_t>(out.size()) < want) {
		const PackedVector2Array part = playback->mix_audio(static_cast<float>(unity * (1.0 + 4.0e-6)),
				static_cast<int32_t>(std::min<int64_t>(want - static_cast<int64_t>(out.size()), 4096)));
		if (part.is_empty()) {
			break;
		}
		for (int64_t i = 0; i < part.size(); ++i) {
			const Vector2 v = part[i];
			const float x = 0.5f * (v.x + v.y);
			out.push_back(std::isfinite(x) ? x : 0.0f);
		}
	}
	playback->stop();
	if (static_cast<int64_t>(out.size()) < want || want <= OGG_DELAY) {
		error = "Ogg: cannot be decoded";
		return false;
	}
	out.erase(out.begin(), out.begin() + OGG_DELAY);
	// The decoder stops at the end of the file, so the delay swallowed the last frames: bridge them.
	// (Letting the stream loop would bring them, but a broken file could then keep the decoder busy.)
	const float last = out.back(), next = p_loop ? out.front() : 0.0f;
	for (int i = 1; i <= OGG_DELAY; ++i) {
		out.push_back(last + (next - last) * static_cast<float>(i) / static_cast<float>(OGG_DELAY + 1));
	}
	return true;
}

} // namespace

Dictionary VehicleSoundStream::decode_sound(const PackedByteArray &p_data, bool p_loop) {
	Dictionary d;
	omnia::audio::SoundInfo info;
	std::string error;
	std::vector<float> s;
	const std::size_t size = static_cast<std::size_t>(p_data.size());
	const bool ok = omnia::audio::probe_sound(p_data.ptr(), size, p_loop, info, error) &&
			(info.format == omnia::audio::SoundInfo::Format::WAV ? omnia::audio::decode_wav(p_data.ptr(), size, s, error)
																  : decode_ogg(p_data, p_loop, info, s, error));
	if (!ok) {
		d["error"] = String::utf8(error.c_str());
		return d;
	}
	const float seam = p_loop ? omnia::audio::loop_seam(s) : 0.0f;
	if (seam > omnia::audio::MAX_LOOP_SEAM) {
		omnia::audio::crossfade_loop(s, static_cast<std::size_t>(info.rate / 20));
	}
	PackedFloat32Array samples;
	samples.resize(static_cast<int64_t>(s.size()));
	std::copy(s.begin(), s.end(), samples.ptrw());
	d["samples"] = samples;
	d["rate"] = info.rate;
	d["seam"] = seam;
	return d;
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
	const int stride = shared_->voice == VehicleSoundShared::ROAD ? 4 : VehicleSoundShared::ENGINE_PARAMS;
	const int64_t blocks = p_params.size() / stride;
	if (blocks <= 0 || blocks * block > (int64_t(1) << 28)) {
		return out;
	}
	out.resize(blocks * block);
	float *w = out.ptrw();
	const float *in = p_params.ptr();
	if (shared_->voice == VehicleSoundShared::LOOPS) {
		omnia::audio::LoopVoice v;
		v.configure(shared_->loops, rate);
		for (int64_t b = 0; b < blocks; ++b) {
			render_loops(v, in + b * stride, w + b * block, block);
		}
	} else if (shared_->voice == VehicleSoundShared::ROAD) {
		omnia::audio::RoadVoice v;
		v.configure(shared_->road, rate);
		for (int64_t b = 0; b < blocks; ++b) {
			const float *q = in + b * stride;
			const omnia::audio::RoadParams p = road_params(q);
			v.render(p, w + b * block, block);
		}
	} else {
		auto v = std::make_unique<omnia::audio::EngineVoice>(); // ~17 KB of wavetables
		v->configure(shared_->engine, rate);
		for (int64_t b = 0; b < blocks; ++b) {
			v->render(engine_params(in + b * stride), w + b * block, block);
		}
	}
	return out;
}

void VehicleSoundPlayback::setup(const std::shared_ptr<VehicleSoundShared> &p_shared, float p_rate) {
	shared_ = p_shared;
	if (shared_->voice == VehicleSoundShared::LOOPS) {
		loops_.configure(shared_->loops, p_rate);
	} else if (shared_->voice == VehicleSoundShared::ROAD) {
		road_.configure(shared_->road, p_rate);
	} else {
		engine_.configure(shared_->engine, p_rate);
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
		if (shared_->voice == VehicleSoundShared::ROAD) {
			const omnia::audio::RoadParams p{ get(0), get(1), get(2), get(3) };
			road_.render(p, buf_, n);
		} else {
			float q[VehicleSoundShared::ENGINE_PARAMS];
			for (int k = 0; k < VehicleSoundShared::ENGINE_PARAMS; ++k) {
				q[k] = get(k);
			}
			if (shared_->voice == VehicleSoundShared::LOOPS) {
				render_loops(loops_, q, buf_, n);
			} else {
				engine_.render(engine_params(q), buf_, n);
			}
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
