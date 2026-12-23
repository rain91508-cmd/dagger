/* DAGGER binary trace format, version 1 (timing-model stage 1).
 *
 * One record stream, two transports: a file
 * (DAGGER_TRACE_FILE=path) or an inherited file descriptor /
 * pipe (DAGGER_TRACE_FD=n) carry identical bytes.  The existing
 * DAGGER_TRACE text trace is unchanged and orthogonal.
 * DAGGER_TRACE_META / DAGGER_TRACE_ELF strings are copied into
 * the header (truncated, NUL-terminated) so a trace identifies
 * the compiled variant that produced it.  All integers are
 * little-endian (the endian marker in the header lets a reader
 * reject a byte-swapped stream instead of misreading it).
 *
 * Layout: a 256-byte header, then fixed 136-byte records in
 * program order, then one END trailer record.  The trailer is
 * a record (not a header field) because streaming cannot seek
 * back to patch counts.  Event records (stream configuration,
 * late EA fills, descriptor-fault traps delivered during a
 * later instruction) take their own seq; the instruction count
 * is the number of non-event, non-END records.
 *
 * Record fields (byte offsets):
 *    0  u64 seq        dynamic id, +1 per record from 0
 *    8  u64 pc         instruction PC (event: causing PC)
 *   16  u64 next_pc    successor PC (events: 0)
 *   24  u64 insn       raw fetched bits (events/fetch fault: 0)
 *   32  u64 mem_ea     phase value (EA, or store data for
 *                      hand 15), descriptor EA once known,
 *                      stream base, or trap fault address
 *   40  i64 desc_seq   descriptor record seq this record binds
 *                      to (phase / late EA), own seq for a
 *                      descriptor record, else -1
 *   48  i64 aux        class-specific packing, see below
 *   56  i64 aux2       class-specific, see below
 *   64  i64 src_prod[4]  resolved producer seq per source, -1
 *                      for initial/zero/special-with-no-writer
 *   96  u32 src_meta[4]  kind | lane<<8 | hand<<16 | dist<<24
 *  112  u32 dst_meta[2]  kind | lane<<8 | hand<<16 | fiber<<24
 *  120  i32 dst_slot[2]  hand write number / result index /
 *                      descriptor position / CSR address
 *  128  u16 class      enum dgtr_class
 *  130  u8  len        instruction length in bytes (0: event)
 *  131  u8  lane       placement lane: cursor at end of the
 *                      instruction, post re-base (trap records:
 *                      the saved cursor, since trap entry
 *                      resets the cursor to 0)
 *  132  u8  fiber      placement fiber, same rule
 *  133  u8  flags      DGTR_F_*
 *  134  u8  nsrc       valid entries in src_prod/src_meta
 *  135  u8  ndst       valid entries in dst_meta/dst_slot
 *
 * Source kinds: HAND (local ring; lane/hand/dist as encoded),
 * REMOTE (other lane's hand 0; lane = producer lane), RESULT
 * (load-result window; hand 13-15, dist = combined distance
 * mod 32, producer = the descriptor record), CHAIN (fiber
 * register read; dist = fiber; an over-approximation: every
 * get_fiber capture is recorded, including the SEL chain read
 * on instructions whose operation ignores it), SPECIAL
 * (hand 0, dist 28=LR 29=SP 30=fiber 31=zero 32=TLS 33=lane
 * 34=pc 35=cursor), CSR.
 *
 * Destination kinds: FIBER, HAND, PHASE (hand 13/14/15 phase
 * write; slot = descriptor position), RESULT (slot = result
 * index), DESC_LOAD / DESC_STORE (slot = descriptor
 * position), SPECIAL, CSR.  Multi-write instructions (PAD)
 * record first and last destinations in dst[0]/dst[1] with the
 * count in aux; producer arrays are updated for every slot.
 *
 * aux packing by class:
 *   LDOP16/LDOPX: [1:0] size [3:2] contract mode [6:4] stream
 *     [8:7] kind [14:9] dep [15] reuse [24:16] offset+256;
 *     aux2 = anchor (STA frontier snapshot, -1 for kind 3).
 *     Chained frontier snapshots are derivable from the store
 *     descriptor records preceding the load.
 *   STOP16/STOPX: [1:0] size [5:2] alias class [11:6] link
 *     [12] reuse [21:13] offset+256; aux2 = chain predecessor
 *     STA position (pos-link), or -1 for a chain head.
 *   Experimental wide descriptor fields (experimental-
 *     encoding.md) ride the formerly-zero aux high bits, with
 *     the low packing above holding their truncation:
 *     LDOP aux [29:25] stream [37:30] dep [53:38] offset+32768;
 *     STOP aux [27:22] class [35:28] link [51:36] offset+32768.
 *     EVENT_STREAM config/template aux2 = stride32 |
 *     count16<<32 (aux2 was unused for those subtypes).
 *     Experimental records otherwise fit v1 exactly: len = 16
 *     (LDESC 16+8n, n <= 29), lane/fiber/hand/dist are the u8
 *     fields above at endpoint maxima 8/64/32/128, class is
 *     the semantic-equivalent current class, and insn holds
 *     the low 64 bits of the 128-bit instruction. No version
 *     bump: old readers ignore the aux high bits and aux2.
 *   PAD: aux = count, aux2 = hand.
 *   SYS16/SYS32/SYS64: aux = sysop.
 *   Phase write (any class with a PHASE destination):
 *     aux = hand | descriptor position << 8, aux2 = is_store.
 *   RDCSR/WRCSR (SYS64): aux = sysop, aux2 = CSR address.
 *   Attached trap (DGTR_F_TRAP on an instruction record):
 *     aux2 = cause, mem_ea = fault address (aux keeps its
 *     class packing, except RDCSR/WRCSR where aux2 is then
 *     the cause and the CSR address is in dst_slot/src meta).
 *   EVENT_STREAM: aux = subtype | id<<8 | form<<16 |
 *     intent<<24 | valid<<25 | (stride & 0xffff)<<26 |
 *     count<<42, subtype 0=PFCONF config 1=LDESC template
 *     2=PUSH 3=POP (for PUSH/POP, id field = n, aux2 = pfsp
 *     after the operation); mem_ea = base (config/template).
 *   EVENT_LATE_EA: aux = is_store | position<<1,
 *     mem_ea = EA, desc_seq = descriptor record.
 *   EVENT_TRAP: aux = cause, aux2 = saved cursor,
 *     pc = descriptor PC, mem_ea = fault address.
 *   END: seq = records before the trailer, aux = instruction
 *     count, aux2 = event count (aux + aux2 == seq).
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>

#define DGTR_MAGIC "DGTR"
#define DGTR_VERSION 1
#define DGTR_HEADER_SIZE 256
#define DGTR_RECORD_SIZE 136
#define DGTR_ENDIAN_MARKER 0x01020304u
#define DGTR_META_SIZE 104

struct dgtr_header {
  char magic[4];        /* "DGTR" */
  uint16_t version;     /* DGTR_VERSION */
  uint16_t header_size; /* DGTR_HEADER_SIZE */
  uint32_t record_size; /* DGTR_RECORD_SIZE */
  uint32_t nlanes;
  uint32_t endian;      /* DGTR_ENDIAN_MARKER */
  uint32_t reserved;
  char meta[DGTR_META_SIZE]; /* DAGGER_TRACE_META */
  char elf[DGTR_META_SIZE];  /* DAGGER_TRACE_ELF */
  uint8_t reserved2[24];
};

