#include "host.hpp"

#include <desktop.hpp>

#include <libslic3r/PrintConfig.hpp>

#include <slic3r/Utils/AstroBox.hpp>
#include <slic3r/Utils/CrealityPrint.hpp>
#include <slic3r/Utils/Duet.hpp>
#include <slic3r/Utils/ESP3D.hpp>
#include <slic3r/Utils/ElegooLink.hpp>
#include <slic3r/Utils/FlashAir.hpp>
#include <slic3r/Utils/Flashforge.hpp>
#include <slic3r/Utils/MKS.hpp>
#include <slic3r/Utils/Moonraker.hpp>
#include <slic3r/Utils/OctoPrint.hpp>
#include <slic3r/Utils/Repetier.hpp>
#include <slic3r/Utils/UltiMaker.hpp>

#include <CoreFoundation/CoreFoundation.h>

#include <nlohmann/json.hpp>

#include <boost/algorithm/string.hpp>
#include <boost/filesystem.hpp>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <functional>
#include <thread>

using nlohmann::json;
namespace fs = boost::filesystem;

namespace hosts {

// --- Answers ---------------------------------------------------------------------------------------------------------

static json parse(const std::string &body)
{
    return json::parse(body, nullptr, false);
}

// Follows keys, and returns the text or number there. Empty when something is missing.
static std::string text_at(const json &object, std::initializer_list<const char *> keys)
{
    const json *at = &object;
    for (const char *key : keys) {
        if (!at->is_object())
            return {};
        const auto found = at->find(key);
        if (found == at->end())
            return {};
        at = &*found;
    }
    return at->is_string() ? at->get<std::string>() : at->is_number() || at->is_boolean() ? at->dump() : std::string();
}

// Upstream finds the reason in Moonraker's answers, and the function is not public.
class MoonrakerReason : public Slic3r::Moonraker
{
public:
    static std::string read(const std::string &body)
    {
        Slic3r::DynamicPrintConfig config;
        for (const char *key : {"print_host", "printhost_apikey", "printhost_cafile"})
            config.set_key_value(key, new Slic3r::ConfigOptionString(""));
        config.set_key_value("printhost_ssl_ignore_revoke", new Slic3r::ConfigOptionBool(false));
        std::string text = MoonrakerReason(&config).format_error(body, {}, 1).utf8_string();
        boost::erase_first(text, "HTTP 1: ");
        return text == body ? std::string() : text;
    }

private:
    explicit MoonrakerReason(Slic3r::DynamicPrintConfig *config) : Moonraker(config) {}
};

std::string reason(const std::string &body)
{
    static constexpr size_t LONGEST = 300;
    const json              answer  = parse(body);
    std::string             text;
    if (answer.is_object()) {
        text = MoonrakerReason::read(body);
        for (const auto &keys : {std::initializer_list<const char *>{"error", "message"}, {"error"}, {"text"}, {"title"}, {"message"}, {"msg"}})
            if (text.empty())
                text = text_at(answer, keys);
    } else if (answer.is_string()) {
        text = answer.get<std::string>();
    } else if (answer.is_discarded() && body.find('<') == std::string::npos) { // not a web page
        text = body;
    }
    boost::trim(text);
    if (text.size() > LONGEST)
        text.clear();
    return text;
}

static bool mentions(const std::string &text, std::initializer_list<const char *> words)
{
    return std::any_of(words.begin(), words.end(), [&](const char *word) { return boost::icontains(text, word); });
}

static bool means_full(const std::string &text)
{
    return mentions(text, {"no space left", "no free space", "not enough space", "not enough free space", "insufficient storage", "storage is full", "disk full", "disk is full", "card full", "card is full"});
}

static bool means_busy(const std::string &text)
{
    return mentions(text, {"is busy", "busy", "already printing", "currently in use", "is loaded, upload not permitted", "currently being printed"});
}

static std::string with_reason(const std::string &message, const std::string &reason)
{
    if (reason.empty())
        return message;
    return message + " It says: " + reason + (std::ispunct((unsigned char) reason.back()) ? "" : ".");
}

// --- Addresses -------------------------------------------------------------------------------------------------------

struct Address
{
    std::string scheme; // http or https
    std::string host;   // with brackets for IPv6
    std::string port;   // can be empty
    std::string path;   // without the slash at the end; can be empty
};

static Address read_address(std::string text)
{
    const auto invalid = [](const std::string &why) { return Error(PH_INVALID_ARGUMENT, "The address is not valid: " + why); };
    boost::trim(text);
    Address      address{"http", {}, {}, {}};
    const size_t scheme = text.find("://");
    if (scheme != std::string::npos) {
        address.scheme = boost::to_lower_copy(text.substr(0, scheme));
        text           = text.substr(scheme + 3);
        if (address.scheme != "http" && address.scheme != "https")
            throw invalid("it has to start with http:// or https://, or with the name of the device.");
    }
    const size_t slash = text.find('/');
    if (slash != std::string::npos) {
        address.path = boost::trim_right_copy_if(text.substr(slash), boost::is_any_of("/"));
        text         = text.substr(0, slash);
    }
    if (text.empty())
        throw invalid("it is empty.");
    for (const unsigned char c : text + address.path) {
        if (c == '@')
            throw invalid("enter the name and the password in their own fields.");
        if (c >= 0x80)
            throw invalid("it has letters that are not possible there. Use the IP address of the printer.");
        if (c <= ' ' || std::strchr("?#%\\\"<>^`{|}", c) != nullptr)
            throw invalid(std::string("it cannot have the character \"") + char(c) + "\".");
    }

    if (std::count(text.begin(), text.end(), ':') > 1 && text.front() != '[')
        text = "[" + text + "]"; // an IPv6 address
    const size_t bracket = text.find(']');
    const size_t colon   = text.find(':', bracket == std::string::npos ? 0 : bracket);
    address.host         = text.substr(0, colon);
    if (colon != std::string::npos) {
        address.port = text.substr(colon + 1);
        const bool is_number = !address.port.empty() && address.port.size() <= 5 && boost::all(address.port, boost::is_digit());
        if (!is_number || std::stoi(address.port) < 1 || std::stoi(address.port) > 65535)
            throw invalid("the port after \":\" has to be a number from 1 to 65535.");
    }
    if (address.host.empty() || (address.host.front() == '[') != (address.host.back() == ']'))
        throw invalid("the name of the device is missing.");
    return address;
}

// --- Names -----------------------------------------------------------------------------------------------------------

static Error bad_name(const std::string &why)
{
    return Error(PH_REJECTED, "The printer cannot take this file name: " + why);
}

static void refuse_characters(const std::string &name, const char *characters)
{
    const size_t at = name.find_first_of(characters);
    if (at != std::string::npos)
        throw bad_name(std::string("it cannot have the character ") + name[at] + " .");
}

static void refuse_other_letters(const std::string &name)
{
    if (std::any_of(name.begin(), name.end(), [](unsigned char c) { return c >= 0x80; }))
        throw bad_name("it can only have letters from A to Z without accents.");
}

static constexpr const char *NOT_ON_FAT = "<>:|?*"; // the file system of SD cards and USB sticks

// Files from a Mac can have "u" and two dots as two letters. Hosts compare names byte by byte, so use the usual form.
static std::string composed(const std::string &name)
{
    CFMutableStringRef text = CFStringCreateMutable(nullptr, 0);
    CFStringRef        part = CFStringCreateWithBytes(nullptr, reinterpret_cast<const UInt8 *>(name.data()), CFIndex(name.size()), kCFStringEncodingUTF8, false);
    if (part == nullptr) {
        CFRelease(text);
        throw bad_name("it is not valid text.");
    }
    CFStringAppend(text, part);
    CFStringNormalize(text, kCFStringNormalizationFormC);
    std::string result(size_t(CFStringGetMaximumSizeForEncoding(CFStringGetLength(text), kCFStringEncodingUTF8)) + 1, '\0');
    CFStringGetCString(text, result.data(), CFIndex(result.size()), kCFStringEncodingUTF8);
    result.resize(std::strlen(result.c_str()));
    CFRelease(part);
    CFRelease(text);
    return result;
}

// What no host can store, or what would be read as a folder or as the end of the name.
std::string Host::checked_name(const std::string &name, bool) const
{
    for (const unsigned char c : name)
        if (c < 0x20 || c == 0x7F)
            throw bad_name("it has an invisible character.");
    refuse_characters(name, "/\\\"");
    if (name.size() > 200) // file systems allow 255 bytes, and some hosts add to the name while they receive
        throw bad_name("it is too long.");
    return name;
}

// --- Host ------------------------------------------------------------------------------------------------------------

std::string Host::device() const
{
    return read_address(m_printer.address).host;
}

std::string Host::url(const std::string &path) const
{
    const Address address = read_address(m_printer.address);
    return address.scheme + "://" + address.host + (address.port.empty() ? "" : ":" + address.port) + address.path + "/" + path;
}

std::optional<Error> Host::error_of(const Operation &operation) const
{
    return operation.exchanges.empty() ? std::nullopt : error_of(operation.exchanges.back());
}

std::optional<Error> Host::error_of(const Exchange &last) const
{
    switch (last.problem) {
    case Problem::None: break;
    case Problem::Canceled: return Error(PH_CANCELED, "Canceled.");
    case Problem::Unreachable: return Error(PH_UNREACHABLE, last.text);
    case Problem::Interrupted: return Error(PH_INTERRUPTED, last.text);
    case Problem::NotAllowed: return Error(PH_NOT_ALLOWED, last.text);
    case Problem::Redirect:
    case Problem::TooLong: return Error(PH_REJECTED, last.text);
    case Problem::Address:
    case Problem::File: return Error(PH_INVALID_ARGUMENT, last.text);
    case Problem::Certificate:
        return Error(PH_UNTRUSTED_CERTIFICATE,
                     m_printer.certificate.empty() ?
                         "The certificate of " + device() + " is not known. Compare its fingerprint with the one the printer shows." :
                         "The certificate of " + device() + " has changed. This can be after an update, or because another device answers.",
                     last.text);
    }
    if (last.status < 300 || last.status == 304)
        return std::nullopt;
    const std::string why  = reason(last.body);
    const std::string code = std::to_string(last.status);
    const std::string what = device();
    if (means_full(why))
        return Error(PH_STORAGE_FULL, with_reason("The storage of the printer is full.", why));
    switch (last.status) {
    case 401: return Error(PH_WRONG_CREDENTIALS, with_reason(what + " does not accept the login.", why));
    case 403:
        if (means_busy(why))
            return Error(PH_BUSY, with_reason("The printer is busy.", why));
        return Error(PH_NOT_ALLOWED, with_reason(what + " does not allow this.", why));
    case 404: return Error(PH_REJECTED, with_reason(what + " does not know this request. Check the address and the kind of connection.", why));
    case 409:
    case 423:
    case 503: return Error(PH_BUSY, with_reason("The printer is busy or not ready.", why));
    case 413:
    case 507: return Error(PH_STORAGE_FULL, with_reason("The file is too large for the free space.", why));
    default:
        if (means_busy(why))
            return Error(PH_BUSY, with_reason("The printer is busy.", why));
        return Error(PH_REJECTED, with_reason(what + " refused the request (HTTP " + code + ").", why));
    }
}

void Host::run(const ph_canceler *canceler, const std::function<void(Operation &)> &body) const
{
    const auto operation   = std::make_shared<Operation>(canceler);
    operation->certificate = boost::to_upper_copy(m_printer.certificate);
    operation->ports       = m_printer.ports;
    operation->patience    = Patience(m_printer.patience);
    if (m_printer.approval)
        operation->patience.approval = *m_printer.approval;
    if (!m_printer.secret.empty())
        operation->secrets.push_back(m_printer.secret);
    const Operation::Scope       scope(operation);
    const Slic3r::GUI::CurrentApp app;

    const auto fail = [&](const Error &error) { throw Error(error.status, operation->without_secrets(error.what()), error.fingerprint); };
    if (operation->canceled())
        throw Error(PH_CANCELED, "Canceled.");
    try {
        body(*operation);
    } catch (const Error &error) {
        if (operation->canceled())
            throw Error(PH_CANCELED, "Canceled.");
        fail(error);
    } catch (const std::bad_alloc &) {
        throw;
    } catch (const std::exception &exception) {
        // Upstream throws for a few answers it cannot use.
        if (operation->canceled())
            throw Error(PH_CANCELED, "Canceled.");
        const std::optional<Error> transport = error_of(*operation);
        fail(transport ? *transport : Error(PH_REJECTED, exception.what()));
    }
}

Identity Host::identify(const ph_canceler *canceler) const
{
    Identity identity;
    run(canceler, [&](Operation &operation) { identity = do_identify(operation); });
    return identity;
}

Access Host::pair(const Applicant &applicant, const std::function<void()> &asked, const ph_canceler *canceler) const
{
    for (const std::string *name : {&applicant.application, &applicant.user})
        if (name->find_first_not_of(' ') == std::string::npos || std::any_of(name->begin(), name->end(), [](unsigned char c) { return c < 0x20 || c == 0x7F; }))
            throw Error(PH_INVALID_ARGUMENT, "ph_pair: the names of the app and the user are for people and cannot be empty or have line breaks");
    Access access;
    run(canceler, [&](Operation &operation) { access = do_pair(operation, applicant, asked); });
    return access;
}

Access Host::do_pair(Operation &, const Applicant &, const std::function<void()> &) const
{
    throw Error(PH_NOT_ALLOWED, "Only an UltiMaker can be asked for access. Enter the login for this kind of connection.");
}

std::vector<Unit> Host::units(const ph_canceler *canceler) const
{
    std::vector<Unit> units;
    run(canceler, [&](Operation &operation) { units = do_list_units(operation); });
    return units;
}

std::vector<Unit> Host::do_list_units(Operation &) const
{
    throw Error(PH_NOT_ALLOWED, "Only a Repetier-Server can have several printers.");
}

Sent Host::send(const File &file, const std::function<void(double)> &progress, const ph_canceler *canceler) const
{
    boost::system::error_code error;
    const uintmax_t           size = fs::file_size(file.path, error);
    if (error)
        throw Error(PH_INVALID_ARGUMENT, "The file to send cannot be read.");
    if (size == 0)
        throw Error(PH_INVALID_ARGUMENT, "The file to send is empty.");

    if (file.name.find_first_not_of(". ") == std::string::npos)
        throw bad_name("it is empty.");
    File              checked   = file;
    const std::string extension = fs::path(file.path).extension().string();
    checked.name                = boost::trim_copy(composed(checked.name));
    if (!boost::iends_with(checked.name, extension))
        checked.name += extension;
    checked.name = checked_name(checked.name, file.start);

    Sent sent;
    run(canceler, [&](Operation &operation) { sent = do_send(operation, checked, progress); });
    return sent;
}

// --- Hosts that upstream has a class for -----------------------------------------------------------------------------

namespace {

class UpstreamHost : public Host
{
public:
    using Host::Host;

protected:
    virtual std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const = 0;
    virtual Identity                           read_identity(Operation &operation, const Slic3r::PrintHost &host) const { return {}; }
    virtual void fill(Operation &operation, const Slic3r::PrintHost &host, const File &file, Slic3r::PrintHostUpload &upload) const {}
    virtual bool is_upload(const std::string &path) const = 0;
    // Whether the host took the file, when the answer to the upload is not an HTTP error.
    virtual bool is_accepted(const Exchange &exchange) const { return true; }
    // Reads the answer to the upload, and throws when the host says there that something did not work.
    virtual Sent read_result(const Exchange &arrival, const File &file) const { return {file.name, file.start}; }
    // An error that the host reports in an answer that is not one, or over another connection.
    virtual Error refusal(const std::string &message) const { return Error(PH_REJECTED, message); }

