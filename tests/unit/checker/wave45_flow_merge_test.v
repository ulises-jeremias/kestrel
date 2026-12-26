module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w45_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w45_check_multi(files map[string]string) (checker.CheckResult, &checker.ProgramEnv) {
	atoms := mem.new_atom_table()
	opts := w45_strict_opts()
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
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .fast
		checker_count: 2
	})
	return res, env
}

fn w45_cleanup(env_in &checker.ProgramEnv) {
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

fn test_w45_switch_many_branches_and_closure_flow_helpers() {
	src := '
type Kind = "a" | "b" | "c" | "d" | "e" | "f" | "g" | "h" | "i" | "j" | "k" | "l" | "m" | "n" | "o" | "p" | "q" | "r";
function manyBranches(k: Kind, x: number | null): number {
	if (x === null) return 0;
	let out = 0;
	switch (k) {
		case "a": out = 1; break;
		case "b": out = 2; break;
		case "c": out = 3; break;
		case "d": out = 4; break;
		case "e": out = 5; break;
		case "f": out = 6; break;
		case "g": out = 7; break;
		case "h": out = 8; break;
		case "i": out = 9; break;
		case "j": out = 10; break;
		case "k": out = 11; break;
		case "l": out = 12; break;
		case "m": out = 13; break;
		case "n": out = 14; break;
		case "o": out = 15; break;
		case "p": out = 16; break;
		case "q": out = 17; break;
		case "r": out = 18; break;
	}
	const fn1 = () => x + out;
	const fn2 = () => x + out + 1;
	return fn1() + fn2();
}
'
	res, env := w45_check_multi({
		'w45_switch.ts': src
	})
	assert res.diagnostics.len == 0
	w45_cleanup(env)
}

fn test_w45_guard_map_spill_beyond_16_deep_generic() {
	src := '
interface Box<T> {
	val: T;
	next?: Box<Box<T>>;
}
type Deep<N extends number, T> = { v: T; n: N };
type R0<T> = { a: T; n?: R1<T> };
type R1<T> = { a: T; n?: R2<T> };
type R2<T> = { a: T; n?: R3<T> };
type R3<T> = { a: T; n?: R4<T> };
type R4<T> = { a: T; n?: R5<T> };
type R5<T> = { a: T; n?: R6<T> };
type R6<T> = { a: T; n?: R7<T> };
type R7<T> = { a: T; n?: R8<T> };
type R8<T> = { a: T; n?: R9<T> };
type R9<T> = { a: T; n?: R10<T> };
type R10<T> = { a: T; n?: R11<T> };
type R11<T> = { a: T; n?: R12<T> };
type R12<T> = { a: T; n?: R13<T> };
type R13<T> = { a: T; n?: R14<T> };
type R14<T> = { a: T; n?: R15<T> };
type R15<T> = { a: T; n?: R16<T> };
type R16<T> = { a: T; n?: R17<T> };
type R17<T> = { a: T; n?: R0<T> };

declare const r0: R0<number>;
const r0b: R0<number | string> = r0;
const b: Box<number> = { val: r0b.a as number };
export { b };
'
	res, env := w45_check_multi({
		'w45_deep.ts': src
	})
	assert res.diagnostics.len == 0
	w45_cleanup(env)
}

fn test_w45_program_env_global_overrides_merged_globals() {
	f1 := '
interface SharedGlobal {
	alpha: number;
}
declare var globalVal: SharedGlobal;
'
	f2 := '
interface SharedGlobal {
	beta: string;
}
function useGlobal(): number {
	return globalVal.alpha + globalVal.beta.length;
}
'
	res, env := w45_check_multi({
		'g1.ts': f1
		'g2.ts': f2
	})
	assert res.diagnostics.len == 0
	assert env.identity_local_to_global
	assert env.global_overrides.count() > 0
	w45_cleanup(env)
}
