#include "register_types.h"

#include <gdextension_interface.h>
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/godot.hpp>

#include "bus_package_resource.h"
#include "bus_vehicle.h"
#include "omnia_core.h"
#include "vehicle_script_host.h"
#include "structure_builder.h"
#include "rail_builder.h"
#include "terrain_builder.h"
#include "water_builder.h"
#include "ground_builder.h"
#include "vehicle_sound.h"

using namespace godot;

void initialize_omniabus_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
	GDREGISTER_CLASS(OmniaCore);
	GDREGISTER_CLASS(BusVehicle);
	GDREGISTER_CLASS(BusPackage);
	GDREGISTER_CLASS(VehicleScriptHost);
	GDREGISTER_CLASS(TerrainBuilder);
	GDREGISTER_CLASS(WaterBuilder);
	GDREGISTER_CLASS(StructureBuilder);
	GDREGISTER_CLASS(RailBuilder);
	GDREGISTER_CLASS(GroundBuilder);
	GDREGISTER_CLASS(VehicleSoundStream);
	GDREGISTER_INTERNAL_CLASS(VehicleSoundPlayback);
}

void uninitialize_omniabus_module(ModuleInitializationLevel p_level) {
	if (p_level != MODULE_INITIALIZATION_LEVEL_SCENE) {
		return;
	}
}

extern "C" {
GDExtensionBool GDE_EXPORT omniabus_library_init(GDExtensionInterfaceGetProcAddress p_get_proc_address,
		GDExtensionClassLibraryPtr p_library, GDExtensionInitialization *r_initialization) {
	GDExtensionBinding::InitObject init_obj(p_get_proc_address, p_library, r_initialization);

	init_obj.register_initializer(initialize_omniabus_module);
	init_obj.register_terminator(uninitialize_omniabus_module);
	init_obj.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);

	return init_obj.init();
}
}
