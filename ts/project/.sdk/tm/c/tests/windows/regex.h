// Windows has no <regex.h>. This stand-in holds what the runner under
// tests/vendor/omni asks of one, and regex.c answers it with the struct
// library's own engine.

#ifndef SDK_TESTS_WINDOWS_REGEX_H
#define SDK_TESTS_WINDOWS_REGEX_H

#include <stddef.h>

#define REG_EXTENDED 1
#define REG_NOSUB 2

typedef struct {
  void* engine;
} regex_t;

typedef struct {
  int rm_so;
  int rm_eo;
} regmatch_t;

int regcomp(regex_t* re, const char* pattern, int flags);

// Whether the text matches, alone: `matches` is never filled.
int regexec(const regex_t* re, const char* text, size_t count, regmatch_t* matches, int flags);

void regfree(regex_t* re);

#endif
