module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync

struct P8File {
	name string
	src  string
}

fn p8_make_checker(atoms &mem.AtomTable, is_shared bool) (&checker.ProgramEnv, &checker.TypeStore, &checker.Checker, &mem.CancelToken) {
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	mut resolved_imports := map[u64]mem.FileId{}
	env := checker.build_program_env([]&ast.SourceFileData{}, []&binder.BoundFile{}, opts,
		resolved_imports)
	st := checker.new_type_store_sized(is_shared, atoms, 100_000)
	cancel := mem.new_cancel_token()
	mut rels := [5]checker.RelationCache{}
	syms := checker.new_shared_symbol_cache(256)
	mode := if is_shared {
		checker.CheckExecutionMode.fast
	} else {
		checker.CheckExecutionMode.single_threaded
	}
	c := checker.new_checker(env, st, rels, syms, mode, false, 0, cancel)
	return env, st, c, cancel
}

fn p8_make_anon_obj(mut st checker.TypeStore, atoms &mem.AtomTable, prefix string, count int, prop_ty mem.TypeId, flags checker.ObjectFlags) mem.TypeId {
	mut props := []checker.PropertyInfo{cap: count}
	for i in 0 .. count {
		pa := atoms.intern('${prefix}_${i:02d}')
		props << checker.make_simple_prop(pa, checker.GlobalSymbolId(1000 + i), prop_ty, 0,
			mem.FileId(1), mem.NodeId(i + 1))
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

fn p8_anon_race_worker(mut st checker.TypeStore, props []checker.PropertyInfo, flags checker.ObjectFlags, expect_same_tid bool, out &u32, idx int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut first := mem.TypeId(0)
	for _ in 0 .. 16 {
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

fn test_p8_shared_anon_obj_cache_24_and_40_concurrent() {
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
	for prop_count in [24, 40] {
		mut props := []checker.PropertyInfo{cap: prop_count}
		for i in 0 .. prop_count {
			pa := atoms.intern('p8_wide_${prop_count}_${i:02d}')
			props << checker.make_simple_prop(pa, checker.GlobalSymbolId(2000 + i),
				if (i & 1) == 0 { st.string_type } else { st.number_type }, 0, mem.FileId(1),
				mem.NodeId(100 + i))
		}
		expect_same_tid := true
		mut out := [4]u32{}
		mut wg := sync.new_waitgroup()
		wg.add(4)
		for w in 0 .. 4 {
			spawn p8_anon_race_worker(mut st, props, flags, expect_same_tid, unsafe { &out[0] },
				w, mut wg)
		}
		wg.wait()
		assert out[0] != 0
		for w in 1 .. 4 {
			if expect_same_tid {
				assert out[w] == out[0]
			} else {
				assert st.get_members_id(mem.TypeId(out[w])) == st.get_members_id(mem.TypeId(out[0]))
			}
		}
		unsafe {
			props.free()
		}
	}
}

fn test_p8_canonical_intersection_ordering_and_ctor_preservation() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	_, mut st, mut c, _ := p8_make_checker(atoms, true)
	flags := checker.of_anonymous | checker.of_members_resolved

	// Allocate larger shape FIRST so big_obj has a smaller raw TypeId than small_obj.
	big_obj := p8_make_anon_obj(mut st, atoms, 'p8_big', 20, st.number_type, flags)
	small_obj := p8_make_anon_obj(mut st, atoms, 'p8_sm', 2, st.string_type, flags)
	assert u32(big_obj) < u32(small_obj)

	// get_intersection_type_2 orders by shape count, NOT raw TypeId.
	ix_sb := c.get_intersection_type_2(small_obj, big_obj)
	ix_bs := c.get_intersection_type_2(big_obj, small_obj)
	assert ix_sb == ix_bs
	d_ix := st.get(ix_sb)
	assert d_ix.kind == .intersection && d_ix.scalar1 == 2
	assert st.type_list_at(d_ix.scalar0) == small_obj
	assert st.type_list_at(d_ix.scalar0 + 1) == big_obj

	// 2-elem get_intersection_type matches get_intersection_type_2.
	assert c.get_intersection_type([big_obj, small_obj]) == ix_sb
	assert c.get_intersection_type([small_obj, big_obj]) == ix_sb

	// Same shape count ordered by first 4 property atoms even with inverted raw TypeIds.
	z_obj := p8_make_anon_obj(mut st, atoms, 'z_prop', 2, st.number_type, flags)
	a_obj := p8_make_anon_obj(mut st, atoms, 'a_prop', 2, st.number_type, flags)
	assert u32(z_obj) < u32(a_obj)
	a0_atom := u32(atoms.intern('a_prop_00'))
	z0_atom := u32(atoms.intern('z_prop_00'))
	assert a0_atom != z0_atom
	ix_az := c.get_intersection_type_2(a_obj, z_obj)
	ix_za := c.get_intersection_type_2(z_obj, a_obj)
	assert ix_az == ix_za
	exp_first := if a0_atom < z0_atom { a_obj } else { z_obj }
	assert st.type_list_at(st.get(ix_az).scalar0) == exp_first

	// Rank order: intrinsic/literal < type_parameter < interface < type_reference < anon object.
	tp := st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_type_parameter
		kind:   .type_parameter
		symbol: checker.GlobalSymbolId(300)
	})
	iface := st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_object
		kind:   .interface
		symbol: checker.GlobalSymbolId(400)
	})
	tref := st.create_type_reference(iface, [st.string_type])
	ix_4a := c.get_intersection_type([small_obj, tref, iface, tp])
	ix_4b := c.get_intersection_type([tp, iface, tref, small_obj])
	assert ix_4a == ix_4b
	d4 := st.get(ix_4a)
	assert d4.scalar1 == 4
	assert st.type_list_at(d4.scalar0) == tp
	assert st.type_list_at(d4.scalar0 + 1) == iface
	assert st.type_list_at(d4.scalar0 + 2) == tref
	assert st.type_list_at(d4.scalar0 + 3) == small_obj

	// Heap path (9..64) and large_spill path (>64) are permutation-invariant.
	mut objs10 := []mem.TypeId{cap: 10}
	for i in 0 .. 10 {
		objs10 << p8_make_anon_obj(mut st, atoms, 'p8_h_${i:02d}', i + 1, st.string_type,
			flags)
	}
	mut objs10_rev := objs10.reverse()
	assert c.get_intersection_type(objs10) == c.get_intersection_type(objs10_rev)

	mut objs70 := []mem.TypeId{cap: 70}
	for i in 0 .. 70 {
		objs70 << p8_make_anon_obj(mut st, atoms, 'p8_sp_${i:02d}', (i % 12) + 1,
			st.number_type, flags)
	}
	mut objs70_rev := objs70.reverse()
	assert c.get_intersection_type(objs70) == c.get_intersection_type(objs70_rev)

	// Construct signature order is preserved iff >=2 members have ctor_sigs_len >= 1.
	sig_c1 := st.alloc_signature(checker.SignatureData{
		kind:              .construct
		resolved_ret_type: small_obj
	})
	sig_c2 := st.alloc_signature(checker.SignatureData{
		kind:              .construct
		resolved_ret_type: big_obj
	})
	ctor1 := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: flags
		kind:         .object
	})
	st.publish_members(ctor1, []checker.PropertyInfo{}, []mem.SignatureId{}, [sig_c1],
		[]checker.IndexInfo{})
	ctor2 := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: flags
		kind:         .object
	})
	st.publish_members(ctor2, []checker.PropertyInfo{}, []mem.SignatureId{}, [sig_c2],
		[]checker.IndexInfo{})
	ix_c12 := c.get_intersection_type_2(ctor1, ctor2)
	ix_c21 := c.get_intersection_type_2(ctor2, ctor1)
	assert ix_c12 != ix_c21
	assert st.type_list_at(st.get(ix_c12).scalar0) == ctor1
	assert st.type_list_at(st.get(ix_c21).scalar0) == ctor2

	// Single ctor + plain anon object canonicalizes symmetrically.
	assert c.get_intersection_type_2(ctor1, small_obj) == c.get_intersection_type_2(small_obj,
		ctor1)
	assert c.get_intersection_type([ctor1, big_obj, small_obj]) == c.get_intersection_type([
		small_obj,
		ctor1,
		big_obj,
	])
	unsafe {
		objs10.free()
		objs10_rev.free()
		objs70.free()
		objs70_rev.free()
	}
}

