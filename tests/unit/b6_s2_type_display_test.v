module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct B6File {
	name string
	src  string
}

fn b6_check_files(files []B6File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for idx, f in files {
		if f.name == '/b.mts' {
			for jdx, tf in files {
				if tf.name == '/mod.cts' {
					// Register relative specifier `./mod.cjs` -> `/mod.cts`
					spec_atom := atoms.intern('./mod.cjs')
					resolved_imports[(u64(idx + 1) << 32) | u64(spec_atom)] = mem.FileId(jdx + 1)
				}
				if tf.name == '/b.mts' {
					spec_atom2 := atoms.intern('./b.mjs')
					resolved_imports[(u64(idx + 1) << 32) | u64(spec_atom2)] = mem.FileId(jdx + 1)
				}
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn b6_diag_codes(res checker.CheckResult) []int {
	mut codes := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		codes << d.code
	}
	codes.sort()
	return codes
}

fn b6_default_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
}

fn test_b6_write_object_typeof_ctor_and_union_display() {
	src := '
export {};
class Box {
	private x: number = 1;
}
enum Kind { A = 1, B = 2 }
namespace NS { export const v = 1; }

declare const boxCtor: typeof Box;
const badBox: Box = boxCtor;

const badEnum: number = Kind;
const badNs: { missing: number } = NS;

declare const ctorSig: { new <T>(v?: T, ...rest: number[]): T[] };
const badCtor: typeof Box = ctorSig;

declare let maybeStr: undefined | null | "ok";
const badUnion: number = maybeStr;
'
	res := b6_check_files([B6File{
		name: '/b6_display.ts'
		src:  src
	}], b6_default_opts(), .single_threaded, 1)
	assert res.diagnostics.len == 5
	msgs := res.diagnostics.map(it.message)
	assert msgs.any(it.contains("'typeof Box'"))
	assert msgs.any(it.contains("'typeof Kind'"))
	assert msgs.any(it.contains("'typeof NS'"))
	assert msgs.any(it.contains("'new <T>(v?: T | undefined, ...rest: number[]) => T[]'"))
	assert msgs.any(it.contains('\'"ok" | null | undefined\''))
}

fn test_b6_mapped_as_clause_not_collapsed_to_empty() {
	src := '
export {};
type Model = { a: string; b: number };
type MappedModel<Suffix extends string> = {
	[K in keyof Model as `\${K}\${Suffix}`]: Model[K];
};
const good1: MappedModel<"Foo"> = { aFoo: "hi", bFoo: 42 };
const bad1: MappedModel<"Foo"> = { bFoo: "wrong" };
function f<T extends string>() {
	const badT: MappedModel<T> = undefined;
}
'
	res_st := b6_check_files([B6File{
		name: '/b6_mapped.ts'
		src:  src
	}], b6_default_opts(), .single_threaded, 1)
	res_fast := b6_check_files([B6File{
		name: '/b6_mapped.ts'
		src:  src
	}], b6_default_opts(), .fast, 2)
	assert b6_diag_codes(res_st) == b6_diag_codes(res_fast)
	assert res_st.diagnostics.any(it.message.contains("'MappedModel<T>'"))
	assert !res_st.diagnostics.any(it.message.contains("to type '{}'"))
}

fn test_b6_node16_esm_cjs_default_import() {
	mod_src := '
declare function fun(): void;
export default fun;
'
	b_src := '
import a from "./mod.cjs";
import { default as b } from "./mod.cjs";
import * as self from "./b.mjs";
export { default } from "./mod.cjs";

a();
b();
self.default();

a.default();
b.default();
self.default.default();
'
	mut opts := b6_default_opts()
	opts.module = .node16
	opts.module_resolution = .node16
	files := [
		B6File{
			name: '/mod.cts'
			src:  mod_src
		},
		B6File{
			name: '/b.mts'
			src:  b_src
		},
	]
	res_st := b6_check_files(files, opts, .single_threaded, 1)
	res_fast := b6_check_files(files, opts, .fast, 2)
	assert b6_diag_codes(res_st) == b6_diag_codes(res_fast)
	assert b6_diag_codes(res_st) == [2349, 2349, 2349]
}

fn test_b6_indexed_access_variance_probe_measurable() {
	src := '
export {};
type MyPick<T, K extends keyof T> = { [P in K]: T[P] };
class A { x: string = "a"; y: number = 0; }
class B { x: string = "b"; z: boolean = true; }
interface TBox<X extends { x: any }> {
	v: MyPick<X, "x">;
}
declare let ta: TBox<A>;
declare let tb: TBox<B>;
tb = ta;
'
	res_st := b6_check_files([B6File{
		name: '/var.ts'
		src:  src
	}], b6_default_opts(), .single_threaded, 1)
	res_fast := b6_check_files([B6File{
		name: '/var.ts'
		src:  src
	}], b6_default_opts(), .fast, 2)
	assert b6_diag_codes(res_st) == b6_diag_codes(res_fast)
	assert b6_diag_codes(res_st) == [2322]
	assert res_st.diagnostics[0].message_chain.len == 1
	assert res_st.diagnostics[0].message_chain[0].code == 2741
	assert res_st.diagnostics[0].message_chain[0].message.contains("Property 'z' is missing in type 'A' but required in type 'B'")
}

fn test_b6_type_alias_and_multisig_display() {
	src := '
export {};
type Record<K extends string | number | symbol, T> = { [P in K]: T; };
type Exclude<T, U> = T extends U ? never : T;
type Pick<T, K extends keyof T> = { [P in K]: T[P]; };
type Omit<T, K extends string | number | symbol> = Pick<T, Exclude<keyof T, K>>;
interface Foo {
	a: string;
	b: number;
	c: boolean;
}
type Bar = Omit<Foo, "c">;
type FnAlias = (x: number) => void;
type Empty = {};

declare const bar: Bar;
const badBar: number = bar;

declare const fnA: FnAlias;
const badFn: number = fnA;

declare const emp: Empty;
const badEmp: number = emp;

declare function takeRec(r: Record<string, any>): void;
function badRec<T>(t: T) {
	takeRec(t);
}

declare const ov: { (): void; (x: number): string };
const badOv: number = ov;
'
	res_st := b6_check_files([B6File{
		name: '/b6_aliases.ts'
		src:  src
	}], b6_default_opts(), .single_threaded, 1)
	res_fast := b6_check_files([B6File{
		name: '/b6_aliases.ts'
		src:  src
	}], b6_default_opts(), .fast, 2)
	assert b6_diag_codes(res_st) == b6_diag_codes(res_fast)
	assert b6_diag_codes(res_st) == [2322, 2322, 2322, 2322, 2345]
	msgs := res_st.diagnostics.map(it.message)
	assert msgs.any(it.contains("Type 'Bar' is not assignable to type 'number'"))
	assert msgs.any(it.contains("Type 'FnAlias' is not assignable to type 'number'"))
	assert msgs.any(it.contains("Type 'Empty' is not assignable to type 'number'"))
	assert msgs.any(it.contains("parameter of type 'Record<string, any>'"))
	assert msgs.any(it.contains("Type '{ (): void; (x: number): string; }' is not assignable to type 'number'"))
}

fn test_b6_alias_wrap_dedup_and_type_param_budget() {
	src := '
export {};
type Record<K extends string | number | symbol, T> = { [P in K]: T; };
type Partial<T> = { [P in keyof T]?: T[P]; };
interface Base { a: string; b: number; }
const r1: Record<string, number> = { a: 1 };
const r2: Record<string, number> = r1;
const r3: Record<string, number> = { b: 2 };
const p1: Partial<Base> = { a: "x" };
const p2: Partial<Base> = p1;
const badR: number = r2;
const badP: number = p2;

declare const manyTp: {
	new <
		VeryLongTypeParamNameAlpha0001, VeryLongTypeParamNameAlpha0002,
		VeryLongTypeParamNameAlpha0003, VeryLongTypeParamNameAlpha0004,
		VeryLongTypeParamNameAlpha0005, VeryLongTypeParamNameAlpha0006,
		VeryLongTypeParamNameAlpha0007, VeryLongTypeParamNameAlpha0008,
		VeryLongTypeParamNameAlpha0009, VeryLongTypeParamNameAlpha0010,
		VeryLongTypeParamNameAlpha0011, VeryLongTypeParamNameAlpha0012
	>(): void;
};
const badMany: number = manyTp;
'
	res_st := b6_check_files([B6File{
		name: '/b6_dedup.ts'
		src:  src
	}], b6_default_opts(), .single_threaded, 1)
	res_fast := b6_check_files([B6File{
		name: '/b6_dedup.ts'
		src:  src
	}], b6_default_opts(), .fast, 2)
	assert b6_diag_codes(res_st) == b6_diag_codes(res_fast)
	assert b6_diag_codes(res_st) == [2322, 2322, 2322]
	msgs := res_st.diagnostics.map(it.message)
	assert msgs.any(it.contains("Type 'Record<string, number>' is not assignable to type 'number'"))
	assert msgs.any(it.contains("Type 'Partial<Base>' is not assignable to type 'number'"))
	assert msgs.any(it.contains('new <') && it.contains(', ...>() => ')
		&& !it.contains('VeryLongTypeParamNameAlpha0012'))
}
