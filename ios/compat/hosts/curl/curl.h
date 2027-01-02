// What upstream's print hosts call in libcurl directly. We do not have libcurl; requests go through Http.hpp.
#pragma once

#include <slic3r/Utils/Http.hpp>

#include <cstdlib>
#include <cstring>
#include <string>

struct CURL
{};
struct CURLU
{
    std::string url;
};
enum CURLUcode { CURLUE_OK, CURLUE_MALFORMED_INPUT };
enum CURLUPart { CURLUPART_URL, CURLUPART_HOST };

inline void curl_free(void *text) { std::free(text); }

inline CURL *curl_easy_init() { return new CURL; }
inline void  curl_easy_cleanup(CURL *curl) { delete curl; }
inline char *curl_easy_escape(CURL *, const char *text, int length)
{
    return ::strdup(Slic3r::Http::url_encode(std::string(text, length)).c_str());
}

inline CURLU    *curl_url() { return new CURLU; }
inline void      curl_url_cleanup(CURLU *url) { delete url; }
inline CURLUcode curl_url_set(CURLU *url, CURLUPart, const char *text, unsigned)
{
    url->url = text;
    return CURLUE_OK;
}
inline CURLUcode curl_url_get(CURLU *url, CURLUPart, char **text, unsigned)
{
    *text = ::strdup(Slic3r::Http::get_host_from_url(url->url).c_str());
    return CURLUE_OK;
}
