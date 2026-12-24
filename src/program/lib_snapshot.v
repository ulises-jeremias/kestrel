module program

import ast
import binder
import diag
import mem
import module as tsmod
import os
import sync

const klib_magic = 'KLIB'
const klib_version = u32(3)

// compute_text_fingerprint computes a 128-bit content fingerprint for snapshot cache keys.
pub fn compute_text_fingerprint(text string) (u64, u64) {
	mut h0 := u64(0xcbf29ce484222325)
	for i in 0 .. text.len {
		h0 ^= u64(text[i])
		h0 *= u64(0x100000001b3)
	}
	h1 := (u64(mem.hash_string_32(text)) << 32) | u64(text.len)
	return h0, h1
}

struct SnapshotSymbolTable {
	keys []u32 // snapshot-local atom IDs
	vals []u32 // mem.SymbolId
}

struct SnapshotPair {
	key u32
	val u32
}

struct SnapSymbolData {
	flags             binder.SymbolFlags
	check_flags       binder.CheckFlags
	name_atom         u32
	value_declaration mem.NodeId
	decl_off          u32
	decl_len          u32
	members           binder.SymbolTableId
	exports           binder.SymbolTableId
	parent            mem.SymbolId
	export_symbol     mem.SymbolId
}

struct SnapFlowNode {
	flags            binder.FlowFlags
	node             mem.NodeId
	flow_container   mem.NodeId
	antecedent       mem.FlowId
	ant_off          u32
	ant_len          u32
	switch_statement mem.NodeId
	clause_start     i32
	clause_end       i32
	reduce_target    mem.FlowId
	red_off          u32
	red_len          u32
}

pub struct LibSnapshot {
pub:
	lib_name           string
	target             int
	text_len           u64
	hash0              u64
	hash1              u64
	snap_strings       []string
	ident_word_offsets []u32
	// AstTree
	pool_words []u32
	pool_count u32
	next_id    u32
	list_metas []ast.NodeListMeta
	list_nodes []mem.NodeId
	texts      []string
	// SourceFileData metadata
	sf_root                    mem.NodeId
	line_starts                []i32
	line_is_ascii              bool
	script_kind                ast.ScriptKind
	language_variant           ast.LanguageVariant
	is_declaration_file        bool
	node_count                 int
	identifier_count           int
	has_decorated_parameter    bool
	has_enum_declaration       bool
	export_statements          int
	has_arguments_identifier   bool
	external_module_indicator  mem.NodeId
	common_js_module_indicator mem.NodeId
	identifiers                []u32 // snapshot-local atom IDs
	referenced_files           []ast.FileReference
	type_reference_directives  []ast.FileReference
	lib_directives             []ast.FileReference
	amd_dependencies           []string
	imports                    []mem.NodeId
	module_augmentations       []mem.NodeId
	ambient_module_names       []string
	comment_directives         []ast.CommentDirective
	pragmas                    []ast.Pragma
	has_check_js_directive     bool
	check_js_directive         ast.CheckJsDirective
	parse_diagnostics          []diag.Diagnostic
	// BoundFile metadata
	symbols                  []SnapSymbolData // name_atom holds snapshot-local atom ID
	flat_decls               []mem.NodeId
	symbol_tables            []SnapshotSymbolTable
	node_to_symbol           []SnapshotPair
	node_to_local_symbol     []SnapshotPair
	node_to_locals           []SnapshotPair
	node_to_next_container   []SnapshotPair
	node_to_flow             []SnapshotPair
	node_to_end_flow         []SnapshotPair
	node_to_return_flow      []SnapshotPair
	node_to_fallthrough_flow []SnapshotPair
	added_node_flags         []SnapshotPair
	cleared_node_flags       []SnapshotPair
	node_to_jsdoc_throws     []SnapshotPair
	flows                    []SnapFlowNode
	flat_antecedents         []mem.FlowId
	flat_reduce_antecedents  []mem.FlowId
	bind_diagnostics         []diag.Diagnostic
	bf_symbol                mem.SymbolId
	bf_locals                binder.SymbolTableId
	bf_global_exports        binder.SymbolTableId
	ambient_modules          []binder.AmbientModuleInfo
	pattern_ambient_modules  []binder.PatternAmbientModule
	bf_module_augmentations  []mem.NodeId
	module_export_symbols    []mem.SymbolId
	js_doc_throws            []binder.JSDocThrowsInfo
	bf_ext_mod_indicator     mem.NodeId
	bf_cjs_mod_indicator     mem.NodeId
	has_expando_assignments  bool
	assignments              []binder.AssignmentInfo
	private_name_classes     []mem.NodeId
	symbol_count             u32
	flow_count               u32
	unreachable_flow         mem.FlowId
}

pub struct LibSnapshotStore {
pub:
	cache_dir string
	enabled   bool = true
mut:
	mu    sync.RwMutex
	cache map[string]&LibSnapshot
}

// new_lib_snapshot_store creates a thread-safe default library snapshot cache backed by `cache_dir`.
pub fn new_lib_snapshot_store(cache_dir string) &LibSnapshotStore {
	if os.getenv('KESTREL_NO_LIB_SNAPSHOT') == '1' {
		return &LibSnapshotStore{
			enabled: false
		}
	}
	mut dir := cache_dir
	if dir == '' {
		env_dir := os.getenv('KESTREL_LIB_CACHE')
		if env_dir != '' {
			dir = env_dir
		} else {
			xdg := os.getenv('XDG_CACHE_HOME')
			if xdg != '' {
				dir = os.join_path(xdg, 'kestrel', 'libs')
			} else {
				home := os.home_dir()
				if home != '' {
					dir = os.join_path(home, '.cache', 'kestrel', 'libs')
				}
			}
		}
	}
	return &LibSnapshotStore{
		cache_dir: dir
		enabled:   true
	}
}

fn snapshot_key(lib_name string, target int, h0 u64, h1 u64) string {
	return '${lib_name}:${target}:${h0:016x}:${h1:016x}'
}

fn snapshot_disk_path(cache_dir string, lib_name string, target int, h0 u64) string {
	safe_name := lib_name.replace('/', '_').replace('\\', '_')
	return os.join_path(cache_dir, '${safe_name}.${target}.v${klib_version}.${h0:016x}.klib')
}

// clear_memory drops in-memory decoded snapshots while retaining the on-disk `.klib` cache.
pub fn (mut s LibSnapshotStore) clear_memory() {
	s.mu.lock()
	s.cache.clear()
	s.mu.unlock()
}

