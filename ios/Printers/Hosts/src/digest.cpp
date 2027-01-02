#include "digest.hpp"

#include <CommonCrypto/CommonDigest.h>

#include <boost/algorithm/string/case_conv.hpp>
#include <boost/algorithm/string/predicate.hpp>

#include <cctype>
#include <cstdio>
#include <vector>

namespace hosts {

static std::string hex(const unsigned char *bytes, size_t count)
{
    std::string text;
    char        digits[3];
    for (size_t i = 0; i < count; ++i) {
        std::snprintf(digits, sizeof(digits), "%02x", bytes[i]);
        text += digits;
    }
    return text;
}

static std::string hash(const std::string &text, bool sha256)
{
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    if (sha256) {
        CC_SHA256(text.data(), CC_LONG(text.size()), bytes);
        return hex(bytes, CC_SHA256_DIGEST_LENGTH);
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // it is what the printers speak
    CC_MD5(text.data(), CC_LONG(text.size()), bytes);
#pragma clang diagnostic pop
    return hex(bytes, CC_MD5_DIGEST_LENGTH);
}

namespace {

struct Scheme
{
    std::string                        name;
    std::map<std::string, std::string> parameters;
};

} // namespace

// "Digest realm="a", nonce="b", Basic realm="c"" is two schemes: a word without "=" after it starts a new one.
static std::vector<Scheme> read_schemes(const std::string &header)
{
    std::vector<Scheme> schemes;
    size_t              at   = 0;
    const auto          skip = [&](const char *letters) {
        at = header.find_first_not_of(letters, at);
        if (at == std::string::npos)
            at = header.size();
    };
    while (skip(" \t,"), at < header.size()) {
        const size_t start = at;
        at                 = std::min(header.find_first_of(" \t,=", at), header.size());
        std::string word   = header.substr(start, at - start);
        skip(" \t");
        if (at >= header.size() || header[at] != '=') {
            schemes.push_back({word, {}});
            continue;
        }
        ++at;
        skip(" \t");
        std::string value;
        if (at < header.size() && header[at] == '"') {
            for (++at; at < header.size() && header[at] != '"'; ++at) {
                if (header[at] == '\\' && at + 1 < header.size())
                    ++at;
                value += header[at];
            }
            if (at >= header.size()) // without an end
                break;
            ++at;
        } else {
            const size_t end = std::min(header.find_first_of(" \t,", at), header.size());
            value            = header.substr(at, end - at);
            at               = end;
        }
        if (!schemes.empty())
            schemes.back().parameters[boost::to_lower_copy(word)] = value;
    }
    return schemes;
}

static bool is_sha256(const std::string &algorithm)
{
    return boost::iequals(algorithm, "SHA-256") || boost::iequals(algorithm, "SHA-256-sess");
}

std::optional<Challenge> read_challenge(const std::string &header)
{
    for (const Scheme &scheme : read_schemes(header)) {
        if (!boost::iequals(scheme.name, "Digest"))
            continue;
        const auto value = [&](const char *name) {
            const auto found = scheme.parameters.find(name);
            return found == scheme.parameters.end() ? std::string() : found->second;
        };
        Challenge challenge{value("realm"), value("nonce"), value("opaque"), value("algorithm"), false};
        if (!challenge.algorithm.empty() && !boost::iequals(challenge.algorithm, "MD5") &&
            !boost::iequals(challenge.algorithm, "MD5-sess") && !is_sha256(challenge.algorithm))
            continue;
        // "auth,auth-int": we only do the first.
        const std::string qop = value("qop");
        size_t            at  = 0;
        while (at < qop.size()) {
            const size_t start = qop.find_first_not_of(" \t,", at);
            if (start == std::string::npos)
                break;
            at                  = std::min(qop.find_first_of(" \t,", start), qop.size());
            challenge.has_qop |= boost::iequals(qop.substr(start, at - start), "auth");
        }
        if (challenge.nonce.empty() || (!qop.empty() && !challenge.has_qop))
            continue;
        return challenge;
    }
    return std::nullopt;
}

static std::string quoted(const std::string &text)
{
    std::string result = "\"";
    for (const char c : text) {
        if (c == '"' || c == '\\')
            result += '\\';
        result += c;
    }
    return result + '"';
}

std::string answer_challenge(const Challenge &challenge, const std::string &method, const std::string &uri, const std::string &user,
                             const std::string &password, unsigned count, const std::string &client_nonce)
{
    const bool sha256 = is_sha256(challenge.algorithm);
    char       number[9];
    std::snprintf(number, sizeof(number), "%08x", count);

    std::string login = hash(user + ":" + challenge.realm + ":" + password, sha256);
    if (boost::iends_with(challenge.algorithm, "-sess"))
        login = hash(login + ":" + challenge.nonce + ":" + client_nonce, sha256);
    const std::string request = hash(method + ":" + uri, sha256);
    const std::string middle  = challenge.has_qop ? challenge.nonce + ":" + number + ":" + client_nonce + ":auth" : challenge.nonce;
    const std::string answer  = hash(login + ":" + middle + ":" + request, sha256);

    std::string header = "Digest username=" + quoted(user) + ", realm=" + quoted(challenge.realm) + ", nonce=" + quoted(challenge.nonce) +
                         ", uri=" + quoted(uri) + ", response=\"" + answer + "\"";
    if (challenge.has_qop)
        header += std::string(", qop=auth, nc=") + number + ", cnonce=" + quoted(client_nonce);
    if (!challenge.opaque.empty())
        header += ", opaque=" + quoted(challenge.opaque);
    if (!challenge.algorithm.empty())
        header += ", algorithm=" + challenge.algorithm;
    return header;
}

} // namespace hosts
