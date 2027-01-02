// Making do with fewer triangles, like GLGizmoSimplify.cpp of the desktop app.
#include "project.hpp"

#include <libslic3r/QuadricEdgeCollapse.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <cmath>
#include <limits>
#include <utility>
#include <vector>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::require;

static indexed_triangle_set simplified(const TriangleMesh &mesh, double max_error, double keep)
{
    indexed_triangle_set its    = mesh.its;
    const uint32_t       wanted = uint32_t(std::llround(keep * double(its.indices.size())));
    float                error  = max_error > 0 ? float(max_error) : std::numeric_limits<float>::max();
    its_quadric_edge_collapse(its, wanted, &error); // never opens or empties a closed surface
    return its;
}

sc_status sc_project_simplify(sc_project *project, uint64_t object_id, double max_error, double keep, size_t *triangle_count,
                              sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        if (!std::isfinite(max_error) || max_error < 0 || !(keep >= 0 && keep <= 1) || (max_error == 0 && keep == 0))
            throw Error(SC_INVALID_ARGUMENT, "Simplifying needs an error above 0 or a share of the triangles between 0 and 1.");
        ModelObject &object = core::find_object(*project, object_id);

        // All parts first, so that a failure leaves the object as it was.
        std::vector<std::pair<ModelVolume *, indexed_triangle_set>> simpler;
        size_t                                                      total = 0;
        for (ModelVolume *part : object.volumes) {
            if (!part->is_model_part())
                continue;
            indexed_triangle_set its = simplified(part->mesh(), max_error, keep);
            total += its.indices.size();
            if (its.indices.size() < part->mesh().facets_count())
                simpler.emplace_back(part, std::move(its));
        }

        if (!simpler.empty()) {
            std::vector<double> heights;
            for (size_t i = 0; i < object.instances.size(); ++i)
                heights.push_back(object.get_instance_min_z(i));
            // What was painted belongs to the old triangles. The desktop app takes it away from all parts, too.
            for (ModelVolume *volume : object.volumes)
                volume->reset_extra_facets();
            for (auto &[part, its] : simpler) {
                part->set_mesh(std::move(its));
                part->calculate_convex_hull();
                part->invalidate_convex_hull_2d();
            }
            object.invalidate_bounding_box();
            // The lowest corner can be gone, and an object must not float because of that.
            for (size_t i = 0; i < object.instances.size(); ++i) {
                ModelInstance &instance = *object.instances[i];
                instance.set_offset(Z, instance.get_offset(Z) + heights[i] - object.get_instance_min_z(i));
            }
            object.invalidate_bounding_box();
        }
        if (triangle_count != nullptr)
            *triangle_count = total;
    });
}
