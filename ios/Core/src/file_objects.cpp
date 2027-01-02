// The plates of a 3MF project, and what it says about its objects: settings, filaments, painting and places. The engine reads all
// of it. Here it is kept apart until someone wants it, because it only makes sense with the settings of the project.
#include "file_objects.hpp"
#include "emboss.hpp"
#include "engine.hpp"
#include "object_settings.hpp"
#include "settings.hpp"

#include <libslic3r/BuildVolume.hpp>
#include <libslic3r/Format/STEP.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/algorithm/string/predicate.hpp>
#include <boost/filesystem/operations.hpp>
#include <boost/property_tree/xml_parser.hpp>

#include <algorithm>
#include <cmath>
#include <map>
#include <sstream>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Error;
using core::FileObject;
using core::guard;
using core::require;
using core::Scope;
using nlohmann::json;

// --- Plates ----------------------------------------------------------------------------------------------------------

struct FilePlate
{
    int                      number = 0;
    std::string              name;
    std::vector<std::string> objects; // the name of each copy
    core::FilePlateData      data;
};

// The engine only finds the plates while it reads the models, which takes long for large ones.
static std::vector<FilePlate> read_plates(const std::string &path)
{
    using boost::property_tree::ptree;
    const std::optional<std::string> text = core::read_3mf_entry(path, "Metadata/model_settings.config");
    std::vector<FilePlate>           plates;
    if (!text || text->empty())
        return plates;
    ptree tree;
    try {
        std::istringstream stream(*text);
        read_xml(stream, tree);
    } catch (const boost::property_tree::ptree_error &) {
        throw Error(SC_FILE_ERROR, "The list of plates in this file is damaged.");
    }
    const auto find = [](const ptree &item, const char *key) {
        for (const auto &[tag, data] : item)
            if (tag == "metadata" && data.get("<xmlattr>.key", "") == key)
                return data.get("<xmlattr>.value", "");
        return std::string();
    };
    static const ptree                 EMPTY;
    const ptree                       &config = tree.get_child("config", EMPTY);
    std::map<std::string, std::string> names;
    for (const auto &[tag, item] : config)
        if (tag == "object")
            names[item.get("<xmlattr>.id", "")] = find(item, "name");
    for (const auto &[tag, item] : config) {
        if (tag != "plate")
            continue;
        FilePlate plate{std::atoi(find(item, "plater_id").c_str()), find(item, "plater_name")};
        for (const auto &[inner_tag, copy] : item)
            if (inner_tag == "metadata")
                plate.data.emplace(copy.get("<xmlattr>.key", ""), copy.get("<xmlattr>.value", ""));
            else if (inner_tag == "model_instance")
                if (const auto object = names.find(find(copy, "object_id")); object != names.end())
                    plate.objects.push_back(object->second);
        plates.push_back(std::move(plate));
    }
    std::sort(plates.begin(), plates.end(), [](const FilePlate &a, const FilePlate &b) { return a.number < b.number; });
    return plates;
}

// Where the desktop app puts the plates of a project, as PartPlateList::compute_shape_position(): in rows, with a gap of a fifth
// of their size.
struct PlateLayout
{
    PlateLayout(const Pointfs &shape, size_t count)
        : middle(core::plate_center(shape)), count(int(std::max<size_t>(count, 1))), columns(int(std::ceil(std::sqrt(double(this->count)))))
    {
        const Vec2d size = BoundingBoxf(shape).size();
        pitch            = Vec2d(std::floor(size.x() + EPSILON), std::floor(size.y() + EPSILON)) * 1.2; // the app keeps whole millimetres
    }
    Vec2d middle_of(int number) const
    {
        return middle + Vec2d((number - 1) % columns * pitch.x(), -((number - 1) / columns) * pitch.y());
    }
    int nearest(const Vec2d &point) const
    {
        int best = 1;
        for (int number = 2; number <= count; ++number)
            if ((point - middle_of(number)).squaredNorm() < (point - middle_of(best)).squaredNorm())
                best = number;
        return best;
    }
    Vec2d middle, pitch;
    int   count, columns;
};

Vec2d core::plate_offset(const Pointfs &shape, size_t count, int number)
{
    const PlateLayout layout(shape, count);
    return layout.middle_of(number) - layout.middle;
}

// Pauses, and changes of the filament at a height.
static bool has_gcode_at_layers(const std::string &path, int plate)
{
    using boost::property_tree::ptree;
    const std::optional<std::string> text = core::read_3mf_entry(path, "Metadata/custom_gcode_per_layer.xml");
    if (!text || text->empty())
        return false;
    ptree tree;
    try {
        std::istringstream stream(*text);
        read_xml(stream, tree);
    } catch (const boost::property_tree::ptree_error &) {
        throw Error(SC_FILE_ERROR, "The list of pauses in this file is damaged.");
    }
    static const ptree EMPTY;
    for (const auto &[tag, item] : tree.get_child("custom_gcodes_per_layer", EMPTY))
        if (tag == "plate" && item.get("plate_info.<xmlattr>.id", 0) == plate && item.count("layer") != 0)
            return true;
    return false;
}

