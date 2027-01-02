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

#define SC_CONTRACT_VERSION 23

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
// Presets with "system": false belong to the user. They have no "vendor", but a "parent", the preset they are based on. It is
// null for one that stands alone, which only another program can have made. Such a printer can have "attached":
// {"filaments": ["..."], "processes": []}, the presets made for it alone.
sc_status sc_presets_json(sc_engine *engine, sc_preset_kind kind, char **json, sc_error *error);

// `slot` is the filament slot, starting at 0. Use 0 for printers and processes. A filament for the slot after the last
// one adds a slot.
// Choosing a printer also replaces a filament or process that does not fit it. Read the selection again afterwards.
// A preset that is no longer selected loses its changed settings. Save them before with sc_preset_save().
// A filament or process that does not fit the printer is refused with SC_PRESET_ERROR.
// The selection is not remembered between launches yet.
sc_status sc_preset_select(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *name, sc_error *error);

// Removes a filament slot; the later ones move up. A printer needs at least one, or one for each of its tools.
// As in the desktop app, objects and parts printed with this filament get the first one, and what is painted with it loses its
// paint. Settings that name it, like "support_filament", name none in the process, and objects and parts lose them.
sc_status sc_filament_remove(sc_engine *engine, int32_t slot, sc_error *error);

// {"printer": "...", "process": "...", "filaments": ["..."]}
sc_status sc_selection_json(sc_engine *engine, char **json, sc_error *error);

// The build plate of the selected printer, in plate coordinates:
// {"shape": [[0, 0], [256, 0], [256, 256], [0, 256]], "exclude": [[0, 0], [18, 0], [18, 28], [0, 28]], "height": 250,
//  "type": "Cool Plate", "types": [{"type": "Cool Plate", "label": "Smooth Cool Plate"}]}
// "type" is the kind of plate on the bed. Filaments have a bed temperature for each. "types" are the kinds to choose
// from, as in the desktop app. It is empty when the printer has no choice.
sc_status sc_plate_json(sc_engine *engine, char **json, sc_error *error);

// Chooses one of "types" for the next slices. Until the app ends, each printer keeps its choice.
// Not every filament fits every type. Slicing tells: it fails with SC_VALIDATION_ERROR on a printer of Bambu Lab, and
// the result has a warning on others.
sc_status sc_plate_type_select(sc_engine *engine, const char *type, sc_error *error);

// --- Settings --------------------------------------------------------------------------------------------------------

// A value is the text the engine writes to preset files: "0.2", "1" for true, "15%", "gyroid". Numbers always have a
// decimal point. A setting with "list" has an array of such texts.
// A point is "10,20", but "10x20" as an item of a list. An item of type "points" is "0x0,10x0,10x20".
// An item of a "nullable" list can be "nil". The filament then leaves the setting of the same name without "filament_"
// as it is.

// Every setting a person can edit. Read it once, it does not change while the app runs:
// [{"key": "layer_height", "presets": ["process"], "type": "float", "list": false, "mode": "simple", "default": "0.2",
//   "label": "Layer height", "fullLabel": "...", "tooltip": "...", "category": "Quality", "unit": "mm", "min": 0}]
// "presets" holds one or more of "printer", "filament" and "process".
// "type" is float, int, bool, percent, floatOrPercent, string, enum, point or points.
// "mode" is simple, advanced, expert or develop.
// A list with "per" keeps its length. Its values belong to:
//   "variant"      each entry of "variants" in sc_settings_json(), for example a standard and a high flow nozzle
//   "variantMode"  the same with two values for each entry, for normal and silent mode
//   "extruder"     each extruder
//   "filament"     the filament, so there is one
//   "other"        something the tooltip explains
// Some presets store fewer values, or none: go by the length you get. Other lists can have any length.
// An enum has "values" and "valueLabels". With "open": true these are only suggestions.
// "nullable", "multiline" and "color" are there when they are true. Texts, "min" and "max" are missing when
// there are none. Texts are in English, as in upstream's translation files.
// Left out on purpose: names and identifiers, scripts and plugins, and the connection to a printer with its passwords.
sc_status sc_setting_definitions_json(sc_engine *engine, char **json, sc_error *error);

// The settings of a selected preset, with the changes made since it was selected. `slot` as in sc_preset_select().
// {"preset": "0.20mm Standard @BBL X1C", "values": {"layer_height": "0.28", "outer_wall_speed": ["200"]},
//  "changed": {"layer_height": "0.2"}, "variants": [{"extruder": 0, "name": "Direct Drive Standard"}]}
// "changed" holds the changed settings with the values stored in the preset. The "variants" of a filament have no
// "extruder".
sc_status sc_settings_json(sc_engine *engine, sc_preset_kind kind, int32_t slot, char **json, sc_error *error);

// The same for any preset in sc_presets_json(), selected or not, to compare it with another one. It has the values as they
// are stored: "changed" is always empty, also for a selected preset with changes.
sc_status sc_preset_settings_json(sc_engine *engine, sc_preset_kind kind, const char *name, char **json, sc_error *error);

// Changes one setting of a selected preset. `value` is JSON: a text, or an array of texts for a list.
// The preset itself stays as it is, and the next slice uses the change. Filament slots with the same preset share it.
// Changes are not remembered between launches, unless sc_preset_save() saves them.
// Text the engine cannot read and numbers out of range are refused with SC_VALIDATION_ERROR, and the old value stays.
// The number of extruders cannot be changed yet, because nozzle_diameter keeps its length.
sc_status sc_setting_set(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *key, const char *value,
                         sc_error *error);

// Goes back to the value stored in the preset. With a NULL `key`, all settings of the preset do.
sc_status sc_setting_reset(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *key, sc_error *error);

// Which settings of a selected preset matter for its current values, by the rules of the desktop app. `slot` as in
// sc_preset_select(). Changes nothing, and is fast enough to call after every change:
// [{"key": "ironing_flow", "enabled": true, "visible": false, "reason": "Enable ironing to use this setting."},
//  {"key": "support_style", "enabled": true, "visible": true, "values": ["default", "grid"], "valueLabels": ["Default", "Grid"]},
//  {"key": "outer_wall_acceleration", "index": 1, "enabled": false, "visible": true, "reason": "..."}]
// A setting that is not in the list is enabled and visible, and has its usual name and choices. So is a value that "index" does
// not name: with "index" the entry is for this value of a list only.
// The desktop app greys out a setting that is not "enabled", and leaves out one that is not "visible".
// "reason" says why, in English as in upstream's translation files. It is missing when the desktop app does not say either.
// "label" replaces the setting's name. "values" are the choices that are left of an enum; the current value can be another one.
// The rules for one preset also depend on the others, so read them again after another preset was selected or changed.
sc_status sc_setting_rules_json(sc_engine *engine, sc_preset_kind kind, int32_t slot, char **json, sc_error *error);

// --- Presets of the user ---------------------------------------------------------------------------------------------

// They are files in the data folder and come back after the next launch. One whose parent is missing then, or whose file is
// damaged, is left out, and the file stays. The desktop app has no way to rename a preset, and neither has the core: save it
// under the new name and delete the old one.

// Whether sc_preset_save() takes this name for a selected preset. Changes nothing, and is fast enough to ask while the user types:
// {"problem": "The name is too long.", "exists": false}
// "problem" is null when the name can be used. "exists" is true when another preset of the user has the name already. Saving
// replaces that one, so ask the user first. The preset's own name can be used when it is a preset of the user.
sc_status sc_preset_name_json(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *name, char **json, sc_error *error);

// Saves a selected preset with its changed settings. `slot` as in sc_preset_select().
// With the preset's own name the changes go into the preset itself, which must be one of the user.
// With another name they go into a new preset with the same parent. It is selected instead of the old one, in every filament
// slot that had it, and the old one has its stored values again. Either way no settings count as changed afterwards. Read the
// presets and the selection again.
// As in the desktop app, a filament of the system that fits every printer is saved for the selected printer only.
// Addresses, user names, passwords and keys for the connection to a printer are never written.
// SC_VALIDATION_ERROR when sc_preset_name_json() has a problem with the name, SC_PRESET_ERROR when another preset has it and
// `replace` is false. When the file cannot be written, the old file, the selection and the changes stay as they were.
sc_status sc_preset_save(sc_engine *engine, sc_preset_kind kind, int32_t slot, const char *name, bool replace, sc_error *error);

// Deletes a preset of the user for good, together with its "attached" presets, so ask first. Where it was selected, its parent is
// selected instead, or for one without a parent the next in the list. What does not fit the printer then is replaced, as in
// sc_preset_select(). Without another printer, none is selected. Read the presets and the selection again.
// SC_PRESET_ERROR for presets of the system, and for one that is the "parent" of others.
sc_status sc_preset_delete(sc_engine *engine, sc_preset_kind kind, const char *name, sc_error *error);

// --- Files with presets of the user ----------------------------------------------------------------------------------

// The desktop app imports and exports the same files: ".orca_printer" with a printer and its filaments and processes,
// ".orca_filament" with filaments, ".orca_bundle" and ".zip" with any presets, and ".json" with one preset. The desktop app only
// imports the last kind. What it imports from a ".zip" or a ".json" are presets like the ones made there. From the others it
// makes a bundle that cannot be edited, and leaves out a preset that is based on another one of the same file.

