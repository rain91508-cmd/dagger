/* Berkeley SoftFloat wrappers for the DAGGER Sail model
   (see fp.sail). Sail-riscv pattern: each wrapper sets the
   rounding mode, clears the exception flags, calls SoftFloat,
   and returns (fflags, result) as the Sail tuple struct from
   dagger.h. The DAGGER/RISC-V rm encoding and fflags bit order
   match SoftFloat's numerically, so no translation is needed.
   SoftFloat is built with the RISCV specialization (canonical
   NaN results, tininess after rounding, RISC-V conversion
   saturation); see the Makefile SOFTFLOAT_DIR notes. */
#include <stdbool.h>
#include <stdint.h>

#include "sail.h"
#include "fp_foreign.h"
#include "softfloat.h"

static void sf_init(uint64_t rm)
{
  softfloat_exceptionFlags = 0;
  softfloat_roundingMode = (uint_fast8_t)rm;
}

static sf_res64 sf_pack64(uint64_t v)
{
  sf_res64 r;
  r.ztup0 = softfloat_exceptionFlags;
  r.ztup1 = v;
  return r;
}

sf_res64 sf_f64add(uint64_t rm, uint64_t v1, uint64_t v2)
{
  float64_t a, b;
  sf_init(rm);
  a.v = v1;
  b.v = v2;
  return sf_pack64(f64_add(a, b).v);
}

sf_res64 sf_f64sub(uint64_t rm, uint64_t v1, uint64_t v2)
{
  float64_t a, b;
  sf_init(rm);
  a.v = v1;
  b.v = v2;
  return sf_pack64(f64_sub(a, b).v);
}

sf_res64 sf_f64mul(uint64_t rm, uint64_t v1, uint64_t v2)
{
  float64_t a, b;
  sf_init(rm);
  a.v = v1;
  b.v = v2;
  return sf_pack64(f64_mul(a, b).v);
}

sf_res64 sf_f64div(uint64_t rm, uint64_t v1, uint64_t v2)
{
  float64_t a, b;
  sf_init(rm);
  a.v = v1;
  b.v = v2;
  return sf_pack64(f64_div(a, b).v);
}

sf_res64 sf_f64muladd(uint64_t rm, uint64_t v1, uint64_t v2,
                      uint64_t v3)
{
  float64_t a, b, c;
  sf_init(rm);
  a.v = v1;
  b.v = v2;
  c.v = v3;
  return sf_pack64(f64_mulAdd(a, b, c).v);
}

sf_res64 sf_f64sqrt(uint64_t rm, uint64_t v)
{
  float64_t a;
  sf_init(rm);
  a.v = v;
  return sf_pack64(f64_sqrt(a).v);
}

static sf_resbool sf_packbool(bool v)
{
  sf_resbool r;
  r.ztup0 = softfloat_exceptionFlags;
  r.ztup1 = v;
  return r;
}

/* Quiet <= for FMIN/FMAX: NV only on a signalling NaN. */
sf_resbool sf_f64le_quiet(uint64_t v1, uint64_t v2)
{
  float64_t a, b;
  sf_init(0);
  a.v = v1;
  b.v = v2;
  return sf_packbool(f64_le_quiet(a, b));
}

/* FEQ: quiet, NV only on a signalling NaN. */
sf_resbool sf_f64eq(uint64_t v1, uint64_t v2)
{
  float64_t a, b;
  sf_init(0);
  a.v = v1;
  b.v = v2;
  return sf_packbool(f64_eq(a, b));
}

/* FLT/FLE: signalling, NV on any NaN input. */
sf_resbool sf_f64lt(uint64_t v1, uint64_t v2)
{
  float64_t a, b;
  sf_init(0);
  a.v = v1;
  b.v = v2;
  return sf_packbool(f64_lt(a, b));
}

sf_resbool sf_f64le(uint64_t v1, uint64_t v2)
{
  float64_t a, b;
  sf_init(0);
  a.v = v1;
  b.v = v2;
  return sf_packbool(f64_le(a, b));
}

/* Float -> int: explicit rounding mode, exact = true so the
   inexact flag is raised (RISC-V FCVT behaviour). Overflow and
   NaN saturate per the RISCV specialization. */
sf_res64 sf_f64toi64(uint64_t rm, uint64_t v)
{
  float64_t a;
  sf_init(rm);
  a.v = v;
  return sf_pack64((uint64_t)f64_to_i64(a, (uint_fast8_t)rm, true));
}

sf_res64 sf_f64toui64(uint64_t rm, uint64_t v)
{
  float64_t a;
  sf_init(rm);
  a.v = v;
  return sf_pack64(f64_to_ui64(a, (uint_fast8_t)rm, true));
}

sf_res64 sf_i64tof64(uint64_t rm, uint64_t v)
{
  sf_init(rm);
  return sf_pack64(i64_to_f64((int64_t)v).v);
}

sf_res64 sf_ui64tof64(uint64_t rm, uint64_t v)
{
  sf_init(rm);
  return sf_pack64(ui64_to_f64(v).v);
}

sf_res32 sf_f64tof32(uint64_t rm, uint64_t v)
{
  float64_t a;
  sf_res32 r;
  sf_init(rm);
  a.v = v;
  r.ztup1 = f64_to_f32(a).v;
  r.ztup0 = softfloat_exceptionFlags;
  return r;
}

sf_res64 sf_f32tof64(uint64_t rm, uint64_t v)
{
  float32_t a;
  sf_init(rm);
  a.v = (uint32_t)v;
  return sf_pack64(f32_to_f64(a).v);
}
