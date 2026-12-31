module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P16bFile {
	name string
	src  string
}

fn p16b_check(files []P16bFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src.clone(), sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	resolved_imports := map[u64]mem.FileId{}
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

fn p16b_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_name}:${d.start}:${d.length}:TS${d.code}'
	}
	out.sort()
	return out
}

fn test_p16b_regular_object_literal_dedup_and_freshness() {
	mut files := []P16bFile{}
	files << P16bFile{
		name: 'shared_defs.ts'
		src:  '
export interface Target { a: number; b?: string; }
export function takeTarget(t: Target): number { return t.a; }
export interface NestedTarget { inner: { x: number; y: string }; }
export function takeNested(t: NestedTarget): number { return t.inner.x; }
export const baseObj = { a: 1, b: "ok", extra: 9 };
export const okRegular: number = takeTarget(baseObj);
export const badFresh: number = takeTarget({ a: 1, extra: 2 });
export const okNested: number = takeNested({ inner: { x: 1, y: "ok" } });
export const badNestedFresh: number = takeNested({ inner: { x: 1, y: "ok", z: 3 } });
'
	}
	for i in 0 .. 16 {
		files << P16bFile{
			name: 'w_${i}.ts'
			src:  '
import { takeTarget, takeNested } from "./shared_defs";
export const r1 = { a: 1, b: "same", c: true };
export const r2 = { a: 1, b: "same", c: true };
export const r3 = { a: 1, b: "same", c: true };
export const r4 = { a: 1, b: "same", c: true };
export const n1 = { inner: { x: 1, y: "ok" } };
export const n2 = { inner: { x: 1, y: "ok" } };
export function f_${i}() {
	const v = { a: 1, extra: ${i} };
	takeTarget(v);
	takeTarget({ a: 1, extra: ${i} });
	takeNested({ inner: { x: 1, y: "ok" } });
	return [r1, r2, r3, r4, n1, n2];
}
'
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	st := p16b_check(files, opts, .single_threaded, 1)
	par := p16b_check(files, opts, .parallel, 4)
	fast := p16b_check(files, opts, .fast, 4)

	st_sig := p16b_diag_sig(st)
	par_sig := p16b_diag_sig(par)
	fast_sig := p16b_diag_sig(fast)
	assert st_sig == par_sig
	assert st_sig == fast_sig
	// Fresh literal excess-property errors must fire; widened regular vars must not.
	assert st.diagnostics.any(it.code == 2353 && it.file_name.ends_with('shared_defs.ts'))
	assert st.diagnostics.filter(it.code == 2353 && it.file_name.starts_with('w_')).len == 16
	assert st.stats.types > 0

	// Compare type growth when widening the same object literal 1 vs 20 times:
	// dedup via shared_anon_obj_cache reuses the same regular TypeId for identical (mid, eff_flags).
	mut small_files := [
		P16bFile{
			name: 'a.ts'
			src:  'export const c0 = { a: 1, b: "dedup", c: true, d: 42 };
export const k0 = c0;
export class Box { readonly p0 = c0; }
'
		},
	]
	mut many_src := 'export const c0 = { a: 1, b: "dedup", c: true, d: 42 };\n'
	mut cls_src := 'export class Box {\n'
	for i in 0 .. 20 {
		many_src += 'export const k${i} = c0;\n'
		cls_src += '\treadonly p${i} = c0;\n'
	}
	cls_src += '}\n'
	mut many_files := [P16bFile{
		name: 'a.ts'
		src:  many_src + cls_src
	}]
	r_small := p16b_check(small_files, opts, .single_threaded, 1)
	r_many := p16b_check(many_files, opts, .single_threaded, 1)
	assert r_small.diagnostics.len == 0
	assert r_many.diagnostics.len == 0
	// Deduplicated regular types stay far below naive 20x allocation growth.
	assert r_many.stats.types - r_small.stats.types < 5
}

fn test_p16b_sig_inst_l1_tp_mask_and_guards() {
	src := '
export interface Box<T> {
	get(): T;
	map<U>(fn: (x: T) => U): Box<U>;
	fixed(n: number): string;
	nest<U>(fn: (x: U) => T): U;
}
export type Rec<T> = {
	value: T;
	next<U>(f: (x: T) => Rec<U>): Rec<U>;
};
export function wrap<T>(box: Box<T>, rec: Rec<T>) {
	const a = box.fixed(1);
	const b = box.fixed(2);
	const c = box.map((x) => String(x));
	const d = box.map((x) => String(x));
	const e = box.nest((s: string) => box.get());
	const f = rec.next((x) => rec);
	const bad: number = a;
	return { a, b, c, d, e, f, bad };
}
export function useWrap(b1: Box<number>, r1: Rec<number>, b2: Box<string>, r2: Rec<string>) {
	const x1 = wrap(b1, r1);
	const x2 = wrap(b1, r1);
	const x3 = wrap(b2, r2);
	const x4 = wrap(b2, r2);
	return [x1, x2, x3, x4];
}
'
	mut files := []P16bFile{}
	for i in 0 .. 8 {
		files << P16bFile{
			name: 'sig_${i}.ts'
			src:  src
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	st := p16b_check(files, opts, .single_threaded, 1)
	par := p16b_check(files, opts, .parallel, 4)
	fast := p16b_check(files, opts, .fast, 4)
	assert p16b_diag_sig(st) == p16b_diag_sig(par)
	assert p16b_diag_sig(st) == p16b_diag_sig(fast)
	assert st.diagnostics.any(it.code == 2322)
}

fn p16b_lit_union(prefix string, count int) string {
	mut parts := []string{cap: count}
	for i in 0 .. count {
		parts << '"${prefix}_${i}"'
	}
	return parts.join(' | ')
}

fn test_p16b_union_stack_boundary_and_heap_spill() {
	u_small_a := p16b_lit_union('sa', 8)
	u_small_b := p16b_lit_union('sb', 8)
	u_med_a := p16b_lit_union('ma', 20)
	u_med_b := p16b_lit_union('mb', 22)
	u_med_c := p16b_lit_union('mc', 22) // 20+22+22 = 64 exact stack boundary
	u_big_a := p16b_lit_union('ba', 24)
	u_big_b := p16b_lit_union('bb', 24)
	u_big_c := p16b_lit_union('bc', 17) // 24+24+17 = 65 heap boundary
	u_huge_a := p16b_lit_union('ha', 40)
	u_huge_b := p16b_lit_union('hb', 40)
	u_huge_c := p16b_lit_union('hc', 40) // 120 members multi-run merge

	src := '
type SmallA = ${u_small_a};
type SmallB = ${u_small_b};
type Small = SmallA | SmallB;
type MedA = ${u_med_a};
type MedB = ${u_med_b};
type MedC = ${u_med_c};
type Exact64 = MedA | MedB | MedC;
type BigA = ${u_big_a};
type BigB = ${u_big_b};
type BigC = ${u_big_c};
type Spill65 = BigA | BigB | BigC;
type HugeA = ${u_huge_a};
type HugeB = ${u_huge_b};
type HugeC = ${u_huge_c};
type Huge120 = HugeA | HugeB | HugeC;
type CollapseStr = MedA | MedB | string;
type CollapseAny = BigA | BigB | any;
type CollapseUnknown = BigA | BigB | unknown;
type StripNever = SmallA | never | SmallB;
export const okSmall: Small = "sa_0";
export const ok64: Exact64 = "mc_21";
export const bad64: Exact64 = "nope";
export const ok65: Spill65 = "bc_16";
export const bad65: Spill65 = "nope";
export const ok120: Huge120 = "hc_39";
export const bad120: Huge120 = "nope";
export const okStr: CollapseStr = "anything";
export const okAny: CollapseAny = 123;
export const okUnk: CollapseUnknown = "x";
export const okNev: StripNever = "sb_7";
'
	mut files := []P16bFile{}
	for i in 0 .. 4 {
		files << P16bFile{
			name: 'u_${i}.ts'
			src:  src
		}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	st := p16b_check(files, opts, .single_threaded, 1)
	par := p16b_check(files, opts, .parallel, 4)
	fast := p16b_check(files, opts, .fast, 4)
	assert p16b_diag_sig(st) == p16b_diag_sig(par)
	assert p16b_diag_sig(st) == p16b_diag_sig(fast)
	// 3 bad assignments per file * 4 files = 12 TS2322 errors.
	assert st.diagnostics.filter(it.code == 2322).len == 12
	assert st.diagnostics.len == 12
}
