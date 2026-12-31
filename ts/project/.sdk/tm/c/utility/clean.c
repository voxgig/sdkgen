// Everything that leaves the pipeline passes through clean; inside it data
// stays raw, so a hook can still read the header it must add to.
//
// The registry is the `values` list of the clean block that make_options
// builds and holds on the context as `cleancfg`, beside the options rather
// than in them. Nodes are shared by pointer, so a feature registering a value
// later reaches the same list every context reads.

#include "scope.h"
#include "ascii.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CLEAN_MAXDEPTH 32
// How deep JSON is followed inside JSON strings. Each level is written back
// with its escapes escaped, so one more level can double the text.
#define CLEAN_MAXNEST 8
#define CLEAN_CIRCULAR "[circular]"
#define CLEAN_DEFAULT_MASK "[redacted]"
// The key of what stands in for a body of bytes; its value is the kind.
#define CLEAN_BINARY_KEY "binary$"
// The search of a text for held links stays linear while no link holds more
// URLs than this.
#define MOST_URLS 8
#define NOWHERE ((size_t)-1)

// The letters that escape a character in a JSON string, and what each says.
static const char ESCAPES[] = "\"\\/bfnrt";
static const char CONTROLS[] = "\"\\/\b\f\n\r\t";

// A text and its length, for a NUL may stand in it.
typedef struct {
  char* data;
  size_t len;
  size_t cap;
} Text;

typedef struct {
  Text* items;
  size_t len;
  size_t cap;
} Texts;

// The links that a call holds, in every form each travels in: the URLs sorted,
// each with the place of the longest other that it begins with, NOWHERE for
// none, and the ones that name no host, which are told by standing alone.
typedef struct {
  Texts urls;
  size_t* inner;
  Texts alone;
} CleanLinks;

typedef struct {
  bool active;
  voxgig_value* keys;   // List of normalised names
  voxgig_value* values; // List of registered forms, longest first
  const char* mask;
  int64_t hint;
  size_t min;
  CleanLinks* links; // NULL for none
} CleanCfg;

// What stands in a text from one place to another, and what to write there: a
// piece of the words that the spans of a text share.
typedef struct {
  size_t from;
  size_t to;
  size_t clear;
  size_t len;
} CleanSpan;

typedef struct {
  CleanSpan* items;
  size_t len;
  size_t cap;
  Text words;
} CleanSpans;

// The nodes of a walk, each once, told by its address.
typedef struct {
  voxgig_value** items;
  size_t len;
  size_t cap;
  size_t* slots; // One more than its place among the items; 0 for none
  size_t room;   // A power of two
} Nodes;

// The live bodies of this call that are bytes, each with its type. A
// response read as text does not say how many bytes it was, so is unsized.
typedef struct {
  voxgig_value* live[4];
  const char* type[4]; // NULL where none is declared
  bool sized[4];
  size_t n;
} BinaryBody;

static char* dup_str(const char* s) {
  if (!s) s = "";
  size_t n = strlen(s);
  char* d = (char*)malloc(n + 1);
  memcpy(d, s, n + 1);
  return d;
}

static void* grown(void* items, size_t len, size_t* cap, size_t size) {
  if (len < *cap) return items;
  *cap = 0 == *cap ? 16 : 2 * *cap;
  return realloc(items, *cap * size);
}

static void text_add(Text* t, const char* s, size_t n) {
  if (t->cap < t->len + n + 1) {
    t->cap = 0 == t->cap ? n + 1 : 2 * (t->len + n + 1);
    t->data = (char*)realloc(t->data, t->cap);
  }
  if (0 < n) memcpy(t->data + t->len, s, n);
  t->len += n;
  t->data[t->len] = '\0';
}

static bool text_is(const Text* t, const char* s, size_t n) {
  return t->len == n && 0 == memcmp(t->data, s, n);
}

static void texts_add(Texts* list, const char* s, size_t n) {
  list->items = (Text*)grown(list->items, list->len, &list->cap, sizeof(Text));
  Text* added = &list->items[list->len++];
  *added = (Text){ NULL, 0, 0 };
  text_add(added, s, n);
}

static void texts_free(Texts* list) {
  for (size_t i = 0; i < list->len; i++) free(list->items[i].data);
  free(list->items);
}

static int bytes_order(const char* a, size_t alen, const char* b, size_t blen) {
  int order = memcmp(a, b, alen < blen ? alen : blen);
  return 0 != order ? order : alen < blen ? -1 : blen < alen;
}

static int text_order(const void* a, const void* b) {
  const Text* x = (const Text*)a;
  const Text* y = (const Text*)b;
  return bytes_order(x->data, x->len, y->data, y->len);
}

// In order, and each once.
static void texts_sort(Texts* list) {
  if (0 == list->len) return;
  qsort(list->items, list->len, sizeof(Text), text_order);
  size_t kept = 1;
  for (size_t i = 1; i < list->len; i++) {
    if (0 == text_order(&list->items[kept - 1], &list->items[i])) free(list->items[i].data);
    else list->items[kept++] = list->items[i];
  }
  list->len = kept;
}

// How many texts of a sorted list are not after a given one.
static size_t texts_upto(const Texts* list, const char* s, size_t n) {
  size_t low = 0;
  size_t high = list->len;
  while (low < high) {
    size_t mid = low + (high - low) / 2;
    if (0 < bytes_order(list->items[mid].data, list->items[mid].len, s, n)) high = mid;
    else low = mid + 1;
  }
  return low;
}

static bool texts_has(const Texts* list, const char* s, size_t n) {
  size_t at = texts_upto(list, s, n);
  return 0 < at && text_is(&list->items[at - 1], s, n);
}

// Where a piece begins in a text, from a place on.
static size_t find(const char* text, size_t n, size_t at, const char* piece, size_t len) {
  while (0 < len && at < n && len <= n - at) {
    const char* hit = (const char*)memchr(text + at, piece[0], n - at - len + 1);
    if (NULL == hit) break;
    at = (size_t)(hit - text);
    if (0 == memcmp(hit, piece, len)) return at;
    at++;
  }
  return NOWHERE;
}

static void normkey(const char* key, size_t n, Text* out) {
  text_add(out, key, n);
  out->len = 0;
  for (size_t i = 0; i < n; i++) {
    if ('-' == key[i] || '_' == key[i]) continue;
    out->data[out->len++] = (char)ascii_lower((unsigned char)key[i]);
  }
  out->data[out->len] = '\0';
}

