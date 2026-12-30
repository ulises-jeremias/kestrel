module main

import os
import strings
import src.ast
import src.binder
import src.cli
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn test_b4c_bound_file_size_and_unmanaged_maps_contract() {
	// Dropping 10x FlatMapU32 (640 B) shrinks BoundFile from 2048 B to 1408 B while keeping u_* contracts
	bf_sz := sizeof(binder.BoundFile)
	assert bf_sz <= 1440, 'BoundFile size unexpectedly large: ${bf_sz}'

	// Bare BoundFile{} must safely support all u_* read/write/free operations
	mut bare := binder.BoundFile{}
	assert bare.symbol_of(mem.NodeId(5)) == mem.nil_symbol_id
	assert bare.local_symbol_of(mem.NodeId(5)) == mem.nil_symbol_id
	assert bare.locals_of(mem.NodeId(5)) == binder.nil_symbol_table_id
	assert bare.next_container_of(mem.NodeId(5)) == mem.nil_node_id
	assert bare.flow_of(mem.NodeId(5)) == mem.nil_flow_id
	assert bare.end_flow_of(mem.NodeId(5)) == mem.nil_flow_id
	assert bare.return_flow_of(mem.NodeId(5)) == mem.nil_flow_id
	assert bare.fallthrough_flow_of(mem.NodeId(5)) == mem.nil_flow_id
	assert bare.node_flags_of(mem.NodeId(5)) == ast.nf_none

	bare.set_symbol(mem.NodeId(5), mem.SymbolId(11))
	bare.set_local_symbol(mem.NodeId(5), mem.SymbolId(12))
	bare.set_locals(mem.NodeId(5), binder.SymbolTableId(13))
	bare.set_next_container(mem.NodeId(5), mem.NodeId(14))
	bare.set_flow(mem.NodeId(5), mem.FlowId(15))
	bare.set_end_flow(mem.NodeId(5), mem.FlowId(16))
	bare.set_return_flow(mem.NodeId(5), mem.FlowId(17))
	bare.set_fallthrough_flow(mem.NodeId(5), mem.FlowId(18))
	bare.add_flags(mem.NodeId(5), ast.nf_export_context)

	assert bare.symbol_of(mem.NodeId(5)) == mem.SymbolId(11)
	assert bare.local_symbol_of(mem.NodeId(5)) == mem.SymbolId(12)
	assert bare.locals_of(mem.NodeId(5)) == binder.SymbolTableId(13)
	assert bare.next_container_of(mem.NodeId(5)) == mem.NodeId(14)
	assert bare.flow_of(mem.NodeId(5)) == mem.FlowId(15)
	assert bare.end_flow_of(mem.NodeId(5)) == mem.FlowId(16)
	assert bare.return_flow_of(mem.NodeId(5)) == mem.FlowId(17)
	assert bare.fallthrough_flow_of(mem.NodeId(5)) == mem.FlowId(18)

	bare.delete_flow(mem.NodeId(5))
	assert bare.flow_of(mem.NodeId(5)) == mem.nil_flow_id
	bare.free_flows_after_check()
	bare.free_post_merge_tables()
	bare.free()
	bare.free()
}

