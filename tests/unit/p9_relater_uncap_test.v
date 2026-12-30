module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync
import time

fn p9_make_checker(atoms &mem.AtomTable, is_shared bool) (&checker.ProgramEnv, &checker.TypeStore, &checker.Checker, &mem.CancelToken) {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
	}
	mut resolved_imports := map[u64]mem.FileId{}
	env := checker.build_program_env([]&ast.SourceFileData{}, []&binder.BoundFile{}, opts,
		resolved_imports)
	st := checker.new_type_store_sized(is_shared, atoms, 100_000)
	cancel := mem.new_cancel_token()
	mut rels := [5]checker.RelationCache{}
	if is_shared {
		for ri in 0 .. 5 {
			rels[ri] = checker.new_relation_cache_sized(true, 32768)
			rels[ri].init_l1(512)
		}
	}
	syms := checker.new_shared_symbol_cache(256)
	mode := if is_shared {
		checker.CheckExecutionMode.fast
	} else {
		checker.CheckExecutionMode.single_threaded
	}
	c := checker.new_checker(env, st, rels, syms, mode, false, 0, cancel)
	return env, st, c, cancel
}

fn p9_check_src(name string, src string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	return res
}

fn p9_diag_codes(res checker.CheckResult) []u32 {
	mut codes := res.diagnostics.map(it.code)
	codes.sort()
	return codes
}

fn p9_anon_worker(mut st checker.TypeStore, props []checker.PropertyInfo, flags checker.ObjectFlags, expect_same_tid bool, out &u32, idx int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut first := mem.TypeId(0)
	for _ in 0 .. 24 {
		tid, _ := unsafe {
			st.get_or_create_anon_obj_raw(flags, &props[0], props.len, &mem.SignatureId(nil),
				0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
		}
		if first == 0 {
			first = tid
		} else if expect_same_tid {
			assert tid == first
		} else {
			assert st.get_members_id(tid) == st.get_members_id(first)
		}
	}
	unsafe {
		out[idx] = u32(first)
	}
}

fn test_p9_shared_anon_obj_cache_concurrent() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	flags := checker.of_anonymous | checker.of_members_resolved
	for prop_count in [24, 28, 40] {
		mut props := []checker.PropertyInfo{cap: prop_count}
		for i in 0 .. prop_count {
			pa := atoms.intern('p9_wide_${prop_count}_${i:02d}')
			props << checker.make_simple_prop(pa, checker.GlobalSymbolId(3000 + i),
				if (i & 1) == 0 { st.string_type } else { st.number_type }, 0, mem.FileId(1),
				mem.NodeId(200 + i))
		}
		expect_same_tid := prop_count <= 24
		mut out := [4]u32{}
		mut wg := sync.new_waitgroup()
		wg.add(4)
		for w in 0 .. 4 {
			spawn p9_anon_worker(mut st, props, flags, expect_same_tid, unsafe { &out[0] },
				w, mut wg)
		}
		wg.wait()
		assert out[0] != 0
		for w in 1 .. 4 {
			if expect_same_tid {
				assert out[w] == out[0], 'prop_count=${prop_count}: worker ${w} got ${out[w]} != ${out[0]}'
			} else {
				assert st.get_members_id(mem.TypeId(out[w])) == st.get_members_id(mem.TypeId(out[0]))
			}
		}
		unsafe {
			props.free()
		}
	}
}

