// The meshes of texts and drawings, compared with what the desktop app's own functions make of the same shapes.
#include "emboss.hpp"

#include "../src/text.hpp"

#include <libslic3r/AABBTreeLines.hpp>
#include <libslic3r/ClipperUtils.hpp>
#include <libslic3r/CutSurface.hpp>
#include <libslic3r/Emboss.hpp>
#include <libslic3r/ExPolygonsIndex.hpp>
#include <libslic3r/TriangleMeshSlicer.hpp>

#include <boost/log/trivial.hpp>

// --- What the functions need of the desktop app ----------------------------------------------------------------------

namespace desktop {
using namespace Slic3r;
using namespace Slic3r::Emboss;

static constexpr float  SAFE_SURFACE_OFFSET = 0.015f; // from EmbossJob.cpp
static constexpr double safe_extension      = 1.0;
static std::string      _u8L(const char *text) { return text; }

struct JobException : std::runtime_error
{
    using std::runtime_error::runtime_error;
};

struct DataBase
{
    EmbossShape &create_shape() { return shape; }
    EmbossShape          shape;
    TextLines            text_lines;
    bool                 is_outside = true;
    std::optional<float> from_surface;
};

template<class Fnc> ExPolygons create_shape(DataBase &input, Fnc was_canceled) { return union_with_delta(input.shape, 50.f, 10); }

struct SurfaceVolumeData
{
    struct ModelSource
    {
        std::shared_ptr<const TriangleMesh> mesh;
        Transform3d                         tr;
    };
    using ModelSources = std::vector<ModelSource>;
    Transform3d  transform;
    ModelSources sources;
};

struct StyleManager
{
    bool               is_active_font() const { return true; }
    FontFileWithCache &get_font_file_with_cache() { return font; }
    const FontProp    &get_font_prop() const { return prop; }
    FontFileWithCache &font;
    FontProp           prop;
};
namespace Emboss { using desktop::StyleManager; }

struct GLModel // shows the lines
{
    struct Geometry
    {
        size_t vertices_count() const { return 0; }
        size_t indices_count() const { return 0; }
    };
    void reset() {}
    void init_from(Geometry) {}
};
static indexed_triangle_set its_create_torus(const Polygon &, float) { return {}; }
static GLModel::Geometry create_geometry(const TextLines &, float, bool) { return {}; }

struct TextLinesModel
{
    void          init(const Transform3d &text_tr, const ModelVolumePtrs &volumes_to_slice, StyleManager &style_manager, unsigned count_lines);
    static double calc_line_height_in_mm(const FontFile &ff, const FontProp &fp);
    TextLines     m_lines;
    GLModel       m_model;
    const double  ascent_ratio_offset = 1 / 3.;
};

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wall"
#pragma clang diagnostic ignored "-Wextra"
#include <functions.inc>
#pragma clang diagnostic pop
} // namespace desktop

// --- Comparing -------------------------------------------------------------------------------------------------------

static void compare(Project &project, uint64_t id, Font *font)
{
    ModelVolume       &part  = volume_of(project, id);
    desktop::DataBase  input = {*part.emboss_shape, {}, part.is_model_part(), {}};
    input.shape.final_shape  = {};
    const auto never         = [] { return false; };
    if (part.is_text() && part.text_configuration->style.prop.per_glyph) {
        Slic3r::ModelVolumePtrs others;
        for (ModelVolume *other : part.get_object()->volumes)
            if (other != &part && other->is_model_part())
                others.push_back(other);
        desktop::StyleManager style = {font->handle->letters, part.text_configuration->style.prop};
        style.prop.collection_number.reset();
        desktop::TextLinesModel lines;
        lines.init(part.get_matrix(), others, style, Slic3r::Emboss::get_count_lines(input.shape.shapes_with_ids));
        input.text_lines = lines.m_lines;
        REQUIRE_FALSE(input.text_lines.empty());
        if (const double distance = describe(project, part.get_object()->id().id, id)["place"]["distance"]; distance != 0)
            input.from_surface = float(distance);
    }
    const Slic3r::TriangleMesh expected = input.shape.projection.use_surface ?
                                              desktop::cut_surface(input, {part.get_matrix(), desktop::create_sources(part.get_object()->volumes, id)}, never) :
                                              desktop::try_create_mesh(input, never);
    const indexed_triangle_set &made = part.mesh().its;
    REQUIRE(expected.its.indices.size() > 20);
    if (input.shape.projection.use_surface) { // has other triangles each time, also in the desktop app
        check_same_shape(made, expected.its, 1e-3);
        return;
    }
    REQUIRE(made.indices.size() == expected.its.indices.size());
    REQUIRE(made.vertices.size() == expected.its.vertices.size());
    CHECK(made.indices == expected.its.indices);
    float largest = 0;
    for (size_t i = 0; i < made.vertices.size(); ++i)
        largest = std::max(largest, (made.vertices[i] - expected.its.vertices[i]).cwiseAbs().maxCoeff());
    CHECK(largest < 1e-4);
}

