#include "upstream_rules.hpp"

#include <desktop.hpp>

#include <libslic3r/IMEXHelpers.hpp>
#include <libslic3r/PrintConfig.hpp>
#include <slic3r/GUI/ConfigManipulation.hpp>
#include <slic3r/GUI/DeviceCore/DevConfigUtil.h>

#include <boost/any.hpp>

#include <algorithm>
#include <cstdint>
#include <memory>
#include <optional>
#include <set>

// Stand-ins for the classes around the functions from Tab.cpp. They record what the rules say and draw nothing.
namespace Slic3r::GUI {
namespace {

// The rules for a page apply only while it is open. Writes down the titles they ask for, so that all pages get their turn.
class Title
{
public:
    bool operator==(const std::string &title) const
    {
        asked.insert(title);
        return title == open;
    }
    bool operator!=(const std::string &title) const { return !(*this == title); }

    std::string                   open;
    mutable std::set<std::string> asked;
};

struct wxBitmap {};
const wxBitmap wxNullBitmap;

struct wxWindowUpdateLocker
{
    explicit wxWindowUpdateLocker(wxWindow *) {}
};

class ComboBox : public wxWindow
{
public:
    struct Item
    {
        wxString                text;
        std::optional<intptr_t> value;
    };

    wxString GetValue() const { return {}; }
    void     SetValue(const wxString &) {}
    size_t   GetCount() const { return items.size(); }
    void     Clear() { items.clear(); }
    void     Append(const wxString &text) { items.push_back({text, {}}); }
    void     Append(const wxString &text, const wxBitmap &, void *data) { items.push_back({text, reinterpret_cast<intptr_t>(data)}); }

    std::vector<Item> items;
};

class Field
{
public:
    explicit Field(const std::string &key) : m_opt(print_config_def.has(key) ? *print_config_def.get(key) : ConfigOptionDef()) {}
    virtual ~Field() = default;

    wxWindow *getWindow() { return window; }
    void      set_value(const boost::any &, bool) {}
    void      update_na_value(const boost::any &) {}
    // Called for overrides in a filament, which are off until a person checks them. What they depend on goes to
    // m_option_state_registry.
    void      toggle(bool) {}

    const ConfigOptionDef m_opt; // the rules cast the "const" away, as in the desktop app
    wxWindow             *window = nullptr;
};

class Choice : public Field
{
public:
    explicit Choice(const std::string &key) : Field(key) { window = &m_box; }

    void set_values(const wxArrayString &names) { m_names = names.items; }

    // The rules either put the values they allow into the definition or the box, or name them in order.
    std::vector<core::SettingChoice> offered() const
    {
        const ConfigOptionDef           &def = *print_config_def.get(m_opt.opt_key);
        std::vector<core::SettingChoice> choices;
        if (!m_names.empty())
            for (size_t i = 0; i < m_names.size(); ++i)
                choices.push_back({def.enum_values.at(i), m_names[i].utf8_string()});
        else if (!m_box.items.empty() && m_box.items.front().value)
            for (const ComboBox::Item &item : m_box.items)
                choices.push_back({def.enum_values.at(*item.value), item.text.utf8_string()});
        else
            for (size_t i = 0; i < m_opt.enum_values.size(); ++i)
                choices.push_back({m_opt.enum_values[i], m_opt.enum_labels.at(i)});

        size_t all = 0;
        for (size_t i = 0; i < choices.size() && i < def.enum_values.size(); ++i)
            all += choices[i] == core::SettingChoice{def.enum_values[i], def.enum_labels[i]};
        return all == def.enum_values.size() ? std::vector<core::SettingChoice>() : choices;
    }

private:
    ComboBox              m_box;
    std::vector<wxString> m_names;
};

struct Option
{
    std::string key;
};

struct Line
{
    template<class Label, class Tooltip> Line(const Label &, const Tooltip &) {}
    void append_option(const Option &option) { options.push_back(option); }

    std::string         label_path;
    std::vector<Option> options;
};

class ConfigOptionsGroup
{
public:
    explicit ConfigOptionsGroup(std::set<std::string> &keys) : m_keys(keys) {}

    Option get_option(const std::string &key, int = -1) const { return {key}; }
    void   append_single_option_line(const std::string &key, const std::string & = {}) { m_keys.insert(key); }
    void append_line(const Line &line)
    {
        for (const Option &option : line.options)
            m_keys.insert(option.key);
    }
    boost::any get_config_value(const DynamicPrintConfig &, const std::string &, int) const { return {}; }
    Field     *get_fieldc(const std::string &, int) const { return nullptr; } // the rules then only skip its value

    struct AnyTitle
    {
        bool operator==(const std::string &) const { return true; }
    } title;

private:
    std::set<std::string> &m_keys;
};
using ConfigOptionsGroupShp = std::shared_ptr<ConfigOptionsGroup>;

class Page
{
public:
    Page() : m_optgroups{new_optgroup()} {}

