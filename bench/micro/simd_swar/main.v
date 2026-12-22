module main

import bench.micro.core
import time

fn build_ts_corpus(target_bytes int) []u8 {
	unit := 'export interface CompilerNodeData<T extends string> { readonly kind: number; readonly identifierNameFooBar: T; /* comment spanning multiple words without closing star yet */ text: "some typical typescript literal string value without escapes"; }\n'.bytes()
	mut buf := []u8{cap: target_bytes + unit.len}
	for buf.len < target_bytes {
		buf << unit
	}
	return buf
}

fn main() {
	buf := build_ts_corpus(4 * 1024 * 1024) // 4 MiB
	rounds := 50 // 200 MiB scanned per kernel
	tbl := core.make_ident_table()

	// 1. Newline counting (LineMap / line-comment scanning)
	// Slice slightly differently per round so compilers cannot hoist pure calls.
	mut sw := time.new_stopwatch()
	mut chk1 := 0
	for r in 0 .. rounds {
		chk1 += core.scan_newlines_swar(buf[r..buf.len - rounds + r])
	}
	nl_swar_ms := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut chk2 := 0
	for r in 0 .. rounds {
		chk2 += core.scan_newlines_simd(buf[r..buf.len - rounds + r])
	}
	nl_simd_ms := f64(sw.elapsed().microseconds()) / 1000.0

	// 2. String literal scanning across all quotes in corpus
	mut q_positions := []int{}
	for i, b in buf {
		if b == `"` && (i == 0 || buf[i - 1] != `:`) {
			// collect start of string literals after opening quote
			if i + 20 < buf.len && buf[i + 1] == `s` {
				q_positions << (i + 1)
			}
		}
	}
	sw = time.new_stopwatch()
	mut chk3 := 0
	for r in 0 .. rounds {
		sub := buf[r..buf.len - rounds + r]
		for p in q_positions {
			if p - r >= 0 && p - r < sub.len {
				chk3 += core.find_string_end_swar(sub, p - r)
			}
		}
	}
	str_swar_ms := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut chk4 := 0
	for r in 0 .. rounds {
		sub := buf[r..buf.len - rounds + r]
		for p in q_positions {
			if p - r >= 0 && p - r < sub.len {
				chk4 += core.find_string_end_simd(sub, p - r)
			}
		}
	}
	str_simd_ms := f64(sw.elapsed().microseconds()) / 1000.0

	// 3. Block comment scanning
	mut bc_positions := []int{}
	for i := 0; i + 2 < buf.len; i++ {
		if buf[i] == `/` && buf[i + 1] == `*` {
			bc_positions << (i + 2)
		}
	}
	sw = time.new_stopwatch()
	mut chk5 := 0
	for r in 0 .. rounds {
		sub := buf[r..buf.len - rounds + r]
		for p in bc_positions {
			if p - r >= 0 && p - r < sub.len {
				chk5 += core.find_block_comment_end_swar(sub, p - r)
			}
		}
	}
	bc_swar_ms := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut chk6 := 0
	for r in 0 .. rounds {
		sub := buf[r..buf.len - rounds + r]
		for p in bc_positions {
			if p - r >= 0 && p - r < sub.len {
				chk6 += core.find_block_comment_end_simd(sub, p - r)
			}
		}
	}
	bc_simd_ms := f64(sw.elapsed().microseconds()) / 1000.0

	// 4. Identifier run scanning
	mut id_positions := []int{}
	for i := 0; i + 20 < buf.len; i++ {
		if buf[i] == `C` && buf[i + 1] == `o` && buf[i + 2] == `m` {
			id_positions << i
		}
	}
	sw = time.new_stopwatch()
	mut chk7 := 0
	for r in 0 .. rounds {
		sub := buf[r..buf.len - rounds + r]
		for p in id_positions {
			if p - r >= 0 && p - r < sub.len {
				chk7 += core.scan_ident_table(sub, p - r, &tbl)
			}
		}
	}
	id_tbl_ms := f64(sw.elapsed().microseconds()) / 1000.0

	sw = time.new_stopwatch()
	mut chk8 := 0
	for r in 0 .. rounds {
		sub := buf[r..buf.len - rounds + r]
		for p in id_positions {
			if p - r >= 0 && p - r < sub.len {
				chk8 += core.scan_ident_swar(sub, p - r, &tbl)
			}
		}
	}
	id_swar_ms := f64(sw.elapsed().microseconds()) / 1000.0

	// Adjust expected chk comparisons for r offset symmetry (chk1==chk2, chk3==chk4, chk5==chk6, chk7==chk8)
	println('nl_swar_ms=${nl_swar_ms:.2f} nl_simd_ms=${nl_simd_ms:.2f} str_swar_ms=${str_swar_ms:.2f} str_simd_ms=${str_simd_ms:.2f} bc_swar_ms=${bc_swar_ms:.2f} bc_simd_ms=${bc_simd_ms:.2f} id_tbl_ms=${id_tbl_ms:.2f} id_swar_ms=${id_swar_ms:.2f} chk=${chk1 == chk2 && chk3 == chk4 && chk5 == chk6 && chk7 == chk8}')
}
