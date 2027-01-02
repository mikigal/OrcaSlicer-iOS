// wxWidgets' text class, as far as the desktop app's rules for settings need it. Holds UTF-8.
#pragma once

#include <boost/format.hpp>

#include <string>
#include <utility>
#include <vector>

class wxString
{
public:
    wxString() = default;
    wxString(const char *text) : m_text(text) {}
    wxString(std::string text) : m_text(std::move(text)) {}

    static wxString FromUTF8(const std::string &text) { return text; }
    template<class... Args> static wxString Format(const wxString &format, const Args &...args)
    {
        return (boost::format(format.m_text) % ... % args).str();
    }

    const std::string &utf8_string() const { return m_text; }
    bool               empty() const { return m_text.empty(); }

    wxString &operator+=(const wxString &other)
    {
        m_text += other.m_text;
        return *this;
    }
    friend wxString operator+(const wxString &a, const wxString &b) { return a.m_text + b.m_text; }

private:
    std::string m_text;
};

class wxArrayString
{
public:
    void Add(const wxString &item) { items.push_back(item); }

    std::vector<wxString> items;
};
