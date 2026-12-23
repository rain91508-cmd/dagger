/* Host hooks for the DAGGER Sail model (see platform.sail).
   Sail C ABI: bits(<=64) values are uint64_t, unit is int. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sail.h"
#include "trace.h"

unit dagger_putchar(uint64_t c)
{
  putchar((int)(c & 0xff));
  fflush(stdout);
  return UNIT;
}

unit dagger_exit(uint64_t code)
{
  /* Flush a pending (incomplete) trace record + END trailer;
     a no-op when binary tracing is off. */
  dagger_trace_finish((int)code);
  exit((int)code);
  return UNIT;
}

bool dagger_trace_enabled(unit u)
{
  (void)u;
  return getenv("DAGGER_TRACE") != NULL;
}

/* Checked-simulator full-CAM contract verification (D11):
   DAGGER_CHECK_CONTRACT=1 enables. Unlike DAGGER_TRACE presence,
   an explicit 0 (or empty) disables, so scripts can force the
   mode off (ambiguity ruling 73). */
bool dagger_check_contract_enabled(unit u)
{
  const char *v;
  (void)u;
  v = getenv("DAGGER_CHECK_CONTRACT");
  return v != NULL && v[0] != '\0' && strcmp(v, "0") != 0;
}
