// What a slice prints, and where. For tests that change only a place of an object.
#pragma once

#include "support.hpp"

#include <catch2/catch_test_macros.hpp>

#include <algorithm>
#include <cmath>
#include <set>
#include <vector>

// A piece of a line, of at most 1 mm.
struct Line
{
    double x, y, z; // the middle, and the top of its layer
    double length, width, height;
    int    role, filament;

    double volume() const { return length * width * height; } // nearly
};

using Roles = std::set<int>;
static const Roles WALLS   = {SC_ROLE_INNER_WALL, SC_ROLE_OUTER_WALL, SC_ROLE_OVERHANG_WALL};
static const Roles INFILL  = {SC_ROLE_SPARSE_INFILL};
static const Roles SUPPORT = {SC_ROLE_SUPPORT, SC_ROLE_SUPPORT_INTERFACE, SC_ROLE_SUPPORT_TRANSITION};
// Of the object itself.
static const Roles OBJECT = {SC_ROLE_INNER_WALL, SC_ROLE_OUTER_WALL, SC_ROLE_OVERHANG_WALL, SC_ROLE_SPARSE_INFILL, SC_ROLE_SOLID_INFILL, SC_ROLE_TOP_SURFACE,
                             SC_ROLE_BOTTOM_SURFACE, SC_ROLE_BRIDGE, SC_ROLE_INTERNAL_BRIDGE, SC_ROLE_GAP_INFILL};

struct Printed
{
    std::vector<Line>  lines;
    std::vector<float> layers; // the top of each

    // In mm3, of the lines whose middle is in this box.
    double volume(const Roles &roles, const Box &box = {{-1e9, -1e9, -1e9}, {1e9, 1e9, 1e9}}, int filament = -1) const
    {
        double sum = 0;
        for (const Line &line : lines)
            if (roles.count(line.role) && (filament < 0 || filament == line.filament) && line.x > box.min[0] && line.x < box.max[0] &&
                line.y > box.min[1] && line.y < box.max[1] && line.z > box.min[2] && line.z < box.max[2])
                sum += line.volume();
        return sum;
    }
    // The heights of the layers whose top is above `from` and not above `to`, in micrometres.
    std::set<int> heights(double from, double to) const
    {
        std::set<int> found;
        for (size_t i = 0; i < layers.size(); ++i)
            if (layers[i] > from + 1e-3 && layers[i] < to + 1e-3)
                found.insert(int(std::lround(1000 * (layers[i] - (i == 0 ? 0.f : layers[i - 1])))));
        return found;
    }
};

inline Printed print(Project &project)
{
    Slice           slice(project);
    const sc_status status = slice.started == SC_OK ? slice.wait() : slice.started;
    INFO(project.engine.error.message());
    REQUIRE(status == SC_OK);
    const sc_preview preview = slice.preview();
    Printed          printed;
    for (size_t i = 0; i < preview.layer_count; ++i)
        printed.layers.push_back(preview.layers[i].z);
    for (size_t i = 1; i < preview.move_count; ++i) {
        const sc_preview_move &from = preview.moves[i - 1], &to = preview.moves[i];
        if (to.move != SC_MOVE_EXTRUDE)
            continue;
        const double length = std::hypot(to.x - from.x, to.y - from.y);
        const int    pieces = std::max(1, int(std::ceil(length)));
        for (int piece = 0; piece < pieces; ++piece) {
            const double part = (piece + 0.5) / pieces;
            printed.lines.push_back({from.x + part * (to.x - from.x), from.y + part * (to.y - from.y), to.z, length / pieces, to.width, to.height, to.role, to.filament});
        }
    }
    return printed;
}