fn test_p8_union_sort_key_and_cmp_consistency() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	_, mut st, mut c, _ := p8_make_checker(atoms, true)

	// Number literals (including negatives and floats) sort monotonically & deterministically.
	n_m10 := st.get_number_literal_type(-10.5, false)
	n_m1 := st.get_number_literal_type(-1.0, false)
	n_0 := st.get_number_literal_type(0.0, false)
	n_1 := st.get_number_literal_type(1.0, false)
	n_25 := st.get_number_literal_type(2.5, false)
	n_100 := st.get_number_literal_type(100.0, false)
	u_num_a := c.get_union_type([n_100, n_0, n_m10, n_25, n_m1, n_1])
	u_num_b := c.get_union_type([n_m1, n_1, n_100, n_m10, n_0, n_25])
	assert u_num_a == u_num_b
	dn := st.get(u_num_a)
	assert dn.scalar1 == 6
	assert st.type_list_at(dn.scalar0) == n_m10
	assert st.type_list_at(dn.scalar0 + 1) == n_m1
	assert st.type_list_at(dn.scalar0 + 2) == n_0
	assert st.type_list_at(dn.scalar0 + 3) == n_1
	assert st.type_list_at(dn.scalar0 + 4) == n_25
	assert st.type_list_at(dn.scalar0 + 5) == n_100

	// Generic type_references sharing base target symbol (symbol on type0, 0 on type_reference)
	iface := st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_object
		kind:   .interface
		symbol: checker.GlobalSymbolId(900)
	})
	mut refs := []mem.TypeId{cap: 20}
	for i in 0 .. 20 {
		refs << st.create_type_reference(iface, [st.get_number_literal_type(f64(i), false)])
	}
	mut refs_rev := refs.reverse()
	u_ref_a := c.get_union_type(refs)
	u_ref_b := c.get_union_type(refs_rev)
	assert u_ref_a == u_ref_b

	// Merging two sorted union runs produces identical union regardless of run order.
	u_left := c.get_union_type(refs[..10])
	u_right := c.get_union_type(refs[10..])
	assert c.get_union_type([u_left, u_right]) == u_ref_a
	assert c.get_union_type([u_right, u_left]) == u_ref_a
	unsafe {
		refs.free()
		refs_rev.free()
	}
}

