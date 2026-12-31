module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p17b_run(tag string, files map[string]string, opts tsmod.CompilerOptions, mode_single bool, mode_fast bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p17b_${os.getpid()}_${tag}_${mode_single}_${mode_fast}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut roots := []string{}
	for name, content in files {
		p := os.join_path(tmp, name)
		os.mkdir_all(os.dir(p)) or { panic(err) }
		os.write_file(p, content) or { panic(err) }
		roots << p
	}
	mut o := opts
	if mode_single {
		o.single_threaded = .ts_true
	}
	if mode_fast {
		o.fast = .ts_true
	}
	osfs := fs.new_os_fs_with_case(true)
	lib_dir := os.join_path(os.getwd(), 'lib')
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     o
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
	})
	diags := prog.check_and_emit(true)
	prog.free()
	return diags
}

fn p17b_diag_sigs(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${os.file_name(d.file_name)}:${d.start}:TS${d.code}:${d.message}'
	}
	out.sort()
	return out
}

fn p17b_msg_sigs(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << 'TS${d.code}:${d.message}'
	}
	out.sort()
	return out
}

fn test_p17b_union_sort_keys_and_multi_memo_determinism() {
	src_a := '
interface Effect<A, E, R> { readonly _a: A; readonly _e: E; readonly _r: R; }
interface Box<T> { readonly v: T; }
interface Alpha { a: number; }
interface Beta { b: string; }
interface Gamma { c: boolean; }
type Fn1 = () => void;
type Fn2 = (x: number) => string;
type Fn3 = (x: number, y: string) => boolean;
type Fn4 = (a: string, b: number, c: boolean) => number;
type O1 = { p1: number };
type O2 = { p2: string };
type O3 = { p3: boolean };
type O4 = { p4: bigint };
type B1 = Box<"alpha">;
type B2 = Box<"beta">;
type B3 = Box<1>;
type B4 = Box<2>;
type B5 = Box<() => void>;
type B6 = Box<(x: number) => string>;
type U1 =
	| Effect<Alpha, Error, never>
	| Effect<Beta, string, Alpha>
	| Effect<Gamma, number, Beta>
	| Effect<never, Error, Alpha>
	| Effect<never, string, Beta>
	| B1
	| B2
	| B3
	| B4
	| B5
	| B6
	| Fn1
	| Fn2
	| Fn3
	| Fn4
	| O1
	| O2
	| O3;
declare const u1: U1;
export const bad1: number = u1;
export const bad2: number = u1;
export type UNested = (Fn1 | Fn2 | Fn3) | (Fn2 | Fn4 | B1 | B2) | (Effect<Alpha, Error, never> | Effect<Beta, string, Alpha>) | (O1 | O2 | O3 | O4);
declare const un: UNested;
export const badN1: string = un;
export const badN2: string = un;
'
	src_b := '
interface Effect<A, E, R> { readonly _a: A; readonly _e: E; readonly _r: R; }
interface Box<T> { readonly v: T; }
interface Alpha { a: number; }
interface Beta { b: string; }
interface Gamma { c: boolean; }
type Fn1 = () => void;
type Fn2 = (x: number) => string;
type Fn3 = (x: number, y: string) => boolean;
type Fn4 = (a: string, b: number, c: boolean) => number;
type O1 = { p1: number };
type O2 = { p2: string };
type O3 = { p3: boolean };
type O4 = { p4: bigint };
type B1 = Box<"alpha">;
type B2 = Box<"beta">;
type B3 = Box<1>;
type B4 = Box<2>;
type B5 = Box<() => void>;
type B6 = Box<(x: number) => string>;
type U1 =
	| O3
	| Fn4
	| Effect<Gamma, number, Beta>
	| B6
	| B4
	| O1
	| Effect<never, string, Beta>
	| Fn2
	| B2
	| Effect<Alpha, Error, never>
	| B5
	| O2
	| Effect<Beta, string, Alpha>
	| B1
	| Fn3
	| Effect<never, Error, Alpha>
	| Fn1
	| B3;
declare const u1: U1;
export const bad1: number = u1;
export const bad2: number = u1;
export type UNested = (O4 | O2 | O3 | O1) | (Effect<Beta, string, Alpha> | Effect<Alpha, Error, never>) | (B2 | Fn4 | B1 | Fn2) | (Fn3 | Fn1 | Fn2);
declare const un: UNested;
export const badN1: string = un;
export const badN2: string = un;
'
	opts := tsmod.CompilerOptions{
		strict:    .ts_true
		no_emit:   .ts_true
		target:    .es2022
		module:    .esnext
	}
	ds_a_st := p17b_run('usort_a', {
		'a.ts': src_a
	}, opts, true, false)
	ds_b_st := p17b_run('usort_b', {
		'a.ts': src_b
	}, opts, true, false)
	ds_a_fast := p17b_run('usort_af', {
		'a.ts': src_a
	}, opts, false, true)
	assert ds_a_st.len == 4, 'expected 4 TS2322 errors, got ${ds_a_st.len}: ${p17b_diag_sigs(ds_a_st)}'
	assert p17b_msg_sigs(ds_a_st) == p17b_msg_sigs(ds_b_st), 'union permutation changed diagnostic order:\nA=${p17b_msg_sigs(ds_a_st)}\nB=${p17b_msg_sigs(ds_b_st)}'
	assert p17b_diag_sigs(ds_a_st) == p17b_diag_sigs(ds_a_fast), 'union ST vs --fast mismatch:\nST=${p17b_diag_sigs(ds_a_st)}\nF=${p17b_diag_sigs(ds_a_fast)}'
}