    Identity do_identify(Operation &operation) const override
    {
        const auto host = make_host();
        check(operation, *host);
        return read_identity(operation, *host);
    }

    Sent do_send(Operation &operation, const File &file, const std::function<void(double)> &progress) const override
    {
        const auto              host = make_host();
        Slic3r::PrintHostUpload upload;
        upload.source_path = file.path;
        upload.upload_path = file.name;
        upload.post_action = file.start ? Slic3r::PrintHostPostUploadAction::StartPrint : Slic3r::PrintHostPostUploadAction::None;
        fill(operation, *host, file, upload);

        // Not from upstream's classes, because some of them only tell about it now and then.
        const double size = double(fs::file_size(file.path));
        double       last = 0, before = 0; // `before` is for a file that goes in parts
        operation.sending = [&](const std::string &path, double sent, double total, bool part_arrived) {
            if (!is_upload(path))
                return;
            const double fraction = (before + sent) / std::max(size, before + total);
            if (part_arrived)
                before += total;
            if (fraction > last && progress)
                progress(last = fraction);
        };
        std::string message;
        bool        failed = false;
        const bool  done   = host->upload(
            std::move(upload), [](Slic3r::Http::Progress, bool &) {},
            [&](wxString text) {
                failed  = true;
                message = text.utf8_string();
            },
            [](wxString, wxString) {});
        operation.sending = nullptr;
        if (operation.canceled())
            throw Error(PH_CANCELED, "Canceled.");

        // The last one, because a file can go in parts. When it has arrived, an error is about the start of the print.
        const auto arrival = std::find_if(operation.exchanges.rbegin(), operation.exchanges.rend(),
                                          [&](const Exchange &exchange) { return is_upload(exchange.path); });
        const bool arrived = arrival != operation.exchanges.rend() && arrival->problem == Problem::None && arrival->status / 100 == 2 &&
                             is_accepted(*arrival);
        // ESP3D's class says that a file without a start failed, but tells no error.
        if (!failed && (done || arrived)) {
            if (!arrived)
                throw Error(PH_REJECTED, device() + " gave no clear answer. Check whether the file arrived.");
            const Sent sent = read_result(*arrival, file);
            if (progress && last < 1)
                progress(1);
            return sent;
        }
        // Some classes still send something after a failed upload, and that is not what counts.
        const bool           sent  = arrival != operation.exchanges.rend();
        std::optional<Error> error = !sent ? error_while_reading(operation) : arrived ? error_of(operation) : error_of(*arrival);
        if (error && error->status == PH_UNREACHABLE && before > 0)
            error = Error(PH_INTERRUPTED, "The connection to " + device() + " broke off while sending.");
        if (!error)
            error = refusal(message.empty() ? device() + " did not accept the file." : first_line(message));
        if (arrived && file.start)
            throw not_started(*error);
        throw *error;
    }