struct dgtr_record {
  uint64_t seq;
  uint64_t pc;
  uint64_t next_pc;
  uint64_t insn;
  uint64_t mem_ea;
  int64_t desc_seq;
  int64_t aux;
  int64_t aux2;
  int64_t src_prod[4];
  uint32_t src_meta[4];
  uint32_t dst_meta[2];
  int32_t dst_slot[2];
  uint16_t cls;
  uint8_t len;
  uint8_t lane;
  uint8_t fiber;
  uint8_t flags;
  uint8_t nsrc;
  uint8_t ndst;
};

_Static_assert(sizeof(struct dgtr_header) == DGTR_HEADER_SIZE,
               "dgtr_header size");
_Static_assert(sizeof(struct dgtr_record) == DGTR_RECORD_SIZE,
               "dgtr_record size");

enum dgtr_class {
  DGTR_END = 0,
  DGTR_EVENT_STREAM,
  DGTR_EVENT_LATE_EA,
  DGTR_EVENT_TRAP,
  DGTR_ILLEGAL,
  DGTR_SETF,
  DGTR_PAD,
  DGTR_LDOP16,
  DGTR_STOP16,
  DGTR_CHAIN,
  DGTR_BRS,
  DGTR_TAPS,
  DGTR_RDSPEC,
  DGTR_SYS16,
  DGTR_RR32,
  DGTR_RI32,
  DGTR_BR32,
  DGTR_CALL32,
  DGTR_LDOPX,
  DGTR_STOPX,
  DGTR_SYS32,
  DGTR_RR48,
  DGTR_RI48,
  DGTR_FP48,
  DGTR_RR3,
  DGTR_BRCMP,
  DGTR_JMP48,
  DGTR_LI48,
  DGTR_LI64,
  DGTR_PFCONF,
  DGTR_CALLX,
  DGTR_SYS64,
  DGTR_LDESC,
  DGTR_FETCH_FAULT,
  DGTR_CLASS_COUNT
};

