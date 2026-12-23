/* Execute: every defined encoding end-to-end; reserved encodings
   (FENCE included, ambiguity ruling 30) trap as illegal
   instructions via ILLEGAL / the SYS64 sysop-2 arm. No stubs:
   the match below is exhaustive over the AST with no wildcard.
   Implemented: CHAIN, RR32/RI32 integer ALU, RR48/RI48 integer
   ALU incl. the M extension and SEL.C/SELI, FP48 (FP-ARITH/
   FP-MISC/FP-CHAIN) and RR3 FMA/SEL via Berkeley SoftFloat
   (fp.sail), BR.CMP, CALL.X, SETF, PAD (incl. PAD 13/14 null
   entries), BR.S, BR32, CALL32, JMP48, LI48, LI64, TAP.S
   (incl. phase writes), RDSPEC, ECALL/EBREAK, TRET,
   RDCSR/WRCSR, SETTLS/SETSP/SETLR, memory descriptors
   LDOP16/LDOP.X/STOP16/STOP.X with phase writes and contract
   resolution, and PFCONF/LDESC/PUSH/POP stream-descriptor
   stack semantics (memory.sail). */

function place_delta(delta : int) -> (int, int) = {
  let lane = cursor_lane();
  let fiber = fmod_int(cursor_fiber() + delta, lim_fibers);
  cursor = lane * 128 + fiber;
  (lane, fiber)
}

function place_abs(absfiber : bits(8)) -> (int, int) = {
  let lane = unsigned(absfiber[7 .. 5]);
  let fiber = unsigned(absfiber[4 .. 0]);
  cursor = lane * 128 + fiber;
  (lane, fiber)
}

/* RR32 operation semantics follow RV64I (S7.1); SEL is the
   chain-predicate select. */
function alu_rr(op : int, a : xlenbits, b : xlenbits, chain : xlenbits) -> xlenbits = {
  let sh = unsigned(b[5 .. 0]);
  match op {
    0 => a + b,
    1 => sub_bits(a, b),
    2 => a & b,
    3 => a | b,
    4 => xor_vec(a, b),
    5 => sail_shiftleft(a, sh),
    6 => sail_shiftright(a, sh),
    7 => sail_arith_shiftright(a, sh),
    8 => bool_to_bits(signed(a) < signed(b)),
    9 => bool_to_bits(unsigned(a) < unsigned(b)),
    _ => if chain != 0x0000000000000000 then a else b   /* SEL */
  }
}

/* M extension (RR48 funct 0x0A-0x11), RV64M semantics (S7.1):
   truncating division, remainder takes the dividend's sign,
   DIV/DIVU by zero yield all-ones, REM/REMU by zero yield the
   dividend, INT_MIN / -1 yields INT_MIN with remainder 0. There
   are no word (W) forms. High-half products are the arithmetic
   (floor) quotient of the full product by 2^64. */
function alu_m(funct : int, a : xlenbits, b : xlenbits) -> xlenbits = {
  let sa = signed(a);
  let sb = signed(b);
  let ua = unsigned(a);
  let ub = unsigned(b);
  match funct {
    10 => to_bits64(sa * sb),                                  /* MUL */
    11 => to_bits64(fdiv_int(sa * sb, 18446744073709551616)),  /* MULH */
    12 => to_bits64(fdiv_int(ua * ub, 18446744073709551616)),  /* MULHU */
    13 => to_bits64(fdiv_int(sa * ub, 18446744073709551616)),  /* MULHSU */
    14 => if sb == 0 then 0xFFFFFFFFFFFFFFFF                   /* DIV */
          else if sa == -9223372036854775808 & sb == -1 then a
          else to_bits64(tdiv_int(sa, sb)),
    15 => if ub == 0 then 0xFFFFFFFFFFFFFFFF                   /* DIVU */
          else to_bits64(fdiv_int(ua, ub)),
    16 => if sb == 0 then a                                    /* REM */
          else if sa == -9223372036854775808 & sb == -1
          then 0x0000000000000000
          else to_bits64(sa - tdiv_int(sa, sb) * sb),
    _  => if ub == 0 then a                                    /* REMU */
          else to_bits64(ua - fdiv_int(ua, ub) * ub)
  }
}

/* RI32/RI48 shared core: op uses the RI32 opcode numbering
   (RI48 op6 0x08-0x11 maps onto it at the call site); imm
   readings per S1.5 (sign-extended for ADDI/SLTI/SLTIU/SELI,
   zero-extended for logic, imm[5:0] for shifts), precomputed by
   the caller at the format's immediate width. */
