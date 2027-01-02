// What the desktop app's rules for settings and its print hosts use from its interface. The rules read the presets of one
// engine and say what is enabled and shown. Everything that would need a person or a window throws.
#pragma once

#include <libslic3r/AppConfig.hpp>
#include <libslic3r/Config.hpp>

#include <wx/string.h>

#include <boost/filesystem/path.hpp>

#include <string>

// The texts stay English. They are the keys of upstream's translations, too.
#define L(text) text
#define _(text) wxString(text)
#define _L(text) wxString(text)
#define _utf8(text) std::string(text)
#define _u8L(text) std::string(text)

enum { wxOK = 1, wxYES = 2, wxNO = 4, wxICON_WARNING = 8 };
enum { wxID_OK = 1, wxID_YES, wxID_NO, wxID_CANCEL };

class wxWindow
{
public:
    virtual ~wxWindow() = default;
};

namespace Slic3r {

class Model;
class PresetBundle;

namespace GUI {

[[noreturn]] void not_available(const std::string &what);

inline wxString from_u8(const std::string &text)
{
    return text;
}

inline std::string into_u8(const wxString &text)
{
    return text.utf8_string();
}

inline wxString file_url_from_path(const boost::filesystem::path &path)
{
    return "file://" + path.string();
}

// There is none. The code that asks for it goes on without.
inline AppConfig *get_app_config()
{
    return nullptr;
}

// Stands for an object that the app does not have.
template<class Object> struct Missing
{
    Object *operator->() const { not_available("This object"); }
};

class Plater : public wxWindow
{
public:
    const DynamicPrintConfig *config() const { not_available("The plater"); }
};

class GUI_App
{
public:
    PresetBundle      *preset_bundle = nullptr;
    Missing<AppConfig> app_config;

    Plater *plater() { not_available("The plater"); }
    Model  &model() { not_available("The model"); }

    wxString current_language_code() const { return "en_US"; }
    wxString current_language_code_safe() const { return "en_US"; }
};

// The app of the current thread. Throws outside of a CurrentApp.
GUI_App &wxGetApp();

// While this object lives, code on this thread sees these presets. Each engine has its own, and several can work at once.
class CurrentApp
{
public:
    explicit CurrentApp(PresetBundle &presets);
    CurrentApp(); // for code that does not ask for presets
    ~CurrentApp();
    CurrentApp(const CurrentApp &)            = delete;
    CurrentApp &operator=(const CurrentApp &) = delete;

private:
    GUI_App  m_app;
    GUI_App *m_previous;
};

class MessageDialog
{
public:
    MessageDialog(wxWindow *parent, const wxString &message, const wxString &title, long style) : m_message(message), m_title(title) {}

    int  ShowModal();
    void SetButtonLabel(int button, const wxString &label) {}
    void show_dsa_button() {}
    bool get_checkbox_state() const { return false; }

private:
    wxString m_message, m_title;
};

} // namespace GUI
} // namespace Slic3r
