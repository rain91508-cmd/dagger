/* C hello: write syscall through the clang driver + runtime. */
#include "dagger.h"

int main(void) {
  const char msg[] = "hello dagger\n";
  long n = dagger_write(1, msg, sizeof(msg) - 1);
  return n == (long)(sizeof(msg) - 1) ? 0 : 1;
}