    static Error not_started(const Error &error)
    {
        return Error(error.status == PH_INTERRUPTED || error.status == PH_UNREACHABLE ? PH_REJECTED : error.status,
                     std::string("The file is on the printer, but the print did not start. ") + error.what());
    }

    Error unexpected(const std::string &why = {}) const
    {
        return Error(PH_REJECTED, with_reason(device() + " answers, but not as expected. Check the address and the kind of connection.", why));
    }

    // Upstream's errors can have an answer or other advice after the first line.
    static std::string first_line(std::string message)
    {
        boost::trim(message);
        return message.substr(0, message.find('\n'));
    }

    std::unique_ptr<Slic3r::PrintHost> make_host() const
    {
        Slic3r::DynamicPrintConfig config;
        const auto                 set = [&](const char *key, const std::string &value) {
            config.set_key_value(key, new Slic3r::ConfigOptionString(value));
        };
        set("print_host", host_address());
        set("print_host_webui", "");
        set("printhost_apikey", m_printer.secret);
        set("printhost_cafile", "");
        set("printhost_port", m_printer.unit);
        set("printhost_user", m_printer.user);
        set("printhost_password", m_printer.secret);
        set("printer_model", m_printer.model);
        set("flashforge_serial_number", m_printer.serial);
        config.set_key_value("printhost_ssl_ignore_revoke", new Slic3r::ConfigOptionBool(false));
        config.set_key_value("printhost_authorization_type",
                             new Slic3r::ConfigOptionEnum<Slic3r::AuthorizationType>(m_printer.user.empty() ? Slic3r::atKeyPassword : Slic3r::atUserPassword));
        config.set_key_value("gcode_flavor", new Slic3r::ConfigOptionEnum<Slic3r::GCodeFlavor>(Slic3r::gcfMarlinLegacy));
        return make(config);
    }