fn test_p8_end_to_end_wide_anon_and_generic_sig_fast() {
	src := '
export interface Base { id: string; tag: number }
export type Wide = {
	p00: string; p01: number; p02: string; p03: number;
	p04: string; p05: number; p06: string; p07: number;
	p08: string; p09: number; p10: string; p11: number;
	p12: string; p13: number; p14: string; p15: number;
	p16: string; p17: number; p18: string; p19: number;
};
export function id<T>(x: T): T { return x; }
export function constFn(a: string, b: number): boolean { return a.length > b; }
export type Box<T> = { value: T };
export type Boxes = Box<1> | Box<2> | Box<3> | Box<4> | Box<string> | Box<boolean>;
export const combined: Wide & Base = {
	id: "x", tag: 1,
	p00: "", p01: 0, p02: "", p03: 0,
	p04: "", p05: 0, p06: "", p07: 0,
	p08: "", p09: 0, p10: "", p11: 0,
	p12: "", p13: 0, p14: "", p15: 0,
	p16: "", p17: 0, p18: "", p19: 0,
};
export const ok1: boolean = constFn(id("hello"), id(3));
export const ok2: Boxes = { value: 2 };
'
	atoms := mem.new_atom_table()
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'p8_test.ts'
		path:      'p8_test.ts'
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
	mut resolved_imports := map[u64]mem.FileId{}
	env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	res_st := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	res_fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .fast
		checker_count:         4
		has_explicit_checkers: true
	})
	assert res_st.diagnostics.len == 0
	assert res_fast.diagnostics.len == 0
}

