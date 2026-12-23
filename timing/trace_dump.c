/* DAGGER binary trace dump / validator (timing-model stage 1).
 *
 * Usage: trace-dump [--check] <trace-file | ->
 * Default: print the header and one text line per record.
 * --check: validate only, print a one-line summary.
 * Exit 0 on a valid trace, 1 on any format violation,
 * 2 on usage / IO errors.  Format: sail/trace.h.
 *
 * Validation: header magic/version/sizes/nlanes/endian marker;
 * file is header + whole records; seq starts at 0 and steps
 * by 1; exactly one END trailer, last, with instruction +
 * event counts summing to its seq; producer links are -1 or
 * name an earlier instruction record; placement and source /
 * destination lane, hand and kind bounds; instruction length
 * sanity (LDESC literal-block lengths included); descriptor
 * references (phase / late-EA desc_seq names an earlier
 * descriptor record; a descriptor record's desc_seq is its
 * own seq); event flag agrees with class; an INCOMPLETE
 * record is immediately followed by the trailer. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../sail/trace.h"

static const char *path;
static long errors;

static void fail(uint64_t seq, const char *what)
{
  /* Cap printed errors: a corrupt long trace must not flood. */
  if (errors < 20)
    fprintf(stderr, "trace-dump: %s: seq %llu: %s\n", path,
            (unsigned long long)seq, what);
  errors++;
}

/* History bitsets indexed by seq: was the record an event,
 * was it a descriptor record.  Grown as the stream advances,
 * so checking a long trace is O(records) time and
 * O(records/8) memory. */
static uint8_t *hist_event;
static uint8_t *hist_desc;
static uint64_t hist_cap;

static void hist_set(uint64_t seq, int is_event, int is_desc)
{
  if (seq >= hist_cap) {
    uint64_t cap = hist_cap ? hist_cap : 1024;
    while (seq >= cap) cap *= 2;
    hist_event = realloc(hist_event, cap / 8 + 1);
    hist_desc = realloc(hist_desc, cap / 8 + 1);
    if (!hist_event || !hist_desc) {
      fprintf(stderr, "trace-dump: out of memory\n");
      exit(2);
    }
    memset(hist_event + hist_cap / 8, 0, cap / 8 + 1 - hist_cap / 8);
    memset(hist_desc + hist_cap / 8, 0, cap / 8 + 1 - hist_cap / 8);
    hist_cap = cap;
  }
  if (is_event) hist_event[seq / 8] |= 1u << (seq % 8);
  if (is_desc) hist_desc[seq / 8] |= 1u << (seq % 8);
}

static int hist_get(const uint8_t *bits, uint64_t seq)
{
  if (seq >= hist_cap) return 0;
  return (bits[seq / 8] >> (seq % 8)) & 1u;
}

static void print_flags(uint8_t f)
{
  int first = 1;
  if (!f) {
    printf("-");
    return;
  }
  if (f & DGTR_F_TAKEN) { printf("taken"); first = 0; }
  if (f & DGTR_F_TRAP) { printf("%strap", first ? "" : ","); first = 0; }
  if (f & DGTR_F_HALT) { printf("%shalt", first ? "" : ","); first = 0; }
  if (f & DGTR_F_EVENT) { printf("%sevent", first ? "" : ","); first = 0; }
  if (f & DGTR_F_INCOMPLETE) {
    printf("%sincomplete", first ? "" : ",");
    first = 0;
  }
  if (f & ~(DGTR_F_TAKEN | DGTR_F_TRAP | DGTR_F_HALT |
            DGTR_F_EVENT | DGTR_F_INCOMPLETE))
    printf("%s0x%02x", first ? "" : ",", f);
}

