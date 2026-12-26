module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W38TestFile {
	name string
	src  string
}

fn w38_check_files(files []W38TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn test_wave38_simd_prop_lookup_across_slab_page_boundary() {
	atoms := mem.new_atom_table()
	mut st := checker.new_type_store(true, atoms)
	// Advance props slab near a 1024-item page boundary so a 32-prop slice spans 2 SlabPages (p_view == nil fallback).
	pad_atom := atoms.intern('pad')
	for i in 0 .. 1010 {
		pad_p := st.make_prop(pad_atom, checker.nil_global_symbol_id, st.number_type,
			mem.nil_type_id, 0, mem.FileId(1), mem.NodeId(i + 1))
		pad_tid := st.alloc_raw_type(checker.TypeData{
			flags: checker.tf_object
			kind:  .object
		})
		st.publish_members_raw(pad_tid, &pad_p, 1, unsafe { nil }, 0, unsafe { nil }, 0,
			unsafe { nil }, 0)
	}
	mut props := []checker.PropertyInfo{cap: 32}
	for i in 0 .. 32 {
		pa := atoms.intern('boundary_prop_${i}')
		props << st.make_prop(pa, checker.GlobalSymbolId(i + 1), st.string_type, mem.nil_type_id,
			0, mem.FileId(1), mem.NodeId(i + 2000))
	}
	tid := st.alloc_raw_type(checker.TypeData{
		flags: checker.tf_object
		kind:  .object
	})
	rm := st.publish_members(tid, props, [], [], [])
	assert rm.props_len == 32
	for i in 0 .. 32 {
		pa := atoms.intern('boundary_prop_${i}')
		found := st.find_property_in_members(rm, pa) or { panic('missing boundary_prop_${i}') }
		assert found.symbol == checker.GlobalSymbolId(i + 1)
		assert st.find_property_index_in_members(rm, pa) == i
	}
	assert st.find_property_in_members(rm, atoms.intern('missing_prop')) == none
	assert st.find_property_index_in_members(rm, atoms.intern('missing_prop')) == -1
	unsafe {
		props.free()
	}
	st.free()
	atoms.free()
}

fn test_wave38_fast_union_target_and_single_prop_parity() {
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	files := [
		W38TestFile{
			name: 'w38_union_a.ts'
			src:  '
export type Box<T> = { value: T };
export const okStr: string | number | undefined = "hello";
export const badBool: string | number | undefined = true;
export const b1: Box<string> = { value: "hi" };
export const b2: Box<string> = { value: 42 };
'
		},
		W38TestFile{
			name: 'w38_union_b.ts'
			src:  '
export type Status = "idle" | "busy" | "done";
export function accept(s: Status): void {}
accept("idle");
accept("oops");
'
		},
	]
	r_1t := w38_check_files(files, opts, .single_threaded, 1)
	r_fast := w38_check_files(files, opts, .fast, 4)
	assert r_1t.diagnostics.len == 3
	assert r_fast.diagnostics.len == r_1t.diagnostics.len
	for i in 0 .. r_1t.diagnostics.len {
		assert r_fast.diagnostics[i].code == r_1t.diagnostics[i].code
		assert r_fast.diagnostics[i].start == r_1t.diagnostics[i].start
	}
}
