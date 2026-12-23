/* Binary trace emitter (timing-model stage 1, trace.h).
 *
 * Sail hooks call into here; producer resolution lives in the
 * C arrays below, updated at write hooks and read at source
 * hooks, so the timing model never re-derives hand arithmetic.
 * One pending instruction record is assembled between
 * dagger_trace_begin/end; event records raised during the
 * instruction (stream config, late EA, descriptor-fault trap)
 * are queued with their own seq and flushed right after it,
 * keeping file order == seq order.  A contract breach leaves
 * the pending record unended; dagger_trace_finish (from
 * dagger_exit) flushes it flagged INCOMPLETE plus the END
 * trailer, so even a breaching run yields a valid trace.
 *
 * With neither DAGGER_TRACE_FILE nor DAGGER_TRACE_FD set,
 * dagger_trace_init returns false, the Sail trace_enabled
 * register stays false, every hook site is guarded by it, and
 * behaviour is unchanged. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sail.h"
#include "trace.h"

static FILE *trace_out;
static int trace_on;
static int trace_finished;
static uint64_t next_seq;
static uint64_t instr_count;
static uint64_t event_count;

static struct dgtr_record pending;
static int pending_active;
static int pending_placement_valid;
static int trap_placement_valid;
static int mark_remote_next;
static int suppress_fiber_next;
static int in_progress;

static struct dgtr_record *event_queue;
static size_t event_len;
static size_t event_cap;

/* Producer seq per architectural slot; -1 = initial value.
 * Sized for the experimental endpoint (8 lanes x 32 hands x
 * depth 128, 64 fibers/lane, 256 results); the record format
 * is unchanged (experimental-encoding.md). */
static int64_t hand_prod[8][32][128];
static int64_t fiber_prod[8][64];
static int64_t result_prod[256];
static int64_t special_prod[8];

/* Descriptor position -> descriptor record seq, ring-indexed
 * by the endpoint window depths (256 load / 128 store). */
static int64_t load_desc_seq[256];
static int64_t load_desc_pos[256];
static int64_t store_desc_seq[128];
static int64_t store_desc_pos[128];

/* Experimental cursor packing lane * 256 + fiber, vs the
 * current lane[7:5] | fiber[4:0] (Sail pack_cursor). */
static int exp_mode(void)
{
  const char *v = getenv("DAGGER_EXP");
  return v && v[0] && strcmp(v, "0") != 0;
}
static int cursor_lane_of(uint64_t c)
{
  return exp_mode() ? (int)((c >> 8) & 0xff) : (int)((c >> 5) & 7);
}
static int cursor_fiber_of(uint64_t c)
{
  return exp_mode() ? (int)(c & 0xff) : (int)(c & 31);
}

static void trace_die(const char *what)
{
  fprintf(stderr, "dagger: trace: %s failed\n", what);
  exit(70);
}

static void write_record(const struct dgtr_record *r)
{
  if (fwrite(r, sizeof(*r), 1, trace_out) != 1)
    trace_die("write");
}

static void init_record(struct dgtr_record *r, int cls)
{
  int i;
  memset(r, 0, sizeof(*r));
  r->seq = next_seq++;
  r->desc_seq = -1;
  for (i = 0; i < 4; i++) r->src_prod[i] = -1;
  r->cls = (uint16_t)cls;
}

static void queue_event(struct dgtr_record *r)
{
  event_count++;
  if (!pending_active) {
    write_record(r);
    return;
  }
  if (event_len == event_cap) {
    size_t cap = event_cap ? event_cap * 2 : 64;
    struct dgtr_record *q =
      realloc(event_queue, cap * sizeof(*q));
    if (!q) trace_die("event queue realloc");
    event_queue = q;
    event_cap = cap;
  }
  event_queue[event_len++] = *r;
}

static void flush_events(void)
{
  size_t i;
  for (i = 0; i < event_len; i++) write_record(&event_queue[i]);
  event_len = 0;
}

static uint32_t src_meta(int kind, int lane, int hand, int dist)
{
  return (uint32_t)kind | ((uint32_t)(lane & 0xff) << 8) |
         ((uint32_t)(hand & 0xff) << 16) |
         ((uint32_t)(dist & 0xff) << 24);
}