// Writes presets of the user as they are saved, without unsaved changes. The end of `path` decides on the kind of file, and
// `presets` names them: {"printers": ["My X1C"], "filaments": ["My PLA"], "processes": []}
// When "filaments" or "processes" are missing for an ".orca_printer", all of the user that fit the printer go into it, as in the
// desktop app. A preset of the user on which another one is based is always added, because that one is of no use without it.
// `json` gets the names of everything in the file, in the same form as `presets`.
// Addresses, user names, passwords and keys for the connection to a printer are left out, and so are scripts, plugins and the
// paths to a picture or model of the plate.
// An existing file is only replaced when the new one is complete. SC_PRESET_ERROR for a preset that does not exist or is not of
// the user, SC_INVALID_ARGUMENT for presets that this kind of file cannot hold, and SC_UNSUPPORTED for a ".json" with a preset that
// is based on another one of the user.
sc_status sc_presets_export(sc_engine *engine, const char *presets, const char *path, char **json, sc_error *error);

// The presets in such a file, and what sc_presets_import() would do with them. Changes nothing:
// {"presets": [{"kind": "printer", "name": "My X1C", "parent": "Bambu Lab X1 Carbon 0.4 nozzle", "exists": false,
//   "problem": null, "vendor": "BBL", "gcode": ["machine_start_gcode"], "warnings": [{"text": "...", "setting": "post_process"}]}]}
// "exists" is true when the user has a preset with this name, which can be replaced.
// "problem" says why a preset cannot be imported, for example because "parent", the preset it is based on, is missing. "kind" is
// null for a file that is damaged or no preset at all.
// "vendor" has the parent and is not installed yet. Importing installs it. null when nothing has to be installed.
// "gcode" lists the settings with G-code that differs from the parent's. It moves the printer, so tell the user when the file comes
// from someone else.
// "warnings" say what will not be as in the file. "setting" can be null.
// SC_FILE_ERROR when the file is damaged or far too large, SC_UNSUPPORTED when it has no presets or is of another kind.
sc_status sc_presets_file_json(sc_engine *engine, const char *path, char **json, sc_error *error);

// Imports the presets without a "problem" as presets of the user, and installs the vendors they need. Of those that exist
// already, it replaces the ones that `replace` names, in the form of sc_presets_export(). The others stay as they are. NULL
// replaces none.
// `json` gets the same as from sc_presets_file_json(), with "imported": true or false for each. "exists" is as it was before, and
// "vendor" was installed.
// What sc_presets_export() leaves out is not taken from a file either, and a value that sc_setting_set() would refuse becomes the
// usual one.
// The selection and unsaved changes stay. As in the desktop app, a selected preset that is replaced keeps the values it had,
// which now count as changed: sc_setting_reset() goes to the imported ones. Read the presets and the selection again.
// When it fails, all presets are as before, but a vendor can be installed.
sc_status sc_presets_import(sc_engine *engine, const char *path, const char *replace, char **json, sc_error *error);

// --- Settings of a 3MF project ---------------------------------------------------------------------------------------

// The presets a 3MF project was saved with, by the names in the file. Changes nothing, and is fast for large models too:
// {"printer": "My X1C", "process": "0.20mm Standard @BBL X1C", "filaments": ["Bambu PLA Basic @BBL X1C"],
//  "vendor": "BBL", "installed": true}
// "vendor" has the presets of this printer, and is null when this app does not know the printer.
// The document is `null` when there are no settings to take over: another type of file, a model without settings, or a
// project of PrusaSlicer.
sc_status sc_file_settings_json(sc_engine *engine, const char *path, char **json, sc_error *error);

// Selects the printer, process and filaments of a 3MF project with their changed settings, the plate type and the colours.
// They replace the selection and all changes made before. The vendor of the printer is installed when it is missing.
// Nothing else is taken from the file: add its objects with sc_project_add_file(), before or after this.
//
// {"printer": {"name": "My X1C", "preset": "Bambu Lab X1 Carbon 0.4 nozzle"}, "process": {...}, "filaments": [{...}],
//  "gcode": ["machine_start_gcode"], "warnings": [{"text": "...", "setting": "post_process"}]}
// "name" is the preset in the file and "preset" the selected one. They differ when a person made the preset and it is not on
// this device: the one it is based on is selected, and what was different about it counts as changed settings. When that one is
// unknown too, a similar preset is, with every value of the file.
// "gcode" lists the changed settings with G-code. It moves the printer, so tell the user when it comes from someone else.
// "warnings" say what could not be taken over. "setting" can be null.
//
// As in the desktop app, a setting the file does not mark as changed gets its value from the preset of this app, which can
// be newer. Addresses and passwords of printers are never read.
// On failure the selection and its changes stay as they were: SC_UNSUPPORTED when the file has no settings to take over,
// SC_PRESET_ERROR when this app does not know the printer.
sc_status sc_file_settings_apply(sc_engine *engine, const char *path, char **json, sc_error *error);

// --- Project ---------------------------------------------------------------------------------------------------------

// Models on one plate. Slicing uses the engine's selected presets. For several plates, use a project for each.
typedef struct sc_project sc_project;

sc_status sc_project_create(sc_engine *engine, sc_project **project, sc_error *error);
void      sc_project_destroy(sc_project *project);

// The plates of a 3MF project. Changes nothing, and is fast for large models too:
// [{"number": 1, "name": "Lids", "objects": ["Lid", "Lid", "Box"], "settings": ["spiral_mode"]}]
// "objects" has a name for each copy on the plate. "name" can be empty. "settings" are the keys of the plate's own settings, see
// sc_project_plate_take_over(). The list is empty for other files.
sc_status sc_file_plates_json(const char *path, char **json, sc_error *error);

// Adds the objects of an STL, OBJ, 3MF or STEP file and puts them together in the middle of the plate. `plate` is the "number"
// of a plate from sc_file_plates_json(), or 0 for everything in the file. SC_INVALID_ARGUMENT when there is no such plate.
// Only geometry is used at first. What else a 3MF project says about its objects waits for sc_project_object_take_over().
sc_status sc_project_add_file(sc_project *project, const char *path, int32_t plate, sc_error *error);

// What a 3MF project can say about an object besides its shape.
typedef enum sc_file_content {
    SC_FILE_SETTINGS = 1, // settings and filaments of the object, its parts and ranges of its layers
    SC_FILE_PAINTING = 2, // supports, seams, filaments and fuzzy skin painted on it
    SC_FILE_PLACES   = 4, // where it stands on the plate, turned and scaled as in the file
} sc_file_content;

// Gives an object what its file says about it. `what` is a sum of sc_file_content. Replaces what the object has now, and leaves
// alone what its file does not have: see "file" in sc_project_objects_json(). Can be called again, for example to undo changes.
//
// Filaments in the file are numbers that belong to its settings. So this is the order:
//   1. sc_project_add_file(), and show the objects.
//   2. Ask the user whether to take over the settings of the file. If not, there is nothing more to do.
//   3. sc_file_settings_apply().
//   4. sc_project_object_take_over() for each object that was added. They stand in their places now, so do not arrange them.
//   5. sc_project_plate_take_over(). For a file with several plates, do steps 1, 4 and 5 with a project for each. Leave out step
//      1 for a plate without objects.
// Without step 3, or with fewer filaments than in the file, objects get the first filament instead of a missing one, and parts
// that of their object. Settings that name one are left out, and what is painted with one loses its paint. "warnings" say so.
//
// Places are measured from the middle of the plate, so that they fit a plate of another size. With everything in a file with
// several plates, the objects of the others stand beside the plate, and slicing leaves them out with a warning.
//
// {"warnings": [{"text": "...", "setting": "layer_height"}]}
// "warnings" say what could not be taken over. "setting" can be null.
sc_status sc_project_object_take_over(sc_project *project, uint64_t object_id, uint32_t what, char **json, sc_error *error);

// Gives the plate the name and the settings that this plate has in the file, the place of its prime tower there, and what happens at
// its layers, see sc_project_layer_actions_json(). They replace what the project has. `plate` is a "number" from
// sc_file_plates_json(), also of a plate without objects. Changes no objects.
// Returns the same JSON as sc_project_object_take_over(). What cannot be used here is left out with a warning. There is also a
// warning when the file has G-code for some layers: it goes to the printer as it is, and the file can come from a stranger.
sc_status sc_project_plate_take_over(sc_project *project, const char *path, int32_t plate, char **json, sc_error *error);

