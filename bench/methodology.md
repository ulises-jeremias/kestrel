# Kestrel Benchmarking Methodology

## 1. Quiet-Host & Environment Rules
- Authoritative benchmarks MUST run on a quiet host with no background compiles, package installs, or competing CPU/memory loads (`other_programs_cpus / cpus <= 0.05` target; runs exceeding `0.25` are invalid).
- All environment variables are scrubbed (`LC_ALL=C.UTF-8`, `TZ=UTC`, `PATH=/usr/bin:/bin`, `HOME=$HOME`).
- Every binary receives identical CLI flags: `-p <tsconfig> --noEmit --incremental false --pretty false` (plus `--composite false` for the 5 `t3code` projects). `bun check` uses `--no-pretty --all --no-script`.
- Transparent Huge Pages (`enabled` & `defrag`) and CPU scaling governor are recorded in every `result.json`.

## 2. Statistical Protocol
- **Rounds:** Minimum **24 timed rounds** after >=1 untimed warmup round (`--runs 24 --warmup 1`).
- **Counterbalanced Order:** Each round randomizes/alternates execution order across binaries (reversing order on odd rounds for pairs; seeded Fisher-Yates shuffle for >2 tools) to eliminate thermal drift and cache-warming bias.
- **Paired Ratios & Confidence Intervals:** Speed ratios (`candidate / baseline`, `< 1.0` = Kestrel faster) are computed per round (`m_i / b_i`) and summarized by the median ratio and exact **non-parametric sign-test >=95% confidence interval**. Cross-project aggregates use the **geometric mean** of project median ratios.
- **A/A Noise Calibration:** Before claiming small (<5%) improvements, run `python3 bench/suite/run.py --aa --runs 24` (baseline against itself) to establish the host noise floor.

## 3. Correctness & Work-Count Gate (No Ratio Without Equivalence)
- Every timed run MUST produce the exact same exit code, stdout, and stderr as the baseline (or identical `(file, line, col, code)` diagnostics when comparing across TS versions in `others.py`).
- `--extendedDiagnostics` (`Files`, `Lines`, `Identifiers`, `Symbols`, `Types`, `Instantiations`) must match identically in `default` and `--singleThreaded` modes (`--fast` requires `>= 80%` of baseline Symbols/Types).

## 4. `rusty-rattle-cargo` vs Published `ts-rattle` Caveat
- Local `rusty-rattle-cargo` is compiled with `rustc 1.95.0` (`cargo build --release --target x86_64-unknown-linux-gnu`), NOT with the `rattle` compiler (`ts-rattle` `main`).
- Published `ts-rattle` (`7816fdb`) numbers (`0.856s` VS Code `--fast`, `1.518s` default on EPYC 4345P) are cited separately with explicit machine and compiler disclosures and are never conflated with `rusty-rattle-cargo`.
