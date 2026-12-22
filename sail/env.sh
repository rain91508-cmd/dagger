# Sail toolchain setup for whss5. Source this before make:
#   . ./env.sh && make test
# Sail 0.20.3 / OCaml 5.3.0 / z3 4.14.1 live under /Local (the NFS
# home has a file-count quota; z3 is pinned because current z3 needs
# a newer glibc than whss5 provides, and Sail's typechecker shells
# out to z3). Override SAIL_ENV_ROOT if the install moves.
SAIL_ENV_ROOT="${SAIL_ENV_ROOT:-/Local/chenpeng/sail-env}"
export OPAMROOT="$SAIL_ENV_ROOT/opam-root"
export PATH="$SAIL_ENV_ROOT/bin:$PATH"
eval "$(opam env --switch=sail)"
