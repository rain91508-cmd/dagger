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

/* Experimental 128-bit encoding mode (docs/design/
   experimental-encoding.md): exp_mode latched from the
   environment in main(); limit registers hold the current-ISA
   values when exp_mode is false (reset_state) and the
   endpoint / DAGGER_EXP_LIMITS values when true. State arrays
   below are sized for the experimental endpoint maxima;
   limits at or below the current values reproduce the current
   ISA's capacities exactly. */
register exp_mode    : bool
register lim_lanes   : int
register lim_hands   : int   /* hand ids per lane, incl. 13-15 */
register lim_fibers  : int   /* fibers per lane */
register lim_reach   : int   /* rotating-ring depth (exp) */
register lim_remote  : int   /* 0 local, 1 hand-0, 2 any hand */
register lim_dest    : int   /* 0 current dst rules, 1 free */
register lim_alias   : int   /* alias classes */
register lim_stream  : int   /* stream window ids 1..lim_stream */
register lim_result  : int   /* load-result window depth */
register lim_loadwin : int
register lim_storewin : int
register lim_descwin : int
register lim_mailbox : int   /* ABI slots; compiler-side knob */
register lim_dep     : int
register lim_link    : int
register lim_offset  : int   /* descriptor reuse offset bound */
register lim_remotewrite : int /* 0 endpoint, 1 swept later */
register lim_remotehands : int /* remote-readable hand count */

register PC     : xlenbits
register nextPC : xlenbits
register cursor : int              /* internal: lane * 128 + fiber */
register cur_pc : xlenbits         /* PC of the executing instruction */
register cur_len : int             /* its length in bytes */

/* Thread specials (views in every lane's hand 0, S9.2 pin). */
register LR  : xlenbits
register SP  : xlenbits
register TLS : xlenbits

/* Rotating hands per lane: shadowed ring slots + write
   counters W[h]. The counters are the state; RP = W mod depth
   is derived (S9.2). Flat vectors sized for the experimental
   endpoint (8 lanes x 32 hand ids x depth 128; hands 13-15
   are the global phase hands and their ring slots are unused):
   hand_slots index = ((lane * 32) + hand) * 128 + slot,
   hand_W     index = (lane * 32) + hand.
   Current mode depths: hand 0 rotating region 28 (specials
   are separate registers), hands 1-12 depth 32. Experimental
   mode: every rotating hand has depth lim_reach. */
register hand_slots : vector(32768, xlenbits)
register hand_W     : vector(256, int)

/* Fiber registers (chain values) and head state, endpoint 64
   per lane (current ISA uses 32). Index = lane * 64 + fiber. */
register fiber_regs    : vector(512, xlenbits)
register fiber_head_pc : vector(512, xlenbits)

/* Remote operands bind at dispatch (ambiguity ruling 1): distance
   counts back from the producer lane's hand-0 counter as of the
   consuming instruction's program point. In this program-order
   model that is the current counter at execute; there is no
   per-fiber anchor snapshot state. */

/* Load-result window: endpoint 256 slots indexed by
   descriptor order (current ISA 96, S1.1). result_W counts
   result-allocating descriptors (kind != 3); the most recent
   allocation is at combined distance 0. */
register result_slots : vector(256, xlenbits)
register result_fault : vector(256, bool)
register result_ready : vector(256, bool)
register result_W     : int

/* Global memory hands 13/14/15 allocation counters. STA/STD
   positions are modulo 64 with epoch (S9.2); the counters here
   are monotonic and positions/epochs are derived. */
register lda_W : int   /* non-reuse load descriptors (phase ordinals, incl. kind = 3) */
register sta_W : int   /* store positions (descriptors + PAD 14 null pairs) */
register std_W : int   /* STD positions; paired with STA, so std_W == sta_W */

/* Unified descriptor order for retire/fault delivery: desc_queue
   holds load-descriptor indices (>= 0) and encoded STA positions
   (-1 - pos < 0) in allocation order, ring depth 384 = endpoint
   256 load entries + 128 store entries (current 160 = 96 + 64,
   S9.2 window depths; lim_descwin enforces the live bound). */
register desc_queue    : vector(384, int)
register live_loads    : int   /* allocated, not yet retired */
register live_stores   : int
register desc_W        : int
register desc_retire_W : int
register load_desc_W   : int  /* load descriptors + PAD 13 null entries */
register store_commit_W : int /* next STA position to commit */
register last_load_desc  : int /* reuse predecessor, -1 = none */
register last_store_desc : int

