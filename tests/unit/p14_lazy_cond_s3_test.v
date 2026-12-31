module main

import os
import src.ast
import src.binder
import src.checker
import src.cli
import src.fs
import src.mem
import src.module as tsmod
import src.parser

struct S3OutCap {
mut:
	out string
	err string
}

fn run_s3_cli(args []string, cwd string) (int, string, string) {
	mut cap := &S3OutCap{}
	fsys := fs.new_os_fs()
	io := cli.CliIo{
		out_fn: fn [mut cap] (s string) {
			cap.out += s
		}
		err_fn: fn [mut cap] (s string) {
			cap.err += s
		}
		is_tty: false
	}
	code := cli.run_with_io(args, cwd, fsys, io)
	return code, cap.out, cap.err
}

fn s3_tmp_dir(tag string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel-p14lc3-ut-${tag}-${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

struct S3EnvBundle {
mut:
	atoms &mem.AtomTable     = unsafe { nil }
	sf    &ast.SourceFileData = unsafe { nil }
	bf    &binder.BoundFile   = unsafe { nil }
	env   &checker.ProgramEnv = unsafe { nil }
}

fn new_s3_env(src string) S3EnvBundle {
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 's3.ts'
		path:      's3.ts'
	}, src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	sfs := [sf_ptr]
	bfs := [bf_ptr]
	resolved := map[u64]mem.FileId{}
	env := checker.build_program_env(sfs, bfs, opts, resolved)
	return S3EnvBundle{
		atoms: atoms
		sf:    sf_ptr
		bf:    bf_ptr
		env:   env
	}
}

fn (mut b S3EnvBundle) free() {
	b.env.free()
	b.bf.free()
	unsafe {
		free(b.bf)
	}
	b.sf.free()
	unsafe {
		free(b.sf)
	}
	b.atoms.free()
}

fn new_s3_tp(mut st checker.TypeStore, sym_id u32) mem.TypeId {
	return st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_type_parameter
		kind:   .type_parameter
		symbol: checker.GlobalSymbolId(sym_id)
	})
}

fn new_s3_checker(env &checker.ProgramEnv, st &checker.TypeStore, worker_id int) &checker.Checker {
	return checker.new_checker(env, st, [5]checker.RelationCache{}, unsafe { nil }, .fast,
		true, worker_id, unsafe { nil })
}

