module main

import os
import sync
import src.ast
import src.binder
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn test_w68_bound_file_atom_bloom_8192_and_klib_roundtrip() {
	// 1. 40 -> <=512 (256B), 600 -> <=4096 (512B), 3000 -> ~6002 symbols -> 1024B (8192-bit) bloom
	for count in [40, 600, 3000] {
		mut parts := []string{cap: count + 2}
		for i in 0 .. count {
			parts << 'export const w68_sym_${i}: number = ${i};'
		}
		src := parts.join('\n') + '\n'
		mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
			file_name: '/w68/bloom_${count}.ts'
			path:      '/w68/bloom_${count}.ts'
		}, src, .ts)
		mut bf := binder.BoundFile{}
		binder.bind_source_file_into(mut bf, &sf, tsmod.CompilerOptions{})
		assert bf.symbols.items.len >= count
		assert bf.symbols.items.len <= 8192
		assert !isnil(bf.atom_bloom_ptr)
		expected_mask := if bf.symbols.items.len <= 512 {
			u32(2047)
		} else if bf.symbols.items.len <= 4096 {
			u32(4095)
		} else {
			u32(8191)
		}
		assert bf.atom_bloom_mask == expected_mask

		for si in 1 .. bf.symbols.items.len {
			a := bf.symbols.items[si].name_atom
			if a != mem.empty_atom_id {
				assert bf.may_contain_atom(a)
			}
		}
		bf.free_unmanaged()
		assert isnil(bf.atom_bloom_ptr)
		assert bf.atom_bloom_mask == 0
		bf.free_unmanaged()
		bf.free()
		sf.free()
	}

	// 2. >8192 symbols disables bloom cleanly
	mut big_parts := []string{cap: 8250}
	for i in 0 .. 8220 {
		big_parts << 'export const big8k_${i} = ${i};'
	}
	big_src := big_parts.join('\n') + '\n'
	mut sf_big := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: '/w68/bloom_over8k.ts'
		path:      '/w68/bloom_over8k.ts'
	}, big_src, .ts)
	mut bf_big := binder.BoundFile{}
	binder.bind_source_file_into(mut bf_big, &sf_big, tsmod.CompilerOptions{})
	assert bf_big.symbols.items.len > 8192
	assert isnil(bf_big.atom_bloom_ptr)
	bf_big.free()
	sf_big.free()

	// 3. .klib snapshot deserialization populates atom_bloom_ptr cleanly
	tmp := os.join_path(os.temp_dir(), 'kestrel_w68_klib_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	mut dts_parts := []string{cap: 64}
	for i in 0 .. 50 {
		dts_parts << 'declare const w68_lib_${i}: number;'
	}
	dts_src := dts_parts.join('\n') + '\n'
	dts_path := os.join_path(tmp, 'lib.w68.d.ts')
	os.write_file(dts_path, dts_src) or { panic(err) }

	mut store := program.new_lib_snapshot_store(os.join_path(tmp, 'cache'))
	mut parse_atoms := mem.new_preseeded_atom_table()
	mut sf_dts := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: dts_path
		path:      dts_path
	}, dts_src, .ts, parse_atoms, unsafe { nil })
	mut bf_dts := binder.BoundFile{}
	binder.bind_source_file_into(mut bf_dts, &sf_dts, tsmod.CompilerOptions{})
	store.save_snapshot('lib.w68.d.ts', dts_src, 0, &sf_dts, &bf_dts)
	bf_dts.free()
	sf_dts.free()

	mut inst_atoms := mem.new_preseeded_atom_table()
	if sf_inst, bf_inst := store.try_instantiate('lib.w68.d.ts', dts_path, dts_path, dts_src,
		0, inst_atoms, 1) {
		assert !isnil(bf_inst.atom_bloom_ptr)
		assert bf_inst.atom_bloom_mask == u32(2047)
		for si in 1 .. bf_inst.symbols.items.len {
			a := bf_inst.symbols.items[si].name_atom
			if a != mem.empty_atom_id {
				assert bf_inst.may_contain_atom(a)
			}
		}
		unsafe {
			mut bfi := &binder.BoundFile(voidptr(bf_inst))
			bfi.free()
			mut sfi := &ast.SourceFileData(voidptr(sf_inst))
			sfi.free()
		}
	} else {
		assert false
	}
}

