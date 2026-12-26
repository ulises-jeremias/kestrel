module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w48_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w48_check_multi(files map[string]string) (checker.CheckResult, &checker.ProgramEnv) {
	atoms := mem.new_atom_table()
	opts := w48_strict_opts()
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

fn w48_cleanup(env_in &checker.ProgramEnv) {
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

fn test_w48_unindexed_condition_skip_and_switch_bloom_cache() {
	src := '
function isStr(v: unknown): v is string {
	return typeof v === "string";
}

export function smallSkipFlow(x: string | number, other: string | number, flag: boolean): number {
	if (typeof x === "string") {
		if (flag) {
			if (typeof other === "number") {
				return x.length + other;
			}
			return x.length;
		}
		if (isStr(x)) {
			return x.length;
		}
	}
	if ((flag && (other === 1 || other === 2))) {
		return typeof x === "number" ? x : x.length;
	}
	return typeof x === "number" ? x : x.length;
}

type Tag = "a" | "b" | "c" | "d" | "e" | "f" | "g" | "h";
export function multiSwitch(tag: Tag, val: string | null): number {
	if (val === null) return 0;
	let out = 0;
	switch (tag) {
		case "a": out = 1; break;
		case "b": out = 2; break;
		case "c": out = 3; break;
		case "d": out = 4; break;
		case "e": out = 5; break;
		case "f": out = 6; break;
		case "g": out = 7; break;
		case "h": out = 8; break;
	}
	return out + val.length;
}
'
	mut files := map[string]string{}
	files['skip.ts'] = src
	res, env := w48_check_multi(files)
	defer {
		w48_cleanup(env)
	}
	assert res.diagnostics.len == 0
}

fn test_w48_no_escape_discriminant_plain_and_intersection_objects() {
	src := '
interface PlainA { a: number; label: string; }
interface PlainB { b: boolean; label: string; }
type TaggedA = PlainA & { kind: "ta" };
type TaggedB = PlainB & { kind: "tb" };
type Tagged = TaggedA | TaggedB;

export function mixDiscriminants(p: PlainA | PlainB, t: Tagged): number {
	let plainRef: PlainA | PlainB = p;
	plainRef = { b: true, label: "ok" };
	let taggedRef: Tagged = t;
	taggedRef = { a: 7, label: "ok", kind: "ta" };
	return (plainRef.b ? 1 : 0) + taggedRef.a;
}
'
	mut files := map[string]string{}
	files['disc.ts'] = src
	res, env := w48_check_multi(files)
	defer {
		w48_cleanup(env)
	}
	assert res.diagnostics.len == 0
}

fn test_w48_module_augmentation_and_parallel_merge_balance() {
	mut files := map[string]string{}
	files['base.d.ts'] = 'export interface Box { value: number; }\n'
	for i in 0 .. 20 {
		files['m${i}.ts'] = 'export const v${i}: number = ${i};\n'
	}
	files['aug.ts'] = '
import { Box } from "./base";
declare module "./base" {
	interface Box { extra: string; }
}
export function readBox(b: Box): number {
	return b.value + b.extra.length;
}
'
	res, env := w48_check_multi(files)
	defer {
		w48_cleanup(env)
	}
	assert res.diagnostics.len == 0
}
