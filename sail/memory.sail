/* Memory execution: descriptor allocation, phase binding, contract
   resolution, store commit and descriptor retire/fault delivery
   (encoding doc S7.5-S7.7, S9.3; lsq-hands.md contract semantics).
   Stream descriptors and the descriptor stack (S7.7/S7.10) are
   also here: PFCONF/LDESC configuration, trigger-on-allocation
   with granularity latching and watermark advance, and the
   PUSH/POP sliding window with spill/refill through stack memory.

   Resolution point (functional model choice): a progress cascade
   runs after every descriptor allocation, phase write and PAD, and
   as a drain before ECALL. The cascade, in a loop until quiescent:
     1. retires descriptors in allocation order, delivering a
        recorded load/store fault as a trap (cause 1/2, tepc =
        descriptor PC, tfaddr = faulting address, tcursor = cursor
        snapshot at descriptor allocation) when the faulting
        descriptor reaches the retire head -- the doc's
        fault-at-descriptor-retire point, never at a reader;
     2. propagates reuse addresses from predecessor entries;
     3. issues kind = 3 fills (no architectural effect, faults
        drop silently, retire-on-fill-issue);
     4. resolves load values per contract mode, possibly ahead of
        older store commit (guaranteed/chained forwarding, none);
        unknown loads resolve only once the STA drain has reached
        their anchor;
     5. commits stores to memory in STA order once address+data
        have arrived and older stores have committed. One extra
        functional barrier: a store does not commit while an older
        result-allocating load is still unresolved, so that load's
        memory bytes are never polluted by a younger store. The
        barrier is unobservable for contract-compliant programs
        (it only delays the memory write until the older load has
        taken its value) and keeps none/guaranteed/chained
        uncovered bytes program-order correct.
   Result-slot reads never resolve: a read of an unresolved slot is
   a contract breach in this sequential model (the phase/contract
   inputs were not program-order before the consumer), where
   hardware would stall the consumer fiber. Likewise ECALL drains:
   pending descriptors at ECALL are a contract breach. Both are
   sequential-model limitations (ambiguity ruling 16:
   architecturally hardware stalls/drains and squashes precisely).

   Platform memory map (ambiguity ruling 12): this simulator
   faults only address 0, allows unaligned accesses
   (byte-addressed functional memory, as the ISA requires), and
   treats every address as cacheable, so kind = 3 and stream
   fills are never dropped for non-cacheability here. Prefetch
   fills are hint-only: there is no cache model and no
   architectural memory effect; the observable stream state is
   the descriptor window and its spill image in stack memory. */

function load_slot(pos : int) -> int = {
  let i = fmod_int(pos, 256);
  assert (0 <= i & i < 256);
  i
}

function store_slot(pos : int) -> int = {
  let i = fmod_int(pos, 128);
  assert (0 <= i & i < 128);
  i
}

function result_slot(idx : int) -> int = {
  let i = fmod_int(idx, 256);
  assert (0 <= i & i < 256);
  i
}

function desc_slot(seq : int) -> int = {
  let i = fmod_int(seq, 384);
  assert (0 <= i & i < 384);
  i
}

function get_load(pos : int) -> lsq_entry = {
  let i = load_slot(pos);
  assert (0 <= i & i < 256);
  lsq_loads[i]
}
function set_load(pos : int, e : lsq_entry) -> unit = {
  let i = load_slot(pos);
  assert (0 <= i & i < 256);
  lsq_loads[i] = e
}
function get_store(pos : int) -> lsq_entry = {
  let i = store_slot(pos);
  assert (0 <= i & i < 128);
  lsq_stores[i]
}
function set_store(pos : int, e : lsq_entry) -> unit = {
  let i = store_slot(pos);
  assert (0 <= i & i < 128);
  lsq_stores[i] = e
}

function size_bytes(size : bits(2)) -> int =
  match size { 0b00 => 1, 0b01 => 2, 0b10 => 4, _ => 8 }

function pow2_int(n : int) -> int = {
  var r : int = 1;
  var i : int = 0;
  while i < n { r = r * 2; i = i + 1 };
  r
}

function bit_set(mask : int, i : int) -> bool =
  fmod_int(mask, pow2_int(i + 1)) >= pow2_int(i)

function extract_byte(value : xlenbits, i : int) -> int =
  unsigned(sail_shiftright(value, 8 * i) & to_bits64(255))

function insert_byte(raw : xlenbits, i : int, byte : int) -> xlenbits = {
  let m = sail_shiftleft(to_bits64(255), 8 * i);
  (raw & xor_vec(0xFFFFFFFFFFFFFFFF, m))
    | sail_shiftleft(to_bits64(byte), 8 * i)
}

function mem_read_raw(addr : xlenbits, nbytes : int) -> xlenbits = {
  var raw : xlenbits = 0x0000000000000000;
  var i : int = 0;
  while i < nbytes {
    let b : xlenbits = zero_extend(mem_read8(addr + to_bits64(i)));
    raw = raw | sail_shiftleft(b, 8 * i);
    i = i + 1
  };
  raw
}

function mem_write_raw(addr : xlenbits, nbytes : int, data : xlenbits) -> unit = {
  var i : int = 0;
  while i < nbytes {
    mem_write8(addr + to_bits64(i), to_bits8(extract_byte(data, i)));
    i = i + 1
  }
}

/* Kind extension (S7.5): 0 sign, 1 zero, 2 FP bit pattern with
   upper bits zero-filled (ambiguity ruling 18). */
function extend_load(raw : xlenbits, nbytes : int, kind : bits(2)) -> xlenbits =
  if kind == 0b00 & nbytes < 8 & extract_byte(raw, nbytes - 1) >= 128
  then raw | sail_shiftleft(0xFFFFFFFFFFFFFFFF, 8 * nbytes)
  else raw

/* Platform fault predicate (ruling 12), see file header. */
function mem_access_fault(addr : xlenbits) -> bool =
  addr == 0x0000000000000000

/* Stream descriptors and the descriptor stack (S7.7/S7.10,
   ambiguity rulings 24-28). The window (stream_window, ids 1-7)
   is a cached view of the 16-byte descriptor slots at pfsp in
   thread memory. PFCONF/LDESC configuration and trigger updates
   (granularity latch, watermark) dirty the cache only; the
   memory image is made coherent for the whole window at
   PUSH/POP/LDESC commit (boundary writeback), which is what
   makes watermark/window state observable in the spill image.
   WRCSR pfsp refills the window from stack memory with no
   writeback, so a skipped window writeback loses the dirty top
   window exactly as S7.10 pins. Spill/refill traffic accesses
   functional memory directly: the stack region is runtime-owned
   and assumed mapped, and no fault cause is defined for it
   (ruling 28). */

/* Reset pfsp = pflimit = 0 is the unconfigured sentinel (S7.9):
   PUSH/LDESC trap as overflow in that state, and PFCONF, a
   stream trigger, or POP before the runtime configures the
   stack is a contract violation the checked model flags
   (ruling 25). Writing both CSRs back to zero returns to the
   unconfigured state. */
function pf_stack_configured() -> bool =
  pfsp != 0x0000000000000000 | pflimit != 0x0000000000000000

function check_pf_configured(what : string) -> unit =
  if pf_stack_configured() then ()
  else contract_breach(concat_str(what,
    " before descriptor stack configured (pfsp/pflimit reset)"))

