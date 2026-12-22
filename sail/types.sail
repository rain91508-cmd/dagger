default Order dec

$include <prelude.sail>

/* DAGGER ISA model -- types and parameters.
   Spec of record: docs/design/isa-encoding.md.
   This is a functional (program-order) model: it pins
   architectural state, decode, and the semantics of the implemented
   subset. Microarchitectural behaviour (fiber issue, scoreboards,
   speculation/checkpointing, LSQ timing) is out of scope here; the
   state it would checkpoint is inventoried in state.sail. */

/* Lane count is a model parameter (encoding allows 8; default 4).
   Architectural state is sized for the encoding maximum (8 lanes);
   lane fields naming a lane >= nlanes trap as illegal in this
   configuration. NOTE: the encoding doc does not pin behaviour for
   lane fields beyond the implemented lane count -- see README
   "ambiguities". */
type nlanes : Int = 4
constraint 1 <= nlanes & nlanes <= 8
let nlanes = sizeof(nlanes)

type xlenbits = bits(64)
type srcbits  = bits(10)   /* full source operand, encoding doc S1.1 */
type dstbits  = bits(6)    /* destination field, S1.3 */

/* Model-internal exceptions. Not-implemented stubs and contract
   breaches are Sail failures, deliberately distinct from the
   architectural illegal-instruction trap (tcause = 0). */
union exception = {
  Error_not_implemented : string,
  Error_contract_breach : string,
  Error_internal_error  : string
}

val not_implemented : forall ('a : Type). string -> 'a
function not_implemented(message) = throw Error_not_implemented(message)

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
  stream       : bits(3),
  class_id     : bits(4),   /* stores: alias class; 0 = global */
  has_class    : bool,      /* false for PAD-minted null pairs */
  link         : int,       /* stores: chain link offset, 0 = head */
  dep          : bits(6),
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
  desc_cursor  : bits(8)    /* cursor at descriptor allocation (tcursor) */
}

/* Stream-descriptor window entry (S7.7 configured state + S7.10
   stack image fields). Hint state only. */
struct stream_desc = {
  valid       : bool,
  form        : bits(2),
  base        : xlenbits,
  stride      : bits(16),
  count       : bits(12),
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
