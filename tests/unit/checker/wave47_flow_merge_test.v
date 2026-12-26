module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w47_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w47_check_multi(files map[string]string) (checker.CheckResult, &checker.ProgramEnv) {
	atoms := mem.new_atom_table()
	opts := w47_strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut fid := u32(1)
	for name, src in files {
		sk := ast.script_kind_from_file_name(name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid)
		fid++
		mut bf_ptr := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf_ptr, sf_ptr, opts, atoms, binder.init_binder_atoms(atoms))
		bf_ptr.freeze()
		sfs << sf_ptr
		bfs << bf_ptr
	}
	env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .fast
		checker_count: 2
	})
	return res, env
}

fn w47_cleanup(env_in &checker.ProgramEnv) {
	mut env := unsafe { env_in }
	mut atoms := unsafe { env.files[0].tree.atoms }
	sfs := env.files.clone()
	bfs := env.bound_files.clone()
	env.free()
	for bf in bfs {
		mut bfm := unsafe { bf }
		bfm.free()
		unsafe { free(bfm) }
	}
	for sf in sfs {
		mut sfm := unsafe { sf }
		sfm.free()
		unsafe { free(sfm) }
	}
	atoms.free()
}

fn test_w47_outlined_condition_narrowing_and_intersection_discriminants() {
	src := '
class Foo { fooTag = 1; }
interface Base { id: string; }
type ActionA = Base & { kind: "alpha"; aVal: number };
type ActionB = Base & { kind: "beta"; bVal: string };
type Action = ActionA | ActionB;

function isFoo(v: unknown): v is Foo {
	return v instanceof Foo;
}

export function checkConditions(a: Action, u: Foo | { x: number } | string | number | null | undefined, flag: boolean): number {
	if (u === null || u === undefined) {
		return 0;
	}
	if (typeof u === "string") {
		return u.length;
	}
	if (u instanceof Foo) {
		return u.fooTag;
	}
	if ("x" in u) {
		return u.x;
	}
	const maybe: unknown = u;
	if (isFoo(maybe)) {
		return maybe.fooTag;
	}
	if (a.kind === "alpha" && flag && typeof a.aVal === "number" && a.id.length > 0) {
		return a.aVal;
	}
	if (a.kind === "beta") {
		return a.bVal.length;
	}
	return 1;
}

export function checkDisjointIntersectionAssign(a: Action): number {
	let cur: Action = a;
	if (cur.kind === "alpha") {
		cur = { id: "y", kind: "beta", bVal: "ok" };
		return cur.bVal.length;
	}
	return cur.bVal.length;
}
'
	mut files := map[string]string{}
	files['narrow.ts'] = src
	res, env := w47_check_multi(files)
	defer {
		w47_cleanup(env)
	}
	if res.diagnostics.len > 0 {
		for d in res.diagnostics {
			eprintln('DIAG ${d.code}: ${d.message}')
		}
	}
	assert res.diagnostics.len == 0
}

fn test_w47_adaptive_flow_skip_medium_and_heavy_functions() {
	mut src := ''
	for i in 0 .. 45 {
		src += 'export function light${i}(v: string | number): number {\n'
		src += '  if (typeof v === "string") { return v.length + ${i}; }\n'
		src += '  return v + ${i};\n'
		src += '}\n'
	}
	src += 'export function heavyFlow(n: number, x: string | number | boolean | null): number {\n'
	src += '  if (x === null) return 0;\n'
	src += '  let acc = 0;\n'
	src += '  for (let i = 0; i < n; i++) {\n'
	src += '    if (typeof x === "string") { acc += x.length; }\n'
	src += '    else if (typeof x === "number") { acc += x; }\n'
	src += '    else { acc += x ? 1 : 0; }\n'
	src += '  }\n'
	src += '  return acc;\n'
	src += '}\n'
	mut files := map[string]string{}
	files['adaptive.ts'] = src
	res, env := w47_check_multi(files)
	defer {
		w47_cleanup(env)
	}
	if res.diagnostics.len > 0 {
		for d in res.diagnostics {
			eprintln('DIAG ${d.code}: ${d.message}')
		}
	}
	assert res.diagnostics.len == 0
}

fn test_w47_zero_alloc_global_and_umd_table_merging() {
	mut script_src := ''
	for i in 0 .. 12 {
		script_src += 'declare const gItem${i}: number;\n'
	}
	script_src += 'declare namespace GlobalBag {\n  export const size: number;\n}\n'
	umd_src := 'export const umdVal: number = 42;\nexport as namespace MyUmdLib;\n'
	use_src := 'export const total: number = gItem0 + gItem11 + GlobalBag.size + MyUmdLib.umdVal;\n'
	mut files := map[string]string{}
	files['globals.d.ts'] = script_src
	files['umd.d.ts'] = umd_src
	files['use.ts'] = use_src
	res, env := w47_check_multi(files)
	defer {
		w47_cleanup(env)
	}
	if res.diagnostics.len > 0 {
		for d in res.diagnostics {
			eprintln('DIAG ${d.code}: ${d.message}')
		}
	}
	assert res.diagnostics.len == 0
}