// --- Reading ---------------------------------------------------------------------------------------------------------

// How finely curved STEP surfaces become triangles; the desktop app's defaults.
static constexpr double STEP_LINEAR_DEFLECTION  = 0.003;
static constexpr double STEP_ANGULAR_DEFLECTION = 0.5;

static std::string type_of(const std::string &path)
{
    return boost::algorithm::to_lower_copy(fs::path(path).extension().string());
}

Model core::read_model(const std::string &path, int32_t plate, ConfigSubstitutionContext &replaced)
{
    if (!fs::is_regular_file(path))
        throw Error(SC_FILE_ERROR, "The file does not exist: " + path);
    if (plate != 0) { // the engine would read everything
        const std::vector<FilePlate> plates = read_plates(path);
        const auto found = std::find_if(plates.begin(), plates.end(), [plate](const FilePlate &item) { return item.number == plate; });
        if (found == plates.end())
            throw Error(SC_INVALID_ARGUMENT, "The file has no plate " + std::to_string(plate) + ".");
        if (found->objects.empty())
            throw Error(SC_FILE_ERROR, "There is nothing on plate " + std::to_string(plate) + " of this file.");
    }

    const std::string type = type_of(path);
    if (type == ".step" || type == ".stp")
        return Model::read_from_step(path, LoadStrategy::Default, nullptr, nullptr, nullptr, STEP_LINEAR_DEFLECTION,
                                     STEP_ANGULAR_DEFLECTION, false);
    if (type == ".3mf") {
        Model loaded = Model::read_from_file(path, nullptr, &replaced, LoadStrategy::LoadModel, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr,
                                             nullptr, plate);
        core::clean_emboss(loaded);
        return loaded;
    }
    if (type == ".stl" || type == ".obj")
        return Model::read_from_file(path, nullptr, nullptr, LoadStrategy::Default);
    throw Error(SC_UNSUPPORTED, "Files of the type \"" + type + "\" cannot be opened.");
}

// Overrides and painting refer to presets and filaments of the project the file came from.
static void keep_geometry_only(ModelObject &object)
{
    object.config.reset();
    object.layer_config_ranges.clear();
    object.auto_drop = true; // the desktop app can switch it off to let an object float
    for (ModelVolume *volume : object.volumes) {
        volume->config.reset();
        volume->supported_facets.reset();
        volume->seam_facets.reset();
        volume->mmu_segmentation_facets.reset();
        volume->fuzzy_skin_facets.reset();
    }
}

static void warn(json &warnings, const std::string &text, const std::string &setting = {})
{
    json warning = {{"text", text}, {"setting", setting.empty() ? json(nullptr) : json(setting)}};
    if (std::find(warnings.begin(), warnings.end(), warning) == warnings.end())
        warnings.push_back(std::move(warning));
}

// Leaves out what sc_project_setting_set() would refuse: the app could not show it, and a wrong value can crash the engine.
static void keep_good_settings(ModelConfig &config, Scope scope, const std::string &name, json &warnings)
{
    for (const std::string &key : config.get().keys()) {
        if (key == "extruder")
            continue;
        const ConfigOption &option = *config.option(key);
        if (core::own_settings(scope).count(key) == 0) {
            static const std::set<std::string> USED = [] {
                const t_config_option_keys object = PrintObjectConfig().keys(), part = PrintRegionConfig().keys();
                std::set<std::string>      keys(object.begin(), object.end());
                keys.insert(part.begin(), part.end());
                return keys;
            }();
            if (scope == Scope::Object && USED.count(key))
                warn(warnings, "\"" + name + "\" has the setting \"" + key + "\", which this app does not have for objects.", key);
            config.erase(key);
            continue;
        }
        try {
            const bool empty = !option.is_scalar() && static_cast<const ConfigOptionVectorBase &>(option).empty();
            if (empty || option.is_nil())
                config.erase(key);
            else
                config.set_key_value(key, core::parse_override(key, core::value_json(option)).release());
        } catch (const Error &error) {
            warn(warnings, "\"" + name + "\": " + error.what() + " The value of the process is used.", key);
            config.erase(key);
        }
    }
}