// try_instantiate loads or looks up a pre-parsed/pre-bound library snapshot and instantiates it.
pub fn (mut s LibSnapshotStore) try_instantiate(lib_name string, file_name string, path string, text string, target int, atoms &mem.AtomTable, file_id mem.FileId) ?(&ast.SourceFileData, &binder.BoundFile) {
	if !s.enabled {
		return none
	}
	h0, h1 := compute_text_fingerprint(text)
	key := snapshot_key(lib_name, target, h0, h1)

	s.mu.rlock()
	mut snap := s.cache[key] or { unsafe { nil } }
	s.mu.runlock()

	if isnil(snap) && s.cache_dir != '' {
		disk_path := snapshot_disk_path(s.cache_dir, lib_name, target, h0)
		mut decoded := ?&LibSnapshot(none)
		if mut mp := os.mmap_open(disk_path, .read_only) {
			view := unsafe { mp.bytes() }
			decoded = decode_lib_snapshot(view) or { none }
			mp.close()
		} else if bytes := os.read_bytes(disk_path) {
			decoded = decode_lib_snapshot(bytes) or { none }
		}
		if dec := decoded {
			if dec.target == target && dec.text_len == u64(text.len) && dec.hash0 == h0
				&& dec.hash1 == h1 {
				snap = dec
				s.mu.lock()
				if existing := s.cache[key] {
					snap = existing
				} else {
					s.cache[key] = snap
				}
				s.mu.unlock()
			}
		}
	}

	if isnil(snap) {
		return none
	}
	return instantiate_snapshot(snap, file_name, path, text, atoms, file_id)
}

// save_snapshot encodes and persists a library snapshot to memory and `.klib` disk cache.
pub fn (mut s LibSnapshotStore) save_snapshot(lib_name string, text string, target int, sf &ast.SourceFileData, bf &binder.BoundFile) {
	if !s.enabled {
		return
	}
	h0, h1 := compute_text_fingerprint(text)
	key := snapshot_key(lib_name, target, h0, h1)

	s.mu.rlock()
	already := key in s.cache
	s.mu.runlock()
	if already {
		return
	}

	snap_ptr := build_lib_snapshot(lib_name, text, target, h0, h1, sf, bf)

	s.mu.lock()
	if key !in s.cache {
		s.cache[key] = snap_ptr
	}
	s.mu.unlock()

	if s.cache_dir != '' {
		disk_path := snapshot_disk_path(s.cache_dir, lib_name, target, h0)
		if !os.exists(disk_path) {
			if !os.is_dir(s.cache_dir) {
				os.mkdir_all(s.cache_dir) or { return }
			}
			encoded := encode_lib_snapshot(snap_ptr)
			tmp_path := '${disk_path}.tmp.${os.getpid()}'
			os.write_file_array(tmp_path, encoded) or {
				os.rm(tmp_path) or {}
				return
			}
			os.mv(tmp_path, disk_path) or {
				os.rm(tmp_path) or {}
			}
		}
	}
}

struct SnapAtomBuilder {
mut:
	src_atoms &mem.AtomTable
	strings   []string
	map_idx   map[u32]u32
}

fn new_snap_atom_builder(src &mem.AtomTable) SnapAtomBuilder {
	mut strs := []string{cap: 256}
	strs << ''
	return SnapAtomBuilder{
		src_atoms: unsafe { src }
		strings:   strs
	}
}

fn clone_u32_if_nonempty(arr []u32) []u32 {
	if arr.len == 0 {
		return []u32{}
	}
	return arr.clone()
}

fn clone_i32_if_nonempty(arr []i32) []i32 {
	if arr.len == 0 {
		return []i32{}
	}
	return arr.clone()
}

fn clone_string_array(arr []string) []string {
	if arr.len == 0 {
		return []string{}
	}
	mut out := []string{cap: arr.len}
	for s in arr {
		out << s.clone()
	}
	return out
}

fn clone_file_refs(refs []ast.FileReference) []ast.FileReference {
	if refs.len == 0 {
		return []ast.FileReference{}
	}
	mut out := []ast.FileReference{cap: refs.len}
	for r in refs {
		out << ast.FileReference{
			range:           r.range
			file_name:       r.file_name.clone()
			resolution_mode: r.resolution_mode
			preserve:        r.preserve
		}
	}
	return out
}

fn clone_pragmas(pragmas []ast.Pragma) []ast.Pragma {
	if pragmas.len == 0 {
		return []ast.Pragma{}
	}
	mut out := []ast.Pragma{cap: pragmas.len}
	for p in pragmas {
		mut args := []ast.PragmaArgument{cap: p.args.len}
		for a in p.args {
			args << ast.PragmaArgument{
				name:  a.name.clone()
				value: a.value.clone()
				range: a.range
			}
		}
		out << ast.Pragma{
			name:  p.name.clone()
			args:  args
			range: p.range
			kind:  p.kind
		}
	}
	return out
}

fn clone_diags(ds []diag.Diagnostic, file_id mem.FileId, file_name string) []diag.Diagnostic {
	if ds.len == 0 {
		return []diag.Diagnostic{}
	}
	mut out := []diag.Diagnostic{cap: ds.len}
	for d in ds {
		out << diag.Diagnostic{
			file_id:      file_id
			file_name:    file_name.clone()
			start:        d.start
			length:       d.length
			code:         d.code
			category:     d.category
			source:       d.source.clone()
			message:      d.message.clone()
			message_key:  d.message_key.clone()
			message_args: clone_string_array(d.message_args)
		}
	}
	return out
}

fn clone_ambient_modules(items []binder.AmbientModuleInfo) []binder.AmbientModuleInfo {
	if items.len == 0 {
		return []binder.AmbientModuleInfo{}
	}
	mut out := []binder.AmbientModuleInfo{cap: items.len}
	for item in items {
		out << binder.AmbientModuleInfo{
			name:   item.name.clone()
			node:   item.node
			symbol: item.symbol
		}
	}
	return out
}

fn clone_pattern_ambient_modules(items []binder.PatternAmbientModule) []binder.PatternAmbientModule {
	if items.len == 0 {
		return []binder.PatternAmbientModule{}
	}
	mut out := []binder.PatternAmbientModule{cap: items.len}
	for item in items {
		out << binder.PatternAmbientModule{
			pattern: tsmod.Pattern{
				text:       item.pattern.text.clone()
				star_index: item.pattern.star_index
			}
			symbol:  item.symbol
		}
	}
	return out
}

fn (mut b SnapAtomBuilder) map_atom(atom mem.AtomId) u32 {
	if atom == mem.empty_atom_id {
		return 0
	}
	raw := u32(atom)
	if idx := b.map_idx[raw] {
		return idx
	}
	txt := b.src_atoms.text(atom)
	idx := u32(b.strings.len)
	b.strings << txt.clone()
	b.map_idx[raw] = idx
	return idx
}

