#ifndef KUMO_REGEX_H
#define KUMO_REGEX_H

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// A compiled POSIX extended regular expression. It is the engine MEGA's
// .megaignore matcher runs: std::regex with std::regex_constants::extended.
typedef struct kumo_regex kumo_regex;

// Compiles pattern bytes. Returns NULL when the pattern is malformed.
kumo_regex *kumo_regex_create(const char *pattern, size_t length, bool case_insensitive);

// True when the whole text matches, as std::regex_match requires.
bool kumo_regex_matches(const kumo_regex *expression, const char *text, size_t length);

void kumo_regex_destroy(kumo_regex *expression);

#ifdef __cplusplus
}
#endif

#endif