/* Total elements in the configured pattern: 1D count + 1, 2D
   rows x row length from the packed value-1 subfields (S7.7).
   The watermark is a linearised element position in
   [0, total] for a configured descriptor. */
function stream_total(d : stream_desc) -> int =
  if d.form == 0b00 then d.count + 1
  else (fdiv_int(d.count, 64) + 1) * (fmod_int(d.count, 64) + 1)

/* Descriptor stack image, 16 bytes little-endian (S7.10):
   base [63:0], stride [79:64], count [91:80], form [93:92],
   intent [94], valid [95], granularity [97:96],
   gran-valid [98], watermark [111:99], rsv [127:112] zero. */
function desc_image_hi(d : stream_desc) -> xlenbits = {
  var hi : xlenbits = to_bits64(fmod_int(d.stride, 65536));
  hi = hi | sail_shiftleft(to_bits64(fmod_int(d.count, 4096)), 16);
  hi = hi | sail_shiftleft(zero_extend(d.form), 28);
  if d.intent then hi = hi | sail_shiftleft(to_bits64(1), 30)
  else ();
  if d.valid then hi = hi | sail_shiftleft(to_bits64(1), 31)
  else ();
  hi = hi | sail_shiftleft(zero_extend(d.gran), 32);
  if d.gran_valid then hi = hi | sail_shiftleft(to_bits64(1), 34)
  else ();
  hi = hi | sail_shiftleft(to_bits64(d.watermark), 35);
  hi
}

function write_desc_image(addr : xlenbits, d : stream_desc) -> unit = {
  mem_write_raw(addr, 8, d.base);
  mem_write_raw(addr + 0x0000000000000008, 8, desc_image_hi(d))
}

/* Refill decode: rsv bits are ignored; a forged image keeps its
   fields as stored (form >= 2 stays inert until reconfigured,
   a watermark above the pattern total is preserved and simply
   never advances -- ruling 28). */
function read_desc_image(addr : xlenbits) -> stream_desc = {
  let lo = mem_read_raw(addr, 8);
  let hi = mem_read_raw(addr + 0x0000000000000008, 8);
  struct {
    valid = hi[31] == 0b1,
    form = hi[29 .. 28],
    base = lo,
    stride = signed(hi[15 .. 0]),
    count = unsigned(hi[27 .. 16]),
    intent = hi[30] == 0b1,
    gran = hi[33 .. 32],
    gran_valid = hi[34] == 0b1,
    watermark = unsigned(hi[47 .. 35])
  }
}

/* Boundary writeback: the whole window image at pfsp is made
   coherent at PUSH/POP/LDESC commit (ruling 27). Writing only
   the leaving descriptors would lose renumbered survivors'
   updates when POP refills them from their stack slots. */
function writeback_window() -> unit = {
  var i : int = 0;
  while i < lim_stream {
    let idx = i;
    assert (0 <= idx & idx < 31);
    write_desc_image(pfsp + to_bits64(i * 16), stream_window[idx]);
    i = i + 1
  }
}

function refill_window() -> unit = {
  var i : int = 0;
  while i < lim_stream {
    let idx = i;
    assert (0 <= idx & idx < 31);
    stream_window[idx] = read_desc_image(pfsp + to_bits64(i * 16));
    i = i + 1
  }
}

/* Configure one window descriptor (PFCONF, and LDESC templates
   via the same field set): resets the watermark and clears the
   latched granularity (S7.7/S7.10). Intent (demand vs
   read-for-ownership) is recorded state only here: fills are
   hint-only and functional memory is all-cacheable (ruling 12),
   so intent has no observable fill effect in this model. */
function configure_stream(stream_id : bits(5), base : xlenbits,
                          stride : int, form : bits(2),
                          count : int, intent : bool) -> unit = {
  check_pf_configured("PFCONF");
  let idx = unsigned(stream_id) - 1;
  assert (0 <= idx & idx < 31);
  stream_window[idx] = struct {
    valid = true, form = form, base = base, stride = stride,
    count = count, intent = intent,
    gran = 0b00, gran_valid = false, watermark = 0
  };
  if trace_enabled
  then trace_stream_cfg(zero_extend(stream_id), base,
                        to_bits64(stride), zero_extend(form),
                        to_bits64(count), intent,
                        to_bits64(cursor_lane()),
                        to_bits64(cursor_fiber()))
  else ()
}

/* Stream trigger (S7.7): fires at load-descriptor allocation,
   the dispatch point where the stream id binds to its absolute
   stack slot, for result-allocating loads and kind = 3 alike
   (ruling 24). Stream 0 is no trigger. The first trigger after
   configuration latches the element granularity from the load
   size; a later trigger with a different size, a trigger on an
   invalid or reserved-form descriptor, and a trigger before
   the stack is configured are contract violations the checked
   model flags (ruling 25). Watermark advance is the hardware
   degree policy, implementation-defined architecturally
   (monotonic, capped at the pattern total); this sequential
   model uses degree 1: one element per trigger. The fill
   itself is hint-only with no architectural effect. */
function trigger_stream(stream_id : bits(5), size : bits(2)) -> unit =
  if stream_id == 0b00000 then ()
  else {
    check_pf_configured("stream trigger");
    let idx = unsigned(stream_id) - 1;
    assert (0 <= idx & idx < 31);
    let d = stream_window[idx];
    if not_bool(d.valid)
    then contract_breach("stream trigger on invalid descriptor")
    else if unsigned(d.form) >= 2
    then contract_breach(
           "stream trigger on descriptor with reserved form")
    else if d.gran_valid & d.gran != size
    then contract_breach(
           "stream granularity mismatch (trigger size differs from latched element size)")
    else {
      let wm = if d.watermark < stream_total(d)
               then d.watermark + 1 else d.watermark;
      stream_window[idx] = {d with gran = size, gran_valid = true,
                                   watermark = wm}
    }
  }

/* PUSH overflow (S7.10/S7.11 cause 5): the attempted pfsp
   pfsp - n*16 would go below pflimit, including unsigned
   underflow at the reset state (pfsp = pflimit = 0 traps, with
   tfaddr the wrapped attempted pfsp -- ruling 29). */
function desc_stack_overflow(n : int) -> bool =
  unsigned(pfsp) < n * 16
  | unsigned(pfsp) - n * 16 < unsigned(pflimit)

/* PUSH n (n = 1-8): pfsp moves down n*16; entering ids 1-n are
   fresh invalid slots (window and stack image), former ids
   1-(7-n) stay visible renumbered +n with full state, former
   ids (8-n)-7 leave the window preserved in stack memory
   above it, watermark included. In this sequential model the
   commit-ordered spill writeback happens at PUSH execution.
   Returns true iff the overflow trap was delivered (no state
   change in that case). */
