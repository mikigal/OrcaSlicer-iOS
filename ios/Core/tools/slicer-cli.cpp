// Slices a model through the contract, the way the app does. Runs on the Mac and in the simulator.
#include <slicer_core.h>

#include <mach/mach.h>

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

static const char *USAGE = R"(Usage: slicer-cli --resources DIR --data DIR --vendor ID --printer NAME [options] MODEL...
       slicer-cli --resources DIR --data DIR --settings-from FILE [options] MODEL...
       slicer-cli --resources DIR --data DIR --vendor ID --printer NAME --calibration KIND [options]

  --settings-from FILE
                    select the presets, changed settings and plate type of a 3MF project; the other
                    options come on top. Its models are only used when it is a MODEL too.
  --process NAME    process preset; the printer's default when left out
  --filament NAME   filament preset; repeat it for more slots
  --output FILE     where to write the G-code
  --export-3mf FILE also save the project
  --export-sliced-3mf FILE
                    also write the sliced plate as a 3MF, which printers of Bambu Lab take
  --plate TYPE      plate type, for example "Textured PEI Plate"; the printer's default when left out
  --set KIND.KEY=VALUE
                    change a setting of the printer, the process or the first filament, for example
                    process.layer_height=0.28 or, for a list, 'filament.nozzle_temperature=["210","210"]'
  --position X,Y,Z  centre and height of the model on the plate; with --rotation X,Y,Z in degrees and
                    --scale X,Y,Z, where 1 is the original size. Only for a single object.
  --add-part TYPE=WHAT
                    add a part to the first object. TYPE is part, negative, modifier, supportBlocker or
                    supportEnforcer. WHAT is a file, or a shape with its size: cube:20,20,20, cylinder:20,20,
                    sphere:20, cone:20,20, disc:20,0.2, torus:20,5 or slab
  --add-range FROM,TO
                    add a range of layers to the first object
  --move X,Y,Z      the middle of the part that was added last
  --own KEY=VALUE   change a setting of the part or range that was added last; filament=1 is the second one.
                    These four, and the three below, happen in their order, after the position of the model
  --add-text TYPE=WORDS
                    put a text on the first object. TYPE is part, negative or modifier, or object for an
                    object of its own. \n begins a new line
  --add-svg TYPE=FILE
                    the same with a drawing
  --emboss KEY=VALUE
                    how the next texts and drawings look and where they go: at=X,Y,Z,NX,NY,NZ (a point on
                    the surface and where it points to), angle, distance, depth, follow=1, for a text
                    font=FILE, number, size, boldness, slant, letter-gap, line-gap, align, anchor and
                    per-letter=1, and for a drawing width and height
  --orient          turn the models to the side on which they print best, after the options above
  --arrange         spread the models over the plate, after --orient; with --spacing MM and --allow-rotate
  --list WHAT       print JSON and stop: the printer, filament or process presets, the settings of the
                    selected presets, the definitions of all settings, the calibrations, the plate, the objects
                    as they are placed, object-settings: those the first object and its first part can have,
                    emboss: what the texts and drawings in the objects were made of, or layer-actions: the
                    pauses, G-code and changes of the filament at layers
  --file-plate N    only the models of this plate of the 3MF projects; --list file-plates shows them
  --take-over       use what the 3MF projects say about their objects: settings, painting and places.
                    With --file-plate also the name and the settings of the plate, and its pauses, G-code and
                    changes of the filament at layers.
  --plate-name NAME the name of the plate
  --plate-set KEY=VALUE
                    change a setting of the plate alone, for example spiral_mode=1, or
                    'first_layer_print_sequence=["2","1"]'
  --next-plate      the models, --plate-name and --plate-set after this are for one more plate. Only
                    the first one is sliced; --export-3mf saves them all.
  --calibration KIND
                    make a test print instead of loading models; --list calibrations shows what there is
  --choose KEY=VALUE
                    a value for the test print, for example end=250 or 'speeds=["100","200"]'
  --quiet           do not print progress
)";

