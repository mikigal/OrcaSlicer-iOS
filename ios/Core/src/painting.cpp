// Painting supports, seams, filaments and fuzzy skin. The engine's TriangleSelector does the work; how it is called follows
// GLGizmoPainterBase.cpp of the desktop app.
#include "painting.hpp"
#include "engine.hpp"
#include "project.hpp"

#include <libslic3r/TriangleMesh.hpp>
#include <libslic3r/TriangleSelector.hpp>

#include <algorithm>
#include <cmath>
#include <memory>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::require;

struct Kind
{
    const char *name;
    FacetsAnnotation ModelVolume::*facets;
};

static constexpr Kind KINDS[] = {
    {"supports", &ModelVolume::supported_facets},
    {"seam", &ModelVolume::seam_facets},
    {"filaments", &ModelVolume::mmu_segmentation_facets},
    {"fuzzySkin", &ModelVolume::fuzzy_skin_facets},
};

struct Part
{
    ObjectID                            volume;
    std::shared_ptr<const TriangleMesh> mesh; // the selector points to it
    std::unique_ptr<TriangleSelector>   selector;
    size_t                              first_triangle; // in the mesh of the object
};

struct sc_painting
{
    sc_project       &project;
    uint64_t          object_id;
    sc_paint_kind     kind;
    std::vector<Part> parts;
    size_t            removed_filaments = 0; // of the engine, when it was opened
    int               last_value        = 0; // then
};

nlohmann::json core::painted_kinds(const ModelObject &object)
{
    nlohmann::json names = nlohmann::json::array();
    for (const Kind &kind : KINDS)
        if (std::any_of(object.volumes.begin(), object.volumes.end(),
                        [&](const ModelVolume *volume) { return volume->is_model_part() && !(volume->*kind.facets).empty(); }))
            names.push_back(kind.name);
    return names;
}

// The largest value that can be painted.
static int last_value(const sc_engine &engine, sc_paint_kind kind)
{
    switch (kind) {
    case SC_PAINT_SUPPORTS:
    case SC_PAINT_SEAM: return int(EnforcerBlockerType::BLOCKER);
    case SC_PAINT_FILAMENTS: return std::min(int(engine.presets.filament_presets.size()), int(EnforcerBlockerType::ExtruderMax));
    case SC_PAINT_FUZZY_SKIN: return int(EnforcerBlockerType::FUZZY_SKIN);
    }
    throw Error(SC_INVALID_ARGUMENT, "There is no painting of this kind.");
}

static void check_value(const sc_painting &painting, int32_t value)
{
    if (value < 0 || value > last_value(painting.project.engine, painting.kind))
        throw Error(SC_INVALID_ARGUMENT, "This cannot be painted: " + std::to_string(value));
}

// The parts that are painted. Fails when the painting does not belong to them any more.
static std::vector<ModelVolume *> volumes_of(const sc_painting &painting)
{
    const sc_engine &engine = painting.project.engine;
    if (painting.kind == SC_PAINT_FILAMENTS &&
        (painting.removed_filaments != engine.removed_filaments.size() || last_value(engine, painting.kind) < painting.last_value))
        throw Error(SC_INVALID_ARGUMENT, "A filament has been removed since this painting was opened.");
    std::vector<ModelVolume *> volumes;
    for (ModelVolume *volume : core::find_object(painting.project, painting.object_id).volumes)
        if (volume->is_model_part())
            volumes.push_back(volume);
    if (!std::equal(volumes.begin(), volumes.end(), painting.parts.begin(), painting.parts.end(),
                    [](const ModelVolume *volume, const Part &part) { return volume->id() == part.volume && volume->mesh_ptr() == part.mesh; }))
        throw Error(SC_INVALID_ARGUMENT, "The shape of the object has changed since its painting was opened.");
    return volumes;
}

