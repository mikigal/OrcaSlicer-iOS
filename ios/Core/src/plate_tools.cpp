// Orienting and arranging. The engine does the work; what goes in and how the result is used follows OrientJob.cpp and
// ArrangeJob.cpp of the desktop app, for a single plate.
#include "calibration.hpp"
#include "engine.hpp"
#include "prime_tower.hpp"
#include "project.hpp"

#include <libslic3r/ClipperUtils.hpp>
#include <libslic3r/ExclusionVolumeGeometry.hpp>
#include <libslic3r/GCode/WipeTower.hpp>
#include <libslic3r/GCode/WipeTowerEstimate.hpp>
#include <libslic3r/ModelArrange.hpp>
#include <libslic3r/Orient.hpp>
#include <libslic3r/Print.hpp>

#include <algorithm>
#include <cmath>
#include <set>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

static std::vector<ModelObject *> find_objects(sc_project &project, const uint64_t *ids, size_t count)
{
    if (count == 0)
        return project.model.objects;
    std::vector<ModelObject *> objects;
    for (const uint64_t id : std::set<uint64_t>(ids, ids + count))
        objects.push_back(&core::find_object(project, id));
    return objects;
}

// --- Orienting -------------------------------------------------------------------------------------------------------

// The desktop app's setting "Minimize support", which is on unless it is changed. From OrientJob.cpp.
static orientation::OrientParams orient_params()
{
    orientation::OrientParams params;
    params.TAR_A          = 0.015f;
    params.TAR_B          = 0.177f;
    params.RELATIVE_F     = 20;
    params.CONTOUR_F      = 0.5f;
    params.BOTTOM_F       = 2.5f;
    params.BOTTOM_HULL_F  = 0.1f;
    params.TAR_C          = 0.1f;
    params.TAR_D          = 1;
    params.TAR_E          = 0.0115f;
    params.FIRST_LAY_H    = 0.2f;
    params.VECTOR_TOL     = -0.00083f;
    params.NEGL_FACE_SIZE = 0.01f;
    params.ASCENT         = -0.5f;
    params.PLAFOND_ADV    = 0.0599f;
    params.CONTOUR_AMOUNT = 0.0182427f;
    params.OV_H           = 2.574f;
    params.height_offset  = 2.3728f;
    params.height_log     = 0.041375f;
    params.height_log_k   = 1.9325457f;
    params.LAF_MAX        = 0.999f;
    params.LAF_MIN        = 0.97f;
    params.TAR_LAF        = 0.001f;
    params.parallel       = true;
    params.progressind    = [](unsigned, const std::string &) {};
    return params;
}

static orientation::OrientMesh orient_mesh(const ModelObject &object, const DynamicPrintConfig &config)
{
    orientation::OrientMesh item;
    item.name = object.name;
    item.mesh = object.raw_mesh();
    object.instances.front()->transform_mesh(&item.mesh);
    item.overhang_angle = config.opt_int("support_threshold_angle");
    const auto *fan     = config.option<ConfigOptionEnum<FanDirection>>("fan_direction");
    if (fan != nullptr && fan->value != FanDirection::fdUndefine && config.opt_bool("auxiliary_fan")) {
        item.cooling_direction = {fan->value == FanDirection::fdRight ? 1. : -1., 0., 0.};
        item.has_cooling_fan   = true;
    }
    return item;
}

// --- Arranging -------------------------------------------------------------------------------------------------------

static ArrangePolygon fixed_area(Polygon outline, const std::string &name)
{
    ArrangePolygon area;
    area.poly.contour   = std::move(outline);
    area.name           = name;
    area.is_virt_object = true;
    area.bed_idx        = 0;
    area.height         = 1;
    return area;
}

// As PartPlateList::preprocess_exclude_areas().
static ArrangePolygons excluded_areas(const DynamicPrintConfig &config)
{
    ArrangePolygons areas;
    const Pointfs  &wrapping = config.option<ConfigOptionPoints>("wrapping_exclude_area")->values;
    if (config.opt_bool("enable_wrapping_detection") && !wrapping.empty())
        areas.push_back(fixed_area(Polygon::new_scale(wrapping), "WrappingRegion"));

    if (has_bed_exclude_volumes(config)) {
        const bool shared   = active_bed_exclude_volume_mode(config) == BedExcludeVolumeMode::Shared;
        int        extruder = 0;
        for (const std::vector<BedExcludeRegion> &regions : get_bed_excluded_regions_by_extruder(config)) {
            for (const BedExcludeRegion &region : regions) {
                if (!region.is_collision_volume() || region.polygon.points.size() < 3 ||
                    (region.has_z_range && region.z_max <= region.z_min + EPSILON))
                    continue;
                ArrangePolygon area            = fixed_area(bed_exclusion_arrange_polygon(region.polygon), "BedExclusionVolume");
                area.is_bed_exclusion          = true;
                area.bed_exclusion_extruder_id = shared ? -1 : extruder;
                area.height                    = std::max(0., region.z_max - region.z_min);
                area.z_min                     = region.z_min;
                area.z_max                     = region.z_max;
                area.has_z_range               = region.has_z_range;
                areas.push_back(std::move(area));
            }
            if (shared)
                break;
            ++extruder;
        }
    }

    const Pointfs &corners = config.option<ConfigOptionPoints>("bed_exclude_area")->values; // four for each area
    for (size_t first = 0; first + 4 <= corners.size(); first += 4) {
        const BoundingBoxf box(Pointfs(corners.begin() + first, corners.begin() + first + 4));
        areas.push_back(fixed_area(scaled(box).polygon(), "ExcludedRegion"));
    }
    return areas;
}

