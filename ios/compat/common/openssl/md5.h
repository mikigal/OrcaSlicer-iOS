// Replaces OpenSSL's header. The engine uses OpenSSL only for MD5 (utils.cpp, Format/bbs_3mf.cpp),
// and Apple's CommonCrypto offers the same functions under the same names.
#pragma once

#define COMMON_DIGEST_FOR_OPENSSL
#include <CommonCrypto/CommonDigest.h>