// [{"id": 12, "name": "cube", "instances": 1, "triangles": 12, "size": [20, 20, 20],
//   "position": [128, 128, 0], "rotation": [0, 0, 0], "scale": [1, 1, 1], "matrix": [1, 0, 0, 0, ...],
//   "filament": 0, "changed": ["wall_loops"],
//   "parts": [{"id": 13, "name": "cube", "type": "part", "triangles": 12, "filament": null, "changed": [], "emboss": null,
//              "size": [20, 20, 20], "position": [128, 128, 10], "rotation": [0, 0, 0], "scale": [1, 1, 1], "matrix": [1, 0, 0, 0, ...]}],
//   "layerRanges": [{"id": 14, "from": 0, "to": 5, "filament": null, "changed": ["layer_height"]}], "painted": ["supports"],
//   "file": ["settings", "painting", "places"]}]
// "size" belongs to the box around the object as it stands on the plate. "position", "rotation" and "scale" are
// explained at sc_placement. "matrix" has 16 numbers, column by column, and takes the object from its own coordinates
// to the plate. A mesh read while the matrix was A can be drawn with B * inverse(A) when it is B, without reading the
// mesh again. An object with several instances is described by the first one.
// "filament" is a slot, and null for a part or a range of layers that has the one of its object. "changed" are the keys of the
// object's own settings.
// A part is of "type" part, negative, modifier, supportBlocker, supportEnforcer or seam. Only a "part" is printed. A modifier
// gives its filament and settings to what it overlaps, and a negative part is cut out of it. Printed parts come first in the list.
// "emboss" is "text" or "drawing" for a part that was made of one, see sc_project_part_emboss_json().
// The "size", "position", "rotation", "scale" and "matrix" of a part are also those on the plate. So the matrix works with a mesh
// from sc_project_part_mesh() as that of the object does with its mesh, and it changes when the object is placed. The rest is
// explained at sc_project_part_place().
// "from" and "to" of a range of layers are heights above the plate. See sc_project_layer_range_add().
// "painted" holds supports, seam, filaments or fuzzySkin, see sc_painting_open().
// "file" is what sc_project_object_take_over() can take over from the object's file.
sc_status sc_project_objects_json(sc_project *project, char **json, sc_error *error);

// How an object stands on the plate. It is scaled first, then rotated around its own centre, then moved.
typedef struct sc_placement {
    // x and y of the centre it rotates around, and the height of its lowest point above the plate. The height is 0, or
    // less for an object that is sunk into the plate. What is below the plate is not printed.
    double position[3];
    double rotation[3]; // degrees around the plate's x axis, then y, then z
    double scale[3];    // along the object's own axes; 1 is the size in the file
} sc_placement;

// Moves, rotates and scales an object. Change what you read from sc_project_objects_json() and keep the rest.
// An object does not float: a height above 0 becomes 0, as in the desktop app. Only an object that floats in its file, and has
// the place from there, can have any height. The plate's edges are not checked before slicing. Instances keep their distance
// and angle to each other. A mirrored object stays mirrored.
// Reading the placement again can give other angles for the same pose: 200 degrees become -160.
// SC_INVALID_ARGUMENT when a number is not finite or a scale is not above 0. The object then stays as it is.
sc_status sc_project_object_place(sc_project *project, uint64_t object_id, const sc_placement *placement, sc_error *error);

sc_status sc_project_remove_object(sc_project *project, uint64_t object_id, sc_error *error);

// Takes an object from `project` to `target`, another project, with its parts, settings, filaments, painting, and what its file
// says about it. It stands in the same place of that plate, which can be taken. For the old project this is as if the object was
// removed.
// `moved_id` is the ID it has now. The object and its parts keep their IDs, unless the object is in `target` already. That
// happens when a snapshot brought it back to the project it was moved from.
sc_status sc_project_object_move(sc_project *project, uint64_t object_id, sc_project *target, uint64_t *moved_id, sc_error *error);

// The same for a copy, which gets new IDs. `target` can be the same project; then move the copy, or arrange the plate.
sc_status sc_project_object_copy(sc_project *project, uint64_t object_id, sc_project *target, uint64_t *copy_id, sc_error *error);

// The name of the plate, which is empty at first. Files have it, and a preset can use it as {plate_name} in G-code and file names.
// SC_VALIDATION_ERROR for more than 250 characters, and for line breaks.
sc_status sc_project_name(sc_project *project, char **name, sc_error *error); // release with sc_string_free()
sc_status sc_project_name_set(sc_project *project, const char *name, sc_error *error);

// What happens at single layers of the plate, from the lowest to the highest. A person adds it in the desktop app, in the preview,
// and it comes here with sc_project_plate_take_over(). Projects are saved with it. Empty for most plates:
// [{"height": 6, "type": "pause", "filament": null, "text": "Put in the magnet"}]
// It happens before the layer whose top is at "height" is printed. "type" is one of:
//   "pause"     The printer waits for a person, with the "machine_pause_gcode" of the printer. "text" is a note, or null.
//   "filament"  The print goes on with the slot "filament". For plates that are printed with one filament otherwise.
//   "gcode"     "text" is G-code, which the printer gets as it is. Show it when the file comes from someone else.
//   "template"  The "template_custom_gcode" of the printer.
// More types can come later. When a filament slot is removed, changes to it are removed too.
//
// The list does not change with the objects and the settings, so some of it can be impossible: when the plate is printed object by
// object, when a layer with this height is missing, or when two of them, other than changes of the filament, belong to the same
// layer. A change of the filament is also impossible when the objects have several filaments, and for a spiral vase. Slicing leaves
// that out, and a warning in sc_result_summary_json() names it. There is one too when the printer has no G-code for a pause.
sc_status sc_project_layer_actions_json(sc_project *project, char **json, sc_error *error);

// Removes one of them. `index` is its place in the list, starting at 0. SC_INVALID_ARGUMENT when there is none.
sc_status sc_project_layer_action_remove(sc_project *project, int32_t index, sc_error *error);

// Objects, their parts and ranges of their layers can have settings of their own, which replace those of the process. These
// functions are like the mode "Objects" of the desktop app. `part_id` is the "id" of a part, a modifier or a range of layers, or 0
// for the object itself. SC_INVALID_ARGUMENT for the other types of parts.
// Where several have the same setting, a range replaces that of the part, and a modifier that of both.
//
// With 0 for both IDs, these functions are for the plate, except sc_project_filament_set(). A plate can have these for itself:
//   "print_sequence", "spiral_mode", "skirt_start_angle"  as in the process
//   "curr_bed_type"                "type" of one of the "types" in sc_plate_json(). It replaces the selected one. While a printer is
//                                  selected that does not have this type, the plate has the selected one again.
//   "first_layer_print_sequence"   The order in which the first layer is printed: the numbers of all filaments, which are the slots
//                                  + 1, as in ["2", "1", "3"]. An empty list lets the engine choose, as does a reset.
//   "other_layers_print_sequence"  The same for ranges of the other layers. Each one is its first layer, its last layer and the
//                                  numbers of all filaments, one range after the other in the same list. The first layer is at least
//                                  2, and 2147483646 stands for the top. Where ranges overlap, the later one counts.
// sc_setting_definitions_json() does not have the last three. When a filament slot is added or removed, the orders follow.
// Objects do not change with the plate: a vase prints well only without supports, for example, and the desktop app offers to
// change such settings of the objects.

// {"values": {"wall_loops": "4"}, "changed": {"wall_loops": "2"}, "variants": [{"extruder": 0, "name": "Direct Drive Standard"}]}
// "values" has every setting that the object, part or range can have for itself, with the value it is printed with. "changed" are
// its own, with the values it would have without: those of the process, or for a part or range those of its object.
// "layer_height" of a range is always one of them.
sc_status sc_project_settings_json(sc_project *project, uint64_t object_id, uint64_t part_id, char **json, sc_error *error);

// Changes one setting of an object, part or range. `value` and the errors are as in sc_setting_set().
// The setting then no longer follows the process, even when both have the same value. An item of a list with a value for each
// "variant" can be "nil", which follows the process.
// SC_VALIDATION_ERROR also for a "layer_height" of a range outside the printer's "min_layer_height" and "max_layer_height".
sc_status sc_project_setting_set(sc_project *project, uint64_t object_id, uint64_t part_id, const char *key, const char *value,
                                 sc_error *error);

// Goes back to the value of the process, or for a part or range to that of its object. With a NULL `key`, all settings do. The
// filament, and for an object the settings of its parts and ranges, stay. The "layer_height" of a range gets the value of its
// object as it is now, and does not follow it afterwards.
sc_status sc_project_setting_reset(sc_project *project, uint64_t object_id, uint64_t part_id, const char *key, sc_error *error);

// As sc_setting_rules_json(), for the values of an object, part or range.
sc_status sc_project_setting_rules_json(sc_project *project, uint64_t object_id, uint64_t part_id, char **json, sc_error *error);

// Chooses the filament an object, part or range is printed with. `slot` is a filament slot, or -1 for a part or range that should
// have the one of its object. As in the desktop app, the filament of an object also replaces those of its parts, but not those of
// its modifiers and ranges. The only part of an object has no filament of its own, so its object gets it.
// SC_INVALID_ARGUMENT when there is no such slot, and for -1 with an object.
sc_status sc_project_filament_set(sc_project *project, uint64_t object_id, uint64_t part_id, int32_t slot, sc_error *error);

// The objects of a project at one moment: their shapes, parts and settings, how they stand, and their IDs. Also the name and the
// settings of the plate, and what happens at its layers. For undo, take one before each change and restore it. That works for
// every change of the project, also for removed objects and for tools that make new ones. To undo that an object was moved, restore
// both projects. Presets and their settings are not in it: after a filament slot was removed, what is restored follows that, like
// what was in the project then.
// It shares the triangles with the project, so it costs little. As long as it exists, it keeps those of removed objects.
typedef struct sc_snapshot sc_snapshot;

