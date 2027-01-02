module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program

fn p26_wp5_run(files map[string]string, single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p26_wp5_unit_${os.getpid()}_${single}')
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

fn p26_wp5_sorted_msgs(diags []diag.Diagnostic) []string {
	mut msgs := diags.map('${it.code}:${it.message}')
	msgs.sort()
	return msgs
}

fn test_p26_wp5_intersection_members_bloom_and_brand_parity() {
	mut files := map[string]string{}
	files['types.ts'] = '
export interface SmallBase {
	p0?: string | number;
	p1: number;
	p2: string;
	p3: boolean;
	p4: number;
	p5: string;
	p6: number;
	p7: string;
	p8: boolean;
	p9: number;
	p10: string;
	p11: number;
	p12: string;
	p13: boolean;
	p14: number;
	p15: string;
}
export interface SmallOverlay {
	p0: number;
	p1?: number;
	p16: string;
	p17: number;
}
export interface SelfChain {
	clone(): this;
	value: number;
}
export interface BigBase {
	b0: number; b1: number; b2: number; b3: number; b4: number;
	b5: number; b6: number; b7: number; b8: number; b9: number;
	b10: number; b11: number; b12: number; b13: number; b14: number;
	b15: number; b16: number; b17: number; b18: number; b19: number;
	b20: number; b21: number; b22: number; b23: number; b24: number;
	b25: number; b26: number; b27: number;
}
export interface EmptyBrand {}
export type BrandedBig = BigBase & { readonly __brand: "big" };
export type EmptyFirst = EmptyBrand & SmallBase & SmallOverlay;
export type WithThis = SelfChain & { extra: string };
'
	files['main.ts'] = '
import type { BrandedBig, EmptyFirst, SmallBase, SmallOverlay, WithThis } from "./types";

declare const s: SmallBase & SmallOverlay;
export const ok0: number = s.p0;
export const ok1: number = s.p1;
export const bad0: string = s.p0;
export const ok16: string = s.p16;

declare const ef: EmptyFirst;
export const efOk: number = ef.p0;
export const efBad: string = ef.p0;
export const ef17: number = ef.p17;

declare const bb: BrandedBig;
export const bbOk: number = bb.b27;
export const bbBrand: "big" = bb.__brand;
export const bbBad: string = bb.b0;

declare const wt: WithThis;
export const wtClone: WithThis = wt.clone();
export const wtExtra: string = wtClone.extra;
export const wtBad: number = wtClone.extra;
'
	st_diags := p26_wp5_run(files, true)
	fast_diags := p26_wp5_run(files, false)
	assert st_diags.len >= 4, 'expected type errors for intersection checks: ${st_diags}'
	assert p26_wp5_sorted_msgs(st_diags) == p26_wp5_sorted_msgs(fast_diags), 'ST vs FAST mismatch:\nST=${st_diags}\nFAST=${fast_diags}'
}

fn test_p26_wp5_intersection_prop_lazy_heap_spill_and_shared_cache() {
	mut files := map[string]string{}
	files['shared.ts'] = '
export interface M0 { x: { a0: 0 }; same: string; opt?: string; }
export interface M1 { x: { a1: 1 }; same: string; opt?: string; }
export interface M2 { x: { a2: 2 }; same: string; }
export interface M3 { x: { a3: 3 }; only3: number; }
export interface M4 { x: { a4: 4 }; }
export interface M5 { x: { a5: 5 }; }
export interface M6 { x: { a6: 6 }; }
export interface M7 { x: { a7: 7 }; }
export interface M8 { x: { a8: 8 }; }
export interface M9 { x: { a9: 9 }; }
export interface M10 { x: { a10: 10 }; readonly r: number; }
export interface M11 { x: { a11: 11 }; }

export type WideIsect = M0 & M1 & M2 & M3 & M4 & M5 & M6 & M7 & M8 & M9 & M10 & M11;
export type TriIsect = M0 & M1 & M2;
export type TriUnion = M0 | M1 | M2;
export type WriteSplit = { get v(): string | number; set v(val: string | number); } & { get v(): string | number; set v(val: string); };
'
	for i in 0 .. 4 {
		files['use_${i}.ts'] = '
import type { WideIsect, TriIsect, TriUnion, WriteSplit } from "./shared";
declare const w: WideIsect;
export const x0_${i}: 0 = w.x.a0;
export const x10_${i}: 10 = w.x.a10;
export const x11_${i}: 11 = w.x.a11;
export const same_${i}: string = w.same;
export const opt_${i}: string = w.opt;
export const only3_${i}: number = w.only3;
export const ro_${i}: number = w.r;
export const miss_${i} = w.doesNotExist;
export const bad_${i}: number = w.same;

declare const t: TriIsect;
declare const u: TriUnion;
export const ti_${i}: string = t.same;
export const tu_${i}: string = u.same;

declare const ws: WriteSplit;
export const wsRead_${i}: string | number = ws.v;
'
	}
	st_diags := p26_wp5_run(files, true)
	fast_diags := p26_wp5_run(files, false)
	assert st_diags.len >= 8, 'expected missing prop and mismatch errors: ${st_diags}'
	assert p26_wp5_sorted_msgs(st_diags) == p26_wp5_sorted_msgs(fast_diags), 'ST vs FAST mismatch:\nST=${st_diags}\nFAST=${fast_diags}'
}
