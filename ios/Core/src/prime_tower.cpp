#include "prime_tower.hpp"
#include "plate_settings.hpp"

#include <libslic3r/ClipperUtils.hpp>
#include <libslic3r/FilamentMixer.hpp>
#include <libslic3r/GCode/WipeTower.hpp>
#include <libslic3r/GCode/WipeTowerEstimate.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/Tesselate.hpp>

#include <algorithm>
#include <cmath>
#include <numeric>
#include <optional>

using namespace Slic3r;

// The part of the plate that all extruders reach.
static Polygon shared_area(const DynamicPrintConfig &config)
{
    const Pointfs             &shape = config.option<ConfigOptionPoints>("printable_area")->values;
    const std::vector<Pointfs> areas = config.option<ConfigOptionPointsGroups>("extruder_printable_area")->values;
    const Polygon              area  = areas.empty() ? Polygon() : get_shared_poly(areas, shape);
    return area.points.empty() ? Polygon::new_scale(shape) : area;
}

// Puts the prime tower near the back of the selected printer's plate, with room for all selected filaments and at least for
// two. As PartPlateList::set_default_wipe_tower_pos_for_plate() in the desktop app.
void core::place_prime_tower(sc_engine &engine)
{
    PresetBundle      &presets = engine.presets;
    DynamicPrintConfig config  = core::slicing_config(engine);

    const auto *structure = config.option<ConfigOptionEnum<PrinterStructure>>("printer_structure");
    const bool  i3        = structure != nullptr && structure->value == PrinterStructure::psI3;
    Vec2d       place(i3 ? 0. : 165., 250.);
    if (presets.printers.get_edited_preset().get_printer_type(&presets) == "N9")
        place.y() = 160.;

    std::vector<unsigned int> filaments(std::max<size_t>(presets.filament_presets.size(), 2));
    std::iota(filaments.begin(), filaments.end(), 0);
    if (presets.filament_presets.size() == 1) {
        // Nothing is purged between one filament and itself, so many printers would get a tower that is too small for two.
        // These are the volumes the engine gives a second filament.
        const std::vector<double> &purge  = config.option<ConfigOptionFloats>("flush_volumes_vector")->values;
        std::vector<double>       &matrix = config.option<ConfigOptionFloats>("flush_volumes_matrix")->values;
        const double               volume = purge.size() < 2 ? 280. : purge[0] + purge[1];
        const size_t               nozzles = matrix.size();
        matrix.clear();
        for (size_t i = 0; i < nozzles; ++i)
            matrix.insert(matrix.end(), {0., volume, volume, 0.});
    }
    const WipeTowerFootprint tower = estimate_wipe_tower_footprint(config, resolve_wipe_tower_type(config), filaments,
                                                                   config.opt_float("layer_height"), 0.);
    const Vec2d              size(tower.width, tower.depth);
    const double             margin = WIPE_TOWER_AUTO_MARGIN + tower.brim_width;

    BoundingBoxf plate(config.option<ConfigOptionPoints>("printable_area")->values);
    for (const Pointfs &area : config.option<ConfigOptionPointsGroups>("extruder_printable_area")->values) {
        const BoundingBoxf box(area);
        plate.min = plate.min.x() >= box.min.x() ? plate.min : box.min;
        plate.max = plate.max.x() <= box.max.x() ? plate.max : box.max;
    }
    if (place.x() + size.x() + margin > plate.max.x())
        place.x() = plate.max.x() - size.x() - margin;
    else
        place.x() = std::max(place.x(), plate.min.x() + margin);
    if (place.y() + size.y() + margin > plate.max.y())
        place.y() = plate.max.y() - size.y() - margin;
    else
        place.y() = std::max(place.y(), margin);

    // Round plates have no corners.
    const Vec2d corner = place + size;
    place += WipeTower::move_box_inside_polygon(BoundingBox(Point::new_scale(place), Point::new_scale(corner)), {shared_area(config)},
                                                scaled<coord_t>(margin)).cast<double>();

    presets.project_config.option<ConfigOptionFloats>("wipe_tower_x")->values = {place.x()};
    presets.project_config.option<ConfigOptionFloats>("wipe_tower_y")->values = {place.y()};
    forget_tower_places(engine);
}

const WipeTowerData *core::printed_prime_tower(const Print &print)
{
    const PrintConfig &config    = print.config();
    const int          filaments = int(print.extruders(true).size());
    if (!print.has_wipe_tower() || filaments == 0 ||
        !prime_tower_is_printed(config, config.print_sequence.value, filaments, int(print.num_object_instances()),
                                has_any_mixed_filament(config.filament_is_mixed.values)))
        return nullptr;
    const WipeTowerData &tower = print.wipe_tower_data(filaments);
    return tower.depth > 0. ? &tower : nullptr;
}

std::vector<const ModelInstance *> core::all_instances(const Model &model)
{
    std::vector<const ModelInstance *> instances;
    for (const ModelObject *object : model.objects)
        instances.insert(instances.end(), object->instances.begin(), object->instances.end());
    return instances;
}

// As PartPlate::wipe_tower_obstacles().
static Polygons outlines_with_brim(const std::vector<const ModelInstance *> &instances, const DynamicPrintConfig &config)
{
    Polygons outlines;
    for (const ModelInstance *instance : instances) {
        const ModelObject &object = *instance->get_object();
        const Polygon      hull   = object.convex_hull_2d(instance->get_matrix());
        if (!instance->printable || hull.size() < 3)
            continue;
        const auto find = [&](const char *key) {
            const ConfigOption *own = object.config.option(key);
            return own != nullptr ? own : config.option(key);
        };
        const double brim = find("brim_type")->getInt() == int(btNoBrim) ? 0. : find("brim_width")->getFloat();
        append(outlines, offset(hull, scaled<float>(brim + WIPE_TOWER_MARGIN)));
    }
    return outlines;
}

