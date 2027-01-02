// Texts and drawings on objects through the contract.
#pragma once

#include "extrusion.hpp"
#include "mesh.hpp"
#include "parts.hpp"

#include <boost/filesystem/fstream.hpp>

#include <optional>

static const std::string CUBE  = model("20mm_cube.obj");
static const std::string FONTS = RESOURCES_DIR "/fonts/";
static const std::string NANUM = FONTS + "NanumGothic-Regular.ttf", NANUM_BOLD = FONTS + "NanumGothic-Bold.ttf", SARABUN = FONTS + "Sarabun-SemiBold.ttf";

struct Font
{
    Font(Engine &engine, const std::string &path, int32_t number = 0) : engine(engine)
    {
        const sc_status status = sc_font_open(path.c_str(), number, &handle, engine.error.out());
        INFO(path << ": " << engine.error.message());
        REQUIRE(status == SC_OK);
    }
    ~Font() { sc_font_destroy(handle); }
    nlohmann::json json(const char *text = nullptr)
    {
        return engine.json([&](char **out, sc_error *e) { return sc_font_json(handle, text, out, e); });
    }
    Engine  &engine;
    sc_font *handle = nullptr;
};

struct Drawing
{
    Drawing(Engine &engine, const std::string &svg, const std::string &name = "drawing") : engine(engine)
    {
        const boost::filesystem::path path = folder.path / (name + ".svg");
        boost::filesystem::ofstream(path, std::ios::binary) << svg;
        status  = sc_drawing_open(path.string().c_str(), &handle, engine.error.out());
        message = engine.error.message();
    }
    ~Drawing() { sc_drawing_destroy(handle); }
    nlohmann::json json()
    {
        INFO(message);
        REQUIRE(status == SC_OK);
        return engine.json([&](char **out, sc_error *e) { return sc_drawing_json(handle, out, e); });
    }
    Engine     &engine;
    TempFolder  folder;
    sc_drawing *handle = nullptr;
    sc_status   status;
    std::string message;
};

// What to make, with what the desktop app begins with.
struct Shape
{
    Shape(Font &font, std::string words) : words(std::move(words))
    {
        text        = {nullptr, 10, 0, 0, 0, 0, SC_TEXT_CENTER, SC_TEXT_MIDDLE, false};
        emboss      = {font.handle, &text, nullptr, 0, 0, 1, false};
        text.text   = this->words.c_str();
    }
    Shape(Drawing &drawing, double width, double height, double depth = 1) : text{}, emboss{nullptr, nullptr, drawing.handle, width, height, depth, false} {}
    Shape(const Shape &) = delete;

    std::string words;
    sc_text     text;
    sc_emboss   emboss;
};

// The middle of a side of the 20 mm cube, in the middle of the plate of the X1C.
static const sc_surface_place ON_TOP = {{128, 128, 20}, {0, 0, 1}, 0, 0}, IN_FRONT = {{128, 118, 10}, {0, -1, 0}, 0, 0}, AT_RIGHT = {{138, 128, 10}, {1, 0, 0}, 0, 0};

struct Target
{
    uint64_t                        object = 0, part = 0;
    sc_part_type                    type = SC_PART_PRINTED;
    std::optional<sc_surface_place> place;
    sc_emboss_target                raw() const { return {object, part, type, place ? &*place : nullptr}; }
};

inline uint64_t object_id(Project &project, size_t index = 0) { return project.objects().at(index)["id"]; }

inline sc_status try_emboss(Project &project, const Shape *shape, const Target &target, uint64_t *part = nullptr, uint64_t *object = nullptr,
                            const sc_cancel *cancel = nullptr)
{
    const sc_emboss_target raw = target.raw();
    return sc_project_emboss(project.handle, shape == nullptr ? nullptr : &shape->emboss, &raw, cancel, object, part, project.engine.error.out());
}