@[direct_array_access]
fn build_lib_snapshot(lib_name string, text string, target int, h0 u64, h1 u64, sf &ast.SourceFileData, bf &binder.BoundFile) &LibSnapshot {
	mut ab := new_snap_atom_builder(sf.tree.atoms)
	mut words := sf.tree.pool.words.clone()
	mut ident_offsets := []u32{cap: sf.identifier_count + 16}

	// Collect all NodeIds in the slab and remap identifier slot_text atoms
	mut node_ids := []mem.NodeId{cap: sf.node_count + 16}
	mut word_off := mem.node_header_words
	total_words := words.len
	for word_off + mem.node_header_words <= total_words {
		nid := mem.NodeId(word_off)
		node_ids << nid
		w0 := words[word_off]
		kind := unsafe { ast.SyntaxKind(u16(w0 & 0xffff)) }
		cls := u8((w0 >> 16) & 0xff)
		scount := int(ast.class_slots[cls])
		if kind == .identifier || kind == .private_identifier {
			slot_idx := int(ast.slot_text[cls])
			if slot_idx >= 0 && word_off + mem.node_header_words + slot_idx < total_words {
				w_idx := u32(word_off + mem.node_header_words + slot_idx)
				atom := mem.AtomId(words[w_idx])
				words[w_idx] = ab.map_atom(atom)
				ident_offsets << w_idx
			}
		}
		word_off += mem.node_header_words + scount
	}

	mut snap_idents := []u32{cap: sf.identifiers.len}
	for id_atom in sf.identifiers {
		snap_idents << ab.map_atom(id_atom)
	}

	mut snap_syms := []SnapSymbolData{cap: bf.symbols.items.len}
	mut flat_decls := []mem.NodeId{cap: bf.symbols.items.len}
	for sym in bf.symbols.items {
		d_off := u32(flat_decls.len)
		d_len := u32(sym.declarations.len)
		if d_len > 0 {
			flat_decls << sym.declarations
		}
		snap_syms << SnapSymbolData{
			flags:             sym.flags
			check_flags:       sym.check_flags
			name_atom:         ab.map_atom(sym.name_atom)
			value_declaration: sym.value_declaration
			decl_off:          d_off
			decl_len:          d_len
			members:           sym.members
			exports:           sym.exports
			parent:            sym.parent
			export_symbol:     sym.export_symbol
		}
	}

	mut snap_tables := []SnapshotSymbolTable{cap: bf.symbol_tables.tables.len}
	for tid in 0 .. bf.symbol_tables.tables.len {
		sid := binder.SymbolTableId(tid)
		t_keys := bf.symbol_tables.keys(sid)
		mut k_arr := []u32{cap: t_keys.len}
		mut v_arr := []u32{cap: t_keys.len}
		for k_atom in t_keys {
			k_arr << ab.map_atom(k_atom)
			v_arr << u32(bf.symbol_tables.get(sid, k_atom))
		}
		snap_tables << SnapshotSymbolTable{
			keys: k_arr
			vals: v_arr
		}
	}

	mut flows_copy := []SnapFlowNode{cap: bf.flows.nodes.len}
	mut flat_ants := []mem.FlowId{}
	mut flat_reds := []mem.FlowId{}
	for fl in bf.flows.nodes {
		is_red := (fl.flags & binder.flow_reduce_label) != 0
		a_off := u32(flat_ants.len)
		a_len := if !is_red { u32(fl.list_len) } else { u32(0) }
		if a_len > 0 {
			flat_ants << unsafe { bf.flows.list_buf[int(fl.list_start)..int(fl.list_start) + int(fl.list_len)] }
		}
		r_off := u32(flat_reds.len)
		r_len := if is_red { u32(fl.list_len) } else { u32(0) }
		if r_len > 0 {
			flat_reds << unsafe { bf.flows.list_buf[int(fl.list_start)..int(fl.list_start) + int(fl.list_len)] }
		}
		flows_copy << SnapFlowNode{
			flags:            fl.flags
			node:             fl.node
			flow_container:   fl.flow_container
			antecedent:       fl.antecedent
			ant_off:          a_off
			ant_len:          a_len
			switch_statement: fl.switch_statement
			clause_start:     fl.clause_start
			clause_end:       fl.clause_end
			reduce_target:    fl.reduce_target
			red_off:          r_off
			red_len:          r_len
		}
	}

	return &LibSnapshot{
		lib_name:                   lib_name.clone()
		target:                     target
		text_len:                   u64(text.len)
		hash0:                      h0
		hash1:                      h1
		snap_strings:               ab.strings
		ident_word_offsets:         ident_offsets
		pool_words:                 words
		pool_count:                 sf.tree.pool.count
		next_id:                    sf.tree.next_id
		list_metas:                 if sf.tree.list_metas.len > 0 {
			sf.tree.list_metas.clone()
		} else {
			[]ast.NodeListMeta{}
		}
		list_nodes:                 clone_u32_if_nonempty(sf.tree.list_nodes)
		texts:                      clone_string_array(sf.tree.texts)
		sf_root:                    sf.root
		line_starts:                clone_i32_if_nonempty(sf.line_starts)
		line_is_ascii:              sf.line_map.is_ascii
		script_kind:                sf.script_kind
		language_variant:           sf.language_variant
		is_declaration_file:        sf.is_declaration_file
		node_count:                 sf.node_count
		identifier_count:           sf.identifier_count
		has_decorated_parameter:    sf.has_decorated_parameter
		has_enum_declaration:       sf.has_enum_declaration
		export_statements:          sf.export_statements
		has_arguments_identifier:   sf.has_arguments_identifier
		external_module_indicator:  sf.external_module_indicator
		common_js_module_indicator: sf.common_js_module_indicator
		identifiers:                snap_idents
		referenced_files:           clone_file_refs(sf.referenced_files)
		type_reference_directives:  clone_file_refs(sf.type_reference_directives)
		lib_directives:             clone_file_refs(sf.lib_directives)
		amd_dependencies:           clone_string_array(sf.amd_dependencies)
		imports:                    clone_u32_if_nonempty(sf.imports)
		module_augmentations:       clone_u32_if_nonempty(sf.module_augmentations)
		ambient_module_names:       clone_string_array(sf.ambient_module_names)
		comment_directives:         if sf.comment_directives.len > 0 {
			sf.comment_directives.clone()
		} else {
			[]ast.CommentDirective{}
		}
		pragmas:                    clone_pragmas(sf.pragmas)
		has_check_js_directive:     sf.check_js_directive != none
		check_js_directive:         sf.check_js_directive or { ast.CheckJsDirective{} }
		parse_diagnostics:          clone_diags(sf.parse_diagnostics, mem.FileId(0), '')
		symbols:                    snap_syms
		flat_decls:                 flat_decls
		symbol_tables:              snap_tables
		node_to_symbol:             if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_sym)
		} else {
			extract_node_pairs(node_ids, &bf.node_to_symbol)
		}
		node_to_local_symbol:       if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_local_sym)
		} else {
			extract_node_pairs(node_ids, &bf.node_to_local_symbol)
		}
		node_to_locals:             if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_locals)
		} else {
			extract_node_pairs(node_ids, &bf.node_to_locals)
		}
		node_to_next_container:     if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_next_cont)
		} else {
			extract_node_pairs(node_ids, &bf.node_to_next_container)
		}
		node_to_flow:               if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_flow)
		} else {
			extract_node_pairs(node_ids, &bf.node_to_flow)
		}
		node_to_end_flow:           if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_end_flow)
		} else {
			extract_node_pairs(node_ids, &bf.node_to_end_flow)
		}
		node_to_return_flow:        if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_ret_flow)
		} else {
			extract_node_pairs(node_ids, &bf.node_to_return_flow)
		}
		node_to_fallthrough_flow:   if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_fall_flow)
		} else {
			extract_node_pairs(node_ids, &bf.node_to_fallthrough_flow)
		}
		added_node_flags:           if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_add_flags)
		} else {
			extract_node_pairs(node_ids, &bf.added_node_flags)
		}
		cleared_node_flags:         if bf.use_unmanaged_maps {
			extract_unmanaged_node_pairs(node_ids, &bf.u_clr_flags)
		} else {
			extract_node_pairs(node_ids, &bf.cleared_node_flags)
		}
		node_to_jsdoc_throws:       extract_node_pairs(node_ids, &bf.node_to_jsdoc_throws)
		flows:                      flows_copy
		flat_antecedents:           flat_ants
		flat_reduce_antecedents:    flat_reds
		bind_diagnostics:           clone_diags(bf.bind_diagnostics, mem.FileId(0), '')
		bf_symbol:                  bf.symbol
		bf_locals:                  bf.locals
		bf_global_exports:          bf.global_exports
		ambient_modules:            clone_ambient_modules(bf.ambient_modules)
		pattern_ambient_modules:    clone_pattern_ambient_modules(bf.pattern_ambient_modules)
		bf_module_augmentations:    clone_u32_if_nonempty(bf.module_augmentations)
		module_export_symbols:      clone_u32_if_nonempty(bf.module_export_symbols)
		js_doc_throws:              if bf.js_doc_throws.len > 0 {
			bf.js_doc_throws.clone()
		} else {
			[]binder.JSDocThrowsInfo{}
		}
		bf_ext_mod_indicator:       bf.external_module_indicator
		bf_cjs_mod_indicator:       bf.common_js_module_indicator
		has_expando_assignments:    bf.has_expando_assignments
		assignments:                if bf.assignments.len > 0 {
			bf.assignments.clone()
		} else {
			[]binder.AssignmentInfo{}
		}
		private_name_classes:       clone_u32_if_nonempty(bf.private_name_classes)
		symbol_count:               bf.symbol_count
		flow_count:                 bf.flow_count
		unreachable_flow:           bf.unreachable_flow
	}
}

