module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w51_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w51_single_threaded_freed_leaf_ensure_resolved_import_specs() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := w51_strict_opts()

	src_leaf := "import { x } from 'pkg-a';\nexport const y = x;\n"
	sf_leaf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w51/leaf.ts'
		path:      '/w51/leaf.ts'
	}, src_leaf, .ts, atoms, unsafe { nil })
	mut sf_leaf := &ast.SourceFileData{}
	unsafe {
		*sf_leaf = sf_leaf_val
	}
	sf_leaf.file_id = mem.FileId(1)
	mut bf_leaf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf_leaf, sf_leaf, opts, atoms, batoms)
	bf_leaf.freeze()

	src_pkg := 'export const x: number = 1;\n'
	sf_pkg_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w51/node_modules/pkg-a/index.ts'
		path:      '/w51/node_modules/pkg-a/index.ts'
	}, src_pkg, .ts, atoms, unsafe { nil })
	mut sf_pkg := &ast.SourceFileData{}
	unsafe {
		*sf_pkg = sf_pkg_val
	}
	sf_pkg.file_id = mem.FileId(2)
	mut bf_pkg := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf_pkg, sf_pkg, opts, atoms, batoms)
	bf_pkg.freeze()

	src_live := "import { x as z } from 'pkg-b';\nexport const w = z;\n"
	sf_live_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w51/live.ts'
		path:      '/w51/live.ts'
	}, src_live, .ts, atoms, unsafe { nil })
	mut sf_live := &ast.SourceFileData{}
	unsafe {
		*sf_live = sf_live_val
	}
	sf_live.file_id = mem.FileId(3)
	mut bf_live := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf_live, sf_live, opts, atoms, batoms)
	bf_live.freeze()

	src_pkg_b := 'export const x: string = "ok";\n'
	sf_pkg_b_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w51/node_modules/pkg-b/index.ts'
		path:      '/w51/node_modules/pkg-b/index.ts'
	}, src_pkg_b, .ts, atoms, unsafe { nil })
	mut sf_pkg_b := &ast.SourceFileData{}
	unsafe {
		*sf_pkg_b = sf_pkg_b_val
	}
	sf_pkg_b.file_id = mem.FileId(4)
	mut bf_pkg_b := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf_pkg_b, sf_pkg_b, opts, atoms, batoms)
	bf_pkg_b.freeze()

	leaf_imp := sf_leaf.statement_nodes()[0]
	live_imp := sf_live.statement_nodes()[0]
	mut res_imp := map[u64]mem.FileId{}
	res_imp[(u64(sf_leaf.file_id) << 32) | u64(leaf_imp)] = sf_pkg.file_id
	res_imp[(u64(sf_live.file_id) << 32) | u64(live_imp)] = sf_pkg_b.file_id

	mut env := checker.build_program_env([sf_leaf, sf_pkg, sf_live, sf_pkg_b], [
		bf_leaf,
		bf_pkg,
		bf_live,
		bf_pkg_b,
	], opts, res_imp)

	// Simulate leaf release during --singleThreaded before another file triggers ensure_resolved_import_specs()
	bf_leaf.free()
	sf_leaf.free_post_check_leaf(true)
	assert sf_leaf.tree_freed

	// Must not SEGV on freed leaf AST and must still resolve live file import via nil_node_id
	assert env.resolve_import_node(sf_live.file_id, mem.nil_node_id, 'pkg-b') == sf_pkg_b.file_id
	assert env.resolve_import_node(sf_leaf.file_id, leaf_imp, 'pkg-a') == sf_pkg.file_id
	env.free()
}

fn test_w51_single_threaded_pool_with_leaf_release() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := w51_strict_opts()
	src0 := "import { val } from './dep';\nexport const out: number = val + 1;\n"
	sf0_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w51/pool/a.ts'
		path:      '/w51/pool/a.ts'
	}, src0, .ts, atoms, unsafe { nil })
	mut sf0 := &ast.SourceFileData{}
	unsafe {
		*sf0 = sf0_val
	}
	sf0.file_id = mem.FileId(1)
	mut bf0 := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf0, sf0, opts, atoms, batoms)
	bf0.freeze()

	src1 := 'export const val: number = 7;\n'
	sf1_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w51/pool/dep.ts'
		path:      '/w51/pool/dep.ts'
	}, src1, .ts, atoms, unsafe { nil })
	mut sf1 := &ast.SourceFileData{}
	unsafe {
		*sf1 = sf1_val
	}
	sf1.file_id = mem.FileId(2)
	mut bf1 := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf1, sf1, opts, atoms, batoms)
	bf1.freeze()

	mut env := checker.build_program_env([sf0, sf1], [bf0, bf1], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                 .single_threaded
		checker_count:        1
		leaf_release_allowed: [true, false]
		clear_leaf_text:      true
	})
	assert res.diagnostics.len == 0
	env.free()
}

fn test_w51_sequential_flow_label_memo_and_worker_merge() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := w51_strict_opts()
	src := '
interface Box { a: string; b: number; c: boolean }
function checkLabels(x: Box | null | undefined, flag1: boolean, flag2: boolean): string {
  if (!x) {
    return "none";
  }
  if (flag1) {
    const t = x.a;
    if (t.length === 0) return "empty";
  }
  if (flag2) {
    const n = x.b;
    if (n < 0) return "neg";
  }
  const s1 = x.a;
  const n1 = x.b;
  const b1 = x.c;
  return b1 ? s1 : String(n1);
}
'
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w51/flow_label.ts'
		path:      '/w51/flow_label.ts'
	}, src, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	sf.file_id = mem.FileId(1)
	mut bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
	bf.freeze()
	mut env := checker.build_program_env([sf], [bf], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .fast
		checker_count: 1
	})
	assert res.diagnostics.len == 0
	env.free()
}
