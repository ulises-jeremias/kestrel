module mem_diag_fs

import src.diag
import src.mem
import src.scanner

fn test_wave43_linemap_u8x32_chunk_boundary_parity() {
	// 1. CRLF spanning 15/16, 31/32, and 47/48 boundaries
	for pad in [14, 15, 30, 31, 46, 47, 62, 63, 64, 65] {
		prefix := 'a'.repeat(pad)
		src := '${prefix}\r\n${prefix}\r${prefix}\n${prefix}\u2028${prefix}\u2029${prefix}€tail'
		lm := diag.new_line_map(src)
		assert !lm.is_ascii
		assert lm.line_count() == 6
		// Verify every line start matches scalar reference
		mut expected := [i32(0)]
		mut i := 0
		for i < src.len {
			b := src[i]
			if b == `\n` {
				i++
				expected << i32(i)
			} else if b == `\r` {
				if i + 1 < src.len && src[i + 1] == `\n` {
					i += 2
				} else {
					i++
				}
				expected << i32(i)
			} else if b == 0xe2 && i + 2 < src.len && src[i + 1] == 0x80
				&& (src[i + 2] == 0xa8 || src[i + 2] == 0xa9) {
				i += 3
				expected << i32(i)
			} else {
				i++
			}
		}
		assert lm.line_starts == expected
	}

	// 2. is_ascii accuracy across 32B chunk, 16B tail, and <16B tail
	for total_len in [35, 50, 75] {
		ascii_src := 'x'.repeat(total_len)
		lm_ok := diag.new_line_map(ascii_src)
		assert lm_ok.is_ascii
		assert lm_ok.line_count() == 1

		for hi_pos in [0, 15, 16, 31, 32, total_len - 1] {
			mut b := ascii_src.bytes()
			b[hi_pos] = 0xc3
			lm_hi := diag.new_line_map_bytes(b)
			assert !lm_hi.is_ascii
		}
	}
}

fn test_wave43_scanner_skip_trivia_and_multiline_comment_newline_flag() {
	// Test skip_trivia_ex SIMD spaces/tabs, single-line comments, U+2028/false-0xe2, and block comments
	pad := ' '.repeat(24)
	txt := '${pad}// euro € before eol\n\t\t\t/* block\n * mid */  /*! keep */   foo'
	pos := scanner.skip_trivia(txt, 0)
	assert txt[pos..] == 'foo'

	// Verify tok_preceding_line_break on multi-line comments both mid-line and after '\n'
	src := 'const a = 1; /* same\nline */ const b = 2;\n/* after_nl */ const c = 3; /* one_line */ const d = 4;'
	atoms := mem.new_atom_table()
	mut sc := scanner.new_scanner(src, .standard, .es_next, atoms)
	defer {
		sc.free()
	}
	mut const_idx := 0
	for {
		tok := sc.scan()
		if tok == .end_of_file {
			break
		}
		if tok == .const_keyword {
			match const_idx {
				0 {
					assert !sc.has_preceding_line_break()
				}
				1 {
					assert sc.has_preceding_line_break()
				}
				2 {
					assert sc.has_preceding_line_break()
				}
				3 {
					assert !sc.has_preceding_line_break()
				}
				else {
					assert false
				}
			}
			const_idx++
		}
	}
	assert const_idx == 4
}

fn test_wave43_swiss_map_defer_empty_prefetch_and_batched_shared_room() {
	mut sm := mem.new_swiss_map_u64[u32](64)
	defer {
		sm.free()
	}
	for i in u64(1) .. u64(500) {
		sm.set(i * 1000003 + 7, u32(i))
	}
	for i in u64(1) .. u64(250) {
		assert sm.delete(i * 1000003 + 7)
	}
	for i in u64(1) .. u64(500) {
		if i < 250 {
			assert sm.get(i * 1000003 + 7) == none
		} else {
			assert (sm.get(i * 1000003 + 7) or { u32(0) }) == u32(i)
		}
	}

	// Verify batched room (step=4 for homes < 256, step=16 for homes >= 256) under concurrent grow
	mut sset := mem.new_shared_handle_set_total(64)
	defer {
		sset.free()
	}
	mut pmap := mem.new_shared_pair_map_total(64)
	defer {
		pmap.free()
	}
	worker := fn (tid int, s_ptr voidptr, m_ptr voidptr) {
		mut s := unsafe { &mem.SharedHandleSet(s_ptr) }
		mut m := unsafe { &mem.SharedPairMap(m_ptr) }
		for i in 1 .. 1201 {
			k := (u64(tid + 1) << 36) | u64(i)
			assert m.insert_or_get(k, u32(i)) == u32(i)
			h := u32(((tid + 1) << 20) | i)
			v := u32(h ^ 0x123456)
			assert s.find_or_insert_ctx(h, voidptr(&v), fn (ctx voidptr, val u32) bool {
				return val == unsafe { *(&u32(ctx)) }
			}, fn (ctx voidptr) u32 {
				return unsafe { *(&u32(ctx)) }
			}) == v
		}
	}
	mut threads := []thread{}
	for t in 0 .. 4 {
		threads << spawn worker(t, voidptr(sset), voidptr(pmap))
	}
	for th in threads {
		th.wait()
	}
	assert pmap.count() == 4800
	assert sset.count() == 4800
}
