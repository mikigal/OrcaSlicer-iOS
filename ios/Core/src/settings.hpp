// Changed settings of the selected presets.
#pragma once

#include "engine.hpp"

#include <map>
#include <string>
#include <vector>

namespace core {

// The name of the selected preset. Needs a printer, and the slot must exist.
std::string selected_name(sc_engine &engine, sc_preset_kind kind, int32_t slot);

// A preset as it is stored, without changes.
Slic3r::Preset &stored_preset(sc_engine &engine, sc_preset_kind kind, const std::string &name);

// Call after presets were loaded or selected. Forgets the changes of presets that are no longer selected, and puts the
// others back into the presets the engine works with.
void apply_changes(sc_engine &engine);

// The values of a selected preset, with its changes.
Slic3r::DynamicPrintConfig current_config(sc_engine &engine, sc_preset_kind kind, int32_t slot);

// The settings in which a preset read from a file differs from a stored one. What sc_setting_set() would refuse is left out,
// and the reasons go to `refused`.
Slic3r::DynamicPrintConfig find_changes(sc_preset_kind kind, const Slic3r::DynamicPrintConfig &stored,
                                        const Slic3r::DynamicPrintConfig &read, std::vector<Error> &refused);

// The engine keeps one filament with changes, the "edited" one, and reads the others as they are stored. While this
// object lives, those have their changes too.
class ChangedFilaments
{
public:
    explicit ChangedFilaments(sc_engine &engine);
    ~ChangedFilaments();
    ChangedFilaments(const ChangedFilaments &)            = delete;
    ChangedFilaments &operator=(const ChangedFilaments &) = delete;

private:
    std::map<Slic3r::Preset *, Slic3r::DynamicPrintConfig> m_stored;
};

} // namespace core