function alu_ri(op : int, a : xlenbits, simm : xlenbits,
                zimm : xlenbits, sh : int, chain : xlenbits) -> xlenbits =
  match op {
    11 => a + simm,
    12 => a & zimm,
    13 => a | zimm,
    14 => xor_vec(a, zimm),
    16 => sail_shiftleft(a, sh),
    17 => sail_shiftright(a, sh),
    18 => sail_arith_shiftright(a, sh),
    19 => bool_to_bits(signed(a) < signed(simm)),
    20 => bool_to_bits(unsigned(a) < unsigned(simm)),
    _    => if chain != 0x0000000000000000 then a else simm   /* SELI */
  }

function chain_alu(funct : int, chain : xlenbits, imm : bits(5)) -> xlenbits = {
  let simm : xlenbits = sign_extend(imm);
  let zimm : xlenbits = zero_extend(imm);
  let sh = unsigned(imm);
  match funct {
    0 => chain + simm,
    1 => sub_bits(chain, simm),
    2 => chain & zimm,
    3 => chain | zimm,
    4 => xor_vec(chain, zimm),
    5 => sail_shiftleft(chain, sh),
    6 => sail_shiftright(chain, sh),
    _ => sail_arith_shiftright(chain, sh)
  }
}

/* CSR access (S7.9). Returns (legal, value) / legal; illegal CSR
   access traps as illegal instruction in execute (S10 item 16). */
function csr_read(addr : int) -> (bool, xlenbits) =
  match addr {
    1 => (true, zero_extend(fflags)),
    2 => (true, zero_extend(frm)),
    3 => (true, zero_extend(frm @ fflags)),
    3072 => (true, csr_cycle),
    3073 => (true, csr_time),
    3074 => (true, csr_instret),
    1984 => (true, pfsp),
    1985 => (true, pflimit),
    1986 => (true, tcause),
    1987 => (true, tfaddr),
    1988 => (true, tepc),
    1989 => (true, tvec),
    1990 => (true, tcursor),
    _     => (false, 0x0000000000000000)
  }

function csr_write(addr : int, value : xlenbits) -> bool =
  match addr {
    1 => { fflags = value[4 .. 0]; true },
    2 => if unsigned(value[2 .. 0]) <= 4
             then { frm = value[2 .. 0]; true } else false,
    3 => if unsigned(value[7 .. 5]) <= 4
             then { fflags = value[4 .. 0]; frm = value[7 .. 5]; true }
             else false,
    /* Writing pfsp refills the descriptor window from stack
       memory at the new pfsp (S7.10), with no writeback of the
       old window and even when the value is unchanged: the
       context-restore half of the writeback protocol. */
    1984 => if value[3 .. 0] == 0b0000
             then { pfsp = value; refill_window(); true }
             else false,
    1985 => if value[3 .. 0] == 0b0000
             then { pflimit = value; true } else false,
    1986 => { tcause = zero_extend(value[7 .. 0]); true },
    1987 => { tfaddr = value; true },
    1988 => { tepc = value; true },
    1989 => { tvec = value; true },
    1990 => { tcursor = if exp_mode then zero_extend(value[15 .. 0])
                         else zero_extend(value[7 .. 0]); true },
    _     => false   /* read-only counters and undefined CSRs */
  }

/* SYS16/SYS32 sysops (S2.8/S3.6): ECALL/EBREAK/TRET plus
   PUSH n (sysop 6-13, n = sysop - 5) and POP n (sysop 14-21,
   n = sysop - 13) shifting the stream-descriptor window
   (S7.10). PUSH/POP are fiber-less and do not move the cursor;
   PUSH overflow traps cause 5 with no state change. Decode has
   already rejected every other sysop here. */