@[direct_array_access]
fn extract_unmanaged_node_pairs(node_ids []mem.NodeId, m &binder.UnmanagedMapU32) []SnapshotPair {
	if m.count() == 0 {
		return []SnapshotPair{}
	}
	mut pairs := []SnapshotPair{cap: m.count()}
	for nid in node_ids {
		if v := m.get(u32(nid)) {
			pairs << SnapshotPair{
				key: u32(nid)
				val: v
			}
		}
	}
	return pairs
}

@[direct_array_access]
fn extract_node_pairs(node_ids []mem.NodeId, m &mem.FlatMapU32) []SnapshotPair {
	if m.count() == 0 {
		return []SnapshotPair{}
	}
	mut pairs := []SnapshotPair{cap: m.count()}
	for nid in node_ids {
		if v := m.get(u32(nid)) {
			pairs << SnapshotPair{
				key: u32(nid)
				val: v
			}
		}
	}
	return pairs
}

@[direct_array_access]
fn populate_node_pairs(pairs []SnapshotPair) mem.FlatMapU32 {
	mut m := mem.new_flat_map_u32(pairs.len)
	for p in pairs {
		m.set(p.key, p.val)
	}
	return m
}

@[direct_array_access]
fn instantiate_snapshot(snap &LibSnapshot, file_name string, path string, text string, atoms &mem.AtomTable, file_id mem.FileId) (&ast.SourceFileData, &binder.BoundFile) {
	mut eff_atoms := if isnil(atoms) { mem.new_atom_table() } else { unsafe { atoms } }
	mut remap := []mem.AtomId{len: snap.snap_strings.len}
	for i in 1 .. snap.snap_strings.len {
		remap[i] = eff_atoms.intern(snap.snap_strings[i])
	}

	mut words := clone_u32_if_nonempty(snap.pool_words)
	for w_idx in snap.ident_word_offsets {
		snap_id := words[w_idx]
		if snap_id < u32(remap.len) {
			words[w_idx] = u32(remap[snap_id])
		}
	}

	mut idents := []mem.AtomId{cap: snap.identifiers.len}
	for sid in snap.identifiers {
		if sid < u32(remap.len) {
			idents << remap[sid]
		}
	}

	diags_copy := clone_diags(snap.parse_diagnostics, file_id, file_name)

	lm_starts := clone_i32_if_nonempty(snap.line_starts)
	lm := diag.LineMap{
		line_starts: lm_starts
		is_ascii:    snap.line_is_ascii
	}

	mut list_nodes_copy := clone_u32_if_nonempty(snap.list_nodes)
	if list_nodes_copy.len > 0 {
		unsafe {
			_ = list_nodes_copy[0..0]
		}
	}

	mut sf := &ast.SourceFileData{
		file_id:                    file_id
		file_name:                  file_name
		path:                       path
		text:                       text
		line_map:                   lm
		line_starts:                lm_starts
		root:                       snap.sf_root
		script_kind:                snap.script_kind
		language_variant:           snap.language_variant
		parse_diagnostics:          diags_copy
		identifiers:                idents
		referenced_files:           clone_file_refs(snap.referenced_files)
		type_reference_directives:  clone_file_refs(snap.type_reference_directives)
		lib_directives:             clone_file_refs(snap.lib_directives)
		amd_dependencies:           clone_string_array(snap.amd_dependencies)
		imports:                    clone_u32_if_nonempty(snap.imports)
		module_augmentations:       clone_u32_if_nonempty(snap.module_augmentations)
		ambient_module_names:       clone_string_array(snap.ambient_module_names)
		comment_directives:         if snap.comment_directives.len > 0 {
			snap.comment_directives.clone()
		} else {
			[]ast.CommentDirective{}
		}
		pragmas:                    clone_pragmas(snap.pragmas)
		check_js_directive:         if snap.has_check_js_directive {
			snap.check_js_directive
		} else {
			?ast.CheckJsDirective(none)
		}
		is_declaration_file:        snap.is_declaration_file
		external_module_indicator:  snap.external_module_indicator
		common_js_module_indicator: snap.common_js_module_indicator
		node_count:                 snap.node_count
		identifier_count:           snap.identifier_count
		has_decorated_parameter:    snap.has_decorated_parameter
		has_enum_declaration:       snap.has_enum_declaration
		export_statements:          snap.export_statements
		has_arguments_identifier:   snap.has_arguments_identifier
		tree:                       ast.AstTree{
			pool:       mem.NodeSlabPool{
				words: words
				count: snap.pool_count
			}
			list_metas: if snap.list_metas.len > 0 {
				snap.list_metas.clone()
			} else {
				[]ast.NodeListMeta{}
			}
			list_nodes: list_nodes_copy
			texts:      clone_string_array(snap.texts)
			atoms:      eff_atoms
			next_id:    snap.next_id
			frozen:     true
		}
		frozen:                     true
	}

	mut decl_arena := clone_u32_if_nonempty(snap.flat_decls)
	mut syms := []binder.SymbolData{cap: snap.symbols.len}
	for sym in snap.symbols {
		sid := sym.name_atom
		mapped_atom := if sid < u32(remap.len) { remap[sid] } else { mem.empty_atom_id }
		decls := if sym.decl_len > 0 {
			unsafe { decl_arena[int(sym.decl_off)..int(sym.decl_off + sym.decl_len)] }
		} else {
			[]mem.NodeId{}
		}
		syms << binder.SymbolData{
			flags:             sym.flags
			check_flags:       sym.check_flags
			name_atom:         mapped_atom
			value_declaration: sym.value_declaration
			declarations:      decls
			members:           sym.members
			exports:           sym.exports
			parent:            sym.parent
			export_symbol:     sym.export_symbol
		}
	}

	mut tables := []binder.SymbolTableData{cap: snap.symbol_tables.len}
	for st in snap.symbol_tables {
		mut t_entries := mem.new_flat_map_u32(st.keys.len)
		mut t_keys := []mem.AtomId{cap: st.keys.len}
		for i, sk in st.keys {
			mapped := if sk < u32(remap.len) { remap[sk] } else { mem.empty_atom_id }
			t_keys << mapped
			t_entries.set(u32(mapped), st.vals[i])
		}
		tables << binder.SymbolTableData{
			entries: t_entries
			keys:    t_keys
		}
	}

	mut flows := []binder.FlowNode{cap: snap.flows.len}
	mut list_buf := []mem.FlowId{cap: snap.flat_antecedents.len + snap.flat_reduce_antecedents.len}
	for fl in snap.flows {
		mut l_start := u32(0)
		mut l_len := u16(0)
		if fl.red_len > 0 {
			l_start = u32(list_buf.len)
			l_len = u16(fl.red_len)
			list_buf << snap.flat_reduce_antecedents[int(fl.red_off)..int(fl.red_off + fl.red_len)]
		} else if fl.ant_len > 0 {
			l_start = u32(list_buf.len)
			l_len = u16(fl.ant_len)
			list_buf << snap.flat_antecedents[int(fl.ant_off)..int(fl.ant_off + fl.ant_len)]
		}
		flows << binder.FlowNode{
			flags:            fl.flags
			node:             fl.node
			flow_container:   fl.flow_container
			antecedent:       fl.antecedent
			switch_statement: fl.switch_statement
			clause_start:     fl.clause_start
			clause_end:       fl.clause_end
			reduce_target:    fl.reduce_target
			list_start:       l_start
			list_len:         l_len
			list_cap:         l_len
		}
	}

	b_diags := clone_diags(snap.bind_diagnostics, file_id, file_name)

	bf := &binder.BoundFile{
		sf:                         sf
		atoms:                      eff_atoms
		symbols:                    binder.SymbolSlab{
			items: syms
		}
		decl_arena:                 decl_arena
		symbol_tables:              binder.SymbolTablePool{
			tables: tables
		}
		node_to_symbol:             populate_node_pairs(snap.node_to_symbol)
		node_to_local_symbol:       populate_node_pairs(snap.node_to_local_symbol)
		node_to_locals:             populate_node_pairs(snap.node_to_locals)
		node_to_next_container:     populate_node_pairs(snap.node_to_next_container)
		node_to_flow:               populate_node_pairs(snap.node_to_flow)
		node_to_end_flow:           populate_node_pairs(snap.node_to_end_flow)
		node_to_return_flow:        populate_node_pairs(snap.node_to_return_flow)
		node_to_fallthrough_flow:   populate_node_pairs(snap.node_to_fallthrough_flow)
		added_node_flags:           populate_node_pairs(snap.added_node_flags)
		cleared_node_flags:         populate_node_pairs(snap.cleared_node_flags)
		flows:                      binder.FlowPool{
			nodes:    flows
			list_buf: list_buf
		}
		bind_diagnostics:           b_diags
		symbol:                     snap.bf_symbol
		locals:                     snap.bf_locals
		global_exports:             snap.bf_global_exports
		ambient_modules:            clone_ambient_modules(snap.ambient_modules)
		pattern_ambient_modules:    clone_pattern_ambient_modules(snap.pattern_ambient_modules)
		module_augmentations:       clone_u32_if_nonempty(snap.bf_module_augmentations)
		module_export_symbols:      clone_u32_if_nonempty(snap.module_export_symbols)
		js_doc_throws:              if snap.js_doc_throws.len > 0 {
			snap.js_doc_throws.clone()
		} else {
			[]binder.JSDocThrowsInfo{}
		}
		node_to_jsdoc_throws:       populate_node_pairs(snap.node_to_jsdoc_throws)
		external_module_indicator:  snap.bf_ext_mod_indicator
		common_js_module_indicator: snap.bf_cjs_mod_indicator
		has_expando_assignments:    snap.has_expando_assignments
		assignments:                if snap.assignments.len > 0 {
			snap.assignments.clone()
		} else {
			[]binder.AssignmentInfo{}
		}
		private_name_classes:       clone_u32_if_nonempty(snap.private_name_classes)
		symbol_count:               snap.symbol_count
		flow_count:                 snap.flow_count
		unreachable_flow:           snap.unreachable_flow
	}

	return sf, bf
}