fn test_p14_s3_deferred_branches_stay_lazy_end_to_end() {
	src := '
export type UnusedHeavy<T> = { a: T; b: T[]; c: { d: T; e: string; f: number } };
export type Simple<T> = { ok: T };
export type Deep<T, U> = T extends string ? UnusedHeavy<U> : Simple<T>;
export type Wrapped<T> = Deep<T, number>;
export type Dist<T, U> = T extends { tag: "a" } ? UnusedHeavy<U> : Simple<T>;
export type DistPartial<X> = Dist<X | number, boolean>;
export type PickBranch<T, U> = T extends string ? U : number;
export type PickBool<T> = PickBranch<T, boolean>;
export type RootOverlap<T, U> = T extends { a: any } ? U : never;
export type MidOverlap<T, Y> = RootOverlap<T, Y>;
export type FinalOverlap<T> = MidOverlap<T, string>;
export type InlineWrap<T, U> = { inner: T extends string ? UnusedHeavy<U> : Simple<T> };
export function touch<T>(
	a: Wrapped<T>,
	b: DistPartial<T>,
	c: PickBool<T>,
	d: FinalOverlap<T>,
	e: InlineWrap<T, number>,
): void {
	const _ea = e.inner;
	const _ab: unknown = a && b && c && d && _ea;
	void _ab;
}
'
	mut b := new_s3_env(src)
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s3_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	diags := c.check_source_file(0)
	assert diags.len == 0, 'expected clean check, got ${diags.len} diagnostics'

	total := u32(st.types.len)
	mut root_count := 0
	mut rooted_lazy_count := 0
	mut both_zero_lazy := []mem.TypeId{}
	for tid_raw in u32(1) .. total {
		tid := mem.TypeId(tid_raw)
		d := st.get(tid)
		if d.kind != .conditional {
			continue
		}
		// Invariant: a conditional must NEVER be self-rooted.
		assert d.scalar0 != tid_raw, 'self-rooted conditional ${tid_raw}'
		t_raw := st.cond_branch_raw(d, true)
		f_raw := st.cond_branch_raw(d, false)
		if d.scalar0 == 0 && d.scalar1 == 0 {
			// AST root conditionals must stay eager (non-nil branches).
			assert t_raw != mem.nil_type_id, 'AST root ${tid_raw} true branch unexpectedly nil'
			assert f_raw != mem.nil_type_id, 'AST root ${tid_raw} false branch unexpectedly nil'
			root_count++
		} else {
			assert d.scalar0 != 0 && d.scalar1 != 0, 'partial root metadata on ${tid_raw}'
			rooted_lazy_count++
			if t_raw == mem.nil_type_id && f_raw == mem.nil_type_id {
				both_zero_lazy << tid
			}
		}
	}
	assert root_count > 0, 'expected eager AST root conditionals'
	// If end-to-end check deferred alias expansion completely, also instantiate a parsed
	// AST root conditional directly with a fresh type parameter mapper to confirm (0, 0).
	if rooted_lazy_count == 0 {
		tp_t := new_s3_tp(mut st, 9501)
		tp_u := new_s3_tp(mut st, 9502)
		tp_v := new_s3_tp(mut st, 9503)
		mut first_root := mem.nil_type_id
		for tid_raw in u32(1) .. total {
			d := st.get(mem.TypeId(tid_raw))
			if d.kind == .conditional && d.scalar0 == 0 && d.scalar1 == 0 {
				first_root = mem.TypeId(tid_raw)
				break
			}
		}
		assert first_root != mem.nil_type_id
		rd := st.get(first_root)
		assert st.cond_branch_raw(rd, true) != mem.nil_type_id
		assert st.cond_branch_raw(rd, false) != mem.nil_type_id
		m := st.create_type_mapper([rd.type0, tp_u], [tp_t, tp_v])
		inst := c.instantiate_type(first_root, m)
		id := st.get(inst)
		assert id.kind == .conditional && id.scalar0 == u32(first_root) && id.scalar1 != 0
		assert id.scalar0 != u32(inst)
		assert st.cond_branch_raw(id, true) == mem.nil_type_id
		assert st.cond_branch_raw(id, false) == mem.nil_type_id
		rooted_lazy_count++
		both_zero_lazy << inst
	}
	assert rooted_lazy_count > 0, 'expected rooted lazy conditionals'
	assert both_zero_lazy.len > 0, 'expected at least one conditional with both branches still 0'

	// Materialize ONLY the false branch of the first fully-lazy conditional and verify
	// the unused true branch remains 0.
	lazy_tid := both_zero_lazy[0]
	ft := c.cond_false_type(lazy_tid)
	assert ft != mem.nil_type_id
	ld := st.get(lazy_tid)
	assert st.cond_branch_raw(ld, false) == ft
	assert st.cond_branch_raw(ld, true) == mem.nil_type_id
}

