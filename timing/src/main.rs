//! dagger-timing CLI: replay a Sail trace (file or pipe fd via
//! stdin "-") under a versioned profile (+ optional delta files).
//!
//! Usage:
//!   dagger-timing --profile profiles/dagger-base-v1.toml \
//!       [--delta sweep.toml]... [--json] <trace.dgtr | ->

use dagger_timing::{read_trace, run_with_options, Profile};
use std::io::Read;
use std::process::ExitCode;
use std::time::Instant;

fn main() -> ExitCode {
    match real_main() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("dagger-timing: {e}");
            ExitCode::FAILURE
        }
    }
}

fn real_main() -> Result<(), String> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let mut profile_path: Option<String> = None;
    let mut delta_paths: Vec<String> = Vec::new();
    let mut json = false;
    let mut stall_counters = false;
    let mut trace_path: Option<String> = None;
    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--profile" => {
                i += 1;
                profile_path = Some(args.get(i).cloned().ok_or("--profile needs a path")?);
            }
            "--delta" => {
                i += 1;
                delta_paths.push(args.get(i).cloned().ok_or("--delta needs a path")?);
            }
            "--json" => json = true,
            "--stall-counters" => stall_counters = true,
            "-h" | "--help" => {
                println!(
                    "usage: dagger-timing --profile <profile.toml> [--delta <delta.toml>]... [--json] [--stall-counters] <trace.dgtr | ->"
                );
                return Ok(());
            }
            other if !other.starts_with('-') || other == "-" => {
                if trace_path.is_some() {
                    return Err("multiple trace paths".into());
                }
                trace_path = Some(other.to_string());
            }
            other => return Err(format!("unknown argument {other}")),
        }
        i += 1;
    }
    let profile_path = profile_path.ok_or("--profile is required (ruling 7: no unprofiled numbers)")?;
    let trace_path = trace_path.ok_or("trace path required (file or - for pipe/stdin)")?;

    let profile_name = std::path::Path::new(&profile_path)
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| profile_path.clone());
    let text = std::fs::read_to_string(&profile_path)
        .map_err(|e| format!("read profile {profile_path}: {e}"))?;
    let mut profile = Profile::parse(&profile_name, &text)?;
    for d in &delta_paths {
        let dname = std::path::Path::new(d)
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_else(|| d.clone());
        let dtext = std::fs::read_to_string(d).map_err(|e| format!("read delta {d}: {e}"))?;
        profile.merge(&Profile::parse(&dname, &dtext)?);
    }

    let trace = if trace_path == "-" {
        let stdin = std::io::stdin();
        read_trace(stdin.lock())?
    } else {
        let f = std::fs::File::open(&trace_path)
            .map_err(|e| format!("open trace {trace_path}: {e}"))?;
        read_trace(std::io::BufReader::new(f))?
    };

    let t0 = Instant::now();
    let report = run_with_options(&trace, &profile, stall_counters)?;
    let elapsed = t0.elapsed();
    let mips = if elapsed.as_secs_f64() > 0.0 {
        report.instructions as f64 / elapsed.as_secs_f64() / 1e6
    } else {
        0.0
    };

    // Build output then write once, ignoring broken pipe (head).
    let mut out = String::new();
    macro_rules! println {
        () => { out.push('\n') };
        ($($a:tt)*) => { out.push_str(&format!($($a)*)); out.push('\n') };
    }
    if json {
        println!("{{");
        println!("  \"profile\": {:?},", report.profile);
        println!("  \"trace_meta\": {:?},", report.trace_meta);
        println!("  \"trace_elf\": {:?},", report.trace_elf);
        println!("  \"instructions\": {},", report.instructions);
        println!("  \"events\": {},", report.events);
        println!("  \"cycles\": {},", report.cycles);
        println!("  \"cpi\": {:.4},", report.cpi());
        println!("  \"ipc\": {:.4},", report.ipc());
        println!("  \"replay_mips\": {:.2},", mips);
        println!("  \"cpi_stack\": {{");
        let n = report.cpi_stack.len();
        for (idx, (k, v)) in report.cpi_stack.iter().enumerate() {
            println!(
                "    {:?}: {}{}",
                k,
                v,
                if idx + 1 == n { "" } else { "," }
            );
        }
        println!("  }},");
        if let Some(stall) = &report.stall {
            println!("  \"stall_counters\": {{");
            println!("    \"ideal_cycles\": {},", stall.ideal_cycles);
            println!("    \"ideal_breakdown\": {{");
            let n = stall.ideal_breakdown.len();
            for (idx, (k, v)) in stall.ideal_breakdown.iter().enumerate() {
                println!(
                    "      {:?}: {}{}",
                    k,
                    v,
                    if idx + 1 == n { "" } else { "," }
                );
            }
            println!("    }},");
            println!("    \"stalls\": {{");
            let n = stall.stalls.len();
            for (idx, (k, v)) in stall.stalls.iter().enumerate() {
                println!(
                    "      {:?}: {}{}",
                    k,
                    v,
                    if idx + 1 == n { "" } else { "," }
                );
            }
            println!("    }},");
            println!(
                "    \"interaction_overlap\": {},",
                stall.interaction_overlap
            );
            println!(
                "    \"isa_fixed_critical_path\": {},",
                stall.isa_fixed_critical_path
            );
            println!("    \"total_cycles\": {}", stall.total_cycles);
            println!("  }},");
        }
        println!("  \"stats\": {{");
        let n = report.stats.len();
        for (idx, (k, v)) in report.stats.iter().enumerate() {
            println!(
                "    {:?}: {}{}",
                k,
                v,
                if idx + 1 == n { "" } else { "," }
            );
        }
        println!("  }}");
        println!("}}");
    } else {
        println!("profile:      {}", report.profile);
        println!("trace meta:   {}", report.trace_meta);
        println!("trace elf:    {}", report.trace_elf);
        println!("instructions: {}", report.instructions);
        println!("events:       {}", report.events);
        println!("cycles:       {}", report.cycles);
        println!("cpi:          {:.4}", report.cpi());
        println!("ipc:          {:.4}", report.ipc());
        println!("replay:       {:.2} MIPS", mips);
        println!("cpi stack (cycles, sums to total):");
        for (k, v) in &report.cpi_stack {
            let pct = if report.cycles > 0 {
                100.0 * *v as f64 / report.cycles as f64
            } else {
                0.0
            };
            println!("  {k:<12} {v:>12}  {pct:5.1}%");
        }
        if let Some(stall) = &report.stall {
            let pct = |v: i64| {
                if report.cycles > 0 {
                    100.0 * v as f64 / report.cycles as f64
                } else {
                    0.0
                }
            };
            println!(
                "stall counters vs ideal machine (ideal + stalls + interaction = total):"
            );
            println!(
                "  ideal cycles (ISA/fixed-latency upper boundary): {}  {:.1}%",
                stall.ideal_cycles,
                pct(stall.ideal_cycles)
            );
            for (k, v) in &stall.ideal_breakdown {
                if *v != 0 {
                    println!("    isa.{k:<28} {v:>12}  {:5.1}%", pct(*v));
                }
            }
            for (k, v) in &stall.stalls {
                if *v != 0 {
                    println!("  stall.{k:<30} {v:>12}  {:5.1}%", pct(*v));
                }
            }
            println!(
                "  interaction_overlap (stall hidden under ideal latency): {}  {:.1}%",
                stall.interaction_overlap,
                pct(stall.interaction_overlap)
            );
            println!(
                "  isa fixed on real critical path: {}  {:.1}%",
                stall.isa_fixed_critical_path,
                pct(stall.isa_fixed_critical_path)
            );
            println!("  total cycles: {}", stall.total_cycles);
        }
        println!("stats:");
        for (k, v) in &report.stats {
            println!("  {k:<36} {v}");
        }
    }
    use std::io::Write;
    let _ = std::io::stdout().write_all(out.as_bytes());
    Ok(())
}

#[allow(dead_code)]
fn _unused(_: &dyn Read) {}
