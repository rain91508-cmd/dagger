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

/* Experimental 128-bit encoding mode (experimental-encoding.md):
   DAGGER_EXP=1 enables; DAGGER_EXP_LIMITS="lanes=8,hands=32,..."
   overrides endpoint defaults per limit. Unknown keys and
   out-of-range values are fatal (exit 70): a sweep point that
   silently differs from the requested one is worse than none.
   Limit ids (host_exp_limit): 0 lanes, 1 hands, 2 fibers,
   3 reach, 4 remote, 5 dest, 6 alias, 7 stream, 8 result,
   9 loadwin, 10 storewin, 11 descwin, 12 mailbox, 13 dep,
   14 link, 15 offset, 16 remotewrite. */
struct exp_limit { const char *name; long lo, hi, value; };
static struct exp_limit exp_limits[] = {
  { "lanes",    1,    8,     8 },
  { "hands",    16,   32,    32 },
  { "fibers",   1,    64,    64 },
  { "reach",    1,    128,   128 },
  { "remote",   0,    2,     2 },
  { "dest",     0,    1,     1 },
  { "alias",    1,    64,    64 },
  { "stream",   1,    31,    31 },
  { "result",   1,    256,   256 },
  { "loadwin",  1,    256,   256 },
  { "storewin", 1,    128,   128 },
  { "descwin",  1,    384,   384 },
  { "mailbox",  1,    32,    32 },
  { "dep",      0,    255,   255 },
  { "link",     0,    255,   255 },
  { "offset",   0,    32768, 32768 },
  { "remotewrite", 0, 1,     0 },
  { "remotehands", 1, 28,   28 },
  { "freehands",   1, 25,   25 },
};
static int exp_parsed;

static void exp_parse(void)
{
  const char *v;
  char buf[1024];
  char *save = NULL, *tok;
  if (exp_parsed) return;
  exp_parsed = 1;
  v = getenv("DAGGER_EXP_LIMITS");
  if (!v || !v[0]) return;
  if (strlen(v) >= sizeof(buf)) {
    fprintf(stderr, "dagger: DAGGER_EXP_LIMITS too long\n");
    exit(70);
  }
  strcpy(buf, v);
  for (tok = strtok_r(buf, ",", &save); tok;
       tok = strtok_r(NULL, ",", &save)) {
    char *eq = strchr(tok, 61);
    char *end = NULL;
    long val;
    size_t i;
    if (!eq) {
      fprintf(stderr, "dagger: bad DAGGER_EXP_LIMITS item %s\n", tok);
      exit(70);
    }
    *eq = 0;
    val = strtol(eq + 1, &end, 10);
    if (!end || *end != 0) {
      fprintf(stderr, "dagger: bad DAGGER_EXP_LIMITS value %s\n", tok);
      exit(70);
    }
    for (i = 0; i < sizeof(exp_limits) / sizeof(exp_limits[0]); i++)
      if (strcmp(tok, exp_limits[i].name) == 0) break;
    if (i == sizeof(exp_limits) / sizeof(exp_limits[0])) {
      fprintf(stderr, "dagger: unknown DAGGER_EXP_LIMITS key %s\n", tok);
      exit(70);
    }
    if (val < exp_limits[i].lo || val > exp_limits[i].hi) {
      fprintf(stderr, "dagger: DAGGER_EXP_LIMITS %s=%ld outside %ld..%ld\n",
              tok, val, exp_limits[i].lo, exp_limits[i].hi);
      exit(70);
    }
    exp_limits[i].value = val;
  }
}

bool dagger_exp_enabled(unit u)
{
  const char *v;
  (void)u;
  exp_parse();
  v = getenv("DAGGER_EXP");
  return v != NULL && v[0] != 0 && strcmp(v, "0") != 0;
}

uint64_t dagger_exp_limit(uint64_t id)
{
  exp_parse();
  if (id >= sizeof(exp_limits) / sizeof(exp_limits[0])) {
    fprintf(stderr, "dagger: bad exp limit id %llu\n",
            (unsigned long long)id);
    exit(70);
  }
  return exp_limits[id].value;
}
