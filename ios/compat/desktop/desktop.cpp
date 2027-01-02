#include "desktop.hpp"

#include <libslic3r/Utils.hpp>
#include <slic3r/GUI/DeviceCore/DevConfigUtil.h>

#include <mutex>
#include <stdexcept>

using namespace Slic3r;

std::string DevPrinterConfigUtil::m_resource_file_path;

static thread_local GUI::GUI_App *s_current_app = nullptr;

void GUI::not_available(const std::string &what)
{
    throw std::logic_error(what + " of the desktop app is not available here.");
}

GUI::GUI_App &GUI::wxGetApp()
{
    if (s_current_app == nullptr)
        not_available("The window");
    return *s_current_app;
}

GUI::CurrentApp::CurrentApp() : m_previous(s_current_app)
{
    s_current_app = &m_app;
}

GUI::CurrentApp::CurrentApp(PresetBundle &presets) : CurrentApp()
{
    // The folder is the same for all engines: the engine library itself keeps it in a global variable.
    static std::once_flag s_once;
    std::call_once(s_once, [] { DevPrinterConfigUtil::InitFilePath(resources_dir()); });
    m_app.preset_bundle = &presets;
}

GUI::CurrentApp::~CurrentApp()
{
    s_current_app = m_previous;
}

int GUI::MessageDialog::ShowModal()
{
    // The rules for the extruder page ask whether to turn off wiping, which firmware retraction cannot do. That is about the
    // values and changes no rule, so the question stays open.
    if (m_title.utf8_string() == "Firmware Retraction")
        return wxID_CANCEL;
    throw std::logic_error("The desktop app would ask here: " + m_message.utf8_string());
}
