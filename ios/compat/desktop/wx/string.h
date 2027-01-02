// wxWidgets' text class, as far as the desktop app's code that is compiled here needs it: the rules for settings and the
// print hosts. Holds UTF-8.
#pragma once

#include <boost/format.hpp>
#include <boost/nowide/convert.hpp>

#include <ostream>
#include <string>
#include <utility>
#include <vector>

// Text as UTF-8 bytes.
using wxScopedCharBuffer = std::string;

class wxString
{
public:
    wxString() = default;
    wxString(const char *text) : m_text(text) {}
    wxString(std::string text) : m_text(std::move(text)) {}
    wxString(const wchar_t *text) : m_text(boost::nowide::narrow(text)) {}
    wxString(const std::wstring &text) : m_text(boost::nowide::narrow(text)) {}

    static wxString FromUTF8(const std::string &text) { return text; }
    template<class... Args> static wxString Format(const wxString &format, const Args &...args)
    {
        return (boost::format(format.m_text) % ... % args).str();
    }

    const std::string &utf8_string() const { return m_text; }
    const std::string &ToUTF8() const { return m_text; }
    bool               empty() const { return m_text.empty(); }

    // Count bytes, so they can cut a letter outside ASCII in two.
    wxString  SubString(size_t from, size_t to) const { return m_text.substr(from, to - from + 1); }
    wxString &Truncate(size_t length)
    {
        if (m_text.size() > length)
            m_text.resize(length);
        return *this;
    }

    wxString &operator+=(const wxString &other)
    {
        m_text += other.m_text;
        return *this;
    }
    friend wxString      operator+(const wxString &a, const wxString &b) { return a.m_text + b.m_text; }
    friend bool          operator==(const wxString &a, const wxString &b) { return a.m_text == b.m_text; }
    friend std::ostream &operator<<(std::ostream &out, const wxString &text) { return out << text.m_text; }

private:
    std::string m_text;
};

class wxArrayString
{
public:
    void Add(const wxString &item) { items.push_back(item); }
    void push_back(const wxString &item) { items.push_back(item); }
    bool empty() const { return items.empty(); }

    std::vector<wxString> items;
};
