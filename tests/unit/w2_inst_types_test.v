module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync

struct W2File {
	name string
	src  string
}

fn w2_check_files(files []W2File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn w2_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
}

fn test_w2_constants_and_num_atoms() {
	assert checker.worker_long_cmp_slots == 16384
	assert checker.worker_alias_inst_l1_slots == 4096
	assert checker.worker_resolved_idx_l1_slots == 4096
	assert checker.worker_dist_memo_slots == 4096

	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	for i in 0 .. 128 {
		assert st.num_atoms[i] == atoms.intern(i.str())
	}
	st.free()
	unsafe {
		free(st)
	}
}

fn w2_alias_l1_worker(mut st checker.TypeStore, wid int, sym checker.GlobalSymbolId, args1 []mem.TypeId, args2 []mem.TypeId, r1 mem.TypeId, r2 mem.TypeId, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	// Force same hash key collision to prove collision verification uses ad.sym_id + args.
	coll_key := u64(0x1234_5678_9abc_def0)
	_ = st.store_alias_inst_worker(wid, coll_key, sym, args1, r1)
	_ = st.store_alias_inst_worker(wid, coll_key, sym, args2, r2)
	for _ in 0 .. 64 {
		g1 := st.lookup_alias_inst_worker(wid, coll_key, sym, args1) or {
			panic('missing alias args1')
		}
		assert g1 == r1
		g2 := st.lookup_alias_inst_worker(wid, coll_key, sym, args2) or {
			panic('missing alias args2')
		}
		assert g2 == r2
		// Wrong symbol with same key must miss.
		if _ := st.lookup_alias_inst_worker(wid, coll_key, checker.GlobalSymbolId(u32(sym) + 1),
			args1) {
			panic('false alias hit on mismatched sym_id')
		}
	}
}

fn test_w2_alias_inst_l1_collision_and_race() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	sym := checker.GlobalSymbolId(42)
	a1 := [st.string_type, st.number_type]
	a2 := [st.boolean_type, st.number_type]
	mut wg := sync.new_waitgroup()
	wg.add(4)
	for w in 0 .. 4 {
		spawn w2_alias_l1_worker(mut st, w, sym, a1, a2, st.string_type, st.boolean_type,
			mut wg)
	}
	wg.wait()
	st.free()
	unsafe {
		free(st)
	}
}

fn test_w2_tag_memo_unique_sym_dist_memo_and_tuple_infer() {
	src := '
export {};
declare const sA: unique symbol;
declare const sB: unique symbol;
declare const sC: unique symbol;
declare const sD: unique symbol;
declare const sE: unique symbol;
declare const sF: unique symbol;
declare const sG: unique symbol;
declare const sH: unique symbol;

interface Tagged<K extends symbol, V> {
	readonly tag: K;
	readonly val: V;
}
type AllTagged =
	| Tagged<typeof sA, 1>
	| Tagged<typeof sB, 2>
	| Tagged<typeof sC, 3>
	| Tagged<typeof sD, 4>
	| Tagged<typeof sE, 5>
	| Tagged<typeof sF, 6>
	| Tagged<typeof sG, 7>
	| Tagged<typeof sH, 8>;

type PickTag<U, K extends symbol> = U extends Tagged<K, infer V> ? V : never;
const okA: PickTag<AllTagged, typeof sA> = 1;
const okH: PickTag<AllTagged, typeof sH> = 8;
const badA: PickTag<AllTagged, typeof sA> = 2;

// Pure distributive member memo (non-never result)
type ValOf<U> = U extends Tagged<symbol, infer V> ? V : never;
const okAll: ValOf<AllTagged> = 5;
const badAll: ValOf<AllTagged> = 9;

// Enum literal and void must stay sound (2762df1 guards)
enum E { A = "a", B = "b" }
type EWrap = Tagged<typeof sA, E.A> | Tagged<typeof sB, E.B>;
type PickVoid<T> = T extends Tagged<typeof sA, infer V> ? V : "no";
const pv: PickVoid<Tagged<typeof sA, void>> = undefined;

// Tuple-wrapped [X] extends [I<infer ...>] mismatch vs structural match
interface BoxA<T> { readonly kindA: 1; value: T; }
interface BoxB<T> { readonly kindB: 2; value: T; }
interface SameA<T> { value: T; }
interface SameB<T> { value: T; }
type UnboxB<X> = [X] extends [BoxB<infer U>] ? U : "miss";
type UnboxSameB<X> = [X] extends [SameB<infer U>] ? U : "miss";
const mis: UnboxB<BoxA<string>> = "miss";
const hitSame: UnboxSameB<SameA<number>> = 123;
const badSame: UnboxSameB<SameA<number>> = "nope";
'
	res_st := w2_check_files([W2File{
		name: '/w2_tag.ts'
		src:  src
	}], w2_strict_opts(), .single_threaded, 1)
	res_fast := w2_check_files([W2File{
		name: '/w2_tag.ts'
		src:  src
	}], w2_strict_opts(), .fast, 4)
	assert res_st.diagnostics.len == res_fast.diagnostics.len
	if res_st.diagnostics.len != 3 {
		eprintln('w2_tag diags: ${res_st.diagnostics.map('${it.code}:${it.message}')}')
	}
	assert res_st.diagnostics.len == 3
	for d in res_st.diagnostics {
		assert d.code == 2322
	}
}

