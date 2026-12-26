// Letters, digits and blanks as ASCII has them, and a number with a point.
// ctype.h, strcasecmp and strtod follow the locale a program has set: in
// Turkish the small letter of I is not i, and in German 1.5 is 1,5.

#ifndef SDK_ASCII_H
#define SDK_ASCII_H

#include <stddef.h>

static inline int ascii_digit(int c) { return '0' <= c && c <= '9'; }

static inline int ascii_xdigit(int c) {
  return ascii_digit(c) || ('a' <= c && c <= 'f') || ('A' <= c && c <= 'F');
}

static inline int ascii_alpha(int c) { return ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z'); }

static inline int ascii_alnum(int c) { return ascii_alpha(c) || ascii_digit(c); }

static inline int ascii_space(int c) { return ' ' == c || ('\t' <= c && c <= '\r'); }

static inline int ascii_lower(int c) { return 'A' <= c && c <= 'Z' ? c - 'A' + 'a' : c; }

static inline int ascii_upper(int c) { return 'a' <= c && c <= 'z' ? c - 'a' + 'A' : c; }

static inline int ascii_ncasecmp(const char* a, const char* b, size_t n) {
  for (; 0 < n; a++, b++, n--) {
    int d = ascii_lower((unsigned char)*a) - ascii_lower((unsigned char)*b);
    if (0 != d || '\0' == *a) return d;
  }
  return 0;
}

static inline int ascii_casecmp(const char* a, const char* b) {
  return ascii_ncasecmp(a, b, (size_t)-1);
}

// The struct library's strtod, which reads a point in every locale.
double voxgig_strtod(const char* s, char** end);

#endif
