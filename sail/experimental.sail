/* Experimental 128-bit encoding (docs/design/
   experimental-encoding.md): fixed 16-byte instructions,
   fetched only when exp_mode is latched (DAGGER_EXP=1).
   Semantics are the current ISA's execute/memory machinery
   with the restrictions lifted per the limit registers;
   validation of every field (including MBZ unused fields and
   limit checks) completes before any state change, and a
   violation is the architectural illegal-instruction trap.

   Layout (bit ranges in the 128-bit little-endian word):
     [7:0]    op
     [9:8]    pmode: 0 fiber-less (cursor context), 1 absolute
              lane/fiber, 2 delta fiber; 3 reserved
     [13:10]  lane (pmode 1; PAD target lane)
     [20:14]  fiber (pmode 1) / delta (pmode 2)
     [23:21]  dst_mode: 0 none, 1 fiber, 2 dual, 3 hand,
              4 spec, 5 fiber+spec; 6-7 reserved
     [29:24]  dst_hand (dual/hand) / spec id (spec modes) /
              PAD hand
     [33:30]  dst_lane, valid iff [34] (remote write knob)
     [34]     dst_lane_valid
     [42:35]  funct (8; low 6 used by most groups)
     [62:43]  src1 (20)
     [82:63]  src2 (20)
     [102:83] src3 (20) / descriptor block (LDOP/STOP)
     [127:103] tail (25)
   Source operand (20): [1:0] kind, [5:2] lane, [11:6] hand,
   [19:12] dist. Kind 0 ring (lane/hand/dist; hands 13-15
   illegal here), 1 load-result (dist; lane/hand MBZ),
   2 special (dist = special id 0-7; lane/hand MBZ),
   3 fiber register (lane, dist = fiber; hand MBZ).
   Overlays: RI/BR/BRS/CALL/JMP/CHAIN imm/offset32 at
   [127:96]; LI imm64 at [127:64]; PFCONF stride32 at
   [95:64], stream/form/intent/count in the tail; LDESC
   count-1 at [107:103] with 8-byte templates following the
   16-byte header; SYS csr12 at [114:103], PUSH/POP n at
   [110:103]; PAD count8 at [110:103]. */

function xfield(w : bits(64), shift : int, width : int) -> int =
  fmod_int(unsigned(sail_shiftright(w, shift)), pow2_int(width))

function xsigned(w : bits(64), shift : int, width : int) -> int = {
  let v = xfield(w, shift, width);
  if v >= pow2_int(width - 1) then v - pow2_int(width) else v
}

/* Source fields from a 20-bit source value. */
function xsrc_kind(src : int) -> int = fmod_int(src, 4)
function xsrc_lane(src : int) -> int = fmod_int(fdiv_int(src, 4), 16)
function xsrc_hand(src : int) -> int = fmod_int(fdiv_int(src, 64), 64)
function xsrc_dist(src : int) -> int = fdiv_int(src, 4096)

/* Remote-readable order mirrors LLVM DAGGERExpConfig.h:
   0,1,2,4..10,11,12,16..31; remotehands=N admits first N. */
function remote_readable(hand : int) -> bool =
  if hand == 0 then lim_remotehands >= 1
  else if hand == 1 then lim_remotehands >= 2
  else if hand == 2 then lim_remotehands >= 3
  else if hand >= 4 & hand <= 10 then lim_remotehands >= hand
  else if hand == 11 then lim_remotehands >= 11
  else if hand == 12 then lim_remotehands >= 12
  else if hand >= 16 & hand <= 31 then lim_remotehands >= hand - 3
  else false

