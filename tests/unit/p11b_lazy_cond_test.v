module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync

struct P11bFile {
	name string
	src  string
}

fn p11b_check_files(files []P11bFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_p11b_struct_sizes() {
	assert sizeof(checker.TypeData) == 32
	assert sizeof(checker.TypeExtra) == 16
}

fn test_p11b_array_mapper_l1_local_dedup_and_no_collision() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(false, atoms)
	defer {
		st.free()
		atoms.free()
	}

	mut tps := []mem.TypeId{cap: 6}
	for i in 0 .. 6 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags:  checker.tf_type_parameter
			kind:   .type_parameter
			symbol: checker.GlobalSymbolId(i + 10)
		})
	}
	s_ty := st.string_type
	n_ty := st.number_type
	b_ty := st.boolean_type
	u_ty := st.undefined_type

	// n == 2
	m2a := st.create_type_mapper([tps[0], tps[1]], [s_ty, n_ty])
	m2b := st.create_type_mapper([tps[0], tps[1]], [s_ty, n_ty])
	m2c := st.create_type_mapper([tps[0], tps[1]], [n_ty, s_ty])
	assert m2a != checker.nil_mapper_id
	assert m2a == m2b
	assert m2c != m2a
	assert st.map_type_param(m2a, tps[0]) == s_ty
	assert st.map_type_param(m2a, tps[1]) == n_ty
	assert st.map_type_param(m2c, tps[0]) == n_ty
	assert st.map_type_param(m2c, tps[1]) == s_ty

	// n == 3
	m3a := st.create_type_mapper([tps[0], tps[1], tps[2]], [s_ty, n_ty, b_ty])
	m3b := st.create_type_mapper([tps[0], tps[1], tps[2]], [s_ty, n_ty, b_ty])
	m3c := st.create_type_mapper([tps[0], tps[1], tps[2]], [s_ty, b_ty, n_ty])
	assert m3a != checker.nil_mapper_id
	assert m3a == m3b
	assert m3c != m3a
	assert st.map_type_param(m3a, tps[2]) == b_ty
	assert st.map_type_param(m3c, tps[2]) == n_ty

	// n == 4
	m4a := st.create_type_mapper([tps[0], tps[1], tps[2], tps[3]], [s_ty, n_ty, b_ty, u_ty])
	m4b := st.create_type_mapper([tps[0], tps[1], tps[2], tps[3]], [s_ty, n_ty, b_ty, u_ty])
	m4c := st.create_type_mapper([tps[0], tps[1], tps[2], tps[3]], [u_ty, n_ty, b_ty, s_ty])
	assert m4a != checker.nil_mapper_id
	assert m4a == m4b
	assert m4c != m4a
	assert st.map_type_param(m4a, tps[3]) == u_ty
	assert st.map_type_param(m4c, tps[0]) == u_ty

	// Identity pairs collapse properly
	assert st.create_type_mapper([tps[0], tps[1]], [tps[0], tps[1]]) == checker.nil_mapper_id
	ms := st.create_type_mapper([tps[0], tps[1]], [tps[0], n_ty])
	assert st.map_type_param(ms, tps[0]) == tps[0]
	assert st.map_type_param(ms, tps[1]) == n_ty
}

struct SharedMapperWorkerCtx {
	tps    []mem.TypeId
	s_ty   mem.TypeId
	n_ty   mem.TypeId
	b_ty   mem.TypeId
	u_ty   mem.TypeId
	rounds int
mut:
	st &checker.TypeStore = unsafe { nil }
	ok u64
}

fn p11b_shared_mapper_worker(ctx &SharedMapperWorkerCtx, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut c := unsafe { ctx }
	mut all_ok := true
	for _ in 0 .. c.rounds {
		m2 := c.st.create_type_mapper([c.tps[0], c.tps[1]], [c.s_ty, c.n_ty])
		if c.st.map_type_param(m2, c.tps[0]) != c.s_ty
			|| c.st.map_type_param(m2, c.tps[1]) != c.n_ty {
			all_ok = false
		}
		m3 := c.st.create_type_mapper([c.tps[0], c.tps[1], c.tps[2]], [c.s_ty, c.n_ty, c.b_ty])
		if c.st.map_type_param(m3, c.tps[2]) != c.b_ty {
			all_ok = false
		}
		m4 := c.st.create_type_mapper([c.tps[0], c.tps[1], c.tps[2], c.tps[3]], [c.s_ty, c.n_ty,
			c.b_ty, c.u_ty])
		if c.st.map_type_param(m4, c.tps[3]) != c.u_ty {
			all_ok = false
		}
	}
	if all_ok {
		mem.atomic_store_rel_u64(&c.ok, 1)
	}
}

