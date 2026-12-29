module main

import os
import src.ast
import src.binder
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn test_w67_bound_file_atom_bloom_4096_and_free_unmanaged() {
	// 1. Medium file (40 symbols -> 256B bloom) and large file (1200 symbols -> 512B bloom)
	for count in [40, 1200] {
		mut parts := []string{cap: count + 2}
		for i in 0 .. count {
			parts << 'export const w67_sym_${i}: number = ${i};'
		}
		src := parts.join('\n') + '\n'
		mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
			file_name: '/w67/bloom_${count}.ts'
			path:      '/w67/bloom_${count}.ts'
		}, src, .ts)
		mut bf := binder.BoundFile{}
		binder.bind_source_file_into(mut bf, &sf, tsmod.CompilerOptions{})
		assert bf.symbols.items.len >= count
		assert !isnil(bf.atom_bloom_ptr)
		expected_mask := if bf.symbols.items.len <= 512 { u32(2047) } else { u32(4095) }
		assert bf.atom_bloom_mask == expected_mask

		for si in 1 .. bf.symbols.items.len {
			a := bf.symbols.items[si].name_atom
			if a != mem.empty_atom_id {
				assert bf.may_contain_atom(a)
			}
		}
		absent_atom := sf.tree.atoms.intern('__definitely_absent_w67_identifier_xyz__')
		_ = bf.may_contain_atom(absent_atom)
		bf.free_unmanaged()
		assert isnil(bf.atom_bloom_ptr)
		assert bf.atom_bloom_mask == 0
		assert bf.may_contain_atom(absent_atom)
		bf.free_unmanaged()
		bf.free()
		sf.free()
	}

	// 2. >4096 symbols disables per-file bloom cleanly without leaking
	mut big_parts := []string{cap: 4150}
	for i in 0 .. 4120 {
		big_parts << 'export const big_s_${i} = ${i};'
	}
	big_src := big_parts.join('\n') + '\n'
	mut sf_big := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: '/w67/bloom_big.ts'
		path:      '/w67/bloom_big.ts'
	}, big_src, .ts)
	mut bf_big := binder.BoundFile{}
	binder.bind_source_file_into(mut bf_big, &sf_big, tsmod.CompilerOptions{})
	assert bf_big.symbols.items.len > 4096
	assert isnil(bf_big.atom_bloom_ptr)
	bf_big.free_unmanaged()
	bf_big.free()
	sf_big.free()
}

fn test_w67_binder_fast_walk_shapes_and_non_token_paths() {
	src := '
import { Foo, Bar } from "./mod";
type U = string | number;
type R = Array<Foo>;
export function run<T>(obj: { a: number }, arr: [number, string]): U {
  let x = 1;
  x += obj.a;
  const fnVal = (p: number) => p + arr[0];
  return fnVal(x);
}
export class Box {
  value: number = 1;
  get item(): number { return this.value; }
}
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: '/w67/walk.ts'
		path:      '/w67/walk.ts'
	}, src, .ts)
	mut bf := binder.BoundFile{}
	binder.bind_source_file_into(mut bf, &sf, tsmod.CompilerOptions{})
	assert bf.bind_diagnostics.len == 0
	assert bf.assignments.len >= 1
	run_atom := sf.tree.atoms.intern('run')
	box_atom := sf.tree.atoms.intern('Box')
	assert bf.symbol_tables.get(bf.locals, run_atom) != mem.nil_symbol_id
	assert bf.symbol_tables.get(bf.locals, box_atom) != mem.nil_symbol_id
	bf.free_unmanaged()
	bf.free()
	sf.free()
}

fn test_w67_error_range_cleared_tsx_no_reopen() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w67_tsx_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	file_path := os.join_path(tmp, 'comp.tsx')
	src := 'import { A, B } from "./m";\nexport function C<T>(props: { a: number }) {\n  return <div badAttr={123} />;\n}\n'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_path
		path:      file_path
	}, src, .tsx)
	// Deliberately do NOT write file_path to disk: fast AST paths for jsx_attribute,
	// named_imports, and type_parameter must resolve without re-opening on disk!
	stmts := sf.tree.list_slice(sf.tree.statements_of(sf.root))
	assert stmts.len == 2
	imp_clause := sf.tree.get_node_field_row(stmts[0], &ast.slot_import_clause)
	imp_node := sf.tree.get_node_field_row(imp_clause, &ast.slot_named_bindings)
	tparams := sf.tree.get_list_field_row(stmts[1], &ast.slot_type_parameters)
	tp_node := sf.tree.list_at(tparams, 0)
	fn_body := sf.tree.get_node_field_row(stmts[1], &ast.slot_body)
	ret_stmt := sf.tree.list_slice(sf.tree.statements_of(fn_body))[0]
	jsx_el := sf.tree.get_node_field_row(ret_stmt, &ast.slot_expression)
	jsx_attrs := sf.tree.get_node_field_row(jsx_el, &ast.slot_attributes)
	attr_node := sf.tree.list_at(sf.tree.get_list_field_row(jsx_attrs, &ast.slot_properties),
		0)
	assert sf.kind(attr_node) == .jsx_attribute
	assert sf.kind(imp_node) == .named_imports
	assert sf.kind(tp_node) == .type_parameter

	mut mem_cache := binder.ErrorTextCache{}
	r_attr_exp := binder.get_error_range_for_node_cached(&sf, attr_node, mut mem_cache)
	r_imp_exp := binder.get_error_range_for_node_cached(&sf, imp_node, mut mem_cache)
	r_tp_exp := binder.get_error_range_for_node_cached(&sf, tp_node, mut mem_cache)
	mem_cache.free()

	sf.text_len_cached = u32(src.len)
	sf.text = ''
	mut cleared_cache := binder.ErrorTextCache{}
	r_attr_got := binder.get_error_range_for_node_cached(&sf, attr_node, mut cleared_cache)
	r_imp_got := binder.get_error_range_for_node_cached(&sf, imp_node, mut cleared_cache)
	r_tp_got := binder.get_error_range_for_node_cached(&sf, tp_node, mut cleared_cache)
	assert r_attr_got == r_attr_exp
	assert r_imp_got == r_imp_exp
	assert r_tp_got == r_tp_exp
	assert cleared_cache.win_len == 0
	assert cleared_cache.text == ''
	cleared_cache.free()
	sf.free()
}

fn test_w67_sharded_vfs_type_directives_package_json_cache() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w67_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	types_dir := os.join_path(tmp, 'node_modules', '@types', 'foo')
	os.mkdir_all(types_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(os.join_path(types_dir, 'package.json'), '{"name":"@types/foo","types":"index.d.ts"}') or {
		panic(err)
	}
	os.write_file(os.join_path(types_dir, 'index.d.ts'), 'declare const foo: number;\n') or {
		panic(err)
	}

	mut os_fs := fs.new_os_fs()
	mut vfs := program.new_sharded_dir_cache(os_fs)
	opts := tsmod.CompilerOptions{
		types: ['*']
	}
	mut resolver := tsmod.new_module_resolver(vfs, tmp, opts)
	names := resolver.get_automatic_type_directive_names(&opts, tmp)
	assert 'foo' in names
	if entry := resolver.package_json_cache.get_by_dir(types_dir) {
		assert entry.exists()
	} else {
		assert false
	}
	assert vfs.directory_exists(types_dir)
	assert vfs.file_exists(os.join_path(types_dir, 'index.d.ts'))
	assert !vfs.file_exists(os.join_path(types_dir, 'missing.d.ts'))
	resolver.free()
}