fn p9_make_28prop_variant(mut st checker.TypeStore, atoms &mem.AtomTable, tag string) mem.TypeId {
	flags := checker.of_anonymous | checker.of_members_resolved
	names := [
		'angle',
		'backgroundColor',
		'boundElements',
		'customData',
		'fillStyle',
		'frameId',
		'groupIds',
		'height',
		'id',
		'index',
		'isDeleted',
		'link',
		'locked',
		'opacity',
		'roughness',
		'roundness',
		'seed',
		'strokeColor',
		'strokeStyle',
		'strokeWidth',
		'updated',
		'version',
		'versionNonce',
		'width',
		'x',
		'y',
		'type',
		'variantProp',
	]
	mut props := []checker.PropertyInfo{cap: names.len}
	tag_lit := st.get_string_literal_type(tag, false)
	for i, n in names {
		pa := atoms.intern(n)
		pt := if n == 'type' {
			tag_lit
		} else if i % 3 == 0 {
			st.string_type
		} else {
			st.number_type
		}
		props << checker.make_simple_prop(pa, checker.GlobalSymbolId(4000 + i), pt, 0,
			mem.FileId(1), mem.NodeId(400 + i))
	}
	tid, _ := unsafe {
		st.get_or_create_anon_obj_raw(flags, &props[0], props.len, &mem.SignatureId(nil),
			0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	unsafe {
		props.free()
	}
	return tid
}

fn test_p9_wide_28prop_union_of_intersections_dag_fast() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	_, mut st, mut c, _ := p9_make_checker(atoms, true)
	flags := checker.of_anonymous | checker.of_members_resolved

	// >=3 canonical 28-prop variants sharing leading properties (p0=angle, p1=backgroundColor, p2=boundElements)
	v0 := p9_make_28prop_variant(mut st, atoms, 'rect')
	v0_dup := p9_make_28prop_variant(mut st, atoms, 'rect')
	assert st.get_members_id(v0) == st.get_members_id(v0_dup)
	v1 := p9_make_28prop_variant(mut st, atoms, 'ellipse')
	v2 := p9_make_28prop_variant(mut st, atoms, 'diamond')
	v3 := p9_make_28prop_variant(mut st, atoms, 'other')

	// Build a large union of intersections sharing canonical 28-prop members v0/v1/v2
	mut extras := []mem.TypeId{cap: 24}
	mut union_members := []mem.TypeId{cap: 72}
	for i in 0 .. 24 {
		mut p := [
			checker.make_simple_prop(atoms.intern('ext_${i}'), checker.GlobalSymbolId(5000 + i),
				st.get_number_literal_type(f64(i), false), 0, mem.FileId(1), mem.NodeId(600 + i)),
		]
		et, _ := unsafe {
			st.get_or_create_anon_obj_raw(flags, &p[0], 1, &mem.SignatureId(nil), 0,
				&mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
		}
		extras << et
		union_members << c.get_intersection_type_2(v0, et)
		union_members << c.get_intersection_type_2(v1, et)
		union_members << c.get_intersection_type_2(v2, et)
	}
	big_union := c.get_union_type(union_members)

	// Unrelated source sharing v3 must fail fast across all 72 intersection targets.
	mut bad_extra_p := [
		checker.make_simple_prop(atoms.intern('badOnly'), checker.GlobalSymbolId(6001),
			st.boolean_type, 0, mem.FileId(1), mem.NodeId(700)),
	]
	bad_extra, _ := unsafe {
		st.get_or_create_anon_obj_raw(flags, &bad_extra_p[0], 1, &mem.SignatureId(nil), 0,
			&mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	bad_src := c.get_intersection_type_2(v3, bad_extra)
	ok_src := c.get_intersection_type_2(v1, extras[12])

	t0 := time.now()
	assert !c.is_type_assignable_to(bad_src, big_union)
	assert !c.is_type_subtype_of(bad_src, big_union)
	assert !c.is_type_strict_subtype_of(bad_src, big_union)
	assert !c.is_type_comparable_to(bad_src, big_union)
	assert c.is_type_assignable_to(ok_src, big_union)
	assert c.is_type_subtype_of(ok_src, big_union)
	assert c.is_type_strict_subtype_of(ok_src, big_union)
	elapsed_ms := (time.now() - t0).milliseconds()
	assert elapsed_ms < 2000, 'wide 28-prop union/isect DAG took ${elapsed_ms}ms'

	unsafe {
		extras.free()
		union_members.free()
	}
}

fn test_p9_skip_weak_and_excess_fail_memo_soundness() {
	src := '
interface WeakOpts {
  a?: string;
  b?: number;
}
interface Tag {
  tag: "x";
}
type InterTarget = WeakOpts & Tag;
declare const goodDisjoint: { tag: "x"; unrelated: boolean };
declare const badWeak: { unrelated: boolean };

// Weak check runs on InterTarget; weak-type check must not falsely poison skip_weak_and_excess branches.
const ok1: InterTarget = goodDisjoint;
const ok2: WeakOpts = {};
const bad1: WeakOpts = badWeak;
const bad2: InterTarget = { tag: "x", unrelated: true };
'
	r_st := p9_check_src('p9_we.ts', src, .single_threaded, 1)
	r_fast := p9_check_src('p9_we.ts', src, .fast, 4)
	assert p9_diag_codes(r_st) == p9_diag_codes(r_fast)
}

fn test_p9_recursive_union_depth_and_budget_termination() {
	src := '
type NodeA<T> = { kind: "a"; v: T; next: NodeB<T> | NodeC<T> | null };
type NodeB<T> = { kind: "b"; v: T; next: NodeA<T> | NodeC<T> | null };
type NodeC<T> = { kind: "c"; v: T; next: NodeA<T> | NodeB<T> | null };
type AnyNode<T> = NodeA<T> | NodeB<T> | NodeC<T>;

declare const nStr: AnyNode<string>;
const ok: AnyNode<string | number> = nStr;
const bad: AnyNode<number> = nStr;
'
	t0 := time.now()
	r_st := p9_check_src('p9_rec.ts', src, .single_threaded, 1)
	r_fast := p9_check_src('p9_rec.ts', src, .fast, 4)
	elapsed_ms := (time.now() - t0).milliseconds()
	assert elapsed_ms < 5000, 'recursive union test took ${elapsed_ms}ms'
	assert p9_diag_codes(r_st) == p9_diag_codes(r_fast)
	assert p9_diag_codes(r_st) == [u32(2322)], 'got ${r_st.diagnostics}'
}