enum dgtr_src_kind {
  DGTR_SRC_NONE = 0,
  DGTR_SRC_HAND,
  DGTR_SRC_REMOTE,
  DGTR_SRC_RESULT,
  DGTR_SRC_CHAIN,
  DGTR_SRC_SPECIAL,
  DGTR_SRC_CSR,
  DGTR_SRC_KIND_COUNT
};

enum dgtr_dst_kind {
  DGTR_DST_NONE = 0,
  DGTR_DST_FIBER,
  DGTR_DST_HAND,
  DGTR_DST_PHASE,
  DGTR_DST_RESULT,
  DGTR_DST_DESC_LOAD,
  DGTR_DST_DESC_STORE,
  DGTR_DST_SPECIAL,
  DGTR_DST_CSR,
  DGTR_DST_KIND_COUNT
};

/* Special-register ids shared by the Sail hooks. */
enum dgtr_special {
  DGTR_SPEC_LR = 0,
  DGTR_SPEC_SP,
  DGTR_SPEC_FIBER,
  DGTR_SPEC_ZERO,
  DGTR_SPEC_TLS,
  DGTR_SPEC_LANE,
  DGTR_SPEC_PC,
  DGTR_SPEC_CURSOR
};

#define DGTR_F_TAKEN      0x01
#define DGTR_F_TRAP       0x02
#define DGTR_F_HALT       0x04
#define DGTR_F_EVENT      0x08
#define DGTR_F_INCOMPLETE 0x10

static inline int dgtr_is_event_class(int cls)
{
  return cls == DGTR_EVENT_STREAM || cls == DGTR_EVENT_LATE_EA ||
         cls == DGTR_EVENT_TRAP;
}

static inline int dgtr_is_descriptor_class(int cls)
{
  return cls == DGTR_LDOP16 || cls == DGTR_LDOPX ||
         cls == DGTR_STOP16 || cls == DGTR_STOPX ||
         cls == DGTR_PAD;
}

static inline const char *dgtr_class_name(int cls)
{
  static const char *const names[DGTR_CLASS_COUNT] = {
    "END", "EVENT_STREAM", "EVENT_LATE_EA", "EVENT_TRAP",
    "ILLEGAL", "SETF", "PAD", "LDOP16", "STOP16", "CHAIN",
    "BRS", "TAPS", "RDSPEC", "SYS16", "RR32", "RI32", "BR32",
    "CALL32", "LDOPX", "STOPX", "SYS32", "RR48", "RI48",
    "FP48", "RR3", "BRCMP", "JMP48", "LI48", "LI64", "PFCONF",
    "CALLX", "SYS64", "LDESC", "FETCH_FAULT"
  };
  if (cls < 0 || cls >= DGTR_CLASS_COUNT) return "?CLASS";
  return names[cls];
}