// ============================================================================
// Binary .klib Codec
// ============================================================================

struct BinWriter {
mut:
	buf []u8
}

@[inline]
fn (mut w BinWriter) u8(v u8) {
	w.buf << v
}

@[inline]
fn (mut w BinWriter) bool(v bool) {
	w.buf << if v { u8(1) } else { u8(0) }
}

@[inline]
fn (mut w BinWriter) u16(v u16) {
	w.buf << u8(v)
	w.buf << u8(v >> 8)
}

@[inline]
fn (mut w BinWriter) u32(v u32) {
	w.buf << u8(v)
	w.buf << u8(v >> 8)
	w.buf << u8(v >> 16)
	w.buf << u8(v >> 24)
}

@[inline]
fn (mut w BinWriter) i32(v i32) {
	w.u32(u32(v))
}

@[inline]
fn (mut w BinWriter) u64(v u64) {
	w.u32(u32(v))
	w.u32(u32(v >> 32))
}

fn (mut w BinWriter) write_str(s string) {
	w.u32(u32(s.len))
	if s != '' {
		old := w.buf.len
		unsafe {
			w.buf.grow_len(s.len)
			C.memcpy(&w.buf[old], s.str, s.len)
		}
	}
}

fn (mut w BinWriter) u32_arr(arr []u32) {
	w.u32(u32(arr.len))
	if arr.len > 0 {
		bytes := arr.len * 4
		old := w.buf.len
		unsafe {
			w.buf.grow_len(bytes)
			C.memcpy(&w.buf[old], arr.data, bytes)
		}
	}
}

fn (mut w BinWriter) i32_arr(arr []i32) {
	w.u32(u32(arr.len))
	if arr.len > 0 {
		bytes := arr.len * 4
		old := w.buf.len
		unsafe {
			w.buf.grow_len(bytes)
			C.memcpy(&w.buf[old], arr.data, bytes)
		}
	}
}

fn (mut w BinWriter) pairs(arr []SnapshotPair) {
	w.u32(u32(arr.len))
	for p in arr {
		w.u32(p.key)
		w.u32(p.val)
	}
}

fn (mut w BinWriter) file_refs(refs []ast.FileReference) {
	w.u32(u32(refs.len))
	for r in refs {
		w.i32(r.range.pos)
		w.i32(r.range.end)
		w.write_str(r.file_name)
		w.i32(int(r.resolution_mode))
		w.bool(r.preserve)
	}
}

fn (mut w BinWriter) diags(ds []diag.Diagnostic) {
	w.u32(u32(ds.len))
	for d in ds {
		w.i32(d.start)
		w.i32(d.length)
		w.u32(d.code)
		w.u8(u8(d.category))
		w.write_str(d.source)
		w.write_str(d.message)
		w.write_str(d.message_key)
		w.u32(u32(d.message_args.len))
		for a in d.message_args {
			w.write_str(a)
		}
	}
}

