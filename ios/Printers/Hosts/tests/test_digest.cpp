#include "digest.hpp"

#include <catch2/catch_all.hpp>

using namespace hosts;

TEST_CASE("Digest answers are those of the RFCs", "[digest]")
{
    // RFC 2617, 3.5
    const auto md5 = read_challenge(R"(Digest realm="testrealm@host.com", qop="auth,auth-int", nonce="dcd98b7102dd2f0e8b11d0f600bfb0c093", opaque="5ccc069c403ebaf9f0171e9517f40e41")");
    REQUIRE(md5);
    CHECK_THAT(answer_challenge(*md5, "GET", "/dir/index.html", "Mufasa", "Circle Of Life", 1, "0a4f113b"),
               Catch::Matchers::ContainsSubstring("response=\"6629fae49393a05397450978507c4ef1\"") &&
                   Catch::Matchers::ContainsSubstring("nc=00000001") && Catch::Matchers::ContainsSubstring("opaque=\"5ccc069c403ebaf9f0171e9517f40e41\""));

    // RFC 7616, 3.9.1. The server offers two, and the first one is the one it prefers.
    const auto sha = read_challenge(
        R"(Digest realm="http-auth@example.org", qop="auth, auth-int", algorithm=SHA-256, nonce="7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v", opaque="FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS", )"
        R"(Digest realm="http-auth@example.org", qop="auth, auth-int", algorithm=MD5, nonce="7ypf/xlj9XXwfDPEoM4URrv/xwf94BcCAzFZH4GiTo0v", opaque="FQhe/qaU925kfnzjCev0ciny7QMkPqMAFRtzCUYo5tdS")");
    REQUIRE(sha);
    CHECK(sha->algorithm == "SHA-256");
    CHECK_THAT(answer_challenge(*sha, "GET", "/dir/index.html", "Mufasa", "Circle of Life", 1, "f2/wE4q74E6zIJEtWaHKaf5wv/H5QzzpXusqGemxURZJ"),
               Catch::Matchers::ContainsSubstring("response=\"753927fa0e85d155564e2e272a28d1802ca10daf4496794697cf8db5856cb6c1\""));
}

TEST_CASE("Digest challenges are found among others", "[digest]")
{
    const auto second = read_challenge(R"(Basic realm="a, b=\"c\"", Digest realm="x\"y", nonce=abc)");
    REQUIRE(second);
    CHECK(second->realm == "x\"y");
    CHECK(second->nonce == "abc");
    CHECK_FALSE(second->has_qop);

    CHECK_FALSE(read_challenge(""));
    CHECK_FALSE(read_challenge("Basic realm=\"a\""));
    CHECK_FALSE(read_challenge("Digest"));
    CHECK_FALSE(read_challenge("Digest realm=\"a\", nonce=\"b"  "\\"));
    CHECK_FALSE(read_challenge("Digest realm=\"a\", nonce=\"b\", algorithm=SHA-512-256"));
    CHECK_FALSE(read_challenge("Digest realm=\"a\", nonce=\"b\", qop=\"auth-int\""));
}
