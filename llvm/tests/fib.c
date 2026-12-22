/* Recursion: fib(15) = 610, printed and exit-code verified. */
#include "dagger.h"

static long fib(long n) {
  if (n < 2)
    return n;
  return fib(n - 1) + fib(n - 2);
}

int main(void) {
  long r = fib(15);
  if (r != 610)
    return 1;
  /* Print the decimal result without a libc printf. */
  char buf[24];
  int i = 0;
  long v = r;
  char rev[24];
  int j = 0;
  while (v > 0) {
    rev[j++] = (char)('0' + v % 10);
    v /= 10;
  }
  while (j > 0)
    buf[i++] = rev[--j];
  buf[i++] = '\n';
  dagger_write(1, buf, (size_t)i);
  return 0;
}
