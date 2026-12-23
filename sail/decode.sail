/* Decode: parcel-length classes 16/32/48/64 (encoding doc S0, S2-S6).
   Decode covers the whole format space: every defined encoding
   decodes to an AST clause execute implements, and every reserved
   or illegal encoding (S10, including FENCE32/SYS64 FENCE in v1,
   ambiguity ruling 30) decodes to ILLEGAL, which execute turns
   into the architectural illegal-instruction trap (tcause = 0) --
   never a Sail failure. There are no execute stubs.
   Field positions are exactly the doc's format tables. */

scattered union ast

union clause ast = ILLEGAL : unit
/* 16-bit */
union clause ast = SETF   : bits(8)
union clause ast = PAD    : (bits(4), bits(5))
union clause ast = LDOP16 : (bits(2), bits(2), bits(3), bits(2))
union clause ast = STOP16 : (bits(2), bits(2), bits(4))
union clause ast = CHAIN  : (bit, bits(3), bits(5))
union clause ast = BRS    : (bool, bit, bits(8))
union clause ast = TAPS   : (bit, bits(4))
union clause ast = RDSPEC : (bit, bits(3))
union clause ast = SYS16  : bits(9)
/* 32-bit */
union clause ast = RR32   : (bits(5), bits(2), dstbits, srcbits, bits(7))
union clause ast = RI32   : (bits(5), bits(2), dstbits, srcbits, bits(7))
union clause ast = BR32   : (bool, srcbits, bits(15))
union clause ast = CALL32 : bits(26)
union clause ast = LDOPX  : (bits(2), bits(2), bits(3), bits(2), bits(6), bit, bits(9))
union clause ast = STOPX  : (bits(2), bits(4), bits(6), bit, bits(9))
union clause ast = SYS32  : bits(9)
/* 48-bit */
union clause ast = RR48   : (bits(8), dstbits, srcbits, srcbits, bits(6))
union clause ast = RI48   : (bits(6), bits(8), dstbits, srcbits, bits(16))
union clause ast = FP48   : (bits(6), bits(8), dstbits, srcbits, srcbits, bits(6))
union clause ast = RR3    : (bool, bits(3), dstbits, srcbits, srcbits, srcbits)
union clause ast = BRCMP  : (bits(6), bits(3), srcbits, srcbits, bits(14))
union clause ast = JMP48  : (bit, srcbits, bits(24))
union clause ast = LI48   : (bits(8), dstbits, bits(26))
/* 64-bit */
union clause ast = LI64   : (bits(8), dstbits, bits(42))
union clause ast = PFCONF : (bits(8), bits(3), srcbits, bits(16), bits(2), bits(12), bit)
union clause ast = CALLX  : (bits(8), bit, srcbits, bits(32))
union clause ast = SYS64  : (bits(8), bits(8), srcbits, bits(12))
union clause ast = LDESC  : (bits(8), bits(3), srcbits)

/* S10 items 2/3/20: remote operand top bit MBZ, remote specials
   illegal, lane beyond the implemented count illegal (ruling 3). */
function valid_src(src : srcbits) -> bool =
  if src[9] == 0b1
  then src[8] == 0b0 & unsigned(src[4 .. 0]) < 28
       & unsigned(src[7 .. 5]) < lim_lanes
  else true

function valid_abs(absfiber : bits(8)) -> bool =
  unsigned(absfiber[7 .. 5]) < lim_lanes

/* S10 items 4/19: SPEC destination only in the stack-adjust
   pattern (decode checks separately for RI ADDI); FIBER-mode
   payload is MBZ (ambiguity ruling 4). */
function valid_dst(dst : dstbits) -> bool =
  dst[5 .. 4] == 0b01 | dst[5 .. 4] == 0b10
  | (dst[5 .. 4] == 0b00 & dst[3 .. 0] == 0b0000)

function valid_dst_addi(dst : dstbits, src : srcbits) -> bool =
  if dst[5 .. 4] == 0b11
  then dst[3 .. 0] == 0b0001 & src == 0b0000011101  /* SPEC/SP, src1 = sp */
  else valid_dst(dst)

function valid_sysop16(sysop : int) -> bool =
  sysop == 0 | sysop == 1 | (6 <= sysop & sysop <= 21) | sysop == 22