// The strings a list holds; anything else holds none.
static voxgig_value* strs(voxgig_value* val) {
  voxgig_value* out = v_list();
  if (!voxgig_is_list(val)) return out;
  voxgig_list* l = voxgig_as_list(val);
  for (size_t i = 0; i < l->len; i++) {
    if (voxgig_is_string(l->items[i])) {
      voxgig_list_push(voxgig_as_list(out), voxgig_retain(l->items[i]));
    }
  }
  return out;
}

voxgig_value* clean_values(voxgig_value* values) { return strs(values); }

// A whole, non-negative number, else the default.
static int64_t count(voxgig_value* val, int64_t dflt) {
  double n;
  if (voxgig_is_int(val)) {
    n = (double)voxgig_as_int(val);
  } else if (voxgig_is_double(val)) {
    n = voxgig_as_double(val);
  } else {
    return dflt;
  }
  if (n != n || n < 0 || n != (double)(int64_t)n) return dflt;
  return (int64_t)n;
}

// The shortest text that the registry takes for a secret.
static size_t least(voxgig_value* block) {
  int64_t min = count(getp(block, "min"), 4);
  return min < 1 ? 1 : (size_t)min;
}

static bool is_active(voxgig_value* block) {
  voxgig_value* active = getp(block, "active");
  return !(voxgig_is_bool(active) && !voxgig_as_bool(active));
}

static const char* const CLEAN_SETTINGS[] = {
  "clean.active", "clean.keys", "clean.values", "clean.mask", "clean.hint", "clean.min", NULL,
};

// Each clean setting's default: the table's where the spec holds a type, else the spec's.
voxgig_value* clean_defaults(void) {
  voxgig_value* out = v_map();
  for (size_t i = 0; NULL != CLEAN_SETTINGS[i]; i++) {
    const OptionEntry* entry = option_entry(CLEAN_SETTINGS[i]);
    voxgig_value* val = NULL != entry && NULL != entry->dflt ? json_parse(entry->dflt)
      : option_walk(shared_optspec(), option_path(CLEAN_SETTINGS[i]));
    setp(out, CLEAN_SETTINGS[i] + strlen("clean."), val);
  }
  return out;
}

voxgig_value* clean_make_config(voxgig_value* cleanopts) {
  const char* mask = get_str(cleanopts, "mask");
  if (!mask) mask = CLEAN_DEFAULT_MASK;

  voxgig_value* keys = v_list();
  voxgig_value* rawkeys = strs(getp(cleanopts, "keys"));
  voxgig_list* rl = voxgig_as_list(rawkeys);
  for (size_t i = 0; i < rl->len; i++) {
    Text nk = { NULL, 0, 0 };
    normkey(voxgig_as_string(rl->items[i]), voxgig_string_len(rl->items[i]), &nk);
    if (0 < nk.len) voxgig_list_push(voxgig_as_list(keys), voxgig_new_string_n(nk.data, nk.len));
    free(nk.data);
  }

  return cmap(6,
    "active", v_bool(is_active(cleanopts)),
    "keys", keys,
    "values", v_list(),
    "mask", v_str(mask),
    "hint", v_int(count(getp(cleanopts, "hint"), 0)),
    "min", v_int((int64_t)least(cleanopts)));
}

// A context without a registry (make_error is reached with a bare one) still
// masks by the defaults.
static voxgig_value* config_block(Context* ctx) {
  voxgig_value* cfg = ctx ? ctx->cleancfg : NULL;
  if (voxgig_is_map(cfg)) return cfg;
  return clean_make_config(clean_defaults());
}

static void read_cfg(voxgig_value* block, CleanCfg* cfg) {
  cfg->active = is_active(block);
  cfg->keys = strs(getp(block, "keys"));
  cfg->values = strs(getp(block, "values"));
  cfg->mask = get_str(block, "mask");
  if (!cfg->mask) cfg->mask = CLEAN_DEFAULT_MASK;
  cfg->hint = count(getp(block, "hint"), 0);
  cfg->min = least(block);
  cfg->links = NULL;
}

