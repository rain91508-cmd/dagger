/* Platform layer: Sail C-runtime memory + ELF loading, host
   console/exit, and the simulator syscall convention for ECALL.
   Memory is the runtime byte memory (little-endian); the runtime
   loads the ELF named by -e before main runs and elf_entry()
   returns its entry point. */

val elf_entry = impure { c: "elf_entry", _: "elf_entry" } : unit -> int

enum read_kind = { Read_plain, Read_ifetch }
enum write_kind = { Write_plain }

val __read_mem
  = impure { c: "platform_read_mem", _: "platform_read_mem" }
  : forall 'n 'addrsize, 'n > 0 & 'addrsize in {32, 64}.
    (read_kind, int('addrsize), bits('addrsize), int('n)) -> bits(8 * 'n)

val __write_mem
  = impure { c: "platform_write_mem", _: "platform_write_mem" }
  : forall 'n 'addrsize, 'n > 0 & 'addrsize in {32, 64}.
    (write_kind, int('addrsize), bits('addrsize), int('n), bits(8 * 'n)) -> bool

/* Host hooks implemented in platform.c. */
val host_putchar = impure { c: "dagger_putchar", _: "dagger_putchar" }
  : bits(8) -> unit
val host_exit = impure { c: "dagger_exit", _: "dagger_exit" }
  : bits(64) -> unit
val host_trace_enabled = impure { c: "dagger_trace_enabled", _: "dagger_trace_enabled" }
  : unit -> bool
val host_check_contract_enabled
  = impure { c: "dagger_check_contract_enabled",
             _: "dagger_check_contract_enabled" }
  : unit -> bool

/* Experimental mode (DAGGER_EXP / DAGGER_EXP_LIMITS,
   platform.c): host_exp_limit(id) returns the limit for the
   id table in experimental-encoding.md, endpoint defaults. */
val host_exp_enabled
  = impure { c: "dagger_exp_enabled", _: "dagger_exp_enabled" }
  : unit -> bool
val host_exp_limit
  = impure { c: "dagger_exp_limit", _: "dagger_exp_limit" }
  : bits(64) -> bits(64)

function mem_read8(addr : xlenbits) -> bits(8) =
  __read_mem(Read_plain, 64, addr, 1)

function mem_read64(addr : xlenbits) -> xlenbits =
  __read_mem(Read_ifetch, 64, addr, 8)

function mem_write8(addr : xlenbits, value : bits(8)) -> unit = {
  let _ = __write_mem(Write_plain, 64, addr, 1, value);
  ()
}

/* Architectural trap, with the simulator platform convention for
   the no-handler case: the encoding doc transfers to tvec = 0
   (PC 0) when no handler is installed (S7.11); a simulator that
   did that would loop in zeroed memory, so the skeleton instead
   reports the trap and halts with exit code 128 + cause. With a
   handler installed the architectural path is taken exactly. */
function raise_trap_cursor(cause : int, fault_addr : xlenbits,
                           epc : xlenbits, saved_cursor : int) -> unit = {
  if trace_enabled
  then trace_trap(to_bits64(cause), fault_addr, epc,
                  to_bits64(pack_cursor(
                    fdiv_int(saved_cursor, 128),
                    fmod_int(saved_cursor, 128))))
  else ();
  trap_entry_saved(cause, fault_addr, epc, saved_cursor);
  if tvec == 0x0000000000000000 then {
    print_endline("dagger: trap with no handler installed");
    print_int("  tcause = ", cause);
    print_bits("  tepc   = ", epc);
    print_bits("  tfaddr = ", fault_addr);
    halted = true;
    exit_code = 128 + cause
  } else ()
}

function raise_trap(cause : int, fault_addr : xlenbits, epc : xlenbits) -> unit =
  raise_trap_cursor(cause, fault_addr, epc, cursor)

/* ECALL (S7.12 ABI): number at cursor-lane hand-0 distance 0,
   args at distances 1-6, one return value published to hand 0
   before resume. With a handler installed (tvec != 0) ECALL is
   the architectural trap (cause 3, tepc = next instruction).
   With no handler, the simulator services a minimal syscall set
   directly -- the usual bare-metal simulator convention.
   Syscall numbers are runtime-defined by the ABI; the skeleton
   uses the Linux/RISC-V numbers write = 64, exit = 93. */
function handle_ecall() -> unit = {
  if tvec != 0x0000000000000000 then {
    raise_trap(3, 0x0000000000000000, cur_pc + to_bits64(cur_len))
  } else {
    let lane = cursor_lane();
    let num = unsigned(read_ring(lane, 0, 0));
    if num == 93 then {
      exit_code = signed(read_ring(lane, 0, 1));
      halted = true
    } else if num == 64 then {
      let buf = read_ring(lane, 0, 2);
      let len = unsigned(read_ring(lane, 0, 3));
      var i : int = 0;
      while i < len {
        host_putchar(mem_read8(buf + to_bits64(i)));
        i = i + 1
      };
      write_ring(lane, 0, to_bits64(len));
      nextPC = cur_pc + to_bits64(cur_len)
    } else {
      /* -ENOSYS, negative-errno convention (S7.12). */
      write_ring(lane, 0, sub_bits(0x0000000000000000, to_bits64(38)));
      nextPC = cur_pc + to_bits64(cur_len)
    }
  }
}

function handle_ebreak() -> unit =
  raise_trap(4, 0x0000000000000000, cur_pc + to_bits64(cur_len))
