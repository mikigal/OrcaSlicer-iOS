#pragma once

#include "common.hpp"

#include <libslic3r/Model.hpp>

struct sc_project
{
    explicit sc_project(sc_engine &engine) : engine(engine) {}

    sc_engine      &engine;
    Slic3r::Model   model;
};
