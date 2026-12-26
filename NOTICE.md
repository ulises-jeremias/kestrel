# Notices & Upstream Provenance

Kestrel is licensed under the [MIT License](LICENSE).

Kestrel is a clean-room native V implementation informed by and compatible with TypeScript 7 (`typescript-go` / `TypeScript`), and incorporates unmodified standard library declaration and localization files along with architectural concepts and algorithms derived from upstream open-source projects. Each upstream component retains its original copyright and license notices below.

## Pinned Upstream Provenance

| Project | Revision / Pin | License |
|---|---|---|
| `microsoft/typescript-go` | `89d5d5b2849a0db0957065889ca58536fa6d2e4a` | Apache-2.0 |
| `microsoft/TypeScript` | `37bcb0e907ba5311a7f012e9d105a3fbe6da7922` (TS `7.2.0-dev.20261208.1`) | Apache-2.0 |
| `pingdotgg/ts-rattle` (`main`) | `7816fdbcce30d89ebb68157f62fccedd50874434` | MIT |
| `pingdotgg/ts-rattle` (`origin/rusty-rattle`) | `8b3c3541572c84c2cc52c5ad210a009c75c7e3d9` | MIT |
| `pingdotgg/ts-rust` (PR #215, `v0.9.0`) | `d1892731fa08bec8d5d3c3dbee8dd8a047e5b5ec` | MIT |
| `microsoft/vscode-languageserver-node` | LSP meta model | MIT |
| `golang/go` & `golang.org/x/text` | Stdlib / text algorithms | BSD-3-Clause |
| Unicode / CLDR | Character & collation tables | Unicode-3.0 |
| `vlang/v` | `65b09660c11fd782c1ba6e54e014bfc0c4be1c0f` (`V 0.5.3 65b0966`) | MIT |

## TypeScript & `typescript-go`

Copyright (c) Microsoft Corporation. Licensed under the Apache License, Version 2.0.

- Kestrel implements TypeScript 7 compiler semantics, AST kinds, diagnostic messages, module resolution, type checking, emit, build mode, and LSP/API behavior compatible with [microsoft/TypeScript](https://github.com/microsoft/TypeScript) and [microsoft/typescript-go](https://github.com/microsoft/typescript-go).
- The standard library declaration files (`lib/lib*.d.ts`) and localized diagnostic JSON archives (`lib/loc/*.json.gz`) in `lib/` are copied unmodified from TypeScript (via `pingdotgg/ts-rattle` commit `7816fdbcce30d89ebb68157f62fccedd50874434`).

Licenses and third-party notices:
- [licenses/TypeScript-LICENSE.txt](licenses/TypeScript-LICENSE.txt)
- [licenses/TypeScript-NOTICE.txt](licenses/TypeScript-NOTICE.txt)
- [lib/LICENSE.txt](lib/LICENSE.txt)
- [lib/NOTICE.txt](lib/NOTICE.txt)

## `ts-rattle` and `ts-rust`

Copyright (c) 2026 T3 Tools Inc. Licensed under the MIT License.

Kestrel draws architectural inspiration (such as 32-bit handle indexing, class/slot AST compaction, per-thread name caches, sharded shared tables, and `--fast` shared-store work-stealing) and benchmark methodology from [pingdotgg/ts-rattle](https://github.com/pingdotgg/ts-rattle) and [pingdotgg/ts-rust](https://github.com/pingdotgg/ts-rust). All compiler code in Kestrel is written genuinely in V without runtime delegation or handwritten C/Rust cores.

License: [licenses/ts-rattle-LICENSE.txt](licenses/ts-rattle-LICENSE.txt)

## Language Server Protocol Meta Model (`vscode-languageserver-node`)

Copyright (c) Microsoft Corporation. Licensed under the MIT License.

LSP protocol definitions and schema shapes follow the meta model from [microsoft/vscode-languageserver-node](https://github.com/microsoft/vscode-languageserver-node).

License: [licenses/vscode-languageserver-node-LICENSE.txt](licenses/vscode-languageserver-node-LICENSE.txt)

## Go Standard Library & `golang.org/x/text`

Copyright (c) 2009 The Go Authors. Licensed under the BSD 3-Clause License.

Algorithms for path normalization, sorting, JSON/UTF-8 handling, and text collation/normalization follow Go standard library and `golang.org/x/text` specifications.

License: [licenses/Go-LICENSE.txt](licenses/Go-LICENSE.txt)

## Unicode Data

Copyright (c) Unicode, Inc. Licensed under the Unicode License v3.

Character property, normalization, and identifier classification tables follow Unicode and CLDR data.

License: [licenses/Unicode-LICENSE.txt](licenses/Unicode-LICENSE.txt)

## V Compiler & Standard Library (`vlang/v`)

Copyright (c) 2019-2024 Alexander Medvednikov and V contributors. Licensed under the MIT License.

Kestrel is written in V and compiles against V `0.5.3` and `vlib`.

License: [licenses/v-LICENSE.txt](licenses/v-LICENSE.txt)

## Visual Branding & Logo (`assets/kestrel-logo.svg`, `site/assets/kestrel-logo.svg`)

`assets/kestrel-logo.svg`, `assets/kestrel-logo.png`, and `site/assets/kestrel-logo.svg` are original vector artwork created for Kestrel and released under the [MIT License](LICENSE). Their visual design draws inspiration from:
- The TypeScript rounded square badge and `TS` corner motif (`#3178C6`).
- [vlang/v-logo](https://github.com/vlang/v-logo) (MIT License, Copyright (c) 2019 Don Alfons Nisnoni) for the overlapping two-tone geometric `V` geometry and blue slate palette.
- [vlang/v-mascot](https://github.com/vlang/v-mascot) (Veasel, CC-BY-NC 4.0) as palette and outline-style reference only — Kestrel's falcon mascot is original artwork and no `v-mascot` assets or derivatives are redistributed.
