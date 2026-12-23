/* Entry point and step loop. The Sail C runtime loads the ELF
   named by -e and elf_entry() returns its entry point. Optional
   per-instruction trace via DAGGER_TRACE=1 in the environment. */

function step() -> unit = {
  cur_pc = PC;
  cur_len = 2;
  /* Instruction-fetch fault, cause 6 (ambiguity ruling 7): odd PC
     faults before decode; the platform map faults address 0
     (ruling 12). tepc = tfaddr = faulting PC. */
  if PC[0] == 0b1 | PC == 0x0000000000000000 then {
    if trace_enabled
    then trace_begin(PC, to_bits64(2), 0x0000000000000000,
                     to_bits64(33))   /* FETCH_FAULT */
    else ();
    raise_trap(6, PC, PC);
    if trace_enabled
    then trace_end(nextPC, to_bits64(cursor_packed()), halted) else ();
    PC = nextPC;
    csr_instret = csr_instret + 0x0000000000000001;
    csr_cycle = csr_cycle + 0x0000000000000001;
    csr_time = csr_cycle
  } else {
  if exp_mode then {
    /* Experimental fixed 128-bit fetch (experimental-encoding.md). */
    let lo = mem_read64(PC);
    let hi = mem_read64(PC + to_bits64(8));
    cur_len = if xfield(lo, 0, 8) == 20
              then 16 + 8 * (xfield(hi, 39, 5) + 1) else 16;
    if host_trace_enabled() then {
      print_bits("pc = ", cur_pc);
      print_int("  len = ", cur_len);
      print_bits("  insn = ", lo)
    } else ();
    if trace_enabled
    then trace_begin(cur_pc, to_bits64(cur_len), lo,
                     to_bits64(exp_trace_class(lo)))
    else ();
    execute_exp(lo, hi);
    if trace_enabled
    then trace_end(nextPC, to_bits64(cursor_packed()), halted)
    else ();
    PC = nextPC;
    csr_instret = csr_instret + 0x0000000000000001;
    csr_cycle = csr_cycle + 0x0000000000000001;
    csr_time = csr_cycle
  } else {
  let insn = mem_read64(PC);
  let instr = decode(insn);
  if host_trace_enabled() then {
    print_bits("pc = ", cur_pc);
    print_int("  len = ", cur_len);
    print_bits("  insn = ", insn)
  } else ();
  if trace_enabled
  then trace_begin(cur_pc, to_bits64(cur_len), insn,
                   to_bits64(trace_class(instr)))
  else ();
  execute(instr);
  if trace_enabled
  then trace_end(nextPC, to_bits64(cursor_packed()), halted) else ();
  PC = nextPC;
  csr_instret = csr_instret + 0x0000000000000001;
  csr_cycle = csr_cycle + 0x0000000000000001;
  csr_time = csr_cycle   /* simulator ties time to cycle (S7.9) */
  }
  }
}

function main() -> unit = {
  try {
    reset_state(to_bits64(elf_entry()));
    exp_mode = host_exp_enabled();
    if exp_mode then {
      lim_lanes = unsigned(host_exp_limit(to_bits64(0)));
      lim_hands = unsigned(host_exp_limit(to_bits64(1)));
      lim_fibers = unsigned(host_exp_limit(to_bits64(2)));
      lim_reach = unsigned(host_exp_limit(to_bits64(3)));
      lim_remote = unsigned(host_exp_limit(to_bits64(4)));
      lim_dest = unsigned(host_exp_limit(to_bits64(5)));
      lim_alias = unsigned(host_exp_limit(to_bits64(6)));
      lim_stream = unsigned(host_exp_limit(to_bits64(7)));
      lim_result = unsigned(host_exp_limit(to_bits64(8)));
      lim_loadwin = unsigned(host_exp_limit(to_bits64(9)));
      lim_storewin = unsigned(host_exp_limit(to_bits64(10)));
      lim_descwin = unsigned(host_exp_limit(to_bits64(11)));
      lim_mailbox = unsigned(host_exp_limit(to_bits64(12)));
      lim_dep = unsigned(host_exp_limit(to_bits64(13)));
      lim_link = unsigned(host_exp_limit(to_bits64(14)));
      lim_offset = unsigned(host_exp_limit(to_bits64(15)));
      lim_remotewrite = unsigned(host_exp_limit(to_bits64(16)));
      lim_remotehands = unsigned(host_exp_limit(to_bits64(17)))
    } else ();
    trace_enabled = trace_init(to_bits64(
      if exp_mode then lim_lanes else nlanes));
    check_contract_enabled = host_check_contract_enabled();
    var steps : int = 0;
    while halted == false {
      if steps >= 10000000
      then contract_breach("step limit exceeded (10000000)")
      else step();
      steps = steps + 1
    };
    /* A completable checked-contract obligation fires even on a
       trap-halt exit path; an incompletable one (phases the trap
       squashed) does not mask the trap report. ECALL exits are
       already gated by the drain in drain_memory(). */
    evaluate_pending_checks();
    host_exit(to_bits64(exit_code))
  } catch {
    Error_contract_breach(s) => {
      print_endline(concat_str("dagger: contract breach: ", s));
      host_exit(to_bits64(4))
    },
    Error_checked_contract(s) => {
      print_endline(concat_str(
        "dagger: checked contract failure: ", s));
      host_exit(to_bits64(5))
    }
  }
}