sc_status sc_project_snapshot_take(sc_project *project, sc_snapshot **snapshot, sc_error *error);

// The project gets the objects of the snapshot, with the IDs and the order they had, and loses all others. Its plate gets the name,
// the settings and what happens at its layers. The snapshot stays as it is and can be restored again. It does not need the project
// it was taken from. Open sc_painting again afterwards: one that was open before can still have what is undone now, and would put
// it back.
sc_status sc_project_snapshot_restore(sc_project *project, const sc_snapshot *snapshot, sc_error *error);

// Safe from any thread, unless the same snapshot is being restored.
void sc_snapshot_destroy(sc_snapshot *snapshot);

// The next two change only how objects stand on the plate, and work like the buttons of the desktop app. Read the objects
// again afterwards.
// They take `count` IDs of objects, or all objects when `count` is 0. SC_INVALID_ARGUMENT for an ID the project does not
// have; nothing is changed then.

// Turns each object to the side on which it prints best: with little support and a good hold on the plate. It stays around
// the same point, so objects can overlap afterwards. The "support_threshold_angle" of the process counts.
sc_status sc_project_orient(sc_project *project, const uint64_t *object_ids, size_t count, sc_error *error);

typedef struct sc_arrange_options {
    double spacing;      // millimetres between objects. 0 leaves it to the engine, which makes room for brim and supports.
    bool   allow_rotate; // whether objects can be turned around z to fit better
} sc_arrange_options;

// Spreads the objects over the plate. Objects that are not in `object_ids` stay, and the others find room between them. So a
// new object alone gets a free place. Keeps clear of the areas the printer cannot use and of the prime tower, and leaves
// room for the extruder when printing object by object.
// NULL `options` are a spacing of 0 and no turning, as in the desktop app. SC_INVALID_ARGUMENT for a spacing that is not
// finite or below 0. A printer that moves the plate back and forth (i3) gets long objects along y in any case, as in the
// desktop app.
//
// {"outside": [12]}
// "outside" are the objects for which there is no room. They stand to the right of the plate, and slicing leaves them out
// with a warning. An object that is larger than the plate stays where it was.
sc_status sc_project_arrange(sc_project *project, const uint64_t *object_ids, size_t count, const sc_arrange_options *options,
                             char **json, sc_error *error);

// Makes do with fewer triangles for an object, like "Simplify model" in the desktop app. It looks nearly the same then, and
// drawing, slicing and saving take less time and memory. It stays where it is. Undo needs a snapshot from before.
//
// It stops at whichever comes first:
// - `max_error`: how far the surface may move, squared, in the object's own coordinates without its scale. 0 sets no limit.
//   The levels of the desktop app are 0.001 (extra high detail), 0.01 (high), 0.1 (medium), 0.5 (low) and 1 (extra low).
// - `keep`: the share of the triangles that is kept in each part, 0 to 1. 0 sets no limit.
// SC_INVALID_ARGUMENT when neither sets one, or when a number is out of its range.
//
// What was painted on the object is gone afterwards, as in the desktop app, unless nothing was simplified. Settings and filaments
// stay, and so do modifiers and all other parts that are not printed. Its file has nothing more to take over.
// `triangle_count` is how many it has now, and can be NULL. A million triangles take about 2.5 seconds on a Mac, without progress.
sc_status sc_project_simplify(sc_project *project, uint64_t object_id, double max_error, double keep, size_t *triangle_count,
                              sc_error *error);

// The next ones turn one object into others, like the tools of the desktop app. SC_INVALID_ARGUMENT when the project does not
// have it. Undo needs a snapshot from before. Settings and instances go along to what comes out of the object, and painted areas
// are lost, as in the desktop app. A million triangles take up to 3 seconds on a Mac, without progress, and up to 150 MB of memory
// more than the open project.

// Makes an object of each piece of an object: of each part, or when it has a single part, of each of its pieces that do not hang
// together.
//
// {"objects": [13, 14], "dropped": [14]}
// "objects" has the IDs of the new objects, which take the place of the old one. It is empty when there is only one piece, and
// then nothing has changed. They look as before on the plate, with the same rotation and scale, but for those in "dropped":
// they would float, so they are down on the plate now. Objects can overlap then, and sc_project_arrange() gives them free places.
//
// As in the desktop app, a cavity inside an object is a piece too and becomes solid, modifiers are lost, and loose
// triangles that enclose nothing are left out. What was painted on a part goes along, unless the part itself is split. Ranges of
// layers are lost, and the file of the object has nothing more to take over.
// The pieces of a text or a drawing are only shapes and cannot be changed as such any more.
// The names are those of the parts, or "<name>_1", "<name>_2" and so on.
sc_status sc_project_split_to_objects(sc_project *project, uint64_t object_id, char **json, sc_error *error);

// Makes a part of each piece of an object that does not hang together with the rest. The object keeps its ID, its place and its
// looks. A cavity, loose triangles, painting and the file are treated as above, and ranges of layers stay.
// `part_count` is how many parts the object has now, or 0 when there was nothing to split. Then nothing has changed.
sc_status sc_project_split_to_parts(sc_project *project, uint64_t object_id, size_t *part_count, sc_error *error);

// What becomes of a half of an object that is cut.
typedef enum sc_cut_half {
    SC_CUT_DISCARD = 0,
    SC_CUT_KEEP    = 1, // as it was, down on the plate
    SC_CUT_ON_CUT  = 2, // turned so that it lies on the cut
    SC_CUT_FLIP    = 3, // upside down
} sc_cut_half;

// What holds the halves together when they are glued or pressed.
typedef enum sc_connector_type {
    SC_CONNECTOR_PLUG  = 0, // a pin on the lower half and a hole in the upper one
    SC_CONNECTOR_DOWEL = 1, // holes in both halves and a pin that is an object of its own
    SC_CONNECTOR_SNAP  = 2, // a round springy pin on the lower half that snaps into the upper one
} sc_connector_type;

typedef enum sc_connector_shape {
    SC_CONNECTOR_CIRCLE   = 0,
    SC_CONNECTOR_TRIANGLE = 1,
    SC_CONNECTOR_SQUARE   = 2,
    SC_CONNECTOR_HEXAGON  = 3,
} sc_connector_shape;

// Lengths are in millimetres. The comments give the values the desktop app begins with.
typedef struct sc_connector {
    double             position[3];        // on the plate. Only its place along the plane counts, not how far it is from it.
    sc_connector_type  type;               // a plug
    sc_connector_shape shape;              // a circle; a snap always is one
    bool               tapered;            // false. Half as wide at the end; only for a plug.
    double             diameter;           // 2.5; of the circle through the corners
    double             depth;              // 3; how far it reaches into a half. At least the diameter for a snap.
    double             diameter_tolerance; // 0; how much wider the holes are
    double             depth_tolerance;    // 0.1; how much deeper the holes are. A dowel's hole gets half of it in each half.
    double             angle;              // 0; in degrees around the normal
} sc_connector;

// A dovetail instead of a flat cut: tongues on the upper half slide into grooves of the lower one. They run along the y axis of the
// plate when the normal points up, and the plane is in the middle of their depth. The comments give values to begin with.
typedef struct sc_groove {
    double  depth;           // 5
    double  width;           // 20; of a tongue where it begins
    double  flap_angle;      // 60; 30 to 120, in degrees between its sides and the plane. Below 90 it gets wider towards its end.
    double  taper_angle;     // 0; up to 15. Each side leans inwards by so much along the groove, which then has only one way in.
    double  direction;       // 0; in degrees around the normal
    double  depth_tolerance; // 0.1; how much shorter the tongues are
    double  width_tolerance; // 0.1; how much narrower they are
    int32_t count;           // 1
    double  gap;             // 10; between grooves where they are widest
} sc_groove;

// A plane through an object, and what to do with the halves. "Upper" is the side the normal points to.
typedef struct sc_cut {
    double              point[3];  // any point of the plane, in millimetres on the plate. The grooves have it in their middle.
    double              normal[3]; // of any length but 0
    sc_cut_half         upper, lower;
    bool                as_parts;  // the halves stay one object and become parts of it. Ignores `upper` and `lower`.
    const sc_connector *connectors; // only when both halves are kept as objects
    size_t              connector_count;
    const sc_groove    *groove;    // NULL for a flat cut. Not together with connectors or `as_parts`.
} sc_cut;

// What a cut would do. Changes nothing. Fast enough to be called while the user moves the plane, but with a million triangles it
// takes about a tenth of a second. To see only whether the plane hits, the triangles on the screen are enough.
//
// {
//     "hits": true,
//     "section": [[[118, 118, 10], …], …],
//     "connectors": [{"problem": null, "outline": [[130, 128, 10], …]}, …],
//     "groove_fits": true
// }
// "hits" is false when the plane misses the object, or comes closer than 0.01 mm to its edge. "section" are the closed lines where
// the plane meets the surface, holes too. "outline" is the edge of the connector on the plane. "problem" is why it cannot be there:
// "outside" (of the section, in part or as a whole), "too_deep" (would come out of the object) or "overlap" (with another one).
// "groove_fits" is false when an edge of a groove misses the object.
sc_status sc_project_cut_check_json(sc_project *project, uint64_t object_id, const sc_cut *cut, char **json, sc_error *error);

