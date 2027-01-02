// Reading SVG files like GLGizmoSVG.cpp of the desktop app. The engine uses nanosvg, which reads anything and says nothing about what it
// does not understand. So the file is looked at before, and the numbers that come out of it after.
#include "drawing.hpp"
#include "emboss.hpp"
#include "text.hpp"

#include <libslic3r/Emboss.hpp>
#include <libslic3r/NSVGUtils.hpp>

#include <boost/filesystem/fstream.hpp>
#include <boost/filesystem/operations.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <set>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

static constexpr size_t MAX_BYTES = 16 << 20, MAX_ELEMENTS = 200'000, MAX_LOOKUPS = 4'000'000, MAX_POINTS = 200'000;
static constexpr double MAX_COORDINATE = 100'000.; // mm

[[noreturn]] static void damaged()
{
    throw Error(SC_FILE_ERROR, "This drawing is damaged.");
}

static constexpr const char *TOO_COMPLICATED = "This drawing is too complicated.";

[[noreturn]] static void too_complicated()
{
    throw Error(SC_UNSUPPORTED, TOO_COMPLICATED);
}

// --- Before ----------------------------------------------------------------------------------------------------------

// Counts the elements by name. Fails when the file ends too early, or is no drawing. nanosvg ends everything at the next ">", so it would
// draw what is in a comment, and lose a shape with a ">" in its name. Those become spaces.
static std::map<std::string, int> count_elements(std::string &data)
{
    std::map<std::string, int> counts;
    size_t                     depth = 0, elements = 0, at = 0;
    const auto                 skip = [&](const char *end) {
        const size_t found = data.find(end, at);
        if (found == std::string::npos)
            damaged();
        std::fill(data.begin() + at, data.begin() + found + std::strlen(end), ' ');
        at = found + std::strlen(end);
    };
    while ((at = data.find('<', at)) != std::string::npos) {
        if (data.compare(at, 4, "<!--") == 0)
            skip("-->");
        else if (data.compare(at, 9, "<![CDATA[") == 0)
            skip("]]>");
        else if (data.compare(at, 2, "<?") == 0)
            skip("?>");
        else if (data.compare(at, 2, "<!") == 0) { // can have a list in brackets
            const size_t bracket = data.find_first_of("[>", at);
            if (bracket != std::string::npos && data[bracket] == '[')
                skip("]");
            skip(">");
        } else {
            const size_t name  = at + 1;
            char         quote = 0;
            for (++at; at < data.size() && (quote != 0 || data[at] != '>'); ++at)
                if (quote != 0 ? data[at] == quote : data[at] == '"' || data[at] == '\'')
                    quote = quote != 0 ? 0 : data[at];
                else if (data[at] == '>')
                    data[at] = ' ';
            if (at == data.size())
                damaged();
            if (data[name] == '/') {
                if (depth-- == 0)
                    damaged();
            } else {
                const size_t end = data.find_first_of(" \t\r\n/>", name);
                ++counts[data.substr(name, std::min<size_t>(end - name, 64))];
                depth += data[at - 1] != '/';
                if (++elements > MAX_ELEMENTS)
                    too_complicated();
            }
            ++at;
        }
    }
    if (counts["svg"] == 0)
        throw Error(SC_FILE_ERROR, "This file is not an SVG drawing.");
    if (depth != 0)
        damaged();
    return counts;
}

// nanosvg looks through all gradients for each shape that has one.
static void check_gradients(const std::string &data, const std::map<std::string, int> &counts)
{
    size_t gradients = 0, uses = 0;
    for (const char *name : {"linearGradient", "radialGradient"})
        if (const auto found = counts.find(name); found != counts.end())
            gradients += size_t(found->second);
    for (size_t at = data.find("url("); at != std::string::npos; at = data.find("url(", at + 4))
        ++uses;
    if (gradients * uses > MAX_LOOKUPS)
        too_complicated();
}

// --- After -----------------------------------------------------------------------------------------------------------

static bool is_good(float number) { return std::abs(number) <= MAX_COORDINATE; } // false for NaN

static bool has_line(const NSVGshape &shape) { return shape.stroke.type != NSVG_PAINT_NONE && shape.strokeWidth > 1e-5f; }

// As the desktop app's get_tesselation_tolerance(): lines are up to 0.1 mm away from the curve.
static NSVGLineParams line_params(double scale)
{
    const double tolerance = 0.1 / SCALING_FACTOR;
    return NSVGLineParams(tolerance * tolerance / scale / scale);
}