/* LSQ entries: load entries bounded by the result window,
   store entries by the STA (endpoint 256/128, current 96/64).
   Indexed by allocation order modulo endpoint depth. */
register lsq_loads  : vector(256, lsq_entry)
register lsq_stores : vector(128, lsq_entry)

/* Per-class frontier table: endpoint 64 classes (current 16). */
register frontier_pos   : vector(64, int)
register frontier_valid : vector(64, bool)

/* Stream-descriptor window, endpoint ids 1-31 at indices 0-30
   (current ids 1-7, S7.10; lim_stream is the live window).
   Hint state; the stack backing store is thread memory at pfsp. */
register stream_window : vector(31, stream_desc)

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
  if exp_mode then lim_reach
  else if hand == 0 then 28 else 32

function hand_w_index(lane : int, hand : int) -> int = lane * 32 + hand

function hand_slot_index(lane : int, hand : int, slot : int) -> int =
  ((lane * 32) + hand) * 128 + slot

function fiber_index(lane : int, fiber : int) -> int = lane * 64 + fiber

function cursor_lane() -> int = fdiv_int(cursor, 128)
function cursor_fiber() -> int = fmod_int(cursor, 128)

/* Architectural cursor packing: current ISA lane[7:5]|fiber[4:0];
   experimental lane * 256 + fiber (RDCURSOR, tcursor, trace). */
function pack_cursor(lane : int, fiber : int) -> int =
  if exp_mode then lane * 256 + fiber else lane * 32 + fiber

function cursor_packed() -> int =
  pack_cursor(cursor_lane(), cursor_fiber())

/* Read the rotating slot at the given distance. Distance 0 is the
   most recent write: write number W - distance, held in slot
   (W - distance) mod depth (S9.2). Reading beyond the written
   depth is a contract breach (S10), flagged by the checked model. */
function read_ring(lane : int, hand : int, dist : int) -> xlenbits = {
  let wi = hand_w_index(lane, hand);
  assert (0 <= wi & wi < 256);
  let w = hand_W[wi];
  if dist >= w then contract_breach("hand read beyond written depth")
  else {
    let slot = fmod_int(w - dist, hand_depth(hand));
    if trace_enabled
    then trace_read_ring(to_bits64(lane), to_bits64(hand),
                         to_bits64(dist), to_bits64(slot))
    else ();
    let i = hand_slot_index(lane, hand, slot);
    assert (0 <= i & i < 32768);
    hand_slots[i]
  }
}

/* Destination write to a rotating hand: advance the counter, then
   store (outline: RP advances, then stores). */
function write_ring(lane : int, hand : int, value : xlenbits) -> unit = {
  let idx = hand_w_index(lane, hand);
  assert (0 <= idx & idx < 256);
  let w = hand_W[idx] + 1;
  hand_W[idx] = w;
  let slot = fmod_int(w, hand_depth(hand));
  if trace_enabled
  then trace_write_ring(to_bits64(lane), to_bits64(hand),
                        to_bits64(slot), to_bits64(w),
                        to_bits64(cursor_fiber()))
  else ();
  let i = hand_slot_index(lane, hand, slot);
  assert (0 <= i & i < 32768);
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
  assert (0 <= i & i < 512);
  fiber_regs[i]
}

function set_fiber(lane : int, fiber : int, value : xlenbits) -> unit = {
  if trace_enabled
  then trace_write_fiber(to_bits64(lane), to_bits64(fiber))
  else ();
  let i = fiber_index(lane, fiber);
  assert (0 <= i & i < 512);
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
    let i = fmod_int(index, 256);
    assert (0 <= i & i < 256);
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
    size = 0b00, kind = 0b00, mode = 0b00, stream = 0b00000,
    class_id = 0b000000, has_class = false, link = 0, dep = 0b00000000,
    anchor = 0, frontier_k = 0, frontier_0 = 0, has_snapshot = false,
    reuse = false,
    addr_arrived = false, addr = 0x0000000000000000,
    data_arrived = false, data = 0x0000000000000000,
    result_index = -1, fault = false, desc_pc = 0x0000000000000000,
    pos = -1, seq = -1, is_null = false, is_prefetch = false,
    offset = 0, reuse_pred = -1, resolved = false, retired = false,
    fault_addr = 0x0000000000000000, desc_cursor = 0
  }