sc_status sc_painting_open(sc_project *project, uint64_t object_id, sc_paint_kind kind, sc_painting **painting, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, painting);
        const auto         highest   = EnforcerBlockerType(last_value(project->engine, kind));
        const ModelObject &object    = core::find_object(*project, object_id);
        auto               opened    = std::make_unique<sc_painting>(sc_painting{*project, object_id, kind, {}, project->engine.removed_filaments.size(), int(highest)});
        size_t             triangles = 0;
        for (const ModelVolume *volume : object.volumes) {
            if (!volume->is_model_part())
                continue;
            Part part{volume->id(), volume->mesh_ptr(), nullptr, triangles};
            part.selector = std::make_unique<TriangleSelector>(*part.mesh);
            part.selector->deserialize((volume->*KINDS[kind].facets).get_data(), false, highest);
            triangles += part.mesh->its.indices.size();
            opened->parts.push_back(std::move(part));
        }
        *painting = opened.release();
    });
}

void sc_painting_destroy(sc_painting *painting) { delete painting; }

// A point on one part, in the part's own coordinates.
struct Touch
{
    size_t part;
    int    triangle;
    Vec3f  point;
};

sc_status sc_painting_stroke(sc_painting *painting, const sc_brush *brush, const sc_surface_hit *hits, size_t count, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, painting, brush);
        if (count > 0)
            require(__func__, hits);
        check_value(*painting, brush->value);
        const auto within = [](float number, float low, float high) { return number >= low && number <= high; }; // false for NaN
        const bool round  = brush->shape == SC_BRUSH_SPHERE || brush->shape == SC_BRUSH_CIRCLE;
        if (brush->shape < SC_BRUSH_SPHERE || brush->shape > SC_BRUSH_HEIGHT ||
            (round && !within(brush->radius, 0.01f, 1000.f)) || (brush->shape == SC_BRUSH_HEIGHT && !within(brush->height, 0.01f, 10000.f)) ||
            (brush->shape == SC_BRUSH_FILL && !within(brush->angle, 0.f, 180.f)) || !within(brush->overhangs, 0.f, 90.f) ||
            (brush->shape == SC_BRUSH_CIRCLE && !std::all_of(brush->camera, brush->camera + 3, [](float x) { return std::isfinite(x); })))
            throw Error(SC_INVALID_ARGUMENT, "This brush cannot paint.");

        const std::vector<ModelVolume *> volumes  = volumes_of(*painting);
        const ModelInstance             &instance = *core::find_object(painting->project, painting->object_id).instances.front();
        std::vector<Transform3d>         to_plate, to_plate_turned; // the second without moving
        for (const ModelVolume *volume : volumes) {
            to_plate.push_back(instance.get_matrix() * volume->get_matrix());
            to_plate_turned.push_back(instance.get_matrix_no_offset() * volume->get_matrix_no_offset());
        }

        std::vector<Touch> touches;
        for (const sc_surface_hit *hit = hits; hit != hits + count; ++hit) {
            const auto after = std::upper_bound(painting->parts.begin(), painting->parts.end(), hit->triangle,
                                                [](size_t triangle, const Part &part) { return triangle < part.first_triangle; });
            const Vec3f point(hit->point[0], hit->point[1], hit->point[2]);
            if (after == painting->parts.begin() || hit->triangle >= painting->parts.back().first_triangle + painting->parts.back().mesh->its.indices.size() ||
                !point.allFinite())
                throw Error(SC_INVALID_ARGUMENT, "This point is not on the object.");
            const size_t part = size_t(after - painting->parts.begin()) - 1;
            touches.push_back({part, int(hit->triangle - painting->parts[part].first_triangle),
                               (to_plate[part].inverse() * point.cast<double>()).cast<float>()});
        }

        const TriangleSelector::ClippingPlane everything;
        const auto                            value = EnforcerBlockerType(brush->value);
        const Vec3d                           camera(brush->camera[0], brush->camera[1], brush->camera[2]);
        using Cursor = std::unique_ptr<TriangleSelector::Cursor>;
        const auto paint = [&](size_t part, int triangle, Cursor cursor) {
            painting->parts[part].selector->select_patch(triangle, std::move(cursor), value, to_plate_turned[part], true, brush->overhangs);
        };
        const auto camera_of = [&](size_t part) -> Vec3f { return (to_plate[part].inverse() * camera).cast<float>(); };

        for (size_t i = 0; i < touches.size(); ++i) {
            const Touch      &touch    = touches[i];
            TriangleSelector &selector = *painting->parts[touch.part].selector;
            switch (brush->shape) {
            case SC_BRUSH_SPHERE:
            case SC_BRUSH_CIRCLE: {
                const auto   shape  = brush->shape == SC_BRUSH_SPHERE ? TriangleSelector::SPHERE : TriangleSelector::CIRCLE;
                const Touch *next   = i + 1 < touches.size() && touches[i + 1].part == touch.part ? &touches[i + 1] : nullptr;
                const bool   joined = i > 0 && touches[i - 1].part == touch.part;
                if (next != nullptr && next->point != touch.point)
                    paint(touch.part, touch.triangle,
                          TriangleSelector::DoublePointCursor::cursor_factory(touch.point, next->point, camera_of(touch.part), brush->radius,
                                                                              shape, to_plate[touch.part], everything));
                else if (!joined || next != nullptr)
                    paint(touch.part, touch.triangle,
                          TriangleSelector::SinglePointCursor::cursor_factory(touch.point, camera_of(touch.part), brush->radius, shape,
                                                                              to_plate[touch.part], everything));
                break;
            }
            case SC_BRUSH_HEIGHT: {
                const float bottom = float((to_plate[touch.part] * touch.point.cast<double>()).z());
                for (size_t part = 0; part < volumes.size(); ++part)
                    paint(part, 0, TriangleSelector::SinglePointCursor::cursor_factory(bottom, camera_of(part), brush->height, to_plate[part], everything));
                break;
            }
            case SC_BRUSH_TRIANGLE:
            case SC_BRUSH_FILL:
                selector.seed_fill_unselect_all_triangles();
                if (brush->shape == SC_BRUSH_TRIANGLE)
                    selector.bucket_fill_select_triangles(touch.point, touch.triangle, everything, -1.f, false, true);
                else if (painting->kind == SC_PAINT_FILAMENTS)
                    selector.bucket_fill_select_triangles(touch.point, touch.triangle, everything, brush->angle, true, true);
                else
                    selector.seed_fill_select_triangles(touch.point, touch.triangle, to_plate_turned[touch.part], everything, brush->angle,
                                                        brush->overhangs, Vec3f::UnitZ(), true);
                selector.seed_fill_apply_on_triangles(value);
                break;
            }
        }
    });
}