// encode_lib_snapshot serializes a LibSnapshot into `.klib` binary format.
pub fn encode_lib_snapshot(s &LibSnapshot) []u8 {
	mut w := BinWriter{
		buf: []u8{cap: 65536}
	}
	for b in klib_magic {
		w.u8(b)
	}
	w.u32(klib_version)
	w.write_str(s.lib_name)
	w.i32(s.target)
	w.u64(s.text_len)
	w.u64(s.hash0)
	w.u64(s.hash1)

	w.u32(u32(s.snap_strings.len))
	for st in s.snap_strings {
		w.write_str(st)
	}
	w.u32_arr(s.ident_word_offsets)
	w.u32_arr(s.pool_words)
	w.u32(s.pool_count)
	w.u32(s.next_id)

	w.u32(u32(s.list_metas.len))
	for lm in s.list_metas {
		w.i32(lm.pos)
		w.i32(lm.end)
		w.u32(lm.start)
		w.u32(lm.len)
		w.u32(u32(lm.modifier_flags))
	}
	w.u32_arr(s.list_nodes)
	w.u32(u32(s.texts.len))
	for t in s.texts {
		w.write_str(t)
	}

	w.u32(s.sf_root)
	w.i32_arr(s.line_starts)
	w.bool(s.line_is_ascii)
	w.i32(int(s.script_kind))
	w.u8(u8(s.language_variant))
	w.bool(s.is_declaration_file)
	w.i32(s.node_count)
	w.i32(s.identifier_count)
	w.bool(s.has_decorated_parameter)
	w.bool(s.has_enum_declaration)
	w.i32(s.export_statements)
	w.bool(s.has_arguments_identifier)
	w.u32(s.external_module_indicator)
	w.u32(s.common_js_module_indicator)
	w.u32_arr(s.identifiers)
	w.file_refs(s.referenced_files)
	w.file_refs(s.type_reference_directives)
	w.file_refs(s.lib_directives)
	w.u32(u32(s.amd_dependencies.len))
	for ad in s.amd_dependencies {
		w.write_str(ad)
	}
	w.u32_arr(s.imports)
	w.u32_arr(s.module_augmentations)
	w.u32(u32(s.ambient_module_names.len))
	for am in s.ambient_module_names {
		w.write_str(am)
	}
	w.u32(u32(s.comment_directives.len))
	for cd in s.comment_directives {
		w.i32(cd.loc.pos)
		w.i32(cd.loc.end)
		w.u8(u8(cd.kind))
	}
	w.u32(u32(s.pragmas.len))
	for pr in s.pragmas {
		w.write_str(pr.name)
		w.i32(pr.range.pos)
		w.i32(pr.range.end)
		w.u16(u16(pr.kind))
		w.u32(u32(pr.args.len))
		for pa in pr.args {
			w.write_str(pa.name)
			w.write_str(pa.value)
			w.i32(pa.range.pos)
			w.i32(pa.range.end)
		}
	}
	w.bool(s.has_check_js_directive)
	if s.has_check_js_directive {
		w.bool(s.check_js_directive.enabled)
		w.i32(s.check_js_directive.range.pos)
		w.i32(s.check_js_directive.range.end)
	}
	w.diags(s.parse_diagnostics)

	// BoundFile
	w.u32(u32(s.symbols.len))
	for sym in s.symbols {
		w.u32(u32(sym.flags))
		w.u32(u32(sym.check_flags))
		w.u32(sym.name_atom)
		w.u32(sym.value_declaration)
		w.u32(sym.decl_off)
		w.u32(sym.decl_len)
		w.u32(u32(sym.members))
		w.u32(u32(sym.exports))
		w.u32(sym.parent)
		w.u32(sym.export_symbol)
	}
	w.u32_arr(s.flat_decls)
	w.u32(u32(s.symbol_tables.len))
	for st in s.symbol_tables {
		w.u32_arr(st.keys)
		w.u32_arr(st.vals)
	}
	w.pairs(s.node_to_symbol)
	w.pairs(s.node_to_local_symbol)
	w.pairs(s.node_to_locals)
	w.pairs(s.node_to_next_container)
	w.pairs(s.node_to_flow)
	w.pairs(s.node_to_end_flow)
	w.pairs(s.node_to_return_flow)
	w.pairs(s.node_to_fallthrough_flow)
	w.pairs(s.added_node_flags)
	w.pairs(s.cleared_node_flags)
	w.pairs(s.node_to_jsdoc_throws)
	w.u32(u32(s.flows.len))
	for fl in s.flows {
		w.u32(u32(fl.flags))
		w.u32(fl.node)
		w.u32(fl.flow_container)
		w.u32(fl.antecedent)
		w.u32(fl.ant_off)
		w.u32(fl.ant_len)
		w.u32(fl.switch_statement)
		w.i32(fl.clause_start)
		w.i32(fl.clause_end)
		w.u32(fl.reduce_target)
		w.u32(fl.red_off)
		w.u32(fl.red_len)
	}
	w.u32_arr(s.flat_antecedents)
	w.u32_arr(s.flat_reduce_antecedents)
	w.diags(s.bind_diagnostics)
	w.u32(s.bf_symbol)
	w.u32(u32(s.bf_locals))
	w.u32(u32(s.bf_global_exports))
	w.u32(u32(s.ambient_modules.len))
	for am in s.ambient_modules {
		w.write_str(am.name)
		w.u32(am.node)
		w.u32(am.symbol)
	}
	w.u32(u32(s.pattern_ambient_modules.len))
	for pam in s.pattern_ambient_modules {
		w.write_str(pam.pattern.text)
		w.i32(pam.pattern.star_index)
		w.u32(pam.symbol)
	}
	w.u32_arr(s.bf_module_augmentations)
	w.u32_arr(s.module_export_symbols)
	w.u32(u32(s.js_doc_throws.len))
	for jt in s.js_doc_throws {
		w.u32(jt.host_node)
		w.u32(jt.tag_node)
		w.u32(jt.type_node)
	}
	w.u32(s.bf_ext_mod_indicator)
	w.u32(s.bf_cjs_mod_indicator)
	w.bool(s.has_expando_assignments)
	w.u32(u32(s.assignments.len))
	for a in s.assignments {
		w.i32(a.pos)
		w.u32(a.node)
	}
	w.u32_arr(s.private_name_classes)
	w.u32(s.symbol_count)
	w.u32(s.flow_count)
	w.u32(s.unreachable_flow)

	return w.buf
}

struct BinReader {
	data []u8
mut:
	pos int
}

fn (mut r BinReader) need(n int) ! {
	if n < 0 || r.pos + n > r.data.len {
		return error('klib: truncated snapshot')
	}
}

fn (mut r BinReader) u8() !u8 {
	r.need(1)!
	v := r.data[r.pos]
	r.pos++
	return v
}

fn (mut r BinReader) bool() !bool {
	return r.u8()! != 0
}

fn (mut r BinReader) u16() !u16 {
	r.need(2)!
	v := u16(r.data[r.pos]) | (u16(r.data[r.pos + 1]) << 8)
	r.pos += 2
	return v
}

fn (mut r BinReader) u32() !u32 {
	r.need(4)!
	v := u32(r.data[r.pos]) | (u32(r.data[r.pos + 1]) << 8) | (u32(r.data[r.pos + 2]) << 16) | (u32(r.data[r.pos + 3]) << 24)
	r.pos += 4
	return v
}

