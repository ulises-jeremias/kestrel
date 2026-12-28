# Selective package.json parsing

Run `v -prod -cc gcc run bench/micro/json_strings` from the repository root.
Each fixture contains a retained name and 128 dependency entries that the parser
must validate and skip. Fixture construction is outside the timer.

| Dependency value | Parses | Before (33b26f4) | Fused SIMD scan | Speedup |
| --- | ---: | ---: | ---: | ---: |
| Short version | 10,000 | 24.445 ms | 18.859 ms | 1.30× |
| Long path | 3,000 | 13.235 ms | 9.372 ms | 1.41× |
| Long path with a late Unicode escape | 3,000 | 62.701 ms | 11.690 ms | 5.36× |

These are median batch times on an Intel Core i5-12400 with V 0.5.3
(515158d) and GCC 16.2.1. Both builds used the same benchmark source and
`-prod -cc gcc`. After one warmup per binary, 15 runs per build alternated
execution order on the same logical CPU. All checksums matched.

The last fixture stresses the old fallback that restarted from the beginning
of each string after finding an escape. These timings measure the parser in
isolation and exclude filesystem access and the rest of compilation.
