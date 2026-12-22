/* Memory execution: descriptor allocation, phase binding, contract
   resolution, store commit and descriptor retire/fault delivery
   (encoding doc S7.5-S7.7, S9.3; lsq-hands.md contract semantics).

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
   treats every address as cacheable, so kind = 3 fills are never
   dropped for non-cacheability here. */

function load_slot(pos : int) -> int = {
  let i = fmod_int(pos, 96);
  assert (0 <= i & i < 96);
  i
}

function store_slot(pos : int) -> int = {
  let i = fmod_int(pos, 64);
  assert (0 <= i & i < 64);
  i
}

function result_slot(idx : int) -> int = {
  let i = fmod_int(idx, 96);
  assert (0 <= i & i < 96);
  i
}

function desc_slot(seq : int) -> int = {
  let i = fmod_int(seq, 160);
  assert (0 <= i & i < 160);
  i
}

function get_load(pos : int) -> lsq_entry = {
  let i = load_slot(pos);
  assert (0 <= i & i < 96);
  lsq_loads[i]
}
function set_load(pos : int, e : lsq_entry) -> unit = {
  let i = load_slot(pos);
  assert (0 <= i & i < 96);
  lsq_loads[i] = e
}
function get_store(pos : int) -> lsq_entry = {
  let i = store_slot(pos);
  assert (0 <= i & i < 64);
  lsq_stores[i]
}
function set_store(pos : int, e : lsq_entry) -> unit = {
  let i = store_slot(pos);
  assert (0 <= i & i < 64);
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

function fill_load_addr(pos : int, addr : xlenbits) -> unit = {
  let e = get_load(pos);
  /* Kind = 3 drops silently on fault: no fault record (S7.5). */
  let f = if e.is_prefetch then false else mem_access_fault(addr);
  set_load(pos, {e with addr_arrived = true, addr = addr,
                        fault = f, fault_addr = addr});
  if f & e.result_index >= 0 then {
    let ri = result_slot(e.result_index);
    assert (0 <= ri & ri < 96);
    result_fault[ri] = true
  } else ()
}

function fill_store_addr(pos : int, addr : xlenbits) -> unit = {
  let e = get_store(pos);
  set_store(pos, {e with addr_arrived = true, addr = addr,
                         fault = mem_access_fault(addr),
                         fault_addr = addr})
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

function finish_load(pos : int, e : lsq_entry, raw : xlenbits) -> bool = {
  let ri = result_slot(e.result_index);
  assert (0 <= ri & ri < 96);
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
        let k = unsigned(e.dep[3 .. 0]);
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
  var p : int = load_desc_W - 96;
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
  var p : int = load_desc_W - 96;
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
  var q : int = sta_W - 64;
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

/* Kind = 3 fill issue (O15): once the address is known the fill
   request is issued (stream trigger included) and the descriptor
   may retire; there is no result, no fault record, and no
   architectural effect in the functional memory. Stream state
   itself is hint state and remains stubbed with PFCONF. */
function issue_prefetches() -> bool = {
  var changed : bool = false;
  var p : int = load_desc_W - 96;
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
    assert (0 <= di & di < 160);
    let code = desc_queue[di];
    if code >= 0 then {
      let e = get_load(code);
      if e.pos != code
      then contract_breach("load entry overwritten before retire (window exceeded)")
      else if e.resolved | e.is_null then {
        set_load(code, {e with retired = true});
        desc_retire_W = desc_retire_W + 1;
        changed = true
      } else if e.fault & e.addr_arrived then {
        set_load(code, {e with retired = true});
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
        desc_retire_W = desc_retire_W + 1;
        changed = true
      } else if e.fault & e.addr_arrived & e.data_arrived then {
        set_store(pos, {e with retired = true});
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
      var p : int = load_desc_W - 96;
      if p < 0 then p = 0 else ();
      while p < load_desc_W {
        if try_resolve_load(p) then changed = true else ();
        p = p + 1
      };
      if try_commit_stores() then changed = true else ()
    }
  };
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
    var p : int = load_desc_W - 96;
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
      fill_load_addr(found, value);
      let _ = progress_memory();
      ()
    }
  } else if hand == 14 then {
    var found : int = -1;
    var p : int = sta_W - 64;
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
      fill_store_addr(found, value);
      let _ = progress_memory();
      ()
    }
  } else {
    var found : int = -1;
    var p : int = sta_W - 64;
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
      let e = get_store(found);
      set_store(found, {e with data_arrived = true, data = value});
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
    _ => SP = value   /* 0b11 SPEC/SP, decode-validated (S7.2) */
  }
}

/* Window overflow: architecturally allocation stalls
   (wrap-pinning backpressure, S7.11; ambiguity ruling 19). The
   sequential model flags it as a contract breach instead --
   a model limitation (ruling 16). */
