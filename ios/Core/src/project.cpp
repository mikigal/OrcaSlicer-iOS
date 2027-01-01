// Models on the plate.
#include "project.hpp"
#include "engine.hpp"

#include <libslic3r/BuildVolume.hpp>
#include <libslic3r/Format/STEP.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/filesystem/operations.hpp>

#include <cstdlib>
#include <memory>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

// How finely curved STEP surfaces become triangles; the desktop app's defaults.
static constexpr double STEP_LINEAR_DEFLECTION  = 0.003;
static constexpr double STEP_ANGULAR_DEFLECTION = 0.5;

static Model read_file(const std::string &path)
{
    if (!fs::is_regular_file(path))
        throw Error(SC_FILE_ERROR, "The file does not exist: " + path);

    const std::string type = boost::algorithm::to_lower_copy(fs::path(path).extension().string());
    if (type == ".step" || type == ".stp")
        return Model::read_from_step(path, LoadStrategy::Default, nullptr, nullptr, nullptr, STEP_LINEAR_DEFLECTION,
                                     STEP_ANGULAR_DEFLECTION, false);
    if (type == ".3mf")
        return Model::read_from_file(path, nullptr, nullptr, LoadStrategy::LoadModel);
    if (type == ".stl" || type == ".obj")
        return Model::read_from_file(path, nullptr, nullptr, LoadStrategy::Default);
    throw Error(SC_UNSUPPORTED, "Files of the type \"" + type + "\" cannot be opened.");
}

// Overrides and painting refer to presets and filaments of the project the file came from.
static void keep_geometry_only(ModelObject &object)
{
    object.config.reset();
    object.layer_config_ranges.clear();
    for (ModelVolume *volume : object.volumes) {
        volume->config.reset();
        volume->supported_facets.reset();
        volume->seam_facets.reset();
        volume->mmu_segmentation_facets.reset();
        volume->fuzzy_skin_facets.reset();
    }
}

static Vec2d plate_center(sc_engine &engine)
{
    const DynamicPrintConfig &printer = engine.presets.printers.get_edited_preset().config;
    return BuildVolume(printer.option<ConfigOptionPoints>("printable_area")->values, printer.opt_float("printable_height"), {}, {})
        .bed_center();
}

// Follows Plater::priv::load_model_objects(), so a single object ends up exactly where the desktop app puts it.
static void place(Model &loaded, const Vec2d &center)
{
    for (ModelObject *object : loaded.objects) {
        object->sort_volumes(true);
        if (object->instances.empty()) {
            object->center_around_origin();
            object->add_instance()->set_offset(loaded.objects.size() == 1 ?
                                                   to_3d(center, -object->origin_translation.z()) :
                                                   Vec3d(-object->origin_translation)); // back to its place among the others
        }
    }
    loaded.center_instances_around_point(center);
    for (ModelObject *object : loaded.objects)
        object->ensure_on_bed();
}

static ModelObject &find_object(sc_project &project, uint64_t id)
{
    for (ModelObject *object : project.model.objects)
        if (object->id().id == id)
            return *object;
    throw Error(SC_INVALID_ARGUMENT, "There is no object " + std::to_string(id) + " in this project.");
}

sc_status sc_project_create(sc_engine *engine, sc_project **project, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, engine, project);
        *project = new sc_project(*engine);
    });
}

void sc_project_destroy(sc_project *project)
{
    delete project;
}

sc_status sc_project_add_file(sc_project *project, const char *path, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, project, path);
        Model loaded = read_file(path);
        if (loaded.objects.empty())
            throw Error(SC_FILE_ERROR, "There is no model in this file.");
        for (ModelObject *object : loaded.objects) {
            keep_geometry_only(*object);
            if (object->name.empty())
                object->name = fs::path(path).stem().string();
        }
        place(loaded, plate_center(project->engine));
        for (const ModelObject *object : loaded.objects)
            project->model.add_object(*object);
    });
}

sc_status sc_project_objects_json(sc_project *project, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        json objects = json::array();
        for (const ModelObject *object : project->model.objects) {
            const Vec3d size = object->instance_bounding_box(0).size();
            objects.push_back({{"id", object->id().id},
                               {"name", object->name},
                               {"instances", object->instances.size()},
                               {"triangles", object->facets_count()},
                               {"size", {size.x(), size.y(), size.z()}}});
        }
        *out = core::to_c_json(objects);
    });
}

sc_status sc_project_remove_object(sc_project *project, uint64_t object_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        project->model.delete_object(&find_object(*project, object_id));
    });
}

sc_status sc_project_object_mesh(sc_project *project, uint64_t object_id, sc_mesh *mesh, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, mesh);
        const ModelObject   &object = find_object(*project, object_id);
        indexed_triangle_set its    = object.raw_indexed_triangle_set();
        its_transform(its, object.instances.front()->get_matrix());

        using Buffer = std::unique_ptr<void, decltype(&std::free)>;
        Buffer positions(std::malloc(its.vertices.size() * 3 * sizeof(float)), &std::free);
        Buffer indices(std::malloc(its.indices.size() * 3 * sizeof(uint32_t)), &std::free);
        if (!positions || !indices)
            throw std::bad_alloc();

        float *position = static_cast<float *>(positions.get());
        for (const stl_vertex &vertex : its.vertices)
            for (int axis = 0; axis < 3; ++axis)
                *position++ = vertex[axis];
        uint32_t *index = static_cast<uint32_t *>(indices.get());
        for (const stl_triangle_vertex_indices &triangle : its.indices)
            for (int corner = 0; corner < 3; ++corner)
                *index++ = uint32_t(triangle[corner]);

        mesh->vertex_count = its.vertices.size();
        mesh->index_count  = its.indices.size() * 3;
        mesh->positions    = static_cast<float *>(positions.release());
        mesh->indices      = static_cast<uint32_t *>(indices.release());
    });
}

void sc_mesh_clear(sc_mesh *mesh)
{
    if (mesh == nullptr)
        return;
    std::free(mesh->positions);
    std::free(mesh->indices);
    *mesh = {};
}