function push_window(n : int) -> bool =
  if desc_stack_overflow(n) then {
    raise_trap(5, sub_bits(pfsp, to_bits64(n * 16)), cur_pc);
    true
  } else {
    writeback_window();
    /* Descending, so each survivor source slot is read before
       it is overwritten. */
    var i : int = lim_stream - 1;
    while i >= 0 {
      let idx = i;
      assert (0 <= idx & idx < 31);
      if idx < n then stream_window[idx] = default_stream_desc()
      else {
        let src_idx = idx - n;
        assert (0 <= src_idx & src_idx < 31);
        stream_window[idx] = stream_window[src_idx]
      };
      i = i - 1
    };
    pfsp = sub_bits(pfsp, to_bits64(n * 16));
    var j : int = 0;
    while j < n {
      write_desc_image(pfsp + to_bits64(j * 16),
                       default_stream_desc());
      j = j + 1
    };
    if trace_enabled
    then trace_stream_window(to_bits64(2), to_bits64(n), pfsp,
                             to_bits64(cursor_lane()),
                             to_bits64(cursor_fiber()))
    else ();
    false
  }

/* POP n (n = 1-8): pfsp moves up n*16, discarding ids 1-n and
   refilling the window from stack memory; descriptors that
   left at the matching PUSH resume with saved state and
   watermark, and renumbered survivors resume through their
   written-back stack slots. There is no upper bound (no top
   CSR): popping more than was pushed is a contract violation
   with unspecified hint contents, not a trap; the checked
   model flags only the detectable pre-configuration case and
   otherwise executes the mechanical refill, because after
   WRCSR pfsp the stack depth is runtime-owned and a legitimate
   context-restore POP 8 is indistinguishable from an
   unbalanced POP (ruling 26). */
function pop_window(n : int) -> unit = {
  check_pf_configured("POP");
  writeback_window();
  pfsp = pfsp + to_bits64(n * 16);
  refill_window();
  if trace_enabled
  then trace_stream_window(to_bits64(3), to_bits64(n), pfsp,
                           to_bits64(cursor_lane()),
                           to_bits64(cursor_fiber()))
  else ()
}

/* Checked-mode store-history recording (evaluation is below,
   after the coverage helpers; recording hooks sit with the
   allocation/phase paths they mirror). */
function hist_as_lsq(h : store_hist_entry) -> lsq_entry =
  {default_lsq_entry() with
    size = h.size, class_id = h.class_id, link = h.link,
    addr = h.addr, data = h.data}

/* Indexed accessors: Sail range-checks vector indices from the
   assert on an immutable argument, not on a mutated loop var. */
function get_hist(pos : int) -> store_hist_entry = {
  assert (0 <= pos & pos < 1048576);
  store_hist[pos]
}
function set_hist(pos : int, h : store_hist_entry) -> unit = {
  assert (0 <= pos & pos < 1048576);
  store_hist[pos] = h
}
function set_true_prod(i : int, pos : int) -> unit = {
  assert (0 <= i & i < 8);
  check_true_prod[i] = pos
}
function set_contract_prod(i : int, pos : int) -> unit = {
  assert (0 <= i & i < 8);
  check_contract_prod[i] = pos
}

function get_true_prod(i : int) -> int = {
  assert (0 <= i & i < 8);
  check_true_prod[i]
}
function get_contract_prod(i : int) -> int = {
  assert (0 <= i & i < 8);
  check_contract_prod[i]
}

function hist_record_alloc(pos : int, size : bits(2),
                           class_id : bits(6), link : int,
                           is_null : bool) -> unit =
  if check_contract_enabled then {
    if pos >= 1048576
    then contract_breach(
      "checked contract store history exceeded (1048576 STA positions)")
    else {
      assert (0 <= pos & pos < 1048576);
      set_hist(pos, struct {
        valid = true, is_null = is_null, fault = false,
        addr_arrived = is_null, data_arrived = is_null,
        size = size, class_id = class_id, link = link,
        addr = 0x0000000000000000, data = 0x0000000000000000
      })
    }
  } else ()

function hist_record_addr(pos : int, addr : xlenbits,
                          fault : bool) -> unit =
  if check_contract_enabled then {
    if pos >= 1048576
    then contract_breach(
      "checked contract store history exceeded (1048576 STA positions)")
    else {
      assert (0 <= pos & pos < 1048576);
      let h = get_hist(pos);
      set_hist(pos, {h with addr_arrived = true, addr = addr,
                                fault = fault})
    }
  } else ()

function hist_record_data(pos : int, data : xlenbits) -> unit =
  if check_contract_enabled then {
    if pos >= 1048576
    then contract_breach(
      "checked contract store history exceeded (1048576 STA positions)")
    else {
      assert (0 <= pos & pos < 1048576);
      let h = get_hist(pos);
      set_hist(pos, {h with data_arrived = true, data = data})
    }
  } else ()

function fill_load_addr(pos : int, addr : xlenbits) -> unit = {
  if trace_enabled
  then trace_fill_ea(to_bits64(0), to_bits64(pos), addr,
                     to_bits64(cursor_lane()),
                     to_bits64(cursor_fiber()))
  else ();
  let e = get_load(pos);
  /* Kind = 3 drops silently on fault: no fault record (S7.5). */
  let f = if e.is_prefetch then false else mem_access_fault(addr);
  set_load(pos, {e with addr_arrived = true, addr = addr,
                        fault = f, fault_addr = addr});
  if f & e.result_index >= 0 then {
    let ri = result_slot(e.result_index);
    assert (0 <= ri & ri < 256);
    result_fault[ri] = true
  } else ()
}

function fill_store_addr(pos : int, addr : xlenbits) -> unit = {
  if trace_enabled
  then trace_fill_ea(to_bits64(1), to_bits64(pos), addr,
                     to_bits64(cursor_lane()),
                     to_bits64(cursor_fiber()))
  else ();
  let e = get_store(pos);
  set_store(pos, {e with addr_arrived = true, addr = addr,
                         fault = mem_access_fault(addr),
                         fault_addr = addr});
  hist_record_addr(pos, addr, mem_access_fault(addr))
}

/* Byte coverage of a store over a load's byte range, as a mask
   over load byte positions. */
function store_coverage(laddr : xlenbits, lbytes : int,
                        se : lsq_entry) -> int = {
  var mask : int = 0;
  var i : int = 0;
  while i < lbytes {
    let diff = signed(laddr) + i - signed(se.addr);
    if 0 <= diff & diff < size_bytes(se.size)
    then mask = mask + pow2_int(i) else ();
    i = i + 1
  };
  mask
}

function merge_store_bytes(raw : xlenbits, laddr : xlenbits, lbytes : int,
                           se : lsq_entry, covered : int)
                           -> (xlenbits, int) = {
  var r = raw;
  var cov : int = covered;
  var i : int = 0;
  while i < lbytes {
    let diff = signed(laddr) + i - signed(se.addr);
    if 0 <= diff & diff < size_bytes(se.size)
       & not_bool(bit_set(cov, i)) then {
      r = insert_byte(r, i, extract_byte(se.data, diff));
      cov = cov + pow2_int(i)
    } else ();
    i = i + 1
  };
  (r, cov)
}

function mask_has_uncovered(mask : int, covered : int, lbytes : int) -> bool = {
  var found : bool = false;
  var i : int = 0;
  while i < lbytes {
    if bit_set(mask, i) & not_bool(bit_set(covered, i))
    then found = true else ();
    i = i + 1
  };
  found
}

