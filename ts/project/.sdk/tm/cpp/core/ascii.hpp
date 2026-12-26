// Letters, digits and blanks as ASCII has them. <cctype> follows the locale a
// program has set: in Turkish the small letter of I is not i.

#ifndef SDK_CORE_ASCII_HPP
#define SDK_CORE_ASCII_HPP

namespace sdk {
namespace ascii {

inline char lower(char c) { return 'A' <= c && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c; }

inline char upper(char c) { return 'a' <= c && c <= 'z' ? static_cast<char>(c - 'a' + 'A') : c; }

inline bool digit(char c) { return '0' <= c && c <= '9'; }

inline bool xdigit(char c) {
  return digit(c) || ('a' <= c && c <= 'f') || ('A' <= c && c <= 'F');
}

inline bool alpha(char c) { return ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z'); }

inline bool alnum(char c) { return alpha(c) || digit(c); }

inline bool space(char c) { return ' ' == c || ('\t' <= c && c <= '\r'); }

}  // namespace ascii
}  // namespace sdk

#endif