    virtual std::string host_address() const
    {
        std::string address = url("");
        address.pop_back();
        return address;
    }

    // Nothing was sent yet, so when something is not allowed, it is the login.
    std::optional<Error> error_while_reading(const Operation &operation) const
    {
        std::optional<Error> error = error_of(operation);
        if (error && error->status == PH_NOT_ALLOWED && operation.exchanges.back().status == 403)
            error->status = PH_WRONG_CREDENTIALS;
        return error;
    }

    // Upstream's connection test.
    void check(const Operation &operation, const Slic3r::PrintHost &host) const
    {
        wxString message;
        if (host.test(message))
            return;
        if (const std::optional<Error> error = error_while_reading(operation))
            throw *error;
        if (operation.exchanges.empty()) // over another connection than HTTP
            throw Error(PH_UNREACHABLE, "Nobody answers at " + device() + "." + (message.empty() ? "" : " (" + first_line(message.utf8_string()) + ")"));
        throw message.empty() ? unexpected() : refusal(first_line(message.utf8_string()));
    }

    // For printers that only speak plain HTTP at a fixed path. Upstream puts "http://" in front itself.
    static void require_plain(Printer &printer, const std::string &name, bool port)
    {
        const Address address = read_address(printer.address);
        if (address.scheme == "https")
            throw Error(PH_INVALID_ARGUMENT, name + " has no safe connection. Enter the address without https://.");
        if (!address.path.empty())
            throw Error(PH_INVALID_ARGUMENT, "The address is not valid: for " + name + ", it cannot have a \"/\".");
        if (!port && !address.port.empty())
            throw Error(PH_INVALID_ARGUMENT, "The address is not valid: " + name + " has a fixed port. Enter the address without \":\".");
        printer.address = address.host + (address.port.empty() ? "" : ":" + address.port);
    }
};

static std::string version_text(const Operation &operation)
{
    return operation.exchanges.empty() ? std::string() : text_at(parse(operation.exchanges.back().body), {"text"});
}

class OctoPrintHost : public UpstreamHost
{
public:
    using UpstreamHost::UpstreamHost;

protected:
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        if (m_printer.kind == "astrobox")
            return std::make_unique<Slic3r::AstroBox>(&config);
        return std::make_unique<Slic3r::OctoPrint>(&config);
    }
    Identity read_identity(Operation &operation, const Slic3r::PrintHost &) const override { return {{}, {}, version_text(operation)}; }
    bool     is_upload(const std::string &path) const override { return boost::ends_with(path, "/api/files/local"); }
    Sent     read_result(const Exchange &arrival, const File &file) const override
    {
        const json answer = parse(arrival.body);
        // False when it is printing already, or not connected to the printer. The file is there then.
        if (file.start && text_at(answer, {"effectivePrint"}) == "false")
            throw not_started(Error(PH_BUSY, "The printer is printing already, or it is not connected to " + device() + "."));
        const std::string name = text_at(answer, {"files", "local", "name"});
        return {name.empty() ? file.name : name, file.start};
    }
};

class PrusaLinkHost : public UpstreamHost
{
public:
    using UpstreamHost::UpstreamHost;

protected:
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        return std::make_unique<Slic3r::PrusaLink>(&config);
    }

    std::string checked_name(const std::string &name, bool start) const override
    {
        refuse_characters(name, NOT_ON_FAT);
        return Host::checked_name(name, start);
    }

    Identity read_identity(Operation &operation, const Slic3r::PrintHost &) const override
    {
        Identity identity{{}, {}, version_text(operation)};
        // Old versions do not have it. But the version can be open to everybody, and this is not.
        auto http = Slic3r::Http::get(url("api/v1/info"));
        if (m_printer.user.empty())
            http.header("X-Api-Key", m_printer.secret);
        else
            http.auth_digest(m_printer.user, m_printer.secret);
        http.perform_sync();
        const Exchange &answer = operation.exchanges.back();
        if (answer.problem != Problem::None || answer.status == 401 || answer.status == 403)
            throw *error_of(operation);
        identity.serial = text_at(parse(answer.body), {"serial"});
        return identity;
    }

    void fill(Operation &operation, const Slic3r::PrintHost &host, const File &file, Slic3r::PrintHostUpload &upload) const override
    {
        wxArrayString paths, names;
        if (!host.get_storage(paths, names)) // throws when none can be used
            return;                          // an old version with one storage only
        const json      answer = parse(operation.exchanges.back().body);
        const uintmax_t size   = fs::file_size(file.path);
        for (const wxString &path : paths.items) {
            bool fits = true;
            if (answer.is_object() && answer.contains("storage_list"))
                for (const json &storage : answer["storage_list"])
                    if (text_at(storage, {"path"}) == path.utf8_string() && storage.contains("free_space") && storage["free_space"].is_number())
                        fits = storage["free_space"].get<double>() >= double(size);
            if (fits) {
                upload.storage = path.utf8_string();
                return;
            }
        }
        throw Error(PH_STORAGE_FULL, "The storage of the printer does not have enough free space for this file.");
    }

