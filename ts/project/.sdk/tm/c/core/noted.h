// The struct library's constructors, for a program: what one makes in a
// function the SDK calls, and that function answers with, ends with the call,
// as what the builders of sdk.h make does (core/scope.c).

#ifndef PROJECTNAME_NOTED_H
#define PROJECTNAME_NOTED_H

#include "voxgig_struct.h"

#undef voxgig_new_undef
#define voxgig_new_undef noted_voxgig_new_undef
#undef voxgig_new_null
#define voxgig_new_null noted_voxgig_new_null
#undef voxgig_new_bool
#define voxgig_new_bool noted_voxgig_new_bool
#undef voxgig_new_int
#define voxgig_new_int noted_voxgig_new_int
#undef voxgig_new_double
#define voxgig_new_double noted_voxgig_new_double
#undef voxgig_new_string
#define voxgig_new_string noted_voxgig_new_string
#undef voxgig_new_string_n
#define voxgig_new_string_n noted_voxgig_new_string_n
#undef voxgig_new_string_take
#define voxgig_new_string_take noted_voxgig_new_string_take
#undef voxgig_new_list
#define voxgig_new_list noted_voxgig_new_list
#undef voxgig_new_map
#define voxgig_new_map noted_voxgig_new_map
#undef voxgig_new_injector
#define voxgig_new_injector noted_voxgig_new_injector
#undef voxgig_new_modify
#define voxgig_new_modify noted_voxgig_new_modify
#undef voxgig_new_sentinel
#define voxgig_new_sentinel noted_voxgig_new_sentinel
#undef voxgig_new_skip
#define voxgig_new_skip noted_voxgig_new_skip
#undef voxgig_new_delete
#define voxgig_new_delete noted_voxgig_new_delete
#undef voxgig_clone
#define voxgig_clone noted_voxgig_clone
#undef voxgig_parse_json
#define voxgig_parse_json noted_voxgig_parse_json
#undef voxgig_parse_json_file
#define voxgig_parse_json_file noted_voxgig_parse_json_file

voxgig_value* voxgig_new_undef(void);
voxgig_value* voxgig_new_null(void);
voxgig_value* voxgig_new_bool(bool b);
voxgig_value* voxgig_new_int(int64_t v);
voxgig_value* voxgig_new_double(double v);
voxgig_value* voxgig_new_string(const char* s);
voxgig_value* voxgig_new_string_n(const char* s, size_t n);
voxgig_value* voxgig_new_string_take(char* s, size_t n);
voxgig_value* voxgig_new_list(void);
voxgig_value* voxgig_new_map(void);
voxgig_value* voxgig_new_injector(voxgig_injector_fn fn, void* ud);
voxgig_value* voxgig_new_modify(voxgig_modify_fn fn, void* ud);
voxgig_value* voxgig_new_sentinel(const voxgig_sentinel* s);
voxgig_value* voxgig_new_skip(void);
voxgig_value* voxgig_new_delete(void);
voxgig_value* voxgig_clone(voxgig_value* v);
voxgig_value* voxgig_parse_json(const char* text, size_t len);
voxgig_value* voxgig_parse_json_file(const char* path);

#endif
