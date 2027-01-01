// Changed settings of the selected presets.
#pragma once

#include "engine.hpp"

#include <map>
#include <string>

namespace core {

// Call after presets were loaded or selected. Forgets the changes of presets that are no longer selected, and puts the
// others back into the presets the engine works with.
void apply_changes(sc_engine &engine);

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