inline uint64_t emboss(Project &project, const Shape *shape, const Target &target)
{
    uint64_t        part   = 0;
    const sc_status status = try_emboss(project, shape, target, &part);
    INFO(project.engine.error.message());
    REQUIRE(status == SC_OK);
    return part;
}

inline indexed_triangle_set to_mesh(sc_mesh &mesh)
{
    indexed_triangle_set its;
    for (size_t i = 0; i < mesh.vertex_count; ++i)
        its.vertices.emplace_back(mesh.positions[3 * i], mesh.positions[3 * i + 1], mesh.positions[3 * i + 2]);
    for (size_t i = 0; i < mesh.index_count; i += 3)
        its.indices.emplace_back(int(mesh.indices[i]), int(mesh.indices[i + 1]), int(mesh.indices[i + 2]));
    sc_mesh_clear(&mesh);
    return its;
}

// On the plate.
inline indexed_triangle_set part_mesh(Project &project, uint64_t object, uint64_t part)
{
    sc_mesh mesh = {};
    REQUIRE(sc_project_part_mesh(project.handle, object, part, &mesh, project.engine.error.out()) == SC_OK);
    return to_mesh(mesh);
}

inline sc_status try_preview(Project &project, const Shape *shape, const Target &target, indexed_triangle_set &its, const sc_cancel *cancel = nullptr)
{
    sc_mesh                mesh   = {};
    const sc_emboss_target raw    = target.raw();
    const sc_status        status = sc_project_emboss_preview(project.handle, shape == nullptr ? nullptr : &shape->emboss, &raw, cancel, &mesh, project.engine.error.out());
    its                           = to_mesh(mesh);
    return status;
}

inline nlohmann::json describe(Project &project, uint64_t object, uint64_t part)
{
    return project.engine.json([&](char **out, sc_error *e) { return sc_project_part_emboss_json(project.handle, object, part, out, e); });
}

inline nlohmann::json part_json(Project &project, uint64_t id, size_t object = 0)
{
    const nlohmann::json parts = project.objects().at(object)["parts"];
    for (const nlohmann::json &part : parts)
        if (part["id"] == id)
            return part;
    return {};
}

inline Slic3r::BoundingBoxf3 box_of(const indexed_triangle_set &its)
{
    return Slic3r::bounding_box(its);
}

inline ModelVolume &volume_of(Project &project, uint64_t id)
{
    for (ModelObject *object : project.handle->model.objects)
        for (ModelVolume *part : object->volumes)
            if (part->id().id == id)
                return *part;
    FAIL("There is no part " << id);
    throw 0;
}

inline std::string save(Project &project, const TempFolder &folder, const char *name = "saved.3mf")
{
    const std::string path = (folder.path / name).string();
    REQUIRE(sc_project_export_3mf(project.handle, path.c_str(), nullptr, project.engine.error.out()) == SC_OK);
    return path;
}

// Whether two meshes fill the same space, also when their triangles are not the same.
inline void check_same_shape(const indexed_triangle_set &a, const indexed_triangle_set &b, double margin = 3e-3)
{
    const auto first = box_of(a), second = box_of(b);
    for (int axis : {0, 1, 2}) {
        CHECK(first.min[axis] == Catch::Approx(second.min[axis]).margin(margin));
        CHECK(first.max[axis] == Catch::Approx(second.max[axis]).margin(margin));
    }
    CHECK(volume_of(a) == Catch::Approx(volume_of(b)).epsilon(2e-3));
}

// Opening a file puts the whole object into the middle of the plate, and a text makes it larger. So this is the mesh of a part as if the
// object stood where it does in the other project. Their first parts have to be the same.
inline indexed_triangle_set mesh_beside(Project &opened, uint64_t part, Project &other)
{
    const auto  first = [](Project &project) { return box_of(part_mesh(project, object_id(project), project.objects()[0]["parts"][0]["id"])).center(); };
    const Slic3r::Vec3f move = (first(other) - first(opened)).cast<float>();
    return moved(part_mesh(opened, object_id(opened), part), move.x(), move.y(), move.z());
}