// Cuts an object in two.
//
// {"upper": 13, "lower": 14, "dowels": [15], "open": []}, or null when the plane does not hit the object. Then nothing has changed.
// These are the IDs of the new objects, which take the place of the old one; null for a half that is not kept. They go straight down
// on the plate from where they were, and a half that is turned stays around the same point. So they overlap, like in the desktop
// app, and sc_project_arrange() gives them free places. What was sunk into the plate stays sunk, when it is not turned. Their
// rotation and scale are in their shape now. With `as_parts`, "upper" and "lower" are the ID of the object, and it stands as before.
// "open" are those new objects that have holes in their surface, because the model had some. They can print badly.
// When the plane goes through hundreds of thousands of corners, as along a flat side with very many triangles, it takes 10 seconds.
//
// Settings and filaments stay, those of the object and those of its parts, and so do its ranges of layers, which then count from the
// bottom of each half. A modifier stays whole, in each half it reaches. What was painted is gone, also on parts that the plane
// misses, and the files of the new objects have nothing to take over. All parts are new ones, and raised texts and drawings are only
// shapes from then on. With a groove, all solid parts of a half become one, which has own settings only when the object had one solid
// part, and the names of the halves end in "_A" and "_B".
//
// SC_INVALID_ARGUMENT when a connector has a problem or the groove does not fit, and when connectors are there but not two halves
// as objects.
sc_status sc_project_cut(sc_project *project, uint64_t object_id, const sc_cut *cut, char **json, sc_error *error);

// --- Parts of an object ----------------------------------------------------------------------------------------------

// The next ones change what an object consists of, like "Add part", "Add modifier" and so on in the desktop app. The object keeps
// its ID, and so do all other parts with their settings and painting. SC_INVALID_ARGUMENT when the project does not have the object
// or part. Undo needs a snapshot from before.
//
// What is not printed never moves the object: its "matrix", "position" and "size" stay the same. When a printed part is added,
// changed or removed, the "matrix" stays too, but "position" and "size" are about all printed parts and can be others. An object
// that would float then goes down on the plate as a whole, with all its parts. What reaches below the plate stays there and is not
// printed: give the object the height 0 with sc_project_object_place() to lift it.
// After adding or removing a part or changing its type, the file of the object has nothing more to take over.

// Also the "type" of a part in sc_project_objects_json().
typedef enum sc_part_type {
    SC_PART_PRINTED          = 0, // "part"
    SC_PART_NEGATIVE         = 1, // "negative": cut out of the printed parts
    SC_PART_MODIFIER         = 2, // "modifier": gives its settings and filament to what it overlaps
    SC_PART_SUPPORT_BLOCKER  = 3, // "supportBlocker": no supports under what it overlaps
    SC_PART_SUPPORT_ENFORCER = 4, // "supportEnforcer": supports under what it overlaps, also with a manual "support_type". Both
                                  // need the process setting "enable_support".
} sc_part_type;

// The comments give the numbers of its size.
typedef enum sc_shape {
    SC_SHAPE_CUBE     = 0, // width, depth, height
    SC_SHAPE_CYLINDER = 1, // diameter, height
    SC_SHAPE_SPHERE   = 2, // diameter
    SC_SHAPE_CONE     = 3, // diameter, height
    SC_SHAPE_DISC     = 4, // diameter, height
    SC_SHAPE_TORUS    = 5, // diameter of the hole, diameter of the ring itself
    SC_SHAPE_SLAB     = 6, // none. It covers the lower half of the object and reaches beyond its sides.
} sc_shape;

// The size a shape has in the desktop app, which depends on the size of the plate. Numbers that the shape does not have are 0.
sc_status sc_project_shape_size(sc_project *project, sc_shape shape, double size[3], sc_error *error);

// Adds a shape to an object. NULL `size` is the one above. As in the desktop app it stands upright beside the object, at the right
// end of its front side and at the height of its bottom, and has the filament of the object. Its name is "Generic-Cube" and so on.
// `part_id` gets the ID of the part. SC_INVALID_ARGUMENT for numbers outside 0.001 to 10000.
sc_status sc_project_part_add_shape(sc_project *project, uint64_t object_id, sc_part_type type, sc_shape shape, const double *size,
                                    uint64_t *part_id, sc_error *error);

// Adds what is printed in a file as one part. The files and the errors are as in sc_project_add_file(), with all plates, settings and
// painting are left out, and the name is that of the file.
// As in the desktop app, files that were drawn together fit together: the part stands to the first part of the object as its
// coordinates stand to those of that part's file. So it can also be far away. When that says nothing, it stands beside the object
// like a shape: for a 3MF project with several parts, and for an object that came out of splitting or cutting.
sc_status sc_project_part_add_file(sc_project *project, uint64_t object_id, sc_part_type type, const char *path, uint64_t *part_id,
                                   sc_error *error);

// Moves, turns and scales a part on the plate. Change what you read from sc_project_objects_json() and keep the rest.
// It is like the placement of an object, with one difference: "position" is the middle of the part in all three directions, so its
// height can be anything. "scale" is along the part's own axes and has the scale of the object in it.
// When the object has different scales and the part is turned in it, the part is skewed. Then the numbers only come close.
// SC_INVALID_ARGUMENT when a number is not finite, a scale is not above 0, or the part would be kilometres away. Nothing has
// changed then.
sc_status sc_project_part_place(sc_project *project, uint64_t object_id, uint64_t part_id, const sc_placement *placement, sc_error *error);

// Its settings, filament and painting stay, and count again when it gets a type that has them.
// SC_INVALID_ARGUMENT for the last printed part of an object, and SC_UNSUPPORTED when a text or a drawing should place supports. The
// part stays where it is; sc_project_emboss() also moves a text or a drawing into or out of the surface.
sc_status sc_project_part_set_type(sc_project *project, uint64_t object_id, uint64_t part_id, sc_part_type type, sc_error *error);

// SC_INVALID_ARGUMENT for the last printed part of an object. Remove the object instead.
// When only one part is left, its settings and filament become those of the object, as in the desktop app.
sc_status sc_project_part_remove(sc_project *project, uint64_t object_id, uint64_t part_id, sc_error *error);

// Renames a part, or the object when `part_id` is 0. An object and its only part are renamed together. Spaces around the name are left
// out. SC_VALIDATION_ERROR when it is empty or has one of these characters: <>:/\|?*"
sc_status sc_project_rename(sc_project *project, uint64_t object_id, uint64_t part_id, const char *name, sc_error *error);

// --- Ranges of layers ------------------------------------------------------------------------------------------------

// The layers of an object between two heights, with a layer height, settings and a filament of their own, like "Height range modifier"
// in the desktop app. Heights are measured from the plate, also for an object that is sunk into it, and without a raft. They stay
// when the object is scaled or turned.
// The functions for settings and filaments take the "id" of a range as `part_id`. It is different from the IDs of objects and parts,
// and stays when the limits change, and after restoring a snapshot.
// Ranges can overlap, and then the one that begins lower counts. Where they end above the object, the rest does nothing. The first
// layer keeps the height from the process.
// Slicing fails with SC_VALIDATION_ERROR when other layer heights do not go with the rest: a prime tower needs the same ones in all
// objects, and tree supports in the organic style, which is their default, need a single one in the object.
// After choosing another printer or nozzle, ranges can have layers that it cannot print. They stay, and the slice has a warning.

// Adds a range that has the layer height its object has now, and follows it in everything else. The desktop app begins with 0 to 2.
// SC_INVALID_ARGUMENT when a limit is not finite or below 0, when the range is thinner than the printer's "min_layer_height", or when
// there is a range with the same limits.
sc_status sc_project_layer_range_add(sc_project *project, uint64_t object_id, double from, double to, uint64_t *range_id, sc_error *error);

// Adds a range that begins where the range `after_id` ends, like the button "+" of the desktop app. It fills the gap to the next one,
// or takes the lower half of a next one without a gap, or is 2 mm high after the last one.
// `range_id` is 0 when there is no room, because the gap or the next one is too thin, or overlaps. Then nothing has changed.
sc_status sc_project_layer_range_add_after(sc_project *project, uint64_t object_id, uint64_t after_id, uint64_t *range_id, sc_error *error);

// Changes the limits and keeps the settings. Errors as in sc_project_layer_range_add().
sc_status sc_project_layer_range_move(sc_project *project, uint64_t object_id, uint64_t range_id, double from, double to, sc_error *error);

sc_status sc_project_layer_range_remove(sc_project *project, uint64_t object_id, uint64_t range_id, sc_error *error);