fn test_w68_sharded_dir_cache_concurrent_consistency_and_invalidate() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_w68_vfs_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	pkg_dir := os.join_path(tmp, 'pkg', 'sub')
	os.mkdir_all(pkg_dir) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	target_ts := os.join_path(pkg_dir, 'index.ts')
	os.write_file(target_ts, 'export const ok = 1;\n') or { panic(err) }
	os.write_file(os.join_path(tmp, 'pkg', 'package.json'), '{"name":"pkg"}') or { panic(err) }
	sym_sub := os.join_path(tmp, 'sym_sub')
	os.symlink(pkg_dir, sym_sub) or { panic(err) }

	mut cache := program.new_sharded_dir_cache(fs.new_os_fs())
	mut wg := sync.new_waitgroup()
	workers := 8
	wg.add(workers)
	for w in 0 .. workers {
		spawn fn [mut cache, tmp, pkg_dir, target_ts, sym_sub, w, mut wg] () {
			defer {
				wg.done()
			}
			for iter in 0 .. 40 {
				assert cache.directory_exists(pkg_dir)
				assert cache.file_exists(target_ts)
				assert !cache.file_exists(os.join_path(pkg_dir, 'missing_${(w + iter) % 5}.ts'))
				assert !cache.directory_exists(os.join_path(pkg_dir, 'node_modules'))
				assert cache.directory_exists(sym_sub)
				assert cache.realpath(os.join_path(sym_sub, 'index.ts')) == fs.normalize_path(target_ts)
				st := cache.stat(target_ts)
				assert st.exists && st.is_file && !st.is_dir
				if iter % 10 == 0 {
					_ = cache.get_accessible_entries(tmp)
				}
			}
		}()
	}
	wg.wait()

	// Verify invalidate clears directory scan state so newly created sibling files become visible
	late_ts := os.join_path(pkg_dir, 'late.ts')
	assert !cache.file_exists(late_ts)
	os.write_file(late_ts, 'export const late = 2;\n') or { panic(err) }
	cache.invalidate(late_ts)
	assert cache.file_exists(late_ts)
	cache.free()
}

fn test_w68_ast_tree_init_and_binder_walk_0x881() {
	src := '
export function compute<A, B>(x: A, y: B): [A, B] {
  const fnCall = <T>(v: T) => v;
  const r = fnCall<number>(42);
  const s = r + 1;
  return [x, y];
}
'
	mut atoms := mem.new_preseeded_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w68/walk_0x881.ts'
		path:      '/w68/walk_0x881.ts'
	}, src, .ts, atoms, unsafe { nil })
	assert sf.parse_diagnostics.len == 0
	assert sf.tree.is_frozen()
	mut bf := binder.BoundFile{}
	binder.bind_source_file_into(mut bf, &sf, tsmod.CompilerOptions{})
	assert bf.bind_diagnostics.len == 0
	assert bf.symbol_tables.get(bf.locals, atoms.intern('compute')) != mem.nil_symbol_id
	bf.free()
	sf.free()
}

