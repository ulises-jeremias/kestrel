module p2_typedata_32b_test

import src.checker
import src.mem

fn test_p2_typedata_32b_and_type_extra_sizes() {
	assert sizeof(checker.TypeData) == 32
	assert sizeof(checker.TypeExtra) == 16
}

fn test_p2_type_extra_conditional_and_mapped_roundtrip() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(false, atoms)
	defer {
		st.free()
		atoms.free()
	}

	// Slot 0 sentinel in type_extras must stay zeroed
	z := st.type_extras.get(0)
	assert z.type2 == mem.nil_type_id
	assert z.type3 == mem.nil_type_id
	assert z.scalar2 == 0
	assert z.alias_sym == 0

	// Conditional round-trip
	cond := st.alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
		st.null_type, 123, 456)
	cd := st.get(cond)
	assert cd.kind == .conditional
	assert cd.has_extra()
	assert cd.extra_id() != 0
	assert cd.symbol_id() == checker.nil_global_symbol_id
	assert cd.type0 == st.string_type
	assert cd.type1 == st.number_type
	assert cd.scalar0 == 123
	assert cd.scalar1 == 456
	cex := st.type_extra_of(cd)
	assert cex.type2 == st.boolean_type
	assert cex.type3 == st.null_type
	assert cex.alias_sym == 0

	// Mapped round-trip including homomorphic source stored in alias_sym & file_id in scalar2
	hom_src := st.empty_object_type
	m1 := st.get_mapped_type_raw(checker.of_mapped, checker.GlobalSymbolId(hom_src),
		st.string_type, st.number_type, st.boolean_type, st.undefined_type, 0x5, 777, 888)
	m2 := st.get_mapped_type_raw(checker.of_mapped, checker.GlobalSymbolId(hom_src),
		st.string_type, st.number_type, st.boolean_type, st.undefined_type, 0x5, 777, 888)
	assert m1 == m2
	// Distinct extra fields must not collide
	m_diff_file := st.get_mapped_type_raw(checker.of_mapped, checker.GlobalSymbolId(hom_src),
		st.string_type, st.number_type, st.boolean_type, st.undefined_type, 0x5, 777, 889)
	assert m_diff_file != m1
	m_diff_hom := st.get_mapped_type_raw(checker.of_mapped, checker.GlobalSymbolId(st.number_type),
		st.string_type, st.number_type, st.boolean_type, st.undefined_type, 0x5, 777, 888)
	assert m_diff_hom != m1
	m_diff_name := st.get_mapped_type_raw(checker.of_mapped, checker.GlobalSymbolId(hom_src),
		st.string_type, st.number_type, st.boolean_type, st.null_type, 0x5, 777, 888)
	assert m_diff_name != m1

	md := st.get(m1)
	assert md.kind == .mapped
	assert md.has_extra()
	assert md.extra_id() != 0
	assert md.symbol_id() == checker.nil_global_symbol_id
	assert md.type0 == st.string_type
	assert md.type1 == st.number_type
	assert md.scalar0 == 0x5
	assert md.scalar1 == 777
	mex := st.type_extra_of(md)
	assert mex.type2 == st.boolean_type
	assert mex.type3 == st.undefined_type
	assert mex.scalar2 == 888
	assert mem.TypeId(mex.alias_sym) == hom_src
	assert st.type_alias_sym_of(md) == checker.GlobalSymbolId(hom_src)
}