static uint32_t dst_meta(int kind, int lane, int hand, int fiber)
{
  return (uint32_t)kind | ((uint32_t)(lane & 0xff) << 8) |
         ((uint32_t)(hand & 0xff) << 16) |
         ((uint32_t)(fiber & 0xff) << 24);
}

static void note_placement(int lane, int fiber)
{
  if (!pending_active) return;
  pending.lane = (uint8_t)lane;
  pending.fiber = (uint8_t)fiber;
  pending_placement_valid = 1;
}

static void add_src(int64_t prod, int kind, int lane, int hand,
                    int dist)
{
  if (!pending_active || pending.nsrc >= 4) return;
  pending.src_prod[pending.nsrc] = prod;
  pending.src_meta[pending.nsrc] =
    src_meta(kind, lane, hand, dist);
  pending.nsrc++;
}

/* First two destinations are kept; a third or later write
 * (PAD minting many slots) replaces dst[1], so dst[0]/dst[1]
 * are the first and last destinations. */
static void add_dst(int kind, int lane, int hand, int fiber,
                    int32_t slot)
{
  int i;
  if (!pending_active) return;
  i = pending.ndst < 2 ? pending.ndst++ : 1;
  pending.dst_meta[i] = dst_meta(kind, lane, hand, fiber);
  pending.dst_slot[i] = slot;
}

static int64_t desc_seq_for(int is_store, int64_t pos)
{
  if (is_store) {
    int i = (int)(pos % 128);
    if (i < 0) i += 64;
    return store_desc_pos[i] == pos ? store_desc_seq[i] : -1;
  } else {
    int i = (int)(pos % 256);
    if (i < 0) i += 96;
    return load_desc_pos[i] == pos ? load_desc_seq[i] : -1;
  }
}

static void finish_atexit(void)
{
  dagger_trace_finish(0);
}

bool dagger_trace_init(uint64_t nlanes)
{
  const char *file = getenv("DAGGER_TRACE_FILE");
  const char *fd_env = getenv("DAGGER_TRACE_FD");
  const char *meta;
  const char *elf;
  struct dgtr_header hdr;
  int i, j, k;

  if (trace_on) return true;
  if ((!file || !file[0]) && (!fd_env || !fd_env[0]))
    return false;

  if (file && file[0]) {
    trace_out = fopen(file, "wb");
    if (!trace_out) trace_die("open DAGGER_TRACE_FILE");
  } else {
    char *end = NULL;
    long fd = strtol(fd_env, &end, 10);
    if (!end || *end != '\0' || fd < 0 || fd > 1048576)
      trace_die("parse DAGGER_TRACE_FD");
    trace_out = fdopen((int)fd, "wb");
    if (!trace_out) trace_die("fdopen DAGGER_TRACE_FD");
  }
  /* Block-buffered emission: one fwrite per record into a
   * 1 MiB buffer; a pipe consumer sees whole blocks and
   * backpressure is the pipe's own. */
  setvbuf(trace_out, NULL, _IOFBF, 1 << 20);

  for (i = 0; i < 8; i++) {
    special_prod[i] = -1;
    for (j = 0; j < 64; j++) fiber_prod[i][j] = -1;
    for (j = 0; j < 32; j++)
      for (k = 0; k < 128; k++) hand_prod[i][j][k] = -1;
  }
  for (i = 0; i < 256; i++) {
    result_prod[i] = -1;
    load_desc_seq[i] = -1;
    load_desc_pos[i] = -1;
  }
  for (i = 0; i < 128; i++) {
    store_desc_seq[i] = -1;
    store_desc_pos[i] = -1;
  }

  memset(&hdr, 0, sizeof(hdr));
  memcpy(hdr.magic, DGTR_MAGIC, 4);
  hdr.version = DGTR_VERSION;
  hdr.header_size = DGTR_HEADER_SIZE;
  hdr.record_size = DGTR_RECORD_SIZE;
  hdr.nlanes = (uint32_t)nlanes;
  hdr.endian = DGTR_ENDIAN_MARKER;
  meta = getenv("DAGGER_TRACE_META");
  elf = getenv("DAGGER_TRACE_ELF");
  if (meta)
    strncpy(hdr.meta, meta, sizeof(hdr.meta) - 1);
  if (elf)
    strncpy(hdr.elf, elf, sizeof(hdr.elf) - 1);
  if (fwrite(&hdr, sizeof(hdr), 1, trace_out) != 1)
    trace_die("write header");

  trace_on = 1;
  atexit(finish_atexit);
  return true;
}

