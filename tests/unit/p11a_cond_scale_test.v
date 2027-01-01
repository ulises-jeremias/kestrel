module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync
import time

struct P11aFile {
	name string
	src  string
}

fn p11a_check_files(files []P11aFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

struct CondWorkWaiterCtx {
	fact       u64
	worker_id  int
	is_private bool
mut:
	cw       &checker.CondWorkTable = unsafe { nil }
	got_owns u64
	done     u64
}

fn p11a_cond_work_waiter(ctx &CondWorkWaiterCtx, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut c := unsafe { ctx }
	owns := c.cw.begin(c.fact, c.worker_id, unsafe { &mem.CancelToken(nil) })
	if owns {
		mem.atomic_store_rel_u64(&c.got_owns, 1)
		c.cw.end(c.fact, c.is_private)
	}
	mem.atomic_store_rel_u64(&c.done, 1)
}

fn test_p11a_cond_work_private_and_fw_key_polarity() {
	mut cw := checker.new_cond_work_table()
	defer {
		cw.free()
		unsafe {
			free(cw)
		}
	}

	// Non-stored / non-published fact ended with is_private=true must never re-enter begin().
	fact_skip := u64(0x1234_5678)
	assert cw.begin(fact_skip, 0, unsafe { &mem.CancelToken(nil) })
	cw.end(fact_skip, true)
	assert !cw.begin(fact_skip, 0, unsafe { &mem.CancelToken(nil) })
	assert !cw.begin(fact_skip, 1, unsafe { &mem.CancelToken(nil) })

	// fw_key with 40-bit prefix 0x53 must be accepted by CondWorkTable.begin().
	fw_pub := (u64(0x53) << 32) | u64(42)
	assert cw.begin(fw_pub, 0, unsafe { &mem.CancelToken(nil) })
	waiter_pub := &CondWorkWaiterCtx{
		cw:         cw
		fact:       fw_pub
		worker_id:  1
		is_private: false
	}
	mut wg := sync.new_waitgroup()
	wg.add(1)
	spawn p11a_cond_work_waiter(waiter_pub, mut wg)
	time.sleep(2 * time.millisecond)
	// Publish -> is_private=false wakes waiter and allows re-acquisition.
	cw.end(fw_pub, false)
	wg.wait()
	assert mem.atomic_load_acq_u64(&waiter_pub.done) == 1
	assert mem.atomic_load_acq_u64(&waiter_pub.got_owns) == 1

	// Non-publish -> is_private=true wakes waiter WITHOUT letting it re-acquire into an empty cache.
	fw_unpub := (u64(0x53) << 32) | u64(99)
	assert cw.begin(fw_unpub, 0, unsafe { &mem.CancelToken(nil) })
	waiter_unpub := &CondWorkWaiterCtx{
		cw:         cw
		fact:       fw_unpub
		worker_id:  2
		is_private: true
	}
	mut wg2 := sync.new_waitgroup()
	wg2.add(1)
	spawn p11a_cond_work_waiter(waiter_unpub, mut wg2)
	time.sleep(2 * time.millisecond)
	cw.end(fw_unpub, true)
	wg2.wait()
	assert mem.atomic_load_acq_u64(&waiter_unpub.done) == 1
	assert mem.atomic_load_acq_u64(&waiter_unpub.got_owns) == 0
}

fn p11a_mapper_race_worker(mut st checker.TypeStore, srcs []mem.TypeId, tgts []mem.TypeId, expected []u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for _ in 0 .. 32 {
		for i in 0 .. srcs.len {
			m := st.create_simple_type_mapper(srcs[i], tgts[i])
			assert u32(m) == expected[i]
		}
	}
}

fn test_p11a_simple_mapper_l1_and_concurrency() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)
		assert st.create_simple_type_mapper(mem.nil_type_id, st.string_type) == checker.nil_mapper_id
		assert st.create_simple_type_mapper(st.string_type, st.string_type) == checker.nil_mapper_id

		mut srcs := []mem.TypeId{cap: 64}
		mut tgts := []mem.TypeId{cap: 64}
		mut expected := []u32{cap: 64}
		for i in 0 .. 64 {
			tp := st.alloc_raw_type(checker.TypeData{
				flags:  checker.tf_type_parameter
				kind:   .type_parameter
				symbol: checker.GlobalSymbolId(1000 + i)
			})
			tgt := if (i & 1) == 0 { st.string_type } else { st.number_type }
			m1 := st.create_simple_type_mapper(tp, tgt)
			m2 := st.create_simple_type_mapper(tp, tgt)
			assert m1 != checker.nil_mapper_id
			assert m1 == m2
			srcs << tp
			tgts << tgt
			expected << u32(m1)
		}
		// Distinct targets for same src must never collide in L1.
		for i in 0 .. 16 {
			alt := if (i & 1) == 0 { st.boolean_type } else { st.null_type }
			ma := st.create_simple_type_mapper(srcs[i], alt)
			assert u32(ma) != expected[i]
			assert st.create_simple_type_mapper(srcs[i], alt) == ma
			assert u32(st.create_simple_type_mapper(srcs[i], tgts[i])) == expected[i]
		}
		if is_shared {
			mut wg := sync.new_waitgroup()
			wg.add(4)
			for _ in 0 .. 4 {
				spawn p11a_mapper_race_worker(mut st, srcs, tgts, expected, mut wg)
			}
			wg.wait()
		}
		unsafe {
			srcs.free()
			tgts.free()
			expected.free()
		}
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn p11a_cond_dedup_worker(mut st checker.TypeStore, ck mem.TypeId, ext mem.TypeId, tt mem.TypeId, ft mem.TypeId, out &u32, idx int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut first := mem.TypeId(0)
	for _ in 0 .. 16 {
		tid := st.get_or_alloc_conditional_type(ck, ext, tt, ft, 11, 0)
		if first == 0 {
			first = tid
		} else {
			assert tid == first
		}
	}
	unsafe {
		out[idx] = u32(first)
	}
}