fn test_w2_tail_recursive_alias_and_indexed_access_l1() {
	src := '
export {};
type DeepTail<T, N extends any[]> = N["length"] extends 5
	? T
	: DeepTail<{ v: T }, [...N, 1]>;
type D1 = DeepTail<string, []>;
type D2 = DeepTail<string, []>;
const okD: D1 = { v: { v: { v: { v: { v: "hi" } } } } };
const badD: D2 = { v: 1 };

// Indexed access stack buffers: >16 union members, tuple number, intersection number, numeric prop 0..127
type BigKeys =
	| "k0" | "k1" | "k2" | "k3" | "k4" | "k5" | "k6" | "k7"
	| "k8" | "k9" | "k10" | "k11" | "k12" | "k13" | "k14" | "k15" | "k16" | "k17";
type BigObj = { [K in BigKeys]: K };
const okBig: BigObj[BigKeys] = "k17";
const badBig: BigObj[BigKeys] = "nope";

type Tup = [string, number, boolean];
const okTup: Tup[number] = true;
const badTup: Tup[number] = {};

type NObj = { 0: "zero"; 127: "max" };
const okN0: NObj[0] = "zero";
const okN127: NObj[127] = "max";
const badN127: NObj[127] = "wrong";

type IxNum = ([string, number] & { tag: true })[0];
const okIx: IxNum = "hello";
const badIx: IxNum = 42;
'
	res_st := w2_check_files([W2File{
		name: '/w2_idx.ts'
		src:  src
	}], w2_strict_opts(), .single_threaded, 1)
	res_fast := w2_check_files([W2File{
		name: '/w2_idx.ts'
		src:  src
	}], w2_strict_opts(), .fast, 4)
	assert res_st.diagnostics.len == res_fast.diagnostics.len
	if res_st.diagnostics.len != 5 {
		eprintln('w2_idx diags: ${res_st.diagnostics.map('${it.code}:${it.message}')}')
	}
	assert res_st.diagnostics.len == 5
	for d in res_st.diagnostics {
		assert d.code == 2322
	}
}

fn test_w2_oracle_fixes_four_cases() {
	// #26b widenedTypes.ts: typeof undefined without TS2304
	res_w := w2_check_files([W2File{
		name: '/widened.ts'
		src:  'export {}; var x: typeof undefined = 3; var ob: { x: typeof undefined } = { x: "" };'
	}], tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
	}, .single_threaded, 1)
	assert !res_w.diagnostics.any(it.code == 2304)

	// #12b iteratorExtraParameters.ts: method display syntax
	res_m := w2_check_files([W2File{
		name: '/iter_m.ts'
		src:  '
export {};
declare const h: { foo(x: number): string };
const bad: number = h;
'
	}], w2_strict_opts(), .single_threaded, 1)
	assert res_m.diagnostics.any(it.message.contains('{ foo(x: number): string; }'))

	// #5 discriminateWithDivergentAccessors1.ts: get/set accessors in type literals
	res_a := w2_check_files([W2File{
		name: '/acc.ts'
		src:  '
export {};
type Res = { get done(): true; get value(): number; set tag(v: string); } | { get done(): false; get value(): string; };
function f(r: Res) {
	if (r.done) {
		const n: number = r.value;
		const bad: string = r.value;
		r.tag = "ok";
	}
}
'
	}], w2_strict_opts(), .single_threaded, 1)
	assert !res_a.diagnostics.any(it.code == 2339)
	assert res_a.diagnostics.any(it.code == 2322)

	// #11 iterableTReturnTNext.ts: BuiltinIteratorReturn under strictBuiltinIteratorReturn true vs false
	iter_src := '
export {};
type BuiltinIteratorReturn = intrinsic;
const okUndef: BuiltinIteratorReturn = undefined;
const badNum: number = okUndef;
'
	res_sb_true := w2_check_files([W2File{
		name: '/bir_t.ts'
		src:  iter_src
	}], tsmod.CompilerOptions{
		strict:                         .ts_true
		strict_null_checks:             .ts_true
		strict_builtin_iterator_return: .ts_true
	}, .single_threaded, 1)
	assert res_sb_true.diagnostics.any(it.code == 2322)

	res_sb_false := w2_check_files([W2File{
		name: '/bir_f.ts'
		src:  iter_src
	}], tsmod.CompilerOptions{
		strict:                         .ts_true
		strict_null_checks:             .ts_true
		strict_builtin_iterator_return: .ts_false
	}, .single_threaded, 1)
	assert res_sb_false.diagnostics.len == 0
}