fn test_p14_s3_soundness_edge_cases_cli_st_vs_fast() {
	tmp := s3_tmp_dir('cli_parity')
	defer {
		os.rmdir_all(tmp) or {}
	}
	ts_file := fs.combine_paths(tmp, 'cases.ts')
	os.write_file(ts_file, '
type UnusedHeavy<T> = { a: T; b: T[]; c: { d: T; e: string } };
type Simple<T> = { ok: T };
type Deep<T, U> = T extends string ? UnusedHeavy<U> : Simple<T>;
type Wrapped<T> = Deep<T, number>;

// AST-root identity trap: check and extends unchanged, only true branch changes.
type PickBranch<T, U> = T extends string ? U : number;
type PickBool<T> = PickBranch<T, boolean>;
const pb_ok: PickBool<"hello"> = true;
const pb_bad: PickBool<"hello"> = "nope"; // TS2322
const pb_false_ok: PickBool<42> = 123;
const pb_false_bad: PickBool<42> = false; // TS2322

// Mapper-chaining overlap: 2-hop lazy conditional (U -> Y -> string).
type RootOv<T, U> = T extends { a: any } ? U : never;
type MidOv<T, Y> = RootOv<T, Y>;
type FinalOv<T> = MidOv<T, string>;
const ov_ok: FinalOv<{ a: 1 }> = "ok";
const ov_bad: FinalOv<{ a: 1 }> = 99; // TS2322

// Deep overlapping chain (T -> U -> V -> W -> string).
type Chain1<T, A> = T extends { k: true } ? A : boolean;
type Chain2<T, B> = Chain1<T, B>;
type Chain3<T, C> = Chain2<T, C>;
type Chain4<T, D> = Chain3<T, D>;
type Chain5<T> = Chain4<T, string>;
const ch_ok: Chain5<{ k: true }> = "yes";
const ch_bad: Chain5<{ k: true }> = 123; // TS2322

// Distributive union with mixed deferred type param and concrete member.
type Dist<T, U> = T extends { tag: "a" } ? UnusedHeavy<U> : Simple<T>;
type DistInst<X> = Dist<X | "z", boolean>;
export function checkDist<X>(x: DistInst<X>): DistInst<X> {
	const okSimple: Simple<"z"> = { ok: "z" };
	const _w: Wrapped<X> = undefined as any;
	void okSimple;
	void _w;
	return x;
}
const dd_ok: Dist<"z", boolean> = { ok: "z" };
const dd_bad: Dist<"z", boolean> = { ok: 1 }; // TS2322

// `any` check type with infer inside get_conditional_type_with_root.
type Box<T> = { v: T };
type Unbox<T> = T extends Box<infer R> ? R : never;
const ub_any: Unbox<any> = 42;
const ub_ok: Unbox<Box<string>> = "s";
const ub_bad: Unbox<Box<string>> = 42; // TS2322

// Single-call-signature structural infer conditional.
type RetOf<T> = T extends (x: string) => infer R ? R : never;
const ro_ok: RetOf<(x: string) => number> = 7;
const ro_bad: RetOf<(x: string) => number> = "bad"; // TS2322

void pb_ok; void pb_bad; void pb_false_ok; void pb_false_bad;
void ov_ok; void ov_bad; void ch_ok; void ch_bad;
void dd_ok; void dd_bad; void ub_any; void ub_ok; void ub_bad;
void ro_ok; void ro_bad;
') or {
		panic(err)
	}

	st_code, st_out, st_err := run_s3_cli(['kestrel', '--noEmit', '--strict', '--singleThreaded',
		ts_file], tmp)
	fast_code, fast_out, fast_err := run_s3_cli(['kestrel', '--noEmit', '--strict', '--fast',
		ts_file], tmp)

	assert st_code != 0, 'expected TS2322 errors in ST'
	assert st_code == fast_code, 'exit code mismatch ST=${st_code} vs fast=${fast_code}'
	assert st_err == fast_err, 'stderr mismatch ST=${st_err} vs fast=${fast_err}'
	assert st_out == fast_out, 'diagnostic mismatch\nST:\n${st_out}\nFAST:\n${fast_out}'
	assert st_out.contains('cases.ts(11,7): error TS2322:'), 'missing pb_bad: ${st_out}'
	assert st_out.contains('cases.ts(13,7): error TS2322:'), 'missing pb_false_bad: ${st_out}'
	assert st_out.contains('cases.ts(20,7): error TS2322:'), 'missing ov_bad: ${st_out}'
	assert st_out.contains('cases.ts(29,7): error TS2322:'), 'missing ch_bad: ${st_out}'
	assert st_out.contains('cases.ts(42,38): error TS2322:'), 'missing dd_bad: ${st_out}'
	assert st_out.contains('cases.ts(49,7): error TS2322:'), 'missing ub_bad: ${st_out}'
	assert st_out.contains('cases.ts(54,7): error TS2322:'), 'missing ro_bad: ${st_out}'
}

fn test_p14_s3_deep_lazy_chain_and_unused_branch() {
	mut b := new_s3_env('export const __chain = 1;\n')
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s3_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	tp_check := new_s3_tp(mut st, 9301)
	mut tps := []mem.TypeId{cap: 12}
	for i in 0 .. 12 {
		tps << new_s3_tp(mut st, u32(9310 + i))
	}
	// Root: tp_check extends string ? tps[0] : number
	root := st.alloc_conditional_type(tp_check, st.string_type, tps[0], st.number_type, 0, 0)
	mut cur := root
	for i in 0 .. 11 {
		m := st.create_simple_type_mapper(tps[i], tps[i + 1])
		cur = st.alloc_conditional_type(tp_check, st.string_type, mem.nil_type_id,
			mem.nil_type_id, u32(cur), u32(m))
	}
	m_final := st.create_simple_type_mapper(tps[11], st.boolean_type)
	cur = st.alloc_conditional_type(tp_check, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(cur), u32(m_final))

	// Both branches start 0.
	assert st.cond_branch_raw(st.get(cur), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(cur), false) == mem.nil_type_id

	// Evaluating only the true branch walks the entire 12-hop chain and leaves false == 0.
	assert c.cond_true_type(cur) == st.boolean_type
	assert st.cond_branch_raw(st.get(cur), true) == st.boolean_type
	assert st.cond_branch_raw(st.get(cur), false) == mem.nil_type_id

	// Now evaluating false resolves to number.
	assert c.cond_false_type(cur) == st.number_type
	assert st.cond_branch_raw(st.get(cur), false) == st.number_type
}

