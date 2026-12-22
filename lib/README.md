# Files that the compiler reads

`tools/release.sh` copies them next to the program, which looks for them there.

- `lib*.d.ts`, 116 files, are exact copies of `tsc/internal/bundled/libs` in microsoft/TypeScript at
  `37bcb0e907ba5311a7f012e9d105a3fbe6da7922` (2026-12-08, typescript@7.2.0-dev.20261208.1).
- `loc/*.json.gz` are its translated messages, from `tsc/internal/diagnostics/loc`. Only a run with `--locale` reads one.

Copyright (c) Microsoft Corporation. Licensed under the Apache License, Version 2.0: [LICENSE.txt](LICENSE.txt), with
TypeScript's [NOTICE.txt](NOTICE.txt).
