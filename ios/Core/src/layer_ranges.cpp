// Ranges of layers with settings of their own, like "Height range modifier" in the desktop app: GUI_ObjectList.cpp and
// GUI_ObjectLayers.cpp.
#include "layer_ranges.hpp"
#include "engine.hpp"
#include "settings.hpp"

#include <libslic3r/PrintConfig.hpp>

#include <algorithm>
#include <cmath>
#include <iterator>
#include <utility>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::require;

using Ids = LayerRangeIds::mapped_type;

// --- IDs -------------------------------------------------------------------------------------------------------------

// Different from those of all objects and parts.
static uint64_t new_id()
{
    struct Numbered : ObjectBase
    {};
    return Numbered().id().id;
}

void core::update_layer_range_ids(sc_project &project)
{
    LayerRangeIds updated;
    for (const ModelObject *object : project.model.objects) {
        if (object->layer_config_ranges.empty())
            continue;
        const Ids &known = project.layer_range_ids[object->id().id];
        Ids       &ids   = updated[object->id().id];
        for (const auto &[limits, config] : object->layer_config_ranges) {
            const auto found = known.find(limits);
            ids.emplace(limits, found == known.end() ? new_id() : found->second);
        }
    }
    project.layer_range_ids = std::move(updated);
}

t_layer_config_ranges::value_type *core::find_layer_range(sc_project &project, ModelObject &object, uint64_t id)
{
    update_layer_range_ids(project);
    for (auto &range : object.layer_config_ranges)
        if (project.layer_range_ids.at(object.id().id).at(range.first) == id)
            return &range;
    return nullptr;
}

// --- Heights ---------------------------------------------------------------------------------------------------------

struct HeightLimits
{
    double least, most;
};

// Of all nozzles, as ConfigManipulation::check_layer_height().
static HeightLimits layer_height_limits(const DynamicPrintConfig &printer)
{
    HeightLimits limits = {INFINITY, 0.};
    for (int nozzle = 1; nozzle <= int(printer.option<ConfigOptionFloats>("nozzle_diameter")->size()); ++nozzle) {
        limits.least = std::min(limits.least, Slicing::min_layer_height_from_nozzle(printer, nozzle));
        limits.most  = std::max(limits.most, Slicing::max_layer_height_from_nozzle(printer, nozzle));
    }
    return limits;
}

static HeightLimits layer_height_limits(sc_engine &engine)
{
    return layer_height_limits(core::current_config(engine, SC_PRESET_PRINTER, 0));
}

static bool has(const HeightLimits &limits, double height) // false for NaN
{
    return height >= limits.least - EPSILON && height <= limits.most + EPSILON;
}

static std::string to_text(double number)
{
    return ConfigOptionFloat(std::round(number * 1000.) / 1000.).serialize();
}

void core::check_layer_height(sc_engine &engine, double height)
{
    const HeightLimits limits = layer_height_limits(engine);
    if (!has(limits, height))
        throw Error(SC_VALIDATION_ERROR,
                    "This printer can print layers of " + to_text(limits.least) + " to " + to_text(limits.most) + " mm, and not of " +
                        to_text(height) + " mm.", "layer_height");
}

std::vector<std::string> core::describe_unprintable_ranges(const DynamicPrintConfig &config, const ModelObject &object)
{
    const HeightLimits       limits = layer_height_limits(config);
    std::vector<std::string> texts;
    for (const auto &[range, own] : object.layer_config_ranges)
        if (const double height = own.opt_float("layer_height"); !has(limits, height))
            texts.push_back("\"" + object.name + "\" has layers of " + to_text(height) + " mm between " + to_text(range.first) + " and " +
                            to_text(range.second) + " mm. This printer can print layers of " + to_text(limits.least) + " to " +
                            to_text(limits.most) + " mm.");
    return texts;
}

double core::inherited_layer_height(sc_engine &engine, const ModelObject &object)
{
    const auto  *own    = dynamic_cast<const ConfigOptionFloat *>(object.config.option("layer_height"));
    const double height = own != nullptr ? own->value : core::current_config(engine, SC_PRESET_PROCESS, 0).opt_float("layer_height");
    // The engine would never reach the end of a range without a height. Anything else is up to the user, as for an object.
    return height > EPSILON ? height : layer_height_limits(engine).least;
}