// Pictures of the plate in files. Programs read numbers from the "flat" ones. There, each pixel of an object has exactly the
// four numbers of its `color`, also the alpha: no light, no smooth edges, no blending.
typedef enum sc_picture_view {
    SC_PICTURE_FRONT      = 0, // with light, from the front, one side and above, so that the objects fill the picture
    SC_PICTURE_FRONT_FLAT = 1, // the same view, flat
    SC_PICTURE_TOP        = 2, // with light, the plate from straight above, without perspective
    SC_PICTURE_TOP_FLAT   = 3, // the same view, flat
} sc_picture_view;

// One object to draw. An object with several instances comes once for each.
typedef struct sc_picture_object {
    uint64_t object_id;
    double   matrix[16]; // from the object's own coordinates to the plate, as in sc_project_objects_json()
    // Red, green, blue and alpha. The colour of the filament, with an alpha of 255. SC_PICTURE_FRONT_FLAT has 255 - slot as
    // alpha, which tells programs the filament. SC_PICTURE_TOP_FLAT has the object's number in the file instead of a colour,
    // red + 256 * green + 65536 * blue. Printers and the desktop app find with it the object a person wants to skip.
    uint8_t  color[4];
} sc_picture_object;

typedef struct sc_picture {
    sc_picture_view          view;
    int32_t                  width, height;              // pixels
    double                   min_x, min_y, max_x, max_y; // the part of the plate a view from above shows, from edge to edge
    const sc_picture_object *objects;                    // all there is to draw
    size_t                   object_count;
} sc_picture;

// Draws the plate for files that show a picture of it. The core has no GPU, so the app does it. Where a function takes this,
// NULL means a file without pictures.
typedef struct sc_picture_source {
    void *context;
    // Called on the thread that called the core, before that call returns, once for each picture. So the plate is as the core
    // sees it, and the app is still in the foreground when a slice starts. Do not call the core from it.
    // `rgba` has width * height * 4 bytes, which start as 0: red, green, blue and alpha of each pixel, row by row from the
    // top left, in sRGB and not multiplied by alpha. Keep the background as it is, transparent.
    // Return false when there is no picture, also for a view the app does not draw. The file is then written without it.
    bool (*draw)(void *context, const sc_picture *picture, uint8_t *rgba);
} sc_picture_source;

// Writes the plate as a 3MF project: the objects as they stand, the selected presets with their changed settings, and the
// plate type. Desktop OrcaSlicer opens it with the same settings. `path` should end in ".3mf". An existing file is only
// replaced when the new one is complete.
// Asks for SC_PICTURE_FRONT with 512 x 512 pixels; the core makes the smaller picture itself.
// Addresses and passwords of printers and the folders the models came from are left out. To open such a file again as it was,
// follow the steps at sc_project_object_take_over().
sc_status sc_project_export_3mf(sc_project *project, const char *path, const sc_picture_source *pictures, sc_error *error);

// The same with several projects, which become the plates 1, 2, 3 and so on of the file. Each has its objects, name, settings and
// picture. A plate can be empty. `pictures` is NULL, or has as many sources as there are projects.
// The desktop app puts the plates next to each other and goes by where an object stands. So one far outside its plate can be on
// another plate there.
// SC_VALIDATION_ERROR for more than 36 plates, which is all the desktop app can show.
sc_status sc_projects_export_3mf(sc_project *const *projects, size_t count, const char *path, const sc_picture_source *pictures,
                                 sc_error *error);

// Triangles of one object as it stands on the plate (first instance), for display.
typedef struct sc_mesh {
    float    *positions; // x, y, z for each vertex
    uint32_t *indices;   // three for each triangle
    size_t    vertex_count;
    size_t    index_count;
} sc_mesh;

sc_status sc_project_object_mesh(sc_project *project, uint64_t object_id, sc_mesh *mesh, sc_error *error);
// The same for one part, of any type. The mesh of the object only has its printed parts.
sc_status sc_project_part_mesh(sc_project *project, uint64_t object_id, uint64_t part_id, sc_mesh *mesh, sc_error *error);
void      sc_mesh_clear(sc_mesh *mesh);

// --- Text and drawings on objects ------------------------------------------------------------------------------------

// Words and SVG drawings, like "Text" and "SVG" in the desktop app. Each is a part of an object, raised, cut in or a modifier, or an
// object of its own. It remembers what it was made of, so it can be changed later, also after saving, and here as well as in the
// desktop app. Everything else treats it like any other part.
//
// Files of fonts and drawings can come from anyone. They are read with limits: SC_FILE_ERROR for a damaged one, and SC_UNSUPPORTED for
// one this app cannot use or that is far too large or too complicated. Nothing has changed then.

// A font. Its file can be gone once it is open. Like a drawing, it must not be used by two threads at once.
typedef struct sc_font sc_font;

// Opens a TrueType or OpenType font (.ttf, .otf) or one of a collection (.ttc, .otc), in which `number` says which, from 0. Find it by
// its name in "fonts" of sc_font_json(), because CoreText counts each weight of a variable font as well. Takes up to 50 milliseconds.
// SC_INVALID_ARGUMENT when there is no such number. SC_UNSUPPORTED for everything else that is called a font, like WOFF, bitmaps,
// emojis, and symbol fonts such as Wingdings that do not say which characters they have.
sc_status sc_font_open(const char *path, int32_t number, sc_font **font, sc_error *error);
void      sc_font_destroy(sc_font *font);

// What a font is, and what it lacks for a text, which can be NULL:
// {"family": "Helvetica Neue", "style": "Bold", "weight": 700, "italic": false, "variable": false, "unitsPerEm": 1000,
//  "fonts": [{"family": "Helvetica Neue", "style": "Regular"}, …], "missing": ["→"]}
// "weight" is 100 to 900, with 400 as normal. "fonts" are all in the file, by number. "missing" are the characters that the font does not
// have. They are left out of a text, as in the desktop app, so tell the user.
// A "variable" font can have any weight, but only the one its file begins with is used.
sc_status sc_font_json(const sc_font *font, const char *text, char **json, sc_error *error);

// An SVG drawing.
typedef struct sc_drawing sc_drawing;

sc_status sc_drawing_open(const char *path, sc_drawing **drawing, sc_error *error);
// The drawing a part was made of, which the project keeps. SC_INVALID_ARGUMENT when the part is not a drawing.
sc_status sc_project_part_drawing(sc_project *project, uint64_t object_id, uint64_t part_id, sc_drawing **drawing, sc_error *error);
void      sc_drawing_destroy(sc_drawing *drawing);

// {"name": "logo", "width": 40.5, "height": 20, "warnings": [{"kind": "text", "count": 2, "text": "…"}]}
// "width" and "height" are those of what can be used, in millimetres, with 96 pixels in an inch. "warnings" are about what looks
// different from the picture, each with how often it is there and a sentence for the user. The kinds are:
// - left out: "text", "image", "reference" (copies of other shapes), "hidden", "thin" (lines of less than 0.001 mm)
// - printed in full: "gradient", "opacity", "clip" (clipping and masks)
// - "style": a style sheet, which is not read, so shapes can be black that are not
// - "open": an open shape with a filling, which is closed with a straight line
// - "crossing": lines that cross in a way that cannot be cleaned up
sc_status sc_drawing_json(const sc_drawing *drawing, char **json, sc_error *error);

typedef enum sc_text_align {
    SC_TEXT_LEFT   = 0,
    SC_TEXT_CENTER = 1,
    SC_TEXT_RIGHT  = 2,
} sc_text_align;

typedef enum sc_text_anchor {
    SC_TEXT_TOP    = 0, // the top of the first line
    SC_TEXT_MIDDLE = 1,
    SC_TEXT_BOTTOM = 2, // what the letters of the last line stand on; the tail of a "y" is below
} sc_text_anchor;

// The comments give what the desktop app begins with, and the limits. Units of the font are "unitsPerEm" to the `size`.
// Each character has its own letter. They are not joined or put together, as Arabic needs it, and lines go from left to right.
typedef struct sc_text {
    const char    *text;       // in lines, at most 1000 characters
    double         size;       // 10; 0.1 to 1000. The height of a line in millimetres, which is more than that of a letter.
    double         boldness;   // 0; -500000 to 500000. Moves the edges of letters out by 1 / "unitsPerEm" mm each.
    double         slant;      // 0; -100 to 100. 0.2 looks like italics.
    int32_t        letter_gap; // 0; -20000 to 20000 units of the font
    int32_t        line_gap;   // 0; -20000 to 20000 units of the font
    sc_text_align  align;      // center; of the lines, and which side of the text is at the point where it is placed
    sc_text_anchor anchor;     // middle; the same for the height
    bool           per_letter; // false. Each letter is turned to the surface below it, so that a text goes around a bend.
} sc_text;

// What to make: a text with its font, or a drawing.
typedef struct sc_emboss {
    sc_font       *font; // both are NULL for a drawing
    const sc_text *text;
    sc_drawing    *drawing;        // NULL for a text
    double         width, height;  // of the drawing, 0.01 to 10000. Both from sc_drawing_json() times the same number keep its shape.
    double         depth;          // 0.01 to 10000. The desktop app begins with 1 for a text and 10 for a drawing.
    bool           follow_surface; // false. Bends the front like the surface, and takes `depth` from there.
} sc_emboss;

