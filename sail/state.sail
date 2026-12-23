/* DAGGER architectural state (encoding doc S9.2) and operand access.
   Functional model: execution is program-order, so allocation
   counters, anchors and frontiers advance exactly as dispatch
   would; readiness/scoreboard state is microarchitectural and is
   not modelled (values are simply present when read in program
   order). */

/* Binary trace emitter hooks (timing-model stage 1; sail/trace.c,
   format in sail/trace.h). trace_enabled is latched from the
   environment in main() before the first step; when false every
   hook site below and in the later files is guarded by it and
   behaviour is unchanged. All integer arguments are bits(64). */
val trace_init = impure { c: "dagger_trace_init", _: "dagger_trace_init" }
  : bits(64) -> bool
val trace_begin = impure { c: "dagger_trace_begin", _: "dagger_trace_begin" }
  : (bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_end = impure { c: "dagger_trace_end", _: "dagger_trace_end" }
  : (bits(64), bits(64), bool) -> unit
val trace_read_ring
  = impure { c: "dagger_trace_read_ring", _: "dagger_trace_read_ring" }
  : (bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_write_ring
  = impure { c: "dagger_trace_write_ring", _: "dagger_trace_write_ring" }
  : (bits(64), bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_read_result
  = impure { c: "dagger_trace_read_result", _: "dagger_trace_read_result" }
  : (bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_read_fiber
  = impure { c: "dagger_trace_read_fiber", _: "dagger_trace_read_fiber" }
  : (bits(64), bits(64)) -> unit
val trace_write_fiber
  = impure { c: "dagger_trace_write_fiber", _: "dagger_trace_write_fiber" }
  : (bits(64), bits(64)) -> unit
val trace_mark_remote
  = impure { c: "dagger_trace_mark_remote", _: "dagger_trace_mark_remote" }
  : unit -> unit
val trace_suppress_fiber
  = impure { c: "dagger_trace_suppress_fiber",
             _: "dagger_trace_suppress_fiber" }
  : unit -> unit
val trace_read_special
  = impure { c: "dagger_trace_read_special",
             _: "dagger_trace_read_special" }
  : (bits(64), bits(64), bits(64)) -> unit
val trace_write_special
  = impure { c: "dagger_trace_write_special",
             _: "dagger_trace_write_special" }
  : (bits(64), bits(64), bits(64)) -> unit
val trace_note_aux
  = impure { c: "dagger_trace_note_aux", _: "dagger_trace_note_aux" }
  : bits(64) -> unit
val trace_note_pad
  = impure { c: "dagger_trace_note_pad", _: "dagger_trace_note_pad" }
  : (bits(64), bits(64)) -> unit
val trace_note_csr
  = impure { c: "dagger_trace_note_csr", _: "dagger_trace_note_csr" }
  : (bits(64), bool, bits(64), bits(64)) -> unit
val trace_desc_load
  = impure { c: "dagger_trace_desc_load", _: "dagger_trace_desc_load" }
  : (bits(64), bits(64), bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_desc_store
  = impure { c: "dagger_trace_desc_store", _: "dagger_trace_desc_store" }
  : (bits(64), bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_desc_pad_entry
  = impure { c: "dagger_trace_desc_pad_entry",
             _: "dagger_trace_desc_pad_entry" }
  : (bits(64), bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_phase
  = impure { c: "dagger_trace_phase", _: "dagger_trace_phase" }
  : (bits(64), bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_fill_ea
  = impure { c: "dagger_trace_fill_ea", _: "dagger_trace_fill_ea" }
  : (bits(64), bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_stream_cfg
  = impure { c: "dagger_trace_stream_cfg", _: "dagger_trace_stream_cfg" }
  : (bits(64), bits(64), bits(64), bits(64), bits(64), bool,
     bits(64), bits(64)) -> unit
val trace_stream_template
  = impure { c: "dagger_trace_stream_template",
             _: "dagger_trace_stream_template" }
  : (bits(64), bool, bits(64), bits(64), bits(64), bits(64), bool,
     bits(64), bits(64)) -> unit
val trace_stream_window
  = impure { c: "dagger_trace_stream_window",
             _: "dagger_trace_stream_window" }
  : (bits(64), bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_trap
  = impure { c: "dagger_trace_trap", _: "dagger_trace_trap" }
  : (bits(64), bits(64), bits(64), bits(64)) -> unit
val trace_set_progress
  = impure { c: "dagger_trace_set_progress",
             _: "dagger_trace_set_progress" }
  : bool -> unit

register trace_enabled : bool

register PC     : xlenbits
register nextPC : xlenbits
register cursor : bits(8)          /* fiber-select: [7:5] lane, [4:0] fiber */
register cur_pc : xlenbits         /* PC of the executing instruction */
register cur_len : int             /* its length in bytes */

/* Thread specials (views in every lane's hand 0, S9.2 pin). */
register LR  : xlenbits
register SP  : xlenbits
register TLS : xlenbits

/* Hands 0-12 per lane: shadowed ring slots + write counters W[h].
   The counters are the state; RP = W mod depth is derived (S9.2).
   Flat vectors sized for the encoding maximum of 8 lanes:
   hand_slots index = ((lane * 13) + hand) * 32 + slot,
   hand_W     index = (lane * 13) + hand.
   Hand 0 rotating depth is 28 (specials are separate registers);
   hands 1-12 depth 32. Slots above hand 0's depth are unused. */
register hand_slots : vector(3328, xlenbits)
register hand_W     : vector(104, int)

/* Fiber registers (chain values) and head state, 32 per lane.
   Index = lane * 32 + fiber. */
register fiber_regs    : vector(256, xlenbits)
register fiber_head_pc : vector(256, xlenbits)

/* Remote operands bind at dispatch (ambiguity ruling 1): distance
   counts back from the producer lane's hand-0 counter as of the
   consuming instruction's program point. In this program-order
   model that is the current counter at execute; there is no
   per-fiber anchor snapshot state. */

/* Load-result window: 96 slots indexed by descriptor order (S1.1).
   result_W counts result-allocating descriptors (kind != 3);
   the most recent allocation is at combined distance 0. */
register result_slots : vector(96, xlenbits)
register result_fault : vector(96, bool)
register result_ready : vector(96, bool)
register result_W     : int

/* Global memory hands 13/14/15 allocation counters. STA/STD
   positions are modulo 64 with epoch (S9.2); the counters here
   are monotonic and positions/epochs are derived. */
register lda_W : int   /* non-reuse load descriptors (phase ordinals, incl. kind = 3) */
register sta_W : int   /* store positions (descriptors + PAD 14 null pairs) */
register std_W : int   /* STD positions; paired with STA, so std_W == sta_W */

/* Unified descriptor order for retire/fault delivery: desc_queue
   holds load-descriptor indices (>= 0) and encoded STA positions
   (-1 - pos < 0) in allocation order, ring depth 160 = 96 load
   entries + 64 store entries (S9.2 window depths). */
register desc_queue    : vector(160, int)
register desc_W        : int
register desc_retire_W : int
register load_desc_W   : int  /* load descriptors + PAD 13 null entries */
register store_commit_W : int /* next STA position to commit */
register last_load_desc  : int /* reuse predecessor, -1 = none */
register last_store_desc : int

/* LSQ entries: load entries bounded by the 96-deep result window,
   store entries by the 64-deep STA. Indexed by allocation order
   modulo depth. */
register lsq_loads  : vector(96, lsq_entry)
register lsq_stores : vector(64, lsq_entry)

/* Per-class frontier table: 16 x (position + valid) (S7.5). */
register frontier_pos   : vector(16, int)
register frontier_valid : vector(16, bool)

/* Stream-descriptor window, ids 1-7 at indices 0-6 (S7.10).
   Hint state; the stack backing store is thread memory at pfsp. */
register stream_window : vector(7, stream_desc)

/* CSRs (S7.9). */
register frm     : bits(3)
register fflags  : bits(5)
register csr_cycle   : xlenbits
register csr_time    : xlenbits
register csr_instret : xlenbits
register pfsp    : xlenbits
register pflimit : xlenbits
register tcause  : xlenbits
register tfaddr  : xlenbits
register tepc    : xlenbits
register tvec    : xlenbits
register tcursor : xlenbits

register halted    : bool
register exit_code : int

/* Checked-simulator verification (D11, ruling 73), simulation
   only. check_contract_enabled is latched from the environment in
   main() before the first step; when false the history and check
   queue are never written or read and behaviour is unchanged.
   Capacities are checked-mode limitations, flagged loudly on
   overflow (memory.sail): 1048576 STA positions of history
   (raised from 65536 after a long checked run exceeded it,
   2026-12-22; a ring/epoch history is the recorded follow-up), 1024
   simultaneously pending checks. The producer vectors are scratch
   for one check evaluation (per load byte, STA position or -1 for
   memory). */
register check_contract_enabled : bool
register store_hist   : vector(1048576, store_hist_entry)
register check_queue  : vector(1024, contract_check_entry)
register check_W      : int   /* checks ever created */
register check_pending : int  /* checks awaiting older phases */
register check_true_prod     : vector(8, int)
register check_contract_prod : vector(8, int)

function hand_depth(hand : int) -> int =
  if hand == 0 then 28 else 32

function hand_w_index(lane : int, hand : int) -> int = lane * 13 + hand

function hand_slot_index(lane : int, hand : int, slot : int) -> int =
  ((lane * 13) + hand) * 32 + slot

function fiber_index(lane : int, fiber : int) -> int = lane * 32 + fiber

function cursor_lane() -> int = unsigned(cursor[7 .. 5])
function cursor_fiber() -> int = unsigned(cursor[4 .. 0])

/* Read the rotating slot at the given distance. Distance 0 is the
   most recent write: write number W - distance, held in slot
   (W - distance) mod depth (S9.2). Reading beyond the written
   depth is a contract breach (S10), flagged by the checked model. */
function read_ring(lane : int, hand : int, dist : int) -> xlenbits = {
  let wi = hand_w_index(lane, hand);
  assert (0 <= wi & wi < 104);
  let w = hand_W[wi];
  if dist >= w then contract_breach("hand read beyond written depth")
  else {
    let slot = fmod_int(w - dist, hand_depth(hand));
    if trace_enabled
    then trace_read_ring(to_bits64(lane), to_bits64(hand),
                         to_bits64(dist), to_bits64(slot))
    else ();
    let i = hand_slot_index(lane, hand, slot);
    assert (0 <= i & i < 3328);
    hand_slots[i]
  }
}

/* Destination write to a rotating hand: advance the counter, then
   store (outline: RP advances, then stores). */
function write_ring(lane : int, hand : int, value : xlenbits) -> unit = {
  let idx = hand_w_index(lane, hand);
  assert (0 <= idx & idx < 104);
  let w = hand_W[idx] + 1;
  hand_W[idx] = w;
  let slot = fmod_int(w, hand_depth(hand));
  if trace_enabled
  then trace_write_ring(to_bits64(lane), to_bits64(hand),
                        to_bits64(slot), to_bits64(w),
                        to_bits64(cursor_fiber()))
  else ();
  let i = hand_slot_index(lane, hand, slot);
  assert (0 <= i & i < 3328);
  hand_slots[i] = value
}

function get_fiber(lane : int, fiber : int) -> xlenbits = {
  /* Chain read: recorded as a fiber source (documented
     over-approximation; the SEL chain read is captured even
     when the operation ignores it). */
  if trace_enabled
  then trace_read_fiber(to_bits64(lane), to_bits64(fiber))
  else ();
  let i = fiber_index(lane, fiber);
  assert (0 <= i & i < 256);
  fiber_regs[i]
}

function set_fiber(lane : int, fiber : int, value : xlenbits) -> unit = {
  if trace_enabled
  then trace_write_fiber(to_bits64(lane), to_bits64(fiber))
  else ();
  let i = fiber_index(lane, fiber);
  assert (0 <= i & i < 256);
  fiber_regs[i] = value
}

/* PAD on hands 0-12: mint n null rotating slots (S7.6), reading
   as zero (ambiguity ruling 2). */
function pad_ring(lane : int, hand : int, n : int) -> unit = {
  var i : int = 0;
  while i < n {
    write_ring(lane, hand, 0x0000000000000000);
    i = i + 1
  }
}

/* Result reads do not resolve loads: resolution happens in the
   memory progress cascade after descriptor allocation / phase
   arrival (memory.sail). Reading a slot whose load has not
   resolved yet means its phase or contract inputs are not
   program-order before the consumer, which the sequential model
   flags instead of stalling (model limitation, ambiguity
   ruling 16: architecturally the consumer stalls). */
function read_result(combined_dist : int, lane : int,
                     fiber : int) -> xlenbits = {
  if combined_dist >= result_W
  then contract_breach("load-result read beyond allocated window")
  else {
    let index = result_W - 1 - combined_dist;
    if trace_enabled
    then trace_read_result(to_bits64(combined_dist),
                           to_bits64(index), to_bits64(lane),
                           to_bits64(fiber))
    else ();
    let i = fmod_int(index, 96);
    assert (0 <= i & i < 96);
    if result_fault[i]
    then contract_breach("load-result read from a faulting load")
    else if not_bool(result_ready[i])
    then contract_breach("load-result read before resolution (phase/contract inputs not program-order before consumer)")
    else result_slots[i]
  }
}

/* Full source operand read (S1.1). lane/fiber are the placement
   (executing) lane and fiber, for local hands and the fib special.
   Decode has already rejected remote specials, the locality
   top-bit violation, and lanes beyond the model parameter. */
function read_src(lane : int, fiber : int, src : srcbits) -> xlenbits = {
  let locality = src[9];
  let field = unsigned(src[8 .. 5]);
  let dist = unsigned(src[4 .. 0]);
  if locality == 0b1 then {
    /* Remote: that lane's hand 0 rotating window only. */
    if trace_enabled then trace_mark_remote() else ();
    read_ring(fmod_int(field, 8), 0, dist)
  } else if field == 0 & dist >= 28 then {
    /* Special ids (trace.h): LR 0, SP 1, fiber 2, zero 3. */
    if trace_enabled
    then trace_read_special(to_bits64(dist - 28),
                            to_bits64(lane), to_bits64(fiber))
    else ();
    match dist {
      28 => LR,
      29 => SP,
      30 => {
        if trace_enabled then trace_suppress_fiber() else ();
        get_fiber(lane, fiber)
      },
      _  => 0x0000000000000000   /* const 0 */
    }
  } else if field >= 13 then {
    read_result((field - 13) * 32 + dist, lane, fiber)
  } else {
    read_ring(lane, field, dist)
  }
}

/* Short source operand read (S1.2, RR32 src2): local only,
   distance <= 7, cannot reach the specials. */
function read_src_short(lane : int, fiber : int,
                        src : bits(7)) -> xlenbits = {
  let hand = unsigned(src[6 .. 3]);
  let dist = unsigned(src[2 .. 0]);
  if hand >= 13
  then read_result((hand - 13) * 32 + dist, lane, fiber)
  else read_ring(lane, hand, dist)
}

/* Destination write (S1.3) lives in memory.sail: DUAL/HAND writes
   to hands 13-15 are memory phase writes and need the LSQ machinery
   defined after the platform memory interface. */

function default_lsq_entry() -> lsq_entry =
  struct {
    valid = false, is_store = false,
    size = 0b00, kind = 0b00, mode = 0b00, stream = 0b000,
    class_id = 0b0000, has_class = false, link = 0, dep = 0b000000,
    anchor = 0, frontier_k = 0, frontier_0 = 0, has_snapshot = false,
    reuse = false,
    addr_arrived = false, addr = 0x0000000000000000,
    data_arrived = false, data = 0x0000000000000000,
    result_index = -1, fault = false, desc_pc = 0x0000000000000000,
    pos = -1, seq = -1, is_null = false, is_prefetch = false,
    offset = 0, reuse_pred = -1, resolved = false, retired = false,
    fault_addr = 0x0000000000000000, desc_cursor = 0x00
  }

function default_store_hist_entry() -> store_hist_entry =
  struct {
    valid = false, is_null = false, fault = false,
    addr_arrived = false, data_arrived = false,
    size = 0b00, class_id = 0b0000, link = 0,
    addr = 0x0000000000000000, data = 0x0000000000000000
  }

function default_contract_check_entry() -> contract_check_entry =
  struct {
    pending = false, desc_pc = 0x0000000000000000,
    mode = 0b00, size = 0b00, addr = 0x0000000000000000,
    anchor = -1, dep = 0b000000, frontier_k = -1, frontier_0 = -1,
    contract_raw = 0x0000000000000000, mem_raw = 0x0000000000000000
  }

function default_stream_desc() -> stream_desc =
  struct {
    valid = false, form = 0b00, base = 0x0000000000000000,
    stride = 0x0000, count = 0x000, intent = false,
    gran = 0b00, gran_valid = false, watermark = 0
  }

/* Reset state (S7.9, ambiguity ruling 6): SP/LR/TLS = 0, counters
   and fiber registers zero, frm = RNE, fflags = 0,
   pfsp/pflimit = 0 (descriptor stack unconfigured), trap CSRs 0
   (no handler), cursor 0. */
function reset_state(entry : xlenbits) -> unit = {
  trace_enabled = false;
  PC = entry;
  nextPC = entry;
  cursor = 0x00;
  cur_pc = entry;
  cur_len = 2;
  LR = 0x0000000000000000;
  SP = 0x0000000000000000;
  TLS = 0x0000000000000000;
  foreach (i from 0 to 3327) { hand_slots[i] = 0x0000000000000000 };
  foreach (i from 0 to 103) { hand_W[i] = 0 };
  foreach (i from 0 to 255) {
    fiber_regs[i] = 0x0000000000000000;
    fiber_head_pc[i] = 0x0000000000000000
  };
  foreach (i from 0 to 95) {
    result_slots[i] = 0x0000000000000000;
    result_fault[i] = false;
    result_ready[i] = false;
    lsq_loads[i] = default_lsq_entry()
  };
  result_W = 0;
  lda_W = 0;
  sta_W = 0;
  std_W = 0;
  foreach (i from 0 to 159) { desc_queue[i] = 0 };
  desc_W = 0;
  desc_retire_W = 0;
  load_desc_W = 0;
  store_commit_W = 0;
  last_load_desc = -1;
  last_store_desc = -1;
  foreach (i from 0 to 63) { lsq_stores[i] = default_lsq_entry() };
  foreach (i from 0 to 15) { frontier_pos[i] = 0; frontier_valid[i] = false };
  foreach (i from 0 to 6) { stream_window[i] = default_stream_desc() };
  frm = 0b000;
  fflags = 0b00000;
  csr_cycle = 0x0000000000000000;
  csr_time = 0x0000000000000000;
  csr_instret = 0x0000000000000000;
  pfsp = 0x0000000000000000;
  pflimit = 0x0000000000000000;
  tcause = 0x0000000000000000;
  tfaddr = 0x0000000000000000;
  tepc = 0x0000000000000000;
  tvec = 0x0000000000000000;
  tcursor = 0x0000000000000000;
  halted = false;
  exit_code = 0;
  check_contract_enabled = false;
  foreach (i from 0 to 65535) {
    store_hist[i] = default_store_hist_entry()
  };
  foreach (i from 0 to 1023) {
    check_queue[i] = default_contract_check_entry()
  };
  check_W = 0;
  check_pending = 0;
  foreach (i from 0 to 7) {
    check_true_prod[i] = -1;
    check_contract_prod[i] = -1
  }
}

/* Precise trap entry (S7.11): write trap CSRs, save cursor,
   PC := tvec, cursor := 0. The caller supplies tepc per the cause
   table. With no handler installed (tvec = 0) the platform layer
   reports and halts instead -- see platform.sail; this function
   is only the architectural state transition. */
function trap_entry_saved(cause : int, fault_addr : xlenbits,
                          epc : xlenbits, saved_cursor : bits(8)) -> unit = {
  tcause = to_bits64(cause);
  tfaddr = fault_addr;
  tepc = epc;
  tcursor = zero_extend(saved_cursor);
  cursor = 0x00;
  nextPC = tvec
}

function trap_entry(cause : int, fault_addr : xlenbits, epc : xlenbits) -> unit =
  trap_entry_saved(cause, fault_addr, epc, cursor)
