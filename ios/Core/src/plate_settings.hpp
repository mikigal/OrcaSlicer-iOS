// What a plate has for itself: a name, and settings that replace those of the process and the selected type of plate. Like the
// window "Plate Settings" of the desktop app.
#pragma once

#include "common.hpp"
#include "layer_actions.hpp"

#include <libslic3r/PrintConfig.hpp>

#include <map>
#include <memory>
#include <string>
#include <vector>

struct RemovedFilament;
struct sc_engine;
struct sc_project;

namespace core {

struct Calibration;

struct Plate
{
    std::string                name;
    Slic3r::DynamicPrintConfig config; // its settings as the engine has them, and the place of its prime tower if a file gave it one
    std::shared_ptr<const Calibration> calibration; // for a project that was made as one
    LayerActions                       layer_actions;
};

// Without those that do not count now, because the selected printer does not have this type of plate.
Slic3r::DynamicPrintConfig used_settings(const sc_project &project);

// The values of the process on this plate, and for a calibration.
Slic3r::DynamicPrintConfig process_config(const sc_project &project);

// The settings a slice of this plate runs with.
Slic3r::DynamicPrintConfig slicing_config(const sc_project &project);

// For the functions of the contract that take the ID of an object and a part, where 0 and 0 stand for the plate.
bool           is_plate(uint64_t object_id, uint64_t part_id);
nlohmann::json plate_settings_json(const sc_project &project);
nlohmann::json plate_rules_json(const sc_project &project);
void           set_plate_setting(sc_project &project, const std::string &key, const nlohmann::json &value);
void           reset_plate_setting(sc_project &project, const char *key); // all when it is NULL

// The orders of filaments name all of them by number, and what happens at a layer can name one. Call the first one before a filament slot is removed, and the second one
// after their number changed.
void forget_filament(Plate &plate, const RemovedFilament &filament);
void fit_filaments(Plate &plate, size_t count);

// In all projects. Call when the prime tower gets another place for all of them.
void forget_tower_places(sc_engine &engine);

// What a 3MF project says about a plate, by the names it has there.
using FilePlateData = std::map<std::string, std::string>;
std::vector<std::string> settings_in_file(const FilePlateData &data);
// Replaces the name and the settings of the plate. Returns warnings about what could not be taken over.
nlohmann::json take_over(sc_project &project, const std::string &name, const FilePlateData &data);

} // namespace core