function default_store_hist_entry() -> store_hist_entry =
  struct {
    valid = false, is_null = false, fault = false,
    addr_arrived = false, data_arrived = false,
    size = 0b00, class_id = 0b000000, link = 0,
    addr = 0x0000000000000000, data = 0x0000000000000000
  }

function default_contract_check_entry() -> contract_check_entry =
  struct {
    pending = false, desc_pc = 0x0000000000000000,
    mode = 0b00, size = 0b00, addr = 0x0000000000000000,
    anchor = -1, dep = 0b00000000, frontier_k = -1, frontier_0 = -1,
    contract_raw = 0x0000000000000000, mem_raw = 0x0000000000000000
  }

function default_stream_desc() -> stream_desc =
  struct {
    valid = false, form = 0b00, base = 0x0000000000000000,
    stride = 0, count = 0, intent = false,
    gran = 0b00, gran_valid = false, watermark = 0
  }

/* Reset state (S7.9, ambiguity ruling 6): SP/LR/TLS = 0, counters
   and fiber registers zero, frm = RNE, fflags = 0,
   pfsp/pflimit = 0 (descriptor stack unconfigured), trap CSRs 0
   (no handler), cursor 0. */
function reset_state(entry : xlenbits) -> unit = {
  trace_enabled = false;
  exp_mode = false;
  lim_lanes = nlanes; lim_hands = 16; lim_fibers = 32;
  lim_reach = 32; lim_remote = 1; lim_dest = 0;
  lim_alias = 16; lim_stream = 7; lim_result = 96;
  lim_loadwin = 96; lim_storewin = 64; lim_descwin = 160;
  lim_mailbox = 8; lim_dep = 63; lim_link = 63; lim_offset = 256;
  lim_remotewrite = 0; lim_remotehands = 1;
  PC = entry;
  nextPC = entry;
  cursor = 0;
  cur_pc = entry;
  cur_len = 2;
  LR = 0x0000000000000000;
  SP = 0x0000000000000000;
  TLS = 0x0000000000000000;
  foreach (i from 0 to 32767) { hand_slots[i] = 0x0000000000000000 };
  foreach (i from 0 to 255) { hand_W[i] = 0 };
  foreach (i from 0 to 511) {
    fiber_regs[i] = 0x0000000000000000;
    fiber_head_pc[i] = 0x0000000000000000
  };
  foreach (i from 0 to 255) {
    result_slots[i] = 0x0000000000000000;
    result_fault[i] = false;
    result_ready[i] = false;
    lsq_loads[i] = default_lsq_entry()
  };
  result_W = 0;
  lda_W = 0;
  sta_W = 0;
  std_W = 0;
  foreach (i from 0 to 383) { desc_queue[i] = 0 };
  live_loads = 0;
  live_stores = 0;
  desc_W = 0;
  desc_retire_W = 0;
  load_desc_W = 0;
  store_commit_W = 0;
  last_load_desc = -1;
  last_store_desc = -1;
  foreach (i from 0 to 127) { lsq_stores[i] = default_lsq_entry() };
  foreach (i from 0 to 63) { frontier_pos[i] = 0; frontier_valid[i] = false };
  foreach (i from 0 to 30) { stream_window[i] = default_stream_desc() };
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
                          epc : xlenbits, saved_cursor : int) -> unit = {
  tcause = to_bits64(cause);
  tfaddr = fault_addr;
  tepc = epc;
  tcursor = to_bits64(pack_cursor(fdiv_int(saved_cursor, 128),
                                  fmod_int(saved_cursor, 128)));
  cursor = 0;
  nextPC = tvec
}

/* TRET cursor restore from the architectural tcursor packing. */
function tret_cursor() -> unit = {
  let v = unsigned(tcursor);
  if exp_mode
  then cursor = fmod_int(fdiv_int(v, 256), 16) * 128
                + fmod_int(v, 128)
  else cursor = fmod_int(fdiv_int(v, 32), 8) * 128
                + fmod_int(v, 32)
}

function trap_entry(cause : int, fault_addr : xlenbits, epc : xlenbits) -> unit =
  trap_entry_saved(cause, fault_addr, epc, cursor)
