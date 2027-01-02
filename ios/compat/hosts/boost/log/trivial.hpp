// Upstream's print hosts log addresses, answers and, in one case, the password. Here every line goes through a filter first.
#pragma once

#include_next <boost/log/trivial.hpp>

#include <sstream>

namespace hosts {

// One line for the log. Writes it at the end, without secrets; see operation.cpp.
class LogLine
{
public:
    explicit LogLine(boost::log::trivial::severity_level level) : m_level(level) {}
    ~LogLine();
    std::ostream &stream() { return m_text; }

private:
    boost::log::trivial::severity_level m_level;
    std::ostringstream                  m_text;
};

} // namespace hosts

#undef BOOST_LOG_TRIVIAL
#define BOOST_LOG_TRIVIAL(level) ::hosts::LogLine(::boost::log::trivial::level).stream()
