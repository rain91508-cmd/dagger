//! Binary trace format v1 reader + validator.
//! Normative layout: `sail/trace.h` (stage 1). One record stream,
//! two transports (file / pipe fd) carry identical bytes.

use std::io::Read;

pub const HEADER_SIZE: usize = 256;
pub const RECORD_SIZE: usize = 136;
pub const META_SIZE: usize = 104;

// Record classes (enum dgtr_class in sail/trace.h).
pub mod cls {
    pub const END: u16 = 0;
    pub const EVENT_STREAM: u16 = 1;
    pub const EVENT_LATE_EA: u16 = 2;
    pub const EVENT_TRAP: u16 = 3;
    pub const ILLEGAL: u16 = 4;
    pub const SETF: u16 = 5;
    pub const PAD: u16 = 6;
    pub const LDOP16: u16 = 7;
    pub const STOP16: u16 = 8;
    pub const CHAIN: u16 = 9;
    pub const BRS: u16 = 10;
    pub const TAPS: u16 = 11;
    pub const RDSPEC: u16 = 12;
    pub const SYS16: u16 = 13;
    pub const RR32: u16 = 14;
    pub const RI32: u16 = 15;
    pub const BR32: u16 = 16;
    pub const CALL32: u16 = 17;
    pub const LDOPX: u16 = 18;
    pub const STOPX: u16 = 19;
    pub const SYS32: u16 = 20;
    pub const RR48: u16 = 21;
    pub const RI48: u16 = 22;
    pub const FP48: u16 = 23;
    pub const RR3: u16 = 24;
    pub const BRCMP: u16 = 25;
    pub const JMP48: u16 = 26;
    pub const LI48: u16 = 27;
    pub const LI64: u16 = 28;
    pub const PFCONF: u16 = 29;
    pub const CALLX: u16 = 30;
    pub const SYS64: u16 = 31;
    pub const LDESC: u16 = 32;
    pub const FETCH_FAULT: u16 = 33;
    pub const COUNT: u16 = 34;
}

// Source kinds (enum dgtr_src_kind).
pub mod src_kind {
    pub const NONE: u32 = 0;
    pub const HAND: u32 = 1;
    pub const REMOTE: u32 = 2;
    pub const RESULT: u32 = 3;
    pub const CHAIN: u32 = 4;
    pub const SPECIAL: u32 = 5;
    pub const CSR: u32 = 6;
}

// Destination kinds (enum dgtr_dst_kind).
pub mod dst_kind {
    pub const NONE: u32 = 0;
    pub const FIBER: u32 = 1;
    pub const HAND: u32 = 2;
    pub const PHASE: u32 = 3;
    pub const RESULT: u32 = 4;
    pub const DESC_LOAD: u32 = 5;
    pub const DESC_STORE: u32 = 6;
    pub const SPECIAL: u32 = 7;
    pub const CSR: u32 = 8;
}

pub const F_TAKEN: u8 = 0x01;
pub const F_TRAP: u8 = 0x02;
pub const F_HALT: u8 = 0x04;
pub const F_EVENT: u8 = 0x08;
pub const F_INCOMPLETE: u8 = 0x10;

#[derive(Clone, Debug, Default)]
pub struct Record {
    pub seq: u64,
    pub pc: u64,
    pub next_pc: u64,
    pub insn: u64,
    pub mem_ea: u64,
    pub desc_seq: i64,
    pub aux: i64,
    pub aux2: i64,
    pub src_prod: [i64; 4],
    pub src_meta: [u32; 4],
    pub dst_meta: [u32; 2],
    pub dst_slot: [i32; 2],
    pub class: u16,
    pub len: u8,
    pub lane: u8,
    pub fiber: u8,
    pub flags: u8,
    pub nsrc: u8,
    pub ndst: u8,
}

