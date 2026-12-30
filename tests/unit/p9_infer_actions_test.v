module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P9iFileSpec {
	name string
	src  string
}

struct P9iDiagSig {
	file string
	pos  i32
	len  i32
	code u32
}

fn p9i_check_files(files []P9iFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn p9i_diag_sigs(res checker.CheckResult) []P9iDiagSig {
	mut out := []P9iDiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P9iDiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
		}
	}
	out.sort_with_compare(fn (a &P9iDiagSig, b &P9iDiagSig) int {
		if a.file != b.file {
			return if a.file < b.file { -1 } else { 1 }
		}
		if a.pos != b.pos {
			return if a.pos < b.pos { -1 } else { 1 }
		}
		if a.code != b.code {
			return if a.code < b.code { -1 } else { 1 }
		}
		return if a.len < b.len { -1 } else if a.len > b.len { 1 } else { 0 }
	})
	return out
}

fn p9i_assert_parity(files []P9iFileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := p9i_check_files(files, opts, .single_threaded, 1)
	res_fast := p9i_check_files(files, opts, .fast, 4)
	st_sigs := p9i_diag_sigs(res_st)
	fast_sigs := p9i_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn p9i_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn test_set_and_readonly_set_contextual_typing() {
	src := '
export {};
interface Iterable<T> {
	readonly length: number;
	readonly [n: number]: T;
}
interface ArrayLike<T> {
	readonly length: number;
	readonly [n: number]: T;
}
interface Array<T> extends Iterable<T> {
	readonly length: number;
	readonly [n: number]: T;
}
interface ReadonlySet<T> {
	has(value: T): boolean;
	values(): Iterable<T>;
	readonly size: number;
}
interface Set<T> extends ReadonlySet<T> {
	add(value: T): this;
}
interface SetConstructor {
	// Put Iterable<T> | null FIRST (matches merged es2015.collection + es2015.iterable)
	new <T>(iterable?: Iterable<T> | null): Set<T>;
	new <T = any>(values?: readonly T[] | null): Set<T>;
	new (): Set<any>;
}
declare const Set: SetConstructor;

const m3: Set<"a" | "b"> = new Set(["a"]);
const m3b: Set<"a" | "b"> = new Set(["a", "b"]);
const m4: ReadonlySet<"a" | "b"> = new Set(["a"]);
const m9: Set<string> = new Set(["a"]);
m9.add("other");

// Must stay Set<string>, NOT narrowed to Set<"a">!
const m9_check: Set<string> = m9;
interface ReadonlyBox<T> { get(): T; }
declare function setToBox<T>(s: Set<T>): ReadonlyBox<T>;
const m9_bad: ReadonlyBox<"a" | "b"> = setToBox(m9);
const m3_ok_box: ReadonlyBox<"a" | "b"> = setToBox(m3);
const m3_bad_box: ReadonlyBox<"a"> = setToBox(m3);

// Invalid literals must still fail contextual typing!
const bad3: Set<"a" | "b"> = new Set(["c"]);
const bad4: ReadonlySet<"a" | "b"> = new Set(["a", "c"]);

// ArrayLike contextual element typing
const al_ok: ArrayLike<"x" | "y"> = ["x"];
const al_bad: ArrayLike<"x" | "y"> = ["z"];

// Iterable contextual element typing via helper
declare function takeIter<T>(it: Iterable<T>): T;
const it_ok: "a" | "b" = takeIter(["a"]);
const it_bad: "a" | "b" = takeIter(["c"]);
'
	res := p9i_assert_parity([P9iFileSpec{
		name: 'set_ctx.ts'
		src:  src
	}], p9i_strict_opts())
	codes := res.diagnostics.map(it.code)
	assert codes.len == 6, 'expected 6 diagnostics (m9_bad, m3_bad_box, bad3, bad4, al_bad, it_bad), got ${res.diagnostics}'
	for code in codes {
		assert code == u32(2322) || code == u32(2345), 'unexpected code ${code} in ${res.diagnostics}'
	}
}

fn test_infer_actions_tp_sig_isolation_and_contravariance() {
	src := '
export {};
interface DeepMeta {
	k1: string;
	k2: number;
	k3: boolean;
	k4: { x: string; y: number };
	k5: { m: boolean; n: string };
}
interface Dual<T, U> {
	meta: DeepMeta;
	first: T;
	second: U;
}
declare function inferBoth<T, U>(d: Dual<T, U>): [T, U];
declare function inferFirstOnly<T>(d: Dual<T, number>): T;
declare function inferSecondOnly<U>(d: Dual<string, U>): U;
declare function inferFirstFromMixed<T>(d: Dual<T, any>, extra: T): T;

interface DualMulti<T, U> {
	meta: DeepMeta;
	a: T;
	b: U;
	cb: (x: T) => U;
}
declare function runDualMulti<T, U>(x: DualMulti<T, U>): [T, U];
declare function runDualFixedU<T>(x: DualMulti<T, string>): T;
declare function runDualFixedT<U>(x: DualMulti<number, U>): U;

const src1: { meta: DeepMeta; first: "hi"; second: 42 } = {
	meta: { k1: "a", k2: 1, k3: true, k4: { x: "x", y: 2 }, k5: { m: false, n: "n" } },
	first: "hi",
	second: 42,
};
// Warm act_seen and populate actions for multiple tp_sigs on same/similar target shapes
const b1 = inferBoth(src1);
const b2 = inferBoth(src1);
const b3 = inferBoth(src1);
const f1 = inferFirstOnly({ meta: src1.meta, first: true, second: 1 });
const f2 = inferFirstOnly({ meta: src1.meta, first: true, second: 1 });
const f3 = inferFirstOnly({ meta: src1.meta, first: true, second: 1 });
const s1 = inferSecondOnly({ meta: src1.meta, first: "x", second: 99 });
const s2 = inferSecondOnly({ meta: src1.meta, first: "x", second: 99 });
const s3 = inferSecondOnly({ meta: src1.meta, first: "x", second: 99 });
const m1 = inferFirstFromMixed(src1, "ok");
const m2 = inferFirstFromMixed(src1, "ok");
const m3 = inferFirstFromMixed(src1, "ok");

const dm: { meta: DeepMeta; a: number; b: string; cb: (x: number) => string } = {
	meta: src1.meta,
	a: 1,
	b: "s",
	cb: (x) => "",
};
const dm1 = runDualMulti(dm);
const dm2 = runDualMulti(dm);
const dm3 = runDualMulti(dm);
const dft1 = runDualFixedU(dm);
const dft2 = runDualFixedU(dm);
const dft3 = runDualFixedU(dm);
const dfu1 = runDualFixedT(dm);
const dfu2 = runDualFixedT(dm);
const dfu3 = runDualFixedT(dm);

// Verify exact inferred types (no lost candidates or leaked tp_sig!)
const ok_b: [string, number] = b3;
const bad_b1: [number, number] = b3;
const bad_b2: [string, string] = b3;
const ok_f: boolean = f3;
const bad_f: number = f3;
const ok_s: number = s3;
const bad_s: string = s3;
const ok_m: string = m3;
const ok_dm: [number, string] = dm3;
const bad_dm: [string, number] = dm3;
const ok_dft: number = dft3;
const bad_dft: string = dft3;
const ok_dfu: string = dfu3;
const bad_dfu: number = dfu3;

// Contravariant flip vs covariant reuse on identical (source, target) pair
interface Box<T> {
	meta: DeepMeta;
	v: T;
}
declare function cov<T>(b: Box<T>): T;
declare function contra<T>(f: (b: Box<T>) => void): T;
declare const bNum: Box<number>;
declare const bStr: Box<string>;
const c1: number = cov(bNum);
const c2: number = cov(bNum);
const c3: number = cov(bNum);
const ct1: string = contra((b: Box<string>) => {});
const ct2: string = contra((b: Box<string>) => {});
const ct3: string = contra((b: Box<string>) => {});
const ct_bad: number = ct3;
'
	res := p9i_assert_parity([P9iFileSpec{
		name: 'actions_tpsig.ts'
		src:  src
	}], p9i_strict_opts())
	assert res.diagnostics.len == 8, 'expected 8 TS2322 errors, got ${res.diagnostics}'
	for d in res.diagnostics {
		assert d.code == u32(2322), 'expected TS2322, got ${d}'
	}
}

fn test_infer_actions_alias_base_mapped_and_unit_mismatch() {
	src := '
export {};
interface Deep {
	a: string;
	b: number;
	c: boolean;
}
// 1. Discriminated union unit mismatch
interface BranchA { tag: "a"; deep: Deep; val: number; }
interface BranchB<T> { tag: "b"; deep: Deep; val: T; }
interface BranchC<T> { tag: "c"; deep: Deep; val: T; }
declare function matchBranch<T>(x: BranchA | BranchB<T> | BranchC<T>): T;
declare const ba: BranchA;
declare const bb: BranchB<string>;
declare const bc: BranchC<boolean>;
const mb1 = matchBranch(bb);
const mb2 = matchBranch(bb);
const mb3 = matchBranch(bb);
const mc1 = matchBranch(bc);
const mc2 = matchBranch(bc);
const mc3 = matchBranch(bc);
const ok_mb: string = mb3;
const bad_mb: number = mb3;
const ok_mc: boolean = mc3;
const bad_mc: string = mc3;

// 2. Deferred alias target expansion
type Wrap<T> = { readonly inner: T; readonly deep: Deep };
declare function unwrap<T>(w: Wrap<T>): T;
declare const wNum: { inner: number; deep: Deep };
declare const wStr: { inner: string; deep: Deep };
const u1 = unwrap(wNum);
const u2 = unwrap(wNum);
const u3 = unwrap(wNum);
const u4 = unwrap(wStr);
const u5 = unwrap(wStr);
const u6 = unwrap(wStr);
const ok_u3: number = u3;
const bad_u3: string = u3;
const ok_u6: string = u6;
const bad_u6: number = u6;

// 3. Base-class / interface heritage chain
interface Root<T> { rootVal: T; }
interface Mid<T> extends Root<T> { midFlag: boolean; }
interface Leaf<T> extends Mid<T> { leafTag: string; }
declare function extractRoot<T>(r: Root<T>): T;
declare const lNum: Leaf<number>;
declare const lStr: Leaf<string>;
const er1 = extractRoot(lNum);
const er2 = extractRoot(lNum);
const er3 = extractRoot(lNum);
const er4 = extractRoot(lStr);
const er5 = extractRoot(lStr);
const er6 = extractRoot(lStr);
const ok_er3: number = er3;
const bad_er3: string = er3;
const ok_er6: string = er6;
const bad_er6: number = er6;

// 4. Non-homomorphic Record<string, Box<T>> mapped target
type Dict<V> = { [K in string]: V };
declare function dictValues<T>(d: Dict<{ v: T }>): T;
declare const dObj: { x: { v: number }; y: { v: number } };
const dv1 = dictValues(dObj);
const dv2 = dictValues(dObj);
const dv3 = dictValues(dObj);
const ok_dv: number = dv3;
const bad_dv: boolean = dv3;

// 5. Index signature target with multiple properties
interface StrMap<T> { [key: string]: T; }
declare function mapElem<T>(m: StrMap<T>): T;
declare const rec: { a: number; b?: string };
const me1 = mapElem(rec);
const me2 = mapElem(rec);
const me3 = mapElem(rec);
const ok_me: number | string | undefined = me3;
const bad_me: boolean = me3;
'
	res := p9i_assert_parity([P9iFileSpec{
		name: 'actions_kinds.ts'
		src:  src
	}], p9i_strict_opts())
	assert res.diagnostics.len == 8, 'expected 8 TS2322 errors, got ${res.diagnostics}'
	for d in res.diagnostics {
		assert d.code == u32(2322), 'expected TS2322, got ${d}'
	}
}

fn test_infer_actions_recursive_and_stress_reentrancy() {
	mut b := []string{}
	b << 'export {};'
	b << 'interface RecNode<T> { val: T; next?: RecNode<T>; meta: { a: string; b: number }; }'
	b << 'declare function getRec<T>(n: RecNode<T>): T;'
	b << 'declare const rnNum: RecNode<number>;'
	b << 'declare const rnStr: RecNode<string>;'
	for i in 0 .. 4 {
		b << 'const rn_${i} = getRec(rnNum);'
		b << 'const rs_${i} = getRec(rnStr);'
	}
	b << 'const ok_rn: number = rn_3;'
	b << 'const bad_rn: string = rn_3;'
	b << 'const ok_rs: string = rs_3;'
	b << 'const bad_rs: number = rs_3;'
	// Stress nested action replays across 120 distinct structural interfaces
	b << 'interface Inner<T> { p0: string; p1: number; p2: boolean; v: T; }'
	b << 'declare function pick<T>(x: Inner<T>): T;'
	for i in 0 .. 120 {
		b << 'interface S${i} { p0: string; p1: number; p2: boolean; extra${i}: number; v: { id: ${i} }; }'
		b << 'declare const s${i}: S${i};'
		// Call 3 times each so act_seen triggers commit + replay
		b << 'const r${i}_a = pick(s${i});'
		b << 'const r${i}_b = pick(s${i});'
		b << 'const r${i}_c = pick(s${i});'
	}
	b << 'const ok_last: { id: 119 } = r119_c;'
	b << 'const bad_last: { id: 0 } = r119_c;'
	res := p9i_assert_parity([P9iFileSpec{
		name: 'actions_stress.ts'
		src:  b.join('\n')
	}], p9i_strict_opts())
	assert res.diagnostics.len == 3, 'expected 3 TS2322 errors (bad_rn, bad_rs, bad_last), got ${res.diagnostics}'
	for d in res.diagnostics {
		assert d.code == u32(2322), 'expected TS2322, got ${d}'
	}
}

fn test_infer_actions_union_to_union_and_target_union() {
	src := '
export {};
interface A { kind: "a"; x: number; }
interface B { kind: "b"; y: string; }
interface Wrap<T> { tag: "w"; val: T; }
declare function u2u<T>(v: A | B | Wrap<T>): T;
declare function u2uContra<T>(f: (v: A | B | Wrap<T>) => void): T;
declare function tu<T>(v: T | null | undefined): T;
declare const s1: A | Wrap<number>;
declare const s2: B | Wrap<string>;
const r1 = u2u(s1);
const r2 = u2u(s1);
const r3 = u2u(s1);
const r4 = u2u(s2);
const r5 = u2u(s2);
const r6 = u2u(s2);
const ok_r3: number = r3;
const bad_r3: string = r3;
const ok_r6: string = r6;
const bad_r6: number = r6;

const c1 = u2uContra((v: A | B | Wrap<boolean>) => {});
const c2 = u2uContra((v: A | B | Wrap<boolean>) => {});
const c3 = u2uContra((v: A | B | Wrap<boolean>) => {});
const ok_c3: boolean = c3;
const bad_c3: number = c3;

const t1 = tu<number | null>(1);
const t2 = tu(null as string | null);
const t3 = tu(null as string | null);
const t4 = tu(null as string | null);
const ok_t4: string = t4;
const bad_t4: number = t4;
void r1; void r2; void r4; void r5; void c1; void c2; void t1; void t2; void t3;
'
	res := p9i_assert_parity([P9iFileSpec{
		name: 'actions_union.ts'
		src:  src
	}], p9i_strict_opts())
	assert res.diagnostics.len == 4, 'expected 4 TS2322 errors (bad_r3, bad_r6, bad_c3, bad_t4), got ${res.diagnostics}'
	for d in res.diagnostics {
		assert d.code == u32(2322), 'expected TS2322, got ${d}'
	}
}
