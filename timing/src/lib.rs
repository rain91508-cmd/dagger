//! DAGGER cycle-approximate timing model, stage 2: RIO
//! earliest-issue replay over Sail binary traces, extensible
//! component framework. Design + rulings: docs/design/timing-model.md.

pub mod components;
pub mod core;
pub mod profile;
pub mod trace;

pub use core::{run, run_with_options, Report, StallReport};
pub use profile::Profile;
pub use trace::{parse_trace, read_trace, Trace};