// Fails for numbers that the engine cannot count with. Returns about how many points the curves will have.
static double count_points(const NSVGshape &shape, double scale)
{
    double points = 0;
    for (const NSVGpath *path = shape.paths; path != nullptr; path = path->next) {
        if (path->npts < 1 || (path->npts - 1) % 3 != 0 || !std::all_of(path->pts, path->pts + 2 * size_t(path->npts), is_good))
            damaged();
        for (const float *p = path->pts; p + 6 < path->pts + 2 * size_t(path->npts); p += 6) {
            const double length = std::hypot(p[2] - p[0], p[3] - p[1]) + std::hypot(p[4] - p[2], p[5] - p[3]) + std::hypot(p[6] - p[4], p[7] - p[5]);
            points += std::min(1024., 1. + 3. * std::sqrt(length * scale));
        }
    }
    if (!is_good(shape.strokeWidth) || !is_good(shape.miterLimit) || !is_good(shape.strokeDashOffset) ||
        !std::all_of(shape.strokeDashArray, shape.strokeDashArray + shape.strokeDashCount, [](float dash) { return is_good(dash) && dash >= 0.f; }))
        damaged();
    return points;
}

// The edges of a line along this outline, as they are before the engine joins them. Returns how many points its corners and ends add.
static double add_line(const NSVGshape &shape, const Polygon &outline, double scale, Polygons &result)
{
    const double radius = shape.strokeWidth / SCALING_FACTOR / 2.;
    Vec2d        before = Vec2d::Zero();
    double       turned = 0., length = 0.;
    Points       left, right;
    for (size_t i = 0; i < outline.size(); ++i) {
        const Vec2d from = outline[i].cast<double>(), to = outline[i + 1 == outline.size() ? 0 : i + 1].cast<double>();
        if (from == to)
            continue;
        const Vec2d along = (to - from).normalized(), side = radius * Vec2d(-along.y(), along.x());
        turned += std::acos(std::clamp(along.dot(before), -1., 1.));
        length += (to - from).norm() * SCALING_FACTOR;
        before = along;
        for (const Vec2d &point : {from, to}) {
            left.push_back((point + side).cast<coord_t>());
            right.push_back((point - side).cast<coord_t>());
        }
    }
    result.emplace_back(std::move(left));
    result.emplace_back(std::move(right));
    double dashes = 0.;
    if (shape.strokeDashCount > 0) {
        double pattern = 0;
        for (int i = 0; i < shape.strokeDashCount; ++i)
            pattern += shape.strokeDashArray[i];
        if (!(pattern > 1e-4)) // mm; the engine would not come to an end
            too_complicated();
        dashes = (length / pattern + 1.) * shape.strokeDashCount;
    }
    // For each half turn of a round corner or end: an edge is up to 0.002 mm inside of the circle, and less for what is enlarged.
    const double half = 2. + 17. * std::sqrt(shape.strokeWidth) * std::cbrt(scale);
    return 4. * dashes + (shape.strokeLineJoin == NSVG_JOIN_ROUND ? half * turned / M_PI : 0.) +
           (shape.strokeLineCap == NSVG_CAP_ROUND ? half * (dashes + 2.) : 0.);
}

static void check_shapes(const NSVGimage &image, double scale)
{
    double points = 0;
    for (const NSVGshape *shape = image.shapes; shape != nullptr; shape = shape->next)
        points += count_points(*shape, scale);
    if (points > 4. * MAX_POINTS) // it is rough
        too_complicated();
    points = 0;
    for (const NSVGshape *shape = image.shapes; shape != nullptr; shape = shape->next) {
        if (!(shape->flags & NSVG_FLAGS_VISIBLE))
            continue;
        NSVGshape alone = *shape;
        alone.next      = nullptr;
        alone.fill.type = NSVG_PAINT_COLOR; // so that lines without a filling count as well
        NSVGimage one   = image;
        one.shapes      = &alone;
        const Polygons outlines = to_polygons(one, line_params(scale));
        if (shape->fill.type != NSVG_PAINT_NONE) {
            core::check_effort(outlines, TOO_COMPLICATED);
            points += double(count_points(outlines));
        }
        if (has_line(*shape)) {
            Polygons edges;
            for (const Polygon &outline : outlines)
                points += add_line(*shape, outline, scale, edges);
            points += double(count_points(edges));
            core::check_effort(edges, TOO_COMPLICATED);
        }
        if (points > MAX_POINTS)
            too_complicated();
    }
}

// --- Warnings --------------------------------------------------------------------------------------------------------