function valid_xsrc(src : int, place_lane : int) -> bool = {
  let kind = xsrc_kind(src);
  let lane = xsrc_lane(src);
  let hand = xsrc_hand(src);
  let dist = xsrc_dist(src);
  if kind == 0 then
    lane < lim_lanes & hand < lim_hands
    & not_bool(hand >= 13 & hand <= 15) & dist < lim_reach
    & (lane == place_lane
       | (lim_remote == 2 & remote_readable(hand))
       | (lim_remote == 1 & hand == 0))
  else if kind == 1 then
    lane == 0 & hand == 0 & dist < lim_result
  else if kind == 2 then
    lane == 0 & hand == 0 & dist <= 7
  else
    hand == 0 & lane < lim_lanes & dist < lim_fibers
    & (lane == place_lane | lim_remote == 2)
}

function read_xsrc(place_lane : int, place_fiber : int,
                   src : int) -> xlenbits = {
  let kind = xsrc_kind(src);
  let lane = xsrc_lane(src);
  let hand = xsrc_hand(src);
  let dist = xsrc_dist(src);
  if kind == 0 then {
    if lane != place_lane & trace_enabled
    then trace_mark_remote() else ();
    read_ring(lane, hand, dist)
  } else if kind == 1 then
    read_result(dist, place_lane, place_fiber)
  else if kind == 3 then
    get_fiber(lane, dist)
  else {
    if trace_enabled
    then trace_read_special(to_bits64(dist),
                            to_bits64(place_lane),
                            to_bits64(place_fiber))
    else ();
    match dist {
      0 => LR,
      1 => SP,
      2 => {
        if trace_enabled then trace_suppress_fiber() else ();
        get_fiber(place_lane, place_fiber)
      },
      3 => 0x0000000000000000,
      4 => TLS,
      5 => to_bits64(place_lane),
      6 => cur_pc,
      _ => to_bits64(pack_cursor(place_lane, place_fiber))
    }
  }
}

/* Destination validation. dst_lane is the effective hand lane
   (placement lane unless dst_lane_valid). Remote write
   (dst_lane != placement) needs lim_remotewrite = 1, which is
   OFF at the endpoint by ruling; lim_dest = 0 re-imposes the
   current ISA's destination rules. */
function valid_xdst(dst_mode : int, dst_hand : int,
                    dst_lane : int, dst_lane_valid : bool,
                    place_lane : int) -> bool =
  if dst_mode == 0 then
    dst_hand == 0 & not_bool(dst_lane_valid)
  else if dst_mode == 1 then
    dst_hand == 0 & not_bool(dst_lane_valid)
  else if dst_mode == 2 | dst_mode == 3 then
    dst_hand < lim_hands
    & (if dst_hand >= 13 & dst_hand <= 15
       then not_bool(dst_lane_valid)
       else dst_lane < lim_lanes
            & (dst_lane == place_lane | lim_remotewrite == 1)
            & (lim_dest == 1 | not_bool(dst_lane_valid)))
  else if dst_mode == 4 | dst_mode == 5 then
    /* lim_dest = 0 still admits dst_mode 4 spec SP: the current
       ISA has the addsp spec-SP form, so forbidding it would
       price a lowering artifact, not a destination limit. */
    (lim_dest == 1 | (dst_mode == 4 & dst_hand == 1))
    & not_bool(dst_lane_valid)
    & (dst_hand == 0 | dst_hand == 1 | dst_hand == 2
       | dst_hand == 4)
  else false

function write_xdst(place_lane : int, place_fiber : int,
                    dst_mode : int, dst_hand : int,
                    dst_lane : int, value : xlenbits) -> unit = {
  if dst_mode == 1 | dst_mode == 2 | dst_mode == 5
  then set_fiber(place_lane, place_fiber, value) else ();
  if dst_mode == 2 | dst_mode == 3 then {
    if dst_hand >= 13 & dst_hand <= 15
    then phase_write(dst_hand, value)
    else write_ring(dst_lane, dst_hand, value)
  } else if dst_mode == 4 | dst_mode == 5 then {
    if trace_enabled
    then trace_write_special(to_bits64(dst_hand),
                             to_bits64(place_lane),
                             to_bits64(place_fiber))
    else ();
    match dst_hand {
      0 => LR = value,
      1 => SP = value,
      2 => set_fiber(place_lane, place_fiber, value),
      _ => TLS = value
    }
  } else ()
}