// The part of the plate where the engine accepts a tower.
static ExPolygon usable_area(const PrintConfig &config, const Polygon &plate)
{
    Polygons excluded;
    for (const BedExcludeRegion &region : get_bed_excluded_regions(config))
        if (!region.has_z_range)
            excluded.push_back(region.polygon);
    if (config.enable_wrapping_detection.value)
        excluded.push_back(Polygon::new_scale(config.wrapping_exclude_area.values));
    ExPolygons areas = diff_ex(Polygons{plate}, union_(excluded));
    if (areas.empty())
        return {};
    return *std::max_element(areas.begin(), areas.end(), [](const ExPolygon &a, const ExPolygon &b) { return a.area() < b.area(); });
}

// What is in the box around the area, but not in the area or too close to its edge. In triangles, because the engine takes
// obstacles as convex. Empty for a rectangle.
static Polygons gaps(const ExPolygon &area, double margin)
{
    BoundingBox box = get_extents(area);
    box.offset(-scaled<coord_t>(margin));
    Polygons triangles;
    if (box.min.x() >= box.max.x() || box.min.y() >= box.max.y())
        return triangles;
    const std::vector<Vec2d> corners = triangulate_expolygons_2d(diff_ex(Polygons{box.polygon()}, offset_ex(area, -scaled<float>(margin))));
    for (size_t i = 0; i + 2 < corners.size(); i += 3)
        triangles.push_back({Point::new_scale(corners[i]), Point::new_scale(corners[i + 1]), Point::new_scale(corners[i + 2])});
    return triangles;
}

// As PartPlate::estimate_wipe_tower_polygon(), with which the desktop app corrects the place whenever it draws the plate.
// That one takes no account of a tower that is turned, of plates that are not rectangles, and of areas the printer cannot
// use. And it leaves a tower close to the edge that was up to 5 mm beyond it, because people drag it there.
bool core::fit_prime_tower(const Print &print, DynamicPrintConfig &config, const std::vector<const ModelInstance *> &objects)
{
    const WipeTowerData *tower = printed_prime_tower(print);
    if (tower == nullptr || print.config().belt_printer.value)
        return false;
    double height = 0.;
    for (const PrintObject *object : print.objects())
        height = std::max(height, unscaled(object->size().z()));

    // A cone can be wider than the tower. Like the brim, its widest side counts for all.
    const BoundingBox cone = get_extents(estimate_wipe_tower_first_layer_outline(config, resolve_wipe_tower_type(config), tower->width, tower->depth, height));
    const double      brim = tower->brim_width + std::max({0., unscaled(cone.max.x()) - tower->width, unscaled(cone.max.y()) - tower->depth,
                                                           -unscaled(cone.min.x()), -unscaled(cone.min.y())});
    Polygon           outline = BoundingBox(Point::new_scale(-brim, -brim), Point::new_scale(tower->width + brim, tower->depth + brim)).polygon();
    outline.rotate(Geometry::deg2rad(print.config().wipe_tower_rotation_angle.value));

    const ExPolygon area = usable_area(print.config(), shared_area(config));
    if (area.empty())
        return false;
    // The places that keep the tower this far from the edges.
    const BoundingBox plate = get_extents(area), reach = get_extents(outline);
    const auto        places = [&](double margin) {
        const Point edge = Point::new_scale(margin, margin);
        return BoundingBox(plate.min - reach.min + edge, plate.max - reach.max - edge);
    };
    BoundingBox allowed = places(WIPE_TOWER_MARGIN), good = places(WIPE_TOWER_AUTO_MARGIN);

    std::vector<double> &x      = config.option<ConfigOptionFloats>("wipe_tower_x")->values;
    std::vector<double> &y      = config.option<ConfigOptionFloats>("wipe_tower_y")->values;
    const Point          stored = Point::new_scale(x.front(), y.front());
    Point                place  = stored;
    for (int axis = 0; axis < 2; ++axis) {
        allowed.max[axis] = std::max(allowed.min[axis], allowed.max[axis]); // the plate can be too small
        if (good.min[axis] > good.max[axis]) {
            good.min[axis] = allowed.min[axis];
            good.max[axis] = allowed.max[axis];
        }
        const coord_t rounding = scaled<coord_t>(0.01); // the desktop app stores places at the very edge with few digits
        if (stored[axis] < allowed.min[axis] - rounding || stored[axis] > allowed.max[axis] + rounding)
            place[axis] = std::clamp(stored[axis], good.min[axis], good.max[axis]);
    }

    const auto nearest = [&](const BoundingBox &bounds, double margin, const Polygons &taken, const Point &target) {
        Polygons blocked = gaps(area, margin);
        append(blocked, taken);
        return nearest_clear_wipe_tower_anchor(bounds, outline, blocked, target);
    };
    const BoundingBox here(place, place);
    if (place == stored && nearest(here, WIPE_TOWER_MARGIN, {}, place))
        return false;
    const Polygons taken = outlines_with_brim(objects, config);
    if (!nearest(here, WIPE_TOWER_MARGIN, taken, place)) {
        std::optional<Point> clear = nearest(good, WIPE_TOWER_AUTO_MARGIN, taken, stored);
        if (!clear)
            clear = nearest(allowed, WIPE_TOWER_MARGIN, taken, stored);
        if (clear)
            place = *clear; // otherwise it stands on an object, and the slice has a warning
    }
    if (place == stored)
        return false;
    x = {unscaled(place.x())};
    y = {unscaled(place.y())};
    return true;
}
