module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P17hFile {
	name string
	src  string
}

fn p17h_check(files []P17hFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn p17h_diag_sigs(res checker.CheckResult) []string {
	mut out := []string{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << '${d.file_name}:${d.start}:TS${d.code}'
	}
	out.sort()
	return out
}

fn p17h_assert_modes_match(files []P17hFile, min_expected_diags int, max_expected_diags int) []string {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
		no_lib: .ts_true
	}
	res_st := p17h_check(files, opts, .single_threaded, 1)
	res_def := p17h_check(files, opts, .parallel, 4)
	res_fast := p17h_check(files, opts, .fast, 4)
	st_sigs := p17h_diag_sigs(res_st)
	def_sigs := p17h_diag_sigs(res_def)
	fast_sigs := p17h_diag_sigs(res_fast)
	assert st_sigs == def_sigs
	assert st_sigs == fast_sigs
	assert st_sigs.len >= min_expected_diags
	assert st_sigs.len <= max_expected_diags
	return st_sigs
}

// Exercises append_mapper_pairs seen_mask + view_ptr with >64 allocated TypeIds
// (modulo-64 collisions), shadowing (first-wins), and >16-pair fallback boundaries.
fn test_p17h_append_mapper_pairs_collisions_shadowing_and_store_view() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(false, atoms, 10_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}

	// Allocate >64 type parameters so distinct TypeIds collide modulo 64.
	mut tps := []mem.TypeId{cap: 72}
	for _ in 0 .. 72 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
	}
	tp_lo := tps[0]
	mut tp_hi := mem.nil_type_id
	for cand in tps {
		if cand != tp_lo && (u32(cand) & 63) == (u32(tp_lo) & 63) {
			tp_hi = cand
			break
		}
	}
	assert tp_hi != mem.nil_type_id
	assert (u32(tp_lo) & 63) == (u32(tp_hi) & 63)

	m_arr := st.create_type_mapper([tp_lo, tp_hi, tps[1], tps[2]], [st.string_type, st.number_type,
		st.boolean_type, st.void_type])
	md := st.mappers.get(u32(m_arr))
	assert md.kind() == .array
	assert md.list_len() == 4
	vp := st.mapper_pairs.view_ptr(md.list_start(), md.list_len())
	assert !isnil(vp)
	assert st.map_type_param(m_arr, tp_lo) == st.string_type
	assert st.map_type_param(m_arr, tp_hi) == st.number_type
	assert st.map_type_param(m_arr, tps[1]) == st.boolean_type
	assert st.map_type_param(m_arr, tps[2]) == st.void_type
	assert st.map_type_param(m_arr, tps[3]) == tps[3]

	// Build a TypeScript program that forces >64 types plus nested generic shadowing
	// (inner T shadows outer T) and 17-type-parameter generic instantiation.
	mut pad := ''
	for i in 0 .. 70 {
		pad += 'interface Pad${i} { p${i}: number; v${i}: string; }\n'
	}
	src := pad + '
interface Shadow<A, B, C, D> {
	a: A;
	b: B;
	c: C;
	d: D;
	inner: <A>(x: A, y: B) => { first: A; second: B; third: C; fourth: D };
	obj: { p1: A; p2: string; p3: number };
}
declare const s1: Shadow<string, number, boolean, Pad0>;
export const ok1: string = s1.a;
export const ok2: number = s1.inner<number>(1, 2).first;
export const ok3: number = s1.inner<boolean>(true, 2).second;
export const bad1: number = s1.inner<string>("x", 2).first;
export const bad2: string = s1.inner<string>("x", 2).fourth;

interface Big17<
	T0, T1, T2, T3, T4, T5, T6, T7,
	T8, T9, T10, T11, T12, T13, T14, T15, T16
> {
	head: T0;
	mid: T8;
	tail: T16;
}
declare const b17: Big17<
	string, number, boolean, Pad1, Pad2, Pad3, Pad4, Pad5,
	Pad6, Pad7, Pad8, Pad9, Pad10, Pad11, Pad12, Pad13, boolean
>;
export const bOk0: string = b17.head;
export const bOk16: boolean = b17.tail;
export const bBad8: number = b17.mid;
'
	sigs := p17h_assert_modes_match([P17hFile{ name: 'collisions.ts', src: src }], 3, 3)
	assert sigs.len == 3
}

