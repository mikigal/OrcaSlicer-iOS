// How hard it is to clean up outlines. The engine's unions take as long as they need, which for a small file made for that is hours and
// all the memory. This looks at the lines before, in the order in which a union goes through them: from the lowest to the highest.
#include "emboss.hpp"

#include <algorithm>
#include <cmath>
#include <vector>

using namespace Slic3r;
using core::Error;

// On a Mac a union takes 60 ms for a million of work and 17 ms for a thousand crossings, and up to ten unions are made. The shapes that
// lie in each other are taken apart by a recursion, which MAX_BESIDE keeps within the stack of a thread.
static constexpr size_t MAX_LINES = 1'000'000, MAX_BESIDE = 4'000, MAX_CROSSINGS = 50'000;
static constexpr double MAX_WORK = 40'000'000.;

struct Side
{
    Vec2d  from, to; // upwards
    double left, right;
};

static double turn(const Vec2d &a, const Vec2d &b, const Vec2d &c)
{
    return (b.x() - a.x()) * (c.y() - a.y()) - (b.y() - a.y()) * (c.x() - a.x());
}

static bool do_cross(const Side &a, const Side &b)
{
    return a.left < b.right && b.left < a.right && turn(a.from, a.to, b.from) * turn(a.from, a.to, b.to) < 0. &&
           turn(b.from, b.to, a.from) * turn(b.from, b.to, a.to) < 0.;
}

void core::check_effort(const Polygons &outlines, const char *message)
{
    std::vector<Side> sides;
    for (const Polygon &outline : outlines)
        for (size_t i = 0; i < outline.size(); ++i) {
            Vec2d from = outline[i].cast<double>(), to = outline[i + 1 == outline.size() ? 0 : i + 1].cast<double>();
            if (from.y() > to.y())
                std::swap(from, to);
            if (from.y() != to.y())
                sides.push_back({from, to, std::min(from.x(), to.x()), std::max(from.x(), to.x())});
            if (sides.size() > MAX_LINES)
                throw Error(SC_UNSUPPORTED, message);
        }
    std::vector<double> starts, ends, heights;
    for (const Side &side : sides) {
        starts.push_back(side.from.y());
        ends.push_back(side.to.y());
    }
    std::sort(starts.begin(), starts.end());
    std::sort(ends.begin(), ends.end());
    std::merge(starts.begin(), starts.end(), ends.begin(), ends.end(), std::back_inserter(heights));
    heights.erase(std::unique(heights.begin(), heights.end()), heights.end());

    // A union looks at all lines at the height where one begins or ends.
    double work = 0., pairs = 0.;
    size_t ended = 0;
    for (size_t started = 0; started < starts.size(); ++started) {
        while (ends[ended] <= starts[started])
            ++ended;
        pairs += double(started - ended);
        if (started - ended > MAX_BESIDE)
            throw Error(SC_UNSUPPORTED, message);
    }
    for (const Side &side : sides)
        work += double(std::lower_bound(heights.begin(), heights.end(), side.to.y()) - std::lower_bound(heights.begin(), heights.end(), side.from.y()));
    if (work + pairs > MAX_WORK)
        throw Error(SC_UNSUPPORTED, message);
    if (pairs <= double(MAX_CROSSINGS))
        return;

    std::sort(sides.begin(), sides.end(), [](const Side &a, const Side &b) { return a.from.y() < b.from.y(); });
    std::vector<const Side *> beside;
    size_t                    crossings = 0;
    for (const Side &side : sides) {
        beside.erase(std::remove_if(beside.begin(), beside.end(), [&](const Side *other) { return other->to.y() <= side.from.y(); }), beside.end());
        for (const Side *other : beside)
            crossings += do_cross(side, *other);
        if (crossings > MAX_CROSSINGS)
            throw Error(SC_UNSUPPORTED, message);
        beside.push_back(&side);
    }
}