// A place on the surface of an object, as a ray from the eye hits it.
typedef struct sc_surface_place {
    double point[3];  // on the plate
    double normal[3]; // pointing out of the object, of any length but 0
    double angle;     // 0; in degrees, counterclockwise for someone who looks at the surface. Without it, text stands upright, or has
                      // its top at the back on a surface that is nearly level.
    double distance;  // 0; in millimetres from the surface, outwards. Not used with `follow_surface`.
} sc_surface_place;

// Where it goes.
typedef struct sc_emboss_target {
    uint64_t                object_id; // 0 for a new object in the middle of the plate, and then the rest is not used
    uint64_t                part_id;   // 0 for a new part
    sc_part_type            type;      // printed, negative or modifier. Another type also moves the part into or out of the surface.
    const sc_surface_place *place;     // needed for a new part. NULL leaves a part where it is.
} sc_emboss_target;

// Asked now and then on the thread that made the call, before it returns. True ends the call with SC_CANCELED and without a change.
// Where a function takes this, it can be NULL.
typedef struct sc_cancel {
    void *context;
    bool (*is_canceled)(void *context);
} sc_cancel;

// What sc_project_emboss() would make, as it would stand on the plate, for display. Changes nothing, and fails in the same cases.
// A short text takes a few milliseconds, so this can be called while the user types or drags, and sizes, angles and so on change. What
// follows a surface takes more, on a Mac 0.02 to 0.5 seconds, depending on the size of the object and of the shape.
sc_status sc_project_emboss_preview(sc_project *project, const sc_emboss *emboss, const sc_emboss_target *target, const sc_cancel *cancel,
                                    sc_mesh *mesh, sc_error *error);

// Adds or changes a text or a drawing. A part that is changed keeps its ID, its settings and its filament, and a name that a person gave
// it. New ones are named after the words or the file. What was painted on it is lost when its shape changes.
// NULL `emboss` only moves a part, or changes its type. A text that has letters to turn or a surface to follow needs its font for that,
// and fails with SC_UNSUPPORTED without.
// `object_id` and `part_id` get the IDs of the part and its object, and can be NULL. For the rest, this is like adding a part.
// SC_VALIDATION_ERROR when there would be nothing to see: no letters, or no surface below.
sc_status sc_project_emboss(sc_project *project, const sc_emboss *emboss, const sc_emboss_target *target, const sc_cancel *cancel,
                            uint64_t *object_id, uint64_t *part_id, sc_error *error);

// What a part was made of. `null` for a part that is neither a text nor a drawing.
// {"text": {"text": "Hello", "size": 10, "boldness": 0, "slant": 0, "letterGap": 0, "lineGap": 0, "align": 1, "anchor": 1,
//           "perLetter": false},
//  "font": {"family": "Helvetica Neue", "weight": 700, "italic": false, "file": "HelveticaNeue.ttc", "number": 1},
//  "drawing": null, "depth": 1, "followSurface": false,
//  "place": {"point": [128, 118, 20], "normal": [0, 0, 1], "angle": 0, "distance": 0}}
// A drawing has `null` for "text" and "font", and {"name": "logo", "width": 40.5, "height": 20} as "drawing". All sizes are those on the
// plate, also when the object is scaled, and sc_project_emboss() takes them like this.
// The surface is only looked for within 3 mm of the part, or twice its height. Farther away "distance" is 0, and "point" in the air.
// The project only knows the name of a font: find it on the device, or ask the user for another one, which changes the shape. "file" and
// "number" are null when the text comes from the desktop app.
sc_status sc_project_part_emboss_json(sc_project *project, uint64_t object_id, uint64_t part_id, char **json, sc_error *error);

// --- Painting --------------------------------------------------------------------------------------------------------

// What is painted on the surface of an object. Each kind is on its own, so one place can have several.
typedef enum sc_paint_kind {
    SC_PAINT_SUPPORTS   = 0, // 1: supports are wanted here, 2: none here. Needs the process setting "enable_support"; with a
                             // manual "support_type" there are supports only where the value is 1.
    SC_PAINT_SEAM       = 1, // 1: the seam should be here, 2: not here
    SC_PAINT_FILAMENTS  = 2, // the filament slot + 1
    SC_PAINT_FUZZY_SKIN = 3, // 1: a rough surface
} sc_paint_kind;
// 0 stands for a place that is not painted, for every kind.

typedef enum sc_brush_shape {
    SC_BRUSH_SPHERE   = 0, // everything within `radius`, also around an edge
    SC_BRUSH_CIRCLE   = 1, // what a person sees within `radius`, looking from `camera`
    SC_BRUSH_TRIANGLE = 2, // one triangle
    SC_BRUSH_FILL     = 3, // the surface around the point, up to edges sharper than `angle`. With SC_PAINT_FILAMENTS also only
                           // as far as it has the same colour.
    SC_BRUSH_HEIGHT   = 4, // all around the object, from the height of the point to `height` above it
} sc_brush_shape;

typedef struct sc_brush {
    sc_brush_shape shape;
    int32_t        value;     // what to paint, see sc_paint_kind; 0 takes painting away
    float          radius;    // the desktop app has 0.4 to 8, for the seam from 0.05, for filaments from 0.1
    float          height;    // the desktop app has 0.1 to 8
    float          angle;     // degrees, 0 to 180; the desktop app starts with 30. 180 ignores all edges.
    float          overhangs; // paints only what hangs over more than a wall with this angle to the plate; 0 paints everywhere
    float          camera[3]; // where the person looks from, on the plate
} sc_brush;

// A point a person touched on the object, in the mesh of sc_project_object_mesh() for the object as it stands now.
typedef struct sc_surface_hit {
    uint32_t triangle;
    float    point[3];
} sc_surface_hit;

// Painting on one object. Nothing reaches the project before sc_painting_apply(). Destroy it before the project.
// Removing the object, or changing the shape or the number of its printed parts, ends the painting, and for SC_PAINT_FILAMENTS
// also removing a filament slot: the functions then fail with SC_INVALID_ARGUMENT. Placing the object or its parts is fine.
typedef struct sc_painting sc_painting;

// Starts with what is painted already.
sc_status sc_painting_open(sc_project *project, uint64_t object_id, sc_paint_kind kind, sc_painting **painting, sc_error *error);
void      sc_painting_destroy(sc_painting *painting);

// Paints along the points in this order, and between points that follow each other. So give the points of a finger close to
// each other, and start the next call with the last point of the one before while the finger stays on the object.
// On failure nothing is painted.
sc_status sc_painting_stroke(sc_painting *painting, const sc_brush *brush, const sc_surface_hit *hits, size_t count, sc_error *error);

// Takes everything of this kind away.
sc_status sc_painting_clear(sc_painting *painting, sc_error *error);

// The surface with this value, on the plate like sc_project_object_mesh(). It lies exactly on the object's own surface.
// The engine cuts triangles at the edge of a brush, so they are not those of the object. Empty when there is none.
sc_status sc_painting_mesh(sc_painting *painting, int32_t value, sc_mesh *mesh, sc_error *error);

// Puts the painting into the project, for slicing and saving. `changed` can be NULL. Painting can go on afterwards.
sc_status sc_painting_apply(sc_painting *painting, bool *changed, sc_error *error);

// --- Measuring -------------------------------------------------------------------------------------------------------

// Distances and angles between points, edges, circles and flat surfaces of objects, like "Measure" in the desktop app. It changes
// nothing. Everything is in millimetres on the plate, as the objects stood when it was found: find it again when one has moved.
// Keep it only while the user measures, because it remembers the surface of each object. For a million triangles that takes up to
// half a second at the first point and 500 MB, measured on a Mac. Destroy it before the project.
typedef struct sc_measuring sc_measuring;

sc_status sc_measuring_open(sc_project *project, sc_measuring **measuring, sc_error *error);
void      sc_measuring_destroy(sc_measuring *measuring);

// What can be measured where a person touches an object. One of:
//
// {"id": 1, "type": "point", "point": [118, 118, 20]}
// {"id": 2, "type": "edge", "from": [118, 118, 20], "to": [138, 118, 20], "center": null}
// {"id": 3, "type": "circle", "center": [128, 128, 20], "normal": [0, 0, 1], "radius": 10}
// {"id": 4, "type": "plane", "point": [128, 128, 20], "normal": [0, 0, 1]}
//
// It is the edge or circle that is nearest to the point, if it is nearer than `distance`, or the end of that edge, or else the flat
// surface. The desktop app has a `distance` of 0.5; 0 finds only the flat surface. A finger needs more when the object is small on
// the screen. "center" of an edge is the middle of the regular polygon it belongs to, such as a hexagon, or null.
sc_status sc_measuring_find_json(sc_measuring *measuring, uint64_t object_id, const sc_surface_hit *hit, double distance, char **json,
                                 sc_error *error);

// Any other point, for example one in the middle of an edge or a surface. The JSON is as above.
sc_status sc_measuring_point_json(sc_measuring *measuring, const double point[3], char **json, sc_error *error);

// The triangles of a "plane", to show which surface was found. Empty for the other types.
sc_status sc_measuring_surface(sc_measuring *measuring, uint64_t feature_id, sc_mesh *mesh, sc_error *error);

