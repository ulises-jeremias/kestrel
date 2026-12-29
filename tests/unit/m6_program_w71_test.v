module main

import os
import src.ast
import src.binder
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn test_w71_shared_node_modules_package_json_across_symlink_aliases() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w71_pj_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	real_pkg := os.join_path(tmp, 'node_modules', '.pnpm', 'w71-pkg@1.0.0', 'node_modules',
		'w71-pkg')
	real_dist := os.join_path(real_pkg, 'dist')
	real_types := os.join_path(tmp, 'node_modules', '.pnpm', '@types+w71dep@1.0.0', 'node_modules',
		'@types', 'w71dep')
	ws1_nm := os.join_path(tmp, 'ws', 'pkg1', 'node_modules')
	ws2_nm := os.join_path(tmp, 'ws', 'pkg2', 'node_modules')
	ws1_at := os.join_path(tmp, 'node_modules', '@types')
	os.mkdir_all(real_dist) or { panic(err) }
	os.mkdir_all(real_types) or { panic(err) }
	os.mkdir_all(ws1_nm) or { panic(err) }
	os.mkdir_all(ws2_nm) or { panic(err) }
	os.mkdir_all(ws1_at) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	os.write_file(os.join_path(real_pkg, 'package.json'), '{"name":"w71-pkg","version":"1.0.0","type":"module","exports":{".":{"types":"./dist/index.d.ts"}}}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(real_dist, 'index.d.ts'), 'export declare const w71Val: number;\n') or {
		panic(err)
	}
	os.write_file(os.join_path(real_types, 'package.json'), '{"name":"@types/w71dep","version":"1.0.0","types":"./index.d.ts"}\n') or {
		panic(err)
	}
	os.write_file(os.join_path(real_types, 'index.d.ts'), 'export declare const w71Dep: string;\n') or {
		panic(err)
	}

	link1 := os.join_path(ws1_nm, 'w71-pkg')
	link2 := os.join_path(ws2_nm, 'w71-pkg')
	link_types := os.join_path(ws1_at, 'w71dep')
	$if linux {
		os.symlink(real_pkg, link1) or { panic(err) }
		os.symlink(real_pkg, link2) or { panic(err) }
		os.symlink(real_types, link_types) or { panic(err) }
	}

	f1 := os.join_path(tmp, 'ws', 'pkg1', 'a.ts')
	f2 := os.join_path(tmp, 'ws', 'pkg2', 'b.ts')
	os.write_file(f1, 'import { w71Val } from "w71-pkg";\nexport const a = w71Val;\n') or {
		panic(err)
	}
	os.write_file(f2, 'import { w71Val } from "w71-pkg";\nexport const b = w71Val + 1;\n') or {
		panic(err)
	}

	opts := tsmod.CompilerOptions{
		module:            .nodenext
		module_resolution: .nodenext
		target:            .es2022
		no_lib:            .ts_true
		no_emit:           .ts_true
		types:             ['*']
	}
	for st in [true, false] {
		mut p_opts := opts
		p_opts.single_threaded = if st { .ts_true } else { .ts_false }
		mut sc := program.new_sharded_dir_cache(fs.new_os_fs())
		mut prog := program.create_program(program.ProgramOptions{
			root_names:       [f1, f2]
			options:          p_opts
			fsys:             sc
			current_dir:      tmp
			sharded_fs_cache: sc
		})
		norm_dist := fs.normalize_path(os.join_path(real_dist, 'index.d.ts'))
		assert prog.file_by_path[norm_dist] or { -1 } >= 0
		prog.free()
		sc.free()
	}

	// Verify ModuleResolver.package_json_cache shares the exact parsed PackageJson
	// contents pointer across symlinked node_modules aliases and canonical real_pkg_dir.
	mut sc_mr := program.new_sharded_dir_cache(fs.new_os_fs())
	mut mr := tsmod.new_module_resolver(sc_mr, tmp, opts)
	r1, _ := mr.resolve_module_name('w71-pkg', f1, .esnext)
	r2, _ := mr.resolve_module_name('w71-pkg', f2, .esnext)
	assert r1.is_resolved() && r2.is_resolved()
	e_real := mr.package_json_cache.get_by_dir(fs.normalize_path(real_pkg)) or {
		panic('missing real pkg_dir entry')
	}
	assert e_real.exists()
	$if linux {
		e1 := mr.package_json_cache.get_by_dir(fs.normalize_path(link1)) or {
			panic('missing link1 entry')
		}
		e2 := mr.package_json_cache.get_by_dir(fs.normalize_path(link2)) or {
			panic('missing link2 entry')
		}
		p_real := e_real.contents or { panic('nil real contents') }
		p1 := e1.contents or { panic('nil link1 contents') }
		p2 := e2.contents or { panic('nil link2 contents') }
		assert voidptr(p1) == voidptr(p_real)
		assert voidptr(p2) == voidptr(p_real)
	}
	auto_names := mr.get_automatic_type_directive_names(&opts, tmp)
	assert 'w71dep' in auto_names
	mr.clear_caches()
	sc_mr.free()
}

fn test_w71_ast_init_tree_sized_into_and_unzeroed_texts_reset() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	mut raw := unsafe { &ast.AstTree(mem.alloc_noscan_raw(uint(sizeof(ast.AstTree)))) }
	unsafe {
		C.memset(raw, 0xAA, uint(sizeof(ast.AstTree)))
	}
	ast.init_ast_tree_sized_into(mut *raw, 512, 24, 32, 8, atoms)
	assert raw.texts.len == 0
	assert raw.texts.cap == 0
	raw.texts << 'hello'
	assert raw.texts.len == 1 && raw.texts[0] == 'hello'
	raw.freeze()
	assert raw.is_frozen()
	raw.free()
	unsafe {
		mem.free_noscan(raw)
	}
}

fn test_w71_binder_fast_walk_and_non_container_branches() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	opts := tsmod.CompilerOptions{}
	code := '
export const flag = true;
function helper<T>(x: T, y: number): T {
  const arr = [x, x];
  if (flag) {
    let n = y++;
    n = --n;
    const obj = { a: n, flag };
    return obj ? arr[0] : x;
  }
  return x;
}
class Box<T> {
  val: T;
  constructor(v: T) { this.val = v; }
}
export const res = new Box<number>(1).val + helper<number>(2, 3);
'
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w71/walk.ts'
		path:      '/w71/walk.ts'
	}, code, .ts, atoms, unsafe { nil })
	mut bf := binder.BoundFile{}
	binder.bind_source_file_into(mut bf, &sf, opts)
	assert bf.bind_diagnostics.len == 0
	assert bf.symbol_tables.get(bf.locals, atoms.intern('helper')) != mem.nil_symbol_id
	assert bf.symbol_tables.get(bf.locals, atoms.intern('Box')) != mem.nil_symbol_id
	assert bf.symbol_tables.get(bf.locals, atoms.intern('res')) != mem.nil_symbol_id
	bf.free()
	sf.free()
}
