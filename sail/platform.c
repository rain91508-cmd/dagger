/* Host hooks for the DAGGER Sail model (see platform.sail).
   Sail C ABI: bits(<=64) values are uint64_t, unit is int. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "sail.h"

unit dagger_putchar(uint64_t c)
{
  putchar((int)(c & 0xff));
  fflush(stdout);
  return UNIT;
}

unit dagger_exit(uint64_t code)
{
  exit((int)code);
  return UNIT;
}

bool dagger_trace_enabled(unit u)
{
  (void)u;
  return getenv("DAGGER_TRACE") != NULL;
}
