module m4_checker_merge_w55_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w55_program_env_decl_accessors_and_checker_size() {
	assert sizeof(checker.Checker) <= 230000, 'Checker size regressed: ${sizeof(checker.Checker)}'

	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	src1 := '
interface MergedBox { a: number; }
const singleVal: number = 1;
'
	src2 := '
interface MergedBox { b: string; }
namespace MergedBox { export const tag = "box"; }
'
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for idx, src in [src1, src2] {
		fname := '/w55/m_${idx}.ts'
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(idx + 1))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	defer {
		env.free()
	}

	assert env.symbol_decl_count(checker.nil_global_symbol_id) == 0
	assert env.symbol_decl_at(checker.nil_global_symbol_id, 0) == none

	box_sym := env.lookup_global('MergedBox')
	assert box_sym != checker.nil_global_symbol_id
	cnt := env.symbol_decl_count(box_sym)
	assert cnt >= 2, 'expected merged decl count >= 2, got ${cnt}'
	d0 := env.symbol_decl_at(box_sym, 0) or { panic('missing decl 0') }
	d1 := env.symbol_decl_at(box_sym, 1) or { panic('missing decl 1') }
	assert d0.file_id != d1.file_id || d0.node != d1.node
	assert env.symbol_decl_at(box_sym, -1) == none
	assert env.symbol_decl_at(box_sym, cnt) == none

	cs := env.get_symbol_compact(box_sym)
	span := env.decl_slice(cs.decl_start, cs.decl_len)
	assert span.len == cnt

	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{})
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_w55_parallel_merge_small_grant_and_lazy_caches() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	// Exercise >= 128 files & >= 24K symbols (< 150K syms) so refill_worker_edges uses 512/1024 grants cleanly
	for i in 0 .. 140 {
		fname := '/w55/p_${i}.ts'
		mut lines := []string{}
		lines << 'export interface Small_${i} { a: number; }'
		lines << 'export interface Multi_${i} { m1: number; m2: string; m3: boolean; m4: number; m5: number; m6: number; m7: number; m8: number; }'
		for v in 0 .. 20 {
			lines << 'export const k_${i}_${v}: number = ${v};'
		}
		lines << 'export function fn_${i}(s: Small_${i}, m: Multi_${i}): number { return s.a + m.m1 + m.m8 + k_${i}_0; }'
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, lines.join('\n'), .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(i + 1))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected parallel merge diagnostics: ${res.diagnostics}'
}

fn test_w56_large_dts_with_multi_decls_does_not_bloat_decl_chunks() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	// 1 large declaration file with >16384 symbols and dozens of d_len >= 2 merged declarations,
	// plus 130 tiny files so n_files >= 128 and 24K <= total_syms < 150K (triggers merge_symbols_worker small-repo caps).
	mut big_lines := []string{cap: 21000}
	for m in 0 .. 100 {
		big_lines << 'declare interface MergedDom_${m} { a: number; }'
		big_lines << 'declare interface MergedDom_${m} { b: string; }'
		big_lines << 'declare namespace MergedDom_${m} { export const id: number; }'
	}
	for i in 0 .. 10000 {
		big_lines << 'declare interface DomItem_${i} { x: number; }'
	}
	big_sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w56/lib.dom.d.ts'
		path:      '/w56/lib.dom.d.ts'
	}, big_lines.join('\n'), .ts, atoms, unsafe { nil })
	mut big_sf := &ast.SourceFileData{}
	unsafe {
		*big_sf = big_sf_val
	}
	big_sf.file_id = mem.FileId(1)
	mut big_bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut big_bf, big_sf, opts, atoms, batoms)
	big_bf.freeze()
	assert big_bf.symbols.items.len >= 20000, 'expected >=20000 symbols, got ${big_bf.symbols.items.len}'
	sfs << big_sf
	bfs << big_bf

	for i in 0 .. 130 {
		fname := '/w56/s_${i}.ts'
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, 'export const v_${i}: number = ${i};', .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(i + 2))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}

	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	defer {
		env.free()
	}
	assert env.local_to_global_cap < 150000, 'expected <150K symbols, got ${env.local_to_global_cap}'
	chunks := env.decl_arena_chunk_count()
	// Up to ~8 workers may each allocate 1 chunk (and the 1 large file takes 1 chunk, not ~100 chunks)
	assert chunks <= 10, 'decl_arena chunks bloated to ${chunks}'
	md := env.lookup_global('MergedDom_0')
	assert md != checker.nil_global_symbol_id
	assert env.symbol_decl_count(md) >= 3
}
