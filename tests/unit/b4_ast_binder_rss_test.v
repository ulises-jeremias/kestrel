module main

import os
import src.ast
import src.binder
import src.cli
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program
import strings

fn make_mem_fs_b4(files map[string]string) fs.VFS {
	disk := fs.new_os_fs_with_case(true)
	mut ofs := fs.new_overlay_fs(disk, '/proj')
	for path, content in files {
		ofs.set_overlay(path, content, 1)
	}
	return fs.VFS(ofs)
}

fn test_b4_dts_unconditional_flow_drop_regardless_of_skip_lib_check() {
	mfs := make_mem_fs_b4({
		'/proj/types.d.ts': 'export interface Item { id: number; name: string; }\nexport declare function makeItem(id: number): Item;\nexport declare class Box<T> { value: T; constructor(v: T); }\n'
		'/proj/app.ts':     'import { Item, makeItem, Box } from "./types";\nconst it: Item = makeItem(1);\nconst bad: string = it.id;\nconst b = new Box(it);\nexport { it, bad, b };\n'
	})
	for skip_lc in [tsmod.Tristate.ts_false, tsmod.Tristate.ts_true] {
		for no_em in [tsmod.Tristate.ts_false, tsmod.Tristate.ts_true] {
			mut opts := tsmod.CompilerOptions{
				target:         .es2022
				module:         .commonjs
				strict:         .ts_true
				no_lib:         .ts_true
				skip_lib_check: skip_lc
				no_emit:        no_em
				pretty:         .ts_false
			}
			mut prog := program.create_program(program.ProgramOptions{
				root_names:  ['/proj/app.ts']
				current_dir: '/proj'
				fsys:        mfs
				options:     opts
			})
			mut found_dts := false
			for i, sf in prog.files {
				if sf.is_declaration_file {
					found_dts = true
					bf := prog.bound_files[i]
					assert !isnil(bf)
					assert bf.flows.nodes.len == 0
					assert bf.flows.list_buf.len == 0
					assert bf.u_flow.count() == 0
					assert bf.assignments.len == 0
					assert bf.js_doc_throws.len == 0
					assert bf.private_name_classes.len == 0
				}
			}
			assert found_dts
			diags := prog.check_and_emit(false)
			mut saw_2322 := false
			for d in diags {
				if d.code == 2322 {
					saw_2322 = true
				}
			}
			assert saw_2322
			prog.free()
		}
	}
}

fn test_b4_flow_pool_bound_file_ast_tree_freeze_and_free() {
	src := '
export class C {
	#x: number = 1;
	method(v: string | number): number {
		let out = 0;
		if (typeof v === "string") {
			out = v.length;
		} else {
			out = v + this.#x;
		}
		return out;
	}
}
'
	mut atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/proj/c.ts'
		path:      '/proj/c.ts'
	}, src, .ts, atoms, unsafe { nil })
	sf.freeze()
	mut bf := binder.bind_source_file(&sf, tsmod.CompilerOptions{})
	assert bf.flows.nodes.len > 0
	bf.freeze()
	bf.free_flows_after_check()
	assert bf.flows.nodes.len == 0
	assert bf.flows.list_buf.len == 0
	assert bf.u_flow.count() == 0
	assert bf.u_end_flow.count() == 0
	assert bf.u_ret_flow.count() == 0
	assert bf.u_fall_flow.count() == 0
	assert bf.u_add_flags.count() == 0
	assert bf.u_clr_flags.count() == 0
	bf.free()
	bf.free()
	sf.free()
	sf.free()
	atoms.free()
}

fn test_b4_cli_missing_extends_ts5083_continues_to_file_check() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_b4_ts5083_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.mkdir_all(tmp) or { panic(err) }
	os.write_file(os.join_path(tmp, 'tsconfig.json'), '{"extends":"./does-not-exist.json","compilerOptions":{"strict":true}}') or {
		panic(err)
	}
	os.write_file(os.join_path(tmp, 'bad.ts'), 'const broken: number = "not-a-number";\nexport { broken };\n') or {
		panic(err)
	}

	mut out_buf := strings.new_builder(4096)
	mut err_buf := strings.new_builder(1024)
	mut out_ptr := &out_buf
	mut err_ptr := &err_buf
	osfs := fs.new_os_fs_with_case(true)
	io := cli.CliIo{
		out_fn: fn [mut out_ptr] (s string) {
			out_ptr.write_string(s)
		}
		err_fn: fn [mut err_ptr] (s string) {
			err_ptr.write_string(s)
		}
		is_tty: false
	}
	rc := cli.run_with_io(['kestrel', '-p', tmp, '--noEmit', '--pretty', 'false'], tmp,
		osfs, io)
	out_str := unsafe { out_buf.str_and_free() }
	err_str := unsafe { err_buf.str_and_free() }
	assert rc != 0
	assert out_str.contains('error TS5083:')
	assert out_str.contains('TS2322')
	assert err_str == ''
}

fn test_b4_no_check_and_fast_program_parity() {
	mfs := make_mem_fs_b4({
		'/proj/a.d.ts': 'export declare const A: number;\n'
		'/proj/b.ts':   'import { A } from "./a";\nexport const B: number = A + 1;\nexport const C: string = A;\n'
	})
	mut opts_nc := tsmod.CompilerOptions{
		target:   .es2022
		module:   .commonjs
		no_lib:   .ts_true
		no_check: .ts_true
		no_emit:  .ts_true
	}
	mut prog_nc := program.create_program(program.ProgramOptions{
		root_names:  ['/proj/b.ts']
		current_dir: '/proj'
		fsys:        mfs
		options:     opts_nc
	})
	diags_nc := prog_nc.check_and_emit(false)
	assert diags_nc.len == 0
	prog_nc.free()

	mut opts_fc := tsmod.CompilerOptions{
		target:  .es2022
		module:  .commonjs
		strict:  .ts_true
		no_lib:  .ts_true
		no_emit: .ts_true
		fast:    .ts_true
	}
	mut prog_fc := program.create_program(program.ProgramOptions{
		root_names:  ['/proj/b.ts']
		current_dir: '/proj'
		fsys:        mfs
		options:     opts_fc
	})
	diags_fc := prog_fc.check_and_emit(false)
	assert diags_fc.len == 1
	assert diags_fc[0].code == 2322
	prog_fc.free()
}
