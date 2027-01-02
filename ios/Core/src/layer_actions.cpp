// See CustomGCode.hpp of the engine, and IMSlider.cpp and GUI_Preview.cpp of the desktop app, which takes out what is impossible
// when it shows a slice. Here it stays in the project, and only the slice goes without it.
#include "layer_actions.hpp"
#include "engine.hpp"
#include "file_objects.hpp"
#include "project.hpp"

#include <libslic3r/Model.hpp>
#include <libslic3r/Print.hpp>

#include <boost/property_tree/xml_parser.hpp>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <sstream>
#include <vector>

using namespace Slic3r;
using core::Error;
using core::guard;
using core::LayerActions;
using core::require;
using core::WarnAboutLayers;
using CustomGCode::Item;
using nlohmann::json;

using Items = std::vector<Item>;

// --- Warnings --------------------------------------------------------------------------------------------------------

static std::string describe(const Item &item)
{
    std::string text;
    switch (item.type) {
    case CustomGCode::PausePrint: text = "pause"; break;
    case CustomGCode::ToolChange: text = "change to filament " + std::to_string(item.extruder); break;
    case CustomGCode::Custom: text = "G-code"; break;
    case CustomGCode::Template: text = "template G-code"; break;
    case CustomGCode::ColorChange: text = "change of the colour by hand"; break;
    default: text = "something unknown"; break;
    }
    char height[32];
    std::snprintf(height, sizeof(height), "%g", item.print_z);
    return text + " at " + height + " mm";
}

static void warn_about(const WarnAboutLayers &warn, const std::string &reason, const Items &items, const std::string &setting = {})
{
    static constexpr size_t MOST = 5;
    if (items.empty() || !warn)
        return;
    std::string text = reason;
    for (size_t i = 0; i < std::min(items.size(), MOST); ++i)
        text += (i == 0 ? " " : ", ") + describe(items[i]);
    if (items.size() > MOST)
        text += ", and " + std::to_string(items.size() - MOST) + " more";
    warn(text + ".", setting);
}

// Takes out what is `unwanted`, and returns it. Asks once for each item, from the first to the last.
template<class Unwanted> static Items take_out(Items &items, Unwanted &&unwanted)
{
    Items kept, taken;
    for (Item &item : items) {
        Items &list = unwanted(item) ? taken : kept;
        list.push_back(std::move(item));
    }
    items = std::move(kept);
    return taken;
}

static bool changes_filament(const Item &item)
{
    return item.type == CustomGCode::ToolChange;
}

// --- Files -----------------------------------------------------------------------------------------------------------

// As _extract_custom_gcode_per_print_z_from_archive() in bbs_3mf.cpp, which reads the models too.
static Item read_item(const boost::property_tree::ptree &tree)
{
    Item item{tree.get<double>("<xmlattr>.top_z"), CustomGCode::Unknown, tree.get<int>("<xmlattr>.extruder"),
              tree.get<std::string>("<xmlattr>.color"), ""};
    if (const auto type = tree.get_child_optional("<xmlattr>.type")) {
        const int number = type->get_value<int>();
        if (number >= CustomGCode::ColorChange && number < CustomGCode::Unknown)
            item.type = CustomGCode::Type(number);
        item.extra = tree.get<std::string>("<xmlattr>.extra");
        return item;
    }
    const std::string gcode = tree.get<std::string>("<xmlattr>.gcode"); // from old versions
    item.type  = gcode == "M600"        ? CustomGCode::ColorChange :
                 gcode == "M601"        ? CustomGCode::PausePrint :
                 gcode == "tool_change" ? CustomGCode::ToolChange :
                                          CustomGCode::Custom;
    item.extra = item.type == CustomGCode::PausePrint ? item.color : item.type == CustomGCode::Custom ? gcode : "";
    return item;
}