impl Record {
    pub fn is_event(&self) -> bool {
        matches!(
            self.class,
            cls::EVENT_STREAM | cls::EVENT_LATE_EA | cls::EVENT_TRAP
        )
    }
    pub fn is_load_desc(&self) -> bool {
        matches!(self.class, cls::LDOP16 | cls::LDOPX)
    }
    pub fn is_store_desc(&self) -> bool {
        matches!(self.class, cls::STOP16 | cls::STOPX)
    }
    pub fn is_branch(&self) -> bool {
        matches!(
            self.class,
            cls::BRS | cls::BR32 | cls::BRCMP | cls::CALL32 | cls::CALLX | cls::JMP48
        )
    }
    pub fn taken(&self) -> bool {
        self.flags & F_TAKEN != 0
    }
    /// Phase-write destination (hand 13/14/15), if any:
    /// (hand, descriptor position).
    pub fn phase_dst(&self) -> Option<(u32, i32)> {
        for i in 0..(self.ndst as usize).min(2) {
            if self.dst_meta[i] & 0xff == dst_kind::PHASE {
                let hand = (self.dst_meta[i] >> 16) & 0xff;
                return Some((hand, self.dst_slot[i]));
            }
        }
        None
    }
    pub fn src_kind(&self, i: usize) -> u32 {
        self.src_meta[i] & 0xff
    }
    pub fn src_lane(&self, i: usize) -> u32 {
        (self.src_meta[i] >> 8) & 0xff
    }
    pub fn dst_kind(&self, i: usize) -> u32 {
        self.dst_meta[i] & 0xff
    }
}

#[derive(Clone, Debug)]
pub struct Trace {
    pub nlanes: u32,
    pub meta: String,
    pub elf: String,
    pub records: Vec<Record>,
    pub instructions: u64,
    pub events: u64,
}

fn rd_u16(b: &[u8], off: usize) -> u16 {
    u16::from_le_bytes([b[off], b[off + 1]])
}
fn rd_u32(b: &[u8], off: usize) -> u32 {
    u32::from_le_bytes([b[off], b[off + 1], b[off + 2], b[off + 3]])
}
fn rd_i32(b: &[u8], off: usize) -> i32 {
    rd_u32(b, off) as i32
}
fn rd_u64(b: &[u8], off: usize) -> u64 {
    let mut a = [0u8; 8];
    a.copy_from_slice(&b[off..off + 8]);
    u64::from_le_bytes(a)
}
fn rd_i64(b: &[u8], off: usize) -> i64 {
    rd_u64(b, off) as i64
}

fn cstr(b: &[u8]) -> String {
    let end = b.iter().position(|&c| c == 0).unwrap_or(b.len());
    String::from_utf8_lossy(&b[..end]).into_owned()
}

/// Read and validate a whole trace stream (file or pipe: identical
/// bytes). Validation mirrors `timing/trace_dump.c --check`: header,
/// seq monotonicity, producer < consumer, placement/length bounds,
/// descriptor references, trailer counts. Errors are capped.
pub fn read_trace<R: Read>(mut r: R) -> Result<Trace, String> {
    let mut bytes = Vec::new();
    r.read_to_end(&mut bytes)
        .map_err(|e| format!("trace read: {e}"))?;
    parse_trace(&bytes)
}

