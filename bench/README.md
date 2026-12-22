# Kestrel Benchmarks

## Directory Layout
- `bench/micro/` — M0 pure-V microbenchmarks (`atomics`, `simd_swar`, `gc_arena`).
- `bench/suite/run.py` — 24+ round counterbalanced benchmark runner against a baseline (`--aa` for A/A calibration).
- `bench/suite/others.py` — Multi-competitor comparison (`tsc 7.1.2`, `bun 1.5.0`, `tsrs 7.1.0`, `ts-rust 0.8.0`, `ts-rust-pr215`, `rusty-rattle-cargo`, `tsgo`).
- `bench/methodology.md` — Statistical rules, quiet-host rules, and baseline disclosures.
- `bench/scoreboard.md` — Official 7-column scoreboard (`Project | Competitor | V | Ratio | Confidence | Status | Bottleneck`).

## Quick Usage
```bash
# Dry-run workspace & toolchain check
python3 bench/suite/run.py --dry-run
python3 bench/suite/others.py --dry-run

# A/A host noise calibration
python3 bench/suite/run.py --aa --runs 12

# Full 24-round counterbalanced suite (run on quiet host once build/kestrel exists)
python3 bench/suite/run.py kestrel=build/kestrel --runs 24 --modes default,fast,single
python3 bench/suite/others.py kestrel=build/kestrel kestrel-fast=build/kestrel,--fast --runs 24
```
