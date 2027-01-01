// The contract between the slicing core (C++) and the app (Swift).
//
// Owned by the core lane. A commit that changes this file also updates SC_CONTRACT_VERSION and MockEngine.
//
// Rules that hold for every function:
// - Strings are UTF-8. Lengths are in millimetres, times in seconds.
// - Functions that can fail return sc_status and, when `error` is not NULL, describe the failure there.
//   Release it with sc_error_clear(). On failure, output parameters are not written.
// - `char **` outputs are owned by the caller and released with sc_string_free().
// - Handles are released with their own destroy function. NULL is allowed there and does nothing.
// - Calls that use the same engine, including its projects, must not overlap. The app makes them from one actor.
//   Exceptions: sc_job_cancel(), and everything that only takes an sc_result, are safe from any thread.
// - JSON objects can gain keys without a new contract version. Ignore keys you do not know.
#ifndef SLICER_CORE_H
#define SLICER_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SC_CONTRACT_VERSION 1

// The version the library was built with. The app checks it against SC_CONTRACT_VERSION at launch.
int32_t sc_contract_version(void);

// Version of the slicing engine, for example "2.5.5". Static string.
const char *sc_engine_version(void);

// --- Errors ----------------------------------------------------------------------------------------------------------

typedef enum sc_status {
    SC_OK                 = 0,
    SC_INVALID_ARGUMENT   = 1,  // the caller passed something wrong; a bug in the app
    SC_FILE_ERROR         = 2,  // a file is missing, unreadable, not writable or damaged
    SC_UNSUPPORTED        = 3,  // the file or setting needs something this app does not do
    SC_PRESET_ERROR       = 4,  // a preset is missing, damaged or not compatible with the printer
    SC_VALIDATION_ERROR   = 5,  // the project cannot be printed with the current settings
    SC_SLICING_ERROR      = 6,  // the engine failed while slicing
    SC_CANCELED           = 7,
    SC_BUSY               = 8,  // not possible while a job runs
    SC_OUT_OF_MEMORY      = 9,
    SC_INTERNAL_ERROR     = 10, // unexpected; a bug in the core or the engine
} sc_status;

typedef struct sc_error {
    sc_status status;
    char     *message;     // for the user, in English; never NULL after a failure
    char     *setting_key; // the setting that causes the problem, for example "layer_height"; can be NULL
} sc_error;

void sc_error_clear(sc_error *error);
void sc_string_free(char *string);

// --- Engine ----------------------------------------------------------------------------------------------------------

// Presets and everything shared by projects. The engine keeps global state, so only one can exist at a time.
typedef struct sc_engine sc_engine;

typedef struct sc_engine_options {
    const char *resources_dir; // upstream's resources folder, read-only
    const char *data_dir;      // installed and user presets; created when missing
    const char *temp_dir;      // sliced files; created when missing
} sc_engine_options;

sc_status sc_engine_create(const sc_engine_options *options, sc_engine **engine, sc_error *error);

// Destroy all projects, jobs and results first.
void sc_engine_destroy(sc_engine *engine);

// --- Presets ---------------------------------------------------------------------------------------------------------

typedef enum sc_preset_kind {
    SC_PRESET_PRINTER  = 0,
    SC_PRESET_FILAMENT = 1,
    SC_PRESET_PROCESS  = 2,
} sc_preset_kind;

// Every vendor in the resources folder, installed or not:
// [{"id": "BBL", "name": "Bambulab", "installed": true}]
// An installed vendor whose presets cannot be read also has "error": "...". Installing it again repairs it.
sc_status sc_vendors_json(sc_engine *engine, char **json, sc_error *error);

// Makes a vendor's presets available now and after the next launch. Installing it again updates it.
sc_status sc_vendor_install(sc_engine *engine, const char *vendor_id, sc_error *error);

// All presets of one kind. Filaments and processes say whether they fit the selected printer:
// [{"name": "...", "vendor": "BBL", "system": true, "compatible": true, "selected": false}]
// Printers also have "model" and "nozzle": {"model": "Bambu Lab X1 Carbon", "nozzle": "0.4"}
sc_status sc_presets_json(sc_engine *engine, sc_preset_kind kind, char **json, sc_error *error);

// `slot` is the filament slot, starting at 0. Use 0 for printers and processes. A filament for the slot after the last
// one adds a slot; slots cannot be removed yet.
// Choosing a printer also replaces a filament or process that does not fit it. Read the selection again afterwards.
// A filament or process that does not fit the printer is refused with SC_PRESET_ERROR.
// The selection is not remembered between launches yet.
sc_status sc_preset_select(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *name, sc_error *error);

// {"printer": "...", "process": "...", "filaments": ["..."]}
sc_status sc_selection_json(sc_engine *engine, char **json, sc_error *error);

// The build plate of the selected printer, in plate coordinates:
// {"shape": [[0, 0], [256, 0], [256, 256], [0, 256]], "exclude": [[0, 0], [18, 0], [18, 28], [0, 28]], "height": 250}
sc_status sc_plate_json(sc_engine *engine, char **json, sc_error *error);

// --- Project ---------------------------------------------------------------------------------------------------------

// Models on one plate. Slicing uses the engine's selected presets.
typedef struct sc_project sc_project;

sc_status sc_project_create(sc_engine *engine, sc_project **project, sc_error *error);
void      sc_project_destroy(sc_project *project);

// Adds the objects of an STL, OBJ, 3MF or STEP file and puts them together in the middle of the plate.
// Only geometry is read for now: settings stored in a 3MF file are ignored.
sc_status sc_project_add_file(sc_project *project, const char *path, sc_error *error);