/* Checked-simulator full-CAM contract verification (D11,
   ambiguity ruling 73). Simulation-only: with
   DAGGER_CHECK_CONTRACT unset/0 none of this state is written or
   read and architectural behaviour is unchanged. When enabled,
   every guaranteed/chained load resolution records a check
   obligation (record_contract_check, from finish_load) and the
   check completes at the earliest progress cascade where every
   older store that could produce a byte has its phases -- often
   immediately at resolution, before any consumer, but deferred
   past the consumer when an unrelated older store's phase is
   program-order after it, so checked mode never adds a false
   sequential-readiness breach (ruling 16) to a correct program.
   Completion is no later than the ECALL drain: a check still
   incomplete there means a descriptor phase is missing, which
   the drain already flags. A wrong value may therefore be
   consumed internally before a deferred check fires, but the
   failure is loud (exit 5, main.sail) before any ECALL effect or
   successful exit.

   Semantics: per load byte, the true producer is the newest
   non-null, non-faulting store at STA position <= anchor covering
   that byte, or memory if there is none; the true raw bytes are
   that producer's bytes merged over the memory image captured at
   resolution (the same base the contract resolution read, so the
   comparison is exactly the older-store contract). The contract
   producer is, for guaranteed, the named store (anchor - dep) on
   the bytes it covers and memory elsewhere (a named PAD null pair
   or a position before the first store covers nothing), and for
   chained, the newest covering store the k union 0 merge-walk
   reaches per byte and memory where both chains exhaust. The
   check fails if any byte's true producer differs from its
   contract producer OR the delivered raw bytes differ from the
   true raw bytes: a false sole-producer / walk-completeness claim
   is flagged even when the bytes coincide, because the claim is
   the compiler's proof obligation (D7), not the value. Stores
   shadowed on every byte they cover by a newer producer do not
   violate either claim and the scan stops once every byte has a
   producer. A chain walk reaching a wrong-class entry (possible
   here past an overwritten entry the live walk stopped at) is
   likewise a checked failure. Unknown and none loads are not
   checked: unknown drains to the anchor by construction and
   none's live-on-entry claim is outside D11's scope. */

