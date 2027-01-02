module main

import os
import src.diag
import src.fs
import src.module as tsmod
import src.program
import strings

fn p27_wpf_run(files map[string]string, single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p27_wpf_unit_${os.getpid()}_${single}_${files.len}')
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

fn p27_wpf_sorted_msgs(diags []diag.Diagnostic) []string {
	mut msgs := diags.map('${it.code}:${it.message}')
	msgs.sort()
	return msgs
}

fn test_p27_wpf_shared_cur_sym_gen_wrap_and_scoping_parity() {
	mut files := map[string]string{}
	files['shared_ns.ts'] = '
export namespace NS {
	export interface Item { id: number; tag: string; }
	export const count: number = 7;
	export type Pair = [Item, number];
}
export type SharedAlias<T> = T extends string ? { kind: "s"; v: T } : { kind: "n"; v: number };
'
	// 270 files exceed the 8-bit generation counter (1..255) to exercise wraparound memset cleanly.
	for i in 0 .. 270 {
		mut sb := strings.new_builder(256)
		sb.writeln('import { NS, type SharedAlias } from "./shared_ns";')
		sb.writeln('type Local_${i} = { idx: ${i}; next: Local_${i} | null };')
		sb.writeln('export interface Box_${i} extends NS.Item { own: Local_${i}; a: SharedAlias<"ok">; }')
		sb.writeln('export const v_${i}: NS.Item = { id: NS.count, tag: "${i}" };')
		if i % 30 == 0 {
			sb.writeln('export const bad_${i}: number = v_${i}.tag;')
		}
		if i % 45 == 0 {
			sb.writeln('export const miss_${i}: MissingSym_${i} = 1;')
		}
		files['f_${i}.ts'] = sb.str()
	}
	st_diags := p27_wpf_run(files, true)
	fast_diags := p27_wpf_run(files, false)
	assert st_diags.len >= 15, 'expected type/missing-symbol errors across wrap batch: ${st_diags.len}'
	assert p27_wpf_sorted_msgs(st_diags) == p27_wpf_sorted_msgs(fast_diags), 'ST vs FAST mismatch:\nST=${p27_wpf_sorted_msgs(st_diags)}\nFAST=${p27_wpf_sorted_msgs(fast_diags)}'
}

fn test_p27_wpf_union_long_cache_exact_match_and_wrap_parity() {
	mut files := map[string]string{}
	mut types_sb := strings.new_builder(8192)
	for i in 0 .. 40 {
		types_sb.writeln('export interface K${i} { k: ${i}; v${i}: number; }')
	}
	// Unions spanning lengths 5..13 (UnionCallMultiSlot) and 14..40 (UnionLongCache).
	for i in 0 .. 10 {
		mut u5 := []string{}
		for j in 0 .. 7 {
			u5 << 'K${(i + j) % 40}'
		}
		types_sb.writeln('export type U7_${i} = ${u5.join(" | ")};')
	}
	// Exact same sequence repeated + a near-identical sequence differing only at the last member.
	mut base20 := []string{}
	for j in 0 .. 19 {
		base20 << 'K${j}'
	}
	mut alt20_a := base20.clone()
	alt20_a << 'K19'
	mut alt20_b := base20.clone()
	alt20_b << 'K20'
	types_sb.writeln('export type LongA1 = ${alt20_a.join(" | ")};')
	types_sb.writeln('export type LongA2 = ${alt20_a.join(" | ")};')
	types_sb.writeln('export type LongB = ${alt20_b.join(" | ")};')
	// Nested unions (>= 14 union members passed directly into get_union_type_long_cached).
	for g in 0 .. 20 {
		types_sb.writeln('export type G${g} = K${g} | K${g + 20};')
	}
	mut g_seq := []string{}
	for g in 0 .. 18 {
		g_seq << 'G${g}'
	}
	mut g_alt := g_seq.clone()
	g_alt[17] = 'G18'
	types_sb.writeln('export type NestedLong1 = ${g_seq.join(" | ")};')
	types_sb.writeln('export type NestedLong2 = ${g_seq.join(" | ")};')
	types_sb.writeln('export type NestedLongAlt = ${g_alt.join(" | ")};')
	// Generate > 900 distinct 20-member union inputs (900*20 = 18000 > 16384) to force UnionLongCache arena wraparound.
	for r in 0 .. 900 {
		mut parts := []string{cap: 20}
		for j in 0 .. 18 {
			parts << 'G${(r + j) % 20}'
		}
		parts << 'G${(r * 7) % 20}'
		parts << 'G${(r * 13 + 3) % 20}'
		types_sb.writeln('export type W${r} = ${parts.join(" | ")};')
	}
	files['unions.ts'] = types_sb.str()
	files['main.ts'] = '
import type { LongA1, LongA2, LongB, NestedLong1, NestedLong2, NestedLongAlt, K19, K20, K37, K38, W0, W899 } from "./unions";

export const okA: LongA2 = {} as LongA1;
export const okK19: LongA1 = { k: 19, v19: 1 };
export const badK20OnA: LongA1 = { k: 20, v20: 1 } as K20;
export const okK20OnB: LongB = { k: 20, v20: 1 } as K20;
export const okNested: NestedLong2 = {} as NestedLong1;
export const okG17: NestedLong1 = { k: 37, v37: 1 } as K37;
export const badG18OnNested: NestedLong1 = { k: 38, v38: 1 } as K38;
export const okG18OnAlt: NestedLongAlt = { k: 38, v38: 1 } as K38;
export const okK19InA2: LongA2 = { k: 19, v19: 2 } as K19;
export const okW: W0 = {} as W899;
export const badW: number = {} as W0;
'
	st_diags := p27_wpf_run(files, true)
	fast_diags := p27_wpf_run(files, false)
	assert st_diags.len >= 2, 'expected mismatch errors from near-identical long unions: ${st_diags}'
	assert p27_wpf_sorted_msgs(st_diags) == p27_wpf_sorted_msgs(fast_diags), 'ST vs FAST mismatch:\nST=${p27_wpf_sorted_msgs(st_diags)}\nFAST=${p27_wpf_sorted_msgs(fast_diags)}'
}
