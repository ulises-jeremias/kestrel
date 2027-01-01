module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p19e_run(files map[string]string, opts tsmod.CompilerOptions, mode_single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p19e_${os.getpid()}_${mode_single}')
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

fn p19e_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
}

fn test_p19e_contextual_deferred_alias_all_literal_kinds() {
	files := {
		'test.ts': 'type StrMode<K> = K extends string ? "alpha" | "beta" : never;
type NumCode<K> = K extends string ? 1 | 2 : 3;
type BoolFlag<K> = K extends string ? true : false;
type BigTag<K> = K extends string ? 1n | 2n : 3n;
type TmplEv<K extends string> = `on\${K}`;

declare function pickStr<K extends string, A extends StrMode<K>>(k: K, a: A): A;
declare function pickNum<K extends string, A extends NumCode<K>>(k: K, a: A): A;
declare function pickBool<K extends string, A extends BoolFlag<K>>(k: K, a: A): A;
declare function pickBig<K extends string, A extends BigTag<K>>(k: K, a: A): A;
declare function pickTmpl<K extends string, A extends TmplEv<K>>(k: K, a: A): A;

// Direct deferred alias contextual typing (non-generic and generic wrappers)
type DirectStr = "on" | "off";
type DirectNum = 10 | 20;
type DirectBool = true | false;
type DirectBig = 10n | 20n;
declare function idStr<A extends DirectStr>(a: A): A;
declare function idNum<A extends DirectNum>(a: A): A;
declare function idBool<A extends DirectBool>(a: A): A;
declare function idBig<A extends DirectBig>(a: A): A;

const sOk: "alpha" = pickStr("x", "alpha");
const nOk: 1 = pickNum("x", 1);
const bOk: true = pickBool("x", true);
const gOk: 1n = pickBig("x", 1n);
const tOk: "onClick" = pickTmpl("Click", "onClick");
const tOk2: "onClick" = `on\${"Click" as const}`;

const dsOk: "on" = idStr("on");
const dnOk: 10 = idNum(10);
const dbOk: true = idBool(true);
const dgOk: 10n = idBig(10n);

// Ensure literal types are preserved (not widened to string/number/boolean/bigint)
const sBad: "beta" = pickStr("x", "alpha");
const nBad: 2 = pickNum("x", 1);
const bBad: false = pickBool("x", true);
const gBad: 2n = pickBig("x", 1n);

// Direct contextual literal narrowing through deferred conditional alias
const cs: StrMode<"x"> = "alpha";
const cn: NumCode<"x"> = 1;
const cb: BoolFlag<"x"> = true;
const cg: BigTag<"x"> = 1n;
'
	}
	opts := p19e_opts()
	for mode_single in [true, false] {
		diags := p19e_run(files, opts, mode_single)
		assert diags.len == 4, 'mode_single=${mode_single}: expected 4 TS2322 diagnostics, got ${diags.len}: ${diags}'
		assert diags[0].code == 2322 && diags[0].message.contains("'\"alpha\"'"), 'got: ${diags[0]}'
		assert diags[1].code == 2322 && diags[1].message.contains("'1'"), 'got: ${diags[1]}'
		assert diags[2].code == 2322 && diags[2].message.contains("'true'"), 'got: ${diags[2]}'
		assert diags[3].code == 2322 && diags[3].message.contains("'1n'"), 'got: ${diags[3]}'
	}
}

fn test_p19e_property_lookup_fast_and_slow_paths() {
	files := {
		'test.ts': 'const empty = {};
const one = { a: 1 };
const five = { a: 1, b: "x", c: true, d: 2, e: 3 };
const ten = { p0: 0, p1: 1, p2: 2, p3: 3, p4: 4, p5: 5, p6: 6, p7: 7, p8: 8, p9: 9 };
const wide = {
	k00: 0, k01: 1, k02: 2, k03: 3, k04: 4, k05: 5, k06: 6, k07: 7,
	k08: 8, k09: 9, k10: 10, k11: 11, k12: 12, k13: 13, k14: 14, k15: 15,
	k16: 16, k17: 17, k18: 18, k19: 19, k20: 20, k21: 21, k22: 22, k23: 23,
	k24: 24, k25: 25
};
const r1: number = one.a;
const r5: boolean = five.c;
const r10: number = ten.p9;
const r25: number = wide.k25;
const rs: string = one.toString();
const re: string = empty.toString();

// Class with polymorphic this type
class Fluent {
	value = 0;
	self(): this { return this; }
}
class SubFluent extends Fluent {
	extra = "ok";
}
declare const sf: SubFluent;
const se: string = sf.self().extra;

// Generic interface & type_reference + array length
interface Box<T> { val: T; }
declare const bx: Box<string>;
const bv: string = bx.val;
declare const arr: readonly number[];
const al: number = arr.length;

// Deferred alias type_reference returning object/union members
type AliasObj<T> = { inner: T } & { tag: "t" };
declare const ao: AliasObj<number>;
const aov: number = ao.inner;
const aot: "t" = ao.tag;

// Intentional misses (TS2339) covering 0, 1, 5, 10 (bloom/med), and 26 (SIMD) prop objects
const m0 = empty.nope;
const m1 = one.nope;
const m5 = five.nope;
const m10 = ten.nope;
const m25 = wide.nope;
'
	}
	opts := p19e_opts()
	for mode_single in [true, false] {
		diags := p19e_run(files, opts, mode_single)
		assert diags.len == 5, 'mode_single=${mode_single}: expected 5 TS2339 diagnostics, got ${diags.len}: ${diags}'
		for d in diags {
			assert d.code == 2339, 'expected TS2339, got TS${d.code}: ${d.message}'
		}
	}
}