// Standard base64 (RFC 4648), for the encoded form of a registered value
// and for the `Authorization: Basic` composite. Returns a malloc'd string.
char* clean_base64(const char* in) {
  static const char ALPHABET[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  size_t n = strlen(in);
  char* out = (char*)malloc((n + 2) / 3 * 4 + 1);
  size_t o = 0;
  for (size_t i = 0; i < n; i += 3) {
    unsigned int v = (unsigned char)in[i] << 16;
    if (i + 1 < n) v |= (unsigned int)(unsigned char)in[i + 1] << 8;
    if (i + 2 < n) v |= (unsigned int)(unsigned char)in[i + 2];
    out[o++] = ALPHABET[(v >> 18) & 0x3f];
    out[o++] = ALPHABET[(v >> 12) & 0x3f];
    out[o++] = (i + 1 < n) ? ALPHABET[(v >> 6) & 0x3f] : '=';
    out[o++] = (i + 2 < n) ? ALPHABET[v & 0x3f] : '=';
  }
  out[o] = '\0';
  return out;
}

static size_t past_space(const char* text, size_t n, size_t at) {
  while (at < n && (unsigned char)text[at] <= ' ') at++;
  return at;
}

// Past the JSON string that begins at `at`.
static size_t string_end(const char* text, size_t n, size_t at) {
  for (size_t i = at + 1; i < n; i++) {
    if ('\\' == text[i]) i++;
    else if ('"' == text[i]) return i + 1;
  }
  return n;
}

// Past the JSON value that begins at `at`, a list or a map whole.
static size_t value_end(const char* text, size_t n, size_t at) {
  size_t depth = 0;
  for (size_t i = at; i < n; i++) {
    char c = text[i];
    if ('"' == c) {
      i = string_end(text, n, i) - 1;
      if (0 == depth) return i + 1;
    } else if ('{' == c || '[' == c) {
      depth++;
    } else if ('}' == c || ']' == c) {
      if (0 == depth) return i;
      if (0 == --depth) return i + 1;
    } else if (0 == depth && (',' == c || (unsigned char)c <= ' ')) {
      return i;
    }
  }
  return n;
}

// Where the value of a JSON field begins, for a name that ends at `end`.
static size_t field_value(const char* text, size_t n, size_t end) {
  size_t colon = past_space(text, n, end);
  return colon < n && ':' == text[colon] ? past_space(text, n, colon + 1) : NOWHERE;
}

// The code that `u` and its digits stand for, where a text begins with them;
// else -1.
static int escaped_code(const char* s, size_t n) {
  if (n < 5 || 'u' != s[0]) return -1;
  int code = 0;
  for (size_t i = 1; i < 5; i++) {
    int c = ascii_lower((unsigned char)s[i]);
    if (!ascii_xdigit(c)) return -1;
    code = code << 4 | (ascii_digit(c) ? c - '0' : c - 'a' + 10);
  }
  return code;
}

static void utf8_add(Text* out, unsigned code) {
  unsigned char b[4];
  size_t n = code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
  static const unsigned char LEAD[] = { 0x00, 0xC0, 0xE0, 0xF0 };
  for (size_t i = n; 1 < i; i--, code >>= 6) b[i - 1] = (unsigned char)(0x80 | (code & 0x3F));
  b[0] = (unsigned char)(LEAD[n - 1] | code);
  text_add(out, (const char*)b, n);
}

// What stands between the quotes of a JSON string, as it says it; false where
// it is no JSON. Half of a surrogate pair stays, as the bytes UTF-8 would give
// it, so that quote can write it back.
static bool unescape(const char* body, size_t n, Text* out) {
  out->len = 0;
  size_t from = 0;
  bool plain = NULL == memchr(body, '\\', n);
  for (size_t at = 0; !plain && at < n; at++) {
    if ((unsigned char)body[at] < ' ' || '"' == body[at]) return false;
    if ('\\' != body[at]) continue;
    text_add(out, body + from, at - from);
    const char* rest = body + at + 1;
    size_t left = n - at - 1;
    const char* known = 0 == left ? NULL : (const char*)memchr(ESCAPES, rest[0], strlen(ESCAPES));
    if (NULL != known) {
      text_add(out, &CONTROLS[known - ESCAPES], 1);
      at++;
    } else {
      int code = escaped_code(rest, left);
      if (code < 0) return false;
      at += 5;
      bool pair = 0xD800 == (code & 0xFC00) && 6 < left && '\\' == rest[5];
      int low = pair ? escaped_code(rest + 6, left - 6) : -1;
      if (0 <= low && 0xDC00 == (low & 0xFC00)) {
        code = 0x10000 + ((code & 0x3FF) << 10) + (low & 0x3FF);
        at += 6;
      }
      utf8_add(out, (unsigned)code);
    }
    from = at + 1;
  }
  text_add(out, body + from, n - from);
  return true;
}

// What a JSON string says; false where the text is no whole one.
static bool unquote(const char* token, size_t n, Text* out) {
  return 2 <= n && '"' == token[0] && '"' == token[n - 1] && unescape(token + 1, n - 2, out);
}

// A JSON string as JSON.stringify writes it.
static void quote(const char* s, size_t n, Text* out) {
  size_t from = 0;
  text_add(out, "\"", 1);
  for (size_t at = 0; at < n; at++) {
    unsigned char c = (unsigned char)s[at];
    bool half = 0xED == c && at + 2 < n && 0xA0 == (s[at + 1] & 0xE0);
    if (' ' <= c && '"' != c && '\\' != c && !half) continue;
    text_add(out, s + from, at - from);
    const char* known = '\0' == c ? NULL : strchr(CONTROLS, c);
    char coded[8] = { '\\', NULL == known ? 'u' : ESCAPES[known - CONTROLS] };
    if (NULL == known) {
      int code = half ? 0xD000 | (s[at + 1] & 0x3F) << 6 | (s[at + 2] & 0x3F) : c;
      snprintf(coded, sizeof(coded), "\\u%04x", (unsigned)code);
      if (half) at += 2;
    }
    text_add(out, coded, strlen(coded));
    from = at + 1;
  }
  text_add(out, s + from, n - from);
  text_add(out, "\"", 1);
}

// What stands between a string's quotes, the last of which a cut text lacks.
static const char* between(const char* token, size_t* n) {
  *n -= 1 < *n && '"' == token[*n - 1] ? 2 : 1;
  return token + 1;
}

// How much of a text stands without the escape that its end cuts short.
static size_t uncut(const char* text, size_t n) {
  size_t at = n;
  while (0 < at && n - at < 4 && '\\' != text[at - 1]) at--;
  if (0 == at || '\\' != text[at - 1]) return n;
  bool cut = at == n || 'u' == ascii_lower((unsigned char)text[at]);
  for (size_t i = at + 1; i < n; i++) cut = cut && ascii_xdigit((unsigned char)text[i]);
  return cut ? at - 1 : n;
}

// As unquote, for a string that may run past the end of its text.
static bool unquote_cut(const char* token, size_t n, Text* out) {
  return unquote(token, n, out) || unescape(token + 1, n - 1, out) ||
    unescape(token + 1, uncut(token, n) - 1, out);
}

// What a text states, as JSON does, for each field of these names, however it
// spells them. The names are sorted.
static void field_texts(const char* text, size_t n, const Texts* names, Texts* out) {
  Text held = { NULL, 0, 0 };
  size_t next = 0;
  for (size_t at = find(text, n, 0, "\"", 1); NOWHERE != at;
       at = find(text, n, at + 1 < next ? next - 1 : at + 1, "\"", 1)) {
    next = string_end(text, n, at);
    size_t from = field_value(text, n, next);
    if (NOWHERE == from || n <= from || '"' != text[from]) continue;
    if (unquote(text + at, next - at, &held) && texts_has(names, held.data, held.len) &&
        unquote_cut(text + from, string_end(text, n, from) - from, &held)) {
      texts_add(out, held.data, held.len);
    }
  }
  free(held.data);
}

// The encoded forms a value travels in: Basic and Bearer both carry base64,
// a query credential is percent-encoded, and a JSON dump escapes it.
static void forms(const char* value, Texts* out) {
  texts_add(out, value, strlen(value));
  char* base64 = clean_base64(value);
  char* escaped = voxgig_escurl(v_str(value));
  Text json = { NULL, 0, 0 };
  quote(value, strlen(value), &json);
  json.data[json.len - 1] = '\0';
  const char* encoded[] = { base64, escaped, json.data + 1 };
  for (size_t i = 0; i < 3; i++) {
    size_t len = strlen(encoded[i]);
    bool known = 0 == len;
    for (size_t j = 0; j < out->len; j++) known = known || text_is(&out->items[j], encoded[i], len);
    if (!known) texts_add(out, encoded[i], len);
  }
  free(base64);
  free(escaped);
  free(json.data);
}

// Longest first, so a prefix of one value cannot break another.
static void longest_first(voxgig_list* values, voxgig_value* value) {
  size_t at = values->len;
  while (0 < at && voxgig_string_len(values->items[at - 1]) < voxgig_string_len(value)) at--;
  voxgig_list_insert(values, at, value);
}

// Idempotent; shorter than `min` is not a secret the SDK can mask without
// blanking ordinary text.
static void clean_register(voxgig_value* values, size_t min, const char* value) {
  if (!value || strlen(value) < min) return;
  voxgig_list* list = voxgig_as_list(values);
  Texts found = { NULL, 0, 0 };
  forms(value, &found);
  for (size_t i = 0; i < found.len; i++) {
    const Text* form = &found.items[i];
    if (form->len < min) continue;
    bool known = false;
    for (size_t j = 0; !known && j < list->len; j++) {
      known = voxgig_is_string(list->items[j]) &&
        text_is(form, voxgig_as_string(list->items[j]), voxgig_string_len(list->items[j]));
    }
    if (!known) longest_first(list, voxgig_new_string_n(form->data, form->len));
  }
  texts_free(&found);
}

// Anything but a registry map registers nothing.
void clean_add_cfg(voxgig_value* block, const char* value) {
  if (!voxgig_is_map(block)) return;
  voxgig_value* list = getp(block, "values");
  if (!voxgig_is_list(list)) {
    list = v_list();
    setp(block, "values", list);
  }
  clean_register(list, least(block), value);
}

// Register a secret value the context's registry will mask from now on.
void clean_add_util(Context* ctx, const char* value) {
  if (!ctx) return;
  clean_add_cfg(ctx->cleancfg, value);
}

// For a value that is a secret of this call alone, which ends with it: a
// client that kept each would hold and search more with every download.
void clean_add_call_util(Context* ctx, const char* value) {
  if (!ctx) return;
  voxgig_value* own = ctx_out_extra_get(ctx, "clean");
  if (!voxgig_is_list(own)) {
    own = v_list();
    ctx_out_extra_set(ctx, "clean", own);
  }
  clean_register(own, least(config_block(ctx)), value);
}

// Whether a URL begins a text, its scheme in any case: as it stands,
// percent-encoded or in base64.
static bool starts_url(const char* text, size_t n) {
  int first = n < 7 ? 0 : ascii_lower((unsigned char)text[0]);
  if ('h' != first && 'a' != first && 's' != first) return false;
  if (0 == ascii_ncasecmp(text, "http", 4)) {
    size_t rest = 4 + ('s' == ascii_lower((unsigned char)text[4]));
    return (rest + 3 <= n && 0 == memcmp(text + rest, "://", 3)) ||
      (rest + 9 <= n && 0 == ascii_ncasecmp(text + rest, "%3A%2F%2F", 9));
  }
  static const char* const BASE64[] = { "as", "hf", "r", "0u", "cu" };
  for (size_t i = 0; i < 5; i++) {
    char c = (char)ascii_lower((unsigned char)text[i]);
    if ('\0' == c || NULL == strchr(BASE64[i], c)) return false;
  }
  if (9 <= n && 0 == ascii_ncasecmp(text + 5, "dovl", 4)) return true;
  return 10 <= n && (0 == ascii_ncasecmp(text + 5, "hm6ly", 5) || 0 == ascii_ncasecmp(text + 5, "fm6ly", 5));
}

static size_t url_start(const char* text, size_t n, size_t at) {
  while (at < n && !starts_url(text + at, n - at)) at++;
  return at < n ? at : NOWHERE;
}

// In order, what one URL begins with stands before it, so the nearest before it
// that it begins with is the longest.
static void sort_links(CleanLinks* links) {
  Texts* urls = &links->urls;
  texts_sort(urls);
  links->inner = (size_t*)malloc((urls->len + 1) * sizeof(size_t));
  for (size_t i = 0; i < urls->len; i++) {
    const Text* url = &urls->items[i];
    size_t at = i - 1;
    while (NOWHERE != at && (url->len < urls->items[at].len ||
           0 != memcmp(url->data, urls->items[at].data, urls->items[at].len))) {
      at = links->inner[at];
    }
    links->inner[i] = at;
  }
}

// The longest URL held that a text begins with, or NULL. Each one that it does
// begins the last of them sorted before the text as well.
static const Text* link_at(const CleanLinks* links, const char* text, size_t n) {
  size_t at = texts_upto(&links->urls, text, n) - 1;
  if (NOWHERE == at) return NULL;
  const Text* last = &links->urls.items[at];
  size_t same = 0;
  while (same < last->len && same < n && last->data[same] == text[same]) same++;
  while (NOWHERE != at && same < links->urls.items[at].len) at = links->inner[at];
  return NOWHERE == at ? NULL : &links->urls.items[at];
}

static void links_free(CleanLinks* links) {
  if (!links) return;
  texts_free(&links->urls);
  texts_free(&links->alone);
  free(links->inner);
  free(links);
}

static const void* node_ptr(voxgig_value* val) {
  if (voxgig_is_list(val)) return (const void*)voxgig_as_list(val);
  if (voxgig_is_map(val)) return (const void*)voxgig_as_map(val);
  return NULL;
}

// Where an address stands among the slots, or would.
static size_t nodes_slot(const Nodes* nodes, const void* ptr) {
  size_t at = (size_t)((uint64_t)(uintptr_t)ptr * 0x9E3779B97F4A7C15u >> 32);
  for (;; at++) {
    at &= nodes->room - 1;
    size_t held = nodes->slots[at];
    if (0 == held || ptr == node_ptr(nodes->items[held - 1])) return at;
  }
}

// Whether a node is new to the walk; a value that is none is not.
static bool nodes_add(Nodes* nodes, voxgig_value* node) {
  if (NULL == node_ptr(node)) return false;
  if (nodes->room <= 2 * nodes->len) {
    nodes->room = 0 == nodes->room ? 64 : 2 * nodes->room;
    free(nodes->slots);
    nodes->slots = (size_t*)calloc(nodes->room, sizeof(size_t));
    for (size_t i = 0; i < nodes->len; i++) {
      nodes->slots[nodes_slot(nodes, node_ptr(nodes->items[i]))] = i + 1;
    }
  }
  size_t at = nodes_slot(nodes, node_ptr(node));
  if (0 != nodes->slots[at]) return false;
  nodes->items = (voxgig_value**)grown(nodes->items, nodes->len, &nodes->cap, sizeof(node));
  nodes->items[nodes->len++] = node;
  nodes->slots[at] = nodes->len;
  return true;
}

static void nodes_free(Nodes* nodes) {
  free(nodes->items);
  free(nodes->slots);
}

static void link_add(Texts* links, size_t min, const char* link) {
  size_t n = strlen(link);
  if (min <= n && NULL != strpbrk(link, "/?")) texts_add(links, link, n);
}

// The texts that the call's records hold at any of the paths. Records can hold
// each other, so each is walked once.
static void record_links(Context* ctx, voxgig_value* paths, size_t min, Texts* links) {
  Nodes nodes = { 0 };
  Entity* entity = ctx->entity;
  if (NULL != entity->vt->held_data) nodes_add(&nodes, entity->vt->held_data(entity));
  nodes_add(&nodes, ctx->reqdata);
  if (ctx->result) {
    nodes_add(&nodes, ctx->result->body);
    nodes_add(&nodes, ctx->result->resdata);
  }
  for (size_t i = 0; i < nodes.len; i++) {
    if (voxgig_is_list(nodes.items[i])) {
      voxgig_list* list = voxgig_as_list(nodes.items[i]);
      for (size_t j = 0; j < list->len; j++) nodes_add(&nodes, list->items[j]);
      continue;
    }
    voxgig_map* map = voxgig_as_map(nodes.items[i]);
    for (size_t j = 0; j < voxgig_list_len(voxgig_as_list(paths)); j++) {
      voxgig_value* found = NULL;
      option_lookup(nodes.items[i], voxgig_as_string(voxgig_list_get(voxgig_as_list(paths), j)), &found);
      if (voxgig_is_string(found)) link_add(links, min, voxgig_as_string(found));
    }
    for (size_t j = 0; j < map->len; j++) nodes_add(&nodes, map->entries[j].value);
  }
  nodes_free(&nodes);
}

// The model says where a link may stand: its name need not tell a capability.
// None is registered, for a list holds many, and an entity keeps its own.
static CleanLinks* call_links(Context* ctx, size_t min) {
  if (!ctx || !ctx->entity) return NULL;
  voxgig_value* paths = getpath3(ctx->config, "entity", ctx->entity->vt->get_name(ctx->entity), "links");
  if (!voxgig_is_list(paths)) return NULL;

  v_scope* step = scope_step();
  Texts found = { NULL, 0, 0 };
  voxgig_value* fields = v_list();
  voxgig_list* stated = voxgig_as_list(strs(paths));
  for (size_t i = 0; i < stated->len; i++) {
    const char* path = voxgig_as_string(stated->items[i]);
    if (0 != strncmp(path, "header:", 7)) voxgig_list_push(voxgig_as_list(fields), stated->items[i]);
    else if (ctx->response) link_add(&found, min, response_header(ctx->response->headers, path + 7));
  }
  record_links(ctx, fields, min, &found);

  voxgig_value* text = ctx->result ? ctx->result->text : NULL;
  voxgig_value* body = ctx->result ? ctx->result->body : NULL;
  // An answer already read has its text on the response before a result is made.
  if (v_is_noval(text) && ctx->response &&
      !response_is_binary(ctx->point, response_header(ctx->response->headers, "content-type"))) {
    text = ctx->response->body;
  }
  // An event stream, or an answer that did not parse, has its fields there alone.
  if (voxgig_is_string(text) && (v_is_noval(body) || v_is_null(body) || !v_is_noval(getp(body, "$body")))) {
    voxgig_list* named = voxgig_as_list(fields);
    Texts names = { NULL, 0, 0 };
    Texts held = { NULL, 0, 0 };
    for (size_t i = 0; i < named->len; i++) {
      const char* path = voxgig_as_string(named->items[i]);
      const char* dot = strrchr(path, '.');
      const char* name = NULL == dot ? path : dot + 1;
      texts_add(&names, name, strlen(name));
    }
    texts_sort(&names);
    field_texts(voxgig_as_string(text), voxgig_string_len(text), &names, &held);
    for (size_t j = 0; j < held.len; j++) link_add(&found, min, held.items[j].data);
    texts_free(&names);
    texts_free(&held);
  }

  CleanLinks* links = (CleanLinks*)calloc(1, sizeof(CleanLinks));
  texts_sort(&found);
  for (size_t i = 0; i < found.len; i++) {
    Texts all = { NULL, 0, 0 };
    forms(found.items[i].data, &all);
    for (size_t j = 0; j < all.len; j++) {
      const Text* form = &all.items[j];
      size_t urls = 0;
      for (size_t at = url_start(form->data, form->len, 0); NOWHERE != at && urls <= MOST_URLS;
           at = url_start(form->data, form->len, at + 1)) {
        urls++;
      }
      bool url = starts_url(form->data, form->len) && urls <= MOST_URLS;
      texts_add(url ? &links->urls : &links->alone, form->data, form->len);
    }
    texts_free(&all);
  }
  texts_free(&found);
  scope_close(step);
  sort_links(links);
  texts_sort(&links->alone);
  return links;
}

// The client's registry, and what this call alone masks beside it. Its links
// are the caller's to free.
static void call_config(Context* ctx, CleanCfg* cfg) {
  read_cfg(config_block(ctx), cfg);
  if (!ctx) return;
  voxgig_list* own = voxgig_as_list(strs(ctx_out_extra_get(ctx, "clean")));
  for (size_t i = 0; i < own->len; i++) longest_first(voxgig_as_list(cfg->values), own->items[i]);
  cfg->links = call_links(ctx, cfg->min);
}

// Not a byte of a character's middle.
static bool begins(char c) { return 0x80 != (c & 0xC0); }

static void mask_value(const CleanCfg* cfg, const char* value, size_t n, Text* out) {
  text_add(out, cfg->mask, strlen(cfg->mask));
  int64_t held = 0;
  for (size_t i = 0; i < n; i++) held += begins(value[i]);
  if (0 == cfg->hint || held <= 2 * cfg->hint) return;
  size_t at = n;
  for (int64_t left = cfg->hint; 0 < left;) left -= begins(value[--at]);
  text_add(out, value + at, n - at);
}

static bool sensitive_key(const CleanCfg* cfg, const char* key, size_t n) {
  if (!key) return false;
  Text nk = { NULL, 0, 0 };
  normkey(key, n, &nk);
  bool hit = false;
  voxgig_list* keys = voxgig_as_list(cfg->keys);
  for (size_t i = 0; !hit && i < keys->len; i++) {
    hit = NOWHERE != find(nk.data, nk.len, 0, voxgig_as_string(keys->items[i]),
      voxgig_string_len(keys->items[i]));
  }
  free(nk.data);
  return hit;
}

// A span that says what the words have gained since `clear`.
static void span_add(CleanSpans* spans, size_t from, size_t to, size_t clear) {
  spans->items = (CleanSpan*)grown(spans->items, spans->len, &spans->cap, sizeof(CleanSpan));
  spans->items[spans->len++] = (CleanSpan){ from, to, clear, spans->words.len - clear };
}

static void span_mask(const CleanCfg* cfg, CleanSpans* spans, const char* text, size_t from,
                      size_t to) {
  size_t clear = spans->words.len;
  mask_value(cfg, text + from, to - from, &spans->words);
  span_add(spans, from, to, clear);
}

// Those of one text that begin at one place were added in the order of their words.
static int span_order(const void* a, const void* b) {
  const CleanSpan* x = (const CleanSpan*)a;
  const CleanSpan* y = (const CleanSpan*)b;
  if (x->from != y->from) return x->from < y->from ? -1 : 1;
  if (x->to != y->to) return y->to < x->to ? -1 : 1;
  return x->clear < y->clear ? -1 : y->clear < x->clear;
}

// The secrets of a text are masked at once: a mask could hide a name or a link
// from the next search. A registered value that holds a field, as a key file
// does, is masked whole.
static Text mask_spans(const CleanCfg* cfg, const char* text, size_t n, CleanSpans* spans) {
  Text out = { NULL, 0, 0 };
  size_t at = 0;
  if (0 < spans->len) {
    voxgig_list* values = voxgig_as_list(cfg->values);
    for (size_t i = 0; i < values->len; i++) {
      const char* value = voxgig_as_string(values->items[i]);
      size_t len = voxgig_string_len(values->items[i]);
      for (size_t from = find(text, n, 0, value, len); NOWHERE != from;
           from = find(text, n, from + len, value, len)) {
        span_mask(cfg, spans, text, from, from + len);
      }
    }
    qsort(spans->items, spans->len, sizeof(CleanSpan), span_order);
  }
  for (size_t i = 0; i < spans->len;) {
    CleanSpan span = spans->items[i++];
    const char* clear = spans->words.data + span.clear;
    for (; i < spans->len && spans->items[i].from < span.to; i++) {
      if (spans->items[i].to <= span.to) continue;
      span.to = spans->items[i].to;
      span.len = strlen(cfg->mask);
      clear = cfg->mask;
    }
    text_add(&out, text + at, span.from - at);
    text_add(&out, clear, span.len);
    at = span.to;
  }
  text_add(&out, text + at, n - at);
  return out;
}

static void link_spans(const CleanCfg* cfg, const char* text, size_t n, CleanSpans* spans) {
  if (NULL == cfg->links || 0 == cfg->links->urls.len) return;
  for (size_t at = url_start(text, n, 0); NOWHERE != at; at = url_start(text, n, at + 1)) {
    const Text* link = link_at(cfg->links, text + at, n - at);
    if (NULL != link) span_mask(cfg, spans, text, at, at + link->len);
  }
}

static Text clean_text(const CleanCfg* cfg, const char* text, size_t n, int nest);

// Whether an escape in a JSON string can hide what it says from a search of
// the text.
static bool is_escaped(const char* token, size_t n) {
  for (size_t at = find(token, n, 0, "\\", 1); NOWHERE != at && at + 1 < n;
       at = find(token, n, at + 1, "\\", 1)) {
    if (NULL != memchr("\"/u\\", token[at + 1], 4)) return true;
  }
  return false;
}

// JSON inside a text: what stands under a sensitive name, and each string that
// holds JSON or a link in turn. A text need not begin where a string does, so
// each quote may open one: every second quote belongs to the same reading,
// which masks a value within another once.
static void field_spans(const CleanCfg* cfg, const char* text, size_t n, int nest, CleanSpans* spans) {
  Text held = { NULL, 0, 0 };
  Text clear = { NULL, 0, 0 };
  size_t masked[2] = { 0, 0 };
  size_t reading = 0;
  size_t next = 0;
  for (size_t at = find(text, n, 0, "\"", 1); NOWHERE != at;
       at = find(text, n, at + 1 < next ? next - 1 : at + 1, "\"", 1)) {
    next = string_end(text, n, at);
    const char* token = text + at;
    size_t from = field_value(text, n, next);
    if (NOWHERE != from && masked[reading] <= from && unquote(token, next - at, &held) &&
        sensitive_key(cfg, held.data, held.len)) {
      size_t to = masked[reading] = value_end(text, n, from);
      if (from < to && !(4 == to - from && 0 == memcmp(text + from, "null", 4))) {
        bool said = unquote(text + from, to - from, &held);
        clear.len = 0;
        if (said) mask_value(cfg, held.data, held.len, &clear);
        else text_add(&clear, cfg->mask, strlen(cfg->mask));
        size_t words = spans->words.len;
        quote(clear.data, clear.len, &spans->words);
        span_add(spans, from, to, words);
      }
    }
    if (is_escaped(token, next - at) && unquote_cut(token, next - at, &held)) {
      Text cleaned = { NULL, 0, 0 };
      if (nest < CLEAN_MAXNEST) cleaned = clean_text(cfg, held.data, held.len, nest + 1);
      else text_add(&cleaned, cfg->mask, strlen(cfg->mask));
      if (!text_is(&cleaned, held.data, held.len)) {
        size_t words = spans->words.len;
        quote(cleaned.data, cleaned.len, &spans->words);
        span_add(spans, at, next, words);
      }
      free(cleaned.data);
    }
    size_t len = next - at;
    const char* link = between(token, &len);
    if (NULL != cfg->links && texts_has(&cfg->links->alone, link, len)) {
      span_mask(cfg, spans, text, at + 1, at + 1 + len);
    }
    reading = 1 - reading;
  }
  free(held.data);
  free(clear.data);
}

static Text clean_text(const CleanCfg* cfg, const char* text, size_t n, int nest) {
  if (NULL != cfg->links && texts_has(&cfg->links->alone, text, n)) {
    Text mask = { NULL, 0, 0 };
    mask_value(cfg, text, n, &mask);
    return mask;
  }
  CleanSpans spans = { NULL, 0, 0, { NULL, 0, 0 } };
  field_spans(cfg, text, n, nest, &spans);
  link_spans(cfg, text, n, &spans);
  Text out = mask_spans(cfg, text, n, &spans);
  free(spans.items);
  free(spans.words.data);
  voxgig_list* values = voxgig_as_list(cfg->values);
  for (size_t i = 0; i < values->len; i++) {
    const char* value = voxgig_as_string(values->items[i]);
    size_t len = voxgig_string_len(values->items[i]);
    size_t from = find(out.data, out.len, 0, value, len);
    if (NOWHERE == from) continue;
    Text next = { NULL, 0, 0 };
    size_t at = 0;
    for (; NOWHERE != from; from = find(out.data, out.len, at, value, len)) {
      text_add(&next, out.data + at, from - at);
      mask_value(cfg, value, len, &next);
      at = from + len;
    }
    text_add(&next, out.data + at, out.len - at);
    free(out.data);
    out = next;
  }
  return out;
}

static Text clean_string(const CleanCfg* cfg, const char* text, size_t n) {
  return clean_text(cfg, text, n, 0);
}

typedef struct {
  const void* ptrs[CLEAN_MAXDEPTH + 1];
  size_t n;
} Seen;

static bool seen_has(const Seen* seen, const void* p) {
  for (size_t i = 0; i < seen->n; i++) {
    if (seen->ptrs[i] == p) return true;
  }
  return false;
}

// A registered value used as a property name is masked like any other
// string; names that mask alike take a counter, so none is lost.
static Text clean_name(const CleanCfg* cfg, voxgig_value* out, const char* key, size_t n) {
  voxgig_map* held = voxgig_as_map(out);
  Text name = clean_string(cfg, key, n);
  if (text_is(&name, key, n)) return name;
  size_t len = name.len;
  for (size_t i = 1; NULL != voxgig_map_get_n(held, name.data, name.len); i++) {
    char counter[24];
    snprintf(counter, sizeof(counter), "#%zu", i);
    name.len = len;
    text_add(&name, counter, strlen(counter));
  }
  return name;
}

// A string shorter than the registry accepts is not told from ordinary text.
static void binary_add(BinaryBody* bin, voxgig_value* live, size_t min, const char* type,
                       bool sized) {
  if (!voxgig_is_string(live) || voxgig_string_len(live) < min) return;
  bin->live[bin->n] = live;
  bin->type[bin->n] = type;
  bin->sized[bin->n] = sized;
  bin->n++;
}

// Whether an encoded body of this point can carry a file: a multipart
// body, and a form body with a binary field.
static bool encoded_binary(voxgig_value* body) {
  const char* kind = get_str(body, "kind");
  if (NULL == kind) return false;
  if (0 == strcmp(kind, "multipart")) return true;
  if (0 != strcmp(kind, "form")) return false;
  voxgig_value* fields = getp(body, "fields");
  voxgig_list* fl = voxgig_is_list(fields) ? voxgig_as_list(fields) : NULL;
  for (size_t i = 0; NULL != fl && i < fl->len; i++) {
    bool binary = false;
    if (get_bool(fl->items[i], "binary", &binary) && binary) return true;
  }
  return false;
}

// The request body of a point the model marks binary, an encoded body that
// can carry a file, and a response body that is bytes. The body is a string
// here, so the point's kind is what tells it is bytes.
static bool binary_body(Context* ctx, BinaryBody* bin) {
  bin->n = 0;
  if (!ctx) return false;
  size_t min = least(config_block(ctx));

  voxgig_value* body = getp(ctx->point, "body");
  bool binary = false;
  if (media_is_raw_request(ctx->point) && get_bool(body, "binary", &binary) && binary) {
    const char* media = get_str(body, "media");
    binary_add(bin, ctx->spec ? ctx->spec->body : NULL, min, media, true);
    binary_add(bin, media_raw_body(ctx->reqdata), min, media, true);
    binary_add(bin, getp(ctx->lifted, "$body"), min, media, true);
  } else if (encoded_binary(body) && ctx->spec) {
    const char* type = response_header(ctx->spec->headers, "content-type");
    binary_add(bin, ctx->spec->body, min, '\0' == type[0] ? NULL : type, true);
  }

  if (ctx->response) {
    const char* type = response_header(ctx->response->headers, "content-type");
    if (response_is_binary(ctx->point, type)) {
      binary_add(bin, ctx->response->body, min, '\0' == type[0] ? NULL : type, false);
      if (ctx->result) {
        binary_add(bin, ctx->result->text, min, '\0' == type[0] ? NULL : type, false);
      }
    }
  }
  return 0 < bin->n;
}

// Bytes are described, never copied (ADR-006). The value union has no
// variant for bytes: a string value is bytes only as a live body, by
// identity or equal content. Its length, not a NUL, ends it.
static voxgig_value* describe_binary(const BinaryBody* bin, voxgig_value* val) {
  if (!bin || !voxgig_is_string(val)) return NULL;
  for (size_t i = 0; i < bin->n; i++) {
    if (!voxgig_equals(bin->live[i], val)) continue;
    voxgig_value* desc = cmap(1, CLEAN_BINARY_KEY, v_str("bytes"));
    if (bin->sized[i]) setp(desc, "size", v_int((int64_t)voxgig_string_len(val)));
    if (bin->type[i]) setp(desc, "type", v_str(bin->type[i]));
    return desc;
  }
  return NULL;
}

static voxgig_value* text_value(Text text) {
  return voxgig_new_string_take((char*)realloc(text.data, text.len + 1), text.len);
}

// A plain-data copy of what is about to leave: functions are dropped
// (NULL), cycles are cut, and no live node is shared with the copy -
// masking the copy must never mask the pipeline's own spec.
static voxgig_value* snapshot(const CleanCfg* cfg, const BinaryBody* bin, voxgig_value* val,
                              const char* key, size_t klen, size_t depth, Seen* seen) {
  if (!val || voxgig_is_undef(val) || voxgig_is_null(val)) return val;

  if (voxgig_is_string(val)) {
    const char* text = voxgig_as_string(val);
    size_t n = voxgig_string_len(val);
    if (sensitive_key(cfg, key, klen)) {
      Text mask = { NULL, 0, 0 };
      mask_value(cfg, text, n, &mask);
      return text_value(mask);
    }
    voxgig_value* desc = describe_binary(bin, val);
    return desc ? desc : text_value(clean_string(cfg, text, n));
  }

  if (voxgig_is_func(val)) return NULL;

  if (!voxgig_is_list(val) && !voxgig_is_map(val)) {
    return sensitive_key(cfg, key, klen) ? v_str(cfg->mask) : val;
  }

  const void* ptr = node_ptr(val);
  if (CLEAN_MAXDEPTH <= depth || seen_has(seen, ptr)) return v_str(CLEAN_CIRCULAR);
  if (sensitive_key(cfg, key, klen)) return v_str(cfg->mask);

  seen->ptrs[seen->n++] = ptr;
  voxgig_value* out;
  if (voxgig_is_list(val)) {
    out = v_list();
    voxgig_list* l = voxgig_as_list(val);
    for (size_t i = 0; i < l->len; i++) {
      voxgig_value* cv = snapshot(cfg, bin, l->items[i], NULL, 0, depth + 1, seen);
      if (cv) voxgig_list_push(voxgig_as_list(out), voxgig_retain(cv));
    }
  } else {
    out = v_map();
    voxgig_map* m = voxgig_as_map(val);
    for (size_t i = 0; i < m->len; i++) {
      const char* held = m->entries[i].key;
      size_t len = m->entries[i].klen;
      voxgig_value* cv = snapshot(cfg, bin, m->entries[i].value, held, len, depth + 1, seen);
      if (cv) {
        Text name = clean_name(cfg, out, held, len);
        setp(out, name.data, cv);
        free(name.data);
      }
    }
  }
  seen->n--;
  return out;
}

static voxgig_value* clean_with(const CleanCfg* cfg, const BinaryBody* bin, voxgig_value* val) {
  if (!cfg->active) return val;
  if (voxgig_is_string(val)) {
    return text_value(clean_string(cfg, voxgig_as_string(val), voxgig_string_len(val)));
  }
  Seen seen;
  seen.n = 0;
  voxgig_value* out = snapshot(cfg, bin, val, NULL, 0, 0, &seen);
  return out ? out : v_undef();
}

// Clean a value on its way out. A string is redacted; anything else comes
// back as a masked plain-data copy.
voxgig_value* clean_util(Context* ctx, voxgig_value* val) {
  if (!is_active(config_block(ctx))) return val;
  v_scope* step = scope_step();
  CleanCfg cfg;
  call_config(ctx, &cfg);
  BinaryBody bin;
  voxgig_value* out = clean_with(&cfg, binary_body(ctx, &bin) ? &bin : NULL, val);
  links_free(cfg.links);
  return v_own(scope_out(step, out, NULL));
}

char* clean_str(Context* ctx, const char* val) {
  if (!val) val = "";
  v_scope* step = scope_step();
  char* out = NULL;
  if (is_active(config_block(ctx))) {
    CleanCfg cfg;
    call_config(ctx, &cfg);
    out = clean_string(&cfg, val, strlen(val)).data;
    links_free(cfg.links);
  }
  scope_close(step);
  return NULL == out ? dup_str(val) : out;
}

// Clean a value against a registry rather than a context, for a feature
// that holds the registry but no context.
voxgig_value* clean_cfg(voxgig_value* block, voxgig_value* val) {
  if (!voxgig_is_map(block)) return val;
  CleanCfg cfg;
  read_cfg(block, &cfg);
  return clean_with(&cfg, NULL, val);
}

// Is this key name sensitive under the context's clean configuration?
bool clean_key_util(Context* ctx, const char* key) {
  CleanCfg cfg;
  read_cfg(config_block(ctx), &cfg);
  return sensitive_key(&cfg, key, NULL == key ? 0 : strlen(key));
}

// An error that never passed through make_error, cleaned in place: every
// text field and both snapshots.
void clean_error_util(Context* ctx, PNError* err) {
  if (!err || !is_active(config_block(ctx))) return;
  v_scope* step = scope_step();
  CleanCfg cfg;
  call_config(ctx, &cfg);
  char** fields[] = { &err->msg, &err->code };
  for (size_t i = 0; i < 2; i++) {
    char* raw = *fields[i];
    *fields[i] = clean_string(&cfg, raw ? raw : "", raw ? strlen(raw) : 0).data;
    free(raw);
  }
  BinaryBody found;
  const BinaryBody* bin = binary_body(ctx, &found) ? &found : NULL;
  if (err->result) v_hold(&err->result, clean_with(&cfg, bin, err->result));
  if (err->spec) v_hold(&err->spec, clean_with(&cfg, bin, err->spec));
  links_free(cfg.links);
  scope_close(step);
}

static void add_sensitive(const CleanCfg* cfg, voxgig_value* block, voxgig_value* val,
                          bool under, size_t depth, Nodes* seen) {
  if (!val || CLEAN_MAXDEPTH <= depth) return;
  if (voxgig_is_string(val)) {
    if (under) clean_add_cfg(block, voxgig_as_string(val));
    return;
  }
  if (voxgig_is_number(val)) {
    if (under) {
      char* text = voxgig_stringify(val, -1);
      clean_add_cfg(block, text);
      free(text);
    }
    return;
  }
  if (!nodes_add(seen, val)) return;

  if (voxgig_is_list(val)) {
    voxgig_list* l = voxgig_as_list(val);
    for (size_t i = 0; i < l->len; i++) {
      add_sensitive(cfg, block, l->items[i], under, depth + 1, seen);
    }
  } else {
    voxgig_map* m = voxgig_as_map(val);
    for (size_t i = 0; i < m->len; i++) {
      bool sub = under || sensitive_key(cfg, m->entries[i].key, m->entries[i].klen);
      add_sensitive(cfg, block, m->entries[i].value, sub, depth + 1, seen);
    }
  }
}

// Every scalar under a sensitive name, at any depth and of any shape, is
// registered in `block`: a credential mistyped as a map or a number is
// still a credential.
static void register_in(voxgig_value* block, voxgig_value* val, bool under) {
  if (!voxgig_is_map(block)) return;
  CleanCfg cfg;
  read_cfg(block, &cfg);
  Nodes seen = { 0 };
  add_sensitive(&cfg, block, val, under, 0, &seen);
  nodes_free(&seen);
}

void clean_add_sensitive_cfg(voxgig_value* block, voxgig_value* val) {
  register_in(block, val, false);
}

// An option whose record marks it secret is registered whole, whatever its name.
void clean_add_secret_cfg(voxgig_value* block, voxgig_value* val) {
  register_in(block, val, true);
}

void clean_add_sensitive_util(Context* ctx, voxgig_value* val) {
  if (!ctx) return;
  clean_add_sensitive_cfg(ctx->cleancfg, val);
}

// Whether a named value is a secret: by its name, or since clean would mask
// what it holds. Answered with clean off too: a redirect asks, not a diagnostic.
bool clean_secret_util(Context* ctx, const char* key, const char* value) {
  if (clean_key_util(ctx, key)) return true;
  if (!value) return false;
  v_scope* step = scope_step();
  CleanCfg cfg;
  call_config(ctx, &cfg);
  Text cleaned = clean_string(&cfg, value, strlen(value));
  bool secret = !text_is(&cleaned, value, strlen(value));
  free(cleaned.data);
  links_free(cfg.links);
  scope_close(step);
  return secret;
}