static void keep_good_settings(ModelObject &object, const ConfigSubstitutionContext &replaced, json &warnings)
{
    const auto check = [&](ModelConfig &config, Scope scope) {
        for (const ConfigSubstitution &item : replaced.substitutions)
            if (config.has(item.opt_def->opt_key))
                warn(warnings, "\"" + object.name + "\": this app does not know the value \"" + item.old_value + "\" of \"" + item.opt_def->label +
                                   "\" and uses \"" + item.new_value->serialize() + "\".", item.opt_def->opt_key);
        keep_good_settings(config, scope, object.name, warnings);
    };
    check(object.config, Scope::Object);
    for (ModelVolume *part : object.volumes)
        check(part->config, Scope::Part);
    for (auto layers = object.layer_config_ranges.begin(); layers != object.layer_config_ranges.end();) {
        check(layers->second, Scope::Layers);
        // The engine needs the height of the layers. Without a usable one it would never reach the top.
        const auto *height = layers->second.get().option<ConfigOptionFloat>("layer_height");
        const bool  usable = height != nullptr && height->value > 0.01 && layers->first.first < layers->first.second;
        if (!usable)
            warn(warnings, "\"" + object.name + "\" has settings for a range of layers that cannot be used.", "layer_height");
        layers = usable ? std::next(layers) : object.layer_config_ranges.erase(layers);
    }
}

// Copies of an object can stand on several plates, but the engine always reads all of them.
static void keep_copies_on_plate(ModelObject &object, const PlateLayout &layout, int plate)
{
    std::vector<size_t> others;
    for (size_t i = 0; i < object.instances.size(); ++i)
        if (layout.nearest(to_2d(object.instance_bounding_box(i).center())) != plate)
            others.push_back(i);
    if (others.size() < object.instances.size())
        for (auto i = others.rbegin(); i != others.rend(); ++i)
            object.delete_instance(*i);
}

std::vector<FileObject> core::split_off_settings(sc_engine &engine, const std::string &path, int32_t plate, Model &loaded,
                                                 const ConfigSubstitutionContext &replaced)
{
    std::vector<FileObject> files;
    if (type_of(path) == ".3mf") {
        std::optional<PlateLayout> layout;
        try {
            if (const std::optional<Pointfs> shape = file_plate_shape(engine, path); shape && shape->size() > 2)
                layout.emplace(*shape, read_plates(path).size());
        } catch (const Error &) {} // settings that cannot be read do not keep the models from opening
        for (ModelObject *object : loaded.objects) {
            if (layout && plate != 0)
                keep_copies_on_plate(*object, *layout, plate);
            object->sort_volumes(true); // so that the parts stay in this order
            FileObject  &file = files.emplace_back();
            ModelObject &copy = *file.model.add_object(*object);
            keep_good_settings(copy, replaced, file.warnings);
            file.has_places = layout && !copy.instances.empty() && has_usable_coordinates(file.model);
            if (file.has_places)
                for (ModelInstance *instance : copy.instances)
                    instance->set_offset(instance->get_offset() - to_3d(layout->middle_of(std::max(plate, 1)), 0.));
        }
    }
    for (ModelObject *object : loaded.objects)
        keep_geometry_only(*object);
    return files;
}

// --- Taking over -----------------------------------------------------------------------------------------------------

// NULL when the object has other parts by now.
static const ModelObject *find_file(const sc_project &project, const ModelObject &object)
{
    const auto found = project.files.find(object.id().id);
    if (found == project.files.end())
        return nullptr;
    const ModelObject &file = *found->second->model.objects.front();
    return std::equal(object.volumes.begin(), object.volumes.end(), file.volumes.begin(), file.volumes.end(),
                      [](const ModelVolume *a, const ModelVolume *b) { return a->get_mesh_shared_ptr() == b->get_mesh_shared_ptr(); }) ?
               &file :
               nullptr;
}

static bool is_painted(const ModelVolume &part)
{
    return !part.supported_facets.empty() || !part.seam_facets.empty() || !part.mmu_segmentation_facets.empty() || !part.fuzzy_skin_facets.empty();
}

static uint32_t find_content(const sc_project &project, const ModelObject &object)
{
    const ModelObject *file    = find_file(project, object);
    uint32_t           content = 0;
    if (file == nullptr)
        return content;
    const auto has_own = [](const ModelConfig &config, int filament) { // the engine adds the number of the filament anyway
        return config.size() > size_t(config.has("extruder")) || (config.has("extruder") && config.extruder() != filament);
    };
    if (!file->layer_config_ranges.empty() || has_own(file->config, 1) ||
        std::any_of(file->volumes.begin(), file->volumes.end(), [&](const ModelVolume *part) { return has_own(part->config, file->config.extruder()); }))
        content |= SC_FILE_SETTINGS;
    if (std::any_of(file->volumes.begin(), file->volumes.end(), [](const ModelVolume *part) { return is_painted(*part); }))
        content |= SC_FILE_PAINTING;
    if (project.files.at(object.id().id)->has_places)
        content |= SC_FILE_PLACES;
    return content;
}