/* Trace class ids (trace.h enum dgtr_class), from the AST. */
function trace_class(instr : ast) -> int =
  match instr {
    ILLEGAL() => 4, SETF(_) => 5, PAD(_, _) => 6,
    LDOP16(_, _, _, _) => 7, STOP16(_, _, _) => 8,
    CHAIN(_, _, _) => 9, BRS(_, _, _) => 10, TAPS(_, _) => 11,
    RDSPEC(_, _) => 12, SYS16(_) => 13,
    RR32(_, _, _, _, _) => 14, RI32(_, _, _, _, _) => 15,
    BR32(_, _, _) => 16, CALL32(_) => 17,
    LDOPX(_, _, _, _, _, _, _) => 18,
    STOPX(_, _, _, _, _) => 19, SYS32(_) => 20,
    RR48(_, _, _, _, _) => 21, RI48(_, _, _, _, _) => 22,
    FP48(_, _, _, _, _, _) => 23, RR3(_, _, _, _, _, _) => 24,
    BRCMP(_, _, _, _, _) => 25, JMP48(_, _, _) => 26,
    LI48(_, _, _) => 27, LI64(_, _, _) => 28,
    PFCONF(_, _, _, _, _, _, _) => 29,
    CALLX(_, _, _, _) => 30, SYS64(_, _, _, _) => 31,
    LDESC(_, _, _) => 32,
    _ => 4   /* future AST clause: ILLEGAL */
  }

function execute_sys(sysop : int) -> unit = {
  if trace_enabled then trace_note_aux(to_bits64(sysop)) else ();
  if sysop == 0 then {
    if drain_memory() then () else handle_ecall()
  }
  else if sysop == 1 then handle_ebreak()
  else if sysop == 22 then {
    nextPC = tepc;
    tret_cursor()
  }
  else if 6 <= sysop & sysop <= 13 then {
    let _ = push_window(sysop - 5);
    ()
  }
  else pop_window(sysop - 13)
}