val fail_checked_contract : forall ('a : Type).
  (contract_check_entry, xlenbits, int, int) -> 'a
function fail_checked_contract(c, expected_raw, bad_byte, walk_bad) = {
  print_endline("dagger: checked contract failure");
  if c.mode == 0b10 then print_endline("  mode = guaranteed")
  else print_endline("  mode = chained");
  print_bits("  desc_pc = ", c.desc_pc);
  print_bits("  addr = ", c.addr);
  print_int("  size_bytes = ", size_bytes(c.size));
  print_int("  anchor = ", c.anchor);
  if c.mode == 0b10 then print_int("  dep = ", unsigned(c.dep))
  else {
    print_int("  class = ", unsigned(c.dep[5 .. 0]));
    print_int("  frontier_k = ", c.frontier_k);
    print_int("  frontier_0 = ", c.frontier_0)
  };
  print_bits("  expected_raw = ", expected_raw);
  print_bits("  actual_raw = ", c.contract_raw);
  print_int("  first_mismatch_byte = ", bad_byte);
  assert (0 <= bad_byte & bad_byte < 8);
  print_int("  true_producer = ", check_true_prod[bad_byte]);
  print_int("  contract_producer = ",
            check_contract_prod[bad_byte]);
  if walk_bad >= 0
  then print_int("  walk_reached_wrong_class_store = ", walk_bad)
  else ();
  print_endline("  producer -1 = memory (no older store)");
  throw Error_checked_contract(
    "guaranteed/chained contract does not match full-CAM semantics")
}

/* Attempt one pending check. Returns true iff it completed (and
   passed); false means an older store phase that could change
   the verdict has not arrived yet. Failure throws. */
function try_check_contract(idx : int) -> bool = {
  assert (0 <= idx & idx < 1024);
  let c = check_queue[idx];
  if not_bool(c.pending) then false
  else {
    let lbytes = size_bytes(c.size);
    let full = pow2_int(lbytes) - 1;
    foreach (i from 0 to 7) {
      check_true_prod[i] = -1;
      check_contract_prod[i] = -1
    };
    /* Full CAM: scan older stores newest-first to the anchor,
       per-byte newest covering producer wins, uncovered bytes
       from the resolution-time memory image. */
    var true_raw = c.mem_raw;
    var found : int = 0;
    var incomplete : bool = false;
    var pos : int = c.anchor;
    while pos >= 0 & found != full & not_bool(incomplete) {
      assert (0 <= pos & pos < 1048576);
      let h = get_hist(pos);
      if not_bool(h.valid) then incomplete = true
      else if h.is_null then ()
      else if not_bool(h.addr_arrived) then incomplete = true
      else if h.fault then ()
      else {
        let cov = store_coverage(c.addr, lbytes, hist_as_lsq(h));
        if mask_has_uncovered(cov, found, lbytes) then {
          if not_bool(h.data_arrived) then incomplete = true
          else {
            var i : int = 0;
            while i < lbytes {
              if bit_set(cov, i)
                 & not_bool(bit_set(found, i)) then {
                assert (0 <= i & i < 8);
                set_true_prod(i, pos)
              } else ();
              i = i + 1
            };
            let (raw2, cov2) = merge_store_bytes(
              true_raw, c.addr, lbytes, hist_as_lsq(h), found);
            true_raw = raw2;
            found = cov2
          }
        } else ()
      };
      pos = pos - 1
    };
    var walk_bad : int = -1;
    var covered : int = 0;
    if incomplete then false
    else {
      /* Contract producer per byte, from history so overwritten
         named/walked entries are judged by identity, not by the
         committed memory image alone. */
      if c.mode == 0b10 then {
        let named = c.anchor - unsigned(c.dep);
        if named >= 0 then {
          assert (0 <= named & named < 1048576);
          let h = get_hist(named);
          if not_bool(h.valid) then incomplete = true
          else if h.is_null then ()
          else if not_bool(h.addr_arrived) then incomplete = true
          else {
            let cov = store_coverage(c.addr, lbytes,
                                     hist_as_lsq(h));
            var i : int = 0;
            while i < lbytes {
              if bit_set(cov, i) then {
                assert (0 <= i & i < 8);
                set_contract_prod(i, named)
              } else ();
              i = i + 1
            }
          }
        } else ()
      } else {
        var hk : int = c.frontier_k;
        var h0 : int = c.frontier_0;
        while covered != full & (hk >= 0 | h0 >= 0)
              & not_bool(incomplete) & walk_bad < 0 {
          var spos : int = 0;
          var chain_class : int = 0;
          var advance_k : bool = false;
          if hk > h0 then {
            spos = hk;
            chain_class = unsigned(c.dep[5 .. 0]);
            advance_k = true
          } else {
            spos = h0;
            chain_class = 0;
            advance_k = false
          };
          assert (0 <= spos & spos < 1048576);
          let h = get_hist(spos);
          if not_bool(h.valid) then incomplete = true
          else if h.is_null then {
            if advance_k then hk = spos - 1 else h0 = spos - 1
          } else if unsigned(h.class_id) != chain_class then
            walk_bad = spos
          else if not_bool(h.addr_arrived) then incomplete = true
          else {
            let cov = store_coverage(c.addr, lbytes,
                                     hist_as_lsq(h));
            if mask_has_uncovered(cov, covered, lbytes)
               & not_bool(h.data_arrived)
            then incomplete = true
            else {
              var i : int = 0;
              while i < lbytes {
                if bit_set(cov, i)
                   & not_bool(bit_set(covered, i)) then {
                  assert (0 <= i & i < 8);
                  set_contract_prod(i, spos)
                } else ();
                i = i + 1
              };
              let (_, cov2) = merge_store_bytes(
                c.mem_raw, c.addr, lbytes, hist_as_lsq(h),
                covered);
              covered = cov2;
              let nxt = if h.link == 0 then -1 else spos - h.link;
              if advance_k then hk = nxt else h0 = nxt
            }
          }
        }
      };
      if incomplete then false
      else {
        var bad : int = -1;
        var i : int = 0;
        while i < lbytes {
          assert (0 <= i & i < 8);
          if get_true_prod(i) != get_contract_prod(i)
             | extract_byte(true_raw, i)
               != extract_byte(c.contract_raw, i) then {
            if bad < 0 then bad = i else ()
          } else ();
          i = i + 1
        };
        if walk_bad >= 0 & bad < 0 then {
          var j : int = 0;
          while j < lbytes & bad < 0 {
            if not_bool(bit_set(covered, j)) then bad = j
            else ();
            j = j + 1
          };
          if bad < 0 then bad = 0 else ();
          assert (0 <= bad & bad < 8);
          set_contract_prod(bad, walk_bad)
        } else ();
        if bad >= 0
        then fail_checked_contract(c, true_raw, bad, walk_bad)
        else {
          assert (0 <= idx & idx < 1024);
          check_queue[idx] = {c with pending = false};
          check_pending = check_pending - 1;
          true
        }
      }
    }
  }
}

function evaluate_pending_checks() -> unit =
  if not_bool(check_contract_enabled) | check_pending == 0 then ()
  else {
    var p : int = check_W - 1024;
    if p < 0 then p = 0 else ();
    while p < check_W {
      let idx = fmod_int(p, 1024);
      assert (0 <= idx & idx < 1024);
      let _ = try_check_contract(idx);
      p = p + 1
    }
  }

/* Record (and, when older phases are already complete, run) the
   check for one resolved guaranteed/chained load. Called from
   finish_load before the result is delivered, so an immediately
   completable failure fires before any consumer reads the value. */
function record_contract_check(e : lsq_entry, raw : xlenbits)
                              -> unit =
  if check_contract_enabled
     & (e.mode == 0b10 | e.mode == 0b11) then {
    let idx = fmod_int(check_W, 1024);
    assert (0 <= idx & idx < 1024);
    if check_queue[idx].pending
    then contract_breach(
      "checked contract pending-check window exceeded (1024 pending checks)")
    else ();
    check_queue[idx] = struct {
      pending = true, desc_pc = e.desc_pc, mode = e.mode,
      size = e.size, addr = e.addr, anchor = e.anchor,
      dep = e.dep, frontier_k = e.frontier_k,
      frontier_0 = e.frontier_0, contract_raw = raw,
      mem_raw = mem_read_raw(e.addr, size_bytes(e.size))
    };
    check_W = check_W + 1;
    check_pending = check_pending + 1;
    let _ = try_check_contract(idx);
    ()
  } else ()

function finish_load(pos : int, e : lsq_entry, raw : xlenbits) -> bool = {
  record_contract_check(e, raw);
  let ri = result_slot(e.result_index);
  assert (0 <= ri & ri < 256);
  result_slots[ri] = extend_load(raw, size_bytes(e.size), e.kind);
  result_ready[ri] = true;
  result_fault[ri] = false;
  set_load(pos, {e with resolved = true});
  true
}

/* Contract resolution for one load (S7.5, lsq-hands.md). Returns
   true iff the load resolved in this call; false means it is
   still waiting for a phase/contract input that a later program-
   order instruction may supply. */
function try_resolve_load(pos : int) -> bool = {
  let e = get_load(pos);
  if e.pos != pos | e.resolved | e.is_null | e.is_prefetch
     | not_bool(e.addr_arrived) | e.fault
  then false
  else {
    let lbytes = size_bytes(e.size);
    match e.mode {
      0b00 => /* none: live-on-entry, read memory. Younger stores
                 cannot have committed past the unresolved-load
                 barrier, so memory is the program-order image. */
        finish_load(pos, e, mem_read_raw(e.addr, lbytes)),
      0b01 => /* unknown: drain to the anchor, then read memory */
        if store_commit_W > e.anchor
        then finish_load(pos, e, mem_read_raw(e.addr, lbytes))
        else false,
      0b10 => { /* guaranteed: check exactly the named store */
        let named = e.anchor - unsigned(e.dep);
        if named < 0 then {
          /* Naming a position before the first store is a
             non-producer (all bytes from memory), like naming a
             PAD null pair (ambiguity ruling 13). */
          finish_load(pos, e, mem_read_raw(e.addr, lbytes))
        } else {
          let se = get_store(named);
          if se.pos != named then {
            if named < store_commit_W
            then finish_load(pos, e, mem_read_raw(e.addr, lbytes))
            else contract_breach("guaranteed load's named store overwritten before commit (window exceeded)")
          } else if se.is_null then
            finish_load(pos, e, mem_read_raw(e.addr, lbytes))
          else if not_bool(se.addr_arrived) then false
          else {
            let cov = store_coverage(e.addr, lbytes, se);
            if cov == 0 then
              finish_load(pos, e, mem_read_raw(e.addr, lbytes))
            else if not_bool(se.data_arrived) then false
            else {
              let (raw, _) = merge_store_bytes(
                mem_read_raw(e.addr, lbytes), e.addr, lbytes, se, 0);
              finish_load(pos, e, raw)
            }
          }
        }
      },
      _ => { /* chained: merge-walk k union 0 (O14) */
        let k = unsigned(e.dep[5 .. 0]);
        var hk : int = e.frontier_k;
        var h0 : int = e.frontier_0;
        var raw = mem_read_raw(e.addr, lbytes);
        var covered : int = 0;
        let full = pow2_int(lbytes) - 1;
        var waiting : bool = false;
        while not_bool(waiting) & covered != full & (hk >= 0 | h0 >= 0) {
          /* Step the newer chain head: single-chain walk over the
             union, newest covering store wins per byte. */
          var spos : int = 0;
          var chain_class : int = 0;
          var advance_k : bool = false;
          if hk > h0 then {
            spos = hk; chain_class = k; advance_k = true
          } else {
            spos = h0; chain_class = 0; advance_k = false
          };
          let se = get_store(spos);
          if se.pos != spos then {
            /* Entry overwritten in the 64-deep STA ring. If it has
               committed, its bytes are in the memory image the
               walk started from (any newer aliasing store is on
               one of the two chains and was visited first), so
               the remaining bytes come from memory. Walk-budget
               degradation is microarchitectural and
               value-transparent (ambiguity ruling 17); the model
               walks the full chain. */
            if spos < store_commit_W then { hk = -1; h0 = -1 }
            else contract_breach("chain walk entry overwritten before commit (window exceeded)")
          } else if se.is_null then {
            /* Null pass-through, step by 1 (S7.6). */
            if advance_k then hk = spos - 1 else h0 = spos - 1
          } else if unsigned(se.class_id) != chain_class then
            /* Wrong-class chain entry: compiler contract breach,
               undefined result (ambiguity ruling 20). */
            contract_breach("chain walk reached a store of the wrong alias class")
          else if not_bool(se.addr_arrived) then waiting = true
          else {
            let cov = store_coverage(e.addr, lbytes, se);
            if mask_has_uncovered(cov, covered, lbytes)
               & not_bool(se.data_arrived)
            then waiting = true
            else {
              let (raw2, cov2) = merge_store_bytes(
                raw, e.addr, lbytes, se, covered);
              raw = raw2;
              covered = cov2;
              let nxt = if se.link == 0 then -1 else spos - se.link;
              if advance_k then hk = nxt else h0 = nxt
            }
          }
        };
        if waiting then false else finish_load(pos, e, raw)
      }
    }
  }
}

function older_load_unresolved(seq : int) -> bool = {
  var blocked : bool = false;
  var p : int = load_desc_W - 256;
  if p < 0 then p = 0 else ();
  while p < load_desc_W {
    let e = get_load(p);
    if e.pos == p & e.seq < seq & not_bool(e.is_null)
       & not_bool(e.is_prefetch) & not_bool(e.resolved)
       & not_bool(e.retired)
    then blocked = true else ();
    p = p + 1
  };
  blocked
}

/* Store commit in STA order (S9.3): both phases arrived, older
   stores committed, and the unresolved-older-load barrier clear.
   Null pairs commit as no-ops. A faulting store never commits;
   its trap is delivered by the retire cascade. */
function try_commit_stores() -> bool = {
  var changed : bool = false;
  var go : bool = true;
  while go & store_commit_W < sta_W {
    let pos = store_commit_W;
    let e = get_store(pos);
    if e.pos != pos
    then contract_breach("store entry overwritten before commit (window exceeded)")
    else if e.is_null then {
      store_commit_W = pos + 1;
      changed = true
    } else if e.fault | not_bool(e.addr_arrived)
              | not_bool(e.data_arrived) then go = false
    else if older_load_unresolved(e.seq) then go = false
    else {
      mem_write_raw(e.addr, size_bytes(e.size), e.data);
      set_store(pos, {e with resolved = true});
      store_commit_W = pos + 1;
      changed = true
    }
  };
  changed
}

/* Reuse address propagation: a reuse descriptor's address is its
   predecessor's address + offset, known once the predecessor's
   address is known (S7.5). */
function propagate_reuse() -> bool = {
  var changed : bool = false;
  var p : int = load_desc_W - 256;
  if p < 0 then p = 0 else ();
  while p < load_desc_W {
    let e = get_load(p);
    if e.pos == p & e.reuse & not_bool(e.addr_arrived)
       & e.reuse_pred >= 0 then {
      let pred = get_load(e.reuse_pred);
      if pred.pos != e.reuse_pred
      then contract_breach("reuse predecessor load overwritten (window exceeded)")
      else if pred.addr_arrived then {
        fill_load_addr(p, pred.addr + to_bits64(e.offset));
        changed = true
      } else ()
    } else ();
    p = p + 1
  };
  var q : int = sta_W - 128;
  if q < 0 then q = 0 else ();
  while q < sta_W {
    let e = get_store(q);
    if e.pos == q & e.reuse & not_bool(e.addr_arrived)
       & e.reuse_pred >= 0 then {
      let pred = get_store(e.reuse_pred);
      if pred.pos != e.reuse_pred
      then contract_breach("reuse predecessor store overwritten (window exceeded)")
      else if pred.addr_arrived then {
        fill_store_addr(q, pred.addr + to_bits64(e.offset));
        changed = true
      } else ()
    } else ();
    q = q + 1
  };
  changed
}

/* Kind = 3 fill issue (O15): once the address is known the
   one-off fill request is issued and the descriptor may retire;
   there is no result, no fault record, and no architectural
   effect in the functional memory (all-cacheable, ruling 12;
   a faulting address drops silently). The stream trigger, if
   any, already fired at descriptor allocation (ruling 24). */
function issue_prefetches() -> bool = {
  var changed : bool = false;
  var p : int = load_desc_W - 256;
  if p < 0 then p = 0 else ();
  while p < load_desc_W {
    let e = get_load(p);
    if e.pos == p & e.is_prefetch & e.addr_arrived
       & not_bool(e.resolved) then {
      set_load(p, {e with resolved = true});
      changed = true
    } else ();
    p = p + 1
  };
  changed
}

/* Descriptor retire in allocation order. Returns (changed,
   trap_delivered). A fault is delivered here, at the descriptor's
   retire, with tepc = descriptor PC (S7.11). A store fault is
   delivered once both phases have arrived (the complete entry;
   ambiguity ruling 15); a load fault once its address is known.
   Sequential
   limitation: younger program-order state is not squashed on trap
   entry, so a handler that TRETs to re-execute the descriptor
   does not see the precise pre-descriptor state. */
function retire_cascade() -> (bool, bool) = {
  var changed : bool = false;
  var trapped : bool = false;
  var go : bool = true;
  while go & desc_retire_W < desc_W {
    let di = desc_slot(desc_retire_W);
    assert (0 <= di & di < 384);
    let code = desc_queue[di];
    if code >= 0 then {
      let e = get_load(code);
      if e.pos != code
      then contract_breach("load entry overwritten before retire (window exceeded)")
      else if e.resolved | e.is_null then {
        set_load(code, {e with retired = true});
        live_loads = live_loads - 1;
        desc_retire_W = desc_retire_W + 1;
        changed = true
      } else if e.fault & e.addr_arrived then {
        set_load(code, {e with retired = true});
        live_loads = live_loads - 1;
        desc_retire_W = desc_retire_W + 1;
        changed = true;
        trapped = true;
        go = false;
        raise_trap_cursor(1, e.fault_addr, e.desc_pc, e.desc_cursor)
      } else go = false
    } else {
      let pos = 0 - 1 - code;
      let e = get_store(pos);
      if e.pos != pos
      then contract_breach("store entry overwritten before retire (window exceeded)")
      else if e.resolved | e.is_null then {
        set_store(pos, {e with retired = true});
        live_stores = live_stores - 1;
        desc_retire_W = desc_retire_W + 1;
        changed = true
      } else if e.fault & e.addr_arrived & e.data_arrived then {
        set_store(pos, {e with retired = true});
        live_stores = live_stores - 1;
        desc_retire_W = desc_retire_W + 1;
        if store_commit_W == pos then store_commit_W = pos + 1 else ();
        changed = true;
        trapped = true;
        go = false;
        raise_trap_cursor(2, e.fault_addr, e.desc_pc, e.desc_cursor)
      } else go = false
    }
  };
  (changed, trapped)
}

function progress_memory() -> bool = {
  if trace_enabled then trace_set_progress(true) else ();
  var trapped : bool = false;
  var changed : bool = true;
  while changed & not_bool(trapped) {
    changed = false;
    let (rc, rt) = retire_cascade();
    if rc then changed = true else ();
    if rt then trapped = true
    else {
      if propagate_reuse() then changed = true else ();
      if issue_prefetches() then changed = true else ();
      var p : int = load_desc_W - 256;
      if p < 0 then p = 0 else ();
      while p < load_desc_W {
        if try_resolve_load(p) then changed = true else ();
        p = p + 1
      };
      if try_commit_stores() then changed = true else ();
      /* Deferred checked-contract obligations complete as soon
         as the older phases they wait on have arrived. */
      evaluate_pending_checks()
    }
  };
  if trace_enabled then trace_set_progress(false) else ();
  trapped
}

/* Phase binding (S9.3): a destination write to hand 13/14/15
   fills the oldest unfilled entry awaiting that phase, in
   allocation order. Reuse descriptors and PAD null entries await
   no address phase and are skipped; reuse stores still await
   their STD data phase. A phase write with no awaiting entry is
   a contract breach (S10). */
function phase_write(hand : int, value : xlenbits) -> unit = {
  if hand == 13 then {
    var found : int = -1;
    var p : int = load_desc_W - 256;
    if p < 0 then p = 0 else ();
    while p < load_desc_W {
      let e = get_load(p);
      if found < 0 & e.pos == p & not_bool(e.is_null)
         & not_bool(e.reuse) & not_bool(e.addr_arrived)
      then found = p else ();
      p = p + 1
    };
    if found < 0
    then contract_breach("hand 13 phase write with no awaiting load descriptor")
    else {
      if trace_enabled
      then trace_phase(to_bits64(13), to_bits64(found), value,
                       to_bits64(cursor_lane()),
                       to_bits64(cursor_fiber()))
      else ();
      fill_load_addr(found, value);
      let _ = progress_memory();
      ()
    }
  } else if hand == 14 then {
    var found : int = -1;
    var p : int = sta_W - 128;
    if p < 0 then p = 0 else ();
    while p < sta_W {
      let e = get_store(p);
      if found < 0 & e.pos == p & not_bool(e.is_null)
         & not_bool(e.reuse) & not_bool(e.addr_arrived)
      then found = p else ();
      p = p + 1
    };
    if found < 0
    then contract_breach("hand 14 phase write with no awaiting store descriptor")
    else {
      if trace_enabled
      then trace_phase(to_bits64(14), to_bits64(found), value,
                       to_bits64(cursor_lane()),
                       to_bits64(cursor_fiber()))
      else ();
      fill_store_addr(found, value);
      let _ = progress_memory();
      ()
    }
  } else {
    var found : int = -1;
    var p : int = sta_W - 128;
    if p < 0 then p = 0 else ();
    while p < sta_W {
      let e = get_store(p);
      if found < 0 & e.pos == p & not_bool(e.is_null)
         & not_bool(e.data_arrived)
      then found = p else ();
      p = p + 1
    };
    if found < 0
    then contract_breach("hand 15 phase write with no awaiting store descriptor")
    else {
      if trace_enabled
      then trace_phase(to_bits64(15), to_bits64(found), value,
                       to_bits64(cursor_lane()),
                       to_bits64(cursor_fiber()))
      else ();
      let e = get_store(found);
      set_store(found, {e with data_arrived = true, data = value});
      hist_record_data(found, value);
      let _ = progress_memory();
      ()
    }
  }
}

/* Destination write (S1.3). DUAL/HAND writes to hands 13-15 are
   the memory phase writes above. SPEC is decode-validated to the
   stack-adjust pattern (SP only). */
function write_dst(lane : int, fiber : int, dst : dstbits,
                   value : xlenbits) -> unit = {
  let mode = dst[5 .. 4];
  let payload = unsigned(dst[3 .. 0]);
  match mode {
    0b00 => set_fiber(lane, fiber, value),
    0b01 => {
      set_fiber(lane, fiber, value);
      if payload >= 13 then phase_write(payload, value)
      else write_ring(lane, payload, value)
    },
    0b10 => {
      if payload >= 13 then phase_write(payload, value)
      else write_ring(lane, payload, value)
    },
    _ => {
      if trace_enabled
      then trace_write_special(to_bits64(1), to_bits64(lane),
                               to_bits64(fiber))
      else ();
      SP = value   /* 0b11 SPEC/SP, decode-validated (S7.2) */
    }
  }
}

/* Window overflow: architecturally allocation stalls
   (wrap-pinning backpressure, S7.11; ambiguity ruling 19). The
   sequential model flags it as a contract breach instead --
   a model limitation (ruling 16). */
function check_desc_capacity() -> unit =
  if desc_W - desc_retire_W >= lim_descwin
  then contract_breach("descriptor window exceeded (live descriptors)")
  else ()

function check_load_capacity() -> unit =
  if live_loads >= lim_loadwin
  then contract_breach("load descriptor window exceeded (live load entries)")
  else ()

function check_store_capacity() -> unit =
  if live_stores >= lim_storewin
  then contract_breach("store descriptor window exceeded (live store entries)")
  else ()

/* Load descriptor allocation (S7.5, S9.3): snapshot the anchor
   (STA frontier) and, for chained loads, both frontier[k] and
   frontier[0] at allocation; allocate a result slot unless
   kind = 3 (no result, no anchor, no snapshot, mode = none).
   PAD 13 null entries do not become the reuse predecessor;
   reuse binds to the last real load descriptor (ruling 14). */
function alloc_load(size : bits(2), mode : bits(2), stream_id : bits(5),
                    kind : bits(2), dep : bits(8), reuse_flag : bool,
                    offset : int) -> unit = {
  check_desc_capacity();
  check_load_capacity();
  let pos = load_desc_W;
  let occ = get_load(pos);
  if occ.valid & occ.pos != pos & not_bool(occ.retired)
  then contract_breach("load descriptor window exceeded (live load entries)")
  else ();
  let reuse_pred = if reuse_flag then last_load_desc else -1;
  if reuse_flag & reuse_pred < 0
  then contract_breach("reuse load with no preceding load descriptor")
  else ();
  if reuse_flag & get_load(reuse_pred).pos != reuse_pred
  then contract_breach("reuse predecessor load overwritten (window exceeded)")
  else ();
  /* Stream trigger at allocation (dispatch binding, S7.10):
     stream 0 is no trigger; kind = 3 triggers exactly as a
     result-allocating load does. PAD 13 null entries never
     reach here and trigger nothing. */
  trigger_stream(stream_id, size);
  let is_pf = kind == 0b11;
  var anchor : int = -1;
  var fk : int = -1;
  var f0 : int = -1;
  var snap : bool = false;
  if not_bool(is_pf) then {
    anchor = sta_W - 1;
    if mode == 0b11 then {
      snap = true;
      let k = unsigned(dep[5 .. 0]);
      assert (0 <= k & k < 64);
      if k != 0 & frontier_valid[k] then fk = frontier_pos[k] else ();
      if frontier_valid[0] then f0 = frontier_pos[0] else ()
    } else ()
  } else ();
  var result_index : int = -1;
  if not_bool(is_pf) then {
    result_index = result_W;
    let ri = result_slot(result_index);
    assert (0 <= ri & ri < 256);
    result_slots[ri] = 0x0000000000000000;
    result_ready[ri] = false;
    result_fault[ri] = false;
    result_W = result_W + 1
  } else ();
  set_load(pos, {default_lsq_entry() with
    valid = true, is_store = false, size = size, kind = kind,
    mode = mode, stream = stream_id, dep = dep,
    anchor = anchor, frontier_k = fk, frontier_0 = f0,
    has_snapshot = snap, reuse = reuse_flag,
    result_index = result_index, desc_pc = cur_pc,
    pos = pos, seq = desc_W, is_prefetch = is_pf,
    offset = offset, reuse_pred = reuse_pred,
    desc_cursor = cursor});
  { let di = desc_slot(desc_W); assert (0 <= di & di < 384); desc_queue[di] = pos };
  desc_W = desc_W + 1;
  load_desc_W = load_desc_W + 1;
  live_loads = live_loads + 1;
  if not_bool(reuse_flag) then lda_W = lda_W + 1 else ();
  last_load_desc = pos;
  if trace_enabled
  then trace_desc_load(
    to_bits64(pos), to_bits64(result_index),
    to_bits64(unsigned(size) + unsigned(mode) * 4
              + fmod_int(unsigned(stream_id), 8) * 16
              + unsigned(kind) * 128
              + fmod_int(unsigned(dep), 64) * 512
              + (if reuse_flag then 32768 else 0)
              + fmod_int(offset + 256, 512) * 65536
              + unsigned(stream_id) * 33554432
              + unsigned(dep) * 1073741824
              + (offset + 32768) * 274877906944),
    to_bits64(anchor), to_bits64(cursor_lane()),
    to_bits64(cursor_fiber()))
  else ();
  if reuse_flag then {
    let pred = get_load(reuse_pred);
    if pred.addr_arrived
    then fill_load_addr(pos, pred.addr + to_bits64(offset))
    else ()
  } else ();
  let _ = progress_memory();
  ()
}

/* Store descriptor allocation (S7.5): carry class + link, update
   the per-class frontier at allocation (every store descriptor,
   reuse included). PAD 14 null pairs carry no class and update
   no frontier. PAD 14 does not become the reuse predecessor;
   reuse binds to the last real store descriptor (ruling 14). */
function alloc_store(size : bits(2), class_id : bits(6), link : int,
                     reuse_flag : bool, offset : int) -> unit = {
  check_desc_capacity();
  check_store_capacity();
  let pos = sta_W;
  let occ = get_store(pos);
  if occ.valid & occ.pos != pos & not_bool(occ.retired)
  then contract_breach("store descriptor window exceeded (live store entries)")
  else ();
  let reuse_pred = if reuse_flag then last_store_desc else -1;
  if reuse_flag & reuse_pred < 0
  then contract_breach("reuse store with no preceding store descriptor")
  else ();
  if reuse_flag & get_store(reuse_pred).pos != reuse_pred
  then contract_breach("reuse predecessor store overwritten (window exceeded)")
  else ();
  set_store(pos, {default_lsq_entry() with
    valid = true, is_store = true, size = size,
    class_id = class_id, has_class = true, link = link,
    reuse = reuse_flag, desc_pc = cur_pc,
    pos = pos, seq = desc_W, offset = offset,
    reuse_pred = reuse_pred, desc_cursor = cursor});
  hist_record_alloc(pos, size, class_id, link, false);
  { let di = desc_slot(desc_W); assert (0 <= di & di < 384); desc_queue[di] = 0 - 1 - pos };
  desc_W = desc_W + 1;
  sta_W = sta_W + 1;
  std_W = sta_W;
  live_stores = live_stores + 1;
  let ci = unsigned(class_id);
  assert (0 <= ci & ci < 64);
  frontier_pos[ci] = pos;
  frontier_valid[ci] = true;
  last_store_desc = pos;
  if trace_enabled
  then trace_desc_store(
    to_bits64(pos),
    to_bits64(unsigned(size) + fmod_int(unsigned(class_id), 16) * 4
              + fmod_int(link, 64) * 64
              + (if reuse_flag then 4096 else 0)
              + fmod_int(offset + 256, 512) * 8192
              + unsigned(class_id) * 4194304
              + link * 268435456
              + (offset + 32768) * 68719476736),
    to_bits64(if link == 0 then -1 else pos - link),
    to_bits64(cursor_lane()), to_bits64(cursor_fiber()))
  else ();
  if reuse_flag then {
    let pred = get_store(reuse_pred);
    if pred.addr_arrived
    then fill_store_addr(pos, pred.addr + to_bits64(offset))
    else ()
  } else ();
  let _ = progress_memory();
  ()
}

/* PAD 13: n null load entries, born ready with the null value
   (zero, ambiguity ruling 2), each occupying a result slot.
   No anchor/snapshot, no stream, no address phase, cannot fault. */
function alloc_pad_loads(n : int) -> unit = {
  var i : int = 0;
  while i < n {
    check_desc_capacity();
    check_load_capacity();
    let pos = load_desc_W;
    let occ = get_load(pos);
    if occ.valid & occ.pos != pos & not_bool(occ.retired)
    then contract_breach("load descriptor window exceeded (live load entries)")
    else ();
    let ri = result_slot(result_W);
    assert (0 <= ri & ri < 256);
    result_slots[ri] = 0x0000000000000000;
    result_ready[ri] = true;
    result_fault[ri] = false;
    set_load(pos, {default_lsq_entry() with
      valid = true, is_store = false, is_null = true,
      addr_arrived = true, resolved = true,
      result_index = result_W, desc_pc = cur_pc,
      pos = pos, seq = desc_W, desc_cursor = cursor});
    result_W = result_W + 1;
    { let di = desc_slot(desc_W); assert (0 <= di & di < 384); desc_queue[di] = pos };
    desc_W = desc_W + 1;
    load_desc_W = load_desc_W + 1;
    live_loads = live_loads + 1;
    if trace_enabled
    then trace_desc_pad_entry(to_bits64(0), to_bits64(pos),
                              to_bits64(result_W - 1),
                              to_bits64(cursor_lane()),
                              to_bits64(cursor_fiber()))
    else ();
    i = i + 1
  };
  let _ = progress_memory();
  ()
}

/* PAD 14 / STPAD: n null STA/STD pairs, born ready, no class, no
   link, no frontier update (S7.6). Non-producers: guaranteed
   loads naming one read memory, chain walks pass through. */
function alloc_pad_stores(n : int) -> unit = {
  var i : int = 0;
  while i < n {
    check_desc_capacity();
    check_store_capacity();
    let pos = sta_W;
    let occ = get_store(pos);
    if occ.valid & occ.pos != pos & not_bool(occ.retired)
    then contract_breach("store descriptor window exceeded (live store entries)")
    else ();
    set_store(pos, {default_lsq_entry() with
      valid = true, is_store = true, is_null = true,
      addr_arrived = true, data_arrived = true, resolved = true,
      desc_pc = cur_pc, pos = pos, seq = desc_W,
      desc_cursor = cursor});
    hist_record_alloc(pos, 0b00, 0b000000, 0, true);
    { let di = desc_slot(desc_W); assert (0 <= di & di < 384); desc_queue[di] = 0 - 1 - pos };
    desc_W = desc_W + 1;
    sta_W = sta_W + 1;
    std_W = sta_W;
    live_stores = live_stores + 1;
    if trace_enabled
    then trace_desc_pad_entry(to_bits64(1), to_bits64(pos),
                              to_bits64(-1),
                              to_bits64(cursor_lane()),
                              to_bits64(cursor_fiber()))
    else ();
    i = i + 1
  };
  let _ = progress_memory();
  ()
}

/* Drain before ECALL: every older descriptor must retire before
   the ECALL effect (syscall or trap). Returns true iff a fault
   trap was delivered instead. Pending descriptors whose phases
   are not program-order before the ECALL are a contract breach
   in the sequential model. */
function drain_memory() -> bool = {
  let trapped = progress_memory();
  if trapped then true
  else if desc_retire_W < desc_W
  then contract_breach("pending memory descriptors at ECALL (phases/contract inputs not program-order before ECALL)")
  else false
}