fn test_p2_non_extra_kinds_layout() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(false, atoms)
	defer {
		st.free()
		atoms.free()
	}

	// Object alias_sym packed in type1, zero TypeExtra allocation
	obj := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_anonymous
		kind:         .object
		type1:        mem.TypeId(42)
	})
	od := st.get(obj)
	assert !od.has_extra()
	assert od.object_alias_sym() == checker.GlobalSymbolId(42)
	assert st.type_alias_sym_of(od) == checker.GlobalSymbolId(42)

	// Tuple min/fixed length packed in type1
	tup := st.create_tuple_type([
		checker.TupleElementInfo{
			flags:        checker.elem_required
			element_type: st.string_type
		},
		checker.TupleElementInfo{
			flags:        checker.elem_optional
			element_type: st.number_type
			is_optional:  true
		},
		checker.TupleElementInfo{
			flags:        checker.elem_rest
			element_type: st.boolean_type
			is_rest:      true
		},
	], true, mem.nil_type_id)
	td := st.get(tup)
	assert !td.has_extra()
	assert td.tuple_min_length() == 1
	assert td.tuple_fixed_length() == 2

	// Union & intersection member_mask packed in type1
	u := st.get_union_type_pair(st.string_type, st.number_type)
	ud := st.get(u)
	assert !ud.has_extra()
	assert ud.member_mask() == (checker.tf_string | checker.tf_number)

	ix := st.get_intersection_type_pair(st.string_type, st.empty_object_type)
	ixd := st.get(ix)
	assert !ixd.has_extra()
	assert ixd.member_mask() == (checker.tf_string | checker.tf_object)

	// Number literal f64 packed in scalar0/scalar1
	vals := [0.0, 1.0, -3.141592653589793, 1.7976931348623157e+100, -42.5]
	for v in vals {
		lt := st.get_number_literal_type(v, false)
		ld := st.get(lt)
		assert !ld.has_extra()
		assert ld.f64_val() == v
	}
	// Boolean literal scalar0 unchanged
	assert st.get(st.true_type).scalar0 == 1
	assert st.get(st.false_type).scalar0 == 0
	assert !st.get(st.true_type).has_extra()
	assert !st.get(st.false_type).has_extra()
}

struct ExtraRaceWorker {
	st        &checker.TypeStore
	worker_id int
	n         int
mut:
	cond_ids []mem.TypeId
	map_ids  []mem.TypeId
}

fn run_extra_race_worker(mut w ExtraRaceWorker) {
	mut st := unsafe { w.st }
	base := u32(w.worker_id * 10000 + 1)
	for i in 0 .. w.n {
		k := base + u32(i)
		c_id := st.alloc_conditional_type(st.string_type, st.number_type, st.boolean_type,
			st.null_type, k, k + 7)
		m_id := st.get_mapped_type_raw(checker.of_mapped, checker.GlobalSymbolId(st.empty_object_type),
			st.string_type, st.number_type, st.boolean_type, st.undefined_type, k & 0xf,
			k, k + 13)
		w.cond_ids << c_id
		w.map_ids << m_id
	}
	// Verify every allocation made by this worker immediately (concurrent with others writing/growing)
	for i in 0 .. w.n {
		k := base + u32(i)
		cd := st.get(w.cond_ids[i])
		assert cd.has_extra()
		assert cd.kind == .conditional
		assert cd.scalar0 == k
		assert cd.scalar1 == k + 7
		cex := st.type_extra_of(cd)
		assert cex.type2 == st.boolean_type
		assert cex.type3 == st.null_type

		md := st.get(w.map_ids[i])
		assert md.has_extra()
		assert md.kind == .mapped
		assert md.scalar0 == (k & 0xf)
		assert md.scalar1 == k
		mex := st.type_extra_of(md)
		assert mex.type2 == st.boolean_type
		assert mex.type3 == st.undefined_type
		assert mex.scalar2 == k + 13
		assert mem.TypeId(mex.alias_sym) == st.empty_object_type
	}
}

fn test_p2_concurrent_shared_type_extra_alloc() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(true, atoms)
	defer {
		st.free()
		atoms.free()
	}
	n_workers := 4
	per_worker := 1500 // 12,000 TypeExtra entries total -> forces multiple page/step commits
	mut workers := []&ExtraRaceWorker{cap: n_workers}
	mut threads := []thread{cap: n_workers}
	for wi in 0 .. n_workers {
		mut w := &ExtraRaceWorker{
			st:        st
			worker_id: wi
			n:         per_worker
			cond_ids:  []mem.TypeId{cap: per_worker}
			map_ids:   []mem.TypeId{cap: per_worker}
		}
		workers << w
		threads << spawn run_extra_race_worker(mut w)
	}
	threads.wait()
	assert st.type_extras.count() >= u32(1 + n_workers * per_worker * 2)
}
