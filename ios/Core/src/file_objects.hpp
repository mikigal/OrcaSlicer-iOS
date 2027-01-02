// Reading objects with everything a 3MF project says about them, and its plates.
#pragma once

#include "project.hpp"

#include <libslic3r/Config.hpp>

#include <optional>
#include <string>
#include <vector>

namespace core {

// A file inside a 3MF. Nothing when it is not there, and for other types of files.
std::optional<std::string> read_3mf_entry(const std::string &path, const char *name);

// The shape of the plate of the printer a 3MF project was saved with. Nothing when it has no settings to take over.
std::optional<Slic3r::Pointfs> file_plate_shape(const sc_engine &engine, const std::string &path);

// The place of the prime tower on a plate of a 3MF project. Nothing when it has none, and for a plate unlike that of the selected
// printer.
std::optional<Slic3r::Vec2d> file_tower_place(const sc_engine &engine, const std::string &path, int32_t plate);

// Reads the objects of a file, as they are in it. `plate` is a number from sc_file_plates_json(), or 0 for everything.
// `replaced` gets the values this engine does not know.
Slic3r::Model read_model(const std::string &path, int32_t plate, Slic3r::ConfigSubstitutionContext &replaced);

// What the file says about each of its objects. Nothing but shapes is left in `loaded`, and with a `plate` only the copies of
// objects that stand on it. Empty for a file that is no 3MF.
std::vector<FileObject> split_off_settings(sc_engine &engine, const std::string &path, int32_t plate, Slic3r::Model &loaded,
                                           const Slic3r::ConfigSubstitutionContext &replaced);

// How far to the right and to the back the desktop app puts a plate from the first one. `number` starts at 1.
Slic3r::Vec2d plate_offset(const Slic3r::Pointfs &shape, size_t count, int number);

// The parts of sc_file_content that the file of an object has.
nlohmann::json describe_file(const sc_project &project, const Slic3r::ModelObject &object);

} // namespace core