pub fn parse_trace(bytes: &[u8]) -> Result<Trace, String> {
    if bytes.len() < HEADER_SIZE + RECORD_SIZE {
        return Err(format!("trace too short: {} bytes", bytes.len()));
    }
    if &bytes[0..4] != b"DGTR" {
        return Err("bad magic (not a DGTR trace)".into());
    }
    let version = rd_u16(bytes, 4);
    if version != 1 {
        return Err(format!("unsupported trace version {version}"));
    }
    let header_size = rd_u16(bytes, 6) as usize;
    let record_size = rd_u32(bytes, 8) as usize;
    if header_size != HEADER_SIZE || record_size != RECORD_SIZE {
        return Err(format!(
            "header/record size {header_size}/{record_size}, want {HEADER_SIZE}/{RECORD_SIZE}"
        ));
    }
    let nlanes = rd_u32(bytes, 12);
    if rd_u32(bytes, 16) != 0x0102_0304 {
        return Err("endian marker mismatch (byte-swapped stream?)".into());
    }
    let meta = cstr(&bytes[24..24 + META_SIZE]);
    let elf = cstr(&bytes[24 + META_SIZE..24 + 2 * META_SIZE]);
    let body = &bytes[HEADER_SIZE..];
    if body.len() % RECORD_SIZE != 0 {
        return Err(format!(
            "truncated record: body {} not multiple of {RECORD_SIZE}",
            body.len()
        ));
    }
    let n = body.len() / RECORD_SIZE;
    let mut records = Vec::with_capacity(n);
    let mut errors: Vec<String> = Vec::new();
    let mut instructions = 0u64;
    let mut events = 0u64;
    for i in 0..n {
        let b = &body[i * RECORD_SIZE..(i + 1) * RECORD_SIZE];
        let mut rec = Record {
            seq: rd_u64(b, 0),
            pc: rd_u64(b, 8),
            next_pc: rd_u64(b, 16),
            insn: rd_u64(b, 24),
            mem_ea: rd_u64(b, 32),
            desc_seq: rd_i64(b, 40),
            aux: rd_i64(b, 48),
            aux2: rd_i64(b, 56),
            class: rd_u16(b, 128),
            len: b[130],
            lane: b[131],
            fiber: b[132],
            flags: b[133],
            nsrc: b[134],
            ndst: b[135],
            ..Default::default()
        };
        for s in 0..4 {
            rec.src_prod[s] = rd_i64(b, 64 + 8 * s);
            rec.src_meta[s] = rd_u32(b, 96 + 4 * s);
        }
        for d in 0..2 {
            rec.dst_meta[d] = rd_u32(b, 112 + 4 * d);
            rec.dst_slot[d] = rd_i32(b, 120 + 4 * d);
        }
        if rec.class >= cls::COUNT {
            errors.push(format!("record {i}: class {} out of range", rec.class));
        }
        if i + 1 == n {
            // END trailer.
            if rec.class != cls::END {
                errors.push("last record is not END trailer".into());
            } else {
                if rec.seq != (n - 1) as u64 {
                    errors.push(format!(
                        "trailer seq {} != records before trailer {}",
                        rec.seq,
                        n - 1
                    ));
                }
                if rec.aux as u64 != instructions || rec.aux2 as u64 != events {
                    errors.push(format!(
                        "trailer counts insn/event {}/{} != counted {instructions}/{events}",
                        rec.aux, rec.aux2
                    ));
                }
            }
            break;
        }
        if rec.seq != i as u64 {
            errors.push(format!("record {i}: seq {} discontinuity", rec.seq));
        }
        if rec.is_event() {
            events += 1;
            if rec.len != 0 {
                errors.push(format!("event {i}: len {} != 0", rec.len));
            }
        } else {
            instructions += 1;
            // Current lengths 2/4/6/8; experimental endpoint
            // (experimental-encoding.md section 9) is fixed
            // 16, LDESC 16 + 8n for n <= 29.
            let len_ok = matches!(rec.len, 2 | 4 | 6 | 8 | 16)
                || (rec.class == cls::LDESC
                    && rec.len > 16
                    && (rec.len - 16) % 8 == 0
                    && rec.len <= 16 + 8 * 29);
            if !len_ok && rec.class != cls::FETCH_FAULT {
                errors.push(format!("record {i}: len {} invalid", rec.len));
            }
        }
        if rec.lane >= 8 || rec.fiber >= 64 {
            errors.push(format!(
                "record {i}: placement lane/fiber {}/{} out of range",
                rec.lane, rec.fiber
            ));
        }
        for s in 0..(rec.nsrc as usize).min(4) {
            let p = rec.src_prod[s];
            if p >= rec.seq as i64 {
                errors.push(format!(
                    "record {i}: producer {p} >= seq {}",
                    rec.seq
                ));
            }
        }
        if rec.desc_seq >= rec.seq as i64 && !(rec.desc_seq == rec.seq as i64 && (rec.is_load_desc() || rec.is_store_desc() || rec.class == cls::PAD)) {
            errors.push(format!(
                "record {i}: desc_seq {} >= seq {}",
                rec.desc_seq, rec.seq
            ));
        }
        if errors.len() > 20 {
            break;
        }
        records.push(rec);
    }
    if !errors.is_empty() {
        return Err(format!(
            "trace validation failed ({} errors): {}",
            errors.len(),
            errors.join("; ")
        ));
    }
    Ok(Trace {
        nlanes,
        meta,
        elf,
        records,
        instructions,
        events,
    })
}