static void check(sc_status status, sc_error &error, const char *step)
{
    if (status == SC_OK)
        return;
    std::fprintf(stderr, "%s failed (%d): %s%s%s\n", step, status, error.message, error.setting_key ? " Setting: " : "",
                 error.setting_key ? error.setting_key : "");
    std::exit(1);
}

static std::string take(char *text)
{
    std::string copy = text;
    sc_string_free(text);
    return copy;
}

static sc_preset_kind kind_named(const std::string &name)
{
    if (name == "printer") return SC_PRESET_PRINTER;
    if (name == "filament") return SC_PRESET_FILAMENT;
    if (name == "process") return SC_PRESET_PROCESS;
    std::fprintf(stderr, "Unknown kind of preset: %s\n%s", name.c_str(), USAGE);
    std::exit(2);
}

// A value that is not a JSON array is a text.
static std::string as_json(const std::string &value)
{
    if (!value.empty() && value.front() == '[')
        return value;
    std::string text = "\"";
    for (const char c : value)
        if (c == '\n') text += "\\n";
        else if (c == '"' || c == '\\') text += std::string("\\") + c;
        else text += c;
    return text + "\"";
}

// KIND.KEY=VALUE
static void change(sc_engine *engine, const std::string &change, sc_error &error)
{
    const size_t dot = change.find('.'), equals = change.find('=');
    if (dot == std::string::npos || equals == std::string::npos || equals < dot) {
        std::fputs(USAGE, stderr);
        std::exit(2);
    }
    const std::string key = change.substr(dot + 1, equals - dot - 1), value = as_json(change.substr(equals + 1));
    check(sc_setting_set(engine, kind_named(change.substr(0, dot)), 0, key.c_str(), value.c_str(), &error), error, "Changing a setting");
}

static std::string objects(sc_project *project, sc_error &error)
{
    char *json = nullptr;
    check(sc_project_objects_json(project, &json, &error), error, "Reading the objects");
    return take(json);
}

// The number after `"key":` in compact JSON, or the one `index` places later in a list.
static double number(const std::string &json, const std::string &key, int index = 0)
{
    size_t at = json.find("\"" + key + "\":");
    if (at == std::string::npos)
        return 0;
    at += key.size() + 3;
    if (json[at] == '[')
        ++at;
    for (; index > 0; --index)
        at = json.find(',', at) + 1;
    return std::strtod(json.c_str() + at, nullptr);
}

// The objects without their parts and ranges of layers, whose keys have the same names.
static std::string without_parts(const std::string &json)
{
    std::string kept;
    int         depth   = 0;
    bool        in_text = false;
    for (size_t i = 0; i < json.size(); ++i) {
        const char c = json[i];
        if (in_text && c == '\\') {
            kept += depth < 2 ? json.substr(i, 2) : "";
            ++i;
            continue;
        }
        if (c == '"')
            in_text = !in_text;
        if (!in_text && c == '{')
            ++depth;
        if (depth < 2)
            kept += c;
        if (!in_text && c == '}')
            --depth;
    }
    return kept;
}

static std::vector<uint64_t> ids(const std::string &json)
{
    const std::string     objects = without_parts(json);
    std::vector<uint64_t> found;
    for (size_t at = objects.find("\"id\":"); at != std::string::npos; at = objects.find("\"id\":", at + 1))
        found.push_back(std::strtoull(objects.c_str() + at + 5, nullptr, 10));
    return found;
}