    Error refusal(const std::string &message) const override
    {
        return Error(means_full(message) ? PH_STORAGE_FULL : PH_REJECTED, message);
    }

    bool is_upload(const std::string &path) const override
    {
        return path.find("/api/files/") != std::string::npos || path.find("/api/v1/files/") != std::string::npos;
    }
};

class MoonrakerHost : public UpstreamHost
{
public:
    using UpstreamHost::UpstreamHost;

protected:
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        return std::make_unique<Slic3r::Moonraker>(&config);
    }
    Identity read_identity(Operation &operation, const Slic3r::PrintHost &) const override
    {
        const std::string version = text_at(parse(operation.exchanges.back().body), {"result", "moonraker_version"});
        return {{}, {}, version.empty() ? "Moonraker" : "Moonraker " + version};
    }
    bool is_upload(const std::string &path) const override { return boost::ends_with(path, "/server/files/upload"); }
    Sent read_result(const Exchange &arrival, const File &file) const override
    {
        const json        answer = parse(arrival.body);
        const std::string name   = text_at(answer, {"item", "path"});
        // With a job queue, Moonraker can take a print that it cannot start yet.
        const bool queued = text_at(answer, {"print_queued"}) == "true" && text_at(answer, {"print_started"}) != "true";
        return {name.empty() ? file.name : name, file.start && !queued};
    }
};

class DuetHost : public UpstreamHost
{
public:
    using UpstreamHost::UpstreamHost;

protected:
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        return std::make_unique<Slic3r::Duet>(&config);
    }
    std::string checked_name(const std::string &name, bool start) const override
    {
        refuse_characters(name, NOT_ON_FAT);
        if (start) // the name is in a G-code command then, where RepRapFirmware reads it as "the next letter is a small one"
            refuse_characters(name, "'");
        return Host::checked_name(name, start);
    }
    Identity read_identity(Operation &operation, const Slic3r::PrintHost &) const override
    {
        for (const Exchange &exchange : operation.exchanges) {
            const std::string board = text_at(parse(exchange.body), {"boardType"});
            if (!board.empty())
                return {{}, {}, "RepRapFirmware on " + board};
        }
        return {};
    }
    bool is_upload(const std::string &path) const override
    {
        return boost::ends_with(path, "/rr_upload") || path.find("/machine/file/") != std::string::npos;
    }
    bool is_accepted(const Exchange &exchange) const override
    {
        return boost::ends_with(exchange.path, "/rr_upload") ? text_at(parse(exchange.body), {"err"}) == "0" : exchange.status == 201;
    }
    Error refusal(const std::string &message) const override
    {
        if (boost::starts_with(message, "Wrong password"))
            return Error(PH_WRONG_CREDENTIALS, device() + " does not accept the password.");
        if (boost::starts_with(message, "Could not get resources"))
            return Error(PH_BUSY, "Too many devices are connected to the printer. Close one of them and try again.");
        return Error(PH_REJECTED, "The printer could not store the file. Its storage can be full, or the card is missing.");
    }
};

class CrealityHost : public UpstreamHost
{
public:
    using UpstreamHost::UpstreamHost;

protected:
    class Class : public Slic3r::CrealityPrint
    {
    public:
        explicit Class(Slic3r::DynamicPrintConfig *config) : CrealityPrint(config) { ws_settings.port = Operation::port(ws_settings.port); }
    };
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override { return std::make_unique<Class>(&config); }
    Identity                           read_identity(Operation &operation, const Slic3r::PrintHost &) const override
    {
        const std::string code = text_at(parse(operation.exchanges.back().body), {"model"});
        if (code.empty())
            throw Error(PH_REJECTED, device() + " answers, but not like a Creality printer. Check the address and the kind of connection.");
        const std::string name = Slic3r::CrealityPrint::model_display_name(code);
        return {"Creality " + (name.empty() ? code : name), {}, {}};
    }
    bool is_upload(const std::string &path) const override { return path.find("/upload/") != std::string::npos; }
    Sent read_result(const Exchange &, const File &file) const override { return {boost::replace_all_copy(file.name, " ", "_"), file.start}; }
};

class ElegooHost : public UpstreamHost
{
public:
    explicit ElegooHost(Printer printer) : UpstreamHost(std::move(printer)) {}

protected:
    static constexpr const char *SECOND_MODEL = "Elegoo Centauri Carbon 2";

    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        config.set_key_value("printer_model", new Slic3r::ConfigOptionString(is_second() ? SECOND_MODEL : m_printer.model));
        return std::make_unique<Slic3r::ElegooLink>(&config);
    }

    // The Centauri Carbon 2 speaks another protocol than the others. Upstream knows it from the preset. Ask when nobody knows.
    bool is_second() const
    {
        const std::shared_ptr<Operation> operation = Operation::current();
        if (!m_printer.model.empty())
            return boost::starts_with(m_printer.model, "Elegoo Centauri") && boost::ends_with(boost::trim_right_copy(m_printer.model), "2");
        const auto asked = [&] {
            return std::find_if(operation->exchanges.begin(), operation->exchanges.end(),
                                [](const Exchange &exchange) { return boost::ends_with(exchange.path, "/system/info"); });
        };
        if (asked() == operation->exchanges.end()) {
            const std::string token = m_printer.secret.empty() ? "123456" : m_printer.secret;
            auto              http  = Slic3r::Http::get(url("system/info?X-Token=" + Slic3r::Http::url_encode(token)));
            http.header("X-Token", token).header("Accept", "application/json").perform_sync();
            if (operation->exchanges.back().problem != Problem::None)
                throw *error_of(*operation);
        }
        const auto answer = asked();
        return answer->status == 401 || answer->status == 403 || parse(answer->body).contains("error_code");
    }

    std::string checked_name(const std::string &name, bool start) const override
    {
        refuse_characters(name, NOT_ON_FAT);
        return Host::checked_name(name, start);
    }

    Identity read_identity(Operation &operation, const Slic3r::PrintHost &host) const override
    {
        const json answer = parse(operation.exchanges.back().body);
        if (answer.is_object() && answer.contains("system_info"))
            return {SECOND_MODEL, text_at(answer, {"system_info", "sn"}), {}};
        return {{}, {}, version_text(operation)};
    }

    void fill(Operation &, const Slic3r::PrintHost &host, const File &file, Slic3r::PrintHostUpload &upload) const override
    {
        if (file.start && !host.get_post_upload_actions().has(Slic3r::PrintHostPostUploadAction::StartPrint))
            throw Error(PH_NOT_ALLOWED, "This printer cannot start a print over the network connection. Send the file only, and start it at the printer. Nothing was sent.");
        upload.extended_info = {{"timeLapse", file.timelapse ? "1" : "0"}, {"heatedBedLeveling", file.level ? "1" : "0"}, {"bedType", "0"}};
    }

    bool is_upload(const std::string &path) const override
    {
        return boost::ends_with(path, "/upload") || boost::ends_with(path, "/api/files/local");
    }
    bool is_accepted(const Exchange &exchange) const override
    {
        const json answer = parse(exchange.body);
        return boost::ends_with(exchange.path, "/uploadFile/upload") ? text_at(answer, {"code"}) == "000000" :
               boost::ends_with(exchange.path, "/upload")            ? text_at(answer, {"error_code"}) == "0" :
                                                                       true;
    }

    Error refusal(const std::string &message) const override
    {
        return Error(means_busy(message) ? PH_BUSY : means_full(message) ? PH_STORAGE_FULL : PH_REJECTED, message);
    }
};

