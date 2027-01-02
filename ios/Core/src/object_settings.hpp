// Settings and filaments of single objects and parts, which replace those of the process.
#pragma once

#include "engine.hpp"
#include "project.hpp"

#include <set>
#include <string>

namespace core {

enum class Scope { Object, Part, Layers };

// The settings of the process that an object, a part or a range of layers can have for itself. The same as TabPrintObject,
// TabPrintPart and TabPrintLayer have in the desktop app.
const std::set<std::string> &own_settings(Scope scope);

// The keys of sc_project_objects_json() for the filament, the settings, the parts and the painting of an object.
nlohmann::json describe_settings(const Slic3r::ModelObject &object);

// The highest number of a filament that the object, its parts, settings or painting name.
int last_filament(const Slic3r::ModelObject &object);

// Replaces the numbers of filaments above `count`. An object then has the first filament, and a part that of its object.
void fit_filaments(Slic3r::ModelObject &object, size_t count);

// Call before a filament slot is removed. In all projects and in the process, the later filaments get their new numbers, and
// the filament itself is replaced.
void forget_filament(sc_engine &engine, const RemovedFilament &filament);
// Only in this object.
void forget_filament(Slic3r::ModelObject &object, const RemovedFilament &filament);

} // namespace core