// Changes what the options say and keeps the rest.
static void place(sc_project *project, const std::string &position, const std::string &rotation, const std::string &scale, sc_error &error)
{
    const std::string           json  = without_parts(objects(project, error));
    const std::vector<uint64_t> found = ids(json);
    if (found.size() != 1) {
        std::fputs("--position, --rotation and --scale need a file with one object.\n", stderr);
        std::exit(2);
    }
    sc_placement placement;
    const auto   set = [&json](double (&values)[3], const char *key, const std::string &option) {
        for (int axis = 0; axis < 3; ++axis)
            values[axis] = number(json, key, axis);
        if (!option.empty() && std::sscanf(option.c_str(), "%lf,%lf,%lf", &values[0], &values[1], &values[2]) != 3) {
            std::fputs(USAGE, stderr);
            std::exit(2);
        }
    };
    set(placement.position, "position", position);
    set(placement.rotation, "rotation", rotation);
    set(placement.scale, "scale", scale);
    check(sc_project_object_place(project, found.front(), &placement, &error), error, "Placing the model");
}

static std::vector<double> numbers(const std::string &list)
{
    std::vector<double> found;
    size_t              at = 0;
    while (true) {
        found.push_back(std::strtod(list.c_str() + at, nullptr));
        at = list.find(',', at);
        if (at == std::string::npos)
            return found;
        ++at;
    }
}

[[noreturn]] static void misused()
{
    std::fputs(USAGE, stderr);
    std::exit(2);
}

// What --emboss says, and the font it names.
struct Look
{
    sc_emboss        emboss = {};
    sc_text          text   = {nullptr, 10, 0, 0, 0, 0, SC_TEXT_CENTER, SC_TEXT_MIDDLE, false};
    sc_surface_place place  = {};
    std::string      font;
    int32_t          number = 0;

    void set(const std::string &key, const std::string &value)
    {
        const double number_value = std::strtod(value.c_str(), nullptr);
        if (key == "at") {
            const std::vector<double> at = numbers(value);
            if (at.size() != 6)
                misused();
            std::copy(at.begin(), at.begin() + 3, place.point);
            std::copy(at.begin() + 3, at.end(), place.normal);
        } else if (key == "font") font = value;
        else if (key == "number") number = int32_t(number_value);
        else if (key == "angle") place.angle = number_value;
        else if (key == "distance") place.distance = number_value;
        else if (key == "depth") emboss.depth = number_value;
        else if (key == "follow") emboss.follow_surface = number_value != 0;
        else if (key == "width") emboss.width = number_value;
        else if (key == "height") emboss.height = number_value;
        else if (key == "size") text.size = number_value;
        else if (key == "boldness") text.boldness = number_value;
        else if (key == "slant") text.slant = number_value;
        else if (key == "letter-gap") text.letter_gap = int32_t(number_value);
        else if (key == "line-gap") text.line_gap = int32_t(number_value);
        else if (key == "align") text.align = sc_text_align(int(number_value));
        else if (key == "anchor") text.anchor = sc_text_anchor(int(number_value));
        else if (key == "per-letter") text.per_letter = number_value != 0;
        else misused();
    }

    // Returns the ID of the part.
    uint64_t add(sc_project *project, sc_emboss_target target, bool is_text, std::string what, sc_error &error) const
    {
        sc_emboss wanted = emboss;
        sc_text   words  = text;
        if (is_text) {
            for (size_t at = what.find("\\n"); at != std::string::npos; at = what.find("\\n", at))
                what.replace(at, 2, "\n");
            words.text  = what.c_str();
            wanted.text = &words;
            check(sc_font_open(font.c_str(), number, &wanted.font, &error), error, "Opening the font");
            if (wanted.depth == 0)
                wanted.depth = 1;
        } else {
            check(sc_drawing_open(what.c_str(), &wanted.drawing, &error), error, "Opening the drawing");
            char *json = nullptr;
            check(sc_drawing_json(wanted.drawing, &json, &error), error, "Reading the drawing");
            const std::string drawing = take(json);
            std::fprintf(stderr, "Drawing: %s\n", drawing.c_str());
            if (wanted.width == 0 || wanted.height == 0) {
                wanted.width  = ::number(drawing, "width");
                wanted.height = ::number(drawing, "height");
            }
            if (wanted.depth == 0)
                wanted.depth = 10;
        }
        target.place  = &place;
        uint64_t part = 0;
        check(sc_project_emboss(project, &wanted, &target, nullptr, nullptr, &part, &error), error, is_text ? "Adding a text" : "Adding a drawing");
        sc_font_destroy(wanted.font);
        sc_drawing_destroy(wanted.drawing);
        return part;
    }
};

