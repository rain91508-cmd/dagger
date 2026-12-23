default Order dec

$include <prelude.sail>

/* DAGGER ISA model -- types and parameters.
   Spec of record: docs/design/isa-encoding.md.
   This is a functional (program-order) model: it pins
   architectural state, decode, and the semantics of the full
   defined encoding space. Microarchitectural behaviour (fiber
   issue, scoreboards, speculation/checkpointing, LSQ timing) is
   out of scope here; the
   state it would checkpoint is inventoried in state.sail. */

/* Lane count is an implementation parameter, 1-8 (default 4;
   ambiguity-rulings.md ruling 3). Architectural state is sized
   for the encoding maximum (8 lanes); lane fields naming a lane
   >= nlanes trap as illegal. */
type nlanes : Int = 4
constraint 1 <= nlanes & nlanes <= 8
let nlanes = sizeof(nlanes)

type xlenbits = bits(64)
type srcbits  = bits(10)   /* full source operand, encoding doc S1.1 */
type dstbits  = bits(6)    /* destination field, S1.3 */

/* Model-internal exception. Contract breaches (compiler-contract
   violations and the sequential-model limitations of ambiguity
   rulings 16/19) are Sail failures, deliberately distinct from
   the architectural illegal-instruction trap (tcause = 0).
   There is no not-implemented exception: every defined encoding
   executes and every reserved encoding traps (ruling 30). */
union exception = {
  Error_contract_breach : string,
  /* Checked-simulator full-CAM verification failure (D11,
     ambiguity ruling 73): simulation-only, distinct from a
     contract breach so a wrong guaranteed/chained contract is
     never confused with a sequential-model limitation. */
  Error_checked_contract : string
}

val contract_breach : forall ('a : Type). string -> 'a
function contract_breach(message) = throw Error_contract_breach(message)

/* LSQ entry state (encoding doc S9.2). One entry shape serves load
   and store descriptors; fields not used by a kind are held at
   their reset values. Entries are minted by LDOP/STOP descriptors
   and by PAD 13/14 (null entries); see memory.sail for allocation,
   phase binding, contract resolution and retire. */
struct lsq_entry = {
  valid        : bool,
  is_store     : bool,
  size         : bits(2),
  kind         : bits(2),   /* loads; stores repurpose as class bits */
  mode         : bits(2),   /* loads: contract mode; stores: unused */
  stream       : bits(5),  /* experimental ids to 31 */
  class_id     : bits(6),   /* stores: alias class; 0 = global */
  has_class    : bool,      /* false for PAD-minted null pairs */
  link         : int,       /* stores: chain link offset, 0 = head */
  dep          : bits(8),
  anchor       : int,       /* STA frontier snapshot at allocation */
  frontier_k   : int,       /* chained loads: frontier[class] snapshot */
  frontier_0   : int,       /* chained loads: frontier[0] snapshot */
  has_snapshot : bool,
  reuse        : bool,
  addr_arrived : bool,
  addr         : xlenbits,
  data_arrived : bool,
  data         : xlenbits,
  result_index : int,       /* loads (kind != 3): result-window index, -1 else */
  fault        : bool,
  desc_pc      : xlenbits,
  pos          : int,       /* load-descriptor index / STA position */
  seq          : int,       /* unified descriptor sequence number */
  is_null      : bool,      /* PAD-minted null entry */
  is_prefetch  : bool,      /* kind = 3 load descriptor */
  offset       : int,       /* reuse byte offset */
  reuse_pred   : int,       /* predecessor pos for reuse, -1 else */
  resolved     : bool,      /* load value ready / fill issued / store committed */
  retired      : bool,      /* descriptor retire pointer has passed it */
  fault_addr   : xlenbits,
  desc_cursor  : int        /* internal cursor at descriptor allocation */
}

/* Checked-simulator state (D11, ruling 73). Simulation-only:
   populated only when DAGGER_CHECK_CONTRACT enables checked mode,
   never read by architectural semantics. store_hist_entry is the
   full STA history (the 64-deep STA ring forgets committed
   producers whose identity the sole-producer / walk-completeness
   claim still turns on); contract_check_entry is one deferred
   verification obligation for a resolved guaranteed/chained load,
   completed once every older store that could produce a byte has
   its phases. */
struct store_hist_entry = {
  valid        : bool,
  is_null      : bool,      /* PAD 14 null pair: non-producer */
  fault        : bool,      /* faulting store: never commits */
  addr_arrived : bool,
  data_arrived : bool,
  size         : bits(2),
  class_id     : bits(6),
  link         : int,
  addr         : xlenbits,
  data         : xlenbits
}

struct contract_check_entry = {
  pending      : bool,
  desc_pc      : xlenbits,
  mode         : bits(2),   /* 0b10 guaranteed, 0b11 chained */
  size         : bits(2),
  addr         : xlenbits,
  anchor       : int,
  dep          : bits(8),   /* guaranteed dep / chained class */
  frontier_k   : int,
  frontier_0   : int,
  contract_raw : xlenbits,  /* raw bytes the contract delivered */
  mem_raw      : xlenbits   /* memory image at resolution */
}

/* Stream-descriptor window entry (S7.7 configured state + S7.10
   stack image fields). Hint state only. */
struct stream_desc = {
  valid       : bool,
  form        : bits(2),
  base        : xlenbits,
  stride      : int,        /* signed byte stride (exp: 32-bit) */
  count       : int,
  intent      : bool,
  gran        : bits(2),
  gran_valid  : bool,
  watermark   : int
}

/* int -> bits conversions (get_slice_int truncates modulo 2^n). */
function to_bits64(x : int) -> bits(64) = get_slice_int(64, x, 0)
function to_bits8(x : int) -> bits(8) = get_slice_int(8, x, 0)

/* Extension wrappers with implicit target length (sail-riscv idiom). */
val sign_extend : forall 'n 'm, 'm >= 'n. (implicit('m), bits('n)) -> bits('m)
val zero_extend : forall 'n 'm, 'm >= 'n. (implicit('m), bits('n)) -> bits('m)
function sign_extend(m, v) = sail_sign_extend(v, m)
function zero_extend(m, v) = sail_zero_extend(v, m)

val zeros : forall 'n, 'n >= 0. implicit('n) -> bits('n)
function zeros(n) = sail_zeros(n)