// The first of these follow create_shape_warnings().
static json find_warnings(const NSVGimage &image, const ExPolygonsWithIds &shapes, const std::map<std::string, int> &elements)
{
    std::map<std::string, int> counts;
    std::set<unsigned>         filled; // the engine's numbers of fillings that can be seen, unlike that of a single line
    for (const ExPolygonsWithId &shape : shapes)
        if (!shape.expoly.empty()) {
            filled.insert(shape.id);
            counts["crossing"] += !shape.is_healed;
        }
    unsigned number = 0;
    for (const NSVGshape *shape = image.shapes; shape != nullptr; shape = shape->next, number += 2) {
        if (!(shape->flags & NSVG_FLAGS_VISIBLE)) {
            ++counts["hidden"];
            continue;
        }
        const bool is_filled = filled.count(number) > 0, is_drawn = has_line(*shape);
        const auto is_gradient = [](const NSVGpaint &paint) { return paint.type != NSVG_PAINT_NONE && paint.type != NSVG_PAINT_COLOR; };
        counts["gradient"] += (is_filled && is_gradient(shape->fill)) || (is_drawn && is_gradient(shape->stroke));
        counts["opacity"] += (is_filled || is_drawn) && shape->opacity < 1.f - 1e-4f;
        counts["thin"] += shape->stroke.type != NSVG_PAINT_NONE && shape->strokeWidth > 0.f && shape->strokeWidth <= 1e-3f;
        bool is_open = false;
        for (const NSVGpath *path = shape->paths; path != nullptr; path = path->next)
            is_open |= !path->closed;
        counts["open"] += is_filled && is_open;
    }
    for (const auto &[name, kind] : {std::pair("text", "text"), std::pair("image", "image"), std::pair("foreignObject", "image"), std::pair("use", "reference"),
                                     std::pair("clipPath", "clip"), std::pair("mask", "clip"), std::pair("style", "style")})
        if (const auto found = elements.find(name); found != elements.end())
            counts[kind] += found->second;

    static const std::pair<const char *, const char *> TEXTS[] = {
        {"text", "Text in the drawing is left out. Turn it into paths in the program that made it."},
        {"image", "Pictures in the drawing are left out."},
        {"reference", "Copies of other shapes are left out. Turn them into paths of their own in the program that made the drawing."},
        {"hidden", "Hidden shapes are left out."},
        {"thin", "Lines of less than 0.001 mm are left out."},
        {"gradient", "Shapes with a gradient are printed in full."},
        {"opacity", "Shapes that can be seen through are printed in full."},
        {"clip", "Shapes are not cut off at the edges of clipping paths and masks."},
        {"style", "The style sheet of the drawing is not used, so shapes can be filled that are not in the picture."},
        {"open", "Open shapes with a filling are closed with a straight line."},
        {"crossing", "Lines cross in a way that could not be cleaned up."}};
    json warnings = json::array();
    for (const auto &[kind, text] : TEXTS)
        if (counts[kind] > 0)
            warnings.push_back({{"kind", kind}, {"count", counts[kind]}, {"text", text}});
    return warnings;
}

// --- Opening ---------------------------------------------------------------------------------------------------------

sc_drawing::sc_drawing(std::string bytes, const std::string &file) : data(std::make_shared<std::string>(std::move(bytes))), name(core::kept_name(file))
{
    if (data->size() > MAX_BYTES)
        throw Error(SC_UNSUPPORTED, "This drawing is too large.");
    if (data->find('\0') != std::string::npos)
        throw Error(SC_FILE_ERROR, "This file is not an SVG drawing.");
    std::string                      text     = *data;
    const std::map<std::string, int> elements = count_elements(text);
    check_gradients(text, elements);
    image = nsvgParse(text);
    if (image == nullptr)
        throw Error(SC_FILE_ERROR, "This drawing cannot be read.");
    const ExPolygonsWithIds &all = shape(1.).shapes_with_ids;
    warnings                    = find_warnings(*image, all, elements);
    const BoundingBox box       = get_extents(all);
    if (box.defined)
        size = unscale(box.max) - unscale(box.min);
    if (!(size.x() > 1e-3) || !(size.y() > 1e-3)) {
        std::string why;
        for (const json &warning : warnings)
            why += " " + warning["text"].get<std::string>();
        throw Error(SC_UNSUPPORTED, "There is nothing in this drawing that can be used." + why);
    }
}

const EmbossShape &sc_drawing::shape(double scale) const
{
    if (last_scale != scale) {
        check_shapes(*image, scale);
        last                 = {};
        last.shapes_with_ids = create_shape_with_ids(*image, line_params(scale));
        last.svg_file        = EmbossShape::SvgFile{name, {}, nullptr, data};
        last_scale           = scale;
    }
    return last;
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_drawing_open(const char *path, sc_drawing **drawing, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, path, drawing);
        boost::system::error_code failed;
        const uintmax_t           size = fs::file_size(path, failed);
        fs::ifstream              file(path, std::ios::binary);
        if (failed || !file || !fs::is_regular_file(path))
            throw Error(SC_FILE_ERROR, "The drawing cannot be opened.");
        if (size > MAX_BYTES)
            throw Error(SC_UNSUPPORTED, "This drawing is too large.");
        std::string data(size_t(size), 0);
        if (size > 0 && !file.read(data.data(), std::streamsize(size)))
            throw Error(SC_FILE_ERROR, "The drawing cannot be read.");
        *drawing = new sc_drawing(std::move(data), fs::path(path).filename().string());
    });
}

void sc_drawing_destroy(sc_drawing *drawing)
{
    delete drawing;
}

sc_status sc_drawing_json(const sc_drawing *drawing, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, drawing, out);
        *out = core::to_c_json({{"name", fs::path(drawing->name).stem().string()},
                                {"width", drawing->size.x()},
                                {"height", drawing->size.y()},
                                {"warnings", drawing->warnings}});
    });
}
