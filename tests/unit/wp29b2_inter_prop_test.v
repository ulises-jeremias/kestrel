module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn wp29b2_run(files map[string]string, single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_wp29b2_unit_${os.getpid()}_${single}')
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
	mut opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	if single {
		opts.single_threaded = .ts_true
	} else {
		opts.fast = .ts_true
	}
	osfs := fs.new_os_fs_with_case(true)
	lib_dir := os.join_path(os.getwd(), 'lib')
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     opts
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
	})
	diags := prog.check_and_emit(true)
	prog.free()
	return diags
}

fn wp29b2_diag_keys(diags []diag.Diagnostic) []string {
	mut msgs := diags.map('${it.code}:${it.message}')
	msgs.sort()
	return msgs
}

fn wp29b2_has_code(diags []diag.Diagnostic, code int) bool {
	for d in diags {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_wp29b2_pair_intersection_flags_visibility_and_write_types() {
	mut files := map[string]string{}
	files['defs.ts'] = '
export class Priv {
	private s: number = 1;
	protected p: number = 2;
}
export class Prot {
	protected x: number = 1;
}
export interface Pub {
	x: number;
}
export interface Extra {
	extra: number;
}
export interface OptRo {
	optReq?: string;
	roMut: number;
	bothOpt?: string;
	same: string;
	diff: { a: number };
}
export interface ReqMut {
	optReq: string;
	readonly roMut: number;
	bothOpt?: string;
	same: string;
	diff: { b: string };
}
export interface OnlyFirst {
	firstOnly: boolean;
}
export interface OnlySecond {
	secondOnly: symbol;
}
export interface AccWide {
	get val(): string | number;
	set val(v: string | number);
}
export interface AccNarrow {
	get val(): string | number;
	set val(v: string);
}
export interface AccSameRW {
	get val(): string | number;
	set val(v: string | number);
}
export interface SelfPair {
	self(): this;
	tag: "ok";
}
'
	for i in 0 .. 4 {
		files['use_${i}.ts'] = '
import type {
	Priv, Prot, Pub, Extra, OptRo, ReqMut, OnlyFirst, OnlySecond,
	AccWide, AccNarrow, AccSameRW, SelfPair
} from "./defs";

declare const pe: Priv & Extra;
export const pes_${i}: number = pe.s; // TS2341 (private preserved)
export const pep_${i}: number = pe.p; // TS2445 (protected preserved)
export const pee_${i}: number = pe.extra; // OK

declare const p1: Prot & Pub;
export const p1x_${i}: number = p1.x; // OK (public wins over protected)

declare const p2: Pub & Prot;
export const p2x_${i}: number = p2.x; // OK (public stays public)

declare const p3: Prot & Extra;
export const p3x_${i}: number = p3.x; // TS2445 (protected preserved)

declare const or_: OptRo & ReqMut;
export const orOptReq_${i}: string = or_.optReq; // OK (required)
export const orBothOpt_${i}: string = or_.bothOpt; // TS2322 (still optional)
export const orSame_${i}: string = or_.same;
export const orDiffA_${i}: number = or_.diff.a;
export const orDiffB_${i}: string = or_.diff.b;
export const orDiffBad_${i}: number = or_.diff.b; // TS2322
or_.roMut = 10; // TS2540 (readonly wins)

declare const lr: OnlyFirst & OnlySecond;
export const lr1_${i}: boolean = lr.firstOnly;
export const lr2_${i}: symbol = lr.secondOnly;
export const lrStr_${i}: string = lr.toString(); // global Object fallback
export const lrMiss_${i} = lr.nonExistentProp; // TS2339

declare const aw: AccWide & AccNarrow;
export const awR_${i}: string | number = aw.val;
aw.val = "ok";
aw.val = 123; // TS2322 (write type narrowed to string)

declare const as_: AccWide & AccSameRW;
export const asR_${i}: string | number = as_.val;
as_.val = 42; // OK

declare const sp: SelfPair & { extra: number };
export const spTag_${i}: "ok" = sp.self().tag;
export const spExt_${i}: number = sp.self().extra;
'
	}
	st_diags := wp29b2_run(files, true)
	fast_diags := wp29b2_run(files, false)
	assert wp29b2_has_code(st_diags, 2341), 'expected TS2341 for private property: ${st_diags}'
	assert wp29b2_has_code(st_diags, 2445), 'expected TS2445 for protected property: ${st_diags}'
	assert wp29b2_has_code(st_diags, 2540), 'expected TS2540 for readonly property: ${st_diags}'
	assert wp29b2_has_code(st_diags, 2339), 'expected TS2339 for missing property: ${st_diags}'
	assert wp29b2_has_code(st_diags, 2322), 'expected TS2322 for type/write mismatch: ${st_diags}'
	assert wp29b2_diag_keys(st_diags) == wp29b2_diag_keys(fast_diags), 'ST vs FAST mismatch:\nST=${st_diags}\nFAST=${fast_diags}'
}

fn test_wp29b2_multi_member_outlined_diff_vis_and_heap_spill() {
	mut files := map[string]string{}
	files['wide.ts'] = '
export class C0 { protected vis: string = ""; }
export interface C1 { vis: string; }
export interface C2 { vis: string; extra2: number; }

export interface W0 { p: { w0: 0 }; same: number; wdiff: string | number; opt?: string; }
export interface W1 { p: { w1: 1 }; same: number; wdiff: string | number; opt?: string; }
export interface W2 { p: { w2: 2 }; same: number; get wdiff(): string | number; set wdiff(v: string); }
export interface W3 { p: { w3: 3 }; same: number; readonly ro: boolean; }
export interface W4 { p: { w4: 4 }; }
export interface W5 { p: { w5: 5 }; }
export interface W6 { p: { w6: 6 }; }
export interface W7 { p: { w7: 7 }; }
export interface W8 { p: { w8: 8 }; }
export interface W9 { p: { w9: 9 }; }

export interface LateDiff0 { v: { a: number }; same: string; }
export interface LateDiff1 { v: { a: number }; same: string; }
export interface LateDiff2 { v: { b: boolean }; same: string; }
export interface LateDiff3 { v: { c: string }; same: string; }

export interface Ws0 { get g(): string | number | boolean; set g(v: string | number | boolean); }
export interface Ws1 { get g(): string | number | boolean; set g(v: string | number); }
export interface Ws2 { get g(): string | number | boolean; set g(v: string | boolean); }
export interface Ws3 { get g(): string | number | boolean; set g(v: string | { k3: 3 }); }
export interface Ws4 { get g(): string | number | boolean; set g(v: string | { k4: 4 }); }
export interface Ws5 { get g(): string | number | boolean; set g(v: string | { k5: 5 }); }
export interface Ws6 { get g(): string | number | boolean; set g(v: string | { k6: 6 }); }
export interface Ws7 { get g(): string | number | boolean; set g(v: string | { k7: 7 }); }
export interface Ws8 { get g(): string | number | boolean; set g(v: string | { k8: 8 }); }
export interface Ws9 { get g(): string | number | boolean; set g(v: string | { k9: 9 }); }

export type WideVis = C0 & C1 & C2;
export type VisThenDiff = C0 & C1 & { vis: string; extra: number };
export type VisBeforeLateDiff = C0 & C0 & C1 & { vis: string & { k: 1 } };
export type Wide10 = W0 & W1 & W2 & W3 & W4 & W5 & W6 & W7 & W8 & W9;
export type LateDiff = LateDiff0 & LateDiff1 & LateDiff2 & LateDiff3;
export type WideWriteSpill = Ws0 & Ws1 & Ws2 & Ws3 & Ws4 & Ws5 & Ws6 & Ws7 & Ws8 & Ws9;
export type CyclicIsect = { x: CyclicIsect["x"] } & { x: string };
'
	for i in 0 .. 4 {
		files['check_${i}.ts'] = '
import type {
	WideVis, VisThenDiff, VisBeforeLateDiff, Wide10, LateDiff, WideWriteSpill, CyclicIsect
} from "./wide";

declare const wv: WideVis;
export const wv_${i}: string = wv.vis; // OK (public from C2)

declare const vd: VisThenDiff;
export const vd_${i}: string = vd.vis; // OK (public)

declare const vld: VisBeforeLateDiff;
export const vld_${i}: string = vld.vis; // OK (public)

declare const w10: Wide10;
export const w10_0_${i}: 0 = w10.p.w0;
export const w10_8_${i}: 8 = w10.p.w8;
export const w10_9_${i}: 9 = w10.p.w9;
export const w10_same_${i}: number = w10.same;
export const w10_same_bad_${i}: string = w10.same; // TS2322
export const w10_opt_${i}: string = w10.opt; // TS2322 (still optional)
export const w10_wd_r_${i}: string | number = w10.wdiff;
w10.wdiff = "ok";
w10.wdiff = 5; // TS2322 (write type narrowed at member 2)
w10.ro = false; // TS2540

declare const ld: LateDiff;
export const ld_a_${i}: number = ld.v.a;
export const ld_b_${i}: boolean = ld.v.b;
export const ld_c_${i}: string = ld.v.c;
export const ld_s_${i}: string = ld.same;
export const ld_bad_${i}: number = ld.v.c; // TS2322

declare const wws: WideWriteSpill;
export const wws_r_${i}: string | number | boolean = wws.g;

declare const cy: CyclicIsect;
export const cy_ok_${i}: string = cy.x;
export const cy_bad_${i}: number = cy.x; // TS2322
'
	}
	st_diags := wp29b2_run(files, true)
	fast_diags := wp29b2_run(files, false)
	assert wp29b2_has_code(st_diags, 2322), 'expected TS2322 diagnostics: ${st_diags}'
	assert wp29b2_has_code(st_diags, 2540), 'expected TS2540 diagnostic: ${st_diags}'
	assert wp29b2_diag_keys(st_diags) == wp29b2_diag_keys(fast_diags), 'ST vs FAST mismatch:\nST=${st_diags}\nFAST=${fast_diags}'
}
