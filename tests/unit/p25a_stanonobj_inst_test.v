module main

import os
import src.checker
import src.diag
import src.fs
import src.mem
import src.module as tsmod
import src.program
import time

fn p25a_run(files map[string]string, opts tsmod.CompilerOptions, single bool) []diag.Diagnostic {
	tmp := os.join_path(os.temp_dir(), 'kestrel_p25a_unit_${os.getpid()}_${single}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut roots := []string{}
	for name, content in files {
		p := os.join_path(tmp, name)
		os.mkdir_all(os.dir(p)) or { panic(err) }
		os.write_file(p, content) or { panic(err) }
		roots << p
	}
	mut o := opts
	if single {
		o.single_threaded = .ts_true
	} else {
		o.fast = .ts_true
	}
	osfs := fs.new_os_fs_with_case(true)
	lib_dir := os.join_path(os.getwd(), 'lib')
	mut prog := program.create_program(program.ProgramOptions{
		root_names:  roots
		options:     o
		fsys:        osfs
		current_dir: tmp
		lib_dir:     lib_dir
	})
	diags := prog.check_and_emit(true)
	prog.free()
	return diags
}

fn test_p25a_st_anon_obj_map_dedup_and_flags() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(false, atoms, 1024)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	assert !st.shared
	name_a := atoms.intern('a')
	name_b := atoms.intern('b')
	props1 := [
		checker.PropertyInfo{
			name_atom: name_a
			prop_type: st.string_type
		},
		checker.PropertyInfo{
			name_atom: name_b
			prop_type: st.number_type
		},
	]
	props2 := [
		checker.PropertyInfo{
			name_atom: name_a
			prop_type: st.number_type
		},
	]
	base_flags := checker.of_anonymous | checker.of_members_resolved
	fresh_flags := base_flags | checker.of_fresh_literal
	tid1, c1 := unsafe {
		st.get_or_create_anon_obj_raw(base_flags, &props1[0], props1.len, &mem.SignatureId(nil),
			0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	tid2, c2 := unsafe {
		st.get_or_create_anon_obj_raw(base_flags, &props1[0], props1.len, &mem.SignatureId(nil),
			0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	assert c1
	assert !c2
	assert tid1 == tid2

	tid_fresh, c_fresh := unsafe {
		st.get_or_create_anon_obj_raw(fresh_flags, &props1[0], props1.len, &mem.SignatureId(nil),
			0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	tid_fresh2, c_fresh2 := unsafe {
		st.get_or_create_anon_obj_raw(fresh_flags, &props1[0], props1.len, &mem.SignatureId(nil),
			0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	assert c_fresh
	assert !c_fresh2
	assert tid_fresh != tid1
	assert tid_fresh == tid_fresh2

	tid_other, c_other := unsafe {
		st.get_or_create_anon_obj_raw(base_flags, &props2[0], props2.len, &mem.SignatureId(nil),
			0, &mem.SignatureId(nil), 0, &checker.IndexInfo(nil), 0)
	}
	assert c_other
	assert tid_other != tid1
	assert tid_other != tid_fresh
}

fn test_p25a_st_vs_fast_anon_obj_freshness_and_generic_sig_parity() {
	opts := tsmod.CompilerOptions{
		target:                 .es2022
		strict:                 .ts_true
		no_emit:                .ts_true
		pretty:                 .ts_false
		skip_default_lib_check: .ts_true
	}
	files := {
		'a.ts': '
type Box<T> = { value: T; tag: string };
function makeBox<T>(v: T): Box<T> { return { value: v, tag: "ok" }; }
function takeExact(x: { a: number }): number { return x.a; }
export const b1: Box<number> = makeBox(1);
export const b2: Box<number> = makeBox(2);
export const b3: Box<string> = makeBox("hi");
export const ok1: number = takeExact({ a: 1 });
export const bad1: number = takeExact({ a: 1, extra: 2 });
const nonFresh = { a: 1, extra: 2 };
export const ok2: number = takeExact(nonFresh);
export const bad2: string = b1.value;
export const fn1 = <U>(x: { k: U }, y: number): { k: U; n: number } => ({ k: x.k, n: y });
export const r1: { k: string; n: number } = fn1({ k: "x" }, 1);
export const r2: { k: number; n: number } = fn1({ k: "x" }, 1);
'
	}
	st_diags := p25a_run(files, opts, true)
	fast_diags := p25a_run(files, opts, false)
	assert st_diags.len >= 3, 'expected freshness and assignability errors: ${st_diags}'
	assert st_diags.len == fast_diags.len, 'ST=${st_diags.len} FAST=${fast_diags.len}\nST=${st_diags}\nFAST=${fast_diags}'
	mut st_msgs := st_diags.map('${it.code}:${it.message}')
	mut fast_msgs := fast_diags.map('${it.code}:${it.message}')
	st_msgs.sort()
	fast_msgs.sort()
	assert st_msgs == fast_msgs, 'ST vs FAST mismatch:\nST=${st_msgs}\nFAST=${fast_msgs}'
}

struct P25aRaceArgs {
mut:
	st   &checker.TypeStore = unsafe { nil }
	stop &u64               = unsafe { nil }
}

fn p25a_race_writer(args &P25aRaceArgs, id int) {
	mut st := unsafe { args.st }
	for i in 0 .. 200 {
		if id % 2 == 0 {
			_ = st.get_string_mapping_type_raw(.uppercase, st.string_type)
			_ = st.get_substitution_type_raw(st.string_type, st.number_type)
		} else {
			_ = st.get_string_literal_type('k_${id}_${i}', true)
			_ = st.get_string_mapping_type_raw(.lowercase, st.string_type)
		}
		if i % 16 == 0 {
			time.sleep(100 * time.microsecond)
		}
	}
}

fn p25a_race_reclaimer(args &P25aRaceArgs) {
	mut st := unsafe { args.st }
	for mem.atomic_load_acq_u64(args.stop) == 0 {
		st.reclaim_retired()
	}
	st.reclaim_retired()
}

fn test_p25a_reclaim_retired_lazy_slots_race() {
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 16_384)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	mut stop := u64(0)
	args := &P25aRaceArgs{
		st:   st
		stop: &stop
	}
	defer {
		unsafe {
			free(args)
		}
	}
	rec := spawn p25a_race_reclaimer(args)
	mut writers := []thread{}
	for i in 0 .. 4 {
		writers << spawn p25a_race_writer(args, i)
	}
	for w in writers {
		w.wait()
	}
	mem.atomic_store_rel_u64(&stop, 1)
	rec.wait()
}