function decode16(insn : bits(64)) -> ast = {
  let op = unsigned(insn[6 .. 2]);
  match op {
    0 => if insn[15] == 0b0 & valid_abs(insn[14 .. 7])
         then SETF(insn[14 .. 7]) else ILLEGAL(),
    1 => if unsigned(insn[10 .. 7]) == 15 then ILLEGAL()   /* PAD 15, S10.18 */
         else PAD(insn[10 .. 7], insn[15 .. 11]),
    2 => if insn[8 .. 7] == 0b11 & insn[13 .. 12] != 0b00
         then ILLEGAL()                                    /* kind3 mode, S10.5 */
         else LDOP16(insn[15 .. 14], insn[13 .. 12], insn[11 .. 9], insn[8 .. 7]),
    3 => if insn[7] == 0b1 | insn[13 .. 12] == 0b11
         then ILLEGAL()                                    /* rsv; link 3, S10.8 */
         else STOP16(insn[15 .. 14], insn[13 .. 12], insn[11 .. 8]),
    4 => CHAIN(insn[7], insn[10 .. 8], insn[15 .. 11]),
    5 => BRS(true, insn[7], insn[15 .. 8]),
    8 => BRS(false, insn[7], insn[15 .. 8]),
    6 => if insn[15 .. 12] == 0b0000 then TAPS(insn[7], insn[11 .. 8])
         else ILLEGAL(),
    7 => if insn[15 .. 11] == 0b00000 & unsigned(insn[10 .. 8]) < 4
         then RDSPEC(insn[7], insn[10 .. 8]) else ILLEGAL(),
    31 => if valid_sysop16(unsigned(insn[15 .. 7]))
          then SYS16(insn[15 .. 7]) else ILLEGAL(),
    _ => ILLEGAL()
  }
}

function decode32(insn : bits(64)) -> ast = {
  let op = unsigned(insn[6 .. 2]);
  let delta = insn[14 .. 13];
  let dst = insn[12 .. 7];
  let src1 = insn[24 .. 15];
  if insn[5 .. 2] == 0b1111 then {
    CALL32(insn[31 .. 6])                                  /* aligned pair */
  } else if op <= 10 then {
    if valid_src(src1) & valid_dst(dst)
    then RR32(insn[6 .. 2], delta, dst, src1, insn[31 .. 25])
    else ILLEGAL()
  } else if op == 11 | op == 12 | op == 13 | op == 14
            | (16 <= op & op <= 20) | op == 22 then {
    let imm = insn[31 .. 25];
    let shift_mbz_ok = if 16 <= op & op <= 18 then imm[6] == 0b0 else true;
    let dst_ok = if op == 11 then valid_dst_addi(dst, src1) else valid_dst(dst);
    if valid_src(src1) & dst_ok & shift_mbz_ok
    then RI32(insn[6 .. 2], delta, dst, src1, imm)
    else ILLEGAL()
  } else if op == 24 | op == 25 then {
    if valid_src(insn[16 .. 7])
    then BR32(op == 25, insn[16 .. 7], insn[31 .. 17])
    else ILLEGAL()
  } else if op == 26 then {
    let size = insn[15 .. 14]; let mode = insn[13 .. 12];
    let stream = insn[11 .. 9]; let kind = insn[8 .. 7];
    let dep = insn[21 .. 16]; let reuse = insn[22]; let offset = insn[31 .. 23];
    let dep_ok : bool = match mode {
      0b00 => dep == 0b000000,
      0b01 => dep == 0b000000,
      0b10 => true,
      _    => dep[5 .. 4] == 0b00
    };
    if (kind == 0b11 & mode != 0b00) | not_bool(dep_ok)
       | (reuse == 0b0 & offset != 0b000000000)
    then ILLEGAL()
    else LDOPX(size, mode, stream, kind, dep, reuse, offset)
  } else if op == 27 then {
    let reuse = insn[22]; let offset = insn[31 .. 23];
    if insn[13 .. 12] != 0b00 | insn[7] == 0b1
       | (reuse == 0b0 & offset != 0b000000000)
    then ILLEGAL()
    else STOPX(insn[15 .. 14], insn[11 .. 8], insn[21 .. 16], reuse, offset)
  } else if op == 28 then {
    ILLEGAL()   /* FENCE32: reserved in v1, traps illegal (O5,
                   ambiguity ruling 30); MBZ bits likewise */
  } else if op == 29 then {
    if insn[31 .. 16] == zeros() & valid_sysop16(unsigned(insn[15 .. 7]))
    then SYS32(insn[15 .. 7]) else ILLEGAL()
  } else ILLEGAL()
}