    const Title &title() const { return m_title; }
    Field       *get_field(const std::string &key, int = -1)
    {
        std::unique_ptr<Field> &field = m_fields[key];
        if (!field) {
            const ConfigOptionDef *def = print_config_def.get(key);
            if (def != nullptr && def->type == coEnum)
                field = std::make_unique<Choice>(key);
            else
                field = std::make_unique<Field>(key);
        }
        return field.get();
    }
    template<class... Args> ConfigOptionsGroupShp new_optgroup(const Args &...) { return std::make_shared<ConfigOptionsGroup>(keys); }

    Title                                         m_title;
    std::map<std::string, std::unique_ptr<Field>> m_fields;
    std::set<std::string>                         keys; // of the settings that were put on the page
    std::vector<ConfigOptionsGroupShp>            m_optgroups;
};
using PageShp = std::shared_ptr<Page>;

struct CheckBox
{
    void Enable(bool) {}
    void SetValue(bool) {}
};

// There is a box for every override.
class OverrideBoxes
{
public:
    size_t    size() const { return 1; }
    CheckBox *operator[](const std::string &) { return &m_box; }
    CheckBox *find(const std::string &) { return &m_box; }
    CheckBox *end() const { return nullptr; }

private:
    CheckBox m_box;
};

struct Button
{
    void Enable() {}
    void Disable() {}
};

struct VariantSwitch
{
    int   GetSelection() const { return variant; }
    void *GetClientData() const { return reinterpret_cast<void *>(intptr_t(variant)); }

    int variant;
};

struct PresetDependencies
{
    std::string key_list, key_condition;
    CheckBox   *checkbox;
    Button     *btn;
};

// Rows with several settings. The desktop app hides a whole row.
const std::vector<std::vector<std::string>> &rows();

class Tab
{
public:
    Tab(Preset::Type type, PresetBundle &presets, PresetCollection &collection, const DynamicPrintConfig &config, int variant, int extruder)
        : m_type(type), m_preset_bundle(&presets), m_presets(&collection), m_config_copy(config), m_switch{variant}, m_extruder(extruder)
    {}
    virtual ~Tab() = default;

    virtual void toggle_options() = 0;

    void toggle_option(const std::string &key, bool enabled, int = -1, const wxString &reason = {})
    {
        core::SettingState &state = states[key];
        state.enabled             = enabled;
        state.disabled_reason     = enabled ? std::string() : reason.utf8_string();
    }
    void toggle_line(const std::string &key, bool visible, int = -1, const wxString &reason = {})
    {
        std::vector<std::string> row = {key};
        for (const std::vector<std::string> &keys : rows())
            if (std::find(keys.begin(), keys.end(), key) != keys.end())
                row = keys;
        for (const std::string &in_row : row) {
            core::SettingState &state = states[in_row];
            state.visible             = visible;
            state.hidden_reason       = visible ? std::string() : reason.utf8_string();
        }
    }
    void set_option_label(const std::string &key, const wxString &label, int = -1)
    {
        const ConfigOptionDef *def = print_config_def.get(key);
        states[key].label          = def != nullptr && def->label == label.utf8_string() ? std::string() : label.utf8_string();
    }
    void compatible_widget_reload(PresetDependencies &deps);

    // All rules, for every page they know.
    void apply_rules()
    {
        toggle_options();
        const std::set<std::string> pages = m_page.title().asked;
        for (const std::string &page : pages) {
            m_page.m_title.open = page;
            toggle_options();
        }
        m_page.m_title.open.clear();
        for (const auto &[key, field] : m_page.m_fields)
            if (const auto *choice = dynamic_cast<const Choice *>(field.get()))
                if (std::vector<core::SettingChoice> choices = choice->offered(); !choices.empty())
                    states[key].choices = std::move(choices);
    }

    std::map<std::string, core::SettingState> states;

protected:
    struct Registry
    {
        void     set_enabled(const std::string &key, bool enabled, const wxString &reason) { tab.toggle_option(key, enabled, -1, reason); }
        wxString description(const std::string &) const { return {}; }

        Tab &tab;
    };

    Field    *get_field(const std::string &key, Page ** = nullptr) { return m_page.get_field(key); }
    wxWindow *parent() { return nullptr; }
    // The desktop app corrects some values on the way. That is not for a rule to do, so it stays in the copy or is dropped.
    void      load_config(const DynamicPrintConfig &) {}
    void      reload_config() {}
    void      update_dirty() {}

    Preset::Type        m_type;
    PresetBundle       *m_preset_bundle;
    PresetCollection   *m_presets;
    DynamicPrintConfig  m_config_copy;
    DynamicPrintConfig *m_config = &m_config_copy;
    Page                m_page;
    Page               *m_active_page = &m_page;
    VariantSwitch       m_switch;
    int                 m_extruder;
    Registry            m_option_state_registry{*this};
    // The app hides settings above its own mode itself, so the rules only add what does not depend on it.
    ConfigOptionMode    m_mode = comDevelop;
    CheckBox            m_check_box;
    Button              m_button;
    PresetDependencies  m_compatible_printers{"compatible_printers", "compatible_printers_condition", &m_check_box, &m_button};
    PresetDependencies  m_compatible_prints{"compatible_prints", "compatible_prints_condition", &m_check_box, &m_button};

