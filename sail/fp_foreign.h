/* Prototypes for the Berkeley SoftFloat wrappers (softfloat.c)
   called from fp.sail. Passed to Sail with --c-include so the
   generated dagger.c sees them; the tuple struct types are
   Sail's (bits(5), bits(64)) / (bits(5), bool) /
   (bits(5), bits(32)) from dagger.h. */
#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "dagger.h"

typedef struct ztuple_z8z5bv5zCz0z5bv64z9 sf_res64;
typedef struct ztuple_z8z5bv5zCz0z5boolz9 sf_resbool;
typedef struct ztuple_z8z5bv5zCz0z5bv32z9 sf_res32;

sf_res64 sf_f64add(uint64_t rm, uint64_t v1, uint64_t v2);
sf_res64 sf_f64sub(uint64_t rm, uint64_t v1, uint64_t v2);
sf_res64 sf_f64mul(uint64_t rm, uint64_t v1, uint64_t v2);
sf_res64 sf_f64div(uint64_t rm, uint64_t v1, uint64_t v2);
sf_res64 sf_f64muladd(uint64_t rm, uint64_t v1, uint64_t v2,
                      uint64_t v3);
sf_res64 sf_f64sqrt(uint64_t rm, uint64_t v);
sf_resbool sf_f64le_quiet(uint64_t v1, uint64_t v2);
sf_resbool sf_f64eq(uint64_t v1, uint64_t v2);
sf_resbool sf_f64lt(uint64_t v1, uint64_t v2);
sf_resbool sf_f64le(uint64_t v1, uint64_t v2);
sf_res64 sf_f64toi64(uint64_t rm, uint64_t v);
sf_res64 sf_f64toui64(uint64_t rm, uint64_t v);
sf_res64 sf_i64tof64(uint64_t rm, uint64_t v);
sf_res64 sf_ui64tof64(uint64_t rm, uint64_t v);
sf_res32 sf_f64tof32(uint64_t rm, uint64_t v);
sf_res64 sf_f32tof64(uint64_t rm, uint64_t v);