class FlashforgeHost : public UpstreamHost
{
public:
    explicit FlashforgeHost(Printer printer) : UpstreamHost(std::move(printer))
    {
        require_plain(m_printer, "Flashforge", false);
        // Without them upstream uses the old protocol, which has no progress, no errors and the whole file in memory.
        if (m_printer.serial.empty() || m_printer.secret.empty())
            throw Error(PH_WRONG_CREDENTIALS, "Flashforge needs the serial number and the access code. The printer shows both in its network settings.");
    }

protected:
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        return std::make_unique<Slic3r::Flashforge>(&config);
    }
    std::string checked_name(const std::string &name, bool start) const override
    {
        refuse_characters(name, "<>[]:|?*"); // upstream would make "_" of them
        return Host::checked_name(name, start);
    }
    Identity read_identity(Operation &operation, const Slic3r::PrintHost &) const override
    {
        const json answer = parse(operation.exchanges.back().body);
        return {text_at(answer, {"detail", "model"}), m_printer.serial, text_at(answer, {"detail", "firmwareVersion"})};
    }
    void fill(Operation &, const Slic3r::PrintHost &, const File &file, Slic3r::PrintHostUpload &upload) const override
    {
        upload.extended_info = {{"levelingBeforePrint", file.level ? "1" : "0"},
                                {"timeLapseVideo", file.timelapse ? "1" : "0"},
                                {"flowCalibration", file.calibrate ? "1" : "0"},
                                {"useMatlStation", "0"},
                                {"gcodeToolCnt", "0"}};
    }
    bool is_upload(const std::string &path) const override { return boost::ends_with(path, "/uploadGcode"); }
    bool is_accepted(const Exchange &exchange) const override
    {
        const json        answer = parse(exchange.body);
        const std::string code   = text_at(answer, {"code"});
        return answer.is_object() && (code.empty() || code == "0");
    }
    Error refusal(const std::string &message) const override
    {
        const ph_status status = mentions(message, {"access code", "check code", "checkcode", "serial number", "SN is different"}) ? PH_WRONG_CREDENTIALS :
                                 means_busy(message)                                                                              ? PH_BUSY :
                                 means_full(message)                                                                              ? PH_STORAGE_FULL :
                                                                                                                                    PH_REJECTED;
        return Error(status, message);
    }
};

