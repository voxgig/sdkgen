#include "regex.h"

#include "../../utility/struct/regex.h"

#include <string.h>

int regcomp(regex_t* re, const char* pattern, int flags) {
  (void)flags;
  re->engine = voxgig_regex_compile(pattern, NULL);
  return NULL == re->engine ? 1 : 0;
}

int regexec(const regex_t* re, const char* text, size_t count, regmatch_t* matches, int flags) {
  (void)count;
  (void)matches;
  (void)flags;
  return voxgig_regex_test(re->engine, text, strlen(text)) ? 0 : 1;
}

void regfree(regex_t* re) {
  voxgig_regex_free(re->engine);
  re->engine = NULL;
}