LayerActions core::read_layer_actions(const std::string &path, int32_t plate)
{
    using boost::property_tree::ptree;
    LayerActions                     actions;
    const std::optional<std::string> text = read_3mf_entry(path, "Metadata/custom_gcode_per_layer.xml");
    if (!text || text->empty())
        return actions;
    const auto read = [&actions](const ptree &list) {
        for (const auto &[tag, item] : list)
            if (tag == "layer")
                actions.gcodes.push_back(read_item(item));
            else if (tag == "mode") {
                const std::string mode = item.get("<xmlattr>.value", "");
                actions.mode = mode == CustomGCode::SingleExtruderMode ? CustomGCode::SingleExtruder :
                               mode == CustomGCode::MultiAsSingleMode  ? CustomGCode::MultiAsSingle :
                                                                         CustomGCode::MultiExtruder;
            }
    };
    try {
        std::istringstream stream(*text);
        ptree              tree;
        read_xml(stream, tree);
        static const ptree EMPTY;
        const ptree       &plates = tree.get_child("custom_gcodes_per_layer", EMPTY);
        for (const auto &[tag, item] : plates)
            if (tag == "plate" && item.get("plate_info.<xmlattr>.id", 0) == plate)
                read(item);
        if (plates.count("plate") == 0 && plate == 1) // from before there were several
            read(plates);
    } catch (const boost::property_tree::ptree_error &) {
        throw Error(SC_FILE_ERROR, "The list of pauses in this file is damaged.");
    }
    return actions;
}

LayerActions core::usable_layer_actions(LayerActions actions, size_t filaments, const WarnAboutLayers &warn)
{
    Items &items = actions.gcodes;
    // The engine has no G-code for changes of the colour any more.
    warn_about(warn, "The file has something at layers that this app does not do. It is left out:",
               take_out(items, [](const Item &item) { return item.type == CustomGCode::ColorChange || item.type == CustomGCode::Unknown; }));
    warn_about(warn, "The file has something at layers that cannot be there. It is left out:", take_out(items, [](const Item &item) {
                   return !(std::isfinite(item.print_z) && item.print_z > 0) || (changes_filament(item) && item.extruder < 1);
               }));
    std::stable_sort(items.begin(), items.end());
    warn_about(warn, "The plate uses filaments of its file that are missing here. This is left out:",
               take_out(items, [filaments](const Item &item) { return changes_filament(item) && size_t(item.extruder) > filaments; }));
    if (warn && std::any_of(items.begin(), items.end(), [](const Item &item) { return item.type == CustomGCode::Custom; }))
        warn("The plate has G-code of its own at some layers in its file. The printer gets it as it is, so print it only when you trust the "
             "file.", "");
    if (std::any_of(items.begin(), items.end(), changes_filament))
        actions.mode = CustomGCode::MultiAsSingle; // without it, the engine would ignore them
    return items.empty() ? LayerActions() : actions;
}

// --- Filaments -------------------------------------------------------------------------------------------------------

void core::forget_filament(LayerActions &actions, const RemovedFilament &filament)
{
    const int removed = filament.slot + 1;
    take_out(actions.gcodes, [removed](const Item &item) { return changes_filament(item) && item.extruder == removed; });
    for (Item &item : actions.gcodes)
        if (changes_filament(item) && item.extruder > removed)
            --item.extruder;
}

void core::fit_filaments(LayerActions &actions, size_t count)
{
    take_out(actions.gcodes, [count](const Item &item) { return changes_filament(item) && size_t(item.extruder) > std::max<size_t>(count, 1); });
}

// --- Slicing ---------------------------------------------------------------------------------------------------------