void dagger_trace_finish(int exit_code)
{
  struct dgtr_record end;
  (void)exit_code;
  if (!trace_on || trace_finished) return;
  trace_finished = 1;
  if (pending_active) {
    pending.flags |= DGTR_F_INCOMPLETE | DGTR_F_HALT;
    if (!pending_placement_valid && !trap_placement_valid) {
      pending.lane = 0;
      pending.fiber = 0;
    }
    write_record(&pending);
    instr_count++;
    pending_active = 0;
  }
  flush_events();
  memset(&end, 0, sizeof(end));
  end.seq = next_seq;
  end.desc_seq = -1;
  end.aux = (int64_t)instr_count;
  end.aux2 = (int64_t)event_count;
  end.src_prod[0] = end.src_prod[1] = -1;
  end.src_prod[2] = end.src_prod[3] = -1;
  end.cls = DGTR_END;
  end.flags = DGTR_F_EVENT;
  write_record(&end);
  fflush(trace_out);
  fclose(trace_out);
  trace_out = NULL;
}

unit dagger_trace_begin(uint64_t pc, uint64_t len,
                        uint64_t insn, uint64_t cls)
{
  if (pending_active) {
    /* Should not happen (step ends every record); flush the
     * stale record incomplete rather than losing seq order. */
    pending.flags |= DGTR_F_INCOMPLETE;
    write_record(&pending);
    instr_count++;
    pending_active = 0;
    flush_events();
  }
  init_record(&pending, (int)cls);
  pending.pc = pc;
  pending.insn = insn;
  pending.len = (uint8_t)len;
  pending_active = 1;
  pending_placement_valid = 0;
  trap_placement_valid = 0;
  mark_remote_next = 0;
  suppress_fiber_next = 0;
  return UNIT;
}

unit dagger_trace_end(uint64_t next_pc, uint64_t cursor,
                      bool halted)
{
  int cls;
  if (!pending_active) return UNIT;
  cls = pending.cls;
  pending.next_pc = next_pc;
  if (!trap_placement_valid) {
    pending.lane = (uint8_t)cursor_lane_of(cursor);
    pending.fiber = (uint8_t)cursor_fiber_of(cursor);
  }
  if (cls == DGTR_CALL32 || cls == DGTR_CALLX ||
      cls == DGTR_JMP48 ||
      ((cls == DGTR_BRS || cls == DGTR_BR32 ||
        cls == DGTR_BRCMP) &&
       next_pc != pending.pc + pending.len) ||
      ((cls == DGTR_SYS16 || cls == DGTR_SYS32 ||
        cls == DGTR_SYS64) && pending.aux == 22))
    pending.flags |= DGTR_F_TAKEN;
  if (halted) pending.flags |= DGTR_F_HALT;
  write_record(&pending);
  instr_count++;
  pending_active = 0;
  flush_events();
  return UNIT;
}

unit dagger_trace_read_ring(uint64_t lane, uint64_t hand,
                            uint64_t dist, uint64_t slot)
{
  int64_t prod = -1;
  int kind = mark_remote_next ? DGTR_SRC_REMOTE : DGTR_SRC_HAND;
  mark_remote_next = 0;
  if (lane < 8 && hand < 32 && slot < 128)
    prod = hand_prod[lane][hand][slot];
  add_src(prod, kind, (int)lane, (int)hand, (int)dist);
  if (kind == DGTR_SRC_HAND)
    note_placement((int)lane, pending.fiber);
  return UNIT;
}

unit dagger_trace_write_ring(uint64_t lane, uint64_t hand,
                             uint64_t slot, uint64_t w,
                             uint64_t fiber)
{
  if (pending_active && lane < 8 && hand < 32 && slot < 128)
    hand_prod[lane][hand][slot] = (int64_t)pending.seq;
  note_placement((int)lane, (int)fiber);
  add_dst(DGTR_DST_HAND, (int)lane, (int)hand, (int)fiber,
          (int32_t)w);
  return UNIT;
}

