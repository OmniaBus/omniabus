#include "omnia_core.h"

#include <godot_cpp/core/class_db.hpp>

using namespace godot;

void OmniaCore::_bind_methods() {
	ClassDB::bind_method(D_METHOD("get_version"), &OmniaCore::get_version);
}

String OmniaCore::get_version() const {
	return "0.0.1-dev";
}