fn test_p14_s3_pure_multihop_and_mapper_excl_predicates() {
	mut b := new_s3_env('export const __pred = 1;\n')
	mut st := checker.new_type_store(false, b.atoms)
	mut c := new_s3_checker(b.env, st, 0)
	defer {
		c.free()
		st.free()
		b.free()
	}

	tp_check := new_s3_tp(mut st, 9351)
	tp_u := new_s3_tp(mut st, 9352)
	tp_y := new_s3_tp(mut st, 9353)
	// Compound true branch: tp_u | string; false branch: number
	u_str := c.get_union_type_2(tp_u, st.string_type)
	root := st.alloc_conditional_type(tp_check, st.string_type, u_str, st.number_type, 0, 0)
	// Hop 1: tp_u -> tp_y; Hop 2: tp_y -> boolean (concrete!)
	m1 := st.create_simple_type_mapper(tp_u, tp_y)
	hop1 := st.alloc_conditional_type(tp_check, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(root), u32(m1))
	m2 := st.create_simple_type_mapper(tp_y, st.boolean_type)
	hop2 := st.alloc_conditional_type(tp_check, st.string_type, mem.nil_type_id,
		mem.nil_type_id, u32(hop1), u32(m2))
	// Pure predicates must NOT force lazy branches on either hop.
	_ = c.type_has_actual_type_parameter(hop1)
	_ = c.type_has_actual_type_parameter(hop2)
	_ = c.type_contains_type_parameter(hop2)
	assert st.cond_branch_raw(st.get(hop1), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(hop1), false) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(hop2), true) == mem.nil_type_id
	assert st.cond_branch_raw(st.get(hop2), false) == mem.nil_type_id
	// Verify true branch still evaluates to boolean | string and false to number.
	assert c.cond_true_type(hop2) == c.get_union_type_2(st.boolean_type, st.string_type)
	assert c.cond_false_type(hop2) == st.number_type
}

struct S3RaceWorker {
	env       &checker.ProgramEnv
	st        &checker.TypeStore
	cids      []mem.TypeId
	exp_t     []mem.TypeId
	exp_f     []mem.TypeId
	tp_check  mem.TypeId
	worker_id int
}

fn run_s3_race_worker(w &S3RaceWorker) {
	mut c := new_s3_checker(w.env, w.st, w.worker_id)
	defer {
		c.free()
	}
	for i, cid in w.cids {
		// Interleave union ordering, distributive instantiation, and lazy branch reads.
		if i > 0 {
			_ = c.get_union_type([cid, w.cids[i - 1]])
		}
		if (i & 1) == 0 {
			assert c.cond_true_type(cid) == w.exp_t[i]
			assert c.cond_false_type(cid) == w.exp_f[i]
		} else {
			assert c.cond_false_type(cid) == w.exp_f[i]
			assert c.cond_true_type(cid) == w.exp_t[i]
		}
		assert w.st.cond_branch_raw(w.st.get(cid), true) == w.exp_t[i]
		assert w.st.cond_branch_raw(w.st.get(cid), false) == w.exp_f[i]
	}
}

fn test_p14_s3_concurrent_8_thread_lazy_cond_tsan() {
	mut b := new_s3_env('export const __race = 1;\n')
	mut st := checker.new_type_store(true, b.atoms)
	mut setup := new_s3_checker(b.env, st, 0)
	defer {
		setup.free()
		st.free()
		b.free()
	}

	tp_check := new_s3_tp(mut st, 9401)
	tp_u := new_s3_tp(mut st, 9402)
	tp_y := new_s3_tp(mut st, 9403)
	root := st.alloc_conditional_type(tp_check, st.string_type, tp_u, st.number_type, 0, 0)

	cands := [st.boolean_type, st.void_type, st.null_type, st.never_type, st.unknown_type,
		st.big_int_type, st.undefined_type, st.string_type]
	mut cids := []mem.TypeId{cap: 64}
	mut exp_t := []mem.TypeId{cap: 64}
	mut exp_f := []mem.TypeId{cap: 64}
	for i in 0 .. 64 {
		// Create chained lazy conditionals via real instantiate_type (live 0, 0 path!).
		m_mid := st.create_type_mapper([tp_u], [tp_y])
		mid := setup.instantiate_type(root, m_mid)
		assert st.get(mid).scalar0 != u32(mid)
		// Second overlapping hop (tp_y -> concrete candidate) must resolve to cands[i].
		tgt := cands[i % cands.len]
		m_leaf := st.create_type_mapper([tp_y], [tgt])
		leaf := setup.instantiate_type(mid, m_leaf)
		ld := st.get(leaf)
		assert ld.kind == .conditional
		assert ld.scalar0 != u32(leaf)
		assert st.cond_branch_raw(ld, true) == mem.nil_type_id
		assert st.cond_branch_raw(ld, false) == mem.nil_type_id
		cids << leaf
		exp_t << tgt
		exp_f << st.number_type
	}

	n_workers := 8
	mut threads := []thread{cap: n_workers}
	for wi in 0 .. n_workers {
		w := &S3RaceWorker{
			env:       b.env
			st:        st
			cids:      cids
			exp_t:     exp_t
			exp_f:     exp_f
			tp_check:  tp_check
			worker_id: wi
		}
		threads << spawn run_s3_race_worker(w)
	}
	threads.wait()

	for i, cid in cids {
		assert st.cond_branch_raw(st.get(cid), true) == exp_t[i]
		assert st.cond_branch_raw(st.get(cid), false) == exp_f[i]
	}
}