function check_desc_capacity() -> unit =
  if desc_W - desc_retire_W >= 160
  then contract_breach("descriptor window exceeded (160 live descriptors)")
  else ()

/* Load descriptor allocation (S7.5, S9.3): snapshot the anchor
   (STA frontier) and, for chained loads, both frontier[k] and
   frontier[0] at allocation; allocate a result slot unless
   kind = 3 (no result, no anchor, no snapshot, mode = none).
   PAD 13 null entries do not become the reuse predecessor;
   reuse binds to the last real load descriptor (ruling 14). */
function alloc_load(size : bits(2), mode : bits(2), stream_id : bits(3),
                    kind : bits(2), dep : bits(6), reuse_flag : bool,
                    offset : int) -> unit = {
  check_desc_capacity();
  let pos = load_desc_W;
  let occ = get_load(pos);
  if occ.valid & occ.pos != pos & not_bool(occ.retired)
  then contract_breach("load descriptor window exceeded (96 live load entries)")
  else ();
  let reuse_pred = if reuse_flag then last_load_desc else -1;
  if reuse_flag & reuse_pred < 0
  then contract_breach("reuse load with no preceding load descriptor")
  else ();
  if reuse_flag & get_load(reuse_pred).pos != reuse_pred
  then contract_breach("reuse predecessor load overwritten (window exceeded)")
  else ();
  let is_pf = kind == 0b11;
  var anchor : int = -1;
  var fk : int = -1;
  var f0 : int = -1;
  var snap : bool = false;
  if not_bool(is_pf) then {
    anchor = sta_W - 1;
    if mode == 0b11 then {
      snap = true;
      let k = unsigned(dep[3 .. 0]);
      assert (0 <= k & k < 16);
      if k != 0 & frontier_valid[k] then fk = frontier_pos[k] else ();
      if frontier_valid[0] then f0 = frontier_pos[0] else ()
    } else ()
  } else ();
  var result_index : int = -1;
  if not_bool(is_pf) then {
    result_index = result_W;
    let ri = result_slot(result_index);
    assert (0 <= ri & ri < 96);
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
  { let di = desc_slot(desc_W); assert (0 <= di & di < 160); desc_queue[di] = pos };
  desc_W = desc_W + 1;
  load_desc_W = load_desc_W + 1;
  if not_bool(reuse_flag) then lda_W = lda_W + 1 else ();
  last_load_desc = pos;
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
function alloc_store(size : bits(2), class_id : bits(4), link : int,
                     reuse_flag : bool, offset : int) -> unit = {
  check_desc_capacity();
  let pos = sta_W;
  let occ = get_store(pos);
  if occ.valid & occ.pos != pos & not_bool(occ.retired)
  then contract_breach("store descriptor window exceeded (64 live store entries)")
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
  { let di = desc_slot(desc_W); assert (0 <= di & di < 160); desc_queue[di] = 0 - 1 - pos };
  desc_W = desc_W + 1;
  sta_W = sta_W + 1;
  std_W = sta_W;
  let ci = unsigned(class_id);
  assert (0 <= ci & ci < 16);
  frontier_pos[ci] = pos;
  frontier_valid[ci] = true;
  last_store_desc = pos;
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
    let pos = load_desc_W;
    let occ = get_load(pos);
    if occ.valid & occ.pos != pos & not_bool(occ.retired)
    then contract_breach("load descriptor window exceeded (96 live load entries)")
    else ();
    let ri = result_slot(result_W);
    assert (0 <= ri & ri < 96);
    result_slots[ri] = 0x0000000000000000;
    result_ready[ri] = true;
    result_fault[ri] = false;
    set_load(pos, {default_lsq_entry() with
      valid = true, is_store = false, is_null = true,
      addr_arrived = true, resolved = true,
      result_index = result_W, desc_pc = cur_pc,
      pos = pos, seq = desc_W, desc_cursor = cursor});
    result_W = result_W + 1;
    { let di = desc_slot(desc_W); assert (0 <= di & di < 160); desc_queue[di] = pos };
    desc_W = desc_W + 1;
    load_desc_W = load_desc_W + 1;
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
    let pos = sta_W;
    let occ = get_store(pos);
    if occ.valid & occ.pos != pos & not_bool(occ.retired)
    then contract_breach("store descriptor window exceeded (64 live store entries)")
    else ();
    set_store(pos, {default_lsq_entry() with
      valid = true, is_store = true, is_null = true,
      addr_arrived = true, data_arrived = true, resolved = true,
      desc_pc = cur_pc, pos = pos, seq = desc_W,
      desc_cursor = cursor});
    { let di = desc_slot(desc_W); assert (0 <= di & di < 160); desc_queue[di] = 0 - 1 - pos };
    desc_W = desc_W + 1;
    sta_W = sta_W + 1;
    std_W = sta_W;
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