void core::apply_with_layer_actions(Print &print, Model &model, const DynamicPrintConfig &config, const LayerActions &actions, const WarnAboutLayers &warn)
{
    if (actions.gcodes.empty()) {
        print.apply(model, config);
        return;
    }
    LayerActions &used = model.plates_custom_gcodes[model.curr_plate_index] = actions;
    print.apply(model, config);

    const PrintConfig &settings = print.config();
    Items             &items    = used.gcodes;
    if (settings.print_sequence == PrintSequence::ByObject)
        warn_about(warn, "The plate is printed object by object, so this does not happen:",
                   take_out(items, [](const Item &) { return true; }), "print_sequence");
    if (settings.filament_diameter.size() < 2)
        take_out(items, changes_filament); // to the filament it has anyway
    if (settings.spiral_mode)
        warn_about(warn, "A spiral vase is printed with one filament, so this does not happen:", take_out(items, changes_filament), "spiral_mode");
    if (print.object_extruders().size() > 1)
        warn_about(warn, "The objects are printed with several filaments, so this does not happen:", take_out(items, changes_filament));

    const auto without_gcode = [&](CustomGCode::Type type, const ConfigOptionString &gcode, const char *reason, const char *setting) {
        Items found;
        if (gcode.value.empty())
            std::copy_if(items.begin(), items.end(), std::back_inserter(found), [type](const Item &item) { return item.type == type; });
        warn_about(warn, reason, found, setting);
    };
    without_gcode(CustomGCode::PausePrint, settings.machine_pause_gcode,
                  "This printer has no G-code for a pause, so the print goes on without one:", "machine_pause_gcode");
    without_gcode(CustomGCode::Template, settings.template_custom_gcode,
                  "This printer has no template G-code, so nothing happens here:", "template_custom_gcode");
    if (items.size() != actions.gcodes.size())
        print.apply(model, config);
}

// As ToolOrdering::assign_custom_gcodes(), which says nothing about what it leaves out, and does what is above the print before the
// last layer. The desktop app takes that out.
bool core::forget_missing_layers(const Print &print, Model &model, const WarnAboutLayers &warn)
{
    const auto found = model.plates_custom_gcodes.find(model.curr_plate_index);
    if (found == model.plates_custom_gcodes.end() || found->second.gcodes.empty() || print.tool_ordering().empty())
        return false;
    Items              &items = found->second.gcodes;
    const size_t        count = items.size();
    std::vector<double> tops;
    for (const LayerTools &layer : print.tool_ordering())
        tops.push_back(layer.print_z);
    warn_about(warn, "There is no layer at this height, so this does not happen:",
               take_out(items, [&](const Item &item) { return item.print_z > tops.back() + EPSILON || item.print_z <= 0.5 * tops.front(); }));

    // Each one belongs to the layer with the nearest top. The highest one of a layer counts.
    const auto layer_of = [&tops](const Item &item) {
        size_t layer = 0;
        while (layer + 1 < tops.size() && item.print_z > 0.5 * (tops[layer] + tops[layer + 1]))
            ++layer;
        return layer;
    };
    std::vector<int> others(tops.size(), 0);
    for (const Item &item : items)
        if (!changes_filament(item))
            ++others[layer_of(item)];
    warn_about(warn, "Only one thing can happen at a layer, so this does not:",
               take_out(items, [&](const Item &item) { return !changes_filament(item) && --others[layer_of(item)] > 0; }));
    return items.size() != count;
}

// --- Contract --------------------------------------------------------------------------------------------------------

static const char *type_name(CustomGCode::Type type)
{
    switch (type) {
    case CustomGCode::PausePrint: return "pause";
    case CustomGCode::ToolChange: return "filament";
    case CustomGCode::Template: return "template";
    default: return "gcode";
    }
}

sc_status sc_project_layer_actions_json(sc_project *project, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        json list = json::array();
        for (const Item &item : project->plate.layer_actions.gcodes) {
            const bool has_text = item.type == CustomGCode::Custom || (item.type == CustomGCode::PausePrint && !item.extra.empty());
            list.push_back({{"height", item.print_z},
                            {"type", type_name(item.type)},
                            {"filament", changes_filament(item) ? json(item.extruder - 1) : json(nullptr)},
                            {"text", has_text ? json(item.extra) : json(nullptr)}});
        }
        *out = core::to_c_json(list);
    });
}

sc_status sc_project_layer_action_remove(sc_project *project, int32_t index, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project);
        Items &items = project->plate.layer_actions.gcodes;
        if (index < 0 || size_t(index) >= items.size())
            throw Error(SC_INVALID_ARGUMENT, "The plate has no pause or change with the number " + std::to_string(index) + ".");
        items.erase(items.begin() + index);
    });
}
