// SVG drawings as flat shapes.
#pragma once

#include <libslic3r/EmbossShape.hpp>

#include <nlohmann/json.hpp>

#include <memory>
#include <string>

struct sc_drawing
{
    // `name` is that of the file. Fails with a contract error.
    sc_drawing(std::string data, const std::string &name);

    // `scale` is how much larger than in the file it will be, so that curves stay smooth.
    const Slic3r::EmbossShape &shape(double scale) const;

    std::shared_ptr<std::string> data; // as in the file
    std::shared_ptr<NSVGimage>   image;
    std::string                  name;
    Slic3r::Vec2d                size = {0, 0}; // in mm
    nlohmann::json               warnings = nlohmann::json::array();

private:
    mutable Slic3r::EmbossShape last; // while it is dragged, only the place changes
    mutable double              last_scale = 0.;
};
