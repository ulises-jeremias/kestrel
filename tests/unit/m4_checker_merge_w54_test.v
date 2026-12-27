module m4_checker_merge_w54_test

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

fn test_w54_parallel_merge_medium_file_count_and_tiny_edges() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	// Exercise >=128 files & >=24K symbols to trigger 4-8w merge_symbols_worker with tiny(1..6), many(>6), and merged multi-decls
	for i in 0 .. 160 {
		fname := '/w54/f_${i}.ts'
		mut lines := []string{}
		lines << 'export interface Tiny2_${i} { a: number; b: string; }'
		lines << 'export interface Tiny5_${i} { p1: number; p2: string; p3: boolean; p4: number; p5: string; }'
		lines << 'export interface Large9_${i} { m1: number; m2: number; m3: number; m4: number; m5: number; m6: number; m7: number; m8: number; m9: number; }'
		if i % 20 == 0 {
			lines << 'export interface Large9_${i} { m10: number; }'
			lines << 'export namespace Large9_${i} { export const c1 = ${i}; export const c2 = "k"; }'
		}
		for v in 0 .. 18 {
			lines << 'export const sym_${i}_${v}: number = ${v};'
		}
		lines << 'export function use_${i}(t: Tiny5_${i}, l: Large9_${i}): number { return t.p1 + t.p4 + l.m1 + l.m9 + sym_${i}_0; }'
		src := lines.join('\n')
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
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