sc_status sc_painting_clear(sc_painting *painting, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, painting);
        volumes_of(*painting);
        for (Part &part : painting->parts)
            part.selector->reset();
    });
}

sc_status sc_painting_mesh(sc_painting *painting, int32_t value, sc_mesh *mesh, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, painting, mesh);
        check_value(*painting, value);
        const std::vector<ModelVolume *> volumes = volumes_of(*painting);
        indexed_triangle_set             all;
        for (size_t i = 0; i < volumes.size(); ++i) {
            indexed_triangle_set painted = painting->parts[i].selector->get_facets(EnforcerBlockerType(value));
            its_transform(painted, volumes[i]->get_matrix());
            if (volumes[i]->is_left_handed())
                its_flip_triangles(painted);
            its_merge(all, painted);
        }
        its_transform(all, core::find_object(painting->project, painting->object_id).instances.front()->get_matrix());
        core::write_mesh(all, *mesh);
    });
}

sc_status sc_painting_apply(sc_painting *painting, bool *changed, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, painting);
        const std::vector<ModelVolume *> volumes = volumes_of(*painting);
        bool                             any     = false;
        for (size_t i = 0; i < volumes.size(); ++i)
            any |= (volumes[i]->*KINDS[painting->kind].facets).set(*painting->parts[i].selector);
        if (changed != nullptr)
            *changed = any;
    });
}