// The gap in millimetres that the objects keep by themselves. As arranged_object_gap().
static double own_gap(ArrangeParams params, ArrangePolygons placed, const DynamicPrintConfig &config)
{
    if (placed.empty())
        return 0.;
    arrangement::update_selected_items_inflation(placed, &config, params);
    coord_t smallest = placed.front().inflation;
    for (const ArrangePolygon &item : placed)
        smallest = std::min(smallest, item.inflation);
    return unscale<double>(smallest);
}

// The prime tower as the engine expects it before slicing. Nothing when the plate prints none.
static ArrangePolygons prime_tower(const Print &print, const DynamicPrintConfig &full_config, ArrangeParams &params, const ArrangePolygons &placed)
{
    const PrintConfig   &config = print.config();
    const WipeTowerData *tower  = core::printed_prime_tower(print);
    if (tower == nullptr)
        return {};
    double height = 0.;
    for (const ArrangePolygon &item : placed)
        height = std::max(height, item.height);
    const Polygon outline = estimate_wipe_tower_first_layer_outline(config, resolve_wipe_tower_type(config), tower->width, tower->depth, height);
    Polygons      grown   = offset(outline, scaled<float>(tower->brim_width));
    if (params.compacted_tower && !grown.empty()) {
        // It stays low, so the toolhead comes down next to it and needs room.
        const Polygons           base = offset(grown.front(), float(scale_(compacted_tower_footprint_padding(config, 0.))));
        const CompactedTowerZone zone = base.empty() ? CompactedTowerZone() : compacted_wipe_tower_zone(config, base.front());
        if (!zone.empty()) {
            const double clearance        = compacted_tower_arrange_clearance(placed, params, zone.body_radius);
            params.compacted_tower_growth = scaled<coord_t>(std::max(0., clearance - own_gap(params, placed, full_config)));
            grown                         = offset(zone.hull, float(params.compacted_tower_growth), jtRound, scale_(0.1));
        }
    }
    if (grown.empty())
        return {};
    Polygon &place = grown.front();
    place.rotate(Geometry::deg2rad(config.wipe_tower_rotation_angle.value));
    place.translate(Point::new_scale(config.wipe_tower_x.get_at(0), config.wipe_tower_y.get_at(0)));
    ArrangePolygon area = fixed_area(std::move(place), "WipeTower");
    area.is_wipe_tower  = true;
    return {std::move(area)};
}

// As init_arrange_params(). Belt printers and printers with several independent toolheads get no special treatment.
static ArrangeParams arrange_params(const Print &print, const sc_arrange_options &options)
{
    const PrintConfig &config      = print.config();
    const float        skirt       = std::get<0>(print.object_skirt_offset());
    ArrangeParams      params;
    params.clearance_height_to_rod = config.extruder_clearance_height_to_rod.value;
    params.clearance_height_to_lid = config.extruder_clearance_height_to_lid.value;
    params.clearance_dist_to_rod   = config.extruder_clearance_dist_to_rod.value;
    params.clearance_radius        = config.extruder_clearance_radius.value + skirt * 2;
    params.object_skirt_offset     = skirt;
    params.printable_height        = config.printable_height.value;
    params.nozzle_height           = config.nozzle_height.value;
    params.align_center            = config.best_object_pos.value;
    params.align_to_y_axis         = config.printer_structure.value == PrinterStructure::psI3;
    params.is_seq_print            = config.print_sequence.value == PrintSequence::ByObject;
    params.compacted_tower         = !params.is_seq_print && wipe_tower_sparse_layers_skipped(config);
    params.allow_rotations         = options.allow_rotate;
    params.min_obj_distance        = scaled<coord_t>(options.spacing);
    params.progressind             = [](unsigned, const std::string &) {};
    if (params.is_seq_print)
        params.bed_shrink_x = params.bed_shrink_y = BED_SHRINK_SEQ_PRINT;
    return params;
}