static void print_record(const struct dgtr_record *r)
{
  int i;
  printf("seq=%llu pc=0x%llx next=0x%llx len=%u class=%s "
         "lane=%u fiber=%u flags=",
         (unsigned long long)r->seq,
         (unsigned long long)r->pc,
         (unsigned long long)r->next_pc, r->len,
         dgtr_class_name(r->cls), r->lane, r->fiber);
  print_flags(r->flags);
  printf(" insn=0x%llx desc=%lld ea=0x%llx aux=%lld aux2=%lld",
         (unsigned long long)r->insn, (long long)r->desc_seq,
         (unsigned long long)r->mem_ea, (long long)r->aux,
         (long long)r->aux2);
  for (i = 0; i < r->nsrc && i < 4; i++) {
    uint32_t m = r->src_meta[i];
    printf(" src%d=%lld:%s/l%u/h%u/d%u", i,
           (long long)r->src_prod[i],
           dgtr_src_kind_name(m & 0xff), (m >> 8) & 0xff,
           (m >> 16) & 0xff, (m >> 24) & 0xff);
  }
  for (i = 0; i < r->ndst && i < 2; i++) {
    uint32_t m = r->dst_meta[i];
    printf(" dst%d=%s/l%u/h%u/f%u@%d", i,
           dgtr_dst_kind_name(m & 0xff), (m >> 8) & 0xff,
           (m >> 16) & 0xff, (m >> 24) & 0xff,
           r->dst_slot[i]);
  }
  /* Decoded annotations for the packed aux fields. */
  if (r->cls == DGTR_LDOP16 || r->cls == DGTR_LDOPX) {
    uint64_t a = (uint64_t)r->aux;
    /* Wide experimental fields ride aux[25:] (trace.h); the
     * low packing is the v1 truncation of the same values. */
    printf(" desc_load size=%llu mode=%llu stream=%llu "
           "kind=%llu dep=%llu reuse=%llu offset=%lld "
           "anchor=%lld",
           (unsigned long long)(a & 3),
           (unsigned long long)((a >> 2) & 3),
           (unsigned long long)((a >> 25) & 31),
           (unsigned long long)((a >> 7) & 3),
           (unsigned long long)((a >> 30) & 255),
           (unsigned long long)((a >> 15) & 1),
           (long long)((a >> 38) & 65535) - 32768,
           (long long)r->aux2);
  } else if (r->cls == DGTR_STOP16 || r->cls == DGTR_STOPX) {
    uint64_t a = (uint64_t)r->aux;
    printf(" desc_store size=%llu class=%llu link=%llu "
           "reuse=%llu offset=%lld pred=%lld",
           (unsigned long long)(a & 3),
           (unsigned long long)((a >> 22) & 63),
           (unsigned long long)((a >> 28) & 255),
           (unsigned long long)((a >> 12) & 1),
           (long long)((a >> 36) & 65535) - 32768,
           (long long)r->aux2);
  } else if (r->cls == DGTR_PAD) {
    printf(" pad hand=%lld count=%lld", (long long)r->aux2,
           (long long)r->aux);
  } else if (r->cls == DGTR_EVENT_STREAM) {
    uint64_t a = (uint64_t)r->aux;
    static const char *const sub[4] = { "cfg", "template",
                                        "push", "pop" };
    int s = (int)(a & 0xff);
    printf(" stream %s id=%llu form=%llu intent=%llu "
           "valid=%llu stride=%d count=%llu pfsp=0x%llx",
           s < 4 ? sub[s] : "?",
           (unsigned long long)((a >> 8) & 0xff),
           (unsigned long long)((a >> 16) & 0xff),
           (unsigned long long)((a >> 24) & 1),
           (unsigned long long)((a >> 25) & 1),
           s < 2 ? (int)(int32_t)((uint64_t)r->aux2 & 0xffffffff)
                 : (int)(int16_t)((a >> 26) & 0xffff),
           s < 2 ? (unsigned long long)(((uint64_t)r->aux2 >> 32)
                                        & 0xffff)
                 : (unsigned long long)((a >> 42) & 0xfff),
           (unsigned long long)r->aux2);
  } else if (r->cls == DGTR_EVENT_LATE_EA) {
    printf(" late_ea store=%lld pos=%lld",
           (long long)(r->aux & 1), (long long)(r->aux >> 1));
  } else if (r->cls == DGTR_EVENT_TRAP) {
    printf(" trap cause=%lld saved_cursor=%lld",
           (long long)r->aux, (long long)r->aux2);
  }
  for (i = 0; i < r->ndst && i < 2; i++) {
    if ((r->dst_meta[i] & 0xff) == DGTR_DST_PHASE)
      printf(" phase hand=%lld pos=%lld",
             (long long)(r->aux & 0xff),
             (long long)(r->aux >> 8));
  }
  if (r->cls == DGTR_END)
    printf(" END instr=%lld events=%lld",
           (long long)r->aux, (long long)r->aux2);
  printf("\n");
}

