/* Floating-point execute semantics (encoding doc S7.4, S4.3/S4.4):
   FP-ARITH / FP-MISC / FP-CHAIN (FP48 frame) and RR3 FMA/SEL.
   Arithmetic is Berkeley SoftFloat through foreign calls, the
   sail-riscv pattern: each wrapper in softfloat.c sets the
   rounding mode, clears the exception flags, calls SoftFloat
   (RISCV specialization), and returns (fflags, result). The
   DAGGER rm encoding (0 RNE, 1 RTZ, 2 RDN, 3 RUP, 4 RMM) and
   fflags bit order ([4] NV, [3] DZ, [2] OF, [1] UF, [0] NX) are
   the RISC-V ones, which SoftFloat's rounding-mode and
   exception-flag encodings match numerically, so values pass
   through untranslated. NaN results are the canonical quiet NaN
   (binary64 0x7FF8000000000000, binary32 0x7FC00000) and
   conversions saturate RISC-V style, both from the RISCV
   specialization (ambiguity ruling 22). */

type bits_rm     = bits(3)
type bits_fflags = bits(5)

val sf_f64add = pure {c: "sf_f64add", _: "sf_f64add"}
  : (bits_rm, bits(64), bits(64)) -> (bits_fflags, bits(64))
val sf_f64sub = pure {c: "sf_f64sub", _: "sf_f64sub"}
  : (bits_rm, bits(64), bits(64)) -> (bits_fflags, bits(64))
val sf_f64mul = pure {c: "sf_f64mul", _: "sf_f64mul"}
  : (bits_rm, bits(64), bits(64)) -> (bits_fflags, bits(64))
val sf_f64div = pure {c: "sf_f64div", _: "sf_f64div"}
  : (bits_rm, bits(64), bits(64)) -> (bits_fflags, bits(64))
val sf_f64muladd = pure {c: "sf_f64muladd", _: "sf_f64muladd"}
  : (bits_rm, bits(64), bits(64), bits(64)) -> (bits_fflags, bits(64))
val sf_f64sqrt = pure {c: "sf_f64sqrt", _: "sf_f64sqrt"}
  : (bits_rm, bits(64)) -> (bits_fflags, bits(64))
val sf_f64le_quiet = pure {c: "sf_f64le_quiet", _: "sf_f64le_quiet"}
  : (bits(64), bits(64)) -> (bits_fflags, bool)
val sf_f64eq = pure {c: "sf_f64eq", _: "sf_f64eq"}
  : (bits(64), bits(64)) -> (bits_fflags, bool)
val sf_f64lt = pure {c: "sf_f64lt", _: "sf_f64lt"}
  : (bits(64), bits(64)) -> (bits_fflags, bool)
val sf_f64le = pure {c: "sf_f64le", _: "sf_f64le"}
  : (bits(64), bits(64)) -> (bits_fflags, bool)
val sf_f64toi64 = pure {c: "sf_f64toi64", _: "sf_f64toi64"}
  : (bits_rm, bits(64)) -> (bits_fflags, bits(64))
val sf_f64toui64 = pure {c: "sf_f64toui64", _: "sf_f64toui64"}
  : (bits_rm, bits(64)) -> (bits_fflags, bits(64))
val sf_i64tof64 = pure {c: "sf_i64tof64", _: "sf_i64tof64"}
  : (bits_rm, bits(64)) -> (bits_fflags, bits(64))
val sf_ui64tof64 = pure {c: "sf_ui64tof64", _: "sf_ui64tof64"}
  : (bits_rm, bits(64)) -> (bits_fflags, bits(64))
val sf_f64tof32 = pure {c: "sf_f64tof32", _: "sf_f64tof32"}
  : (bits_rm, bits(64)) -> (bits_fflags, bits(32))
val sf_f32tof64 = pure {c: "sf_f32tof64", _: "sf_f32tof64"}
  : (bits_rm, bits(32)) -> (bits_fflags, bits(64))

/* Sticky accumulation into fflags (S7.9): precise in this
   sequential model, i.e. program-order at the operation. */
function accrue_fflags(flags : bits_fflags) -> unit =
  fflags = fflags | flags

function bool_to_bits(b : bool) -> xlenbits =
  if b then 0x0000000000000001 else 0x0000000000000000

/* rm field resolution: 7 = DYN selects frm; 0-4 static.
   Decode has already rejected 5-6. */
function resolve_rm(rm : bits(3)) -> bits_rm =
  if rm == 0b111 then frm else rm

function f_is_nan(v : bits(64)) -> bool =
  v[62 .. 52] == 0b11111111111 & v[51 .. 0] != zeros()

function f_is_neg_zero(v : bits(64)) -> bool =
  v == 0x8000000000000000

function f_is_pos_zero(v : bits(64)) -> bool =
  v == 0x0000000000000000

let canonical_nan_d : bits(64) = 0x7FF8000000000000

/* FMIN/FMAX, RISC-V semantics (S7.4): a single NaN operand
   yields the other operand, two NaNs yield the canonical NaN,
   -0 < +0; NV only on a signalling NaN input, via the quiet
   comparison (the sail-riscv formulation). The rm field does
   not affect FMIN/FMAX. */
