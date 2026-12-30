module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct B5FileSpec {
	name string
	src  string
}

fn b5_check_files(files []B5FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	return res
}

fn b5_diag_sig(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_id}:${d.start}:${d.code}'
	}
	out.sort()
	return out
}

fn test_visited_spill_pool_and_nested_depth_memo() {
	src1 := '
export {};
interface Leaf<A, B> {
	k1: A; k2: B; k3: A; k4: B; k5: A; k6: B; k7: A; k8: B;
	k9: A; k10: B; k11: A; k12: B;
}
interface Nested<A, B> {
	first: Leaf<A, B>;
	second: Leaf<B, A>;
	third: { x: Leaf<A, B>; y: Leaf<B, A> };
}
declare function pick<A, B>(n: Nested<A, B>): [A, B];
const v1: [number, string] = pick({
	first: { k1: 1, k2: "a", k3: 2, k4: "b", k5: 3, k6: "c", k7: 4, k8: "d", k9: 5, k10: "e", k11: 6, k12: "f" },
	second: { k1: "g", k2: 7, k3: "h", k4: 8, k5: "i", k6: 9, k7: "j", k8: 10, k9: "k", k10: 11, k11: "l", k12: 12 },
	third: {
		x: { k1: 1, k2: "a", k3: 2, k4: "b", k5: 3, k6: "c", k7: 4, k8: "d", k9: 5, k10: "e", k11: 6, k12: "f" },
		y: { k1: "g", k2: 7, k3: "h", k4: 8, k5: "i", k6: 9, k7: "j", k8: 10, k9: "k", k10: 11, k11: "l", k12: 12 }
	}
});
const v2: [boolean, string] = pick({
	first: { k1: 1, k2: "a", k3: 2, k4: "b", k5: 3, k6: "c", k7: 4, k8: "d", k9: 5, k10: "e", k11: 6, k12: "f" },
	second: { k1: "g", k2: 7, k3: "h", k4: 8, k5: "i", k6: 9, k7: "j", k8: 10, k9: "k", k10: 11, k11: "l", k12: 12 },
	third: {
		x: { k1: 1, k2: "a", k3: 2, k4: "b", k5: 3, k6: "c", k7: 4, k8: "d", k9: 5, k10: "e", k11: 6, k12: "f" },
		y: { k1: "g", k2: 7, k3: "h", k4: 8, k5: "i", k6: 9, k7: "j", k8: 10, k9: "k", k10: 11, k11: "l", k12: 12 }
	}
});
'
	src2 := '
export {};
interface Box<T> { value: T; tag: "ok"; p1: T; p2: T; p3: T; p4: T; p5: T; p6: T; p7: T; p8: T; }
declare function unbox<T>(b: Box<T> | { value: T; tag: "err" }): T;
const u1: number = unbox({ value: 42, tag: "ok", p1: 1, p2: 2, p3: 3, p4: 4, p5: 5, p6: 6, p7: 7, p8: 8 });
const u2: string = unbox({ value: 42, tag: "ok", p1: 1, p2: 2, p3: 3, p4: 4, p5: 5, p6: 6, p7: 7, p8: 8 });
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	files := [
		B5FileSpec{
			name: 'f1.ts'
			src:  src1
		},
		B5FileSpec{
			name: 'f2.ts'
			src:  src2
		},
		B5FileSpec{
			name: 'f3.ts'
			src:  src1
		},
	]
	r_st := b5_check_files(files, opts, .single_threaded, 1)
	r_mt := b5_check_files(files, opts, .parallel, 4)
	assert r_st.diagnostics.len == 3
	assert b5_diag_sig(r_st) == b5_diag_sig(r_mt)
}

