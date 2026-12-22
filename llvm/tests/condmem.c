/* Conditional memory access kernel (stage 4c, O12 branch+PAD):
 * conditional store/load through a pointer (cannot if-convert to an
 * unconditional access: the pointer may be invalid on the untaken
 * path) against unconditional equivalents with the same signature.
 * alloc_metrics.py measures the per-function overhead. */
static long cell;

__attribute__((noinline)) long cond_store(long c, long *p, long v) {
  if (c)
    *p = v;
  return cell;
}
__attribute__((noinline)) long uncond_store(long c, long *p, long v) {
  (void)c;
  *p = v;
  return cell;
}
__attribute__((noinline)) long cond_load(long c, long *p) {
  return c ? *p : 3;
}
__attribute__((noinline)) long uncond_load(long c, long *p) {
  (void)c;
  return *p;
}

int main(void) {
  long x = 5;
  if (cond_store(1, &cell, 7) != 7)
    return 1;
  if (cond_store(0, &cell, 9) != 7)
    return 2;
  if (uncond_store(0, &cell, 9) != 9)
    return 3;
  if (cond_load(1, &x) != 5)
    return 4;
  if (cond_load(0, &x) != 3)
    return 5;
  if (uncond_load(0, &x) != 5)
    return 6;
  /* Conditional access on a path where the pointer is not taken. */
  if (cond_load(0, (long *)0) != 3)
    return 7;
  if (cond_store(0, (long *)0, 1) != 9)
    return 8;
  return 0;
}
