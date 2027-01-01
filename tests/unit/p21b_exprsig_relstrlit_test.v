module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p21b_run(files map[string]string, opts tsmod.CompilerOptions, mode_single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p21b_${os.getpid()}_${mode_single}')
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

fn p21b_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
}

fn test_p21b_relater_atom_string_literal_keys() {
	files := {
		'test.ts': 'type MappedGen<T extends string> = { [K in T]: number };
function f<T extends "a" | "b">(x: MappedGen<T>) {}
f({ a: 1, bad: 2 });

type Pat = { [k: `foo_\${string}`]: number };
const pOk: Pat = { foo_bar: 1, foo_baz: 2 };
const pIgnore: Pat = { foo_bar: 1, other: "ok" };
const pBad: Pat = { foo_bar: "nope" };
'
	}
	opts := p21b_opts()
	for mode_single in [true, false] {
		diags := p21b_run(files, opts, mode_single)
		codes := diags.map(it.code)
		assert 2353 in codes || 2345 in codes, 'mode_single=${mode_single}: expected excess/assign error, got ${diags}'
		assert 2322 in codes, 'mode_single=${mode_single}: expected TS2322 on pBad, got ${diags}'
	}
}

fn test_p21b_union_call_signatures_stack_spill_and_bailout() {
	mut big_members := []string{}
	for i in 0 .. 18 {
		big_members << '((x: { tag: ${i} }) => ${i})'
	}
	big_union := big_members.join(' | ')
	mut mixed_big := big_members.clone()
	mixed_big << 'number'
	mixed_big_union := mixed_big.join(' | ')

	files := {
		'test.ts': 'type F1 = (a: number) => number;
type F2 = (a: number) => string;
type F3 = (a: number) => boolean;
type F4 = (a: number) => symbol;
type F5 = (a: number) => bigint;

declare const u2: F1 | F2;
const r2 = u2(1);
const r2Ok: number | string = r2;
const r2Bad: boolean = r2;

declare const u5: F1 | F2 | F3 | F4 | F5;
const r5 = u5(1);
const r5Ok: number | string | boolean | symbol | bigint = r5;

declare const uPartial: F1 | number;
const rpBad = uPartial(1);

type Nested = (F1 | F2) | (F3 | F4);
declare const uNested: Nested;
const rn = uNested(1);
const rnOk: number | string | boolean | symbol = rn;

declare const uBig: ${big_union};
const rbBad = uBig({ tag: 99 });

declare const uMixedBig: ${mixed_big_union};
const rmbBad = uMixedBig({ tag: 0 });

declare function takeUnionCb(cb: ((x: number) => string) | number): void;
takeUnionCb((x) => String(x));

class WithThis {
	x = 1;
	clone(): this { return this; }
}
const wt: WithThis = new WithThis().clone();

declare const fnObj: Function;
const fRes = fnObj(1, "two");
'
	}
	opts := p21b_opts()
	for mode_single in [true, false] {
		diags := p21b_run(files, opts, mode_single)
		codes := diags.map(it.code)
		assert 2322 in codes, 'mode_single=${mode_single}: expected TS2322 on r2Bad, got ${diags}'
		assert 2349 in codes, 'mode_single=${mode_single}: expected TS2349 on uPartial/uMixedBig, got ${diags}'
		assert codes.filter(it == 2349).len == 2, 'mode_single=${mode_single}: expected 2 TS2349, got ${diags}'
	}
}

fn test_p21b_method_contextual_union_callback() {
	files := {
		'test.ts': 'interface Holder {
	cb: ((x: number) => string) | number;
}
const h: Holder = {
	cb(x) {
		return x.toFixed(2);
	}
};
const hBad: Holder = {
	cb(x) {
		return x.nonexistent();
	}
};
'
	}
	opts := p21b_opts()
	for mode_single in [true, false] {
		diags := p21b_run(files, opts, mode_single)
		codes := diags.map(it.code)
		assert 2339 in codes, 'mode_single=${mode_single}: expected TS2339 on hBad, got ${diags}'
	}
}
