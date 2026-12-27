module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w49_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w49_check_multi(files map[string]string) (checker.CheckResult, &checker.ProgramEnv) {
	atoms := mem.new_atom_table()
	opts := w49_strict_opts()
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
		checker_count: 4
	})
	return res, env
}

fn w49_cleanup(env_in &checker.ProgramEnv) {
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

fn test_w49_lazy_file_by_path_concurrent_fallback_and_heavy_light_merge() {
	mut files := map[string]string{}
	mut heavy_src := 'export interface BigRoot { rootId: string }\n'
	for i in 0 .. 280 {
		heavy_src += 'export const bigSym${i}: number = ${i};\n'
	}
	files['/proj/heavy.d.ts'] = heavy_src
	for i in 0 .. 16 {
		files['/proj/leaf${i}.ts'] = 'import { bigSym${i} } from "./heavy";\nexport const out${i}: number = bigSym${i} + ${i};\n'
	}
	res, env := w49_check_multi(files)
	defer {
		w49_cleanup(env)
	}
	if res.diagnostics.len > 0 {
		for d in res.diagnostics {
			eprintln('DIAG ${d.code}: ${d.message}')
		}
	}
	assert res.diagnostics.len == 0
	mut ths := []thread{}
	for _ in 0 .. 4 {
		ths << spawn fn (e &checker.ProgramEnv) {
			for i in 0 .. 16 {
				from_fid := e.files[i].file_id
				resolved := e.resolve_module_specifier(from_fid, './heavy')
				assert resolved != mem.nil_file_id
			}
		}(env)
	}
	for th in ths {
		th.wait()
	}
}

fn test_w49_const_alias_with_unindexed_skip_and_call_bloom_split() {
	src := '
function checkNum(v: unknown): v is number {
	return typeof v === "number";
}
function logMsg(s: string): void {}

export function withConstAlias(x: string | number, other: boolean, y: string | number): number {
	const xIsStr = typeof x === "string";
	if (other) {
		logMsg("ok");
		if (y === 10) {
			return xIsStr ? x.length : x + 1;
		}
	}
	if (checkNum(x) && other) {
		return x + 2;
	}
	if (other && (checkNum(x) || y === 10)) {
		return typeof x === "number" ? x + 3 : x.length;
	}
	return xIsStr ? x.length : x;
}

export function heavyCallsPreservedInSkipIndex(x: string | null, items: number[]): number {
	if (x === null) return 0;
	let sum = 0;
	for (let i = 0; i < items.length; i++) {
		logMsg(x);
		if (i > 2) {
			sum += items[i] ?? 0;
		}
	}
	return sum + x.length;
}
'
	mut files := map[string]string{}
	files['/proj/flow_alias.ts'] = src
	res, env := w49_check_multi(files)
	defer {
		w49_cleanup(env)
	}
	if res.diagnostics.len > 0 {
		for d in res.diagnostics {
			eprintln('DIAG ${d.code}: ${d.message}')
		}
	}
	assert res.diagnostics.len == 0
}