function fp_minmax(is_max : bool, a : bits(64), b : bits(64))
    -> bits(64) = {
  let (flags, le) = if is_max then sf_f64le_quiet(b, a)
                    else sf_f64le_quiet(a, b);
  accrue_fflags(flags);
  if f_is_nan(a) & f_is_nan(b) then canonical_nan_d
  else if f_is_nan(a) then b
  else if f_is_nan(b) then a
  else if f_is_neg_zero(a) & f_is_pos_zero(b)
  then if is_max then b else a
  else if f_is_neg_zero(b) & f_is_pos_zero(a)
  then if is_max then a else b
  else if le then a else b
}

/* FP-ARITH (op6 0x02): fop 0 FADD, 1 FSUB, 2 FMUL, 3 FDIV,
   4 FSQRT (src2 MBZ, decode-checked), 5 FMIN, 6 FMAX.
   Decode bounds fop <= 6 and rm not in {5, 6}. */
function fp_arith(fop : int, rm : bits(3),
                  a : bits(64), b : bits(64)) -> bits(64) = {
  let m = resolve_rm(rm);
  match fop {
    0 => { let (flags, r) = sf_f64add(m, a, b);
           accrue_fflags(flags); r },
    1 => { let (flags, r) = sf_f64sub(m, a, b);
           accrue_fflags(flags); r },
    2 => { let (flags, r) = sf_f64mul(m, a, b);
           accrue_fflags(flags); r },
    3 => { let (flags, r) = sf_f64div(m, a, b);
           accrue_fflags(flags); r },
    4 => { let (flags, r) = sf_f64sqrt(m, a);
           accrue_fflags(flags); r },
    5 => fp_minmax(false, a, b),
    _ => fp_minmax(true, a, b)
  }
}

/* FP-MISC (op6 0x03): fop 0 FEQ, 1 FLT, 2 FLE, 3 FCVT.W.D,
   4 FCVT.WU.D, 5 FCVT.D.W, 6 FCVT.D.WU, 7 FCVT.S.D,
   8 FCVT.D.S, 9 FMV.D. No rm field: conversions are
   always-dynamic (round per frm, S7.4/S7.9). FEQ is quiet
   (NV only on a signalling NaN); FLT/FLE signal on any NaN.
   FCVT.S.D stores the binary32 pattern in the low 32 bits
   with high bits zero; FCVT.D.S reads the low 32 bits and
   ignores the high bits (ambiguity ruling 23). FMV.D is a
   bit copy and raises no flags. Decode bounds fop <= 9 and
   checks the FMV.D src2 field MBZ. */
function fp_misc(fop : int, a : bits(64), b : bits(64))
    -> bits(64) =
  match fop {
    0 => { let (flags, r) = sf_f64eq(a, b);
           accrue_fflags(flags); bool_to_bits(r) },
    1 => { let (flags, r) = sf_f64lt(a, b);
           accrue_fflags(flags); bool_to_bits(r) },
    2 => { let (flags, r) = sf_f64le(a, b);
           accrue_fflags(flags); bool_to_bits(r) },
    3 => { let (flags, r) = sf_f64toi64(frm, a);
           accrue_fflags(flags); r },
    4 => { let (flags, r) = sf_f64toui64(frm, a);
           accrue_fflags(flags); r },
    5 => { let (flags, r) = sf_i64tof64(frm, a);
           accrue_fflags(flags); r },
    6 => { let (flags, r) = sf_ui64tof64(frm, a);
           accrue_fflags(flags); r },
    7 => { let (flags, r) = sf_f64tof32(frm, a);
           accrue_fflags(flags); zero_extend(r) },
    8 => { let (flags, r) = sf_f32tof64(frm, a[31 .. 0]);
           accrue_fflags(flags); r },
    _ => a   /* FMV.D */
  }

/* FP-CHAIN (op6 0x13): fop 0 FMA.C (dst = fma(src1, src2,
   chain)), 1 FSEL.C (dst = chain != 0 ? src1 : src2, bitwise).
   The chain predicate is the chain value's bit pattern, as for
   integer SEL: -0.0 and NaN patterns are nonzero and select
   src1. Decode bounds fop <= 1 and rm not in {5, 6}. */
function fp_chain(fop : int, rm : bits(3), a : bits(64),
                  b : bits(64), chain : bits(64)) -> bits(64) =
  if fop == 0 then {
    let (flags, r) = sf_f64muladd(resolve_rm(rm), a, b, chain);
    accrue_fflags(flags); r
  } else if chain != 0x0000000000000000 then a else b

/* RR3 FMA (op5 0x04): dst = fma(src1, src2, src3), single
   rounding, always-dynamic (no rm field; rsv bits MBZ). */
function fp_fma_rr3(a : bits(64), b : bits(64), c : bits(64))
    -> bits(64) = {
  let (flags, r) = sf_f64muladd(frm, a, b, c);
  accrue_fflags(flags); r
}