    ConfigManipulation  m_config_manipulation{
        nullptr,
        [this](const std::string &key, bool enabled, int, const wxString &reason) { toggle_option(key, enabled, -1, reason); },
        [this](const std::string &key, bool visible, int, const wxString &reason) { toggle_line(key, visible, -1, reason); },
        nullptr,
        nullptr,
        nullptr,
        [this](const std::string &key, const wxString &label, int) { set_option_label(key, label); }};
};

class TabPrint : public Tab
{
public:
    // Preset::TYPE_MODEL is the page for objects and parts.
    TabPrint(PresetBundle &presets, const DynamicPrintConfig &config, int variant, int extruder, Preset::Type type)
        : Tab(type, presets, presets.prints, config, variant, extruder)
    {
        compatible_widget_reload(m_compatible_printers);
        // The only rule outside of Tab.cpp, from ParamsPanel::set_active_tab(). test_setting_rules.cpp checks that it is still so.
        if (type == Preset::TYPE_PRINT)
            toggle_line("print_flow_ratio", false, -1, _L("The process flow ratio cannot be edited in this panel."));
    }
    void toggle_options() override;

private:
    VariantSwitch *m_extruder_switch = &m_switch;
};

class TabFilament : public Tab
{
public:
    TabFilament(PresetBundle &presets, const DynamicPrintConfig &config, int variant, int extruder)
        : Tab(Preset::TYPE_FILAMENT, presets, presets.filaments, config, variant, extruder)
    {
        compatible_widget_reload(m_compatible_printers);
        compatible_widget_reload(m_compatible_prints);
    }
    void toggle_options() override;

private:
    unsigned int selected_variant_index() const { return m_switch.variant; }
    void         update_filament_overrides_page(const DynamicPrintConfig *printers_config);

    VariantSwitch *m_variant_combo = &m_switch;
    OverrideBoxes  m_overrides_options;
};

class TabPrinter : public Tab
{
public:
    TabPrinter(PresetBundle &presets, const DynamicPrintConfig &config, int variant, int extruder)
        : Tab(Preset::TYPE_PRINTER, presets, presets.printers, config, variant, extruder)
    {}
    void toggle_options() override;
    void hide_missing_pages();

private:
    // Edits the modes of printers with several independent toolheads.
    struct ModesCtrl
    {
        void set_applicable(bool applicable)
        {
            for (const char *key : {"imex_mode_names", "imex_mode_active_tools", "imex_mode_gcodes"})
                tab.toggle_line(key, applicable);
        }

        Tab &tab;
    };

    int     get_current_active_extruder() const { return m_extruder; }
    int     extruder_variant_index(int) const { return m_switch.variant; }
    void    update_input_shaper_menu(GCodeFlavor flavor);
    PageShp build_kinematics_page();
    PageShp add_options_page(const std::string &, const std::string &, bool) { return std::make_shared<Page>(); }
    void    append_option_line(const ConfigOptionsGroupShp &group, const std::string &key, const std::string &) { group->append_single_option_line(key); }

    size_t     m_extruders_count = m_config->option<ConfigOptionFloats>("nozzle_diameter")->size();
    ModesCtrl  m_modes{*this};
    ModesCtrl *m_imex_modes_ctrl = &m_modes;
};

void update_option_tooltip(Field *, const wxString &) {}

// The functions from Tab.cpp, then rows() and has_kinematics_page().
#include "upstream_rules.inc"

void TabPrinter::hide_missing_pages()
{
    if (has_kinematics_page(m_config->opt_enum<GCodeFlavor>("gcode_flavor")))
        return;
    const PageShp page = build_kinematics_page();
    for (const std::string &key : page->keys)
        toggle_line(key, false);
}

} // namespace
} // namespace Slic3r::GUI

using namespace Slic3r;

std::map<std::string, core::SettingState> core::upstream_setting_states(PresetBundle &presets, sc_preset_kind kind,
                                                                        const DynamicPrintConfig &config, int variant, int extruder,
                                                                        bool of_object)
{
    const GUI::CurrentApp app(presets);
    switch (kind) {
    case SC_PRESET_PROCESS: {
        GUI::TabPrint tab(presets, config, variant, extruder, of_object ? Preset::TYPE_MODEL : Preset::TYPE_PRINT);
        tab.apply_rules();
        return std::move(tab.states);
    }
    case SC_PRESET_FILAMENT: {
        GUI::TabFilament tab(presets, config, variant, extruder);
        tab.apply_rules();
        return std::move(tab.states);
    }
    case SC_PRESET_PRINTER: {
        GUI::TabPrinter tab(presets, config, variant, extruder);
        tab.apply_rules();
        tab.hide_missing_pages();
        return std::move(tab.states);
    }
    }
    throw std::invalid_argument("Unknown kind of preset.");
}

std::vector<InputShaperType> core::input_shaper_types(GCodeFlavor flavor)
{
    return GUI::input_shaper_types_for_flavor(flavor);
}