fn test_p17b_export_star_cache_hits_misses_cycles_and_export_eq() {
	files := {
		'leaf.ts':    'export const leafVal: number = 42;\nexport type LeafT = string;\n'
		'mid.ts':     'export * from "./leaf";\nexport * from "./leaf";\nexport const midVal: string = "ok";\n'
		'cyc_a.ts':   'export * from "./cyc_b";\nexport const fromA: boolean = true;\n'
		'cyc_b.ts':   'export * from "./cyc_a";\nexport const fromB: number = 7;\n'
		'barrel.ts':  'export * from "./mid";\nexport * from "./cyc_a";\n'
		'cjs.d.ts':   'declare function CjsFn(): number;\ndeclare namespace CjsFn { const sub: string; }\nexport = CjsFn;\n'
		'consumer.ts': '
import { leafVal, midVal, fromA, fromB, LeafT } from "./barrel";
import { doesNotExist } from "./barrel";
import { alsoMissing } from "./cyc_a";
import { alsoMissing2 } from "./cyc_a";
import CjsFn from "./cjs";
export const ok1: number = leafVal;
export const ok2: string = midVal;
export const ok3: boolean = fromA;
export const ok4: number = fromB;
export const ok5: LeafT = "hi";
export const ok6: string = CjsFn.sub;
export const bad1: string = leafVal;
export const bad2: number = doesNotExist;
export const bad3: number = alsoMissing;
export const bad4: number = alsoMissing2;
'
	}
	opts := tsmod.CompilerOptions{
		strict:            .ts_true
		no_emit:           .ts_true
		target:            .es2022
		module:            .esnext
		module_resolution: .bundler
		es_module_interop: .ts_true
	}
	ds_st := p17b_run('expstar', files, opts, true, false)
	ds_fast := p17b_run('expstar_f', files, opts, false, true)
	assert p17b_diag_sigs(ds_st) == p17b_diag_sigs(ds_fast), 'export* ST vs --fast mismatch:\nST=${p17b_diag_sigs(ds_st)}\nF=${p17b_diag_sigs(ds_fast)}'
	mut saw_2305 := 0
	mut saw_2322 := 0
	for d in ds_st {
		if d.code == 2305 {
			saw_2305++
		} else if d.code == 2322 {
			saw_2322++
		}
	}
	assert saw_2305 == 3, 'expected 3 TS2305 missing export errors, got ${saw_2305}: ${p17b_diag_sigs(ds_st)}'
	assert saw_2322 == 1, 'expected 1 TS2322 error (bad1), got ${saw_2322}: ${p17b_diag_sigs(ds_st)}'
}

fn test_p17b_mapped_non_nullable_cache_and_predicate_free_tp() {
	src := '
type FallbackRO<T> = { [P in keyof T]: T[P] | readonly NonNullable<T[P]>[] };
type FallbackMut<T> = { [P in keyof T]: T[P] | NonNullable<T[P]>[] };
type NonNullMap<T> = { [P in keyof T]: NonNullable<T[P]> };
interface Model { a: string | null; b: number | undefined; }
export const okRO: FallbackRO<Model> = { a: ["x"], b: 1 };
export const okMut: FallbackMut<Model> = { a: ["x"], b: [1, 2] };
export const okNN: NonNullMap<Model> = { a: "x", b: 1 };
export const badRO: FallbackRO<Model> = { a: [null], b: 1 };
export const badNN: NonNullMap<Model> = { a: undefined, b: 1 };

// Verify sig_contains_free_tp_bound handles type predicate target types referencing outer T.
type GuardWrap<T> = { pred: (x: unknown) => x is T };
function applyGuard<T>(g: GuardWrap<T>, x: unknown): T | undefined {
	if (g.pred(x)) {
		return x;
	}
	return undefined;
}
declare const strGuard: GuardWrap<string>;
export const gOk: string | undefined = applyGuard(strGuard, "hello");
export const gBad: number | undefined = applyGuard(strGuard, "hello");
'
	opts := tsmod.CompilerOptions{
		strict:  .ts_true
		no_emit: .ts_true
		target:  .es2022
		module:  .esnext
	}
	ds_st := p17b_run('mapped_pred', {
		'm.ts': src
	}, opts, true, false)
	ds_fast := p17b_run('mapped_pred_f', {
		'm.ts': src
	}, opts, false, true)
	assert p17b_diag_sigs(ds_st) == p17b_diag_sigs(ds_fast), 'mapped/pred ST vs --fast mismatch:\nST=${p17b_diag_sigs(ds_st)}\nF=${p17b_diag_sigs(ds_fast)}'
	assert ds_st.len == 3, 'expected 3 errors (badRO, badNN, gBad), got ${ds_st.len}: ${p17b_diag_sigs(ds_st)}'
}
