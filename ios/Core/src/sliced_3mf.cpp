// Writing the sliced plate as a 3MF, like Plater::export_gcode_3mf() and PartPlateList::store_to_3mf_structure() in the
// desktop app.
#include "sliced_3mf.hpp"
#include "export_3mf.hpp"
#include "result.hpp"

#include <libslic3r/Format/bbs_3mf.hpp>
#include <libslic3r/miniz_extension.hpp>

#include <boost/filesystem/fstream.hpp>
#include <boost/filesystem/operations.hpp>

#include <openssl/md5.h>

#include <algorithm>
#include <array>
#include <cstdio>

using namespace Slic3r;
namespace fs = boost::filesystem;
using core::Error;
using core::guard;
using core::require;
using nlohmann::json;

// In the 3MF. The engine has the same names, but not in a header.
static constexpr const char *GCODE_ENTRY    = "Metadata/plate_1.gcode";
static constexpr const char *CHECKSUM_ENTRY = "Metadata/plate_1.gcode.md5";

static const char *const NOT_WRITTEN = "The file for the printer could not be written. There may not be enough space.";

// Deletes a file or a folder at the end, if it is still there.
struct Temporary
{
    fs::path path;
    ~Temporary()
    {
        boost::system::error_code ignored;
        fs::remove_all(path, ignored);
    }
};

core::Sliced3mf::Sliced3mf(sc_engine &engine, const PlatePictures &pictures)
    : m_filament_ids(engine.presets.is_bbl_vendor() ? engine.resources_dir / "printers" / "bambu_filament_ids.json" : fs::path())
    , m_config(file_config(engine))
    , m_printer_model_id(printer_model_id(engine))
    , m_front(pictures.draw(SC_PICTURE_FRONT, PICTURE_SIZE_3MF, PICTURE_SIZE_3MF))
    , m_front_flat(pictures.draw(SC_PICTURE_FRONT_FLAT, PICTURE_SIZE_3MF, PICTURE_SIZE_3MF))
    , m_top(pictures.draw(SC_PICTURE_TOP, PICTURE_SIZE_3MF, PICTURE_SIZE_3MF))
    , m_top_flat(pictures.draw(SC_PICTURE_TOP_FLAT, PICTURE_SIZE_3MF, PICTURE_SIZE_3MF))
{
    // One for each extruder. The desktop app sets them when a person chooses a printer.
    std::vector<int> &nozzles = m_config.option<ConfigOptionEnumsGeneric>("nozzle_volume_type", true)->values;
    if (nozzles.size() != m_config.option<ConfigOptionFloats>("nozzle_diameter")->size())
        nozzles = m_config.option<ConfigOptionEnumsGeneric>("default_nozzle_volume_type", true)->values;
}

// As BBLPrinterAgent::from_orca_filament_id(). Printers of Bambu Lab only know the numbers of its own catalog.
static std::string find_printer_filament_id(const json &catalog, const std::string &id)
{
    const auto found = catalog.find(id);
    return found == catalog.end() ? id : found->at("bambu_id").get<std::string>();
}

static json read_catalog(const fs::path &path)
{
    if (path.empty())
        return json::object();
    fs::ifstream file(path);
    const json   catalog = json::parse(file, nullptr, false);
    if (!catalog.is_object() || !catalog.contains("filaments"))
        throw Error(SC_FILE_ERROR, "The list of filaments for the printer is missing or damaged.");
    return catalog["filaments"];
}

// As Plater::priv::generate_first_layer_bbox().
static PlateBBoxData find_first_layer(const Print &print, const GCodeProcessorResult &gcode)
{
    PlateBBoxData plate;
    plate.is_seq_print     = print.config().print_sequence == PrintSequence::ByObject;
    plate.first_extruder   = int(print.get_tool_ordering().first_extruder());
    plate.bed_type         = bed_type_to_gcode_string(print.config().curr_bed_type.value);
    plate.first_layer_time = gcode.initial_layer_time;
    plate.nozzle_diameter  = float(print.config().nozzle_diameter.get_at(size_t(plate.first_extruder)));

    BoundingBoxf all;
    const auto   add = [&](const BoundingBox &scaled_box, BBoxData data) {
        const auto box = unscaled(scaled_box);
        all.merge(box);
        data.bbox = {box.min.x(), box.min.y(), box.max.x(), box.max.y()};
        plate.bbox_objs.push_back(std::move(data));
    };
    BBoxData data = {};
    for (PrintObject *object : print.objects()) {
        const BoundingBox box = object->get_first_layer_bbox(data.area, data.layer_height, data.name);
        data.area *= float(SCALING_FACTOR * SCALING_FACTOR);
        data.id = int(object->id().id);
        add(box, data);
    }
    if (print.has_wipe_tower())
        if (const Points corners = print.first_layer_wipe_tower_corners(); corners.size() > 2) {
            data.name = "wipe_tower"; // the rest stays as it is for the last object, as in the desktop app
            data.id   = 1000;
            add(BoundingBox(corners[0], corners[2]), data);
        }
    plate.bbox_all = {all.min.x(), all.min.y(), all.max.x(), all.max.y()};
    return plate;
}

