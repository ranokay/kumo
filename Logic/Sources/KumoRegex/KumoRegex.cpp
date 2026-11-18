// The only C++ Kumo compiles: MEGA's .megaignore regex engine.
//
// The SDK builds RegexMatcher from std::regex(pattern, extended | optimize,
// plus icase for a case-insensitive rule) and answers with std::regex_match
// (src/syncfilter.cpp:819-829 and :1250-1264 at v10.21.0, d1c0cb7). Running
// the same libc++ code keeps Kumo's regexes identical to MEGA's, including
// byte-wise matching and POSIX ERE syntax. Swift sees a plain C interface,
// so no target enables C++ interoperability.

#include "KumoRegex.h"

#include <regex>
#include <string>
#include <utility>

struct kumo_regex {
  std::regex expression;
};

extern "C" kumo_regex* kumo_regex_create(const char* pattern, size_t length,
                                         bool case_insensitive) {
  try {
    auto flags = std::regex_constants::extended | std::regex_constants::optimize;
    if (case_insensitive) {
      flags |= std::regex_constants::icase;
    }
    std::regex expression(std::string(pattern ? pattern : "", length), flags);
    return new kumo_regex{std::move(expression)};
  } catch (...) {
    // std::regex reports a malformed pattern as std::regex_error; the parser
    // turns the null handle into an invalid line.
    return nullptr;
  }
}

extern "C" bool kumo_regex_matches(const kumo_regex* expression, const char* text, size_t length) {
  try {
    return std::regex_match(std::string(text ? text : "", length), expression->expression);
  } catch (...) {
    // A pathological pattern can exhaust the matcher's limits. MEGA would let
    // the exception escape; a File Provider must not crash on user data.
    return false;
  }
}

extern "C" void kumo_regex_destroy(kumo_regex* expression) { delete expression; }