// [{"id": 12, "name": "cube", "instances": 1, "triangles": 12, "size": [20, 20, 20]}]
sc_status sc_project_objects_json(sc_project *project, char **json, sc_error *error);

sc_status sc_project_remove_object(sc_project *project, uint64_t object_id, sc_error *error);

// Triangles of one object as it stands on the plate (first instance), for display.
typedef struct sc_mesh {
    float    *positions; // x, y, z for each vertex
    uint32_t *indices;   // three for each triangle
    size_t    vertex_count;
    size_t    index_count;
} sc_mesh;

sc_status sc_project_object_mesh(sc_project *project, uint64_t object_id, sc_mesh *mesh, sc_error *error);
void      sc_mesh_clear(sc_mesh *mesh);

// --- Slicing ---------------------------------------------------------------------------------------------------------

typedef struct sc_job    sc_job;
typedef struct sc_result sc_result;

typedef struct sc_job_callbacks {
    void *context;
    // Both are called on the core's own threads. Return quickly and do not call the core from them.
    void (*progress)(void *context, int32_t percent, const char *stage); // percent never goes down
    // Called exactly once. `error` is NULL on success and only valid during the call.
    void (*finished)(void *context, sc_status status, const sc_error *error);
} sc_job_callbacks;

// Starts slicing the plate in the background. The project and the selection are copied, so both can change meanwhile.
// One job can run at a time; a second one gets SC_BUSY.
// Settings that cannot be printed, an empty plate and objects that do not fit on it are reported through `finished` as
// SC_VALIDATION_ERROR. When this function itself fails, `finished` is not called.
sc_status sc_slice_start(sc_project *project, const sc_job_callbacks *callbacks, sc_job **job, sc_error *error);

// Returns at once. The job then finishes with SC_CANCELED, or with SC_OK if it was already done.
void sc_job_cancel(sc_job *job);

// Waits for the job to finish, then returns its result. Can be called once.
sc_status sc_job_take_result(sc_job *job, sc_result **result, sc_error *error);

// Cancels the job if it still runs and waits for it.
void sc_job_destroy(sc_job *job);

// --- Result ----------------------------------------------------------------------------------------------------------

// Sliced G-code. It stays valid when the project or the job is gone.
void sc_result_destroy(sc_result *result);

// {"time": 1234.5, "layers": 100, "filaments": [{"slot": 0, "length": 1520.4, "weight": 4.5}],
//  "warnings": [{"text": "...", "setting": "layer_height", "blocking": false}], "filename": "cube_PLA_20m34s.gcode"}
// "setting" can be null. A blocking warning means the G-code must not be printed, for example because it leaves the plate.
sc_status sc_result_summary_json(const sc_result *result, char **json, sc_error *error);

// Writes the G-code to `path`, replacing an existing file only when the new one is complete.
sc_status sc_result_export_gcode(const sc_result *result, const char *path, sc_error *error);

typedef enum sc_move {
    SC_MOVE_TRAVEL  = 0,
    SC_MOVE_EXTRUDE = 1,
    SC_MOVE_WIPE    = 2,
    SC_MOVE_RETRACT = 3, // the four below happen at a point and draw no line
    SC_MOVE_UNRETRACT = 4,
    SC_MOVE_SEAM    = 5,
    SC_MOVE_OTHER   = 6, // tool change, colour change, pause, custom G-code
} sc_move;

typedef enum sc_role {
    SC_ROLE_NONE                 = 0,
    SC_ROLE_INNER_WALL           = 1,
    SC_ROLE_OUTER_WALL           = 2,
    SC_ROLE_OVERHANG_WALL        = 3,
    SC_ROLE_SPARSE_INFILL        = 4,
    SC_ROLE_SOLID_INFILL         = 5,
    SC_ROLE_TOP_SURFACE          = 6,
    SC_ROLE_BOTTOM_SURFACE       = 7,
    SC_ROLE_IRONING              = 8,
    SC_ROLE_BRIDGE               = 9,
    SC_ROLE_INTERNAL_BRIDGE      = 10,
    SC_ROLE_GAP_INFILL           = 11,
    SC_ROLE_SKIRT                = 12,
    SC_ROLE_BRIM                 = 13,
    SC_ROLE_SUPPORT              = 14,
    SC_ROLE_SUPPORT_INTERFACE    = 15,
    SC_ROLE_SUPPORT_TRANSITION   = 16,
    SC_ROLE_PRIME_TOWER          = 17,
    SC_ROLE_CUSTOM               = 18,
} sc_role;

// One G-code move, 32 bytes. It starts where the previous one ends. The first one is always a travel and draws nothing.
typedef struct sc_preview_move {
    float    x, y, z;       // end of the move, in plate coordinates
    float    width, height; // of the extruded line; 0 when nothing is extruded
    float    feedrate;      // mm/s
    uint32_t layer;         // index into the layers
    uint8_t  move;          // sc_move
    uint8_t  role;          // sc_role
    uint8_t  filament;      // slot
    uint8_t  reserved;
} sc_preview_move;

typedef struct sc_preview_layer {
    float    z;          // top of the layer
    float    time;       // printing time of this layer
    uint32_t first_move; // its moves end where the next layer begins
    uint32_t move_count;
} sc_preview_layer;

// Points into the result, without a copy. Valid until sc_result_destroy().
// `moves` starts on a memory page and its memory fills whole pages, so Metal can use it directly.
typedef struct sc_preview {
    const sc_preview_move  *moves;
    const sc_preview_layer *layers;
    size_t                  move_count;
    size_t                  layer_count;
} sc_preview;

sc_status sc_result_preview(const sc_result *result, sc_preview *preview, sc_error *error);

#ifdef __cplusplus
}
#endif

#endif // SLICER_CORE_H
