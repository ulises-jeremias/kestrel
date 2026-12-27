module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w50_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w50_check_single(src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w50_strict_opts()
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w50/test.ts'
		path:      '/w50/test.ts'
	}, src, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	sf.file_id = mem.FileId(1)
	mut bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, binder.init_binder_atoms(atoms))
	bf.freeze()
	mut env := checker.build_program_env([sf], [bf], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .fast
		checker_count: 1
	})
	env.free()
	return res
}

fn test_w50_lazy_resolved_import_specs_concurrent() {
	atoms := mem.new_atom_table()
	opts := w50_strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}

	src0 := "import { a } from 'pkg-alpha';\nexport const x = a;\n"
	sf0_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w50/entry.ts'
		path:      '/w50/entry.ts'
	}, src0, .ts, atoms, unsafe { nil })
	mut sf0 := &ast.SourceFileData{}
	unsafe {
		*sf0 = sf0_val
	}
	sf0.file_id = mem.FileId(1)
	mut bf0 := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf0, sf0, opts, atoms, binder.init_binder_atoms(atoms))
	bf0.freeze()

	src1 := 'export const a: number = 42;\n'
	sf1_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w50/node_modules/pkg-alpha/index.ts'
		path:      '/w50/node_modules/pkg-alpha/index.ts'
	}, src1, .ts, atoms, unsafe { nil })
	mut sf1 := &ast.SourceFileData{}
	unsafe {
		*sf1 = sf1_val
	}
	sf1.file_id = mem.FileId(2)
	mut bf1 := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf1, sf1, opts, atoms, binder.init_binder_atoms(atoms))
	bf1.freeze()

	sfs << sf0
	sfs << sf1
	bfs << bf0
	bfs << bf1

	stmts := sf0.statement_nodes()
	assert stmts.len >= 1
	imp_decl := stmts[0]
	ms_node := sf0.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
	assert ms_node != mem.nil_node_id

	mut res_imp := map[u64]mem.FileId{}
	res_imp[(u64(sf0.file_id) << 32) | u64(imp_decl)] = sf1.file_id
	mut env := checker.build_program_env(sfs, bfs, opts, res_imp)

	// Direct hit via import decl node AND parent hit via string literal ms_node
	assert env.resolve_import_node(sf0.file_id, imp_decl, 'pkg-alpha') == sf1.file_id
	assert env.resolve_import_node(sf0.file_id, ms_node, 'pkg-alpha') == sf1.file_id

	// Concurrent lazy ensure_resolved_import_specs() via mem.nil_node_id
	mut ths := []thread{}
	for _ in 0 .. 4 {
		ths << spawn fn (e &checker.ProgramEnv, from_id mem.FileId, want_id mem.FileId) {
			for _ in 0 .. 32 {
				assert e.resolve_import_node(from_id, mem.nil_node_id, 'pkg-alpha') == want_id
			}
		}(env, sf0.file_id, sf1.file_id)
	}
	for th in ths {
		th.wait()
	}
	env.free()
}

fn test_w50_parallel_worker_local_merge_many_files_and_edges() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := w50_strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	n_files := 300
	for i in 0 .. n_files {
		path := '/w50/p/f${i}.ts'
		mut src := 'export const v${i}: number = ${i};\n'
		if i < 4 {
			// Heavy file with >600 symbols and >10 members on an interface so EdgeKV + >6 member_map fire
			mut lines := []string{cap: 660}
			lines << 'export interface BigIface${i} {'
			for m in 0 .. 16 {
				lines << '  prop${m}: number;'
			}
			lines << '}'
			for k in 0 .. 620 {
				lines << 'export const k${i}_${k}: number = ${k};'
			}
			src = lines.join('\n') + '\n'
		}
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: path
			path:      path
		}, src, .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(i + 1)
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	assert env.module_symbols.len == n_files
	for i in 0 .. 4 {
		mod_gid := env.module_symbols[i]
		assert mod_gid != checker.nil_global_symbol_id
		iface_gid := env.get_export(mod_gid, atoms.intern('BigIface${i}')) or {
			assert false
			checker.nil_global_symbol_id
		}
		assert iface_gid != checker.nil_global_symbol_id
		prop_gid := env.get_member(iface_gid, atoms.intern('prop15')) or {
			assert false
			checker.nil_global_symbol_id
		}
		assert prop_gid != checker.nil_global_symbol_id
		k_gid := env.get_export(mod_gid, atoms.intern('k${i}_619')) or {
			assert false
			checker.nil_global_symbol_id
		}
		assert k_gid != checker.nil_global_symbol_id
	}
	env.free()
}

fn test_w50_discriminant_cache_const_alias_and_bloom_narrowing() {
	src := '
type Shape =
  | { kind: "a"; aVal: number }
  | { kind: "b"; bVal: string }
  | { kind: "c"; cVal: boolean }
  | { kind: "d"; dVal: bigint };

function checkDisc(s: Shape): number {
  const isA = s.kind === "a";
  if (isA) {
    return s.aVal;
  }
  if (s.kind === "b") {
    return s.bVal.length;
  }
  if (s.kind === "c") {
    return s.cVal ? 1 : 0;
  }
  return s.dVal > 0n ? 1 : 0;
}

function isStr(v: string | number): v is string {
  return typeof v === "string";
}

function useCallAndAs(x: string | number): number {
  if (isStr(x)) {
    return x.length;
  }
  if ((x as number) > 0) {
    return x + 1;
  }
  return 0;
}
'
	res := w50_check_single(src)
	assert res.diagnostics.len == 0
}