fn test_w68_uninit_ast_tree_texts_and_concurrent_free_post_check_leaf() {
	mut atoms := mem.new_preseeded_atom_table()
	// Case 1: uninitialized SourceFileData where tree.texts has data=nil, len=0, cap=0
	// but garbage non-zero offset and .managed flag before init_ast_tree_sized_into.
	mut sf_ptr := unsafe { &ast.SourceFileData(C.malloc(sizeof(ast.SourceFileData))) }
	unsafe {
		C.memset(voidptr(sf_ptr), 0, sizeof(ast.SourceFileData))
		mut arr := &array(&sf_ptr.tree.texts)
		arr.offset = -0x40008
		arr.flags = .managed
	}
	parser.parse_source_file_into(mut sf_ptr, ast.SourceFileParseOptions{
		file_name: '/w68/empty_texts.ts'
		path:      '/w68/empty_texts.ts'
	}, 'export type T = number;\n', .ts, atoms, unsafe { nil })
	assert sf_ptr.tree.texts.data == unsafe { nil }
	assert sf_ptr.tree.texts.offset == 0
	assert sf_ptr.tree.texts.len == 0
	assert sf_ptr.tree.texts.cap == 0
	sf_ptr.free_post_check_leaf(false)
	sf_ptr.free()
	unsafe {
		C.free(voidptr(sf_ptr))
	}

	// Case 2: concurrent free_post_check_leaf calls across 8 workers must race cleanly.
	for iter in 0 .. 16 {
		mut sf_conc := unsafe { &ast.SourceFileData(C.malloc(sizeof(ast.SourceFileData))) }
		parser.parse_source_file_into(mut sf_conc, ast.SourceFileParseOptions{
			file_name: '/w68/conc_${iter}.ts'
			path:      '/w68/conc_${iter}.ts'
		}, 'export const msg = "hello_${iter}";\n', .ts, atoms, unsafe { nil })
		mut wg := sync.new_waitgroup()
		wg.add(8)
		for _ in 0 .. 8 {
			spawn fn [mut sf_conc, mut wg] () {
				defer {
					wg.done()
				}
				sf_conc.free_post_check_leaf(false)
			}()
		}
		wg.wait()
		assert sf_conc.tree_freed
		sf_conc.free()
		unsafe {
			C.free(voidptr(sf_conc))
		}
	}
}

fn test_w68_bind_uninit_bound_file_clears_flow_alias_bloom_and_flags() {
	mut atoms := mem.new_preseeded_atom_table()
	opts := tsmod.CompilerOptions{}

	// Case 1: no const/binding-element alias — 0xBE-poisoned malloc buffer must yield clean false/zero bloom.
	mut sf1 := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w68/no_alias.ts'
		path:      '/w68/no_alias.ts'
	}, 'export let count: number = 1;\nexport function inc(): number { return count + 1; }\n',
		.ts, atoms, unsafe { nil })
	mut bf1 := unsafe { &binder.BoundFile(C.malloc(sizeof(binder.BoundFile))) }
	unsafe {
		C.memset(voidptr(bf1), 0xBE, sizeof(binder.BoundFile))
	}
	binder.bind_source_file_into_uninit_ref(mut bf1, &sf1, &opts)
	assert !bf1.has_flow_alias_bloom
	assert bf1.flow_alias_bloom == [u64(0), 0, 0, 0]!
	assert !bf1.has_expando_assignments
	assert !bf1.has_global_aug
	assert !bf1.unmanaged_decl_arena
	assert isnil(bf1.atom_bloom_ptr)
	assert bf1.atom_bloom_mask == 0
	bf1.free()
	unsafe {
		C.free(voidptr(bf1))
	}
	sf1.free()

	// Case 2: const alias sets ONLY its atom bit and not stale 0xBE bits.
	mut sf2 := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w68/with_alias.ts'
		path:      '/w68/with_alias.ts'
	}, 'export const w68AliasSym = 1 + 2;\n', .ts, atoms, unsafe { nil })
	mut bf2 := unsafe { &binder.BoundFile(C.malloc(sizeof(binder.BoundFile))) }
	unsafe {
		C.memset(voidptr(bf2), 0xBE, sizeof(binder.BoundFile))
	}
	binder.bind_source_file_into_uninit_ref(mut bf2, &sf2, &opts)
	assert bf2.has_flow_alias_bloom
	a := atoms.intern('w68AliasSym')
	mut expected := [u64(0), 0, 0, 0]!
	expected[(u32(a) >> 6) & 3] |= u64(1) << (u32(a) & 63)
	assert bf2.flow_alias_bloom == expected
	bf2.free()
	unsafe {
		C.free(voidptr(bf2))
	}
	sf2.free()
}
