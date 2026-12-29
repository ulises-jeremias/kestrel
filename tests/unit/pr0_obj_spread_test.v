module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct Pr0SpreadFile {
	name string
	src  string
}

fn pr0_check_files(files []Pr0SpreadFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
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
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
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

fn pr0_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn pr0_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
}

fn pr0_check_all_modes(src string, opts tsmod.CompilerOptions, expected_codes []int) {
	files := [
		Pr0SpreadFile{'a.ts', src},
		Pr0SpreadFile{'b.ts', 'export const bKeep = 1;'},
	]
	r_single := pr0_check_files(files, opts, .single_threaded, 1)
	r_def := pr0_check_files(files, opts, .parallel, 4)
	r_fast := pr0_check_files(files, opts, .fast, 4)
	assert pr0_diag_codes(r_single) == expected_codes, 'single_threaded mismatch: ${r_single.diagnostics}'
	assert pr0_diag_codes(r_def) == expected_codes, 'default mismatch: ${r_def.diagnostics}'
	assert pr0_diag_codes(r_fast) == expected_codes, 'fast mismatch: ${r_fast.diagnostics}'
}

fn test_pr0_large_discriminated_union_spread_preserves_correlation() {
	mut variants := []string{}
	for i in 0 .. 12 {
		variants << '{ kind: "k${i}"; v${i}: number }'
	}
	src := '
type U = ${variants.join(' | ')};
declare const u: U;
const x = { ...u, extra: true };
if (x.kind === "k0") {
	const ok: number = x.v0;
	const okExtra: boolean = x.extra;
	const bad: string = x.v0;
}
const unnarrowed = x.v0;
'
	pr0_check_all_modes(src, pr0_strict_opts(), [2322, 2339])
}

fn test_pr0_wide_member_object_spread_above_48_props_preserves_correlation() {
	mut extra_props := []string{}
	for i in 0 .. 52 {
		extra_props << 'p${i}: number'
	}
	wide := extra_props.join('; ')
	src := '
type W = { kind: "a"; ${wide}; aOnly: number } | { kind: "b"; ${wide}; bOnly: string };
declare const w: W;
const x = { ...w };
if (x.kind === "a") {
	const okA: number = x.aOnly;
	const badA: string = x.aOnly;
} else {
	const okB: string = x.bOnly;
}
const missing = x.aOnly;
'
	pr0_check_all_modes(src, pr0_strict_opts(), [2322, 2339])
}

fn test_pr0_exact_optional_property_types_union_and_conditional_spread() {
	src := '
type U = { kind: "a"; x: number } | { kind: "b"; y: string };
declare const u: U;
const spreadU = { ...u };
const sameU: U = spreadU;
if (spreadU.kind === "a") {
	const n: number = spreadU.x;
}
const badAccess = spreadU.x;

declare const cond: boolean;
const o1: { a: number; x?: string } = { a: 1, ...(cond ? { x: "hi" } : {}) };
const o2: { a: number; x?: string } = { a: 1, ...(cond ? { x: "hi" } : undefined) };
const r1: string | undefined = o1.x;
const r2: string | undefined = o2.x;
'
	mut opts := pr0_strict_opts()
	opts.exact_optional_property_types = .ts_true
	pr0_check_all_modes(src, opts, [2339])
}

fn test_pr0_multi_union_cartesian_product_and_optional_empty_merge() {
	mut a_parts := []string{}
	for i in 0 .. 5 {
		a_parts << '{ tagA: "a${i}"; valA${i}: number }'
	}
	mut b_parts := []string{}
	for i in 0 .. 6 {
		b_parts << '{ tagB: "b${i}"; valB${i}: string }'
	}
	src := '
type A = ${a_parts.join(' | ')};
type B = ${b_parts.join(' | ')};
declare const a: A;
declare const b: B;
declare const cond: boolean;
const merged = { ...a, ...b, ...(cond ? { opt: 1 } : undefined) };
if (merged.tagA === "a2" && merged.tagB === "b4") {
	const na: number = merged.valA2;
	const sb: string = merged.valB4;
	const op: number | undefined = merged.opt;
	const bad: boolean = merged.valA2;
}
declare const u2: { kind: "a"; a: number } | { kind: "b"; b: string } | undefined;
const x2 = { c: true, ...u2 };
const ok2: { c: boolean; kind: "a"; a: number } | { c: boolean; kind: "b"; b: string } | { c: boolean } = x2;
const bad2 = x2.kind;
'
	pr0_check_all_modes(src, pr0_strict_opts(), [2322, 2339])
}

fn test_pr0_optional_property_spread_overwrites_and_merges() {
	src := '
declare const optA: { x?: string };
declare const optB: { x?: number };
const o1 = { ...optA, ...optB };
const ok1: string | number | undefined = o1.x;
const bad1: number | undefined = o1.x;
const bad2: string | undefined = o1.x;

declare const reqB: { x: number };
const o2 = { ...optA, ...reqB };
const ok2: number = o2.x;
const bad3: string = o2.x;

const o3 = { x: 1, ...optA };
const ok3: number | string = o3.x;
const bad4: number = o3.x;

declare const cond1: boolean;
declare const cond2: boolean;
const o4 = { ...(cond1 ? { x: "a" } : {}), ...(cond2 ? { x: 1 } : {}) };
const ok4: string | number | undefined = o4.x;
const bad5: number | undefined = o4.x;
'
	pr0_check_all_modes(src, pr0_strict_opts(), [2322, 2322, 2322, 2322, 2322])
}

fn test_pr0_overwritten_discriminant_across_spread() {
	src := '
type U = { kind: "a"; x: number } | { kind: "b"; y: string };
declare const u: U;
const x1 = { ...u, kind: "c" as const };
const bad1 = x1.x;
const bad2: U = x1;

const x2 = { kind: "a" as const, ...u };
if (x2.kind === "a") {
	const ok2: number = x2.x;
}
'
	pr0_check_all_modes(src, pr0_strict_opts(), [2339, 2322])
}

fn make_union_type_expr(prefix string, count int) string {
	mut parts := []string{cap: count}
	for i in 0 .. count {
		parts << '{ ${prefix}: "${prefix}${i}" }'
	}
	return parts.join(' | ')
}

fn test_pr0_cross_product_complexity_limit_boundary() {
	u_a := make_union_type_expr('a', 100)
	u_b_ok := make_union_type_expr('b', 999)
	src_ok := '
type A = ${u_a};
type B = ${u_b_ok};
declare const a: A;
declare const b: B;
const c = { ...a, ...b };
'
	pr0_check_all_modes(src_ok, pr0_strict_opts(), [])

	u_b_err := make_union_type_expr('b', 1000)
	src_err := '
type A = ${u_a};
type B = ${u_b_err};
declare const a: A;
declare const b: B;
const c = { ...a, ...b };
'
	pr0_check_all_modes(src_err, pr0_strict_opts(), [2590])
}
