/* FP48 arithmetic through C: f32/f64 add/sub/mul/div, fcmp,
 * conversions, select, fma, sqrt, min/max. Every check is exact in
 * binary floating point (no tolerances): the values are chosen so the
 * correctly rounded result is known bit-for-bit. Returns a check
 * number on failure, 0 on success.
 */
#include "dagger.h"

static double dadd(double a, double b) { return a + b; }
static float fmul(float a, float b) { return a * b; }

int main(void) {
  volatile double one = 1.0, two = 2.0, three = 3.0;
  volatile float fone = 1.0f, fthree = 3.0f;

  /* f64 arithmetic */
  if (dadd(1.5, 2.25) != 3.75)
    return 1;
  if (three - one != two)
    return 2;
  if (three * three != 9.0)
    return 3;
  if (one / three * three != 1.0) /* (1/3)*3 rounds to exactly 1 */
    return 4;
  if (1.0 / 0.0 <= 1e308) /* +inf */
    return 5;

  /* f32 arithmetic (widen/compute/narrow) */
  if (fmul(1.5f, 4.0f) != 6.0f)
    return 6;
  if (fone / fthree != 0.33333334f)
    return 7;
  if (fthree + fone != 4.0f)
    return 8;

  /* fcmp, including NaN predicates */
  double nan = 0.0 / 0.0;
  if (!(nan != nan))
    return 9;
  if (nan == nan || nan < one || nan > one || nan <= one || nan >= one)
    return 10;
  if (!(one < two && two > one && one <= one && two >= two && one != two))
    return 11;
  if (!(fone < 2.0f))
    return 12;

  /* conversions */
  if ((long)3.75 != 3 || (long)-3.75 != -3)
    return 13;
  if ((unsigned long)3.75 != 3)
    return 14;
  if ((double)42 != 42.0 || (double)-7 != -7.0)
    return 15;
  if ((double)(unsigned)4000000000u != 4000000000.0)
    return 16;
  if ((float)three != 3.0f || (double)fone != 1.0)
    return 17;
  if ((int)2.5f != 2 || (float)-9 != -9.0f)
    return 18;

  /* select on FP values */
  double sel = (one < two) ? 11.0 : 22.0;
  if (sel != 11.0)
    return 19;
  float fsel = (fone > 2.0f) ? 1.0f : 2.0f;
  if (fsel != 2.0f)
    return 20;

  /* sqrt / fma / min / max via builtins (no libm) */
  if (__builtin_sqrt(16.0) != 4.0)
    return 21;
  if (__builtin_sqrtf(2.25f) != 1.5f)
    return 22;
  if (__builtin_fma(2.0, 3.0, 4.0) != 10.0)
    return 23;
  if (__builtin_fmaf(2.0f, 3.0f, 4.0f) != 10.0f)
    return 24;
  if (__builtin_fmin(3.0, 7.0) != 3.0 || __builtin_fmax(3.0, 7.0) != 7.0)
    return 25;
  if (__builtin_fmin(nan, 7.0) != 7.0) /* minimumNum suppresses NaN */
    return 26;

  /* fabs/fneg/copysign (bit-operation lowerings) */
  if (__builtin_fabs(-2.5) != 2.5)
    return 27;
  if (__builtin_fabsf(-2.5f) != 2.5f)
    return 28;
  if (-three != -3.0 || -fone != -1.0f)
    return 29;

  /* Mixed int/FP argument slots: unified mailbox order. */
  return 0;
}