static std::vector<PlateMixedFilamentInfo> find_mixed_filaments(const Print &print, const GCodeProcessorResult &gcode)
{
    std::vector<PlateMixedFilamentInfo> mixed;
    const PrintConfig                  &config = print.config();
    for (unsigned int slot : gcode.used_mixed_filaments.empty() ? print.get_slice_used_mixed_filaments() : gcode.used_mixed_filaments)
        mixed.push_back({int(slot) + 1, config.filament_type.get_at(slot), config.filament_colour.get_at(slot),
                         config.filament_mixed_components.get_at(slot)});
    return mixed;
}

static PlateData describe_plate(const Model &model, const Print &print, GCodeProcessorResult &gcode)
{
    PlateData plate;
    plate.plate_index              = 0;
    plate.is_sliced_valid          = true;
    plate.filament_maps            = print.get_filament_maps();
    plate.config.option<ConfigOptionEnum<FilamentMapMode>>("filament_map_mode", true)->value = print.config().filament_map_mode.value;
    plate.config.option<ConfigOptionInts>("filament_map", true)->values        = plate.filament_maps;
    plate.config.option<ConfigOptionInts>("filament_volume_map", true)->values = print.get_filament_volume_maps();
    plate.gcode_prediction         = std::to_string(int(gcode.print_statistics.modes[size_t(PrintEstimatedStatistics::ETimeMode::Normal)].time));
    plate.toolpath_outside         = gcode.toolpath_outside;
    plate.timelapse_warning_code   = gcode.timelapse_warning_code;
    plate.is_label_object_enabled  = gcode.label_object_enabled;
    plate.limit_filament_maps      = gcode.limit_filament_maps;
    plate.layer_filaments          = gcode.layer_filaments;
    plate.filament_change_sequence = gcode.filament_change_sequence;
    plate.nozzle_change_sequence   = gcode.nozzle_change_sequence;
    plate.optimal_assignment       = gcode.optimal_assignment;
    plate.first_layer_time         = std::to_string(gcode.initial_layer_time);
    plate.is_support_used          = print.is_support_used();
    plate.mixed_filaments_info     = find_mixed_filaments(print, gcode);
    if (const double weight = print.print_statistics().total_weight; weight != 0.) {
        char text[32];
        std::snprintf(text, sizeof(text), "%.2f", weight);
        plate.gcode_weight = text;
    }
    plate.parse_filament_info(&gcode);
    for (size_t object = 0; object < model.objects.size(); ++object)
        for (size_t instance = 0; instance < model.objects[object]->instances.size(); ++instance)
            if (model.objects[object]->instances[instance]->is_printable())
                plate.objects_and_instances.emplace_back(int(object), int(instance));
    return plate;
}

void core::Sliced3mf::write_frame(const fs::path &path, Model &model, const Print &print, GCodeProcessorResult &gcode)
{
    PlateData     plate       = describe_plate(model, print, gcode);
    PlateBBoxData first_layer = find_first_layer(print, gcode);
    m_config.apply_only(print.full_print_config(), {"wipe_tower_x", "wipe_tower_y"}, true); // the slice can have moved it
    plate.printer_model_id    = m_printer_model_id;
    plate.nozzle_diameters    = m_config.option("nozzle_diameter")->serialize();

    const json  catalog = read_catalog(m_filament_ids);
    const auto &ids     = m_config.option<ConfigOptionStrings>("filament_ids", true)->values;
    const auto &colours = m_config.option<ConfigOptionStrings>("filament_colour", true)->values;
    for (FilamentInfo &filament : plate.slice_filaments_info) {
        const size_t slot = size_t(filament.id);
        std::string  shown_type;
        filament.type        = m_config.get_filament_type(shown_type, filament.id);
        filament.filament_id = slot < ids.size() ? find_printer_filament_id(catalog, ids[slot]) : "";
        filament.color       = slot < colours.size() ? colours[slot] : "#FFFFFF";
        first_layer.filament_ids.push_back(filament.id);
        first_layer.filament_colors.push_back(filament.color);
    }

    // The engine leaves the G-code out when there is no such file.
    const Temporary placeholder{path.string() + ".gcode"};
    if (!(fs::ofstream(placeholder.path) << "; replaced\n").flush())
        throw Error(SC_FILE_ERROR, NOT_WRITTEN);
    plate.gcode_file = placeholder.path.string();

    plate.plate_thumbnail = std::move(m_front);
    for (const auto &[picture, file] : {std::pair(&m_front_flat, &plate.no_light_thumbnail_file), std::pair(&m_top, &plate.top_file),
                                        std::pair(&m_top_flat, &plate.pick_file)})
        if (picture->is_valid())
            *file = "valid"; // the engine puts the name there

    StoreParams params;
    params.path                    = path.string();
    params.model                   = &model;
    params.plate_data_list         = {&plate};
    params.export_plate_idx        = 0;
    params.config                  = &m_config;
    params.thumbnail_data          = {&plate.plate_thumbnail};
    params.no_light_thumbnail_data = {&m_front_flat};
    params.top_thumbnail_data      = {&m_top};
    params.pick_thumbnail_data     = {&m_top_flat};
    params.id_bboxes               = {&first_layer};
    params.strategy = SaveStrategy::WithGcode | SaveStrategy::SkipModel | SaveStrategy::SplitModel | SaveStrategy::Zip64 | SaveStrategy::Silence |
                      SaveStrategy::SkipAuxiliary;
    // Where the engine writes first, and where it puts parts of the file.
    const Temporary unfinished{path.string() + ".tmp"}, parts{path.string() + ".parts"};
    model.set_backup_path(parts.path.string());
    const bool written = store_bbs_3mf(params);
    model.set_backup_path("detach");
    if (!written)
        throw Error(SC_FILE_ERROR, NOT_WRITTEN);
}