unit dagger_trace_read_result(uint64_t combined, uint64_t index,
                              uint64_t lane, uint64_t fiber)
{
  int64_t prod = result_prod[index % 256];
  note_placement((int)lane, (int)fiber);
  add_src(prod, DGTR_SRC_RESULT, (int)lane,
          13 + (int)(combined / 32), (int)(combined % 32));
  return UNIT;
}

unit dagger_trace_read_fiber(uint64_t lane, uint64_t fiber)
{
  if (suppress_fiber_next) {
    suppress_fiber_next = 0;
    return UNIT;
  }
  note_placement((int)lane, (int)fiber);
  add_src(fiber_prod[lane & 7][fiber & 63], DGTR_SRC_CHAIN,
          (int)lane, 0, (int)fiber);
  return UNIT;
}

unit dagger_trace_write_fiber(uint64_t lane, uint64_t fiber)
{
  if (pending_active)
    fiber_prod[lane & 7][fiber & 63] = (int64_t)pending.seq;
  note_placement((int)lane, (int)fiber);
  add_dst(DGTR_DST_FIBER, (int)lane, 0, (int)fiber,
          (int32_t)fiber);
  return UNIT;
}

unit dagger_trace_mark_remote(unit u)
{
  (void)u;
  mark_remote_next = 1;
  return UNIT;
}

unit dagger_trace_suppress_fiber(unit u)
{
  (void)u;
  suppress_fiber_next = 1;
  return UNIT;
}

static int special_dist(int id, int fiber)
{
  switch (id) {
  case DGTR_SPEC_LR: return 28;
  case DGTR_SPEC_SP: return 29;
  case DGTR_SPEC_FIBER: return fiber;
  case DGTR_SPEC_ZERO: return 31;
  case DGTR_SPEC_TLS: return 32;
  case DGTR_SPEC_LANE: return 33;
  case DGTR_SPEC_PC: return 34;
  default: return 35; /* cursor */
  }
}

unit dagger_trace_read_special(uint64_t id, uint64_t lane,
                               uint64_t fiber)
{
  int64_t prod = -1;
  int kind = DGTR_SRC_SPECIAL;
  note_placement((int)lane, (int)fiber);
  if (id == DGTR_SPEC_LR || id == DGTR_SPEC_SP ||
      id == DGTR_SPEC_TLS)
    prod = special_prod[id];
  else if (id == DGTR_SPEC_FIBER) {
    prod = fiber_prod[lane & 7][fiber & 63];
    kind = DGTR_SRC_CHAIN;
  }
  add_src(prod, kind, (int)lane, 0,
          special_dist((int)id, (int)fiber));
  return UNIT;
}

unit dagger_trace_write_special(uint64_t id, uint64_t lane,
                                uint64_t fiber)
{
  if (pending_active && id < 8)
    special_prod[id] = (int64_t)pending.seq;
  note_placement((int)lane, (int)fiber);
  add_dst(DGTR_DST_SPECIAL, (int)lane, 0, (int)fiber,
          special_dist((int)id, (int)fiber));
  return UNIT;
}

unit dagger_trace_note_aux(uint64_t aux)
{
  if (pending_active) pending.aux = (int64_t)aux;
  return UNIT;
}

unit dagger_trace_note_pad(uint64_t hand, uint64_t count)
{
  if (pending_active) {
    pending.aux = (int64_t)count;
    pending.aux2 = (int64_t)hand;
  }
  return UNIT;
}

unit dagger_trace_note_csr(uint64_t addr, bool is_write,
                           uint64_t lane, uint64_t fiber)
{
  if (!pending_active) return UNIT;
  pending.aux2 = (int64_t)addr;
  note_placement((int)lane, (int)fiber);
  if (is_write)
    add_dst(DGTR_DST_CSR, (int)lane, 0, (int)fiber,
            (int32_t)addr);
  else
    add_src(-1, DGTR_SRC_CSR, (int)lane, 0, 0);
  return UNIT;
}

