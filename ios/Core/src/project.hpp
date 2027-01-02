#pragma once

#include "common.hpp"

#include <libslic3r/Model.hpp>

struct sc_project
{
    explicit sc_project(sc_engine &engine) : engine(engine) {}

    sc_engine      &engine;
    Slic3r::Model   model;
};

namespace core {

Slic3r::ModelObject &find_object(sc_project &project, uint64_t id);

// Turns an object on the plate around its own centre and puts it down on the plate.
void turn_object(Slic3r::ModelObject &object, const Slic3r::Matrix3d &rotation);

} // namespace core