// Fails for limits that a range of this object cannot have.
static void check_limits(sc_engine &engine, const ModelObject &object, const t_layer_height_range &limits)
{
    if (!core::is_usable({limits.first, limits.second, 0.}))
        throw Error(SC_INVALID_ARGUMENT, "The limits of a range must be heights in millimetres.");
    if (limits.first < 0.)
        throw Error(SC_INVALID_ARGUMENT, "A range cannot begin below the plate.");
    if (const double least = layer_height_limits(engine).least; !(limits.second > limits.first) || limits.second - limits.first < least - EPSILON)
        throw Error(SC_INVALID_ARGUMENT, "A range must end at least " + to_text(least) + " mm above its beginning.");
    if (object.layer_config_ranges.count(limits) != 0)
        throw Error(SC_INVALID_ARGUMENT, "The object \"" + object.name + "\" has a range from " + to_text(limits.first) + " to " +
                                             to_text(limits.second) + " mm already.");
}

// --- Changes ---------------------------------------------------------------------------------------------------------

using RangePosition = t_layer_config_ranges::iterator;

static RangePosition find_range(sc_project &project, ModelObject &object, uint64_t id)
{
    if (const auto *found = core::find_layer_range(project, object, id))
        return object.layer_config_ranges.find(found->first);
    throw Error(SC_INVALID_ARGUMENT, "The object \"" + object.name + "\" has no range of layers " + std::to_string(id) + ".");
}

// A new range has the layer height of its object, and nothing else of its own. See ObjectList::get_default_layer_config().
static uint64_t add_range(sc_project &project, ModelObject &object, const t_layer_height_range &limits)
{
    ModelConfig config;
    config.set_key_value("layer_height", new ConfigOptionFloat(core::inherited_layer_height(project.engine, object)));
    config.set_key_value("extruder", new ConfigOptionInt(0)); // the desktop app does not show a range without it
    object.layer_config_ranges.emplace(limits, std::move(config));
    core::update_layer_range_ids(project);
    return project.layer_range_ids.at(object.id().id).at(limits);
}

// The range keeps its ID and its settings. Cannot fail.
static void move_range(sc_project &project, ModelObject &object, RangePosition range, const t_layer_height_range &limits)
{
    Ids  &ids   = project.layer_range_ids.at(object.id().id);
    auto  id    = ids.extract(range->first);
    auto  moved = object.layer_config_ranges.extract(range);
    id.key() = moved.key() = limits;
    ids.insert(std::move(id));
    object.layer_config_ranges.insert(std::move(moved));
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_project_layer_range_add(sc_project *project, uint64_t object_id, double from, double to, uint64_t *range_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, range_id);
        ModelObject &object = core::find_object(*project, object_id);
        check_limits(project->engine, object, {from, to});
        *range_id = add_range(*project, object, {from, to});
    });
}

// As ObjectList::add_layer_range_after_current().
sc_status sc_project_layer_range_add_after(sc_project *project, uint64_t object_id, uint64_t after_id, uint64_t *range_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, range_id);
        ModelObject        &object = core::find_object(*project, object_id);
        const RangePosition range = find_range(*project, object, after_id), next = std::next(range);
        const double        end   = range->first.second;
        uint64_t            added = 0;
        if (next == object.layer_config_ranges.end()) {
            added = add_range(*project, object, {end, end + 2.});
        } else {
            const auto [from, to] = next->first;
            const double least    = layer_height_limits(project->engine).least;
            const double middle   = (from + to) / 2.;
            const bool   is_gap   = from - end > EPSILON;
            const auto   is_taken = [&object](const t_layer_height_range &limits) { return object.layer_config_ranges.count(limits) != 0; };
            if (is_gap && from - end >= least - EPSILON) {
                added = add_range(*project, object, {end, from}); // all of it
            } else if (!is_gap && from - end > -EPSILON && to - from >= 2. * least - EPSILON && !is_taken({end, middle}) && !is_taken({middle, to})) {
                added = add_range(*project, object, {end, middle}); // half of the next one
                move_range(*project, object, next, {middle, to});
            }
        }
        *range_id = added;
    });
}

sc_status sc_project_layer_range_move(sc_project *project, uint64_t object_id, uint64_t range_id, double from, double to, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        ModelObject               &object = core::find_object(*project, object_id);
        const RangePosition        range  = find_range(*project, object, range_id);
        const t_layer_height_range limits(from, to);
        if (limits == range->first)
            return;
        check_limits(project->engine, object, limits);
        move_range(*project, object, range, limits);
    });
}

sc_status sc_project_layer_range_remove(sc_project *project, uint64_t object_id, uint64_t range_id, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        ModelObject &object = core::find_object(*project, object_id);
        object.layer_config_ranges.erase(find_range(*project, object, range_id));
    });
}
