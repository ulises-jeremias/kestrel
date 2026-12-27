module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w53_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w53_two_way_disjoint_pair_and_disc_cache_25_variants() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := w53_strict_opts()
	mut variants := []string{}
	mut names := []string{}
	mut checks := []string{}
	for i in 0 .. 26 {
		variants << 'export type V${i} = { id: string } & { kind: "k_${i}"; p${i}: number };'
		names << 'V${i}'
		checks << 'if (u.kind === "k_${i}") { return u.p${i}; }'
	}
	src_types := variants.join('\n') + '\nexport type BigU = ' + names.join(' | ') + ';\n'
	src_use := 'import { BigU } from "./u";\nexport function handle(u: BigU): number {\n' +
		checks.join('\n') + '\nreturn 0;\n}\n'

	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for idx, item in [['/w53/u.ts', src_types], ['/w53/use.ts', src_use]] {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: item[0]
			path:      item[0]
		}, item[1], .ts, atoms, unsafe { nil })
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
	imp_node := sfs[1].statement_nodes()[0]
	mut res_imp := map[u64]mem.FileId{}
	res_imp[(u64(sfs[1].file_id) << 32) | u64(imp_node)] = sfs[0].file_id
	res := checker.check_program(sfs, bfs, opts, res_imp, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected 26-variant union diagnostics: ${res.diagnostics}'
}

fn test_w53_small_file_unindexed_cond_and_bloom_skip() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := w53_strict_opts()
	src := '
export function smallFlow(a: string | number, b: boolean, c: boolean): number {
	const flag = b && c;
	if (typeof a === "number") {
		if (flag) {
			return a + 1;
		}
		return a + 2;
	}
	return a.length;
}
'
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w53/small.ts'
		path:      '/w53/small.ts'
	}, src, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	sf.file_id = mem.FileId(1)
	mut bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
	bf.freeze()
	res := checker.check_program([sf], [bf], opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected small flow diagnostics: ${res.diagnostics}'
}

fn test_w53_targeted_bare_module_aug_and_parallel_workers() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := w53_strict_opts()

	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut res_imp := map[u64]mem.FileId{}

	// Target package + augmentation + 260 helper files exercising parallel merge + bare aug mask
	src_pkg := 'export interface BasePkg { core: number; }\nexport function createPkg(): BasePkg { return { core: 1 }; }\n'
	src_other := 'export const otherVal = 42;\n'
	src_aug := '
import { BasePkg, createPkg } from "target-pkg";
import { otherVal } from "other-pkg-xyz";
declare module "target-pkg" {
	interface BasePkg { extra?: string; }
}
export function usePkg(p: BasePkg): number {
	const v = createPkg();
	return p.core + (p.extra ? p.extra.length : 0) + (v.extra ? v.extra.length : 0) + otherVal;
}
'
	fixed_specs := [
		['/w53/node_modules/target-pkg/index.ts', src_pkg],
		['/w53/node_modules/other-pkg-xyz/index.ts', src_other],
		['/w53/app.ts', src_aug],
	]
	for idx, pair in fixed_specs {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: pair[0]
			path:      pair[0]
		}, pair[1], .ts, atoms, unsafe { nil })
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
	// Map imports on app.ts (notice declare module "target-pkg" has no direct import_nodes entry)
	app_stmts := sfs[2].statement_nodes()
	res_imp[(u64(sfs[2].file_id) << 32) | u64(app_stmts[0])] = sfs[0].file_id
	res_imp[(u64(sfs[2].file_id) << 32) | u64(app_stmts[1])] = sfs[1].file_id

	for i in 0 .. 260 {
		fname := '/w53/mod_${i}.ts'
		src := 'export const k_${i}: number = ${i};\nexport interface I_${i} { a: number; b: string; }\n'
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(i + 4))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	res := checker.check_program(sfs, bfs, opts, res_imp, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected bare aug / parallel merge diagnostics: ${res.diagnostics}'
}