// --- Contract --------------------------------------------------------------------------------------------------------

namespace {

struct ZipReader
{
    explicit ZipReader(const fs::path &path)
    {
        if (!open_zip_reader(&zip, path.string()))
            throw Error(SC_FILE_ERROR, "A temporary file of this slice is gone or damaged. Slice again.");
    }
    ~ZipReader() { close_zip_reader(&zip); }
    mz_zip_archive zip = {};
};

struct ZipWriter
{
    explicit ZipWriter(const fs::path &path)
    {
        if (!open_zip_writer(&zip, path.string()))
            throw Error(SC_FILE_ERROR, NOT_WRITTEN);
    }
    ~ZipWriter() { close_zip_writer(&zip); }
    mz_zip_archive zip = {};
};

} // namespace

static std::string checksum(const fs::path &path)
{
    fs::ifstream file(path, std::ios::binary);
    MD5_CTX      context;
    MD5_Init(&context);
    std::vector<char> part(1 << 16);
    while (file.read(part.data(), std::streamsize(part.size())) || file.gcount() > 0)
        MD5_Update(&context, part.data(), CC_LONG(file.gcount()));
    if (!file.eof())
        throw Error(SC_FILE_ERROR, "The G-code of this slice cannot be read. Slice again.");
    std::array<unsigned char, 16> digest;
    MD5_Final(digest.data(), &context);
    std::string text;
    for (unsigned char byte : digest) {
        char digits[3];
        std::snprintf(digits, sizeof(digits), "%02X", byte);
        text += digits;
    }
    return text;
}

static void write_with_gcode(const sc_result &result, const fs::path &path)
{
    const std::string sum = checksum(result.gcode);
    ZipReader         frame(result.printer_file);
    ZipWriter         written(path);
    for (mz_uint i = 0; i < mz_zip_reader_get_num_files(&frame.zip); ++i) {
        mz_zip_archive_file_stat entry;
        bool                     good = mz_zip_reader_file_stat(&frame.zip, i, &entry);
        if (good && entry.m_filename == std::string(GCODE_ENTRY))
            good = mz_zip_writer_add_file(&written.zip, GCODE_ENTRY, result.gcode.c_str(), nullptr, 0, MZ_DEFAULT_LEVEL);
        else if (good && entry.m_filename == std::string(CHECKSUM_ENTRY))
            good = mz_zip_writer_add_mem(&written.zip, CHECKSUM_ENTRY, sum.data(), sum.size(), MZ_DEFAULT_LEVEL);
        else if (good)
            good = mz_zip_writer_add_from_zip_reader(&written.zip, &frame.zip, i);
        if (!good)
            throw Error(SC_FILE_ERROR, NOT_WRITTEN);
    }
    if (!mz_zip_writer_finalize_archive(&written.zip))
        throw Error(SC_FILE_ERROR, NOT_WRITTEN);
}

sc_status sc_result_export_3mf(const sc_result *result, const char *path, sc_error *error)
{
    return guard(error, SC_FILE_ERROR, [&] {
        require(__func__, result, path);
        if (const core::Failure &failure = result->printer_file_failure; failure.status != SC_OK)
            throw Error(failure.status, failure.message, failure.setting);
        const fs::path target = path;
        if (!fs::is_directory(target.parent_path()))
            throw Error(SC_FILE_ERROR, "The folder does not exist: " + target.parent_path().string());
        const Temporary partial{target.parent_path() / fs::unique_path(".%%%%%%%%.3mf")};
        write_with_gcode(*result, partial.path);
        fs::rename(partial.path, target);
    });
}