// Exercises prune_object_mapper / try_prune_sig_mapper .merged short-circuit,
// stamp_lazy_shell_tp_var_bits direct tree walk (both concrete and free-TP targets),
// and compose_sequential_mapper .array+.simple (disjoint, dependent, shadowed, n=15/16).
fn test_p17h_merged_prune_lazy_shell_and_compose_array_simple() {
	src := '
interface Box<T> { value: T; }
interface Pair<A, B> { first: A; second: B; }

interface Outer<A, B, C, D, E> {
	onlyA: { x: A; y: number };
	onlyAB: { a: A; b: B; label: string };
	sigOnlyB: (b: B, extra: number) => B;
	sigNone: (x: string) => number;
	sigWithFree: <U>(b: B, u: U) => Pair<B, U>;
	nested: <X>(x: X) => OuterStep<A, B, C, D, X>;
	chain: <Y>(y: Y) => {
		arrRes: Pair<A, Y>;
		keepB: B;
		keepE: E;
		innerObj: { a: A; c: C; d: D; y: Y };
	};
}

interface OuterStep<A, B, C, D, X> {
	a: A;
	b: B;
	c: C;
	d: D;
	x: X;
	apply: <Z>(z: Z) => { a: A; x: X; z: Z; fixed: string };
}

declare const o: Outer<string, number, boolean, { d: number }, { e: string }>;
export const okA: string = o.onlyA.x;
export const badA: number = o.onlyA.x;
export const okSigB: number = o.sigOnlyB(1, 2);
export const badSigB: string = o.sigOnlyB(1, 2);
export const okSigNone: number = o.sigNone("ok");
export const badSigNone: string = o.sigNone("ok");
export const okFree: boolean = o.sigWithFree<boolean>(1, true).second;
export const badFree: string = o.sigWithFree<boolean>(1, true).first;
export const okChain: string = o.chain<boolean>(true).arrRes.first;
export const badChain: number = o.chain<boolean>(true).arrRes.second;
export const okNested: boolean = o.nested<number>(1).apply<boolean>(true).z;
export const badNested: string = o.nested<number>(1).apply<boolean>(true).x;

// Target of .array mapper references source of .simple mapper (non-disjoint composition).
interface DepOuter<A, B, C> {
	make<D>(d: D): DepInner<A, D, C>;
}
interface DepInner<X, Y, Z> {
	read(): { x: X; y: Y; z: Z };
}
declare const dep: DepOuter<string, number, boolean>;
export const okDep: number = dep.make<number>(42).read().y;
export const badDep: string = dep.make<number>(42).read().y;

// Boundary: 15-param generic composed with a 1-param inner signature (n1=15 -> 16)
// and 16-param generic composed with a 1-param inner signature (n1=16 -> overflow fallback).
interface Arr15<
	T0, T1, T2, T3, T4, T5, T6, T7,
	T8, T9, T10, T11, T12, T13, T14
> {
	wrap<W>(w: W): { first: T0; last: T14; inner: W; plain: number };
}
interface Arr16<
	T0, T1, T2, T3, T4, T5, T6, T7,
	T8, T9, T10, T11, T12, T13, T14, T15
> {
	wrap<W>(w: W): { first: T0; last: T15; inner: W; plain: number };
}
declare const a15: Arr15<string, number, boolean, string, number, boolean, string, number, boolean, string, number, boolean, string, number, boolean>;
declare const a16: Arr16<string, number, boolean, string, number, boolean, string, number, boolean, string, number, boolean, string, number, boolean, string>;
export const ok15: boolean = a15.wrap<number>(1).last;
export const bad15: string = a15.wrap<number>(1).inner;
export const ok16: string = a16.wrap<boolean>(true).last;
export const bad16: number = a16.wrap<boolean>(true).inner;
'
	sigs := p17h_assert_modes_match([P17hFile{ name: 'merged_compose.ts', src: src }], 9, 9)
	assert sigs.len == 9
}

// Verifies identity/disjoint instantiation parity across repeated union-2,
// type-reference (1..3), and anonymous object checks (kept in instantiation_cache
// to avoid +185k extra instantiations on t3-server under inst_l1 eviction).
fn test_p17h_identity_instantiation_parity() {
	src := '
interface Plain { p: number; q: string; }
interface Wrap1<A> { a: A; }
interface Wrap2<A, B> { a: A; b: B; }
interface Wrap3<A, B, C> { a: A; b: B; c: C; }
interface Holder<T> {
	u2: string | number;
	u2Mixed: T | number;
	w1Conc: Wrap1<string>;
	w2Conc: Wrap2<string, number>;
	w3Conc: Wrap3<string, number, boolean>;
	w3Mixed: Wrap3<string, T, boolean>;
	anonConc: { x: number; y: string; z: Plain };
	anonMix: { x: T; y: string };
}

declare const h1: Holder<boolean>;
declare const h2: Holder<string>;
declare const h3: Holder<number>;

export const okU1: string | number = h1.u2;
export const okU2: string | number = h2.u2;
export const okU3: string | number = h3.u2;
export const badU: boolean = h1.u2;
export const okW1: Wrap1<string> = h1.w1Conc;
export const okW2: Wrap2<string, number> = h2.w2Conc;
export const okW3: Wrap3<string, number, boolean> = h3.w3Conc;
export const badW3: Wrap3<number, number, boolean> = h3.w3Conc;
export const okM: boolean = h1.w3Mixed.b;
export const badM: string = h1.w3Mixed.b;
export const okAnon: number = h1.anonConc.x;
export const okAnonMix: string = h2.anonMix.x;
export const badAnonMix: number = h2.anonMix.x;
'
	sigs := p17h_assert_modes_match([P17hFile{ name: 'identity_skip.ts', src: src }], 4, 4)
	assert sigs.len == 4
}
