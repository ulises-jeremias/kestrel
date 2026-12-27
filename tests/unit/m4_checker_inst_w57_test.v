module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W57InstFile {
	name string
	src  string
}

fn w57_inst_check_files(files []W57InstFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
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
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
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

fn w57_inst_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	return out
}

fn test_w57_infer_conditional_extra_u8_flag_and_tr_1to3() {
	src := '
		interface Box<A, B = string, C = boolean> { a: A; b: B; c: C; }
		type UnwrapBox<T> = T extends Box<infer X, infer Y, infer Z> ? [X, Y, Z] : never;
		type Tail<T> = T extends [any, ...infer Rest] ? Rest : never;
		type MapBox<T> = T extends Box<infer U, any, any> ? Box<U, number, boolean> : never;

		const ok1: UnwrapBox<Box<number>> = [1, "hi", true];
		const ok2: Tail<[number, string, boolean]> = ["a", false];
		const ok3: MapBox<Box<boolean>> = { a: true, b: 42, c: false };
		const bad: UnwrapBox<Box<number>> = ["wrong", "hi", true];
	'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_single := w57_inst_check_files([W57InstFile{'a.ts', src}], opts, .single_threaded,
		1)
	res_fast := w57_inst_check_files([W57InstFile{'a.ts', src}], opts, .fast, 2)
	assert w57_inst_diag_codes(res_single) == [2322]
	assert w57_inst_diag_codes(res_fast) == [2322]
}

fn test_w57_facts_in_work_spin_and_cleanup() {
	mut fw := checker.new_facts_in_work()
	w1 := u64(1) << 40
	w2 := u64(2) << 40
	assert fw.begin(42, w1, unsafe { nil })
	t := spawn fn (mut f checker.FactsInWork, wid u64) bool {
		return f.begin(42, wid, unsafe { nil })
	}(mut fw, w2)
	fw.end(42, false)
	claimed2 := t.wait()
	if claimed2 {
		fw.end(42, false)
	}
	fw.leave(w1)
	fw.leave(w2)
	fw.free()
	unsafe {
		free(fw)
	}
}
