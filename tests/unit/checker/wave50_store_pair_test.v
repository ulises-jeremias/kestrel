module checker_unit_test

import src.checker
import src.mem

fn test_w50_union_and_isect_pair_helpers_parity() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 250_000)

		t0 := st.alloc_raw_type(checker.TypeData{
			flags:        checker.tf_object
			object_flags: checker.of_contains_widening_type
			kind:         .object
		})
		t1 := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		tp := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})

		assert st.get_union_type_pair(t0, t0) == t0
		assert st.get_intersection_type_pair(t0, t0) == t0

		u_pair := st.get_union_type_pair(t0, t1)
		u_raw := st.get_union_type_raw([t0, t1], mem.nil_type_id)
		assert u_pair == u_raw
		assert st.get_union_type_pair(t0, t1) == u_pair
		assert (st.get(u_pair).object_flags & checker.of_contains_widening_type) != 0

		// Union containing a type_parameter must NOT mark free_tv==no_free (bit0==1)
		u_tp := st.get_union_type_pair(t0, tp)
		assert (st.get_tp_var_bits(u_tp) & 3) == 0

		i_raw := st.get_intersection_type_raw([t0, t1])
		i_pair := st.get_intersection_type_pair(t0, t1)
		assert i_pair == i_raw
		assert st.get_intersection_type_pair(t0, t1) == i_pair

		i_tp := st.get_intersection_type_pair(t0, tp)
		assert (st.get_tp_var_bits(i_tp) & 3) == 0

		st.free()
		atoms.free()
	}
}

fn w50_pair_race_worker(mut st checker.TypeStore, a mem.TypeId, b mem.TypeId, c mem.TypeId) (mem.TypeId, mem.TypeId) {
	mut u := mem.nil_type_id
	mut ix := mem.nil_type_id
	for round in 0 .. 100 {
		u1 := if (round & 1) == 0 {
			st.get_union_type_pair(a, b)
		} else {
			st.get_union_type_raw([a, b], mem.nil_type_id)
		}
		i1 := if (round & 1) == 0 {
			st.get_intersection_type_pair(b, c)
		} else {
			st.get_intersection_type_raw([b, c])
		}
		u = u1
		ix = i1
	}
	return u, ix
}

fn test_w50_union_and_isect_pair_concurrent_canonical() {
	mut atoms := mem.new_atom_table()
	mut st := checker.new_type_store_sized(true, atoms, 250_000)
	t0 := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})
	t1 := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})
	t2 := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})

	mut ths := []thread (mem.TypeId, mem.TypeId){cap: 8}
	for _ in 0 .. 8 {
		ths << spawn w50_pair_race_worker(mut st, t0, t1, t2)
	}
	u0, i0 := ths[0].wait()
	for ti in 1 .. 8 {
		ui, ii := ths[ti].wait()
		assert ui == u0
		assert ii == i0
	}
	st.free()
	atoms.free()
}

fn test_w50_alias_inst_multi_arg_lookup() {
	for is_shared in [false, true] {
		mut atoms := mem.new_atom_table()
		mut st := checker.new_type_store_sized(is_shared, atoms, 250_000)
		args := [st.string_type, st.number_type, st.boolean_type]
		sym := checker.GlobalSymbolId(42)
		key := u64(0x1234_5678_9abc_def0)
		assert st.lookup_alias_inst(key, sym, args) == none
		res := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		assert st.store_alias_inst(key, sym, args, res) == res
		assert st.lookup_alias_inst(key, sym, args) or { panic('missing alias inst') } == res
		other := [st.string_type, st.number_type, st.void_type]
		assert st.lookup_alias_inst(key, sym, other) == none
		st.free()
		atoms.free()
	}
}