// --add-part, --add-range, --move, --own and so on in their order.
static void edit(sc_project *project, const std::vector<std::pair<std::string, std::string>> &edits, sc_error &error)
{
    static const std::vector<std::string> TYPES  = {"part", "negative", "modifier", "supportBlocker", "supportEnforcer"};
    static const std::vector<std::string> SHAPES = {"cube", "cylinder", "sphere", "cone", "disc", "torus", "slab"}; // as in sc_shape
    const auto                            index  = [](const std::vector<std::string> &names, const std::string &name) {
        for (size_t i = 0; i < names.size(); ++i)
            if (names[i] == name)
                return int(i);
        return -1;
    };
    uint64_t object = 0, added = 0;
    Look     look;
    for (const auto &[option, value] : edits) {
        if (object == 0)
            object = ids(objects(project, error)).front();
        const size_t equals = value.find('=');
        if (option == "--add-part") {
            const int type = index(TYPES, value.substr(0, equals));
            if (type < 0 || equals == std::string::npos)
                misused();
            const std::string what  = value.substr(equals + 1);
            const size_t      colon = what.find(':');
            const int         shape = index(SHAPES, what.substr(0, colon));
            if (shape < 0) {
                check(sc_project_part_add_file(project, object, sc_part_type(type), what.c_str(), &added, &error), error, "Adding a file");
                continue;
            }
            std::vector<double> size = colon == std::string::npos ? std::vector<double>() : numbers(what.substr(colon + 1));
            const bool          own  = !size.empty();
            size.resize(3);
            check(sc_project_part_add_shape(project, object, sc_part_type(type), sc_shape(shape), own ? size.data() : nullptr, &added, &error), error, "Adding a shape");
        } else if (option == "--emboss" && equals != std::string::npos) {
            look.set(value.substr(0, equals), value.substr(equals + 1));
        } else if (option == "--add-text" || option == "--add-svg") {
            const std::string type = value.substr(0, equals);
            if (equals == std::string::npos || (type != "object" && index(TYPES, type) < 0))
                misused();
            const sc_emboss_target target = {type == "object" ? 0 : object, 0, type == "object" ? SC_PART_PRINTED : sc_part_type(index(TYPES, type)), nullptr};
            added = look.add(project, target, option == "--add-text", value.substr(equals + 1), error);
        } else if (option == "--add-range") {
            const std::vector<double> limits = numbers(value);
            if (limits.size() != 2)
                misused();
            check(sc_project_layer_range_add(project, object, limits[0], limits[1], &added, &error), error, "Adding a range");
        } else if (option == "--move") {
            const std::string json  = objects(project, error);
            const size_t      entry = json.find("\"id\":" + std::to_string(added) + ",\"matrix\"");
            if (numbers(value).size() != 3 || added == 0 || entry == std::string::npos)
                misused();
            const std::string part = json.substr(entry);
            sc_placement      placement;
            for (int axis = 0; axis < 3; ++axis) {
                placement.position[axis] = numbers(value)[size_t(axis)];
                placement.rotation[axis] = number(part, "rotation", axis);
                placement.scale[axis]    = number(part, "scale", axis);
            }
            check(sc_project_part_place(project, object, added, &placement, &error), error, "Moving a part");
        } else {
            if (added == 0 || equals == std::string::npos)
                misused();
            const std::string key = value.substr(0, equals), wanted = value.substr(equals + 1);
            if (key == "filament")
                check(sc_project_filament_set(project, object, added, std::atoi(wanted.c_str()), &error), error, "Choosing a filament");
            else
                check(sc_project_setting_set(project, object, added, key.c_str(), wanted.front() == '[' ? wanted.c_str() : ("\"" + wanted + "\"").c_str(), &error),
                      error, "Changing a setting of a part");
        }
    }
}