class UltiMakerHost : public UpstreamHost
{
public:
    explicit UltiMakerHost(Printer printer) : UpstreamHost(std::move(printer))
    {
        require_plain(m_printer, "UltiMaker", true);
    }

protected:
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        return std::make_unique<Slic3r::UltiMaker>(&config);
    }
    std::string host_address() const override { return m_printer.address; }
    Identity    read_identity(Operation &operation, const Slic3r::PrintHost &) const override
    {
        for (const Exchange &exchange : operation.exchanges)
            if (boost::ends_with(exchange.path, "/system/variant"))
                return {boost::trim_copy_if(exchange.body, boost::is_any_of("\" \r\n")), {}, {}};
        return {};
    }
    Identity do_identify(Operation &operation) const override
    {
        require_access();
        return UpstreamHost::do_identify(operation);
    }

    // Upstream asks for access in generate_auth_creds(). That gives the printer the name of the desktop app to show, and returns the
    // key in a translated sentence, so ask() is ours. Whether a person has decided comes from upstream's auth_status(). Upstream
    // itself does not wait: there the person presses "Test" afterwards.
    Access do_pair(Operation &operation, const Applicant &applicant, const std::function<void()> &asked) const override
    {
        check_model(operation);
        const Access access = ask(operation, applicant);
        asked();
        wait_for_person(operation, access);
        return access;
    }

    // Nobody should walk to a printer that UltiMaker::test() refuses afterwards.
    void check_model(const Operation &operation) const
    {
        Slic3r::Http::get(url("api/v1/system/variant")).perform_sync();
        if (const std::optional<Error> error = error_of(operation))
            throw *error;
        const json        answer = parse(operation.exchanges.back().body);
        const std::string model  = answer.is_string() ? answer.get<std::string>() : std::string();
        if (boost::starts_with(model, "Ultimaker 3") || model == "Ultimaker S5")
            return;
        if (boost::istarts_with(model, "Ultimaker") && model.size() < 50)
            throw Error(PH_REJECTED, device() + " is an " + model + ", and files can only go to an UltiMaker 3 or S5.");
        throw unexpected();
    }

    // For the description of this API, see ios/Printers/mock/hosts/ultimaker.py. It has an "exclusion_key" too, with which a new key
    // replaces the one before. That would be the one of another iPhone, so it is not sent.
    Access ask(Operation &operation, const Applicant &applicant) const
    {
        auto http = Slic3r::Http::post(url("api/v1/auth/request"));
        http.set_post_body("application=" + Slic3r::Http::url_encode(applicant.application) + "&user=" + Slic3r::Http::url_encode(applicant.user));
        http.perform_sync();
        const Exchange &exchange = operation.exchanges.back();
        const json      answer   = parse(exchange.body);
        const Access    access{text_at(answer, {"id"}), text_at(answer, {"key"})};
        if (!access.secret.empty())
            operation.secrets.push_back(access.secret);
        if (const std::optional<Error> error = error_of(exchange))
            throw *error;
        // The ID becomes a part of addresses, and both have to be good for ph_connection_create().
        const bool is_id = !access.user.empty() && access.user == Slic3r::Http::url_encode(access.user) && access.user.find_first_not_of('.') != std::string::npos;
        if (!is_id || access.secret.empty() || access.secret.find_first_of("\r\n") != std::string::npos)
            throw unexpected();
        return access;
    }

    void wait_for_person(const Operation &operation, const Access &access) const
    {
        using Clock = std::chrono::steady_clock;
        const auto seconds_since = [](Clock::time_point time) { return std::chrono::duration<double>(Clock::now() - time).count(); };
        Printer    printer       = m_printer;
        printer.user             = access.user;
        printer.secret           = access.secret;
        const auto                       host = UltiMakerHost(printer).make_host();
        const auto                       start = Clock::now();
        std::optional<Clock::time_point> broken; // since when the connection does not work
        while (true) {
            const std::string status = static_cast<const Slic3r::UltiMaker &>(*host).auth_status();
            const Exchange   &answer = operation.exchanges.back();
            if (status == "authorized")
                return;
            if (status == "unauthorized")
                throw Error(PH_REFUSED, "The access was refused on the printer's screen. Ask again if this was a mistake.");
            if (answer.problem == Problem::Unreachable || answer.problem == Problem::Interrupted || answer.status >= 500) {
                // The person is on the way with the iPhone in the pocket, or the printer starts again.
                if (!broken)
                    broken = Clock::now();
                if (seconds_since(*broken) > operation.patience.transfer)
                    throw *error_of(answer);
            } else if (status != "waiting") {
                const std::optional<Error> error = error_of(answer);
                throw error ? *error : unexpected();
            } else {
                broken.reset();
                // Only after an answer. iOS can have stopped the app for a long time, and the person has decided meanwhile.
                if (seconds_since(start) > operation.patience.approval)
                    throw Error(PH_NO_ANSWER, "Nobody has allowed the access on the printer's screen in time. Ask again when you are at the printer.");
            }
            const auto asked = Clock::now();
            while (!operation.canceled() && seconds_since(asked) < operation.patience.question)
                std::this_thread::sleep_for(std::chrono::duration<double>(std::min(0.05, operation.patience.question)));
            if (operation.canceled())
                throw Error(PH_CANCELED, "Canceled.");
        }
    }

    void require_access() const
    {
        if (m_printer.user.empty() || m_printer.secret.empty())
            throw Error(PH_WRONG_CREDENTIALS, "UltiMaker needs the name and the key that the printer has created.");
    }

    Sent do_send(Operation &operation, const File &file, const std::function<void(double)> &progress) const override
    {
        require_access();
        if (!file.start)
            throw Error(PH_NOT_ALLOWED, "UltiMaker prints every file as soon as it arrives. Send it with the option to start the print. Nothing was sent.");
        check(operation, *make_host());

        // Upstream changes the file for these printers, so give it a copy. Without this line it would leave an empty one.
        struct Copy
        {
            fs::path path = fs::temp_directory_path() / fs::unique_path("%%%%-%%%%-%%%%.gcode");
            ~Copy()
            {
                boost::system::error_code ignored;
                fs::remove(path, ignored);
                fs::remove(path.string() + ".temp", ignored);
            }
        } copy;
        fs::copy_file(file.path, copy.path);
        std::ifstream content(copy.path.string());
        bool          found = false;
        for (std::string line; !found && std::getline(content, line);)
            found = boost::starts_with(line, ";START_OF_HEADER");
        content.close();
        if (!found)
            throw Error(PH_REJECTED, "This file is not for an UltiMaker printer. Slice it with a preset for your printer. Nothing was sent.");

        File prepared = file;
        prepared.path = copy.path.string();
        Sent sent     = UpstreamHost::do_send(operation, prepared, progress);
        sent.started  = true;
        return sent;
    }
    void fill(Operation &, const Slic3r::PrintHost &, const File &, Slic3r::PrintHostUpload &upload) const override
    {
        // The upload starts the print. Upstream's own command for it is one of Duet's, which these printers do not know.
        upload.post_action = Slic3r::PrintHostPostUploadAction::None;
    }
    bool  is_upload(const std::string &path) const override { return boost::ends_with(path, "/api/v1/print_job"); }
    Error refusal(const std::string &message) const override
    {
        // Also when the printer has forgotten the key. Then there is no question on its screen, so upstream's text does not fit.
        if (mentions(message, {"waiting for approval"}))
            return Error(PH_WRONG_CREDENTIALS, "Nobody has allowed this key on the printer's screen. Allow it there, or ask the printer for a new one.");
        if (mentions(message, {"authentication credentials"}))
            return Error(PH_WRONG_CREDENTIALS, device() + " does not accept the name and the key.");
        return Error(PH_REJECTED, message);
    }
};