unit dagger_trace_desc_load(uint64_t pos, uint64_t result_index,
                            uint64_t aux, uint64_t anchor,
                            uint64_t lane, uint64_t fiber)
{
  int64_t ri = (int64_t)result_index;
  if (!pending_active) return UNIT;
  pending.desc_seq = (int64_t)pending.seq;
  pending.aux = (int64_t)aux;
  pending.aux2 = (int64_t)anchor;
  note_placement((int)lane, (int)fiber);
  add_dst(DGTR_DST_DESC_LOAD, (int)lane, 13, (int)fiber,
          (int32_t)pos);
  load_desc_seq[pos % 256] = (int64_t)pending.seq;
  load_desc_pos[pos % 256] = (int64_t)pos;
  if (ri >= 0) {
    result_prod[ri % 256] = (int64_t)pending.seq;
    add_dst(DGTR_DST_RESULT, (int)lane, 13, (int)fiber,
            (int32_t)ri);
  }
  return UNIT;
}

unit dagger_trace_desc_store(uint64_t pos, uint64_t aux,
                             uint64_t pred, uint64_t lane,
                             uint64_t fiber)
{
  if (!pending_active) return UNIT;
  pending.desc_seq = (int64_t)pending.seq;
  pending.aux = (int64_t)aux;
  pending.aux2 = (int64_t)pred;
  note_placement((int)lane, (int)fiber);
  add_dst(DGTR_DST_DESC_STORE, (int)lane, 14, (int)fiber,
          (int32_t)pos);
  store_desc_seq[pos % 128] = (int64_t)pending.seq;
  store_desc_pos[pos % 128] = (int64_t)pos;
  return UNIT;
}

unit dagger_trace_desc_pad_entry(uint64_t is_store,
                                 uint64_t pos,
                                 uint64_t result_index,
                                 uint64_t lane, uint64_t fiber)
{
  int64_t ri = (int64_t)result_index;
  if (!pending_active) return UNIT;
  pending.desc_seq = (int64_t)pending.seq;
  note_placement((int)lane, (int)fiber);
  if (is_store) {
    add_dst(DGTR_DST_DESC_STORE, (int)lane, 14, (int)fiber,
            (int32_t)pos);
    store_desc_seq[pos % 64] = (int64_t)pending.seq;
    store_desc_pos[pos % 64] = (int64_t)pos;
  } else {
    add_dst(DGTR_DST_DESC_LOAD, (int)lane, 13, (int)fiber,
            (int32_t)pos);
    load_desc_seq[pos % 256] = (int64_t)pending.seq;
    load_desc_pos[pos % 256] = (int64_t)pos;
    if (ri >= 0) {
      result_prod[ri % 256] = (int64_t)pending.seq;
      add_dst(DGTR_DST_RESULT, (int)lane, 13, (int)fiber,
              (int32_t)ri);
    }
  }
  return UNIT;
}

unit dagger_trace_phase(uint64_t hand, uint64_t pos,
                        uint64_t value, uint64_t lane,
                        uint64_t fiber)
{
  if (!pending_active) return UNIT;
  pending.desc_seq = desc_seq_for(hand != 13, (int64_t)pos);
  pending.aux = (int64_t)(hand | (pos << 8));
  pending.aux2 = hand != 13;
  pending.mem_ea = value;
  note_placement((int)lane, (int)fiber);
  add_dst(DGTR_DST_PHASE, (int)lane, (int)hand, (int)fiber,
          (int32_t)pos);
  return UNIT;
}

unit dagger_trace_fill_ea(uint64_t is_store, uint64_t pos,
                          uint64_t addr, uint64_t lane,
                          uint64_t fiber)
{
  int64_t dseq = desc_seq_for(is_store != 0, (int64_t)pos);
  struct dgtr_record ev;
  if (pending_active && dseq >= 0 &&
      pending.desc_seq == dseq) {
    /* Descriptor's own reuse EA, or the phase write that
     * binds to it: the EA rides the pending record. */
    pending.mem_ea = addr;
    return UNIT;
  }
  init_record(&ev, DGTR_EVENT_LATE_EA);
  ev.pc = pending_active ? pending.pc : 0;
  ev.mem_ea = addr;
  ev.desc_seq = dseq;
  ev.aux = (int64_t)((is_store ? 1 : 0) | (pos << 1));
  ev.lane = (uint8_t)lane;
  ev.fiber = (uint8_t)fiber;
  ev.flags = DGTR_F_EVENT;
  queue_event(&ev);
  return UNIT;
}