fn test_b4c_tsconfig_extends_missing_json_vs_extensionless_and_ts2688_chain() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_b4c_cfg_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. Missing .json extends -> TS5083 (Cannot read file) + proceeds to semantic check (TS2322)
	d1 := os.join_path(tmp, 'missing_json')
	os.mkdir_all(d1) or { panic(err) }
	os.write_file(os.join_path(d1, 'tsconfig.json'), '{"extends":"../../missing.base.json","compilerOptions":{"strict":true}}') or {
		panic(err)
	}
	os.write_file(os.join_path(d1, 'a.ts'), 'export const bad: number = "nope";\n') or {
		panic(err)
	}

	mut out1 := strings.new_builder(2048)
	mut p1 := &out1
	osfs := fs.new_os_fs_with_case(true)
	rc1 := cli.run_with_io(['kestrel', '-p', d1, '--noEmit', '--pretty', 'false'], d1,
		osfs, cli.CliIo{
			out_fn: fn [mut p1] (s string) {
				p1.write_string(s)
			}
			err_fn: fn (s string) {}
			is_tty: false
		})
	s1 := unsafe { out1.str_and_free() }
	assert rc1 == 2
	assert s1.contains('error TS5083: Cannot read file')
	assert s1.contains('missing.base.json')
	assert s1.contains('TS2322')

	// 2. Missing extensionless extends -> TS6053 on tsconfig.json + proceeds to semantic check (TS2322)
	d2 := os.join_path(tmp, 'missing_noext')
	os.mkdir_all(d2) or { panic(err) }
	os.write_file(os.join_path(d2, 'tsconfig.json'), '{"extends":"./missing-base","compilerOptions":{"strict":true}}') or {
		panic(err)
	}
	os.write_file(os.join_path(d2, 'a.ts'), 'export const bad: number = "nope";\n') or {
		panic(err)
	}

	mut out2 := strings.new_builder(2048)
	mut p2 := &out2
	rc2 := cli.run_with_io(['kestrel', '-p', d2, '--noEmit', '--pretty', 'false'], d2,
		osfs, cli.CliIo{
			out_fn: fn [mut p2] (s string) {
				p2.write_string(s)
			}
			err_fn: fn (s string) {}
			is_tty: false
		})
	s2 := unsafe { out2.str_and_free() }
	assert rc2 == 2
	assert s2.contains('tsconfig.json(1,12): error TS6053:')
	assert s2.contains('TS2322')

	// 3. Missing .json extends + explicit types: ["node"] (unavailable) -> TS2688 with 1430/1417 chain before TS5083, skips semantic check
	d3 := os.join_path(tmp, 'missing_json_and_types')
	os.mkdir_all(d3) or { panic(err) }
	os.write_file(os.join_path(d3, 'tsconfig.json'), '{"extends":"../../missing.base.json","compilerOptions":{"types":["node"]}}') or {
		panic(err)
	}
	os.write_file(os.join_path(d3, 'a.ts'), 'export const bad: number = "nope";\n') or {
		panic(err)
	}

	mut out3 := strings.new_builder(2048)
	mut p3 := &out3
	rc3 := cli.run_with_io(['kestrel', '-p', d3, '--noEmit', '--pretty', 'false'], d3,
		osfs, cli.CliIo{
			out_fn: fn [mut p3] (s string) {
				p3.write_string(s)
			}
			err_fn: fn (s string) {}
			is_tty: false
		})
	s3 := unsafe { out3.str_and_free() }
	assert rc3 == 2
	expected_prefix := "error TS2688: Cannot find type definition file for 'node'.\n  The file is in the program because:\n    Entry point of type library 'node' specified in compilerOptions\nerror TS5083: Cannot read file"
	assert s3.contains(expected_prefix), 'unexpected output:\n${s3}'
	assert !s3.contains('TS2322')
}

fn test_b4c_klib_snapshot_roundtrip_without_node_to_fields() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_b4c_klib_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	dts_src := 'export declare function foo(x: number): string;\nexport declare const bar: number;\n'
	dts_path := os.join_path(tmp, 'lib.b4c.d.ts')
	os.write_file(dts_path, dts_src) or { panic(err) }

	mut store := program.new_lib_snapshot_store(os.join_path(tmp, 'cache'))
	mut parse_atoms := mem.new_preseeded_atom_table()
	defer {
		parse_atoms.free()
	}
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: dts_path
		path:      dts_path
	}, dts_src, .ts, parse_atoms, unsafe { nil })
	mut bf := binder.BoundFile{}
	binder.bind_source_file_into(mut bf, &sf, tsmod.CompilerOptions{})
	store.save_snapshot('lib.b4c.d.ts', dts_src, 0, &sf, &bf)
	bf.free()
	sf.free()

	mut inst_atoms := mem.new_preseeded_atom_table()
	defer {
		inst_atoms.free()
	}
	if sf2, bf2 := store.try_instantiate('lib.b4c.d.ts', dts_path, dts_path, dts_src,
		0, inst_atoms, 1) {
		assert bf2.locals_of(sf2.root) != binder.nil_symbol_table_id
		assert bf2.lookup_local(sf2.root, 'foo') != mem.nil_symbol_id
		assert bf2.lookup_local(sf2.root, 'bar') != mem.nil_symbol_id
		mut bf2_mut := unsafe { bf2 }
		mut sf2_mut := unsafe { sf2 }
		bf2_mut.free()
		sf2_mut.free()
	} else {
		assert false, 'expected klib snapshot hit'
	}
}
