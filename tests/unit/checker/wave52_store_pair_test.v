module checker_unit_test

import src.checker
import src.mem
import sync

fn test_w52_get_or_create_function_type_flags_and_tp_bits() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	for is_shared in [false, true] {
		mut st := checker.new_type_store_sized(is_shared, atoms, 100_000)

		sig_no_tv := st.signatures.alloc_one(checker.SignatureData{
			this_param_type:   st.string_type
			resolved_ret_type: st.number_type
		})
		tp := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_type_parameter
			kind:  .type_parameter
		})
		sig_with_tv := st.signatures.alloc_one(checker.SignatureData{
			resolved_ret_type: tp
		})

		fn_anon1 := st.get_or_create_function_type(sig_no_tv, checker.of_anonymous)
		fn_anon2 := st.get_or_create_function_type(sig_no_tv, checker.of_anonymous)
		assert fn_anon1 != mem.nil_type_id
		assert fn_anon1 == fn_anon2
		assert (st.get_tp_var_bits(fn_anon1) & 5) == 5

		fn_inst1 := st.get_or_create_function_type(sig_no_tv, checker.of_anonymous | checker.of_instantiated)
		fn_inst2 := st.get_or_create_function_type(sig_no_tv, checker.of_anonymous | checker.of_instantiated)
		assert fn_inst1 != mem.nil_type_id
		assert fn_inst1 != fn_anon1
		assert fn_inst1 == fn_inst2
		assert (st.get_tp_var_bits(fn_inst1) & 5) == 5

		fn_ex1 := st.get_or_create_function_type(sig_no_tv, checker.of_none)
		fn_ex2 := st.get_or_create_function_type(sig_no_tv, checker.of_none)
		assert fn_ex1 != mem.nil_type_id
		assert fn_ex1 == fn_ex2
		assert fn_ex1 != fn_anon1

		fn_tv := st.get_or_create_function_type(sig_with_tv, checker.of_anonymous)
		assert fn_tv != mem.nil_type_id
		assert (st.get_tp_var_bits(fn_tv) & 3) != 1

		assert st.get_or_create_function_type(mem.nil_signature_id, checker.of_anonymous) == st.empty_object_type
		st.free()
	}
}

fn w52_fn_type_worker(mut st checker.TypeStore, sigs &[]mem.SignatureId, out &[]mem.TypeId, tid int, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	for i in 0 .. sigs.len {
		sid := unsafe { (*sigs)[i] }
		flags := if (i & 1) == 0 {
			checker.of_anonymous
		} else {
			checker.of_anonymous | checker.of_instantiated
		}
		ty := st.get_or_create_function_type(sid, flags)
		if tid == 0 {
			unsafe {
				(*out)[i] = ty
			}
		}
	}
}

fn test_w52_get_or_create_function_type_concurrent_and_shared_growth() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 100_000)
	defer {
		st.free()
	}
	mut sigs := []mem.SignatureId{}
	for i in 0 .. 128 {
		ret := if (i & 1) == 0 { st.string_type } else { st.number_type }
		sigs << st.signatures.alloc_one(checker.SignatureData{
			resolved_ret_type: ret
		})
	}
	mut expected := []mem.TypeId{len: sigs.len}
	mut wg := sync.new_waitgroup()
	wg.add(8)
	for t in 0 .. 8 {
		spawn w52_fn_type_worker(mut st, &sigs, &expected, t, mut wg)
	}
	wg.wait()
	for i, sid in sigs {
		flags := if (i & 1) == 0 {
			checker.of_anonymous
		} else {
			checker.of_anonymous | checker.of_instantiated
		}
		assert st.get_or_create_function_type(sid, flags) == expected[i]
	}

	// Verify SharedPairMap multi-gen growth & hoisted lookup across shards
	mut spm := mem.new_shared_pair_map_with_cap(16)
	defer {
		spm.free()
	}
	for k in u64(1) .. u64(4000) {
		val := u32(k * 7 + 3)
		assert spm.insert_or_get(k, val) == val
	}
	for k in u64(1) .. u64(4000) {
		assert spm.get(k) or { u32(0) } == u32(k * 7 + 3)
	}
	unsafe {
		sigs.free()
		expected.free()
	}
}
