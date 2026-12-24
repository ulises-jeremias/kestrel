module mem_diag_fs

import os
import src.diag
import src.fs
import src.mem

fn test_cross_module_integration_pipeline() {
	// 1. Setup virtual + disk FS with DirCache and OverlayFS
	tmp := os.join_path(os.temp_dir(), 'kestrel_m1_int_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(os.join_path(tmp, 'src')) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	mut disk := fs.new_os_fs()
	cached := fs.new_dir_cache(disk)
	mut vfs := fs.new_overlay_fs(cached, tmp)

	disk_file := fs.resolve_path(tmp, 'src', 'index.ts')
	disk.write_file(disk_file, 'export const value: number = 1;\n') or { panic(err) }
	assert vfs.file_exists(disk_file)

	overlay_file := fs.resolve_path(tmp, 'src', 'mod.ts')
	src_text := 'const x: number = "bad";\nconst emoji = "🚀";\nconst y: string = 123;\n'
	vfs.set_overlay(overlay_file, src_text, 1)
	assert vfs.has_overlay(overlay_file)
	assert (vfs.read_file(overlay_file) or { '' }) == src_text

	// 2. Intern identifiers & build AST node slab handles in src.mem
	mut atoms := mem.new_atom_table()
	mut ncache := mem.new_name_cache()
	mut nodes := mem.new_node_slab_pool(32)
	mut arena := mem.new_bump_arena(4096)
	mut fmap := mem.new_flat_map_u32(16)

	content := vfs.read_file(overlay_file) or { panic('missing overlay') }
	buf := content.bytes()
	kind_fn := fn (_ []u8) u16 {
		return 80
	}
	id_const, _ := ncache.get_or_intern(mut atoms, buf, 0, 5, kind_fn)
	assert atoms.text(id_const) == 'const'
	id_x, _ := ncache.get_or_intern(mut atoms, buf, 6, 1, kind_fn)
	assert atoms.text(id_x) == 'x'

	nid := nodes.alloc_node(mem.NodeHeader{
		kind:   240
		class:  2
		bits:   0
		flags:  0
		parent: mem.nil_node_id
		pos:    0
		end:    24
		id:     1
	}, 1)
	nodes.set_slot(nid, 0, u32(id_x))
	fmap.set(u32(id_x), u32(nid))
	assert (fmap.get(u32(id_x)) or { 0 }) == u32(nid)

	// 3. Build SWAR LineMap and emit/sort/format diagnostics
	lm := diag.new_line_map(content)
	assert lm.line_count() == 4
	assert !lm.is_ascii

	t2322 := diag.diagnostic_by_code(2322) or { panic('TS2322 missing') }
	d_late := diag.new_diagnostic(mem.FileId(2), overlay_file, 52, 1, t2322, 'number', 'string')
	d_early := diag.new_diagnostic(mem.FileId(2), overlay_file, 6, 1, t2322, 'string', 'number')
	d_dup := diag.new_diagnostic(mem.FileId(2), overlay_file, 6, 1, t2322, 'string', 'number')

	mut diags := [d_late, d_early, d_dup]
	mut order := map[u32]int{}
	order[2] = 0
	diag.sort_diagnostics(mut diags, order)
	deduped := diag.deduplicate_diagnostics(diags)
	assert deduped.len == 2
	assert deduped[0].start == 6
	assert deduped[1].start == 52

	plain := diag.format_diagnostic(deduped[0], content, &lm, diag.FormatOptions{
		pretty:            false
		current_directory: tmp
	})
	assert plain.starts_with('src/mod.ts(1,7): error TS2322: ')
	assert diag.compute_exit_status(deduped, false) == .diagnostics_outputs_skipped

	// 4. Shared tables & CancelToken
	mut sset := mem.new_shared_handle_set(16)
	mut spair := mem.new_shared_pair_map(16)
	mut tok := mem.new_cancel_token()

	h := mem.hash_u32(u32(nid))
	assert sset.insert(h, u32(nid))
	assert sset.contains(h, u32(nid))
	assert spair.insert_or_get((u64(id_const) << 32) | u64(id_x), 777) == 777
	assert (spair.get((u64(id_const) << 32) | u64(id_x)) or { 0 }) == 777
	assert !tok.is_cancelled()
	tok.cancel()
	assert tok.is_cancelled()

	// Clean explicit frees
	sset.free()
	spair.free()
	fmap.free()
	arena.free()
	nodes.free()
	ncache.free()
	atoms.free()
}

fn test_tspath_declaration_and_relative_edge_cases() {
	assert fs.is_declaration_file_name('types/global.d.ts')
	assert fs.is_declaration_file_name('styles.d.css.ts')
	assert fs.get_declaration_emit_extension_for_path('mod.mts') == '.d.mts'
	assert fs.get_declaration_emit_extension_for_path('mod.cts') == '.d.cts'
	assert fs.get_declaration_emit_extension_for_path('mod.tsx') == '.d.ts'
	assert fs.remove_file_extension('/a/b/c.d.mts') == '/a/b/c'
	assert fs.ensure_path_is_non_module_name('foo/bar') == './foo/bar'
	assert fs.is_external_module_name_relative('./foo')
	assert fs.is_external_module_name_relative('/abs/foo')
	assert !fs.is_external_module_name_relative('lodash')
	assert fs.starts_with_directory('/workspace/packages/core/index.ts', '/workspace/packages/core',
		true)
}

fn test_wave5_flat_map_u64_and_noscan_cross_module() {
	mut fmap64 := mem.new_flat_map_u64[u8](0)
	fmap64.set((u64(10) << 32) | 20, 1)
	fmap64.set((u64(10) << 32) | 21, 2)
	assert fmap64.get_or_default((u64(10) << 32) | 20, 0) == 1
	assert fmap64.get_or_default((u64(10) << 32) | 21, 0) == 2
	fmap64.clear()
	assert fmap64.count() == 0
	assert fmap64.get((u64(10) << 32) | 20) == none
	fmap64.free()

	mut slab := mem.new_noscan_slab[u32](16)
	id := slab.push(42)
	assert slab.get(id) == 42
	slab.free()

	mut pmap := mem.new_shared_pair_map(16)
	mut expected := u32(777)
	got := pmap.reserve_or_get(987654321, unsafe { voidptr(&expected) }, fn (raw voidptr) u32 {
		return *unsafe { &u32(raw) }
	})
	assert got == 777
	got2 := pmap.get_or_insert_ctx(987654321, unsafe { nil }, fn (_ voidptr) u32 {
		panic('unexpected create')
	})
	assert got2 == 777
	pmap.free()
}

fn test_wave8_unmanaged_node_pool_and_zero_gc_diag_builder() {
	mut pool := mem.new_node_slab_pool(32)
	assert pool.unmanaged
	nid := pool.alloc_node(mem.NodeHeader{
		kind: 42
		pos:  0
		end:  10
		id:   1
	}, 3)
	pool.set_slot(nid, 1, 12345)
	assert pool.kind(nid) == 42
	assert pool.get_slot(nid, 1) == 12345
	pool.free()

	mut ubuf := mem.new_unmanaged_buf[u32](8)
	ubuf.push(11)
	ubuf.push(22)
	assert ubuf.get(0) == 11 && ubuf.get(1) == 22
	ubuf.free()

	t1005 := diag.diagnostic_by_code(1005) or { panic('missing TS1005') }
	d := diag.new_diagnostic(mem.FileId(1), '/p/test.ts', 0, 1, t1005, ';')
	lm := diag.new_line_map('let x = 1\n')
	out := diag.format_diagnostic(d, 'let x = 1\n', &lm, diag.FormatOptions{
		pretty:            false
		current_directory: '/p'
	})
	assert out == "test.ts(1,1): error TS1005: ';' expected.\n"
}

fn test_wave9_flat_map_gen_clear_and_shared_cap_reclaim() {
	mut m := mem.new_flat_map_u64[u32](8)
	for round in 0 .. 250 {
		m.set(u64(round + 1), u32(round * 3))
		assert (m.get(u64(round + 1)) or { 0 }) == u32(round * 3)
		m.clear()
		assert m.count() == 0
		assert m.get(u64(round + 1)) == none
	}
	m.free()

	mut pmap := mem.new_shared_pair_map_with_cap(16)
	for i in u64(1) .. u64(2500) {
		assert pmap.insert_or_get(i * 1000003, u32(i)) == u32(i)
	}
	pmap.reclaim_retired()
	assert (pmap.get(250 * 1000003) or { 0 }) == 250
	pmap.free()

	mut sset := mem.new_shared_handle_set_with_cap(16)
	for i in u32(1) .. u32(2500) {
		assert sset.insert(mem.hash_u32(i), i)
	}
	sset.reclaim_retired()
	assert sset.contains(mem.hash_u32(250), 250)
	sset.free()
}

fn test_wave13_preseed_total_cap_and_diag_collection() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	assert atoms.is_preseeded()
	id_len := atoms.intern('length')
	assert id_len <= mem.AtomId(256)
	assert atoms.text_view(id_len) == 'length'

	mut sset := mem.new_shared_handle_set_total(2048)
	mut pmap := mem.new_shared_pair_map_total(2048)
	assert sset.total_homes() == 2048
	assert pmap.total_homes() == 2048
	sset.insert(mem.hash_u32(42), 42)
	assert sset.contains(mem.hash_u32(42), 42)
	assert pmap.insert_or_get(42, 84) == 84
	assert (pmap.get(42) or { 0 }) == 84
	sset.shrink()
	pmap.shrink()
	assert sset.contains(mem.hash_u32(42), 42)
	assert (pmap.get(42) or { 0 }) == 84
	sset.free()
	pmap.free()

	t1005 := diag.diagnostic_by_code(1005) or { panic('missing TS1005') }
	mut col := diag.new_diagnostic_collection(8)
	col.add(diag.new_diagnostic(mem.FileId(1), 'a.ts', 10, 1, t1005, ';'))
	col.add(diag.new_diagnostic(mem.FileId(1), 'a.ts', 10, 1, t1005, ';'))
	col.deduplicate()
	assert col.len() == 1
	mut lm := diag.new_line_map('let a = 1;\nlet b = 2\n')
	formatted := diag.format_diagnostics(col.items(), fn (_ string) string {
		return 'let a = 1;\nlet b = 2\n'
	}, fn [lm] (_ string) &diag.LineMap {
		return &lm
	}, diag.FormatOptions{})
	assert formatted.contains('TS1005')
	unsafe {
		formatted.free()
	}
	lm.free()
	col.free()
}