struct Plate
{
    std::string              name;
    std::vector<std::string> models, changes;
};

// `file_plate` is 0 for everything in the files.
static sc_project *make_project(sc_engine *engine, const Plate &plate, int32_t file_plate, bool take_over, sc_error &error)
{
    sc_project *project = nullptr;
    char       *json    = nullptr;
    check(sc_project_create(engine, &project, &error), error, "Creating a project");
    for (const std::string &model : plate.models)
        check(sc_project_add_file(project, model.c_str(), file_plate, &error), error, "Loading the model");
    if (take_over)
        for (const uint64_t id : ids(objects(project, error))) {
            check(sc_project_object_take_over(project, id, SC_FILE_SETTINGS | SC_FILE_PAINTING | SC_FILE_PLACES, &json, &error), error, "Reading what the file says");
            std::fprintf(stderr, "Object %llu: %s\n", static_cast<unsigned long long>(id), take(json).c_str());
        }
    if (take_over && file_plate != 0)
        for (const std::string &model : plate.models) {
            check(sc_project_plate_take_over(project, model.c_str(), file_plate, &json, &error), error, "Reading what the file says about the plate");
            std::fprintf(stderr, "Plate: %s\n", take(json).c_str());
        }
    if (!plate.name.empty())
        check(sc_project_name_set(project, plate.name.c_str(), &error), error, "Naming the plate");
    for (const std::string &change : plate.changes) {
        const size_t equals = std::min(change.find('='), change.size());
        check(sc_project_setting_set(project, 0, 0, change.substr(0, equals).c_str(), as_json(change.substr(std::min(equals + 1, change.size()))).c_str(), &error),
              error, "Changing a setting of the plate");
    }
    return project;
}

// `choices` are KEY=VALUE.
static sc_project *make_calibration(sc_engine *engine, const std::string &kind, const std::vector<std::string> &choices, sc_error &error)
{
    std::string values;
    for (const std::string &choice : choices) {
        const size_t equals = choice.find('=');
        if (equals == std::string::npos)
            misused();
        values += (values.empty() ? "{" : ",") + as_json(choice.substr(0, equals)) + ":" + as_json(choice.substr(equals + 1));
    }
    values += values.empty() ? "{}" : "}";
    sc_project *project = nullptr;
    char       *json    = nullptr;
    check(sc_calibration_check_json(engine, kind.c_str(), values.c_str(), &json, &error), error, "Checking the calibration");
    std::fprintf(stderr, "Checked: %s\n", take(json).c_str());
    check(sc_calibration_create(engine, kind.c_str(), values.c_str(), &project, &error), error, "Making the calibration");
    check(sc_project_calibration_json(project, &json, &error), error, "Reading the calibration");
    std::fprintf(stderr, "Calibration: %s\n", take(json).c_str());
    return project;
}

// A line for each text and drawing, in the order of the objects. In their JSON the keys are sorted.
static void print_embossed(sc_project *project, const std::string &json, sc_error &error)
{
    for (const uint64_t object : ids(json)) {
        const size_t parts = json.find("\"parts\":", json.find("\"id\":" + std::to_string(object) + ",\"instances\""));
        const size_t end   = json.find("\"instances\"", parts); // in the next object
        for (size_t at = json.find("\"emboss\":\"", parts); at < end; at = json.find("\"emboss\":\"", at + 1)) {
            char *text = nullptr;
            check(sc_project_part_emboss_json(project, object, uint64_t(number(json.substr(at), "id")), &text, &error), error, "Reading a text");
            std::puts(take(text).c_str());
        }
    }
}

static double megabytes(uint64_t bytes)
{
    return double(bytes) / 1e6;
}

// The value iOS compares with its limit when it decides to end an app.
static uint64_t peak_memory()
{
    task_vm_info_data_t    info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, reinterpret_cast<task_info_t>(&info), &count) != KERN_SUCCESS)
        return 0;
    return uint64_t(info.ledger_phys_footprint_peak);
}