function decode48(insn : bits(64)) -> ast = {
  let op5 = unsigned(insn[6 .. 2]);
  let op6 = unsigned(insn[7 .. 2]);
  let absfiber = insn[15 .. 8];
  let dst = insn[21 .. 16];
  if op5 == 4 | op5 == 5 then {
    /* RR3 aligned pair; bit [7] is delta bit 0. */
    if insn[47 .. 46] == 0b00 & valid_dst(insn[15 .. 10])
       & valid_src(insn[25 .. 16]) & valid_src(insn[35 .. 26])
       & valid_src(insn[45 .. 36])
    then RR3(op5 == 4, insn[9 .. 7], insn[15 .. 10],
             insn[25 .. 16], insn[35 .. 26], insn[45 .. 36])
    else ILLEGAL()
  } else if op6 == 0 then {
    if unsigned(insn[47 .. 42]) <= 18 & valid_abs(absfiber)
       & valid_dst(dst) & valid_src(insn[31 .. 22]) & valid_src(insn[41 .. 32])
    then RR48(absfiber, dst, insn[31 .. 22], insn[41 .. 32], insn[47 .. 42])
    else ILLEGAL()
  } else if op6 == 2 | op6 == 3 | op6 == 19 then {
    let funct = insn[47 .. 42];
    let src1 = insn[31 .. 22]; let src2 = insn[41 .. 32];
    let funct_ok : bool = if op6 == 2 then
                     unsigned(funct[5 .. 3]) != 7
                     & unsigned(funct[2 .. 0]) != 5 & unsigned(funct[2 .. 0]) != 6
                     & (funct[5 .. 3] != 0b100 | src2 == zeros())
                   else if op6 == 3 then
                     unsigned(funct) <= 9
                     & (funct != 0b001001 | src2 == zeros())
                   else
                     unsigned(funct[5 .. 3]) <= 1
                     & unsigned(funct[2 .. 0]) != 5 & unsigned(funct[2 .. 0]) != 6;
    if funct_ok & valid_abs(absfiber) & valid_dst(dst)
       & valid_src(src1) & valid_src(src2)
    then FP48(insn[7 .. 2], absfiber, dst, src1, src2, funct)
    else ILLEGAL()
  } else if 8 <= op6 & op6 <= 17 then {
    let imm = insn[47 .. 32];
    let shift_mbz_ok = if 12 <= op6 & op6 <= 14
                       then imm[15 .. 6] == zeros() else true;
    let dst_ok = if op6 == 8 then valid_dst_addi(dst, insn[31 .. 22])
                 else valid_dst(dst);
    if valid_abs(absfiber) & dst_ok & valid_src(insn[31 .. 22]) & shift_mbz_ok
    then RI48(insn[7 .. 2], absfiber, dst, insn[31 .. 22], imm)
    else ILLEGAL()
  } else if op6 == 18 then {
    if valid_abs(absfiber) & valid_dst(dst)
    then LI48(absfiber, dst, insn[47 .. 22]) else ILLEGAL()
  } else if 24 <= op6 & op6 <= 29 then {
    if insn[47 .. 45] == 0b000 & valid_src(insn[20 .. 11])
       & valid_src(insn[30 .. 21])
    then BRCMP(insn[7 .. 2], insn[10 .. 8], insn[20 .. 11],
               insn[30 .. 21], insn[44 .. 31])
    else ILLEGAL()
  } else if op6 == 32 then {
    if insn[47 .. 43] == 0b00000 & valid_src(insn[17 .. 8])
    then JMP48(insn[42], insn[17 .. 8], insn[41 .. 18])
    else ILLEGAL()
  } else ILLEGAL()
}

function decode64(insn : bits(64)) -> ast = {
  let op6 = unsigned(insn[7 .. 2]);
  let absfiber = insn[15 .. 8];
  match op6 {
    0 => if valid_abs(absfiber) & valid_dst(insn[21 .. 16])
         then LI64(absfiber, insn[21 .. 16], insn[63 .. 22])
         else ILLEGAL(),
    1 => if insn[63 .. 60] == 0b0000 & insn[18 .. 16] != 0b000
            & unsigned(insn[46 .. 45]) < 2
            & valid_abs(absfiber) & valid_src(insn[28 .. 19])
         then PFCONF(absfiber, insn[18 .. 16], insn[28 .. 19],
                     insn[44 .. 29], insn[46 .. 45], insn[58 .. 47], insn[59])
         else ILLEGAL(),
    2 => if insn[63] == 0b0 & insn[29 .. 26] == 0b0000
            & valid_abs(absfiber) & valid_src(insn[25 .. 16])
         then CALLX(absfiber, insn[62], insn[25 .. 16], insn[61 .. 30])
         else ILLEGAL(),
    3 => {
      let sysop = unsigned(insn[23 .. 16]);
      let csr = insn[45 .. 34];
      let src1 = insn[33 .. 24];
      let sysop_ok = sysop <= 5 | sysop == 22 | sysop == 23 | sysop == 24;
      let csr_ok = if sysop == 4 | sysop == 5 then true
                   else csr == zeros();
      let src_ok = if sysop == 3 | sysop == 5 | sysop == 23 | sysop == 24
                   then valid_src(src1) else src1 == zeros();
      let abs_ok = if sysop == 4 | sysop == 5 then valid_abs(absfiber)
                   else absfiber == zeros();
      if insn[63 .. 46] == zeros() & sysop_ok & csr_ok & src_ok & abs_ok
      then SYS64(insn[23 .. 16], absfiber, src1, csr)
      else ILLEGAL()
    },
    4 => if insn[63 .. 29] == zeros() & insn[18 .. 16] != 0b111
            & valid_abs(absfiber) & valid_src(insn[28 .. 19])
         then {
           cur_len = 8 + 8 * (unsigned(insn[18 .. 16]) + 1);
           LDESC(absfiber, insn[18 .. 16], insn[28 .. 19])
         } else ILLEGAL(),
    _ => ILLEGAL()
  }
}

/* Length from parcel-0 bits [1:0] (S0); LDESC extends cur_len. */
function decode(insn : bits(64)) -> ast = {
  match insn[1 .. 0] {
    0b00 => { cur_len = 2; decode16(insn) },
    0b01 => { cur_len = 4; decode32(insn) },
    0b10 => { cur_len = 6; decode48(insn) },
    _    => { cur_len = 8; decode64(insn) }
  }
}