fn test_p10_multi_union_object_intersection_no_explosion() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	_, mut st, mut c, _ := p8_make_checker(atoms, true)
	flags := checker.of_anonymous | checker.of_members_resolved

	// Two 6-member wide object unions (union_prod=36): MUST NOT distribute to 36 members,
	// avoiding 36x40 = 1,440 / 36x28 = 1,008 blowup when later intersected with a wide union.
	mut u1_m := []mem.TypeId{cap: 6}
	mut u2_m := []mem.TypeId{cap: 6}
	for i in 0 .. 6 {
		u1_m << p8_make_anon_obj(mut st, atoms, 'p10_a_${i}', 28,
			st.get_string_literal_type('a_${i}', false), flags)
		u2_m << p8_make_anon_obj(mut st, atoms, 'p10_b_${i}', 28,
			st.get_string_literal_type('b_${i}', false), flags)
	}
	u1 := c.get_union_type(u1_m)
	u2 := c.get_union_type(u2_m)
	ix66 := c.get_intersection_type_2(u1, u2)
	d66 := st.get(ix66)
	assert d66.kind == .intersection && d66.scalar1 == 2

	// Intersecting (u1 & u2) with a 14-member union also stays a flat intersection (union_prod=504).
	mut u14_m := []mem.TypeId{cap: 14}
	for i in 0 .. 14 {
		u14_m << p8_make_anon_obj(mut st, atoms, 'p10_t_${i}', 2,
			st.get_number_literal_type(f64(i), false), flags)
	}
	u14 := c.get_union_type(u14_m)
	ix_all := c.get_intersection_type_2(u14, ix66)
	assert st.get(ix_all).kind == .intersection && st.get(ix_all).scalar1 == 3

	// Two 5-member primitive literal unions (union_prod=25) DO still distribute and collapse.
	mut p1_m := []mem.TypeId{cap: 5}
	mut p2_m := []mem.TypeId{cap: 5}
	for i in 0 .. 5 {
		p1_m << st.get_string_literal_type('s_${i}', false)
		p2_m << st.get_string_literal_type('s_${i + 3}', false)
	}
	p_ix := c.get_intersection_type_2(c.get_union_type(p1_m), c.get_union_type(p2_m))
	dp := st.get(p_ix)
	assert dp.kind == .union && dp.scalar1 == 2

	// Two 3-member object unions (union_prod=9 <= 16) still distribute.
	s_ix := c.get_intersection_type_2(c.get_union_type(u1_m[..3]), c.get_union_type(u2_m[..3]))
	ds := st.get(s_ix)
	assert ds.kind == .union && ds.scalar1 == 9

	// Single 20-member object union intersected with one object (union_count=1, prod=20 <= 64) still distributes.
	mut u20_m := []mem.TypeId{cap: 20}
	for i in 0 .. 20 {
		u20_m << p8_make_anon_obj(mut st, atoms, 'p10_u20_${i}', 2,
			st.get_number_literal_type(f64(i), false), flags)
	}
	one_obj := p8_make_anon_obj(mut st, atoms, 'p10_one', 2, st.string_type, flags)
	d20 := st.get(c.get_intersection_type_2(c.get_union_type(u20_m), one_obj))
	assert d20.kind == .union && d20.scalar1 == 20

	unsafe {
		u1_m.free()
		u2_m.free()
		u14_m.free()
		p1_m.free()
		p2_m.free()
		u20_m.free()
	}
}