fn test_p14_s3_cva_anon_object_cond_branch_st_vs_fast() {
	tmp := s3_tmp_dir('cva_anon_obj')
	defer {
		os.rmdir_all(tmp) or {}
	}
	ts_file := fs.combine_paths(tmp, 'cva.ts')
	os.write_file(ts_file, '
type ConfigSchema = Record<string, Record<string, string>>;
type ConfigVariants<T extends ConfigSchema> = {
	[Variant in keyof T]?: keyof T[Variant] | null | undefined;
};
type Config<T> = T extends ConfigSchema
	? {
			variants?: T;
			defaultVariants?: ConfigVariants<T>;
			compoundVariants?: Array<ConfigVariants<T> & { class?: string }>;
		}
	: never;
declare function cva<T>(
	base?: string,
	config?: Config<T>,
): (props?: T extends ConfigSchema ? ConfigVariants<T> : never) => string;

// Valid cva calls must infer T from the anonymous-object conditional branch
// instead of collapsing Config<unknown> to never (config?: undefined).
export const chip = cva("base", {
	variants: {
		size: { sm: "text-xs", lg: "text-lg" },
		tone: { info: "bg-blue", warn: "bg-amber" },
	},
	defaultVariants: { size: "sm" },
});
export const btn = cva("btn", {
	variants: {
		variant: { solid: "s", ghost: "g" },
	},
	compoundVariants: [{ variant: "solid", class: "font-bold" }],
});
export const chipUse = chip({ size: "lg", tone: "info" });
export const btnUse = btn({ variant: "ghost" });

// Intentional error must still be diagnosed identically across ST and --fast.
export const badChip = cva("base", {
	variants: { size: { sm: "text-xs" } },
	defaultVariants: { size: "nope" },
});
') or {
		panic(err)
	}

	st_code, st_out, st_err := run_s3_cli(['kestrel', '--noEmit', '--strict', '--singleThreaded',
		ts_file], tmp)
	fast_code, fast_out, fast_err := run_s3_cli(['kestrel', '--noEmit', '--strict', '--fast',
		ts_file], tmp)
	def_code, def_out, def_err := run_s3_cli(['kestrel', '--noEmit', '--strict', ts_file], tmp)

	assert st_code != 0, 'expected badChip diagnostic in ST'
	assert !st_out.contains("to type 'undefined'"), 'unexpected Config<unknown> -> never in ST:\n${st_out}'
	assert !st_out.contains('cva.ts(20,'), 'unexpected error on chip:\n${st_out}'
	assert !st_out.contains('cva.ts(27,'), 'unexpected error on btn:\n${st_out}'
	assert !st_out.contains('cva.ts(33,'), 'unexpected error on chipUse:\n${st_out}'
	assert !st_out.contains('cva.ts(34,'), 'unexpected error on btnUse:\n${st_out}'
	assert st_code == fast_code, 'exit code mismatch ST=${st_code} vs fast=${fast_code}'
	assert st_err == fast_err, 'stderr mismatch ST=${st_err} vs fast=${fast_err}'
	assert st_out == fast_out, 'ST vs fast mismatch\nST:\n${st_out}\nFAST:\n${fast_out}'
	assert st_code == def_code, 'exit code mismatch ST=${st_code} vs default=${def_code}'
	assert st_err == def_err, 'stderr mismatch ST=${st_err} vs default=${def_err}'
	assert st_out == def_out, 'ST vs default mismatch\nST:\n${st_out}\nDEF:\n${def_out}'
}
