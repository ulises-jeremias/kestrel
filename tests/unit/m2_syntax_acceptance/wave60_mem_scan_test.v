module m2_syntax_acceptance

import os
import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn test_wave60_syntax_kind_bitmasks_and_u16_bounds() {
	assert ast.kind_first_statement_u16 == u16(ast.kind_first_statement)
	assert ast.kind_last_statement_u16 == u16(ast.kind_last_statement)

	for raw in 0 .. ast.syntax_kind_count {
		k := unsafe { ast.SyntaxKind(raw) }
		exp_decl := k in [
			ast.SyntaxKind.function_declaration,
			.method_declaration,
			.constructor,
			.get_accessor,
			.set_accessor,
			.function_expression,
			.arrow_function,
		]
		exp_fn := exp_decl || k in [
			ast.SyntaxKind.method_signature,
			.call_signature,
			.construct_signature,
			.index_signature,
			.function_type,
			.constructor_type,
		]
		assert ast.is_function_like_declaration_kind(k) == exp_decl
		assert ast.is_function_like_kind(k) == exp_fn
	}
}

fn test_wave60_atom_table_single_pass_slow_and_exact_allocated_bytes() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	// Trigger short (1..16) and long (>16) interning across 4 threads to hit single-pass intern_ptr_slow.
	mut threads := []thread{cap: 4}
	for tid in 0 .. 4 {
		threads << spawn fn [mut atoms, tid] () {
			for i in 0 .. 400 {
				s4 := 'a_${tid}_${i}'
				s12 := 'w60_m_${tid}_${i}_x'
				s24 := 'w60_long_ident_${tid}_${i}_tail'
				id4 := atoms.intern(s4)
				id12 := atoms.intern(s12)
				id24 := atoms.intern(s24)
				assert atoms.intern(s4) == id4
				assert atoms.intern(s12) == id12
				assert atoms.intern(s24) == id24
				assert atoms.text_view(id12) == s12
				$if !gcboehm ? {
					unsafe {
						s4.free()
						s12.free()
						s24.free()
					}
				}
			}
		}()
	}
	for t in threads {
		t.wait()
	}
	alloc := atoms.allocated_bytes()
	assert alloc > u64(sizeof(mem.AtomTable))
	// Must stay well below inflated 64KB-per-chunk accounting for ~4800 small atoms.
	assert alloc < u64(2 * 1024 * 1024)
}

fn test_wave60_error_file_cache_used_and_hash_across_files() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	pid := os.getpid()
	mut paths := []string{}
	defer {
		for p in paths {
			os.rm(p) or {}
		}
	}
	for i in 0 .. 18 {
		p := os.join_path(os.temp_dir(), 'kestrel_w60_${pid}_${i}.ts')
		paths << p
		src := '  // leading ${i}\nexport const item_${i} = ${i};\nexport function fn_${i}() { return item_${i}; }\n'
		os.write_file(p, src) or { panic(err) }
		mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: p
			path:      p
		}, src, .ts, atoms, unsafe { nil })
		stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
		mut mc := binder.ErrorTextCache{}
		r0 := binder.get_error_range_for_node_cached(&sf, stmts[0], mut mc)
		r1 := binder.get_error_range_for_node_cached(&sf, stmts[1], mut mc)
		mc.free()

		sf.text_len_cached = u32(src.len)
		sf.text = ''
		mut dc := binder.ErrorTextCache{}
		assert binder.get_error_range_for_node_cached(&sf, stmts[0], mut dc) == r0
		assert binder.get_error_range_for_node_cached(&sf, stmts[1], mut dc) == r1
		dc.free()
		sf.free()
	}
}

fn test_wave60_binder_trimmed_est_syms_and_modifier_noinline() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	src := '
export abstract class Base {
	public readonly id: number = 1;
	protected abstract work(x: string): void;
}
export function helper(a: number, b: number) {
	if (a > b) {
		return a - b;
	}
	return b - a;
}
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w60_bind.ts'
		path:      'w60_bind.ts'
	}, src, .ts, atoms, unsafe { nil })
	defer {
		sf.free()
	}
	opts := mod.CompilerOptions{}
	mut bf := binder.bind_source_file(&sf, opts)
	defer {
		bf.free()
	}
	bf.freeze()
	assert bf.symbol_count >= 5
}