fn (mut r BinReader) i32() !i32 {
	return i32(r.u32()!)
}

fn (mut r BinReader) u64() !u64 {
	lo := u64(r.u32()!)
	hi := u64(r.u32()!)
	return lo | (hi << 32)
}

fn (mut r BinReader) read_str() !string {
	n := int(r.u32()!)
	r.need(n)!
	if n == 0 {
		return ''
	}
	s := r.data[r.pos..r.pos + n].bytestr()
	r.pos += n
	return s
}

fn (mut r BinReader) u32_arr() ![]u32 {
	n := int(r.u32()!)
	r.need(n * 4)!
	mut arr := []u32{len: n}
	if n > 0 {
		unsafe {
			C.memcpy(arr.data, &r.data[r.pos], n * 4)
		}
		r.pos += n * 4
	}
	return arr
}

fn (mut r BinReader) i32_arr() ![]i32 {
	n := int(r.u32()!)
	r.need(n * 4)!
	mut arr := []i32{len: n}
	if n > 0 {
		unsafe {
			C.memcpy(arr.data, &r.data[r.pos], n * 4)
		}
		r.pos += n * 4
	}
	return arr
}

fn (mut r BinReader) pairs() ![]SnapshotPair {
	n := int(r.u32()!)
	mut arr := []SnapshotPair{cap: n}
	for _ in 0 .. n {
		k := r.u32()!
		v := r.u32()!
		arr << SnapshotPair{
			key: k
			val: v
		}
	}
	return arr
}

fn (mut r BinReader) file_refs() ![]ast.FileReference {
	n := int(r.u32()!)
	mut refs := []ast.FileReference{cap: n}
	for _ in 0 .. n {
		pos := r.i32()!
		end := r.i32()!
		fname := r.read_str()!
		mode := unsafe { ast.ResolutionMode(r.i32()!) }
		pres := r.bool()!
		refs << ast.FileReference{
			range:           ast.TextRange{
				pos: pos
				end: end
			}
			file_name:       fname
			resolution_mode: mode
			preserve:        pres
		}
	}
	return refs
}

fn (mut r BinReader) diags() ![]diag.Diagnostic {
	n := int(r.u32()!)
	mut ds := []diag.Diagnostic{cap: n}
	for _ in 0 .. n {
		start := r.i32()!
		len := r.i32()!
		code := r.u32()!
		cat := unsafe { diag.DiagnosticCategory(r.u8()!) }
		src := r.read_str()!
		msg := r.read_str()!
		key := r.read_str()!
		an := int(r.u32()!)
		mut args := []string{cap: an}
		for _ in 0 .. an {
			args << r.read_str()!
		}
		ds << diag.Diagnostic{
			start:        start
			length:       len
			code:         code
			category:     cat
			source:       src
			message:      msg
			message_key:  key
			message_args: args
		}
	}
	return ds
}