static inline const char *dgtr_src_kind_name(int kind)
{
  static const char *const names[DGTR_SRC_KIND_COUNT] = {
    "none", "hand", "remote", "result", "chain", "special",
    "csr"
  };
  if (kind < 0 || kind >= DGTR_SRC_KIND_COUNT) return "?src";
  return names[kind];
}

static inline const char *dgtr_dst_kind_name(int kind)
{
  static const char *const names[DGTR_DST_KIND_COUNT] = {
    "none", "fiber", "hand", "phase", "result", "desc_load",
    "desc_store", "special", "csr"
  };
  if (kind < 0 || kind >= DGTR_DST_KIND_COUNT) return "?dst";
  return names[kind];
}

#ifdef UNIT
/* Sail foreign hooks (trace.c).  All integer arguments are
 * bits(64) in Sail, hence uint64_t here; signed values travel
 * as two's-complement bit patterns.  Declared only when the
 * Sail runtime header has been included (UNIT defined), so
 * the standalone dump tool can include this header alone. */
bool dagger_trace_init(uint64_t nlanes);
unit dagger_trace_begin(uint64_t pc, uint64_t len,
                        uint64_t insn, uint64_t cls);
unit dagger_trace_end(uint64_t next_pc, uint64_t cursor,
                      bool halted);
unit dagger_trace_read_ring(uint64_t lane, uint64_t hand,
                            uint64_t dist, uint64_t slot);
unit dagger_trace_write_ring(uint64_t lane, uint64_t hand,
                             uint64_t slot, uint64_t w,
                             uint64_t fiber);
unit dagger_trace_read_result(uint64_t combined,
                              uint64_t index, uint64_t lane,
                              uint64_t fiber);
unit dagger_trace_read_fiber(uint64_t lane, uint64_t fiber);
unit dagger_trace_write_fiber(uint64_t lane, uint64_t fiber);
unit dagger_trace_mark_remote(unit u);
unit dagger_trace_suppress_fiber(unit u);
unit dagger_trace_read_special(uint64_t id, uint64_t lane,
                               uint64_t fiber);
unit dagger_trace_write_special(uint64_t id, uint64_t lane,
                                uint64_t fiber);
unit dagger_trace_note_aux(uint64_t aux);
unit dagger_trace_note_pad(uint64_t hand, uint64_t count);
unit dagger_trace_note_csr(uint64_t addr, bool is_write,
                           uint64_t lane, uint64_t fiber);
unit dagger_trace_desc_load(uint64_t pos, uint64_t result_index,
                            uint64_t aux, uint64_t anchor,
                            uint64_t lane, uint64_t fiber);
unit dagger_trace_desc_store(uint64_t pos, uint64_t aux,
                             uint64_t pred, uint64_t lane,
                             uint64_t fiber);
unit dagger_trace_desc_pad_entry(uint64_t is_store,
                                 uint64_t pos,
                                 uint64_t result_index,
                                 uint64_t lane, uint64_t fiber);
unit dagger_trace_phase(uint64_t hand, uint64_t pos,
                        uint64_t value, uint64_t lane,
                        uint64_t fiber);
unit dagger_trace_fill_ea(uint64_t is_store, uint64_t pos,
                          uint64_t addr, uint64_t lane,
                          uint64_t fiber);
unit dagger_trace_stream_cfg(uint64_t id, uint64_t base,
                             uint64_t stride, uint64_t form,
                             uint64_t count, bool intent,
                             uint64_t lane, uint64_t fiber);
unit dagger_trace_stream_template(uint64_t id, bool valid,
                                  uint64_t base,
                                  uint64_t stride,
                                  uint64_t form,
                                  uint64_t count, bool intent,
                                  uint64_t lane,
                                  uint64_t fiber);
unit dagger_trace_stream_window(uint64_t subtype, uint64_t n,
                                uint64_t pfsp, uint64_t lane,
                                uint64_t fiber);
unit dagger_trace_trap(uint64_t cause, uint64_t fault_addr,
                       uint64_t epc, uint64_t saved_cursor);
unit dagger_trace_set_progress(bool in_progress);

/* Called from dagger_exit (platform.c), not from Sail. */
void dagger_trace_finish(int exit_code);
#endif /* UNIT */