function execute(instr : ast) -> unit = {
  nextPC = cur_pc + to_bits64(cur_len);
  match instr {
    ILLEGAL() => raise_trap(0, 0x0000000000000000, cur_pc),
    SETF(absfiber) => { let _ = place_abs(absfiber); () },
    PAD(hand, n) => {
      let h = unsigned(hand);
      let cnt = unsigned(n);
      if trace_enabled
      then trace_note_pad(to_bits64(h), to_bits64(cnt)) else ();
      if h < 13 then pad_ring(cursor_lane(), h, cnt)
      else if h == 13 then alloc_pad_loads(cnt)
      else alloc_pad_stores(cnt)   /* hand 14; 15 is decode-illegal */
    },
    CHAIN(delta, funct, imm) => {
      let (lane, fiber) = place_delta(unsigned(delta));
      set_fiber(lane, fiber,
                chain_alu(unsigned(funct), get_fiber(lane, fiber), imm))
    },
    BRS(nz, delta, offset) => {
      let (lane, fiber) = place_delta(unsigned(delta));
      let chain = get_fiber(lane, fiber);
      if (chain != 0x0000000000000000) == nz
      then nextPC = cur_pc + to_bits64(signed(offset) * 2)
      else ()
    },
    TAPS(delta, hand) => {
      let (lane, fiber) = place_delta(unsigned(delta));
      if unsigned(hand) >= 13
      then phase_write(unsigned(hand), get_fiber(lane, fiber))
      else write_ring(lane, unsigned(hand),
                      get_fiber(lane, fiber))
    },
    RDSPEC(delta, spec) => {
      let (lane, fiber) = place_delta(unsigned(delta));
      if trace_enabled
      then trace_read_special(to_bits64(4 + unsigned(spec)),
                              to_bits64(lane), to_bits64(fiber))
      else ();
      let value : xlenbits = match unsigned(spec) {
        0 => TLS,
        1 => to_bits64(lane),
        2 => cur_pc,
        _ => to_bits64(pack_cursor(lane, fiber)) /* RDCURSOR */
      };
      set_fiber(lane, fiber, value)
    },
    SYS16(sysop) => execute_sys(unsigned(sysop)),
    SYS32(sysop) => execute_sys(unsigned(sysop)),
    RR32(op, delta, dst, src1, src2) => {
      let (lane, fiber) = place_delta(unsigned(delta));
      let chain = get_fiber(lane, fiber);
      let a = read_src(lane, fiber, src1);
      let b = read_src_short(lane, fiber, src2);
      write_dst(lane, fiber, dst, alu_rr(unsigned(op), a, b, chain))
    },
    RI32(op, delta, dst, src1, imm) => {
      let (lane, fiber) = place_delta(unsigned(delta));
      let chain = get_fiber(lane, fiber);
      let a = read_src(lane, fiber, src1);
      let simm : xlenbits = sign_extend(imm);
      let zimm : xlenbits = zero_extend(imm);
      write_dst(lane, fiber, dst,
                alu_ri(unsigned(op), a, simm, zimm,
                       unsigned(imm[5 .. 0]), chain))
    },
    RR48(absfiber, dst, src1, src2, funct) => {
      /* Absolute placement; sources and the SEL.C chain value are
         read before the destination write (ruling 21). funct
         0x00-0x09 share the RR32 numbering, 0x0A-0x11 are M,
         0x12 is SEL.C (alu_rr's default arm). Decode bounds
         funct <= 0x12. */
      let (lane, fiber) = place_abs(absfiber);
      let chain = get_fiber(lane, fiber);
      let a = read_src(lane, fiber, src1);
      let b = read_src(lane, fiber, src2);
      let f = unsigned(funct);
      let result = if 10 <= f & f <= 17 then alu_m(f, a, b)
                   else alu_rr(f, a, b, chain);
      write_dst(lane, fiber, dst, result)
    },
    RI48(op, absfiber, dst, src1, imm) => {
      /* op6 0x08-0x11 (ADDI..SELI) maps onto the RI32 opcode
         numbering 11,12,13,14,16,17,18,19,20,22. ADDI with the
         SPEC/SP destination is the stack-adjust class (S7.2);
         write_dst handles it. */
      let (lane, fiber) = place_abs(absfiber);
      let chain = get_fiber(lane, fiber);
      let a = read_src(lane, fiber, src1);
      let simm : xlenbits = sign_extend(imm);
      let zimm : xlenbits = zero_extend(imm);
      let ri_op : int = match unsigned(op) {
        8 => 11, 9 => 12, 10 => 13, 11 => 14, 12 => 16,
        13 => 17, 14 => 18, 15 => 19, 16 => 20, _ => 22
      };
      write_dst(lane, fiber, dst,
                alu_ri(ri_op, a, simm, zimm,
                       unsigned(imm[5 .. 0]), chain))
    },
    BRCMP(op, delta, src1, src2, offset) => {
      /* Fiber-bearing via delta (S4.5): placement is cursor +
         delta and the cursor re-bases whether or not the branch
         is taken. Condition in op6 0x18-0x1D (S6.3). */
      let (lane, fiber) = place_delta(unsigned(delta));
      let a = read_src(lane, fiber, src1);
      let b = read_src(lane, fiber, src2);
      let taken : bool = match unsigned(op) {
        24 => a == b,                          /* BEQ */
        25 => a != b,                          /* BNE */
        26 => signed(a) < signed(b),           /* BLT */
        27 => signed(b) <= signed(a),          /* BGE */
        28 => unsigned(a) < unsigned(b),       /* BLTU */
        _  => unsigned(b) <= unsigned(a)       /* BGEU */
      };
      if taken
      then nextPC = cur_pc + to_bits64(signed(offset) * 2)
      else ()
    },
    CALLX(absfiber, link, src, offset) => {
      /* Fiber-bearing absolute form (S5.3): the target operand
         reads in the named fiber, before the link write, so
         src = LR names the pre-instruction LR (ruling 21). */
      let (lane, fiber) = place_abs(absfiber);
      let target = read_src(lane, fiber, src) + sign_extend(offset);
      if link == 0b1 then {
        if trace_enabled
        then trace_write_special(to_bits64(0), to_bits64(lane),
                                 to_bits64(fiber))
        else ();
        LR = cur_pc + 0x0000000000000008
      } else ();
      nextPC = target
    },
    BR32(nz, pred, offset) => {
      /* Fiber-less source context = cursor lane/fiber (ruling 5). */
      let v = read_src(cursor_lane(), cursor_fiber(), pred);
      if (v != 0x0000000000000000) == nz
      then nextPC = cur_pc + to_bits64(signed(offset) * 2)
      else ()
    },
    CALL32(offset) => {
      if trace_enabled
      then trace_write_special(to_bits64(0),
                               to_bits64(cursor_lane()),
                               to_bits64(cursor_fiber()))
      else ();
      LR = cur_pc + 0x0000000000000004;
      nextPC = cur_pc + to_bits64(signed(offset) * 2)
    },
    JMP48(link, src, offset) => {
      /* Target read before the link write (ruling 21). */
      let target = read_src(cursor_lane(), cursor_fiber(), src)
                   + sign_extend(offset);
      if link == 0b1 then {
        if trace_enabled
        then trace_write_special(to_bits64(0),
                                 to_bits64(cursor_lane()),
                                 to_bits64(cursor_fiber()))
        else ();
        LR = cur_pc + 0x0000000000000006
      } else ();
      nextPC = target
    },
    LI48(absfiber, dst, imm) => {
      let (lane, fiber) = place_abs(absfiber);
      let value : xlenbits = sign_extend(imm);
      write_dst(lane, fiber, dst, value)
    },
    LI64(absfiber, dst, imm) => {
      let (lane, fiber) = place_abs(absfiber);
      let value : xlenbits = sign_extend(imm);
      write_dst(lane, fiber, dst, value)
    },
    SYS64(sysop, absfiber, src1, csr) => {
      let op = unsigned(sysop);
      if trace_enabled then trace_note_aux(to_bits64(op)) else ();
      if op == 0 then {
        if drain_memory() then () else handle_ecall()
      }
      else if op == 1 then handle_ebreak()
      else if op == 22 then {
        nextPC = tepc;
        tret_cursor()
      } else if op == 3 then {
        let v = read_src(cursor_lane(), cursor_fiber(), src1);
        if trace_enabled
        then trace_write_special(to_bits64(4),
                                 to_bits64(cursor_lane()),
                                 to_bits64(cursor_fiber()))
        else ();
        TLS = v
      } else if op == 23 then {
        let v = read_src(cursor_lane(), cursor_fiber(), src1);
        if trace_enabled
        then trace_write_special(to_bits64(1),
                                 to_bits64(cursor_lane()),
                                 to_bits64(cursor_fiber()))
        else ();
        SP = v
      } else if op == 24 then {
        let v = read_src(cursor_lane(), cursor_fiber(), src1);
        if trace_enabled
        then trace_write_special(to_bits64(0),
                                 to_bits64(cursor_lane()),
                                 to_bits64(cursor_fiber()))
        else ();
        LR = v
      } else if op == 4 then {
        let (lane, fiber) = place_abs(absfiber);
        if trace_enabled
        then trace_note_csr(zero_extend(csr), false,
                            to_bits64(lane), to_bits64(fiber))
        else ();
        let (legal, value) = csr_read(unsigned(csr));
        if legal
        then set_fiber(lane, fiber, value)
        else raise_trap(0, 0x0000000000000000, cur_pc)
      } else if op == 5 then {
        let (lane, fiber) = place_abs(absfiber);
        let value = read_src(lane, fiber, src1);
        if trace_enabled
        then trace_note_csr(zero_extend(csr), true,
                            to_bits64(lane), to_bits64(fiber))
        else ();
        if csr_write(unsigned(csr), value)
        then ()
        else raise_trap(0, 0x0000000000000000, cur_pc)
      } else raise_trap(0, 0x0000000000000000, cur_pc)
      /* sysop 2 = FENCE: reserved in v1, illegal-instruction
         trap, no state change (O5, ambiguity ruling 30).
         Decode has rejected every other unhandled sysop. */
    },
    LDOP16(size, mode, stream, kind) =>
      alloc_load(size, mode, 0b00 @ stream, kind, 0b00000000, false, 0),
    STOP16(size, link, class_id) =>
      alloc_store(size, 0b00 @ class_id, unsigned(link), false, 0),
    LDOPX(size, mode, stream, kind, dep, reuse, offset) =>
      alloc_load(size, mode, 0b00 @ stream, kind, 0b00 @ dep, reuse == 0b1,
                 signed(offset)),
    STOPX(size, class_id, dep, reuse, offset) =>
      alloc_store(size, 0b00 @ class_id, unsigned(dep), reuse == 0b1,
                  signed(offset)),
    FP48(op, absfiber, dst, src1, src2, funct) => {
      /* Absolute placement; sources and the chain value are read
         before the destination write (ruling 21). op6 0x02
         FP-ARITH and 0x13 FP-CHAIN carry funct = {fop, rm};
         op6 0x03 FP-MISC carries funct = fop. Decode has
         bounded fop/rm and the MBZ src2 fields. */
      let (lane, fiber) = place_abs(absfiber);
      let chain = get_fiber(lane, fiber);
      let a = read_src(lane, fiber, src1);
      /* The MBZ src2 fields (FSQRT, FMV.D) are not operands and
         must not be read. */
      let need_b = if unsigned(op) == 2
                   then funct[5 .. 3] != 0b100
                   else if unsigned(op) == 3
                   then unsigned(funct) != 9
                   else true;
      let b = if need_b then read_src(lane, fiber, src2)
              else 0x0000000000000000;
      let result = if unsigned(op) == 2
                   then fp_arith(unsigned(funct[5 .. 3]),
                                 funct[2 .. 0], a, b)
                   else if unsigned(op) == 3
                   then fp_misc(unsigned(funct), a, b)
                   else fp_chain(unsigned(funct[5 .. 3]),
                                 funct[2 .. 0], a, b, chain);
      write_dst(lane, fiber, dst, result)
    },
    RR3(is_fma, delta, dst, src1, src2, src3) => {
      /* Delta placement (S4.4); all three sources read before
         the destination write (ruling 21). FMA is
         always-dynamic; SEL is bitwise on src1 != 0. */
      let (lane, fiber) = place_delta(unsigned(delta));
      let a = read_src(lane, fiber, src1);
      let b = read_src(lane, fiber, src2);
      let c = read_src(lane, fiber, src3);
      let result = if is_fma then fp_fma_rr3(a, b, c)
                   else if a != 0x0000000000000000 then b else c;
      write_dst(lane, fiber, dst, result)
    },
    PFCONF(absfiber, stream_id, src, stride, form, count, intent) => {
      /* Fiber-bearing long form (S5.2): re-bases the cursor,
         reads the base source in the placement fiber, and
         configures the named window descriptor, resetting its
         watermark and latched granularity (S7.7). Stream 0 and
         form >= 2 are decode-illegal. The chain value is
         unchanged; there is no destination write. */
      check_pf_configured("PFCONF");
      let (lane, fiber) = place_abs(absfiber);
      let base = read_src(lane, fiber, src);
      configure_stream(0b00 @ stream_id, base, signed(stride), form, unsigned(count),
                       intent == 0b1)
    },
    LDESC(absfiber, cnt, src1) => {
      /* PUSH n plus bulk template load (S5.5/S7.10). Template
         validation runs before any state change (ruling 8):
         valid = 1 with form >= 2 is illegal, valid = 0 is a
         sparse placeholder with other bits ignored, and
         illegal-encoding checks precede the overflow trap.
         Overflow traps whole (cause 5, attempted pfsp in
         tfaddr): no window shift, no template loaded, cursor
         unmoved, so TRET re-executes the LDESC. On success the
         cursor re-bases to the absolute fiber, src1 is read in
         that placement, the window pushes n, and templates
         load into ids 1-n with base = src1 + signed offset32,
         watermark reset and granularity cleared; sparse slots
         are left invalid. Sequential fetch skips the literal
         block via cur_len (8 + 8n, set at decode). */
      let n = unsigned(cnt) + 1;
      var bad : bool = false;
      var i : int = 0;
      while i < n {
        let t = mem_read64(cur_pc + to_bits64(8 + 8 * i));
        if t[0] == 0b1 & unsigned(t[3 .. 2]) >= 2 then bad = true
        else ();
        i = i + 1
      };
      if bad then raise_trap(0, 0x0000000000000000, cur_pc)
      else if desc_stack_overflow(n)
      then raise_trap(5, sub_bits(pfsp, to_bits64(n * 16)), cur_pc)
      else {
        let (lane, fiber) = place_abs(absfiber);
        let group_base = read_src(lane, fiber, src1);
        let _ = push_window(n);   /* overflow checked above */
        var j : int = 0;
        while j < n {
          let idx = j;
          assert (0 <= idx & idx < 7);
          let t = mem_read64(cur_pc + to_bits64(8 + 8 * j));
          if t[0] == 0b1 then {
            let off : xlenbits = sign_extend(t[63 .. 32]);
            stream_window[idx] = struct {
              valid = true, form = t[3 .. 2],
              base = group_base + off, stride = signed(t[19 .. 4]),
              count = unsigned(t[31 .. 20]), intent = t[1] == 0b1,
              gran = 0b00, gran_valid = false, watermark = 0
            };
            if trace_enabled
            then trace_stream_template(
              to_bits64(idx + 1), true, group_base + off,
              zero_extend(t[19 .. 4]), zero_extend(t[3 .. 2]),
              zero_extend(t[31 .. 20]), t[1] == 0b1,
              to_bits64(lane), to_bits64(fiber))
            else ()
          } else {
            stream_window[idx] = default_stream_desc();
            if trace_enabled
            then trace_stream_template(
              to_bits64(idx + 1), false,
              0x0000000000000000, to_bits64(0), to_bits64(0),
              to_bits64(0), false, to_bits64(lane),
              to_bits64(fiber))
            else ()
          };
          j = j + 1
        };
        /* Boundary coherence: template/sparse images are in
           stack memory at LDESC commit (ruling 27). */
        writeback_window()
      }
    }
  }
}
