#pragma once

#include <godot_cpp/classes/ref_counted.hpp>

namespace godot {

// Entry point of the C++ core. For now it only proves that the GDExtension
// builds and loads; simulation systems will be registered alongside it.
class OmniaCore : public RefCounted {
	GDCLASS(OmniaCore, RefCounted)

protected:
	static void _bind_methods();

public:
	String get_version() const;
};

} // namespace godot