json core::describe_file(const sc_project &project, const ModelObject &object)
{
    const uint32_t content = find_content(project, object);
    json           names   = json::array();
    for (const auto &[part, name] : {std::pair(SC_FILE_SETTINGS, "settings"), std::pair(SC_FILE_PAINTING, "painting"), std::pair(SC_FILE_PLACES, "places")})
        if (content & part)
            names.push_back(name);
    return names;
}

static void take_settings(ModelObject &object, const ModelObject &file)
{
    object.config.assign_config(file.config.get());
    object.layer_config_ranges = file.layer_config_ranges;
    for (size_t i = 0; i < object.volumes.size(); ++i)
        object.volumes[i]->config.assign_config(file.volumes[i]->config.get());
}

static void take_painting(ModelObject &object, const ModelObject &file)
{
    for (size_t i = 0; i < object.volumes.size(); ++i) {
        ModelVolume       &part = *object.volumes[i];
        const ModelVolume &read = *file.volumes[i];
        part.supported_facets.assign(read.supported_facets);
        part.seam_facets.assign(read.seam_facets);
        part.mmu_segmentation_facets.assign(read.mmu_segmentation_facets);
        part.fuzzy_skin_facets.assign(read.fuzzy_skin_facets);
    }
}

static void take_places(ModelObject &object, const ModelObject &file, const Vec2d &middle)
{
    for (size_t i = 0; i < std::min(object.instances.size(), file.instances.size()); ++i) {
        object.instances[i]->set_transformation(file.instances[i]->get_transformation());
        object.instances[i]->set_offset(object.instances[i]->get_offset() + to_3d(middle, 0.));
    }
    object.auto_drop = file.auto_drop;
    object.invalidate_bounding_box();
    object.ensure_on_bed(true); // as Plater::priv::load_model_objects() for a project
}

// --- Contract --------------------------------------------------------------------------------------------------------

sc_status sc_file_plates_json(const char *path, char **out, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, path, out);
        json plates = json::array();
        for (const FilePlate &plate : read_plates(path))
            plates.push_back({{"number", plate.number}, {"name", plate.name}, {"objects", plate.objects}, {"settings", core::settings_in_file(plate.data)}});
        *out = core::to_c_json(plates);
    });
}

sc_status sc_project_plate_take_over(sc_project *project, const char *path, int32_t plate, char **out, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, project, path, out);
        const std::vector<FilePlate> plates = read_plates(path);
        const auto found = std::find_if(plates.begin(), plates.end(), [plate](const FilePlate &item) { return item.number == plate; });
        if (found == plates.end())
            throw Error(SC_INVALID_ARGUMENT, "The file has no plate " + std::to_string(plate) + ".");
        const std::optional<Vec2d> tower    = core::file_tower_place(project->engine, path, plate);
        const bool                 pauses   = has_gcode_at_layers(path, plate);
        json                       warnings = core::take_over(*project, found->name, found->data);
        if (pauses)
            warn(warnings, "The plate has pauses or changes of the filament at some layers in its file. This app does not read them.");
        if (tower) {
            project->plate.config.set_key_value("wipe_tower_x", new ConfigOptionFloats{tower->x()});
            project->plate.config.set_key_value("wipe_tower_y", new ConfigOptionFloats{tower->y()});
        }
        *out = core::to_c_json({{"warnings", std::move(warnings)}});
    });
}

sc_status sc_project_object_take_over(sc_project *project, uint64_t object_id, uint32_t what, char **out, sc_error *error)
{
    return guard(error, SC_INTERNAL_ERROR, [&] {
        require(__func__, project, out);
        if ((what & ~uint32_t(SC_FILE_SETTINGS | SC_FILE_PAINTING | SC_FILE_PLACES)) != 0)
            throw Error(SC_INVALID_ARGUMENT, "There is nothing with the number " + std::to_string(what) + " to take over.");
        ModelObject   &object   = core::find_object(*project, object_id);
        const uint32_t content  = find_content(*project, object) & what;
        json           warnings = json::array();
        if (content != 0) {
            const ModelObject &file = *find_file(*project, object);
            if (content & SC_FILE_SETTINGS) {
                take_settings(object, file);
                warnings = project->files.at(object_id)->warnings;
            }
            if (content & SC_FILE_PAINTING)
                take_painting(object, file);
            if (content & SC_FILE_PLACES)
                take_places(object, file, core::plate_center(project->engine.presets.printers.get_edited_preset().config.option<ConfigOptionPoints>("printable_area")->values));

            const size_t count = std::max<size_t>(project->engine.presets.filament_presets.size(), 1);
            if (const int last = core::last_filament(object); last > int(count))
                warn(warnings, "\"" + object.name + "\" uses filament " + std::to_string(last) + " of its file, which is missing here. " +
                                   "Another filament is used instead.");
            core::fit_filaments(object, count);
        }
        *out = core::to_c_json({{"warnings", std::move(warnings)}});
    });
}