// The IDs of the objects for which there is no room.
static std::set<uint64_t> arrange(sc_project &project, const std::vector<ModelObject *> &objects, const sc_arrange_options &options)
{
    DynamicPrintConfig config = core::slicing_config(project);
    const bool         is_bbl = project.engine.presets.is_bbl_vendor();
    Print              print;
    print.is_BBL_printer() = is_bbl;
    Model model = project.model; // shares the meshes
    core::apply_with_layer_actions(print, model, config, project.plate.layer_actions);
    std::vector<const ModelInstance *> staying;
    for (const ModelInstance *instance : core::all_instances(project.model))
        if (std::find(objects.begin(), objects.end(), instance->get_object()) == objects.end())
            staying.push_back(instance);
    if (core::fit_prime_tower(print, config, staying))
        print.apply(model, config);
    ArrangeParams params = arrange_params(print, options);

    struct Item
    {
        ModelObject   *object;
        ModelInstance *instance;
        ArrangePolygon place;
    };
    std::vector<Item> moved, impossible; // the second ones cannot be printed
    ArrangePolygons   fixed;
    for (ModelObject *object : project.model.objects) {
        const bool moves = std::find(objects.begin(), objects.end(), object) != objects.end();
        for (ModelInstance *instance : object->instances) {
            ArrangePolygon place = get_instance_arrange_poly(instance, config);
            if (moves)
                (place.poly.area() < 0.001 || place.height > params.printable_height + EPSILON ? impossible : moved).push_back({object, instance, place});
            else
                fixed.push_back(std::move(place));
        }
    }

    ArrangePolygons places;
    for (const Item &item : moved)
        places.push_back(item.place);
    append(fixed, prime_tower(print, config, params, places));
    append(fixed, excluded_areas(config));
    if (is_bbl && config.opt_bool("scan_first_layer")) { // the strip where the printer measures itself
        fixed.push_back(fixed_area(scaled(BoundingBoxf(Vec2d(18., 0.), Vec2d(240., 15.))).polygon(), "NonpreferedRegion"));
        fixed.back().is_extrusion_cali_object = true;
    }
    arrangement::update_arrange_items(places, fixed, &config, params);
    params.excluded_regions = excluded_areas(config);
    for (ArrangePolygon &area : params.excluded_regions)
        area.inflation = scaled<coord_t>(1.);
    if (!places.empty())
        arrangement::arrange(places, fixed, arrangement::get_shrink_bedpts(&config, params), params);

    // The engine goes on with further plates when this one is full. They lie to the right of it, as in the desktop app.
    const double       stride = 1.2 * unscaled(get_extents(Polygon(get_bed_shape(config))).size().x());
    std::set<uint64_t> outside;
    int                plates = 1;
    const auto         move   = [&](const Item &item, const ArrangePolygon &place, int plate) {
        if (plate != 0)
            outside.insert(item.object->id().id);
        if (plate < 0) // too large for any plate
            return;
        plates = std::max(plates, plate + 1);
        // Turning it by nothing would still change its matrix a little.
        if (std::abs(place.rotation - item.place.rotation) > EPSILON)
            item.instance->set_rotation(Z, place.rotation);
        item.instance->set_offset(X, unscaled(place.translation.x()) + stride * plate);
        item.instance->set_offset(Y, unscaled(place.translation.y()));
        item.instance->arrange_order = place.itemid;
        item.object->invalidate_bounding_box();
    };
    for (size_t i = 0; i < moved.size(); ++i)
        move(moved[i], places[i], places[i].bed_idx);
    const int next = plates;
    for (const Item &item : impossible)
        move(item, item.place, next);
    return outside;
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_project_orient(sc_project *project, const uint64_t *object_ids, size_t count, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        if (count > 0)
            require(__func__, object_ids);
        std::vector<ModelObject *> objects = find_objects(*project, object_ids, count);
        const DynamicPrintConfig   config  = core::slicing_config(*project);
        orientation::OrientMeshs   items;
        for (auto object = objects.begin(); object != objects.end();) {
            items.push_back(orient_mesh(**object, config));
            if (items.back().mesh.empty()) { // the engine cannot take it
                items.pop_back();
                object = objects.erase(object);
            } else {
                ++object;
            }
        }
        orientation::orient(items, {}, orient_params());
        for (size_t i = 0; i < objects.size(); ++i)
            core::turn_object(*objects[i], items[i].rotation_matrix_vertical * items[i].rotation_matrix);
    });
}

sc_status sc_project_arrange(sc_project *project, const uint64_t *object_ids, size_t count, const sc_arrange_options *options,
                             char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        if (count > 0)
            require(__func__, object_ids);
        const sc_arrange_options wanted = options == nullptr ? sc_arrange_options{} : *options;
        if (!std::isfinite(wanted.spacing) || wanted.spacing < 0.)
            throw Error(SC_INVALID_ARGUMENT, "The spacing must be a number that is not below 0.");
        if (project->plate.calibration && project->plate.calibration->params.mode == CalibMode::Calib_PA_Pattern) // larger than its objects
            core::refuse_calibration(*project, "The patterns already have their places. Nothing can be arranged in");
        const std::vector<ModelObject *> objects = find_objects(*project, object_ids, count);
        *out = core::to_c_json({{"outside", objects.empty() ? std::set<uint64_t>() : arrange(*project, objects, wanted)}});
    });
}