fn test_p11a_cond_dedup_and_isolation() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)
		c1 := st.get_or_alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
			st.null_type, 11, 0)
		c2 := st.get_or_alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
			st.null_type, 11, 0)
		assert c1 == c2

		// Distinct root, mapper, or branch types (unrooted: store_mapper=0) must never collide.
		assert st.get_or_alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
			st.null_type, 12, 0) != c1
		assert st.get_or_alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
			st.null_type, 11, 23) != c1
		assert st.get_or_alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
			st.undefined_type, 11, 0) != c1
		assert st.get_or_alloc_conditional_type(st.boolean_type, st.number_type, st.boolean_type,
			st.null_type, 11, 0) != c1

		// Manually constructed conditional with alias_sym != 0 or extra flag bits must not merge.
		alt_ex := st.type_extras.alloc_one(checker.TypeExtra{
			type2:     st.boolean_type
			type3:     st.null_type
			alias_sym: 999
		})
		c_alias := st.alloc_raw_type(checker.TypeData{
			flags:    checker.tf_conditional
			kind:     .conditional
			extra_u8: checker.type_extra_flag
			symbol:   alt_ex
			type0:    st.string_type
			type1:    st.number_type
			scalar0:  77
			scalar1:  88
		})
		c_plain := st.get_or_alloc_conditional_type(st.string_type, st.number_type,
			st.boolean_type, st.null_type, 77, 88)
		assert c_plain != c_alias

		alt_ex2 := st.type_extras.alloc_one(checker.TypeExtra{
			type2: st.boolean_type
			type3: st.null_type
		})
		c_dist := st.alloc_raw_type(checker.TypeData{
			flags:        checker.tf_conditional
			object_flags: checker.ObjectFlags(1)
			kind:         .conditional
			extra_u8:     checker.type_extra_flag
			symbol:       alt_ex2
			type0:        st.string_type
			type1:        st.number_type
			scalar0:      55
			scalar1:      66
		})
		assert st.get_or_alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
			st.null_type, 55, 66) != c_dist

		if is_shared {
			mut outs := [4]u32{}
			mut wg := sync.new_waitgroup()
			wg.add(4)
			for wi in 0 .. 4 {
				spawn p11a_cond_dedup_worker(mut st, st.string_type, st.number_type,
					st.boolean_type, st.null_type, &outs[0], wi, mut wg)
			}
			wg.wait()
			for wi in 0 .. 4 {
				assert outs[wi] == u32(c1)
			}
		}

		st.reclaim_retired()
		st.free()
		unsafe {
			free(st)
		}
		atoms.free()
	}
}

