/* Arrays, memcpy/memset/memmove loops, globals, .bss zeroing. */
#include "dagger.h"

static int data[32];
static int copy[32];
static char bytes[64];

int main(void) {
  for (int i = 0; i < 32; i++)
    data[i] = i * i - 3 * i;
  volatile size_t dn = sizeof(data);
  memcpy(copy, data, dn); /* volatile size: force the runtime libcall */
  long sum = 0;
  for (int i = 0; i < 32; i++) {
    if (copy[i] != data[i])
      return 1;
    sum += copy[i];
  }
  /* sum_{i=0}^{31} (i^2 - 3i) = 31*32*63/6 - 3*31*32/2 = 10416 - 1488 */
  if (sum != 8928)
    return 2;

  volatile size_t bn = sizeof(bytes);
  memset(bytes, 0x5a, bn);
  for (int i = 0; i < 64; i++)
    if (bytes[i] != 0x5a)
      return 3;
  /* Overlapping memmove both directions. */
  memmove(bytes + 10, bytes, 40);
  memmove(bytes, bytes + 10, 40);
  for (int i = 0; i < 50; i++)
    if (bytes[i] != 0x5a)
      return 4;
  if (memcmp(data, copy, dn) != 0)
    return 5;
  if (strlen("dagger") != 6 || strcmp("abc", "abd") >= 0)
    return 6;
  return 0;
}
