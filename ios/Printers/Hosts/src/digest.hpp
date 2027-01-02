// Digest authentication, RFC 2617 and 7616. NSURLSession has its own, but it would send a file once without and once with the
// login, and it keeps passwords.
#pragma once

#include <map>
#include <optional>
#include <string>

namespace hosts {

struct Challenge
{
    std::string realm;
    std::string nonce;
    std::string opaque;
    std::string algorithm; // as the server wrote it; empty means MD5
    bool        has_qop = false;
};

// The first challenge in a "WWW-Authenticate" header that we can answer. A server can send several, separated by commas.
std::optional<Challenge> read_challenge(const std::string &header);

// The value for the "Authorization" header. `uri` is the path with the query, `count` starts with 1 for each challenge.
std::string answer_challenge(const Challenge &challenge, const std::string &method, const std::string &uri, const std::string &user,
                             const std::string &password, unsigned count, const std::string &client_nonce);

} // namespace hosts