fn test_call_arg_cache_overload_reuse_parity() {
	src := '
declare function ov<T>(x: { a: T; b: number }, fn: (v: T) => void): T;
declare function ov<T>(x: { a: T; c: string }, fn: (v: T) => number): T;
declare function ov<T>(x: { a: T; d: boolean }, fn: (v: T) => string): T;

const ok1: number = ov({ a: 1, c: "hi" }, (v) => v + 1);
const ok2: string = ov({ a: "x", d: true }, (v) => v);
const bad1: boolean = ov({ a: 1, d: true }, (v) => v);
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	files := [B5FileSpec{
		name: 'ov.ts'
		src:  src
	}]
	r_st := b5_check_files(files, opts, .single_threaded, 1)
	r_mt := b5_check_files(files, opts, .parallel, 4)
	assert r_st.diagnostics.len == 2
	assert b5_diag_sig(r_st) == b5_diag_sig(r_mt)
}

fn test_relater_required_prop_fast_reject_and_global_obj_bloom() {
	src := '
interface SmallReq { a: number; b: string; req: boolean; }
interface LargeReq {
	p0?: number; p1?: number; p2?: number; p3?: number; p4?: number;
	p5?: number; p6?: number; p7?: number; p8?: number; p9?: number;
	p10?: number; p11?: number; p12?: number; p13?: number; p14?: number;
	p15?: number; p16?: number; p17?: number; p18?: number; p19?: number;
	p20?: number; p21?: number; p22?: number; p23?: number; p24?: number;
	mustHave: string;
}
declare const smallBad: { a: number; b: string };
const r1: SmallReq = smallBad;

declare const largeOk: {
	p0: number; p1: number; p2: number; p3: number; p4: number;
	p5: number; p6: number; p7: number; p8: number; p9: number;
	p10: number; p11: number; p12: number; p13: number; p14: number;
	p15: number; p16: number; p17: number; p18: number; p19: number;
	p20: number; p21: number; p22: number; p23: number; p24: number;
	mustHave: string;
};
const r2: LargeReq = largeOk;

declare const largeBad: {
	p0: number; p1: number; p2: number; p3: number; p4: number;
	p5: number; p6: number; p7: number; p8: number; p9: number;
	p10: number; p11: number; p12: number; p13: number; p14: number;
	p15: number; p16: number; p17: number; p18: number; p19: number;
	p20: number; p21: number; p22: number; p23: number; p24: number;
};
const r3: LargeReq = largeBad;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	r_st := b5_check_files([B5FileSpec{
		name: 'rel.ts'
		src:  src
	}], opts, .single_threaded, 1)
	assert r_st.diagnostics.len == 2
	assert r_st.diagnostics[0].code == 2741 || r_st.diagnostics[0].code == 2322
	assert r_st.diagnostics[1].code == 2741 || r_st.diagnostics[1].code == 2322
}

fn test_recursive_jsx_deferred_part_split_parity() {
	mut items := []string{cap: 30}
	for i in 0 .. 30 {
		items << '<ItemCard id={${i}} label="item-${i}" onClick={(v) => { const n: number = v; return n + 1; }}><div data-id="inner-${i}"><span>{"hello-" + "${i}"}</span><span>{"world-" + "${i}"}</span><span>{"pad-pad-pad-pad-pad-pad-pad-pad-${i}"}</span></div></ItemCard>'
	}
	src := '
declare namespace JSX {
	interface Element {}
	interface IntrinsicElements {
		div: { "data-id"?: string; children?: any };
		span: { children?: any };
		section: { id?: string; children?: any };
	}
}
interface CardProps {
	id: number;
	label: string;
	onClick: (x: number) => number;
	children?: any;
}
function ItemCard(p: CardProps): JSX.Element {
	return <div data-id={p.label}>{p.children}</div>;
}
export function BigViewA() {
	return <section id="view-a">
		${items.join('\n\t\t')}
	</section>;
}
export function BigViewB() {
	return <section id="view-b">
		<ItemCard id={999} onClick={(v) => v + 1}>
			<div data-id="missing-label"><span>ok</span></div>
		</ItemCard>
	</section>;
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		jsx:                .react_jsx
		no_lib:             .ts_true
	}
	files := [B5FileSpec{
		name: 'big_view.tsx'
		src:  src
	}]
	r_st := b5_check_files(files, opts, .single_threaded, 1)
	r_mt := b5_check_files(files, opts, .parallel, 4)
	assert r_st.diagnostics.len >= 1
	assert b5_diag_sig(r_st) == b5_diag_sig(r_mt)
}