fn test_p11a_positional_type_ref_infer_and_guards() {
	src := '
interface Box<T> { value: T }
interface Pair<A, B> { first: A; second: B }
interface Tagged<K, V> { tag: K; val: V }
interface UnionBox<A, B> { a: A | B }
interface Phantom<T> { fixed: number }
interface WrapArr<T> { readonly length: number; at(i: number): T }

type Unbox<T> = T extends Box<infer R> ? R : "miss";
type Unpair<T> = T extends Pair<infer A, infer B> ? [A, B] : "miss";
type TagVal<T> = T extends Tagged<"ok", infer V> ? V : "nope";
type TagMismatch<T> = T extends Tagged<"ok", infer V> ? V : "nope";
type UnionCheck<T> = T extends UnionBox<"b", string> ? "yes" : "no";
type DupInfer<T> = T extends Pair<infer A, infer A> ? A : "miss";
type ConstrainedInfer<T> = T extends Box<infer R extends string> ? R : "fail";
type PhantomInfer<T> = T extends Phantom<infer R> ? R : "miss";
type ArrElem<T> = T extends WrapArr<infer E> ? E : "miss";

const ok1: Unbox<Box<number>> = 1;
const ok2: Unpair<Pair<string, boolean>> = ["hi", true];
const ok3: TagVal<Tagged<"ok", number>> = 42;
const ok4: TagMismatch<Tagged<"err", number>> = "nope";
const ok5: UnionCheck<UnionBox<"a", string>> = "yes";
const ok6a: DupInfer<Pair<string, number>> = "x";
const ok6b: DupInfer<Pair<string, number>> = 7;
const ok7a: ConstrainedInfer<Box<number>> = "fail";
const ok7b: ConstrainedInfer<Box<"hi">> = "hi";
const ok8: PhantomInfer<Phantom<string>> = { anything: true };
const ok9: ArrElem<WrapArr<string>> = "ok";

// Negative checks verify exact inferred types (not widened or false matches).
const bad1: Unbox<Box<number>> = "wrong";
const bad2: TagMismatch<Tagged<"err", number>> = 42;
const bad3: ConstrainedInfer<Box<number>> = 123;
const bad4: ArrElem<WrapArr<string>> = 99;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_emit:            .ts_true
		skip_lib_check:     .ts_true
		target:             .es2022
	}
	res_st := p11a_check_files([P11aFile{ name: 'test.ts', src: src }], opts, .single_threaded,
		1)
	res_fast := p11a_check_files([P11aFile{ name: 'test.ts', src: src }], opts, .fast, 4)

	mut st_codes := []string{}
	mut fast_codes := []string{}
	for d in res_st.diagnostics {
		st_codes << 'TS${d.code}@${d.start}:${d.message}'
	}
	for d in res_fast.diagnostics {
		fast_codes << 'TS${d.code}@${d.start}:${d.message}'
	}
	// ok1, ok2, ok3, ok4, ok7b, ok9 produce zero diagnostics.
	// bad1 (Box<number> = "wrong"), bad2 (Tagged<"err", number> = 42), bad4 (ArrElem<WrapArr<string>> = 99) fail with TS2322.
	// ok5 (UnionBox), ok6a/ok6b (duplicate infer -> "miss"), ok7a (constrained infer), ok8 (phantom TP)
	// must hit the positional fast-path guards and preserve exact 5a03ab4 fallback behavior (no wrong positional binding).
	assert st_codes.any(it.contains('"wrong"') || it.contains("Type 'string' is not assignable to type 'number'"))
	assert st_codes.any(it.contains("Type '42' is not assignable to type '\"nope\"'"))
	assert st_codes.any(it.contains("Type 'number' is not assignable to type 'string'"))
	assert st_codes.any(it.contains("Type '\"x\"' is not assignable to type '\"miss\"'"))
	assert st_codes.any(it.contains("Type '7' is not assignable to type '\"miss\"'"))
	assert st_codes.any(it.contains("Type '\"yes\"' is not assignable to type '\"no\"'"))
	assert res_st.diagnostics.len == 8, 'expected exact 5a03ab4 diagnostic parity (8), got ${res_st.diagnostics.len}: ${st_codes}'
	assert fast_codes == st_codes, 'fast vs ST mismatch: fast=${fast_codes} st=${st_codes}'
}