class RepetierHost : public UpstreamHost
{
public:
    using UpstreamHost::UpstreamHost;

protected:
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        return std::make_unique<Slic3r::Repetier>(&config);
    }

    // Also checks the key, which the connection test does not.
    std::vector<Unit> do_list_units(Operation &operation) const override
    {
        wxArrayString slugs;
        try {
            make_host()->get_printers(slugs);
        } catch (const Slic3r::HostNetworkError &) {
            const std::string why = reason(operation.exchanges.back().body);
            if (mentions(why, {"authorization", "permission", "apikey", "api key"}))
                throw Error(PH_WRONG_CREDENTIALS, with_reason(device() + " does not accept the API key.", why));
            throw unexpected(why);
        }
        if (const std::optional<Error> error = error_while_reading(operation))
            throw *error;
        // Upstream only takes the slugs.
        const json        answer = parse(operation.exchanges.back().body);
        const json        list   = answer.is_object() ? answer.value("data", json::array()) : json::array();
        std::vector<Unit> units;
        for (const wxString &slug : slugs.items) {
            Unit unit{slug.utf8_string(), slug.utf8_string(), {}};
            for (const json &printer : list) {
                if (text_at(printer, {"slug"}) != unit.slug)
                    continue;
                const std::string name = text_at(printer, {"name"}), online = text_at(printer, {"online"}); // a number or a yes
                if (!name.empty())
                    unit.name = name;
                if (!online.empty())
                    unit.online = online != "0" && online != "false";
            }
            units.push_back(std::move(unit));
        }
        return units;
    }

    // A server can have several printers.
    std::string find_unit(Operation &operation) const
    {
        const std::vector<Unit> printers = do_list_units(operation);
        std::string             list;
        for (const Unit &printer : printers) {
            if (printer.slug == m_printer.unit)
                return m_printer.unit;
            list += (list.empty() ? "" : ", ") + printer.slug;
        }
        if (printers.empty())
            throw Error(PH_REJECTED, device() + " has no printer.");
        if (!m_printer.unit.empty())
            throw Error(PH_REJECTED, device() + " has no printer with the name " + m_printer.unit + ". It has: " + list + ".");
        if (printers.size() > 1)
            throw Error(PH_REJECTED, device() + " has several printers, and it is not clear which one to use: " + list + ".");
        return list;
    }

    Identity read_identity(Operation &operation, const Slic3r::PrintHost &) const override
    {
        const std::string version = text_at(parse(operation.exchanges.back().body), {"version"});
        find_unit(operation);
        return {{}, {}, version.empty() ? "Repetier-Server" : "Repetier-Server " + version};
    }

    Sent do_send(Operation &operation, const File &file, const std::function<void(double)> &progress) const override
    {
        Printer printer = m_printer;
        printer.unit    = find_unit(operation);
        return RepetierHost(printer).UpstreamHost::do_send(operation, file, progress);
    }
    bool is_upload(const std::string &path) const override
    {
        return path.find("/printer/job/") != std::string::npos || path.find("/printer/model/") != std::string::npos;
    }
    Sent read_result(const Exchange &arrival, const File &file) const override
    {
        const std::string error = text_at(parse(arrival.body), {"error"});
        if (!error.empty())
            throw Error(means_full(error) ? PH_STORAGE_FULL : PH_REJECTED, with_reason(device() + " did not accept the file.", error));
        return {file.name, file.start};
    }
};

// Small boards with an SD card. They have no login and say little when something goes wrong.
class BoardHost : public UpstreamHost
{
public:
    explicit BoardHost(Printer printer) : UpstreamHost(std::move(printer))
    {
        if (m_printer.kind != "flashair")
            require_plain(m_printer, m_printer.kind == "mks" ? "MKS" : "ESP3D", true);
    }

protected:
    std::unique_ptr<Slic3r::PrintHost> make(Slic3r::DynamicPrintConfig &config) const override
    {
        if (m_printer.kind == "mks")
            return std::make_unique<Slic3r::MKS>(&config);
        if (m_printer.kind == "esp3d")
            return std::make_unique<Slic3r::ESP3D>(&config);
        return std::make_unique<Slic3r::FlashAir>(&config);
    }
    std::string host_address() const override { return m_printer.kind == "flashair" ? UpstreamHost::host_address() : m_printer.address; }

    std::string checked_name(const std::string &name, bool start) const override
    {
        Host::checked_name(name, start);
        refuse_characters(name, NOT_ON_FAT);
        if (m_printer.kind != "esp3d") {
            refuse_other_letters(name);
            return name;
        }
        // ESP3D takes eight letters, a point and three more. Everything else can crash the printer.
        const auto shortened = [](const std::string &text, size_t length) {
            std::string result;
            for (const char c : text)
                if (result.size() < length && (unsigned char) c < 0x80 && (std::isalnum((unsigned char) c) || c == '_' || c == '-'))
                    result += c;
            return result;
        };
        const fs::path    path(name);
        const std::string stem = shortened(path.stem().string(), 8);
        if (stem.empty())
            throw bad_name("it needs at least one letter from A to Z or a digit.");
        return stem + "." + shortened(path.extension().string(), 3);
    }

    void fill(Operation &, const Slic3r::PrintHost &, const File &file, Slic3r::PrintHostUpload &upload) const override
    {
        if (m_printer.kind != "flashair")
            return;
        if (file.start)
            throw Error(PH_NOT_ALLOWED, "FlashAir is only a memory card and cannot start a print. Nothing was sent.");
        upload.upload_path = "/" + file.name; // upstream reads the first letter of the folder
    }

    bool is_upload(const std::string &path) const override
    {
        return boost::ends_with(path, m_printer.kind == "mks" ? "/upload" : m_printer.kind == "esp3d" ? "/upload_serial" : "/upload.cgi");
    }
    bool is_accepted(const Exchange &exchange) const override
    {
        return m_printer.kind == "mks"      ? text_at(parse(exchange.body), {"err"}) == "0" :
               m_printer.kind == "flashair" ? boost::icontains(exchange.body, "SUCCESS") :
                                              true;
    }

    Error refusal(const std::string &message) const override
    {
        if (boost::starts_with(message, "Unknown error"))
            return Error(PH_REJECTED, "The printer could not store the file. Its card can be full, missing or write-protected.");
        return Error(PH_REJECTED, message);
    }
};

} // namespace

std::unique_ptr<Host> Host::create(Printer printer)
{
    read_address(printer.address); // throws
    const std::string &kind = printer.kind;
    if (kind == "octoprint" || kind == "astrobox")
        return std::make_unique<OctoPrintHost>(std::move(printer));
    if (kind == "prusalink")
        return std::make_unique<PrusaLinkHost>(std::move(printer));
    if (kind == "moonraker")
        return std::make_unique<MoonrakerHost>(std::move(printer));
    if (kind == "duet")
        return std::make_unique<DuetHost>(std::move(printer));
    if (kind == "crealityprint")
        return std::make_unique<CrealityHost>(std::move(printer));
    if (kind == "elegoolink")
        return std::make_unique<ElegooHost>(std::move(printer));
    if (kind == "flashforge")
        return std::make_unique<FlashforgeHost>(std::move(printer));
    if (kind == "ultimaker")
        return std::make_unique<UltiMakerHost>(std::move(printer));
    if (kind == "repetier")
        return std::make_unique<RepetierHost>(std::move(printer));
    if (kind == "mks" || kind == "esp3d" || kind == "flashair")
        return std::make_unique<BoardHost>(std::move(printer));
    throw Error(PH_INVALID_ARGUMENT, "There is no connection of the kind \"" + kind + "\".");
}

} // namespace hosts