TEST_CASE("Texts have the same mesh as in the desktop app", "[text][desktop]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {write_obj(folder, "cylinder.obj", Slic3r::its_make_cylinder(15, 30, M_PI / 180))});
    Font       font(engine, NANUM_BOLD);
    Shape      shape(font, "Hello\n  a b\tC");
    shape.text.size    = 5;
    const uint64_t object = object_id(project);
    Target         target{object, 0, SC_PART_PRINTED, sc_surface_place{{128, 113, 15}, {0, -1, 0}, 10, 0}};
    for (const bool follows : {false, true})
        for (const bool per_letter : {false, true})
            for (const sc_part_type type : {SC_PART_PRINTED, SC_PART_NEGATIVE})
                for (const sc_text_anchor anchor : {SC_TEXT_TOP, SC_TEXT_MIDDLE, SC_TEXT_BOTTOM}) {
                    INFO("follows " << follows << ", per letter " << per_letter << ", type " << type << ", anchor " << anchor);
                    shape.emboss.follow_surface = follows;
                    shape.text.per_letter       = per_letter;
                    shape.text.anchor           = anchor;
                    shape.text.align            = sc_text_align(anchor);
                    target.type                 = type;
                    target.part                 = target.part == 0 ? 0 : target.part;
                    target.part                 = emboss(project, &shape, target);
                    compare(project, target.part, &font);
                }
    shape.emboss.follow_surface = false;
    target.place->distance      = 1.5;
    emboss(project, &shape, target);
    compare(project, target.part, &font);
}

TEST_CASE("A mirrored text has the same mesh as in the desktop app", "[text][desktop]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {write_obj(folder, "cylinder.obj", Slic3r::its_make_cylinder(15, 30, M_PI / 180))});
    Font       font(engine, NANUM);
    Shape      shape(font, "Mirror");
    shape.text.size = 5;
    const uint64_t object = object_id(project);
    Target         target{object, 0, SC_PART_PRINTED, sc_surface_place{{128, 113, 15}, {0, -1, 0}, 0, 0}};
    target.part = emboss(project, &shape, target);
    volume_of(project, target.part).set_mirror({-1, 1, 1});
    target.place.reset();
    for (const bool per_letter : {false, true}) {
        shape.emboss.follow_surface = true;
        shape.text.per_letter       = per_letter;
        emboss(project, &shape, target);
        CHECK(Slic3r::has_reflection(volume_of(project, target.part).get_matrix()));
        compare(project, target.part, &font);
        indexed_triangle_set its;
        REQUIRE(try_preview(project, &shape, target, its) == SC_OK);
        CHECK(volume_of(its) > 1); // not inside out
    }
}

TEST_CASE("Drawings have the same mesh as in the desktop app", "[svg][desktop]")
{
    Engine     engine;
    TempFolder folder;
    Project    project(engine, {write_obj(folder, "ball.obj", Slic3r::its_make_sphere(20, M_PI / 60))});
    Drawing    drawing(engine, "<svg width=\"40mm\" height=\"40mm\" viewBox=\"0 0 40 40\"><circle cx=\"10\" cy=\"10\" r=\"9\"/>"
                               "<path d=\"M5 5C20 40 30 0 38 30\" stroke=\"red\" stroke-width=\"3\" fill=\"none\"/></svg>");
    Shape      shape(drawing, 15, 20, 2);
    Target     target{object_id(project), 0, SC_PART_PRINTED, sc_surface_place{{128, 108, 20}, {0, -1, 0}, 33, 0}};
    for (const bool follows : {false, true})
        for (const sc_part_type type : {SC_PART_PRINTED, SC_PART_MODIFIER}) {
            shape.emboss.follow_surface = follows;
            target.type                 = type;
            target.part                 = emboss(project, &shape, target);
            compare(project, target.part, nullptr);
        }
}