/* Trace class: the semantic-equivalent current-ISA class, so
   trace format v1 and the timing model need no new classes. */
function exp_trace_class(lo : bits(64)) -> int =
  match xfield(lo, 0, 8) {
    0 => 21, 1 => 22, 2 => 23, 3 => 23, 4 => 23, 5 => 24,
    6 => 28, 7 => 25, 8 => 16, 9 => 10, 10 => 30, 11 => 26,
    12 => 18, 13 => 19, 14 => 6, 15 => 5, 16 => 11,
    17 => 12, 18 => 9, 19 => 29, 20 => 32, 21 => 31,
    _ => 4
  }

function execute_exp(lo : bits(64), hi : bits(64)) -> unit = {
  nextPC = cur_pc + to_bits64(16);
  let op = xfield(lo, 0, 8);
  let pmode = xfield(lo, 8, 2);
  let lane_f = xfield(lo, 10, 4);
  let fiber_f = xfield(lo, 14, 7);
  let dst_mode = xfield(lo, 21, 3);
  let dst_hand = xfield(lo, 24, 6);
  let dst_lane_f = xfield(lo, 30, 4);
  let dst_lane_valid = xfield(lo, 34, 1) == 1;
  let funct = xfield(lo, 35, 8);
  let src1 = xfield(lo, 43, 20);
  let src2 = xfield(lo, 63, 1) + xfield(hi, 0, 19) * 2;
  let src3 = xfield(hi, 19, 20);
  let tail = xfield(hi, 39, 25);
  let imm32 = xsigned(hi, 32, 32);
  /* Placement (computed, not yet applied). */
  var place_lane : int = cursor_lane();
  var place_fiber : int = cursor_fiber();
  var ok : bool = pmode <= 2;
  if pmode == 1 then {
    place_lane = lane_f;
    place_fiber = fiber_f;
    if lane_f >= lim_lanes | fiber_f >= lim_fibers
    then ok = false else ()
  } else if pmode == 2 then {
    if lane_f != 0 then ok = false else ();
    place_fiber = fmod_int(cursor_fiber() + fiber_f, lim_fibers)
  } else {
    if lane_f != 0 | fiber_f != 0 then ok = false else ()
  };
  let dst_lane = if dst_lane_valid then dst_lane_f
                 else place_lane;
  if not_bool(dst_lane_valid) & dst_lane_f != 0
  then ok = false else ();
  /* Per-op field validation. */
  if op == 0 then {          /* RR int, funct = RR48 table */
    if funct > 20 | not_bool(valid_xsrc(src1, place_lane))
       | not_bool(valid_xsrc(src2, place_lane))
       | tail != 0
       | (funct <= 18 & src3 != 0)
       | (funct >= 19 & not_bool(valid_xsrc(src3, place_lane)))
    then ok = false else ()
  } else if op == 1 then {   /* RI, imm32 */
    if funct > 9 | not_bool(valid_xsrc(src1, place_lane))
       | src2 != 0 | xfield(hi, 19, 13) != 0
    then ok = false else ()
  } else if op == 2 then {   /* FP-ARITH */
    if funct >= 64 | fdiv_int(funct, 8) > 6
       | fmod_int(funct, 8) == 5 | fmod_int(funct, 8) == 6
       | not_bool(valid_xsrc(src1, place_lane))
       | (fdiv_int(funct, 8) == 4 & src2 != 0)
       | (fdiv_int(funct, 8) != 4
          & not_bool(valid_xsrc(src2, place_lane)))
       | src3 != 0 | tail != 0
    then ok = false else ()
  } else if op == 3 then {   /* FP-MISC */
    if funct > 9 | not_bool(valid_xsrc(src1, place_lane))
       | (funct == 9 & src2 != 0)
       | (funct != 9 & not_bool(valid_xsrc(src2, place_lane)))
       | src3 != 0 | tail != 0
    then ok = false else ()
  } else if op == 4 then {   /* FP-CHAIN */
    if funct >= 64 | fdiv_int(funct, 8) > 1
       | fmod_int(funct, 8) == 5 | fmod_int(funct, 8) == 6
       | not_bool(valid_xsrc(src1, place_lane))
       | not_bool(valid_xsrc(src2, place_lane))
       | src3 != 0 | tail != 0
    then ok = false else ()
  } else if op == 5 then {   /* RR3: FMA / SEL */
    if funct > 1 | not_bool(valid_xsrc(src1, place_lane))
       | not_bool(valid_xsrc(src2, place_lane))
       | not_bool(valid_xsrc(src3, place_lane)) | tail != 0
    then ok = false else ()
  } else if op == 6 then {   /* LI imm64 */
    if funct != 0 | src1 != 0 | xfield(lo, 63, 1) != 0
    then ok = false else ()
  } else if op == 7 then {   /* BRCMP, offset32 */
    if funct > 5 | not_bool(valid_xsrc(src1, place_lane))
       | not_bool(valid_xsrc(src2, place_lane))
       | xfield(hi, 19, 13) != 0
    then ok = false else ()
  } else if op == 8 then {   /* BR predicate, offset32 */
    if funct > 1 | not_bool(valid_xsrc(src1, place_lane))
       | src2 != 0 | xfield(hi, 19, 13) != 0
    then ok = false else ()
  } else if op == 9 then {   /* BRS chain, offset32 */
    if funct > 1 | src1 != 0 | src2 != 0
       | xfield(hi, 19, 13) != 0
    then ok = false else ()
  } else if op == 10 then {  /* CALL offset32, funct = link */
    if funct > 1 | src1 != 0 | src2 != 0
       | xfield(hi, 19, 13) != 0 | dst_mode != 0
    then ok = false else ()
  } else if op == 11 then {  /* JMP/CALLX src1 + offset32 */
    if funct > 1 | not_bool(valid_xsrc(src1, place_lane))
       | src2 != 0 | xfield(hi, 19, 13) != 0 | dst_mode != 0
    then ok = false else ()
  } else if op == 12 then {  /* LDOP descriptor block */
    let mode = xfield(hi, 21, 2);
    let kind = xfield(hi, 23, 2);
    let stream = xfield(hi, 25, 5);
    let dep = xfield(hi, 30, 8);
    let reuse = xfield(hi, 38, 1);
    let offset = xsigned(hi, 39, 16);
    if pmode != 0 | dst_mode != 0 | funct != 0 | src1 != 0
       | src2 != 0 | xfield(hi, 55, 9) != 0
       | stream > lim_stream
       | (kind == 3 & mode != 0)
       | ((mode == 0 | mode == 1) & dep != 0)
       | (mode == 2 & dep > lim_dep)
       | (mode == 3 & (dep >= 64 | dep >= lim_alias))
       | (reuse == 0 & offset != 0)
       | offset < 0 - lim_offset | offset >= lim_offset
    then ok = false else ()
  } else if op == 13 then {  /* STOP descriptor block */
    let class_id = xfield(hi, 21, 6);
    let link = xfield(hi, 27, 8);
    let reuse = xfield(hi, 35, 1);
    let offset = xsigned(hi, 36, 16);
    if pmode != 0 | dst_mode != 0 | funct != 0 | src1 != 0
       | src2 != 0 | xfield(hi, 52, 12) != 0
       | class_id >= lim_alias | link > lim_link
       | (reuse == 0 & offset != 0)
       | offset < 0 - lim_offset | offset >= lim_offset
    then ok = false else ()
  } else if op == 14 then {  /* PAD: lane_f = target lane */
    if pmode != 0 | fiber_f != 0 | dst_mode != 0 | funct != 0
       | src1 != 0 | src2 != 0 | src3 != 0
       | xfield(hi, 47, 17) != 0
       | dst_hand >= lim_hands | dst_hand == 15
       | (dst_hand >= 13 & lane_f != 0)
       | (dst_hand < 13 & lane_f >= lim_lanes)
    then ok = false else ()
  } else if op == 15 then {  /* SETF */
    if pmode != 1 | dst_mode != 0 | funct != 0 | src1 != 0
       | src2 != 0 | src3 != 0 | tail != 0
    then ok = false else ()
  } else if op == 16 then {  /* TAP */
    if funct != 0 | not_bool(valid_xsrc(src1, place_lane))
       | src2 != 0 | src3 != 0 | tail != 0 | dst_mode == 0
    then ok = false else ()
  } else if op == 17 then {  /* RDSPEC */
    if funct < 4 | funct > 7 | src1 != 0 | src2 != 0
       | src3 != 0 | tail != 0
    then ok = false else ()
  } else if op == 18 then {  /* CHAIN imm32 */
    if funct > 7 | src1 != 0 | src2 != 0
       | xfield(hi, 19, 13) != 0
    then ok = false else ()
  } else if op == 19 then {  /* PFCONF */
    let stream = xfield(hi, 39, 5);
    let form = xfield(hi, 44, 2);
    if funct != 0 | dst_mode != 0
       | not_bool(valid_xsrc(src1, place_lane))
       | xfield(lo, 63, 1) != 0 | stream == 0
       | stream > lim_stream | form >= 2
       | xfield(hi, 63, 1) != 0
    then ok = false else ()
  } else if op == 20 then {  /* LDESC */
    let n = xfield(hi, 39, 5) + 1;
    if funct != 0 | dst_mode != 0
       | not_bool(valid_xsrc(src1, place_lane))
       | src2 != 0 | src3 != 0 | xfield(hi, 44, 20) != 0
       | n > lim_stream | n > 29
    then ok = false else ()
  } else if op == 21 then {  /* SYS, funct = sysop */
    let n = xfield(hi, 39, 8);
    if funct > 26 | funct == 2 | src2 != 0 | src3 != 0
       | xfield(hi, 51, 13) != 0
       | ((funct == 3 | funct == 5 | funct == 25 | funct == 26)
          & not_bool(valid_xsrc(src1, place_lane)))
       | (not_bool(funct == 3 | funct == 5 | funct == 25
                   | funct == 26) & src1 != 0)
       | (funct == 4 & dst_mode == 0)
       | (funct != 4 & dst_mode != 0)
       | ((funct == 22 | funct == 23)
          & (n == 0 | n > lim_stream + 1 | pmode != 0
             | xfield(hi, 47, 4) != 0))
       | (funct == 24 & pmode != 0)
       | (funct != 4 & funct != 5 & xfield(hi, 39, 12) != 0
          & funct != 22 & funct != 23)
    then ok = false else ()
  } else ok = false;
  if op != 14
     & not_bool(valid_xdst(dst_mode, dst_hand, dst_lane,
                           dst_lane_valid, place_lane))
  then ok = false else ();
  if not_bool(ok) then
    raise_trap(0, 0x0000000000000000, cur_pc)
  else {
    if pmode != 0
    then cursor = place_lane * 128 + place_fiber else ();
    if op == 0 then {
      let chain = get_fiber(place_lane, place_fiber);
      let a = read_xsrc(place_lane, place_fiber, src1);
      let b = read_xsrc(place_lane, place_fiber, src2);
      let result =
        if funct >= 10 & funct <= 17 then alu_m(funct, a, b)
        else if funct == 19 then {
          let c = read_xsrc(place_lane, place_fiber, src3);
          if a != 0x0000000000000000 then b else c
        } else if funct == 20 then {
          let c = read_xsrc(place_lane, place_fiber, src3);
          to_bits64(unsigned(a) * unsigned(b)) + c
        } else alu_rr(funct, a, b, chain);
      write_xdst(place_lane, place_fiber, dst_mode, dst_hand,
                 dst_lane, result)
    } else if op == 1 then {
      let chain = get_fiber(place_lane, place_fiber);
      let a = read_xsrc(place_lane, place_fiber, src1);
      let ri_op : int = match funct {
        0 => 11, 1 => 12, 2 => 13, 3 => 14, 4 => 16,
        5 => 17, 6 => 18, 7 => 19, 8 => 20, _ => 22
      };
      write_xdst(place_lane, place_fiber, dst_mode, dst_hand,
                 dst_lane,
                 alu_ri(ri_op, a, to_bits64(imm32),
                        to_bits64(fmod_int(imm32, 4294967296)),
                        fmod_int(imm32, 64), chain))
    } else if op == 2 | op == 3 | op == 4 then {
      let chain = get_fiber(place_lane, place_fiber);
      let a = read_xsrc(place_lane, place_fiber, src1);
      let need_b : bool = if op == 2 then not_bool(fdiv_int(funct, 8) == 4)
                   else if op == 3 then not_bool(funct == 9) else true;
      let b = if need_b
              then read_xsrc(place_lane, place_fiber, src2)
              else 0x0000000000000000;
      let result =
        if op == 2 then
          fp_arith(fdiv_int(funct, 8),
                   get_slice_int(3, funct, 0), a, b)
        else if op == 3 then fp_misc(funct, a, b)
        else fp_chain(fdiv_int(funct, 8),
                      get_slice_int(3, funct, 0), a, b, chain);
      write_xdst(place_lane, place_fiber, dst_mode, dst_hand,
                 dst_lane, result)
    } else if op == 5 then {
      let a = read_xsrc(place_lane, place_fiber, src1);
      let b = read_xsrc(place_lane, place_fiber, src2);
      let c = read_xsrc(place_lane, place_fiber, src3);
      let result = if funct == 0 then fp_fma_rr3(a, b, c)
                   else if a != 0x0000000000000000 then b
                   else c;
      write_xdst(place_lane, place_fiber, dst_mode, dst_hand,
                 dst_lane, result)
    } else if op == 6 then
      write_xdst(place_lane, place_fiber, dst_mode, dst_hand,
                 dst_lane, hi)
    else if op == 7 then {
      let a = read_xsrc(place_lane, place_fiber, src1);
      let b = read_xsrc(place_lane, place_fiber, src2);
      let taken : bool = match funct {
        0 => a == b, 1 => a != b,
        2 => signed(a) < signed(b),
        3 => signed(b) <= signed(a),
        4 => unsigned(a) < unsigned(b),
        _ => unsigned(b) <= unsigned(a)
      };
      if taken then nextPC = cur_pc + to_bits64(imm32) else ()
    } else if op == 8 then {
      let v = read_xsrc(place_lane, place_fiber, src1);
      if (v != 0x0000000000000000) == (funct == 1)
      then nextPC = cur_pc + to_bits64(imm32) else ()
    } else if op == 9 then {
      let chain = get_fiber(place_lane, place_fiber);
      if (chain != 0x0000000000000000) == (funct == 1)
      then nextPC = cur_pc + to_bits64(imm32) else ()
    } else if op == 10 then {
      if funct == 1 then {
        if trace_enabled
        then trace_write_special(to_bits64(0),
                                 to_bits64(place_lane),
                                 to_bits64(place_fiber))
        else ();
        LR = cur_pc + to_bits64(16)
      } else ();
      nextPC = cur_pc + to_bits64(imm32)
    } else if op == 11 then {
      let target = read_xsrc(place_lane, place_fiber, src1)
                   + to_bits64(imm32);
      if funct == 1 then {
        if trace_enabled
        then trace_write_special(to_bits64(0),
                                 to_bits64(place_lane),
                                 to_bits64(place_fiber))
        else ();
        LR = cur_pc + to_bits64(16)
      } else ();
      nextPC = target
    } else if op == 12 then
      alloc_load(get_slice_int(2, xfield(hi, 19, 2), 0),
                 get_slice_int(2, xfield(hi, 21, 2), 0),
                 get_slice_int(5, xfield(hi, 25, 5), 0),
                 get_slice_int(2, xfield(hi, 23, 2), 0),
                 get_slice_int(8, xfield(hi, 30, 8), 0),
                 xfield(hi, 38, 1) == 1, xsigned(hi, 39, 16))
    else if op == 13 then
      alloc_store(get_slice_int(2, xfield(hi, 19, 2), 0),
                  get_slice_int(6, xfield(hi, 21, 6), 0),
                  xfield(hi, 27, 8),
                  xfield(hi, 35, 1) == 1, xsigned(hi, 36, 16))
    else if op == 14 then {
      let cnt = xfield(hi, 39, 8);
      if trace_enabled
      then trace_note_pad(to_bits64(dst_hand), to_bits64(cnt))
      else ();
      if dst_hand == 13 then alloc_pad_loads(cnt)
      else if dst_hand == 14 then alloc_pad_stores(cnt)
      else pad_ring(lane_f, dst_hand, cnt)
    } else if op == 15 then
      ()   /* SETF: cursor already re-based above */
    else if op == 16 then {
      let v = read_xsrc(place_lane, place_fiber, src1);
      write_xdst(place_lane, place_fiber, dst_mode, dst_hand,
                 dst_lane, v)
    } else if op == 17 then {
      if trace_enabled
      then trace_read_special(to_bits64(funct),
                              to_bits64(place_lane),
                              to_bits64(place_fiber))
      else ();
      let value : xlenbits = match funct {
        4 => TLS,
        5 => to_bits64(place_lane),
        6 => cur_pc,
        _ => to_bits64(pack_cursor(place_lane, place_fiber))
      };
      write_xdst(place_lane, place_fiber, dst_mode, dst_hand,
                 dst_lane, value)
    } else if op == 18 then {
      let chain = get_fiber(place_lane, place_fiber);
      let simm = to_bits64(imm32);
      let zimm = to_bits64(fmod_int(imm32, 4294967296));
      let sh = fmod_int(imm32, 64);
      let result : xlenbits = match funct {
        0 => chain + simm,
        1 => sub_bits(chain, simm),
        2 => chain & zimm,
        3 => chain | zimm,
        4 => xor_vec(chain, zimm),
        5 => sail_shiftleft(chain, sh),
        6 => sail_shiftright(chain, sh),
        _ => sail_arith_shiftright(chain, sh)
      };
      write_xdst(place_lane, place_fiber, dst_mode, dst_hand,
                 dst_lane, result)
    } else if op == 19 then {
      check_pf_configured("PFCONF");
      let base = read_xsrc(place_lane, place_fiber, src1);
      configure_stream(get_slice_int(5, xfield(hi, 39, 5), 0),
                       base, xsigned(hi, 0, 32),
                       get_slice_int(2, xfield(hi, 44, 2), 0),
                       xfield(hi, 47, 16),
                       xfield(hi, 46, 1) == 1)
    } else if op == 20 then {
      /* LDESC: templates follow the 16-byte header. */
      let n = xfield(hi, 39, 5) + 1;
      var bad : bool = false;
      var i : int = 0;
      while i < n {
        let t = mem_read64(cur_pc + to_bits64(16 + 8 * i));
        if t[0] == 0b1 & unsigned(t[3 .. 2]) >= 2
        then bad = true else ();
        i = i + 1
      };
      if bad then raise_trap(0, 0x0000000000000000, cur_pc)
      else if desc_stack_overflow(n)
      then raise_trap(5, sub_bits(pfsp, to_bits64(n * 16)),
                      cur_pc)
      else {
        cur_len = 16 + 8 * n;
        nextPC = cur_pc + to_bits64(cur_len);
        let group_base = read_xsrc(place_lane, place_fiber, src1);
        let _ = push_window(n);
        var j : int = 0;
        while j < n {
          let idx = j;
          assert (0 <= idx & idx < 31);
          let t = mem_read64(cur_pc + to_bits64(16 + 8 * j));
          if t[0] == 0b1 then {
            let off : xlenbits = sign_extend(t[63 .. 32]);
            stream_window[idx] = struct {
              valid = true, form = t[3 .. 2],
              base = group_base + off,
              stride = signed(t[19 .. 4]),
              count = unsigned(t[31 .. 20]),
              intent = t[1] == 0b1,
              gran = 0b00, gran_valid = false, watermark = 0
            };
            if trace_enabled
            then trace_stream_template(
              to_bits64(idx + 1), true, group_base + off,
              zero_extend(t[19 .. 4]), zero_extend(t[3 .. 2]),
              zero_extend(t[31 .. 20]), t[1] == 0b1,
              to_bits64(place_lane), to_bits64(place_fiber))
            else ()
          } else {
            stream_window[idx] = default_stream_desc();
            if trace_enabled
            then trace_stream_template(
              to_bits64(idx + 1), false,
              0x0000000000000000, to_bits64(0), to_bits64(0),
              to_bits64(0), false,
              to_bits64(place_lane), to_bits64(place_fiber))
            else ()
          };
          j = j + 1
        };
        writeback_window()
      }
    } else if op == 21 then {
      /* SYS: trace aux carries the current-ISA sysop number. */
      let n = xfield(hi, 39, 8);
      let aux_sysop : int = match funct {
        0 => 0, 1 => 1, 3 => 3, 4 => 4, 5 => 5,
        22 => 5 + n, 23 => 13 + n, 24 => 22,
        25 => 23, _ => 24
      };
      if trace_enabled
      then trace_note_aux(to_bits64(aux_sysop)) else ();
      if funct == 0 then {
        if drain_memory() then () else handle_ecall()
      } else if funct == 1 then handle_ebreak()
      else if funct == 24 then {
        nextPC = tepc;
        tret_cursor()
      } else if funct == 22 then {
        let _ = push_window(n); ()
      } else if funct == 23 then pop_window(n)
      else if funct == 3 | funct == 25 | funct == 26 then {
        let v = read_xsrc(place_lane, place_fiber, src1);
        let spec_id : int = if funct == 3 then 4
                      else if funct == 25 then 1 else 0;
        if trace_enabled
        then trace_write_special(to_bits64(spec_id),
                                 to_bits64(place_lane),
                                 to_bits64(place_fiber))
        else ();
        if funct == 3 then TLS = v
        else if funct == 25 then SP = v
        else LR = v
      } else if funct == 4 then {
        if trace_enabled
        then trace_note_csr(to_bits64(xfield(hi, 39, 12)), false,
                            to_bits64(place_lane),
                            to_bits64(place_fiber))
        else ();
        let (legal, value) = csr_read(xfield(hi, 39, 12));
        if legal
        then write_xdst(place_lane, place_fiber, dst_mode,
                        dst_hand, dst_lane, value)
        else raise_trap(0, 0x0000000000000000, cur_pc)
      } else {
        let v = read_xsrc(place_lane, place_fiber, src1);
        if trace_enabled
        then trace_note_csr(to_bits64(xfield(hi, 39, 12)), true,
                            to_bits64(place_lane),
                            to_bits64(place_fiber))
        else ();
        if csr_write(xfield(hi, 39, 12), v)
        then ()
        else raise_trap(0, 0x0000000000000000, cur_pc)
      }
    } else ()
  }
}