// decode_lib_snapshot deserializes a `.klib` binary buffer into a LibSnapshot.
pub fn decode_lib_snapshot(data []u8) !&LibSnapshot {
	mut r := BinReader{
		data: data
	}
	r.need(4)!
	if data[0] != klib_magic[0] || data[1] != klib_magic[1] || data[2] != klib_magic[2]
		|| data[3] != klib_magic[3] {
		return error('klib: bad magic')
	}
	r.pos = 4
	ver := r.u32()!
	if ver != klib_version {
		return error('klib: unsupported version ${ver}')
	}
	lib_name := r.read_str()!
	target := r.i32()!
	text_len := r.u64()!
	hash0 := r.u64()!
	hash1 := r.u64()!

	sn := int(r.u32()!)
	mut snap_strings := []string{cap: sn}
	for _ in 0 .. sn {
		snap_strings << r.read_str()!
	}
	ident_word_offsets := r.u32_arr()!
	pool_words := r.u32_arr()!
	pool_count := r.u32()!
	next_id := r.u32()!

	lmn := int(r.u32()!)
	mut list_metas := []ast.NodeListMeta{cap: lmn}
	for _ in 0 .. lmn {
		list_metas << ast.NodeListMeta{
			pos:            r.i32()!
			end:            r.i32()!
			start:          r.u32()!
			len:            r.u32()!
			modifier_flags: ast.ModifierFlags(r.u32()!)
		}
	}
	list_nodes := r.u32_arr()!
	tn := int(r.u32()!)
	mut texts := []string{cap: tn}
	for _ in 0 .. tn {
		texts << r.read_str()!
	}

	sf_root := mem.NodeId(r.u32()!)
	line_starts := r.i32_arr()!
	line_is_ascii := r.bool()!
	script_kind := unsafe { ast.ScriptKind(r.i32()!) }
	language_variant := unsafe { ast.LanguageVariant(r.u8()!) }
	is_declaration_file := r.bool()!
	node_count := r.i32()!
	identifier_count := r.i32()!
	has_decorated_parameter := r.bool()!
	has_enum_declaration := r.bool()!
	export_statements := r.i32()!
	has_arguments_identifier := r.bool()!
	external_module_indicator := r.u32()!
	common_js_module_indicator := r.u32()!
	identifiers := r.u32_arr()!
	referenced_files := r.file_refs()!
	type_reference_directives := r.file_refs()!
	lib_directives := r.file_refs()!
	adn := int(r.u32()!)
	mut amd_deps := []string{cap: adn}
	for _ in 0 .. adn {
		amd_deps << r.read_str()!
	}
	imports := r.u32_arr()!
	module_augmentations := r.u32_arr()!
	amn := int(r.u32()!)
	mut ambient_module_names := []string{cap: amn}
	for _ in 0 .. amn {
		ambient_module_names << r.read_str()!
	}
	cdn := int(r.u32()!)
	mut comment_directives := []ast.CommentDirective{cap: cdn}
	for _ in 0 .. cdn {
		comment_directives << ast.CommentDirective{
			loc:  ast.TextRange{
				pos: r.i32()!
				end: r.i32()!
			}
			kind: unsafe { ast.CommentDirectiveKind(r.u8()!) }
		}
	}
	prn := int(r.u32()!)
	mut pragmas := []ast.Pragma{cap: prn}
	for _ in 0 .. prn {
		pname := r.read_str()!
		ppos := r.i32()!
		pend := r.i32()!
		pkind := unsafe { ast.SyntaxKind(r.u16()!) }
		pan := int(r.u32()!)
		mut pargs := []ast.PragmaArgument{cap: pan}
		for _ in 0 .. pan {
			pargs << ast.PragmaArgument{
				name:  r.read_str()!
				value: r.read_str()!
				range: ast.TextRange{
					pos: r.i32()!
					end: r.i32()!
				}
			}
		}
		pragmas << ast.Pragma{
			name:  pname
			args:  pargs
			range: ast.TextRange{
				pos: ppos
				end: pend
			}
			kind:  pkind
		}
	}
	has_check_js := r.bool()!
	mut check_js := ast.CheckJsDirective{}
	if has_check_js {
		check_js = ast.CheckJsDirective{
			enabled: r.bool()!
			range:   ast.TextRange{
				pos: r.i32()!
				end: r.i32()!
			}
		}
	}
	parse_diagnostics := r.diags()!

	sym_n := int(r.u32()!)
	mut symbols := []SnapSymbolData{cap: sym_n}
	for _ in 0 .. sym_n {
		symbols << SnapSymbolData{
			flags:             binder.SymbolFlags(r.u32()!)
			check_flags:       binder.CheckFlags(r.u32()!)
			name_atom:         r.u32()!
			value_declaration: mem.NodeId(r.u32()!)
			decl_off:          r.u32()!
			decl_len:          r.u32()!
			members:           binder.SymbolTableId(r.u32()!)
			exports:           binder.SymbolTableId(r.u32()!)
			parent:            mem.SymbolId(r.u32()!)
			export_symbol:     mem.SymbolId(r.u32()!)
		}
	}
	flat_decls := r.u32_arr()!
	tbl_n := int(r.u32()!)
	mut symbol_tables := []SnapshotSymbolTable{cap: tbl_n}
	for _ in 0 .. tbl_n {
		symbol_tables << SnapshotSymbolTable{
			keys: r.u32_arr()!
			vals: r.u32_arr()!
		}
	}

	node_to_symbol := r.pairs()!
	node_to_local_symbol := r.pairs()!
	node_to_locals := r.pairs()!
	node_to_next_container := r.pairs()!
	node_to_flow := r.pairs()!
	node_to_end_flow := r.pairs()!
	node_to_return_flow := r.pairs()!
	node_to_fallthrough_flow := r.pairs()!
	added_node_flags := r.pairs()!
	cleared_node_flags := r.pairs()!
	node_to_jsdoc_throws := r.pairs()!

	fl_n := int(r.u32()!)
	mut flows := []SnapFlowNode{cap: fl_n}
	for _ in 0 .. fl_n {
		flows << SnapFlowNode{
			flags:            binder.FlowFlags(r.u32()!)
			node:             mem.NodeId(r.u32()!)
			flow_container:   mem.NodeId(r.u32()!)
			antecedent:       mem.FlowId(r.u32()!)
			ant_off:          r.u32()!
			ant_len:          r.u32()!
			switch_statement: mem.NodeId(r.u32()!)
			clause_start:     r.i32()!
			clause_end:       r.i32()!
			reduce_target:    mem.FlowId(r.u32()!)
			red_off:          r.u32()!
			red_len:          r.u32()!
		}
	}
	flat_antecedents := r.u32_arr()!
	flat_reduce_antecedents := r.u32_arr()!
	bind_diagnostics := r.diags()!
	bf_symbol := r.u32()!
	bf_locals := binder.SymbolTableId(r.u32()!)
	bf_global_exports := binder.SymbolTableId(r.u32()!)

	am_info_n := int(r.u32()!)
	mut ambient_modules := []binder.AmbientModuleInfo{cap: am_info_n}
	for _ in 0 .. am_info_n {
		ambient_modules << binder.AmbientModuleInfo{
			name:   r.read_str()!
			node:   r.u32()!
			symbol: r.u32()!
		}
	}
	pam_n := int(r.u32()!)
	mut pattern_ambient_modules := []binder.PatternAmbientModule{cap: pam_n}
	for _ in 0 .. pam_n {
		pattern_ambient_modules << binder.PatternAmbientModule{
			pattern: tsmod.Pattern{
				text:       r.read_str()!
				star_index: r.i32()!
			}
			symbol:  r.u32()!
		}
	}
	bf_module_augmentations := r.u32_arr()!
	module_export_symbols := r.u32_arr()!
	jt_n := int(r.u32()!)
	mut js_doc_throws := []binder.JSDocThrowsInfo{cap: jt_n}
	for _ in 0 .. jt_n {
		js_doc_throws << binder.JSDocThrowsInfo{
			host_node: r.u32()!
			tag_node:  r.u32()!
			type_node: r.u32()!
		}
	}
	bf_ext_mod_indicator := r.u32()!
	bf_cjs_mod_indicator := r.u32()!
	has_expando_assignments := r.bool()!
	asgn_n := int(r.u32()!)
	mut assignments := []binder.AssignmentInfo{cap: asgn_n}
	for _ in 0 .. asgn_n {
		assignments << binder.AssignmentInfo{
			pos:  r.i32()!
			node: r.u32()!
		}
	}
	private_name_classes := r.u32_arr()!
	symbol_count := r.u32()!
	flow_count := r.u32()!
	unreachable_flow := r.u32()!

	return &LibSnapshot{
		lib_name:                   lib_name
		target:                     target
		text_len:                   text_len
		hash0:                      hash0
		hash1:                      hash1
		snap_strings:               snap_strings
		ident_word_offsets:         ident_word_offsets
		pool_words:                 pool_words
		pool_count:                 pool_count
		next_id:                    next_id
		list_metas:                 list_metas
		list_nodes:                 list_nodes
		texts:                      texts
		sf_root:                    sf_root
		line_starts:                line_starts
		line_is_ascii:              line_is_ascii
		script_kind:                script_kind
		language_variant:           language_variant
		is_declaration_file:        is_declaration_file
		node_count:                 node_count
		identifier_count:           identifier_count
		has_decorated_parameter:    has_decorated_parameter
		has_enum_declaration:       has_enum_declaration
		export_statements:          export_statements
		has_arguments_identifier:   has_arguments_identifier
		external_module_indicator:  external_module_indicator
		common_js_module_indicator: common_js_module_indicator
		identifiers:                identifiers
		referenced_files:           referenced_files
		type_reference_directives:  type_reference_directives
		lib_directives:             lib_directives
		amd_dependencies:           amd_deps
		imports:                    imports
		module_augmentations:       module_augmentations
		ambient_module_names:       ambient_module_names
		comment_directives:         comment_directives
		pragmas:                    pragmas
		has_check_js_directive:     has_check_js
		check_js_directive:         check_js
		parse_diagnostics:          parse_diagnostics
		symbols:                    symbols
		flat_decls:                 flat_decls
		symbol_tables:              symbol_tables
		node_to_symbol:             node_to_symbol
		node_to_local_symbol:       node_to_local_symbol
		node_to_locals:             node_to_locals
		node_to_next_container:     node_to_next_container
		node_to_flow:               node_to_flow
		node_to_end_flow:           node_to_end_flow
		node_to_return_flow:        node_to_return_flow
		node_to_fallthrough_flow:   node_to_fallthrough_flow
		added_node_flags:           added_node_flags
		cleared_node_flags:         cleared_node_flags
		node_to_jsdoc_throws:       node_to_jsdoc_throws
		flows:                      flows
		flat_antecedents:           flat_antecedents
		flat_reduce_antecedents:    flat_reduce_antecedents
		bind_diagnostics:           bind_diagnostics
		bf_symbol:                  bf_symbol
		bf_locals:                  bf_locals
		bf_global_exports:          bf_global_exports
		ambient_modules:            ambient_modules
		pattern_ambient_modules:    pattern_ambient_modules
		bf_module_augmentations:    bf_module_augmentations
		module_export_symbols:      module_export_symbols
		js_doc_throws:              js_doc_throws
		bf_ext_mod_indicator:       bf_ext_mod_indicator
		bf_cjs_mod_indicator:       bf_cjs_mod_indicator
		has_expando_assignments:    has_expando_assignments
		assignments:                assignments
		private_name_classes:       private_name_classes
		symbol_count:               symbol_count
		flow_count:                 flow_count
		unreachable_flow:           unreachable_flow
	}
}
