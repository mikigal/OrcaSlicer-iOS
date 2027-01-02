#include "operation.hpp"

#include <boost/algorithm/string/replace.hpp>
#include <boost/log/trivial.hpp> // the one in ios/compat/hosts

#include <slic3r/Utils/Http.hpp>

#include <regex>

namespace hosts {

static thread_local std::shared_ptr<Operation> s_current;

std::shared_ptr<Operation> Operation::current()
{
    return s_current;
}

bool Operation::is_canceled()
{
    return s_current && s_current->canceled();
}

std::string Operation::port(const std::string &usual)
{
    if (!s_current)
        return usual;
    const auto found = s_current->ports.find(usual);
    return found == s_current->ports.end() ? usual : found->second;
}

double Operation::scaled(double seconds)
{
    return s_current ? seconds * s_current->patience.scale : seconds;
}

Operation::Scope::Scope(std::shared_ptr<Operation> operation) : m_previous(std::move(s_current))
{
    s_current = std::move(operation);
}

Operation::Scope::~Scope()
{
    s_current = std::move(m_previous);
}

static const char *const SECRET = "(secret)";

static std::string without_secret_fields(const std::string &text)
{
    // A Repetier-Server tells its API key to everybody, and an UltiMaker makes new ones.
    static const std::regex json(R"re(("[^"]*(?:key|password|token|secret|checkcode)[^"]*"\s*:\s*)"[^"]*")re", std::regex::icase);
    static const std::regex query(R"re(((?:key|password|token|secret|access_code)=)[^&\s"']*)re", std::regex::icase);
    const std::string       fields = std::regex_replace(text, json, std::string("$1\"") + SECRET + "\"");
    return std::regex_replace(fields, query, std::string("$1") + SECRET);
}

std::string Operation::without_secrets(std::string text) const
{
    for (const std::string &secret : secrets) {
        if (secret.size() < 3) // replacing single letters would only tell which ones they are
            continue;
        boost::replace_all(text, secret, SECRET);
        boost::replace_all(text, Slic3r::Http::url_encode(secret), SECRET);
    }
    return without_secret_fields(text);
}

LogLine::~LogLine()
{
    static constexpr size_t LONGEST = 2000; // answers can be whole web pages
    try {
        // First the secrets and then the length, or half of a secret could stay.
        std::string text = s_current ? s_current->without_secrets(m_text.str()) : without_secret_fields(m_text.str());
        if (text.size() > LONGEST)
            text = text.substr(0, LONGEST) + "...";
        BOOST_LOG_STREAM_WITH_PARAMS(::boost::log::trivial::logger::get(), (::boost::log::keywords::severity = m_level)) << text;
    } catch (...) { // a line less in the log is no reason to stop
    }
}

} // namespace hosts
