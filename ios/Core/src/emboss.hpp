// Text and drawings on objects.
#pragma once

#include "drawing.hpp"
#include "project.hpp"

#include <libslic3r/Polygon.hpp>

namespace core {

// Whether the app has asked to stop.
struct Canceled
{
    const sc_cancel *cancel = nullptr;
    bool             operator()() const;
    void             check() const; // stops the work
};

// Fails for outlines that the engine could not clean up in a reasonable time or memory.
void check_effort(const Slic3r::Polygons &outlines, const char *message);

// What a part was made of, for sc_project_objects_json().
nlohmann::json emboss_kind(const Slic3r::ModelVolume &part);

// What the project keeps of a drawing.
std::unique_ptr<sc_drawing> open_drawing(const Slic3r::ModelVolume &part);

// Leaves out what cannot be right in a file, and names of folders. What is left can be used and saved.
void clean_emboss(Slic3r::Model &loaded);

// Gives every drawing a name of its own in the file that is about to be written.
void name_drawings(Slic3r::Model &model);

} // namespace core