// Measures between two of them.
//
// {"distance": {"value": 20, "from": [118, 118, 20], "to": [138, 118, 20]}, "direct": null,
//  "angle": {"degrees": 90, "center": [118, 118, 20], "from": [128, 118, 20], "to": [118, 128, 20]}}
// Each can be null. They are what the desktop app shows. "distance" is measured at a right angle where there is one, and then an edge
// or surface goes on beyond its ends; "direct" is the way to the nearest point that really is there, when that is longer. Circles
// count from their centre, but from their line when the other one is a surface. "angle" goes from one point to the other around its
// centre, and is null when both are parallel or one has no direction.
sc_status sc_measuring_result_json(sc_measuring *measuring, uint64_t first_id, uint64_t second_id, char **json, sc_error *error);

// --- Calibrations ----------------------------------------------------------------------------------------------------

// Test prints that show which value of a setting is best, like the menu "Calibration" of the desktop app. A calibration is a project
// with the model for it. What a person does with it: choose the values, print it, find the best place on the print, and save the value
// that belongs to that place.
//
// A test needs other settings than usual prints, and the desktop app writes them into the selected presets. Here they stay with the
// project: nothing that is selected changes, and no other project gets them. They count wherever the settings of this project do, for
// its slices, for sc_project_settings_json() and for the files that are saved from it. Everything else comes from the selected
// presets at that time, as for any project. So changed settings of the presets and another process count too, unless the test needs
// its own value. What a person sets for the plate or an object wins over the test. A test is made for one printer and one
// filament: while another one is selected, its slices and files fail with SC_PRESET_ERROR.
//
// Values are texts as in sc_setting_set(): numbers like "0.02", "1" and "0" for a switch, and a list has an array of them.

// What can be tested with the selected printer and the filament in the first slot, which is the one all tests print with:
// [{"kind": "pressureAdvanceTower", "name": "PA Tower", "group": "Pressure advance", "guide": "https://...", "problem": null,
//   "notes": ["..."], "fields": [
//     {"key": "extruderType", "label": "Extruder type", "type": "choice", "value": "direct", "choices": [
//       {"value": "direct", "label": "DDE", "values": {"start": "0", "end": "0.1", "step": "0.002"}}]},
//     {"key": "start", "label": "Start PA", "type": "number", "value": "0", "min": 0}]}]
// "group" is null for a kind that stands alone. "problem" is why this printer cannot do it; then there are no fields. "notes" are
// worth reading before. "value" is the usual one. "type" is number, numbers (a list), choice or switch. A choice with "values"
// changes the usual values of other fields. "unit", "min", "max", "step" and "note" can be missing; with "step", a value is rounded
// down to a multiple of it. The limits are for the input alone: sc_calibration_check_json() knows what fits together.
sc_status sc_calibrations_json(sc_engine *engine, char **json, sc_error *error);

// Checks what a person chose, without making anything. `values` is a JSON object with the values by key, or NULL. A field that is not
// in it gets its usual value. SC_INVALID_ARGUMENT for a kind or a key that does not exist.
// {"values": {"start": "230", "end": "190"}, "problem": null, "notes": ["..."]}
// "values" has every field, as it will be used. It can differ from what was chosen: a temperature is rounded, and the speed of a VFA
// test can be lowered to what the filament allows. "notes" say so, and warn. "problem" is why it cannot be made. Whether all patterns of
// "pressureAdvancePattern" fit on the plate only shows when they are made.
sc_status sc_calibration_check_json(sc_engine *engine, const char *kind, const char *values, char **json, sc_error *error);

// Makes the test as a new project, with its name and everything on the plate. It takes up to a second. Fails with SC_VALIDATION_ERROR
// and the text of "problem", or SC_UNSUPPORTED when the printer cannot do it.
// It works like any other project, also for undo, but nothing can be added to it and its objects stay there: SC_UNSUPPORTED. The same
// for a file with other plates, because that has the settings of the presets only once, and for arranging "pressureAdvancePattern",
// whose lines go far beyond the small cubes that are its objects.
// sc_project_export_3mf() writes the settings of the test as changes of the presets, as the desktop app does. The engine changes the
// tested value with the height while it slices, and a project file cannot say so. Opened again, a tower is an ordinary model that
// prints everything with the first value, and the lines of "pressureAdvanceLine" are missing. Only "flowRatio" is complete then, and
// "pressureAdvancePattern" with sc_project_plate_take_over(), because its lines are G-code at layers. So keep the kind and the values,
// and make the test again. The file of sc_result_export_3mf(), for the printer, is complete.
sc_status sc_calibration_create(sc_engine *engine, const char *kind, const char *values, sc_project **project, sc_error *error);

// What the project tests, or null when it is no calibration:
// {"kind": "temperature", "name": "Nozzle temperature test", "values": {...}, "printer": "...", "filament": "...", "process": "...",
//  "settings": {"printer": {"resonance_avoidance": "0"}, "filament": {...}, "process": {...}}, "problem": null,
//  "reading": {"text": "Find the block that...", "fields": [{"key": "temperature", "label": "Temperature", "type": "number",
//   "unit": "°C", "min": 190, "max": 230, "step": 5, "value": null}]}, "data": {...}}
// The names are those of the presets it was made with. "settings" are in place of theirs. "problem" is set while the printer or the
// filament is not selected. "reading" is what to look for on the print, and the fields for it, as above; a person has to fill all of
// them in. "data" is for sc_calibration_result_json().
sc_status sc_project_calibration_json(sc_project *project, char **json, sc_error *error);

// What a person found on the print, as settings to save. `calibration` is the JSON of sc_project_calibration_json(); keep it, because
// the project can be gone by the time the print is done. `reading` has a value for each field of "reading".
// [{"kind": "filament", "preset": "...", "key": "pressure_advance", "value": ["0.034"], "before": ["0.02"]}]
// "value" is for sc_setting_set(), when the preset is selected. "before" is what the preset has now, with its changes. Changes nothing.
// SC_VALIDATION_ERROR when the reading cannot be, SC_PRESET_ERROR when a preset is gone.
sc_status sc_calibration_result_json(sc_engine *engine, const char *calibration, const char *reading, char **json, sc_error *error);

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
// The printer's setting "thumbnails" has the sizes and formats of the pictures in the G-code, which are SC_PICTURE_FRONT. As
// in the desktop app, G-code for printers of Bambu Lab has none. Then come the pictures for sc_result_export_3mf(), for every
// printer: each view once, with 512 x 512 pixels. Objects that are outside the plate are not drawn.
sc_status sc_slice_start(sc_project *project, const sc_job_callbacks *callbacks, const sc_picture_source *pictures, sc_job **job,
                         sc_error *error);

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

// Writes the sliced plate as a 3MF, like "Export plate sliced file" in the desktop app: the same G-code with its checksum,
// the filaments it needs, the settings and the pictures, but no models. Printers of Bambu Lab take only this file, and others
// do when their setting "use_3mf" is on. `path` should end in ".gcode.3mf"; add ".3mf" to "filename" of the summary for a name.
// An existing file is only replaced when the new one is complete.
// Addresses and passwords of printers are left out. sc_file_settings_apply() takes its settings, but there is nothing in it for
// sc_project_add_file().
// SC_VALIDATION_ERROR when the printer cannot print the G-code: it leaves the area the printer can reach, or a filament of the
// first layer does not hold on this type of plate. The desktop app refuses these too, but not toolpaths that run into each
// other, although that warning is blocking: ask before you write or send such a file.
sc_status sc_result_export_3mf(const sc_result *result, const char *path, sc_error *error);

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
// The memory of `moves` comes from mmap() and fills whole pages, so Metal can use it directly.
typedef struct sc_preview {
    const sc_preview_move  *moves;
    const sc_preview_layer *layers;
    size_t                  move_count;
    size_t                  layer_count;
} sc_preview;

sc_status sc_result_preview(const sc_result *result, sc_preview *preview, sc_error *error);

// What else is known about each move, to colour the preview by it. Speed, width, height and filament are in sc_preview_move, and
// the time of a layer in sc_preview_layer.
typedef enum sc_preview_value {
    SC_VALUE_ACTUAL_SPEED     = 0, // mm/s at the end of the move, as far as the printer can speed up by then
    SC_VALUE_FLOW             = 1, // mm3/s at the speed the G-code asks for; 0 when nothing is extruded
    SC_VALUE_ACTUAL_FLOW      = 2, // mm3/s at the actual speed
    SC_VALUE_FAN_SPEED        = 3, // percent, of the fan that cools the part
    SC_VALUE_TEMPERATURE      = 4, // of the nozzle, in degrees Celsius
    SC_VALUE_PRESSURE_ADVANCE = 5, // 0 when the G-code does not set it
    SC_VALUE_ACCELERATION     = 6, // mm/s2
    SC_VALUE_JERK             = 7, // mm/s
} sc_preview_value;

// Writes one number for each move of the preview, in the same order. `values` has room for `count` numbers, which must be the
// "move_count" of the preview. It can be memory of the GPU.
sc_status sc_result_preview_values(const sc_result *result, sc_preview_value value, float *values, size_t count, sc_error *error);

#ifdef __cplusplus
}
#endif

#endif // SLICER_CORE_H
