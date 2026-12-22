/* ABI v1 through C: >8 argument slots (stack slots), aggregate
 * argument/return on both sides of 16 bytes (slots vs byval/sret),
 * varargs with a minimal printf-like consumer, mixed int/FP slots.
 */
#include "dagger.h"
#include <stdarg.h>

static long sum10(long a0, long a1, long a2, long a3, long a4, long a5,
                  long a6, long a7, long a8, long a9) {
  return a0 + a1 + a2 + a3 + a4 + a5 + a6 + a7 + a8 + a9;
}

struct Pair {
  long x, y;
}; /* 16 bytes: two slots */
struct Triple {
  long x, y, z;
}; /* 24 bytes: byval argument, sret return */
struct Mixed {
  int a;
  double b;
  float c;
}; /* 24 bytes with padding */

static long pair_sum(struct Pair p) { return p.x + p.y; }
static struct Pair pair_make(long a) {
  struct Pair p = {a, a + 1};
  return p;
}
static long triple_sum(struct Triple t) { return t.x + t.y + t.z; }
static struct Triple triple_make(long a) {
  struct Triple t = {a, a + 1, a + 2};
  return t;
}
static double mixed_sum(struct Mixed m) { return m.a + m.b + m.c; }

static long vsum(int n, ...) {
  va_list ap;
  va_start(ap, n);
  long s = 0;
  for (int i = 0; i < n; i++)
    s += va_arg(ap, long);
  va_end(ap);
  return s;
}

/* Minimal printf-like: %d %l %f %s %% into a caller buffer via write. */
static int mini_vprintf(const char *fmt, va_list ap) {
  char buf[256];
  int n = 0;
  for (const char *p = fmt; *p; p++) {
    if (*p != '%') {
      buf[n++] = *p;
      continue;
    }
    p++;
    if (*p == '%') {
      buf[n++] = '%';
    } else if (*p == 's') {
      const char *s = va_arg(ap, const char *);
      while (*s)
        buf[n++] = *s++;
    } else if (*p == 'd' || *p == 'l') {
      long v = (*p == 'd') ? va_arg(ap, int) : va_arg(ap, long);
      if (v < 0) {
        buf[n++] = '-';
        v = -v;
      }
      char rev[24];
      int j = 0;
      if (v == 0)
        rev[j++] = '0';
      while (v > 0) {
        rev[j++] = (char)('0' + v % 10);
        v /= 10;
      }
      while (j > 0)
        buf[n++] = rev[--j];
    } else if (*p == 'f') {
      double v = va_arg(ap, double);
      long ip = (long)v;
      long frac = (long)((v - (double)ip) * 1000.0 + 0.5);
      char rev[24];
      int j = 0;
      if (ip == 0)
        rev[j++] = '0';
      while (ip > 0) {
        rev[j++] = (char)('0' + ip % 10);
        ip /= 10;
      }
      while (j > 0)
        buf[n++] = rev[--j];
      buf[n++] = '.';
      buf[n++] = (char)('0' + (frac / 100) % 10);
      buf[n++] = (char)('0' + (frac / 10) % 10);
      buf[n++] = (char)('0' + frac % 10);
    }
  }
  dagger_write(1, buf, (size_t)n);
  return n;
}

static int mini_printf(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  int n = mini_vprintf(fmt, ap);
  va_end(ap);
  return n;
}

int main(void) {
  if (sum10(1, 2, 3, 4, 5, 6, 7, 8, 9, 10) != 55)
    return 1;
  struct Pair p = {20, 22};
  if (pair_sum(p) != 42)
    return 2;
  struct Pair q = pair_make(41);
  if (q.x + q.y != 83)
    return 3;
  struct Triple t = {10, 20, 12};
  if (triple_sum(t) != 42)
    return 4;
  struct Triple u = triple_make(10);
  if (u.x + u.y + u.z != 33)
    return 5;
  struct Mixed m = {1, 2.5, 0.5f};
  if (mixed_sum(m) != 4.0)
    return 6;
  /* Varargs crossing from mailbox slots into stack slots. */
  if (vsum(10, 1L, 2L, 3L, 4L, 5L, 6L, 7L, 8L, 9L, 10L) != 55)
    return 7;
  int n = mini_printf("abi %s %d %l %f %%\n", "ok", -42, 123456789L, 3.25);
  if (n != 29)
    return 8;
  return 0;
}