struct Progress
{
    bool                    quiet = false;
    bool                    done  = false;
    std::mutex              mutex;
    std::condition_variable finished;
};

int main(int argc, char **argv)
{
    std::string              resources, data, vendor, printer, process, plate, output, list, position, rotation, scale, export_3mf, sliced_3mf, settings_from, calibration;
    std::vector<std::string> filaments, changes, choices;
    std::vector<Plate>       plates(1);
    std::vector<std::pair<std::string, std::string>> edits;
    Progress                 progress;
    bool                     orient = false, arrange = false, take_over = false;
    int32_t                  file_plate = 0;
    sc_arrange_options       arranging = {};
    for (int i = 1; i < argc; ++i) {
        const std::string option = argv[i];
        if (option == "--quiet") {
            progress.quiet = true;
            continue;
        }
        if (option == "--orient" || option == "--arrange" || option == "--allow-rotate" || option == "--take-over") {
            (option == "--orient" ? orient : option == "--arrange" ? arrange : option == "--take-over" ? take_over : arranging.allow_rotate) = true;
            continue;
        }
        if (option == "--next-plate") {
            plates.emplace_back();
            continue;
        }
        if (option.rfind("--", 0) != 0) {
            plates.back().models.push_back(option);
            continue;
        }
        if (i + 1 == argc) {
            std::fputs(USAGE, stderr);
            return 2;
        }
        const std::string value = argv[++i];
        if (option == "--resources") resources = value;
        else if (option == "--data") data = value;
        else if (option == "--vendor") vendor = value;
        else if (option == "--printer") printer = value;
        else if (option == "--process") process = value;
        else if (option == "--filament") filaments.push_back(value);
        else if (option == "--plate") plate = value;
        else if (option == "--set") changes.push_back(value);
        else if (option == "--plate-name") plates.back().name = value;
        else if (option == "--plate-set") plates.back().changes.push_back(value);
        else if (option == "--output") output = value;
        else if (option == "--list") list = value;
        else if (option == "--export-3mf") export_3mf = value;
        else if (option == "--export-sliced-3mf") sliced_3mf = value;
        else if (option == "--settings-from") settings_from = value;
        else if (option == "--calibration") calibration = value;
        else if (option == "--choose") choices.push_back(value);
        else if (option == "--position") position = value;
        else if (option == "--rotation") rotation = value;
        else if (option == "--scale") scale = value;
        else if (option == "--add-part" || option == "--add-range" || option == "--move" || option == "--own" || option == "--add-text" || option == "--add-svg" ||
                 option == "--emboss")
            edits.emplace_back(option, value);
        else if (option == "--file-plate") file_plate = std::atoi(value.c_str());
        else if (option == "--spacing") arranging.spacing = std::strtod(value.c_str(), nullptr);
        else {
            std::fprintf(stderr, "Unknown option %s\n%s", option.c_str(), USAGE);
            return 2;
        }
    }
    const std::vector<std::string> &models = plates.front().models;
    const bool of_models = list == "objects" || list == "object-settings" || list == "emboss" || list == "layer-actions" ||
                           list == "file-plates";
    if (resources.empty() || data.empty() || (settings_from.empty() && (vendor.empty() || printer.empty())) || (models.empty() && calibration.empty() && (list.empty() || of_models))) {
        std::fputs(USAGE, stderr);
        return 2;
    }

    using Clock        = std::chrono::steady_clock;
    const auto seconds = [](Clock::time_point since) { return std::chrono::duration<double>(Clock::now() - since).count(); };

    sc_error          error   = {};
    const auto        start   = Clock::now();
    const std::string temp    = data + "/temp";
    sc_engine_options options = {resources.c_str(), data.c_str(), temp.c_str()};
    sc_engine        *engine  = nullptr;
    check(sc_engine_create(&options, &engine, &error), error, "Starting the engine");
    const double start_time = seconds(start);

    char *json = nullptr;
    check(sc_vendors_json(engine, &json, &error), error, "Reading vendors");
    const std::string vendors   = take(json);
    const size_t      entry     = vendors.find("\"id\":\"" + vendor + "\"");
    const bool        installed = entry != std::string::npos && vendors.compare(vendors.find("\"installed\":", entry), 16, "\"installed\":true") == 0;
    const auto        install   = Clock::now();
    if (!installed && !vendor.empty())
        check(sc_vendor_install(engine, vendor.c_str(), &error), error, "Installing presets");
    const double install_time = seconds(install);

    if (!settings_from.empty()) {
        const auto reading = Clock::now();
        check(sc_file_settings_apply(engine, settings_from.c_str(), &json, &error), error, "Reading the settings of the project");
        std::fprintf(stderr, "Settings, %.2f s: %s\n", seconds(reading), take(json).c_str());
    }
    if (!printer.empty())
        check(sc_preset_select(engine, SC_PRESET_PRINTER, 0, printer.c_str(), &error), error, "Selecting the printer");
    if (!process.empty())
        check(sc_preset_select(engine, SC_PRESET_PROCESS, 0, process.c_str(), &error), error, "Selecting the process");
    for (size_t slot = 0; slot < filaments.size(); ++slot)
        check(sc_preset_select(engine, SC_PRESET_FILAMENT, int32_t(slot), filaments[slot].c_str(), &error), error, "Selecting a filament");
    for (const std::string &setting : changes)
        change(engine, setting, error);
    if (!plate.empty())
        check(sc_plate_type_select(engine, plate.c_str(), &error), error, "Choosing the plate type");
    if (!list.empty() && !of_models) {
        if (list == "definitions") {
            check(sc_setting_definitions_json(engine, &json, &error), error, "Reading the definitions");
            std::puts(take(json).c_str());
        } else if (list == "calibrations") {
            check(sc_calibrations_json(engine, &json, &error), error, "Listing the calibrations");
            std::puts(take(json).c_str());
        } else if (list == "plate") {
            check(sc_plate_json(engine, &json, &error), error, "Reading the plate");
            std::puts(take(json).c_str());
        } else if (list == "settings") {
            std::string all;
            for (const char *kind : {"printer", "filament", "process"}) {
                check(sc_settings_json(engine, kind_named(kind), 0, &json, &error), error, "Reading the settings");
                all += std::string(all.empty() ? "{" : ",") + "\"" + kind + "\":" + take(json);
            }
            std::puts((all + "}").c_str());
        } else {
            check(sc_presets_json(engine, kind_named(list), &json, &error), error, "Listing presets");
            std::puts(take(json).c_str());
        }
        sc_engine_destroy(engine);
        return 0;
    }
    check(sc_selection_json(engine, &json, &error), error, "Reading the selection");
    std::fprintf(stderr, "Selection: %s\n", take(json).c_str());

    if (list == "file-plates") {
        for (const std::string &model : models) {
            check(sc_file_plates_json(model.c_str(), &json, &error), error, "Reading the plates");
            std::puts(take(json).c_str());
        }
        sc_engine_destroy(engine);
        return 0;
    }
    const auto                load = Clock::now();
    std::vector<sc_project *> projects;
    for (const Plate &each : plates)
        projects.push_back(calibration.empty() ? make_project(engine, each, file_plate, take_over, error) : make_calibration(engine, calibration, choices, error));
    sc_project  *project   = projects.front();
    const double load_time = seconds(load);
    const auto   placing   = Clock::now();
    if (!position.empty() || !rotation.empty() || !scale.empty())
        place(project, position, rotation, scale, error);
    edit(project, edits, error);
    const double place_time = seconds(placing);
    if (orient) {
        const auto turning = Clock::now();
        for (sc_project *each : projects)
            check(sc_project_orient(each, nullptr, 0, &error), error, "Orienting");
        std::fprintf(stderr, "Oriented in %.2f s; peak memory %.0f MB\n", seconds(turning), megabytes(peak_memory()));
    }
    if (arrange) {
        const auto  spreading = Clock::now();
        std::string outside;
        for (sc_project *each : projects) {
            check(sc_project_arrange(each, nullptr, 0, &arranging, &json, &error), error, "Arranging");
            outside += " " + take(json);
        }
        std::fprintf(stderr, "Arranged in %.2f s:%s; peak memory %.0f MB\n", seconds(spreading), outside.c_str(), megabytes(peak_memory()));
    }
    if (of_models) {
        const std::string placed = objects(project, error);
        if (list == "objects") {
            std::puts(placed.c_str());
        } else if (list == "emboss") {
            print_embossed(project, placed, error);
        } else if (list == "layer-actions") {
            check(sc_project_layer_actions_json(project, &json, &error), error, "Reading what happens at the layers");
            std::puts(take(json).c_str());
        } else {
            const uint64_t object = ids(placed).front(), part = uint64_t(number(placed.substr(placed.find("\"parts\":")), "id"));
            check(sc_project_settings_json(project, object, 0, &json, &error), error, "Reading the settings of the object");
            const std::string of_object = take(json);
            check(sc_project_settings_json(project, object, part, &json, &error), error, "Reading the settings of the part");
            std::puts(("{\"object\":" + of_object + ",\"part\":" + take(json) + "}").c_str());
        }
        for (sc_project *each : projects)
            sc_project_destroy(each);
        sc_engine_destroy(engine);
        return 0;
    }
    std::fprintf(stderr, "Objects: %s\n", objects(project, error).c_str());
    if (!export_3mf.empty())
        check(projects.size() == 1 ? sc_project_export_3mf(project, export_3mf.c_str(), nullptr, &error) :
                                     sc_projects_export_3mf(projects.data(), projects.size(), export_3mf.c_str(), nullptr, &error), error, "Saving the project");

    const auto       slice = Clock::now();
    sc_job_callbacks callbacks;
    callbacks.context  = &progress;
    callbacks.progress = [](void *context, int32_t percent, const char *stage) {
        if (!static_cast<Progress *>(context)->quiet)
            std::fprintf(stderr, "%3d%% %s\n", percent, stage);
    };
    callbacks.finished = [](void *context, sc_status, const sc_error *) {
        Progress        &progress = *static_cast<Progress *>(context);
        std::scoped_lock lock(progress.mutex);
        progress.done = true;
        progress.finished.notify_one();
    };
    sc_job *job = nullptr;
    check(sc_slice_start(project, &callbacks, nullptr, &job, &error), error, "Starting the slice");
    {
        std::unique_lock lock(progress.mutex);
        progress.finished.wait(lock, [&progress] { return progress.done; });
    }
    sc_result *result = nullptr;
    check(sc_job_take_result(job, &result, &error), error, "Slicing");
    const double slice_time = seconds(slice);

    sc_preview preview;
    check(sc_result_preview(result, &preview, &error), error, "Reading the preview");
    check(sc_result_summary_json(result, &json, &error), error, "Reading the summary");
    std::puts(take(json).c_str());
    if (!output.empty())
        check(sc_result_export_gcode(result, output.c_str(), &error), error, "Writing the G-code");
    if (!sliced_3mf.empty()) {
        const auto writing = Clock::now();
        check(sc_result_export_3mf(result, sliced_3mf.c_str(), &error), error, "Writing the sliced plate");
        std::fprintf(stderr, "Wrote the sliced plate in %.2f s\n", seconds(writing));
    }

    std::fprintf(stderr, "Engine %.2f s, install %.2f s, load %.2f s, place %.3f s, slice %.2f s; %zu moves, %zu layers; peak memory %.0f MB\n",
                 start_time, install_time, load_time, place_time, slice_time, preview.move_count, preview.layer_count, megabytes(peak_memory()));

    sc_result_destroy(result);
    sc_job_destroy(job);
    for (sc_project *each : projects)
        sc_project_destroy(each);
    sc_engine_destroy(engine);
    return 0;
}