int main(int argc, char **argv)
{
  int check_only = 0;
  FILE *in;
  struct dgtr_header hdr;
  struct dgtr_record r;
  uint64_t expect_seq = 0;
  uint64_t instr = 0, events = 0;
  int saw_end = 0;
  int prev_incomplete = 0;

  if (argc == 3 && strcmp(argv[1], "--check") == 0) {
    check_only = 1;
    path = argv[2];
  } else if (argc == 2) {
    path = argv[1];
  } else {
    fprintf(stderr, "usage: trace-dump [--check] <file|->\n");
    return 2;
  }
  in = strcmp(path, "-") == 0 ? stdin : fopen(path, "rb");
  if (!in) {
    perror(path);
    return 2;
  }
  if (fread(&hdr, sizeof(hdr), 1, in) != 1) {
    fprintf(stderr, "trace-dump: %s: truncated header\n", path);
    return 1;
  }
  if (memcmp(hdr.magic, DGTR_MAGIC, 4) != 0) {
    fprintf(stderr, "trace-dump: %s: bad magic\n", path);
    return 1;
  }
  if (hdr.version != DGTR_VERSION ||
      hdr.header_size != DGTR_HEADER_SIZE ||
      hdr.record_size != DGTR_RECORD_SIZE ||
      hdr.endian != DGTR_ENDIAN_MARKER ||
      hdr.nlanes < 1 || hdr.nlanes > 8) {
    fprintf(stderr,
            "trace-dump: %s: bad header version=%u "
            "header_size=%u record_size=%u nlanes=%u\n",
            path, hdr.version, hdr.header_size,
            hdr.record_size, hdr.nlanes);
    return 1;
  }
  hdr.meta[sizeof(hdr.meta) - 1] = '\0';
  hdr.elf[sizeof(hdr.elf) - 1] = '\0';
  if (!check_only)
    printf("header version=%u record_size=%u nlanes=%u "
           "meta=%s elf=%s\n",
           hdr.version, hdr.record_size, hdr.nlanes, hdr.meta,
           hdr.elf);

  for (;;) {
    size_t got = fread(&r, 1, sizeof(r), in);
    int i;
    if (got == 0) break;
    if (got != sizeof(r)) {
      fprintf(stderr,
              "trace-dump: %s: truncated record at seq %llu "
              "(%zu of %zu bytes)\n",
              path, (unsigned long long)expect_seq, got,
              sizeof(r));
      errors++;
      break;
    }
    if (saw_end) fail(r.seq, "record after END trailer");
    if (prev_incomplete && r.cls != DGTR_END)
      fail(r.seq, "record after INCOMPLETE is not END");
    prev_incomplete = (r.flags & DGTR_F_INCOMPLETE) != 0;
    if (r.seq != expect_seq)
      fail(r.seq, "seq not monotonic +1 from 0");
    expect_seq = r.seq + 1;
    if (r.cls >= DGTR_CLASS_COUNT) {
      fail(r.seq, "unknown class");
      continue;
    }
    if (r.cls == DGTR_END) {
      saw_end = 1;
      if (!(r.flags & DGTR_F_EVENT))
        fail(r.seq, "END without event flag");
      if (r.aux < 0 || r.aux2 < 0 ||
          (uint64_t)r.aux != instr ||
          (uint64_t)r.aux2 != events ||
          (uint64_t)(r.aux + r.aux2) != r.seq)
        fail(r.seq, "END counts do not match records seen");
      if (r.len != 0) fail(r.seq, "END len nonzero");
    } else if (dgtr_is_event_class(r.cls)) {
      events++;
      if (!(r.flags & DGTR_F_EVENT))
        fail(r.seq, "event class without event flag");
      if (r.len != 0) fail(r.seq, "event len nonzero");
      if (r.lane >= hdr.nlanes || r.fiber >= 64)
        fail(r.seq, "event placement out of bounds");
    } else {
      instr++;
      if (r.flags & DGTR_F_EVENT)
        fail(r.seq, "instruction with event flag");
      if (r.lane >= hdr.nlanes || r.fiber >= 64)
        fail(r.seq, "placement out of bounds");
      if (r.cls == DGTR_LDESC) {
        if (r.len < 16 || r.len > 248 || r.len % 8 != 0)
          fail(r.seq, "LDESC len not 16..248 step 8");
      } else if (r.len != 2 && r.len != 4 && r.len != 6 &&
                 r.len != 8 && r.len != 16) {
        fail(r.seq, "instruction len not in {2,4,6,8,16}");
      }
    }
    if (r.nsrc > 4) fail(r.seq, "nsrc > 4");
    if (r.ndst > 2) fail(r.seq, "ndst > 2");
    for (i = 0; i < r.nsrc && i < 4; i++) {
      uint32_t m = r.src_meta[i];
      int kind = m & 0xff, lane = (m >> 8) & 0xff;
      int hand = (m >> 16) & 0xff, dist = (m >> 24) & 0xff;
      if (kind == DGTR_SRC_NONE ||
          kind >= DGTR_SRC_KIND_COUNT)
        fail(r.seq, "bad source kind");
      if (lane >= (int)hdr.nlanes)
        fail(r.seq, "source lane out of bounds");
      /* Bounds are the experimental endpoint maxima; current
       * traces sit strictly inside them. */
      if ((kind == DGTR_SRC_HAND &&
           (hand > 31 || (hand >= 13 && hand <= 15) ||
            dist >= 128)) ||
          (kind == DGTR_SRC_REMOTE &&
           (hand > 31 || (hand >= 13 && hand <= 15) ||
            dist >= 128)) ||
          (kind == DGTR_SRC_RESULT &&
           (hand < 13 || hand > 20 || dist >= 32)) ||
          (kind == DGTR_SRC_CHAIN && dist >= 64))
        fail(r.seq, "source hand/dist out of bounds");
      if (r.src_prod[i] < -1 ||
          r.src_prod[i] >= (int64_t)r.seq)
        fail(r.seq, "producer not < consumer (or -1)");
      else if (r.src_prod[i] >= 0 &&
               hist_get(hist_event, (uint64_t)r.src_prod[i]))
        fail(r.seq, "producer is an event record");
    }
    for (i = 0; i < r.ndst && i < 2; i++) {
      uint32_t m = r.dst_meta[i];
      int kind = m & 0xff, lane = (m >> 8) & 0xff;
      int hand = (m >> 16) & 0xff, fiber = (m >> 24) & 0xff;
      if (kind == DGTR_DST_NONE ||
          kind >= DGTR_DST_KIND_COUNT)
        fail(r.seq, "bad destination kind");
      if (lane >= (int)hdr.nlanes || fiber >= 64)
        fail(r.seq, "destination lane/fiber out of bounds");
      if ((kind == DGTR_DST_HAND &&
           (hand > 31 || (hand >= 13 && hand <= 15))) ||
          (kind == DGTR_DST_PHASE && (hand < 13 || hand > 15)))
        fail(r.seq, "destination hand out of bounds");
    }
    /* Descriptor references.  A PAD on hands 0-12, or a
     * zero-count PAD 13/14, allocates no descriptor. */
    if (dgtr_is_descriptor_class(r.cls) &&
        !(r.cls == DGTR_PAD && (r.aux2 < 13 || r.aux == 0))) {
      /* An INCOMPLETE descriptor record may have breached
       * before allocation completed (e.g. stream trigger),
       * leaving desc_seq unset. */
      if (r.desc_seq != (int64_t)r.seq &&
          !((r.flags & DGTR_F_INCOMPLETE) && r.desc_seq == -1))
        fail(r.seq, "descriptor desc_seq is not own seq");
    } else if (r.cls == DGTR_EVENT_LATE_EA) {
      if (r.desc_seq < 0 || r.desc_seq >= (int64_t)r.seq ||
          !hist_get(hist_desc, (uint64_t)r.desc_seq))
        fail(r.seq, "late-EA desc_seq not an earlier descriptor");
    } else {
      int has_phase = 0;
      for (i = 0; i < r.ndst && i < 2; i++)
        if ((r.dst_meta[i] & 0xff) == DGTR_DST_PHASE)
          has_phase = 1;
      if (has_phase) {
        if (r.desc_seq < 0 || r.desc_seq >= (int64_t)r.seq ||
            !hist_get(hist_desc, (uint64_t)r.desc_seq))
          fail(r.seq, "phase desc_seq not an earlier descriptor");
      } else if (r.desc_seq != -1) {
        fail(r.seq, "desc_seq set on non-phase record");
      }
    }
    hist_set(r.seq, dgtr_is_event_class(r.cls) ||
                        r.cls == DGTR_END,
             dgtr_is_descriptor_class(r.cls) &&
                 r.desc_seq == (int64_t)r.seq &&
                 !(r.cls == DGTR_PAD &&
                   (r.aux2 < 13 || r.aux == 0)));
    if (!check_only) print_record(&r);
  }
  if (!saw_end) {
    fprintf(stderr, "trace-dump: %s: missing END trailer\n",
            path);
    errors++;
  }
  if (in != stdin) fclose(in);
  if (errors) {
    fprintf(stderr, "trace-dump: %s: %ld error(s)\n", path,
            errors);
    return 1;
  }
  if (check_only)
    printf("OK %s instr=%llu events=%llu records=%llu\n", path,
           (unsigned long long)instr,
           (unsigned long long)events,
           (unsigned long long)(instr + events + 1));
  return 0;
}
