/* DAGGER i128 division libcalls.
 *
 * The backend narrows i128 add/sub/mul/shift/compare to s64 pairs but
 * legalizes i128 div/rem to the compiler-rt names. These are honest
 * shift-and-subtract implementations over unsigned __int128 (whose
 * operations the backend executes directly); division by zero follows
 * the compiler-rt convention of returning zero rather than trapping.
 */
typedef unsigned __int128 u128;
typedef __int128 i128;

static u128 udivmod(u128 a, u128 b, u128 *rem) {
  if (b == 0) {
    if (rem)
      *rem = a;
    return 0;
  }
  u128 q = 0;
  u128 r = 0;
  for (int i = 127; i >= 0; i--) {
    r = (r << 1) | ((a >> i) & 1);
    if (r >= b) {
      r -= b;
      q |= (u128)1 << i;
    }
  }
  if (rem)
    *rem = r;
  return q;
}

u128 __udivti3(u128 a, u128 b) { return udivmod(a, b, 0); }
u128 __umodti3(u128 a, u128 b) {
  u128 r;
  udivmod(a, b, &r);
  return r;
}

i128 __divti3(i128 a, i128 b) {
  int neg = (a < 0) != (b < 0);
  u128 ua = a < 0 ? (u128)(-a) : (u128)a;
  u128 ub = b < 0 ? (u128)(-b) : (u128)b;
  u128 q = udivmod(ua, ub, 0);
  return neg ? -(i128)q : (i128)q;
}

i128 __modti3(i128 a, i128 b) {
  u128 ua = a < 0 ? (u128)(-a) : (u128)a;
  u128 ub = b < 0 ? (u128)(-b) : (u128)b;
  u128 r;
  udivmod(ua, ub, &r);
  return a < 0 ? -(i128)r : (i128)r;
}