static void stream_event(int subtype, uint64_t id, uint64_t base,
                         uint64_t stride, uint64_t form,
                         uint64_t count, int intent, int valid,
                         uint64_t aux2, uint64_t lane,
                         uint64_t fiber)
{
  struct dgtr_record ev;
  init_record(&ev, DGTR_EVENT_STREAM);
  ev.pc = pending_active ? pending.pc : 0;
  ev.mem_ea = base;
  ev.aux = (int64_t)((uint64_t)subtype | (id << 8) |
                     (form << 16) |
                     ((uint64_t)(intent ? 1 : 0) << 24) |
                     ((uint64_t)(valid ? 1 : 0) << 25) |
                     ((stride & 0xffff) << 26) |
                     ((count & 0xfff) << 42));
  /* Experimental wide stride/count ride aux2 for config and
   * template events (aux2 was unused there; PUSH/POP keep
   * pfsp). Old readers ignore it. */
  if (subtype == 0 || subtype == 1)
    aux2 = (stride & 0xffffffffULL) | ((count & 0xffffULL) << 32);
  ev.aux2 = (int64_t)aux2;
  ev.lane = (uint8_t)lane;
  ev.fiber = (uint8_t)fiber;
  ev.flags = DGTR_F_EVENT;
  queue_event(&ev);
}

unit dagger_trace_stream_cfg(uint64_t id, uint64_t base,
                             uint64_t stride, uint64_t form,
                             uint64_t count, bool intent,
                             uint64_t lane, uint64_t fiber)
{
  stream_event(0, id, base, stride, form, count, intent, 1, 0,
               lane, fiber);
  return UNIT;
}

unit dagger_trace_stream_template(uint64_t id, bool valid,
                                  uint64_t base,
                                  uint64_t stride,
                                  uint64_t form,
                                  uint64_t count, bool intent,
                                  uint64_t lane,
                                  uint64_t fiber)
{
  stream_event(1, id, base, stride, form, count, intent,
               valid, 0, lane, fiber);
  return UNIT;
}

unit dagger_trace_stream_window(uint64_t subtype, uint64_t n,
                                uint64_t pfsp, uint64_t lane,
                                uint64_t fiber)
{
  stream_event((int)subtype, n, 0, 0, 0, 0, 0, 1, pfsp, lane,
               fiber);
  return UNIT;
}

unit dagger_trace_trap(uint64_t cause, uint64_t fault_addr,
                       uint64_t epc, uint64_t saved_cursor)
{
  if (in_progress && (cause == 1 || cause == 2)) {
    /* Descriptor fault delivered at retire during a later
     * instruction's progress cascade: its own event record,
     * placed at the descriptor's saved cursor. */
    struct dgtr_record ev;
    init_record(&ev, DGTR_EVENT_TRAP);
    ev.pc = epc;
    ev.mem_ea = fault_addr;
    ev.aux = (int64_t)cause;
    ev.aux2 = (int64_t)saved_cursor;
    ev.lane = (uint8_t)cursor_lane_of(saved_cursor);
    ev.fiber = (uint8_t)cursor_fiber_of(saved_cursor);
    ev.flags = DGTR_F_EVENT | DGTR_F_TRAP;
    queue_event(&ev);
  } else if (pending_active) {
    pending.flags |= DGTR_F_TRAP;
    pending.mem_ea = fault_addr;
    pending.aux2 = (int64_t)cause;
    pending.lane = (uint8_t)cursor_lane_of(saved_cursor);
    pending.fiber = (uint8_t)cursor_fiber_of(saved_cursor);
    trap_placement_valid = 1;
  } else {
    struct dgtr_record ev;
    init_record(&ev, DGTR_EVENT_TRAP);
    ev.pc = epc;
    ev.mem_ea = fault_addr;
    ev.aux = (int64_t)cause;
    ev.aux2 = (int64_t)saved_cursor;
    ev.lane = (uint8_t)cursor_lane_of(saved_cursor);
    ev.fiber = (uint8_t)cursor_fiber_of(saved_cursor);
    ev.flags = DGTR_F_EVENT | DGTR_F_TRAP;
    queue_event(&ev);
  }
  return UNIT;
}

unit dagger_trace_set_progress(bool p)
{
  in_progress = p;
  return UNIT;
}