fn test_p11b_array_mapper_l1_shared_race_safety() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(true, atoms)
	defer {
		st.free()
		atoms.free()
	}
	mut tps := []mem.TypeId{cap: 4}
	for i in 0 .. 4 {
		tps << st.alloc_raw_type(checker.TypeData{
			flags:  checker.tf_type_parameter
			kind:   .type_parameter
			symbol: checker.GlobalSymbolId(i + 100)
		})
	}
	mut ctxs := []&SharedMapperWorkerCtx{cap: 4}
	mut wg := sync.new_waitgroup()
	for _ in 0 .. 4 {
		ctx := &SharedMapperWorkerCtx{
			st:     st
			tps:    tps
			s_ty:   st.string_type
			n_ty:   st.number_type
			b_ty:   st.boolean_type
			u_ty:   st.undefined_type
			rounds: 200
		}
		ctxs << ctx
		wg.add(1)
		spawn p11b_shared_mapper_worker(ctx, mut wg)
	}
	wg.wait()
	for ctx in ctxs {
		assert mem.atomic_load_acq_u64(&ctx.ok) == 1
	}
}

fn test_p11b_union_merge_sort_and_deep_cond_shadow_parity() {
	// Exercise:
	// 1) 2-run union merge (>12 and >64 members) of TypeRef<string/number literal>
	// 2) Deep nested deferred conditional instantiation (depth > 16)
	// 3) Generic TypeRef 1..3 concrete vs TP vs any instantiation
	mut u_a_parts := []string{}
	mut u_b_parts := []string{}
	mut u_big_a := []string{}
	mut u_big_b := []string{}
	for i in 0 .. 10 {
		u_a_parts << 'Box<"k${i:02d}">'
		u_b_parts << 'Box<"k${i + 5:02d}">'
	}
	for i in 0 .. 40 {
		u_big_a << 'Tag<${i}>'
		u_big_b << 'Tag<${i + 20}>'
	}
	src := '
interface Box<T> { kind: T; }
interface Tag<N> { code: N; }
interface Pair<A, B> { a: A; b: B; }

type UA = ${u_a_parts.join(' | ')};
type UB = ${u_b_parts.join(' | ')};
type UM = UA | UB;

type BigA = ${u_big_a.join(' | ')};
type BigB = ${u_big_b.join(' | ')};
type BigM = BigA | BigB;

type Wrap<T> = T extends { value: infer V } ? V : never;
type Deep<T, N extends number = 0> =
  N extends 18 ? (T extends string ? "s" : "n") :
  Deep<{ inner: T }, Inc[N]>;
type Inc = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 18];

type NestedCond<A, B> = A extends string ? (B extends number ? Pair<A, B> : Pair<A, boolean>) : Pair<any, B>;
type C1 = NestedCond<"x", 1>;
type C2 = NestedCond<"x", "y">;
type C3 = NestedCond<boolean, 2>;

export const ok_um_a: UM = { kind: "k00" };
export const ok_um_b: UM = { kind: "k14" };
export const bad_um: UM = { kind: "missing" };

export const ok_big_a: BigM = { code: 0 };
export const ok_big_b: BigM = { code: 59 };
export const bad_big: BigM = { code: 999 };

export const ok_c1: C1 = { a: "x", b: 1 };
export const bad_c1: C1 = { a: "x", b: "oops" };
export const ok_c2: C2 = { a: "x", b: true };
export const ok_c3: C3 = { a: 123, b: 2 };
export const ok_wrap: Wrap<{ value: number }> = 42;
export const bad_wrap: Wrap<{ value: number }> = "no";
export const ok_p_any: Pair<any, string> = { a: 1, b: "ok" };
export const bad_p_any: Pair<any, string> = { a: 1, b: 2 };
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		no_emit:            .ts_true
		skip_lib_check:     .ts_true
		target:             .es2022
	}
	r_st := p11b_check_files([P11bFile{ name: 'a.ts', src: src }], opts, .single_threaded,
		1)
	r_fast := p11b_check_files([P11bFile{ name: 'a.ts', src: src }], opts, .fast, 2)
	mut st_codes := []string{}
	mut fast_codes := []string{}
	for d in r_st.diagnostics {
		st_codes << 'TS${d.code}@${d.start}:${d.message}'
	}
	for d in r_fast.diagnostics {
		fast_codes << 'TS${d.code}@${d.start}:${d.message}'
	}
	assert fast_codes == st_codes, 'fast vs ST mismatch: fast=${fast_codes} st=${st_codes}'
	// Expect exactly 5 TS2322 errors: bad_um, bad_big, bad_c1, bad_wrap, bad_p_any
	assert r_st.diagnostics.len == 5, 'expected 5 TS2322, got ${r_st.diagnostics.len}: ${st_codes}'
	for d in r_st.diagnostics {
		assert d.code == 2322
	}
}
