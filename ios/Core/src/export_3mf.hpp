// What both kinds of 3MF files have in common: projects, and sliced plates for printers.
#pragma once

#include <libslic3r/PrintConfig.hpp>

#include <string>

struct sc_engine;

namespace core {

constexpr int PICTURE_SIZE_3MF = 512; // the desktop app's THUMBNAIL_SIZE_3MF

// The settings of everything that is selected, without addresses and passwords of printers.
Slic3r::DynamicPrintConfig file_config(sc_engine &engine);

// The printer's name for programs of Bambu Lab, for example "BL-P001".
std::string printer_model_id(sc_engine &engine);

} // namespace core
