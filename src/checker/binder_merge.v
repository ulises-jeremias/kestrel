module checker

import ast
import binder
import diag
import fs
import mem
import module as tsmod
import sync
import sync.stdatomic

pub struct SymbolDecl {
pub:
	file_id   mem.FileId
	node      mem.NodeId
	local_sym mem.SymbolId
}

pub struct SymbolChildEdge {
pub mut:
	name_atom mem.AtomId
	target    GlobalSymbolId
	next      u32
}

const empty_symbol_decls = []SymbolDecl{}

struct SymbolDeclChunk {
mut:
	data &SymbolDecl = unsafe { nil }
	len  int
	cap  int
}

struct SymbolDeclArena {
mut:
	chunks []SymbolDeclChunk
}

@[inline]
fn (mut a SymbolDeclArena) alloc_span(n int) (u32, u32) {
	if n <= 0 {
		return 0, 0
	}
	if a.chunks.len == 0 {
		cap := if n > 65536 { n } else { 65536 }
		a.chunks << SymbolDeclChunk{
			data: mem.alloc_noscan_array[SymbolDecl](cap)
			len:  0
			cap:  cap
		}
	}
	mut c := &a.chunks[a.chunks.len - 1]
	if c.len + n > c.cap {
		cap := if n > 65536 { n } else { 65536 }
		a.chunks << SymbolDeclChunk{
			data: mem.alloc_noscan_array[SymbolDecl](cap)
			len:  0
			cap:  cap
		}
		c = &a.chunks[a.chunks.len - 1]
	}
	c_idx := u32(a.chunks.len - 1)
	off := u32(c.len)
	c.len += n
	return (c_idx << 20) | off, u32(n)
}

@[inline]
fn (a &SymbolDeclArena) get_span(start u32, len u32) []SymbolDecl {
	if len == 0 {
		return unsafe { empty_symbol_decls }
	}
	c_idx := int(start >> 20)
	off := int(start & 0xfffff)
	if c_idx >= a.chunks.len {
		return unsafe { empty_symbol_decls }
	}
	c := a.chunks[c_idx]
	return unsafe {
		array{
			data:         &SymbolDecl(c.data) + off
			len:          int(len)
			cap:          int(len)
			element_size: int(sizeof(SymbolDecl))
			flags:        .noscan_data | .is_slice
		}
	}
}

fn (mut a SymbolDeclArena) free() {
	for c in a.chunks {
		if !isnil(c.data) {
			mem.free_noscan(c.data)
		}
	}
	unsafe {
		a.chunks.free()
	}
}

pub const use_inline_dlen1 = true

pub struct CompactGlobalSymbol {
pub mut:
	flags         binder.SymbolFlags
	name_atom     mem.AtomId
	value_file    mem.FileId
	value_decl    mem.NodeId
	decl_start    u32
	decl_len      u32
	first_member  u32
	first_export  u32
	parent        GlobalSymbolId
	export_symbol GlobalSymbolId
	is_builtin    bool
	decl_inline   bool
}

pub struct GlobalSymbolData {
pub mut:
	id            GlobalSymbolId
	flags         binder.SymbolFlags
	name_atom     mem.AtomId
	name          string
	value_file    mem.FileId
	value_decl    mem.NodeId
	declarations  []SymbolDecl
	first_member  u32
	last_member   u32
	first_export  u32
	last_export   u32
	parent        GlobalSymbolId
	export_symbol GlobalSymbolId
	is_builtin    bool
	builtin_kind  string
}

pub struct PatternAmbientEntry {
pub:
	pattern tsmod.Pattern
	symbol  GlobalSymbolId
}

struct EdgeKV {
	key    u64
	target GlobalSymbolId
}

struct ImportPair {
	key u64
	dst mem.FileId
}

struct MergeWorkerOutput {
mut:
	mem_kvs         &EdgeKV = unsafe { nil }
	mem_len         int
	mem_cap         int
	exp_kvs         &EdgeKV = unsafe { nil }
	exp_len         int
	exp_cap         int
	edge_init_start u32
	edge_init_end   u32
	edge_init_dir   &voidptr = unsafe { nil }
	pad             [10]u64
}

@[nocopy]
pub struct ProgramEnv {
pub mut:
	atoms                       &mem.AtomTable = unsafe { nil }
	options                     tsmod.CompilerOptions
	files                       []&ast.SourceFileData
	bound_files                 []&binder.BoundFile
	file_idx_by_id              mem.FlatMapU32 // FileId -> 0-based index in files
	file_by_path                map[string]mem.FileId
	file_by_path_hash           mem.FlatMapU64[u32] // path_hash64 -> f_idx + 1 (0xFFFFFFFF = map fallback)
	file_by_path_mu             sync.Mutex
	file_by_path_ready          u64
	symbols                     []CompactGlobalSymbol // indexed by GlobalSymbolId (0 = nil)
	local_to_global_flat        &u32 = unsafe { nil } // flat unmanaged array (fallback when !identity_local_to_global)
	local_to_global_cap         int
	global_overrides            mem.FlatMapU32 // sparse off -> GlobalSymbolId overrides when identity_local_to_global
	file_sym_base               []u32
	file_sym_len                []u32
	member_map                  mem.FlatMapU64[GlobalSymbolId] // (u64(sym_id) << 32) | u64(atom) -> target GlobalSymbolId
	export_map                  mem.FlatMapU64[GlobalSymbolId] // (u64(sym_id) << 32) | u64(atom) -> target GlobalSymbolId
	child_edges                 PageSlab[SymbolChildEdge]
	child_edges_mu              sync.Mutex
	decl_arena                  SymbolDeclArena
	decl_arena_mu               sync.Mutex
	globals                     map[mem.AtomId]GlobalSymbolId
	globals_fast                mem.FlatMapU32
	ambient_modules             map[string]GlobalSymbolId
	pattern_ambient_modules     []PatternAmbientEntry
	module_symbols              []GlobalSymbolId           // per file_idx: module GlobalSymbolId
	resolved_imports            map[u64]mem.FileId         // kept empty for legacy .free(); lookups use resolved_import_nodes
	resolved_import_nodes       mem.FlatMapU64[mem.FileId] // (u64(file_id) << 32) | u64(specifier_or_import_node) -> target FileId
	resolved_import_pairs       &ImportPair = unsafe { nil }
	resolved_import_pairs_len   int
	resolved_import_specs       mem.FlatMapU64[mem.FileId] // (u64(file_id) << 32) | u64(spec_atom) -> target FileId
	resolved_import_specs_mu    sync.Mutex
	resolved_import_specs_ready u64
	bare_spec_to_fid            map[string]mem.FileId // bare module specifier -> first resolved target FileId
	bare_spec_ready             bool
	merge_diagnostics           []diag.Diagnostic
	total_identifiers           u64
	unmanaged_symbols           bool
	identity_local_to_global    bool
	owned_atoms                 &mem.AtomTable = unsafe { nil }
	last_edge_map               mem.FlatMapU32 // (u32(gid) << 1) | u32(is_export) -> tail SymbolChildEdge id
	next_merge_pad              [7]u64
	next_merge_sym              u64
}

// should_populate_sym_arena avoids single-threaded MADV_POPULATE_WRITE stalls
// on very large symbol arenas (>= 80 MiB, e.g. vscode ~114 MiB) where parallel
// page faulting inside merge_symbols_worker avoids a ~33ms serial spike.
pub fn should_populate_sym_arena(sym_bytes u64) bool {
	return sym_bytes >= 2_097_152 && sym_bytes < 80 * 1024 * 1024
}

// merge_worker_count_for_env chooses parallel symbol-merge worker count capped
// by effective quota-aware CPUs and bounded at 6 to avoid cross-CCD bouncing
// on env_syms/child_edges/decl_arena_mu during the short 10-35ms merge pass.
pub fn merge_worker_count_for_env(cpus int, n_files int, sym_cap int) int {
	if !(n_files >= 128 && sym_cap >= 24_000) {
		return 1
	}
	mut target_w := if sym_cap >= 250_000 && n_files >= 128 {
		6
	} else if sym_cap >= 40_000 && n_files >= 256 {
		4
	} else {
		2
	}
	if target_w > cpus {
		target_w = cpus
	}
	return if target_w < 1 { 1 } else { target_w }
}

pub fn build_program_env(files []&ast.SourceFileData, bound_files []&binder.BoundFile, options tsmod.CompilerOptions, resolved_imports map[u64]mem.FileId) &ProgramEnv {
	owns_atoms := files.len == 0 || isnil(files[0].tree.atoms)
	mut eff_atoms := if owns_atoms {
		mem.new_atom_table()
	} else {
		unsafe { files[0].tree.atoms }
	}
	owned_atoms_ptr := if owns_atoms { eff_atoms } else { unsafe { &mem.AtomTable(nil) } }
	mut total_syms := 64
	mut file_sym_base := []u32{len: files.len}
	mut file_sym_len := []u32{len: files.len}
	mut file_idx_by_id := mem.new_flat_map_u32(if files.len < 8 { 8 } else { files.len })
	mut total_identifiers := u64(0)
	mut flat_len := 1
	for i in 0 .. files.len {
		n_syms := if i < bound_files.len { bound_files[i].symbols.items.len } else { 1 }
		file_sym_base[i] = u32(flat_len)
		file_sym_len[i] = u32(n_syms)
		flat_len += n_syms
		total_syms += n_syms
		sf := files[i]
		file_idx_by_id.set(u32(sf.file_id), u32(i))
		total_identifiers += u64(sf.identifier_count)
	}
	sym_cap := total_syms + 4096
	sym_bytes := uint(sym_cap) * uint(sizeof(CompactGlobalSymbol))
	sym_ptr := unsafe { &CompactGlobalSymbol(mem.alloc_noscan_raw(sym_bytes)) }
	cpus := effective_fast_cpus()
	$if linux {
		if should_populate_sym_arena(u64(sym_bytes)) {
			s_addr := (u64(sym_ptr) + 4095) & ~u64(4095)
			e_addr := (u64(sym_ptr) + u64(sym_bytes)) & ~u64(4095)
			if e_addr > s_addr {
				_ = unsafe { C.madvise(voidptr(s_addr), uint(e_addr - s_addr), 23) }
			}
		}
	}
	unsafe {
		vmemset(sym_ptr, 0, int(sizeof(CompactGlobalSymbol)))
	}
	syms_arr := unsafe {
		array{
			data:         sym_ptr
			len:          1
			cap:          sym_cap
			element_size: int(sizeof(CompactGlobalSymbol))
			flags:        .noscan_data
		}
	}
	res_n := resolved_imports.len
	res_nodes := mem.new_flat_map_u64[mem.FileId](if res_n < 16 { 16 } else { res_n + 16 })
	res_pairs := if res_n > 0 {
		unsafe { &ImportPair(mem.alloc_noscan_raw(uint(res_n) * uint(sizeof(ImportPair)))) }
	} else {
		unsafe { &ImportPair(nil) }
	}
	mut env := &ProgramEnv{
		atoms:                     eff_atoms
		options:                   options
		files:                     files
		bound_files:               bound_files
		file_idx_by_id:            file_idx_by_id
		symbols:                   syms_arr
		local_to_global_cap:       flat_len
		file_sym_base:             file_sym_base
		file_sym_len:              file_sym_len
		member_map:                mem.new_flat_map_u64[GlobalSymbolId](16)
		export_map:                mem.new_flat_map_u64[GlobalSymbolId](16)
		child_edges:               new_page_slab[SymbolChildEdge](true)
		decl_arena:                SymbolDeclArena{}
		module_symbols:            []GlobalSymbolId{len: files.len}
		resolved_import_nodes:     res_nodes
		resolved_import_pairs:     res_pairs
		resolved_import_pairs_len: res_n
		total_identifiers:         total_identifiers
		unmanaged_symbols:         true
		owned_atoms:               owned_atoms_ptr
	}

	overlap_res := res_n >= 4096 && merge_worker_count_for_env(cpus, files.len, flat_len) > 1
	if !overlap_res {
		populate_resolved_imports_worker(&env.resolved_import_nodes, env.resolved_import_pairs,
			&resolved_imports)
	}

	res_src := if overlap_res { &resolved_imports } else { unsafe { &map[u64]mem.FileId(nil) } }
	env.merge_all_files_with_res(res_src)
	env.register_builtin_globals()
	gcap := if env.globals.len < 64 { 64 } else { env.globals.len * 2 }
	env.globals_fast = mem.new_flat_map_u32(gcap)
	for gk, gv in env.globals {
		if gk != mem.empty_atom_id {
			env.globals_fast.set(u32(gk), u32(gv))
		}
	}
	return env
}

@[inline; noalloc]
pub fn (env &ProgramEnv) file_index(fid mem.FileId) int {
	if idx := env.file_idx_by_id.get(u32(fid)) {
		return int(idx)
	}
	return -1
}

@[inline]
pub fn (env &ProgramEnv) source_file(fid mem.FileId) &ast.SourceFileData {
	idx := env.file_index(fid)
	if idx >= 0 && idx < env.files.len {
		return env.files[idx]
	}
	nil_sf := unsafe { &ast.SourceFileData(nil) }
	return nil_sf
}

@[inline]
pub fn (env &ProgramEnv) bound_file(fid mem.FileId) &binder.BoundFile {
	idx := env.file_index(fid)
	if idx >= 0 && idx < env.bound_files.len {
		return env.bound_files[idx]
	}
	nil_bf := unsafe { &binder.BoundFile(nil) }
	return nil_bf
}

@[inline]
pub fn (env &ProgramEnv) atom_text(atom mem.AtomId) string {
	if atom == mem.empty_atom_id || isnil(env.atoms) {
		return ''
	}
	mut a := unsafe { env.atoms }
	return a.text(atom)
}

@[direct_array_access; inline; noalloc]
pub fn (env &ProgramEnv) get_symbol_compact(id GlobalSymbolId) &CompactGlobalSymbol {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return &env.symbols[0]
	}
	return &env.symbols[id]
}

@[direct_array_access; inline; noalloc]
pub fn (env &ProgramEnv) symbol_flags(id GlobalSymbolId) binder.SymbolFlags {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return 0
	}
	return env.symbols[id].flags
}

@[inline]
pub fn (env &ProgramEnv) symbol_name(id GlobalSymbolId) string {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return ''
	}
	return env.atom_text(env.symbols[id].name_atom)
}

@[direct_array_access]
pub fn (env &ProgramEnv) file_idx_for_global_sym(id GlobalSymbolId) int {
	gid_u := u32(id)
	n_files := env.file_sym_base.len
	if id == nil_global_symbol_id || !env.identity_local_to_global
		|| int(gid_u) >= env.local_to_global_cap || n_files == 0 {
		return -1
	}
	mut lo := 0
	mut hi := n_files - 1
	mut ans := -1
	for lo <= hi {
		mid := (lo + hi) >> 1
		if env.file_sym_base[mid] <= gid_u {
			ans = mid
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	if ans >= 0 && gid_u < env.file_sym_base[ans] + env.file_sym_len[ans] {
		return ans
	}
	return -1
}

@[direct_array_access; inline]
fn (env &ProgramEnv) inline_decl(id GlobalSymbolId, cs &CompactGlobalSymbol) ?SymbolDecl {
	f_idx := env.file_idx_for_global_sym(id)
	if f_idx < 0 || f_idx >= env.files.len {
		return none
	}
	fid := env.files[f_idx].file_id
	local_sym := mem.SymbolId(u32(id) - env.file_sym_base[f_idx])
	return SymbolDecl{
		file_id:   fid
		node:      mem.NodeId(cs.decl_start)
		local_sym: local_sym
	}
}

@[direct_array_access; inline]
pub fn (env &ProgramEnv) symbol_decls(id GlobalSymbolId) []SymbolDecl {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return unsafe { empty_symbol_decls }
	}
	cs := unsafe { &env.symbols[id] }
	if _unlikely_(cs.decl_inline) {
		if d0 := env.inline_decl(id, cs) {
			return [d0]
		}
		return unsafe { empty_symbol_decls }
	}
	return env.decl_arena.get_span(cs.decl_start, cs.decl_len)
}

@[direct_array_access; inline]
pub fn (env &ProgramEnv) decl_slice(start u32, len u32) []SymbolDecl {
	return env.decl_arena.get_span(start, len)
}

@[direct_array_access; inline]
pub fn (env &ProgramEnv) symbol_decl_count(id GlobalSymbolId) int {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return 0
	}
	return int(unsafe { &env.symbols[id] }.decl_len)
}

@[inline]
pub fn (env &ProgramEnv) decl_arena_chunk_count() int {
	return env.decl_arena.chunks.len
}

@[direct_array_access; inline]
pub fn (env &ProgramEnv) symbol_decl_first(id GlobalSymbolId) ?SymbolDecl {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return none
	}
	cs := unsafe { &env.symbols[id] }
	if cs.decl_len == 0 {
		return none
	}
	if cs.decl_inline {
		return env.inline_decl(id, cs)
	}
	c_idx := int(cs.decl_start >> 20)
	off := int(cs.decl_start & 0xfffff)
	if c_idx >= env.decl_arena.chunks.len {
		return none
	}
	c := env.decl_arena.chunks[c_idx]
	if off >= c.len {
		return none
	}
	return unsafe { c.data[off] }
}

@[direct_array_access]
pub fn (env &ProgramEnv) symbol_decls_into(id GlobalSymbolId, mut out []SymbolDecl) {
	out.clear()
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return
	}
	cs := unsafe { &env.symbols[id] }
	d_len := int(cs.decl_len)
	if d_len <= 0 {
		return
	}
	if cs.decl_inline {
		if d0 := env.inline_decl(id, cs) {
			out << d0
		}
		return
	}
	c_idx := int(cs.decl_start >> 20)
	off := int(cs.decl_start & 0xfffff)
	if c_idx >= env.decl_arena.chunks.len {
		return
	}
	c := env.decl_arena.chunks[c_idx]
	if off + d_len > c.len {
		return
	}
	for i in 0 .. d_len {
		out << unsafe { c.data[off + i] }
	}
}

@[direct_array_access; inline]
pub fn (env &ProgramEnv) symbol_decl_at(id GlobalSymbolId, idx int) ?SymbolDecl {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len || idx < 0 {
		return none
	}
	cs := unsafe { &env.symbols[id] }
	if u32(idx) >= cs.decl_len {
		return none
	}
	if cs.decl_inline {
		return env.inline_decl(id, cs)
	}
	c_idx := int(cs.decl_start >> 20)
	off := int(cs.decl_start & 0xfffff) + idx
	if c_idx >= env.decl_arena.chunks.len {
		return none
	}
	c := env.decl_arena.chunks[c_idx]
	if off >= c.len {
		return none
	}
	return unsafe { c.data[off] }
}

@[direct_array_access]
pub fn (env &ProgramEnv) symbol_file_index(id GlobalSymbolId) int {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return -1
	}
	cs := unsafe { &env.symbols[id] }
	if cs.value_file != mem.nil_file_id {
		return env.file_index(cs.value_file)
	}
	f_idx := env.file_idx_for_global_sym(id)
	if f_idx >= 0 {
		return f_idx
	}
	if first := env.symbol_decl_first(id) {
		return env.file_index(first.file_id)
	}
	return -1
}

@[inline]
pub fn (env &ProgramEnv) symbol_file_id(id GlobalSymbolId) mem.FileId {
	idx := env.symbol_file_index(id)
	if idx >= 0 && idx < env.files.len {
		return env.files[idx].file_id
	}
	return mem.nil_file_id
}

pub fn (env &ProgramEnv) get_symbol(id GlobalSymbolId) GlobalSymbolData {
	if id == nil_global_symbol_id || int(id) >= env.symbols.len {
		return GlobalSymbolData{}
	}
	cs := unsafe { &env.symbols[id] }
	sname := env.atom_text(cs.name_atom)
	decls := if cs.decl_inline {
		if d0 := env.inline_decl(id, cs) { [d0] } else { unsafe { empty_symbol_decls } }
	} else {
		env.decl_arena.get_span(cs.decl_start, cs.decl_len)
	}
	return GlobalSymbolData{
		id:            id
		flags:         cs.flags
		name_atom:     cs.name_atom
		name:          sname
		value_file:    cs.value_file
		value_decl:    cs.value_decl
		declarations:  decls
		first_member:  cs.first_member
		last_member:   0
		first_export:  cs.first_export
		last_export:   0
		parent:        cs.parent
		export_symbol: cs.export_symbol
		is_builtin:    cs.is_builtin
		builtin_kind:  if cs.is_builtin { sname } else { '' }
	}
}

@[direct_array_access; inline]
pub fn (env &ProgramEnv) get_global_id(fid mem.FileId, local_sym mem.SymbolId) GlobalSymbolId {
	if local_sym == mem.nil_symbol_id {
		return nil_global_symbol_id
	}
	idx := env.file_index(fid)
	if idx < 0 || idx >= env.file_sym_len.len || u32(local_sym) >= env.file_sym_len[idx] {
		return nil_global_symbol_id
	}
	off := env.file_sym_base[idx] + u32(local_sym)
	if env.identity_local_to_global {
		if env.global_overrides.count() > 0 {
			ov := env.global_overrides.get_or_default(off, 0)
			if ov != 0 {
				return GlobalSymbolId(ov)
			}
		}
		return GlobalSymbolId(off)
	}
	if isnil(env.local_to_global_flat) {
		return nil_global_symbol_id
	}
	return GlobalSymbolId(unsafe { env.local_to_global_flat[off] })
}

@[direct_array_access; inline; noalloc]
fn (env &ProgramEnv) get_global_by_idx(f_idx int, local_sym mem.SymbolId) GlobalSymbolId {
	if local_sym == mem.nil_symbol_id
		|| f_idx < 0 || f_idx >= env.file_sym_len.len || u32(local_sym) >= env.file_sym_len[f_idx] {
		return nil_global_symbol_id
	}
	off := env.file_sym_base[f_idx] + u32(local_sym)
	if env.identity_local_to_global {
		if env.global_overrides.count() > 0 {
			ov := env.global_overrides.get_or_default(off, 0)
			if ov != 0 {
				return GlobalSymbolId(ov)
			}
		}
		return GlobalSymbolId(off)
	}
	if isnil(env.local_to_global_flat) {
		return nil_global_symbol_id
	}
	return GlobalSymbolId(unsafe { env.local_to_global_flat[off] })
}

@[inline]
fn (mut env ProgramEnv) set_global_by_idx(f_idx int, local_sym mem.SymbolId, gid GlobalSymbolId) {
	if local_sym == mem.nil_symbol_id
		|| f_idx < 0 || f_idx >= env.file_sym_len.len || u32(local_sym) >= env.file_sym_len[f_idx] {
		return
	}
	off := env.file_sym_base[f_idx] + u32(local_sym)
	if env.identity_local_to_global {
		env.global_overrides.set(off, u32(gid))
		return
	}
	if isnil(env.local_to_global_flat) {
		env.local_to_global_flat = mem.alloc_noscan_array[u32](env.local_to_global_cap)
	}
	unsafe {
		env.local_to_global_flat[off] = u32(gid)
	}
}

@[direct_array_access; inline]
pub fn (env &ProgramEnv) get_member(gid GlobalSymbolId, atom mem.AtomId) ?GlobalSymbolId {
	if gid == nil_global_symbol_id || atom == mem.empty_atom_id {
		return none
	}
	mut eid := env.symbols[gid].first_member
	if eid == 0 {
		return none
	}
	mut steps := 0
	for eid != 0 && steps < 6 {
		edge := unsafe { env.child_edges.get(eid) }
		if edge.name_atom == atom {
			return edge.target
		}
		eid = edge.next
		steps++
	}
	if eid == 0 {
		return none
	}
	return env.member_map.get((u64(gid) << 32) | u64(atom))
}

@[direct_array_access; inline]
pub fn (env &ProgramEnv) get_export(gid GlobalSymbolId, atom mem.AtomId) ?GlobalSymbolId {
	if gid == nil_global_symbol_id || atom == mem.empty_atom_id {
		return none
	}
	mut eid := env.symbols[gid].first_export
	if eid == 0 {
		return none
	}
	mut steps := 0
	for eid != 0 && steps < 6 {
		edge := unsafe { env.child_edges.get(eid) }
		if edge.name_atom == atom {
			return edge.target
		}
		eid = edge.next
		steps++
	}
	if eid == 0 {
		return none
	}
	return env.export_map.get((u64(gid) << 32) | u64(atom))
}

@[direct_array_access; inline; noalloc]
pub fn (env &ProgramEnv) has_exports(gid GlobalSymbolId) bool {
	if gid == nil_global_symbol_id || int(gid) >= env.symbols.len {
		return false
	}
	return env.symbols[gid].first_export != 0
}

@[inline]
fn (mut env ProgramEnv) link_edge_tail(gid GlobalSymbolId, is_export bool, first_e u32, last_e u32) {
	unsafe {
		mut p := &env.symbols[gid]
		if is_export {
			if p.first_export == 0 {
				p.first_export = first_e
				return
			}
			key := (u32(gid) << 1) | u32(1)
			if tail_e := env.last_edge_map.get(key) {
				env.child_edges.get(tail_e).next = first_e
			} else {
				mut cur := p.first_export
				for {
					mut edge := env.child_edges.get(cur)
					if edge.next == 0 {
						edge.next = first_e
						break
					}
					cur = edge.next
				}
			}
			if env.last_edge_map.count() == 0 {
				env.last_edge_map = mem.new_flat_map_u32(64)
			}
			env.last_edge_map.set(key, last_e)
		} else {
			if p.first_member == 0 {
				p.first_member = first_e
				return
			}
			key := u32(gid) << 1
			if tail_e := env.last_edge_map.get(key) {
				env.child_edges.get(tail_e).next = first_e
			} else {
				mut cur := p.first_member
				for {
					mut edge := env.child_edges.get(cur)
					if edge.next == 0 {
						edge.next = first_e
						break
					}
					cur = edge.next
				}
			}
			if env.last_edge_map.count() == 0 {
				env.last_edge_map = mem.new_flat_map_u32(64)
			}
			env.last_edge_map.set(key, last_e)
		}
	}
}

@[inline]
fn (mut env ProgramEnv) append_member_unchecked(gid GlobalSymbolId, atom mem.AtomId, target GlobalSymbolId, put_in_map bool) {
	if gid == nil_global_symbol_id || int(gid) >= env.symbols.len || atom == mem.empty_atom_id {
		return
	}
	if put_in_map {
		env.member_map.set((u64(gid) << 32) | u64(atom), target)
	}
	edge_id := env.child_edges.alloc_one(SymbolChildEdge{
		name_atom: atom
		target:    target
	})
	env.link_edge_tail(gid, false, edge_id, edge_id)
}

@[inline]
fn (mut env ProgramEnv) append_export_unchecked(gid GlobalSymbolId, atom mem.AtomId, target GlobalSymbolId, put_in_map bool) {
	if gid == nil_global_symbol_id || int(gid) >= env.symbols.len || atom == mem.empty_atom_id {
		return
	}
	if put_in_map {
		env.export_map.set((u64(gid) << 32) | u64(atom), target)
	}
	edge_id := env.child_edges.alloc_one(SymbolChildEdge{
		name_atom: atom
		target:    target
	})
	env.link_edge_tail(gid, true, edge_id, edge_id)
}

fn (mut env ProgramEnv) set_member(gid GlobalSymbolId, atom mem.AtomId, target GlobalSymbolId) {
	if gid == nil_global_symbol_id || int(gid) >= env.symbols.len || atom == mem.empty_atom_id {
		return
	}
	mut eid := env.symbols[gid].first_member
	mut steps := 0
	for eid != 0 && steps < 6 {
		mut edge := unsafe { env.child_edges.get(eid) }
		if edge.name_atom == atom {
			edge.target = target
			return
		}
		eid = edge.next
		steps++
	}
	if steps >= 6 {
		key := (u64(gid) << 32) | u64(atom)
		if existing := env.member_map.get(key) {
			if existing == target {
				return
			}
			env.member_map.set(key, target)
			for eid != 0 {
				mut edge := unsafe { env.child_edges.get(eid) }
				if edge.name_atom == atom {
					edge.target = target
					break
				}
				eid = edge.next
			}
			return
		}
		env.member_map.set(key, target)
	}
	edge_id := env.child_edges.alloc_one(SymbolChildEdge{
		name_atom: atom
		target:    target
	})
	env.link_edge_tail(gid, false, edge_id, edge_id)
}

fn (mut env ProgramEnv) set_export(gid GlobalSymbolId, atom mem.AtomId, target GlobalSymbolId) {
	if gid == nil_global_symbol_id || int(gid) >= env.symbols.len || atom == mem.empty_atom_id {
		return
	}
	mut eid := env.symbols[gid].first_export
	mut steps := 0
	for eid != 0 && steps < 6 {
		mut edge := unsafe { env.child_edges.get(eid) }
		if edge.name_atom == atom {
			edge.target = target
			return
		}
		eid = edge.next
		steps++
	}
	if steps >= 6 {
		key := (u64(gid) << 32) | u64(atom)
		if existing := env.export_map.get(key) {
			if existing == target {
				return
			}
			env.export_map.set(key, target)
			for eid != 0 {
				mut edge := unsafe { env.child_edges.get(eid) }
				if edge.name_atom == atom {
					edge.target = target
					break
				}
				eid = edge.next
			}
			return
		}
		env.export_map.set(key, target)
	}
	edge_id := env.child_edges.alloc_one(SymbolChildEdge{
		name_atom: atom
		target:    target
	})
	env.link_edge_tail(gid, true, edge_id, edge_id)
}

pub fn (env &ProgramEnv) lookup_global(name string) GlobalSymbolId {
	if name.len == 0 || isnil(env.atoms) {
		return nil_global_symbol_id
	}
	mut a := unsafe { env.atoms }
	if atom := a.get(name) {
		return env.lookup_global_atom(atom)
	}
	return nil_global_symbol_id
}

@[inline; noalloc]
pub fn (env &ProgramEnv) lookup_global_atom(atom mem.AtomId) GlobalSymbolId {
	if atom == mem.empty_atom_id {
		return nil_global_symbol_id
	}
	if gid := env.globals_fast.get(u32(atom)) {
		return gid
	}
	return nil_global_symbol_id
}

pub fn (env &ProgramEnv) lookup_ambient_module(name string) GlobalSymbolId {
	clean := strip_quotes(name)
	if gid := env.ambient_modules[clean] {
		return gid
	}
	if gid := env.ambient_modules['"${clean}"'] {
		return gid
	}
	for pat in env.pattern_ambient_modules {
		if pat.pattern.matches(clean) {
			return pat.symbol
		}
	}
	return nil_global_symbol_id
}

fn is_global_aug_node(sf &ast.SourceFileData, node mem.NodeId) bool {
	if sf.kind(node) != .module_declaration {
		return false
	}
	if binder.is_global_scope_augmentation(sf, node) {
		return true
	}
	name := sf.tree.name_of(node)
	if sf.kind(name) == .identifier && sf.tree.identifier_text(name) == 'global' {
		npos := int(sf.pos(node))
		name_pos := int(sf.pos(name))
		if name_pos == npos {
			return true
		}
		if npos >= 0 && name_pos > npos && sf.text.len > 0 && name_pos <= sf.text.len {
			mut i := name_pos - 1
			for i >= npos
				&& (sf.text[i] == ` ` || sf.text[i] == `\t` || sf.text[i] == `\n` || sf.text[i] == `\r`) {
				i--
			}
			if i >= npos + 8 && sf.text[i - 8..i + 1] == 'namespace' {
				return false
			}
			if i >= npos + 5 && sf.text[i - 5..i + 1] == 'module' {
				return false
			}
			return true
		}
	}
	return false
}

fn strip_quotes(s string) string {
	if s.len >= 2 && ((s[0] == `"` && s[s.len - 1] == `"`)
		|| (s[0] == `'` && s[s.len - 1] == `'`)) {
		return s[1..s.len - 1]
	}
	return s
}

fn (mut env ProgramEnv) alloc_global_symbol(flags binder.SymbolFlags, atom_in mem.AtomId, name string) GlobalSymbolId {
	id := GlobalSymbolId(env.symbols.len)
	mut atom := atom_in
	if atom == mem.empty_atom_id && name.len > 0 && !isnil(env.atoms) {
		atom = env.intern_atom(name)
	}
	if env.unmanaged_symbols {
		if env.symbols.len >= env.symbols.cap {
			new_cap := if env.symbols.cap < 64 { 64 } else { env.symbols.cap * 2 }
			next_ptr := mem.alloc_noscan_array[CompactGlobalSymbol](new_cap)
			if env.symbols.len > 0 && !isnil(env.symbols.data) {
				unsafe {
					C.memcpy(next_ptr, env.symbols.data, uint(env.symbols.len) * sizeof(CompactGlobalSymbol))
				}
			}
			if !isnil(env.symbols.data) {
				mem.free_noscan(env.symbols.data)
			}
			unsafe {
				env.symbols = array{
					data:         next_ptr
					len:          env.symbols.len
					cap:          new_cap
					element_size: int(sizeof(CompactGlobalSymbol))
					flags:        .noscan_data
				}
			}
		}
		unsafe {
			env.symbols.len++
			mut p := &env.symbols[id]
			vmemset(p, 0, int(sizeof(CompactGlobalSymbol)))
			p.flags = flags
			p.name_atom = atom
		}
		return id
	}
	if env.symbols.len < env.symbols.cap {
		unsafe {
			env.symbols.len++
			mut p := &env.symbols[id]
			vmemset(p, 0, int(sizeof(CompactGlobalSymbol)))
			p.flags = flags
			p.name_atom = atom
		}
	} else {
		env.symbols << CompactGlobalSymbol{
			flags:     flags
			name_atom: atom
		}
	}
	return id
}

fn (mut env ProgramEnv) intern_atom(name string) mem.AtomId {
	mut a := unsafe { env.atoms }
	return a.intern(name)
}

@[inline; noalloc]
fn table_entry_count_fast(bf &binder.BoundFile, tbl &binder.SymbolTableData) int {
	if _likely_(tbl.use_small) {
		return int(tbl.small_len)
	}
	if tbl.use_unmanaged_map && int(tbl.small_off) < bf.symbol_tables.overflow.len {
		return unsafe { bf.symbol_tables.overflow[tbl.small_off].u_keys.len }
	}
	if int(tbl.small_off) < bf.symbol_tables.legacy_overflow.len {
		return unsafe { bf.symbol_tables.legacy_overflow[tbl.small_off].keys.len }
	}
	return 0
}

@[noinline]
fn grow_edge_kvs(data_ptr &&EdgeKV, cap_ptr &int, cur_len int, extra int, min_init int) {
	need := cur_len + extra
	mut new_cap := unsafe { *cap_ptr }
	if new_cap < min_init {
		new_cap = min_init
	}
	for new_cap < need {
		if new_cap < 8192 {
			new_cap *= 4
		} else {
			new_cap *= 2
		}
	}
	next := unsafe { &EdgeKV(mem.alloc_noscan_raw(uint(new_cap) * uint(sizeof(EdgeKV)))) }
	old := unsafe { *data_ptr }
	if cur_len > 0 && !isnil(old) {
		unsafe {
			C.memcpy(next, old, uint(cur_len) * sizeof(EdgeKV))
		}
	}
	if !isnil(old) {
		mem.free_noscan(old)
	}
	unsafe {
		*data_ptr = next
		*cap_ptr = new_cap
	}
}

@[noinline]
fn (mut env ProgramEnv) refill_worker_edges(need int, first_refill bool, mut edge_cur EdgePageCursor) (u32, u32) {
	base_grant := if env.local_to_global_cap < 150_000 {
		if first_refill { 2048 } else { 4096 }
	} else if env.local_to_global_cap < 800_000 {
		if first_refill { 4096 } else { 8192 }
	} else if first_refill {
		4096
	} else {
		8192
	}
	grant := if need > base_grant { need } else { base_grant }
	env.child_edges_mu.lock()
	start := env.child_edges.reserve_range(grant)
	dir := unsafe { &voidptr(voidptr(mem.atomic_load_acq_u64(&env.child_edges.pages_dir_addr))) }
	env.child_edges_mu.unlock()
	p_idx := int(start >> slab_page_shift)
	edge_cur.child_dir = dir
	edge_cur.p_idx = p_idx
	edge_cur.pg = unsafe { &SlabPage[SymbolChildEdge](dir[p_idx]) }
	return start, start + u32(grant)
}

@[noinline]
fn (mut env ProgramEnv) refill_worker_decls(need int, prev_c_idx u32, prev_data &SymbolDecl, prev_len int) (u32, &SymbolDecl, int) {
	base_cap := if env.local_to_global_cap < 150_000 {
		if isnil(prev_data) { 8192 } else { 16384 }
	} else if env.local_to_global_cap >= 800_000 {
		if isnil(prev_data) { 32768 } else { 131072 }
	} else if isnil(prev_data) {
		16384
	} else {
		65536
	}
	mut new_cap := if need > base_cap {
		need + (need >> 2)
	} else {
		base_cap
	}
	if new_cap > (1 << 20) {
		new_cap = if need > (1 << 20) { need } else { 1 << 20 }
	}
	new_data := unsafe { &SymbolDecl(mem.alloc_noscan_raw(uint(new_cap) * uint(sizeof(SymbolDecl)))) }
	env.decl_arena_mu.lock()
	if !isnil(prev_data) && int(prev_c_idx) < env.decl_arena.chunks.len {
		env.decl_arena.chunks[prev_c_idx].len = prev_len
	}
	env.decl_arena.chunks << SymbolDeclChunk{
		data: new_data
		len:  0
		cap:  new_cap
	}
	new_idx := u32(env.decl_arena.chunks.len - 1)
	env.decl_arena_mu.unlock()
	return new_idx, new_data, new_cap
}

@[direct_array_access]
fn populate_edge_map_workers(m &mem.FlatMapU64[GlobalSymbolId], w_outs &MergeWorkerOutput, n_workers int, is_export bool) {
	mut mp := unsafe { m }
	for wi in 0 .. n_workers {
		wo := unsafe { &w_outs[wi] }
		kvs := if is_export { wo.exp_kvs } else { wo.mem_kvs }
		n := if is_export { wo.exp_len } else { wo.mem_len }
		if isnil(kvs) || n <= 0 {
			continue
		}
		for i := 0; i < n; i++ {
			kv := unsafe { kvs[i] }
			mp.set(kv.key, kv.target)
		}
	}
}

fn populate_resolved_imports_worker(dst_nodes &mem.FlatMapU64[mem.FileId], dst_pairs &ImportPair, src_map &map[u64]mem.FileId) {
	if isnil(src_map) {
		return
	}
	mut mp := unsafe { dst_nodes }
	mut pair_i := 0
	for k, dst_fid in unsafe { *src_map } {
		mp.set(k, dst_fid)
		if !isnil(dst_pairs) {
			unsafe {
				dst_pairs[pair_i] = ImportPair{
					key: k
					dst: dst_fid
				}
			}
			pair_i++
		}
	}
}

struct BareAugCandidate {
	file_id   mem.FileId
	name_node mem.NodeId
	aug_node  mem.NodeId
	mod_name  string
}

fn (env &ProgramEnv) collect_aug_hints() ([]BareAugCandidate, int) {
	mut bare := []BareAugCandidate{}
	mut rel_cnt := 0
	for f_idx in 0 .. env.bound_files.len {
		bf := env.bound_files[f_idx]
		if bf.module_augmentations.len == 0 {
			continue
		}
		sf := env.files[f_idx]
		for aug_node in bf.module_augmentations {
			name_node := sf.tree.name_of(aug_node)
			if name_node == mem.nil_node_id {
				continue
			}
			mod_name := strip_quotes(sf.tree.text_of(name_node))
			if mod_name.len == 0 {
				continue
			}
			if mod_name[0] == `.` || mod_name[0] == `/` {
				rel_cnt++
				continue
			}
			if is_global_aug_node(sf, aug_node)
				|| (sf.kind(name_node) == .identifier && sf.tree.identifier_text(name_node) == 'global') {
				continue
			}
			bare << BareAugCandidate{
				file_id:   sf.file_id
				name_node: name_node
				aug_node:  aug_node
				mod_name:  mod_name
			}
		}
	}
	return bare, rel_cnt
}

fn (mut env ProgramEnv) aux_resolved_and_bare_worker(res_src &map[u64]mem.FileId, bare_cands []BareAugCandidate) {
	if !isnil(res_src) {
		populate_resolved_imports_worker(&env.resolved_import_nodes, env.resolved_import_pairs,
			res_src)
	}
	if bare_cands.len > 0 {
		// Single thread avoids contending with the 6 parallel symbol-merge workers;
		// joining aux_ths right before pass2_aug hides the scan behind merge + map_pop + pass1.
		env.precompute_bare_spec_to_fid_from_cands(bare_cands, 1)
	}
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) merge_all_files() {
	env.merge_all_files_with_res(unsafe { &map[u64]mem.FileId(nil) })
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) merge_all_files_with_res(res_src &map[u64]mem.FileId) {
	mut seen_global_nodes := mem.new_flat_map_u64[u8](32)
	mut merged_global_augs := mem.new_flat_map_u64[u8](16)
	glob_kw_atom := env.intern_atom('global')
	glob_internal_atom := env.intern_atom(binder.internal_symbol_name_global)
	// Partition files into heavy/medium/small and let each worker claim decl chunks, edge slab blocks,
	// and EdgeKV slices directly — avoiding the pre-count pass over all symbols.
	n_files := env.bound_files.len
	mut did_parallel_sym_merge := false
	mut needs_pass1 := unsafe { &u8(nil) }
	mut total_members := 0
	mut total_exports := 0
	mut aux_ths := []thread{}
	mut bare_cands := []BareAugCandidate{}
	if n_files > 0 && env.unmanaged_symbols {
		merge_order := unsafe { &int(mem.alloc_noscan_raw(uint(n_files) * uint(sizeof(int)))) }
		mut t0_cnt := 0
		mut t1_cnt := 0
		for f_idx in 0 .. n_files {
			sn := env.bound_files[f_idx].symbols.items.len
			if sn >= 2048 {
				t0_cnt++
			} else if sn >= 512 {
				t1_cnt++
			}
		}
		mut p0 := 0
		mut p1 := t0_cnt
		mut p2 := t0_cnt + t1_cnt
		heavy_len := p2
		for f_idx in 0 .. n_files {
			sn := env.bound_files[f_idx].symbols.items.len
			if sn >= 2048 {
				unsafe {
					merge_order[p0] = f_idx
				}
				p0++
			} else if sn >= 512 {
				unsafe {
					merge_order[p1] = f_idx
				}
				p1++
			} else {
				unsafe {
					merge_order[p2] = f_idx
				}
				p2++
			}
		}
		// Sort t0 (huge files >= 2048 symbols) descending by symbol count so workers start the largest files first.
		for si := 1; si < t0_cnt; si++ {
			key_idx := unsafe { merge_order[si] }
			key_sn := env.bound_files[key_idx].symbols.items.len
			mut sj := si - 1
			for sj >= 0 && env.bound_files[unsafe { merge_order[sj] }].symbols.items.len < key_sn {
				unsafe {
					merge_order[sj + 1] = merge_order[sj]
				}
				sj--
			}
			unsafe {
				merge_order[sj + 1] = key_idx
			}
		}
		use_parallel := n_files >= 128 && env.local_to_global_cap >= 24_000
		cpus := effective_fast_cpus()
		n_workers := merge_worker_count_for_env(cpus, n_files, env.local_to_global_cap)
		w_outs := mem.alloc_noscan_array[MergeWorkerOutput](n_workers)
		unsafe {
			if env.local_to_global_cap > env.symbols.len && env.local_to_global_cap <= env.symbols.cap {
				env.symbols.len = env.local_to_global_cap
			}
		}
		if env.symbols.len >= env.local_to_global_cap {
			did_parallel_sym_merge = true
			env.identity_local_to_global = true
			env.next_merge_sym = 0
			init_edge_grant := if env.local_to_global_cap >= 800_000 {
				8192
			} else if env.local_to_global_cap >= 250_000 {
				4096
			} else {
				2048
			}
			edge_pre_start := env.child_edges.reserve_range(n_workers * init_edge_grant)
			edge_pre_dir := unsafe { &voidptr(voidptr(mem.atomic_load_acq_u64(&env.child_edges.pages_dir_addr))) }
			for wi in 0 .. n_workers {
				mut wo := unsafe { &w_outs[wi] }
				s_e := edge_pre_start + u32(wi * init_edge_grant)
				wo.edge_init_start = s_e
				wo.edge_init_end = s_e + u32(init_edge_grant)
				wo.edge_init_dir = edge_pre_dir
			}
			huge_len := t0_cnt
			needs_pass1 = unsafe { &u8(mem.alloc_noscan_zero(uint(n_files))) }
			m_kind := env.options.get_emit_module_kind()
			is_cjs := m_kind == .commonjs || (int(m_kind) >= int(tsmod.ModuleKind.node16)
				&& int(m_kind) <= int(tsmod.ModuleKind.nodenext))
			if use_parallel && n_workers > 1 {
				mut rel_aug_cnt := 0
				if n_files >= 512 {
					bare_cands, rel_aug_cnt = env.collect_aug_hints()
				}
				if !isnil(res_src) || bare_cands.len > 0 {
					aux_ths << spawn env.aux_resolved_and_bare_worker(res_src, bare_cands)
				}
				if rel_aug_cnt >= 2 && n_files >= 512 {
					aux_ths << spawn env.ensure_file_by_path()
				}
				mut ths := []thread{cap: n_workers - 1}
				for wi in 0 .. n_workers - 1 {
					ths << spawn env.merge_symbols_worker(merge_order, huge_len, heavy_len,
						n_workers, needs_pass1, is_cjs, unsafe { &w_outs[wi] })
				}
				env.merge_symbols_worker(merge_order, huge_len, heavy_len, n_workers,
					needs_pass1, is_cjs, unsafe { &w_outs[n_workers - 1] })
				for th in ths {
					th.wait()
				}
				unsafe {
					ths.free()
				}
			} else {
				if !isnil(res_src) {
					populate_resolved_imports_worker(&env.resolved_import_nodes, env.resolved_import_pairs,
						res_src)
				}
				env.merge_symbols_worker(merge_order, huge_len, heavy_len, 1, needs_pass1,
					is_cjs, unsafe { &w_outs[0] })
			}
			for wi in 0 .. n_workers {
				wo := unsafe { &w_outs[wi] }
				total_members += wo.mem_len
				total_exports += wo.exp_len
			}
			if total_members > 8 {
				env.member_map.free()
				env.member_map = mem.new_flat_map_u64[GlobalSymbolId](total_members + 32)
			}
			if total_exports > 8 {
				env.export_map.free()
				env.export_map = mem.new_flat_map_u64[GlobalSymbolId](total_exports + 32)
			}
			if total_members >= 1024 && total_exports >= 1024 {
				m_th := spawn populate_edge_map_workers(&env.member_map, w_outs, n_workers, false)
				populate_edge_map_workers(&env.export_map, w_outs, n_workers, true)
				m_th.wait()
			} else {
				if total_members > 0 {
					populate_edge_map_workers(&env.member_map, w_outs, n_workers, false)
				}
				if total_exports > 0 {
					populate_edge_map_workers(&env.export_map, w_outs, n_workers, true)
				}
			}
		}
		for wi in 0 .. n_workers {
			wo := unsafe { &w_outs[wi] }
			if !isnil(wo.mem_kvs) {
				mem.free_noscan(wo.mem_kvs)
			}
			if !isnil(wo.exp_kvs) {
				mem.free_noscan(wo.exp_kvs)
			}
		}
		mem.free_noscan(w_outs)
		mem.free_noscan(merge_order)
		if !did_parallel_sym_merge && !isnil(res_src) {
			populate_resolved_imports_worker(&env.resolved_import_nodes, env.resolved_import_pairs,
				res_src)
		}
	} else if !isnil(res_src) {
		populate_resolved_imports_worker(&env.resolved_import_nodes, env.resolved_import_pairs,
			res_src)
	}
	// Pass 1: allocate any remaining symbols if needed, populate members/exports if fallback,
	// and merge top-level script globals + ambient modules.
	mut aug_file_indices := []int{}
	mut merged_alias_files := []int{}
	for f_idx in 0 .. n_files {
		if did_parallel_sym_merge {
			p1_tag := unsafe { needs_pass1[f_idx] }
			if (p1_tag & 4) != 0 {
				merged_alias_files << f_idx
			}
			if (p1_tag & 3) == 0 {
				continue
			}
		} else {
			merged_alias_files << f_idx
		}
		bf := env.bound_files[f_idx]
		if bf.module_augmentations.len > 0 {
			aug_file_indices << f_idx
		}
		if !did_parallel_sym_merge {
			env.merge_all_files_pass1_file_fallback(f_idx)
		}
		if bf.symbol != mem.nil_symbol_id {
			if !did_parallel_sym_merge || env.global_overrides.count() > 0 {
				mod_gid := if env.identity_local_to_global && env.global_overrides.count() == 0 {
					GlobalSymbolId(env.file_sym_base[f_idx] + u32(bf.symbol))
				} else {
					env.get_global_by_idx(f_idx, bf.symbol)
				}
				env.module_symbols[f_idx] = mod_gid
			}
		}
		is_script := !bf.is_effective_external_module(&env.options)
		env.merge_file_ambients_and_globals(f_idx, is_script, mut seen_global_nodes,
			mut merged_global_augs, glob_kw_atom, glob_internal_atom)
	}
	for th in aux_ths {
		th.wait()
	}
	unsafe {
		aux_ths.free()
		bare_cands.free()
	}

	// Pass 2: Merge module augmentations (`declare module "x" { ... }` inside external modules)
	if !isnil(needs_pass1) {
		mem.free_noscan(needs_pass1)
		needs_pass1 = unsafe { nil }
	}
	if aug_file_indices.len > 0 {
		env.merge_module_augmentations_pass2(aug_file_indices, mut merged_global_augs)
	}
	if merged_alias_files.len > 0 {
		env.resolve_merged_alias_exports_pass2(merged_alias_files)
	}
	seen_global_nodes.free()
	merged_global_augs.free()
	env.last_edge_map.free()
	unsafe {
		aug_file_indices.free()
		merged_alias_files.free()
	}
}

@[noinline]
fn (mut env ProgramEnv) copy_reexport_aug_edges_to_target(target GlobalSymbolId, src GlobalSymbolId) {
	src_flags := env.symbols[src].flags
	add_flags := src_flags & (binder.sym_namespace_module | binder.sym_interface)
	if add_flags != 0 {
		env.symbols[target].flags |= add_flags
	}
	mut meid := env.symbols[src].first_member
	for meid != 0 {
		edge := env.child_edges.get(meid)
		mk := edge.name_atom
		mv := edge.target
		meid = edge.next
		if existing_m := env.get_member(target, mk) {
			if existing_m != mv {
				env.merge_symbol_data_ex(existing_m, mv, false, false)
			}
		} else {
			env.set_member(target, mk, mv)
		}
	}
	mut eeid := env.symbols[src].first_export
	for eeid != 0 {
		edge := env.child_edges.get(eeid)
		ek := edge.name_atom
		ev := edge.target
		eeid = edge.next
		if existing_e := env.get_export(target, ek) {
			if existing_e != ev {
				env.merge_symbol_data_ex(existing_e, ev, false, false)
			}
		} else {
			env.set_export(target, ek, ev)
		}
	}
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) follow_single_alias_decl(d SymbolDecl, cur_in GlobalSymbolId) (GlobalSymbolId, GlobalSymbolId) {
	sf := env.source_file(d.file_id)
	if isnil(sf) {
		return nil_global_symbol_id, nil_global_symbol_id
	}
	dk := sf.kind(d.node)
	mut first_target := nil_global_symbol_id
	if dk == .namespace_import {
		ic := sf.tree.parent(d.node)
		imp_decl := sf.tree.parent(ic)
		mod_spec := sf.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
		if mod_spec == mem.nil_node_id {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		spec_txt := sf.tree.literal_text(mod_spec)
		target_fid := env.resolve_import_node(d.file_id, mod_spec, spec_txt)
		if target_fid != mem.nil_file_id {
			t_idx := env.file_index(target_fid)
			if t_idx >= 0 {
				first_target = env.module_symbols[t_idx]
			}
		} else if spec_txt != '' {
			first_target = env.lookup_ambient_module(strip_quotes(spec_txt))
		}
		return first_target, first_target
	}
	if dk == .import_clause {
		imp_decl := sf.tree.parent(d.node)
		mod_spec := sf.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
		if mod_spec == mem.nil_node_id {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		spec_txt := sf.tree.literal_text(mod_spec)
		target_fid := env.resolve_import_node(d.file_id, mod_spec, spec_txt)
		mut t_mod := nil_global_symbol_id
		if target_fid != mem.nil_file_id {
			t_idx := env.file_index(target_fid)
			if t_idx >= 0 {
				t_mod = env.module_symbols[t_idx]
			}
		} else if spec_txt != '' {
			t_mod = env.lookup_ambient_module(strip_quotes(spec_txt))
		}
		if t_mod == nil_global_symbol_id {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		if exp_d := env.get_export(t_mod, env.intern_atom('default')) {
			first_target = exp_d
		} else if exp_eq := env.get_export(t_mod, env.intern_atom(binder.internal_symbol_name_export_equals)) {
			first_target = exp_eq
		} else {
			first_target = env.lookup_module_export_for_merge(t_mod, 'default', 0)
			if first_target == nil_global_symbol_id {
				first_target = env.lookup_module_export_for_merge(t_mod,
					binder.internal_symbol_name_export_equals, 0)
			}
		}
		if first_target == nil_global_symbol_id || first_target == cur_in {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		return first_target, env.follow_reexport_alias(first_target)
	}
	if dk == .import_specifier {
		named_imps := sf.tree.parent(d.node)
		ic := sf.tree.parent(named_imps)
		imp_decl := sf.tree.parent(ic)
		mod_spec := sf.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
		if mod_spec == mem.nil_node_id {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		spec_txt := sf.tree.literal_text(mod_spec)
		target_fid := env.resolve_import_node(d.file_id, mod_spec, spec_txt)
		mut t_mod := nil_global_symbol_id
		if target_fid != mem.nil_file_id {
			t_idx := env.file_index(target_fid)
			if t_idx >= 0 {
				t_mod = env.module_symbols[t_idx]
			}
		} else if spec_txt != '' {
			t_mod = env.lookup_ambient_module(strip_quotes(spec_txt))
		}
		if t_mod == nil_global_symbol_id {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		prop_name := sf.tree.get_node_field_row(d.node, &ast.slot_property_name)
		orig_name := sf.tree.text_of(if prop_name != mem.nil_node_id {
			prop_name
		} else {
			sf.tree.name_of(d.node)
		})
		if exp_s := env.get_export(t_mod, env.intern_atom(orig_name)) {
			first_target = exp_s
		} else {
			first_target = env.lookup_module_export_for_merge(t_mod, orig_name, 0)
		}
		if first_target == nil_global_symbol_id || first_target == cur_in {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		return first_target, env.follow_reexport_alias(first_target)
	}
	if dk != .export_specifier {
		return nil_global_symbol_id, nil_global_symbol_id
	}
	named_exps := sf.tree.parent(d.node)
	exp_decl := sf.tree.parent(named_exps)
	mod_spec := sf.tree.get_node_field_row(exp_decl, &ast.slot_module_specifier)
	prop_name := sf.tree.get_node_field_row(d.node, &ast.slot_property_name)
	exp_name := sf.tree.text_of(if prop_name != mem.nil_node_id {
		prop_name
	} else {
		sf.tree.name_of(d.node)
	})
	if mod_spec == mem.nil_node_id {
		bf := env.bound_file(d.file_id)
		if isnil(bf) || exp_name == '' {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		nr := binder.new_name_resolver(bf, env.options, binder.nil_symbol_table_id)
		mut lsym := nr.resolve(d.node, exp_name, binder.sym_value | binder.sym_type | binder.sym_namespace)
		if lsym == mem.nil_symbol_id {
			lsym = nr.resolve(exp_decl, exp_name, binder.sym_alias)
		}
		mut next := if lsym != mem.nil_symbol_id {
			env.get_global_id(d.file_id, lsym)
		} else {
			nil_global_symbol_id
		}
		if next == cur_in || next == nil_global_symbol_id {
			mut climb := sf.tree.parent(exp_decl)
			for climb != mem.nil_node_id {
				ck := sf.kind(climb)
				if ck == .module_block || ck == .module_declaration {
					climb = sf.tree.parent(climb)
					continue
				}
				c_lsym := nr.resolve(climb, exp_name,
					binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
				if c_lsym != mem.nil_symbol_id {
					c_next := env.get_global_id(d.file_id, c_lsym)
					if c_next != nil_global_symbol_id && c_next != cur_in {
						next = c_next
						break
					}
				}
				climb = sf.tree.parent(climb)
			}
		}
		if next == nil_global_symbol_id || next == cur_in {
			return nil_global_symbol_id, nil_global_symbol_id
		}
		return next, env.follow_reexport_alias(next)
	}
	spec_txt := sf.tree.literal_text(mod_spec)
	target_fid := env.resolve_import_node(d.file_id, mod_spec, spec_txt)
	mut t_mod := nil_global_symbol_id
	if target_fid != mem.nil_file_id {
		t_idx := env.file_index(target_fid)
		if t_idx >= 0 {
			t_mod = env.module_symbols[t_idx]
		}
	} else if spec_txt != '' {
		t_mod = env.lookup_ambient_module(strip_quotes(spec_txt))
	}
	if t_mod == nil_global_symbol_id {
		return nil_global_symbol_id, nil_global_symbol_id
	}
	if exp_e := env.get_export(t_mod, env.intern_atom(exp_name)) {
		first_target = exp_e
	} else {
		first_target = env.lookup_module_export_for_merge(t_mod, exp_name, 0)
	}
	if first_target == nil_global_symbol_id || first_target == cur_in {
		return nil_global_symbol_id, nil_global_symbol_id
	}
	return first_target, env.follow_reexport_alias(first_target)
}

const alias_meaning_value = u8(1)
const alias_meaning_type = u8(2)
const alias_meaning_namespace = u8(4)

fn (env &ProgramEnv) compute_non_alias_excluded_meanings(gid GlobalSymbolId, decls []SymbolDecl) u8 {
	gflags := env.symbols[gid].flags
	mut excluded := u8(0)
	for d in decls {
		sf := env.source_file(d.file_id)
		if isnil(sf) {
			continue
		}
		dk := sf.kind(d.node)
		match dk {
			.export_specifier, .import_specifier, .import_clause, .namespace_import,
			.import_equals_declaration {
			}
			.interface_declaration, .type_alias_declaration {
				excluded |= alias_meaning_type
			}
			.class_declaration, .enum_declaration {
				excluded |= alias_meaning_value | alias_meaning_type
				if dk == .enum_declaration {
					excluded |= alias_meaning_namespace
				}
			}
			.module_declaration {
				excluded |= alias_meaning_namespace
				if (gflags & binder.sym_value_module) != 0 {
					excluded |= alias_meaning_value
				}
			}
			else {
				if (gflags & binder.sym_value) != 0 {
					excluded |= alias_meaning_value
				}
				if (gflags & binder.sym_type) != 0 {
					excluded |= alias_meaning_type
				}
				if (gflags & binder.sym_namespace) != 0 {
					excluded |= alias_meaning_namespace
				}
			}
		}
	}
	return excluded
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) resolve_merged_alias_exports_pass2(file_indices []int) {
	mut gids := []GlobalSymbolId{}
	for f_idx in file_indices {
		bf := env.bound_files[f_idx]
		for s_i in 1 .. bf.symbols.items.len {
			lsym := unsafe { &bf.symbols.items[s_i] }
			if lsym.decl_len <= 1 || (lsym.flags & binder.sym_alias) == 0
				|| (lsym.flags & ~binder.sym_alias) == 0 {
				continue
			}
			gid := env.get_global_by_idx(f_idx, mem.SymbolId(s_i))
			if gid == nil_global_symbol_id {
				continue
			}
			gids << gid
		}
	}
	// Pass 2a: check alias-vs-local declaration conflicts (TS2484 / TS2440) before mutating target flags,
	// checking both the direct alias target and resolved target so file order doesn't hide intermediate augmentations.
	mut decls := []SymbolDecl{cap: 4}
	mut err_cache := binder.ErrorTextCache{}
	for gid in gids {
		decls.clear()
		env.symbol_decls_into(gid, mut decls)
		excluded := env.compute_non_alias_excluded_meanings(gid, decls)
		if excluded != 0 {
			for d in decls {
				sf := env.source_file(d.file_id)
				if isnil(sf) {
					continue
				}
				dk := sf.kind(d.node)
				if dk !in [.export_specifier, .import_specifier, .import_clause, .namespace_import] {
					continue
				}
				direct_t, resolved_t := env.follow_single_alias_decl(d, gid)
				if resolved_t == nil_global_symbol_id || resolved_t == gid {
					continue
				}
				mut tf := env.symbols[resolved_t].flags
				if direct_t != nil_global_symbol_id && direct_t != gid {
					tf |= env.symbols[direct_t].flags
				}
				t_meanings := (if (tf & (binder.sym_value | binder.sym_export_value)) != 0 {
					alias_meaning_value
				} else {
					u8(0)
				}) | (if (tf & binder.sym_type) != 0 {
					alias_meaning_type
				} else {
					u8(0)
				}) | (if (tf & binder.sym_namespace) != 0 {
					alias_meaning_namespace
				} else {
					u8(0)
				})
				if (t_meanings & excluded) != 0 {
					r := binder.get_error_range_for_node_cached(sf, d.node, mut err_cache)
					code := if dk == .export_specifier { u32(2484) } else { u32(2440) }
					env.merge_diagnostics << diag.new_diagnostic_by_code(sf.file_id,
						sf.file_name, r.pos, r.end - r.pos, code,
						env.atom_text(env.symbols[gid].name_atom))
				}
			}
		}
	}
	err_cache.free()
	unsafe {
		decls.free()
	}
	// Pass 2b: propagate re-export augmentation edges and clear alias flag on merged namespace imports
	for gid in gids {
		if (env.symbols[gid].flags & (binder.sym_value_module | binder.sym_namespace_module | binder.sym_interface)) == 0 {
			continue
		}
		d0 := env.symbol_decl_first(gid) or { continue }
		sf0 := env.source_file(d0.file_id)
		if isnil(sf0) {
			continue
		}
		dk0 := sf0.kind(d0.node)
		if dk0 == .namespace_import
			&& (env.symbols[gid].flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
			env.symbols[gid].flags &= ~binder.sym_alias
		} else if dk0 == .export_specifier
			&& (env.symbols[gid].first_export != 0 || env.symbols[gid].first_member != 0) {
			target := env.follow_reexport_alias(gid)
			if target != nil_global_symbol_id && target != gid
				&& (env.symbols[target].flags & binder.sym_alias) == 0 {
				env.copy_reexport_aug_edges_to_target(target, gid)
			}
		}
	}
	unsafe {
		gids.free()
	}
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) merge_all_files_pass1_file_fallback(f_idx int) {
	bf := env.bound_files[f_idx]
	sf := env.files[f_idx]
	fid := sf.file_id
	// Register every local symbol in this file if not yet mapped
	for s_i in 1 .. bf.symbols.items.len {
		lsym_id := mem.SymbolId(s_i)
		if env.get_global_by_idx(f_idx, lsym_id) != nil_global_symbol_id {
			continue
		}
		lsym := bf.symbols.get(lsym_id)
		satom := lsym.name_atom
		d_start, d_len := env.decl_arena.alloc_span(int(lsym.decl_len))
		if d_len > 0 {
			decls := env.decl_arena.get_span(d_start, d_len)
			unsafe {
				mut dst_ptr := &SymbolDecl(decls.data)
				if lsym.decl_len == 1 {
					dst_ptr[0] = SymbolDecl{
						file_id:   fid
						node:      mem.NodeId(lsym.decl_start)
						local_sym: lsym_id
					}
				} else {
					src_ptr := &mem.NodeId(bf.decl_arena.data) + lsym.decl_start
					for i in 0 .. d_len {
						dst_ptr[i] = SymbolDecl{
							file_id:   fid
							node:      src_ptr[i]
							local_sym: lsym_id
						}
					}
				}
			}
		}
		gid := if env.symbols.len < env.symbols.cap {
			id := GlobalSymbolId(env.symbols.len)
			unsafe {
				env.symbols.len++
				mut p := &env.symbols[id]
				vmemset(p, 0, int(sizeof(CompactGlobalSymbol)))
				p.flags = lsym.flags
				p.name_atom = satom
				if lsym.value_decl != mem.nil_node_id {
					p.value_file = fid
					p.value_decl = lsym.value_decl
				}
				p.decl_start = d_start
				p.decl_len = d_len
			}
			id
		} else {
			id := env.alloc_global_symbol(lsym.flags, satom, '')
			unsafe {
				mut p := &env.symbols[id]
				if lsym.value_decl != mem.nil_node_id {
					p.value_file = fid
					p.value_decl = lsym.value_decl
				}
				p.decl_start = d_start
				p.decl_len = d_len
			}
			id
		}
		env.set_global_by_idx(f_idx, lsym_id, gid)
	}
	// Wire parent / export_symbol and populate members / exports maps
	for s_i in 1 .. bf.symbols.items.len {
		lsym_id := mem.SymbolId(s_i)
		lsym := unsafe { &bf.symbols.items[s_i] }
		gid := env.get_global_by_idx(f_idx, lsym_id)
		if gid == nil_global_symbol_id {
			continue
		}
		if env.symbols[gid].parent == nil_global_symbol_id && lsym.parent != mem.nil_symbol_id {
			env.symbols[gid].parent = env.get_global_by_idx(f_idx, lsym.parent)
		}
		if env.symbols[gid].export_symbol == nil_global_symbol_id
			&& lsym.export_symbol != mem.nil_symbol_id {
			env.symbols[gid].export_symbol = env.get_global_by_idx(f_idx, lsym.export_symbol)
		}
		if lsym.members != binder.nil_symbol_table_id {
			mkeys := bf.symbol_tables.keys(lsym.members)
			fresh_m := env.symbols[gid].first_member == 0
			mut mi := 0
			for k in mkeys {
				msym := bf.symbol_tables.get(lsym.members, k)
				if msym != mem.nil_symbol_id {
					mgid := env.get_global_by_idx(f_idx, msym)
					if mgid != nil_global_symbol_id {
						if fresh_m {
							env.append_member_unchecked(gid, k, mgid, mi >= 6)
						} else {
							env.set_member(gid, k, mgid)
						}
						mi++
					}
				}
			}
		}
		if lsym.exports != binder.nil_symbol_table_id {
			ekeys := bf.symbol_tables.keys(lsym.exports)
			fresh_e := env.symbols[gid].first_export == 0
			mut ei := 0
			for k in ekeys {
				esym := bf.symbol_tables.get(lsym.exports, k)
				if esym != mem.nil_symbol_id {
					egid := env.get_global_by_idx(f_idx, esym)
					if egid != nil_global_symbol_id {
						if fresh_e {
							env.append_export_unchecked(gid, k, egid, ei >= 6)
						} else {
							env.set_export(gid, k, egid)
						}
						ei++
					}
				}
			}
		}
	}
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) merge_file_ambients_and_globals(f_idx int, is_script bool, mut seen_global_nodes mem.FlatMapU64[u8], mut merged_global_augs mem.FlatMapU64[u8], glob_kw_atom mem.AtomId, glob_internal_atom mem.AtomId) {
	bf := env.bound_files[f_idx]
	// Merge script-file globals into env.globals (zero-alloc direct table scan when small/unmanaged)
	if is_script {
		if bf.locals != binder.nil_symbol_table_id {
			env.merge_table_to_global(f_idx, bf, bf.locals, false)
		}
	}

	// Merge UMD `export as namespace X` global exports
	if bf.global_exports != binder.nil_symbol_table_id {
		env.merge_table_to_global_reexports(f_idx, bf, bf.global_exports)
	}

	// Merge `declare global` blocks and `declare module "..."` ambient modules
	if bf.ambient_modules.len > 0 {
		sf := env.files[f_idx]
		fid := sf.file_id
		for am in bf.ambient_modules {
			if binder.is_global_scope_augmentation(sf, am.node) {
				if am.symbol != mem.nil_symbol_id {
					agid := env.get_global_by_idx(f_idx, am.symbol)
					env.merge_global_augmentation_block(f_idx, sf, bf, am.node, agid,
						mut merged_global_augs)
				}
			} else {
				clean := strip_quotes(am.name)
				agid := env.get_global_by_idx(f_idx, am.symbol)
				if agid != nil_global_symbol_id {
					if existing := env.ambient_modules[clean] {
						env.merge_symbol_data(existing, agid, false)
						env.set_global_by_idx(f_idx, am.symbol, existing)
					} else {
						env.ambient_modules[clean] = agid
					}
					// Also lift `declare global { ... }` blocks nested inside ambient modules (e.g. `@types/node/process.d.ts`, `buffer.d.ts`, `module.d.ts`)
					if seen_global_nodes.count() > 0 {
						seen_global_nodes.clear()
					}
					if g_sym := env.get_export(agid, glob_kw_atom) {
						g_node := if d0 := env.symbol_decl_first(g_sym) {
							d0.node
						} else {
							mem.nil_node_id
						}
						if g_node != mem.nil_node_id {
							seen_global_nodes.set(u64(u32(g_node)), 1)
						}
						env.merge_global_augmentation_block(f_idx, sf, bf, g_node, g_sym,
							mut merged_global_augs)
					}
					if g_sym2 := env.get_export(agid, glob_internal_atom) {
						g_node2 := if d0 := env.symbol_decl_first(g_sym2) {
							d0.node
						} else {
							mem.nil_node_id
						}
						if g_node2 != mem.nil_node_id {
							seen_global_nodes.set(u64(u32(g_node2)), 1)
						}
						env.merge_global_augmentation_block(f_idx, sf, bf, g_node2, g_sym2,
							mut merged_global_augs)
					}
					am_body := sf.tree.body_of(am.node)
					if am_body != mem.nil_node_id {
						for st in sf.tree.list_slice(sf.tree.statements_of(am_body)) {
							if !seen_global_nodes.contains(u64(u32(st)))
								&& sf.kind(st) == .module_declaration
								&& is_global_aug_node(sf, st) {
								st_lsym := bf.symbol_of(st)
								if st_lsym != mem.nil_symbol_id {
									st_gid := env.get_global_id(fid, st_lsym)
									if st_gid != nil_global_symbol_id {
										seen_global_nodes.set(u64(u32(st)), 1)
										env.merge_global_augmentation_block(f_idx, sf, bf,
											st, st_gid, mut merged_global_augs)
									}
								}
							}
						}
					}
				}
			}
		}
	}

	// Also merge top-level `declare global` blocks in script files (not listed in bf.ambient_modules)
	if is_script && (bf.has_global_aug || env.files[f_idx].module_augmentations.len > 0) {
		sf := env.files[f_idx]
		for st in sf.statement_nodes() {
			if sf.kind(st) == .module_declaration && is_global_aug_node(sf, st) {
				st_lsym := bf.symbol_of(st)
				if st_lsym != mem.nil_symbol_id {
					st_gid := env.get_global_by_idx(f_idx, st_lsym)
					if st_gid != nil_global_symbol_id {
						env.merge_global_augmentation_block(f_idx, sf, bf, st, st_gid,
							mut merged_global_augs)
					}
				}
			}
		}
	}

	for pam in bf.pattern_ambient_modules {
		pgid := env.get_global_by_idx(f_idx, pam.symbol)
		if pgid != nil_global_symbol_id {
			env.pattern_ambient_modules << PatternAmbientEntry{
				pattern: pam.pattern
				symbol:  pgid
			}
		}
	}
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) merge_module_augmentations_pass2(aug_file_indices []int, mut merged_global_augs mem.FlatMapU64[u8]) {
	mut unres_rel_cnt := 0
	if stdatomic.load_u64(&env.file_by_path_ready) == 0 && env.files.len >= 512 {
		for f_idx in aug_file_indices {
			bf := env.bound_files[f_idx]
			sf := env.files[f_idx]
			for aug_node in bf.module_augmentations {
				name_node := sf.tree.name_of(aug_node)
				if name_node == mem.nil_node_id {
					continue
				}
				mod_name := strip_quotes(sf.tree.text_of(name_node))
				if !(mod_name.starts_with('.') || mod_name.starts_with('/')) {
					continue
				}
				if env.resolved_import_nodes.contains((u64(sf.file_id) << 32) | u64(name_node))
					|| env.resolved_import_nodes.contains((u64(sf.file_id) << 32) | u64(aug_node)) {
					continue
				}
				unres_rel_cnt++
				if unres_rel_cnt >= 2 {
					break
				}
			}
			if unres_rel_cnt >= 2 {
				break
			}
		}
		if unres_rel_cnt >= 2 {
			env.ensure_file_by_path()
		}
	}
	mut rel_fast_cnt := 0
	for f_idx in aug_file_indices {
		bf := env.bound_files[f_idx]
		sf := env.files[f_idx]
		for aug_node in bf.module_augmentations {
			name_node := sf.tree.name_of(aug_node)
			if name_node == mem.nil_node_id {
				continue
			}
			mod_name := strip_quotes(sf.tree.text_of(name_node))
			aug_local := bf.symbol_of(aug_node)
			if aug_local == mem.nil_symbol_id {
				continue
			}
			aug_gid := env.get_global_id(sf.file_id, aug_local)
			if aug_gid == nil_global_symbol_id {
				continue
			}
			if is_global_aug_node(sf, aug_node)
				|| (sf.kind(name_node) == .identifier && sf.tree.identifier_text(name_node) == 'global') {
				env.merge_global_augmentation_block(f_idx, sf, bf, aug_node, aug_gid,
					mut merged_global_augs)
				continue
			}
			mut target_fid := env.resolved_import_nodes.get_or_default((u64(sf.file_id) << 32) | u64(name_node),
				mem.nil_file_id)
			if target_fid == mem.nil_file_id {
				target_fid = env.resolved_import_nodes.get_or_default((u64(sf.file_id) << 32) | u64(aug_node),
					mem.nil_file_id)
			}
			if target_fid == mem.nil_file_id {
				if mod_name.starts_with('.') || mod_name.starts_with('/') {
					if stdatomic.load_u64(&env.file_by_path_ready) == 0 && rel_fast_cnt < 4 {
						rel_fast_cnt++
						target_fid = env.resolve_rel_module_spec_fast(sf, mod_name)
					} else {
						target_fid = env.resolve_module_specifier(sf.file_id, mod_name)
					}
				} else {
					if !env.bare_spec_ready {
						env.ensure_bare_spec_to_fid_for_augs(aug_file_indices)
					}
					if bf_fid := env.bare_spec_to_fid[mod_name] {
						target_fid = bf_fid
					}
				}
			}
			if target_fid != mem.nil_file_id {
				t_idx := env.file_index(target_fid)
				if t_idx >= 0 && env.module_symbols[t_idx] != nil_global_symbol_id {
					env.merge_symbol_data_ex(env.module_symbols[t_idx], aug_gid, false,
						true)
					continue
				}
			}
			if existing := env.ambient_modules[mod_name] {
				env.merge_symbol_data_ex(existing, aug_gid, false, true)
			}
		}
	}
}

struct EdgePageCursor {
mut:
	child_dir   &voidptr                   = unsafe { nil }
	p_idx       int                        = -1
	pg          &SlabPage[SymbolChildEdge] = unsafe { nil }
	sym_base    u32
	edge_cursor u32
	edge_end    u32
	bf_tables   &binder.SymbolTableData = unsafe { nil }
	bf_tlen     int
	bf_akeys    &mem.AtomId   = unsafe { nil }
	bf_avals    &mem.SymbolId = unsafe { nil }
	kv_init     int
}

@[direct_array_access; inline]
fn emit_parallel_tiny_edges(bf_akeys &mem.AtomId, bf_avals &mem.SymbolId, off int, n int, edge_cursor_in u32, mut cur EdgePageCursor) (u32, u32) {
	mut edge_cursor := edge_cursor_in
	mut first_e := u32(0)
	mut last_ep := unsafe { &SymbolChildEdge(nil) }
	mut cur_p_idx := cur.p_idx
	mut cur_pg := cur.pg
	sym_base := cur.sym_base
	if _likely_(cur_p_idx == int(edge_cursor >> slab_page_shift)
		&& (edge_cursor & slab_page_mask) + u32(n) <= slab_page_size) {
		pg := cur_pg
		start_eid := edge_cursor
		mut ep_cur := unsafe { &pg.items[int(start_eid & slab_page_mask)] }
		for i := off; i < off + n; i++ {
			k := unsafe { bf_akeys[i] }
			msym := unsafe { bf_avals[i] }
			if _unlikely_(msym == mem.nil_symbol_id || k == mem.empty_atom_id) {
				continue
			}
			edge_cursor++
			unsafe {
				ep_cur.name_atom = k
				ep_cur.target = GlobalSymbolId(sym_base + u32(msym))
				ep_cur.next = edge_cursor
				last_ep = ep_cur
				ep_cur++
			}
		}
		if _likely_(edge_cursor != start_eid) {
			first_e = start_eid
			unsafe {
				last_ep.next = 0
			}
		}
		return edge_cursor, first_e
	}
	child_dir := cur.child_dir
	for i := off; i < off + n; i++ {
		k := unsafe { bf_akeys[i] }
		msym := unsafe { bf_avals[i] }
		if _unlikely_(msym == mem.nil_symbol_id || k == mem.empty_atom_id) {
			continue
		}
		eid := edge_cursor
		edge_cursor++
		p_idx := int(eid >> slab_page_shift)
		if _unlikely_(p_idx != cur_p_idx) {
			cur_p_idx = p_idx
			cur_pg = unsafe { &SlabPage[SymbolChildEdge](child_dir[p_idx]) }
		}
		unsafe {
			mut ep := &cur_pg.items[int(eid & slab_page_mask)]
			ep.name_atom = k
			ep.target = GlobalSymbolId(sym_base + u32(msym))
			if first_e == 0 {
				first_e = eid
			} else {
				last_ep.next = eid
			}
			last_ep = ep
		}
	}
	if !isnil(last_ep) {
		unsafe {
			last_ep.next = 0
		}
	}
	cur.p_idx = cur_p_idx
	cur.pg = cur_pg
	return edge_cursor, first_e
}

@[direct_array_access; noinline]
fn emit_parallel_many_small_edges(bf_akeys &mem.AtomId, bf_avals &mem.SymbolId, off int, n int, gid GlobalSymbolId, edge_cursor_in u32, kv_cursor_in int, kvs &EdgeKV, mut cur EdgePageCursor) (u32, int, u32) {
	mut edge_cursor := edge_cursor_in
	mut kv_cursor := kv_cursor_in
	mut first_e := u32(0)
	mut last_ep := unsafe { &SymbolChildEdge(nil) }
	mut cur_p_idx := cur.p_idx
	mut cur_pg := cur.pg
	mut edge_idx := 0
	sym_base := cur.sym_base
	kv_prefix := u64(gid) << 32
	if _likely_(cur_p_idx == int(edge_cursor >> slab_page_shift)
		&& (edge_cursor & slab_page_mask) + u32(n) <= slab_page_size) {
		pg := cur_pg
		start_eid := edge_cursor
		mut ep_cur := unsafe { &pg.items[int(start_eid & slab_page_mask)] }
		for i := off; i < off + n; i++ {
			k := unsafe { bf_akeys[i] }
			msym := unsafe { bf_avals[i] }
			if _unlikely_(msym == mem.nil_symbol_id || k == mem.empty_atom_id) {
				continue
			}
			mgid := GlobalSymbolId(sym_base + u32(msym))
			edge_cursor++
			unsafe {
				ep_cur.name_atom = k
				ep_cur.target = mgid
				ep_cur.next = edge_cursor
				last_ep = ep_cur
				ep_cur++
				if edge_idx >= 6 {
					mut dst := &kvs[kv_cursor]
					dst.key = kv_prefix | u64(k)
					dst.target = mgid
					kv_cursor++
				}
			}
			edge_idx++
		}
		if _likely_(edge_cursor != start_eid) {
			first_e = start_eid
			unsafe {
				last_ep.next = 0
			}
		}
		return edge_cursor, kv_cursor, first_e
	}
	child_dir := cur.child_dir
	for i := off; i < off + n; i++ {
		k := unsafe { bf_akeys[i] }
		msym := unsafe { bf_avals[i] }
		if _unlikely_(msym == mem.nil_symbol_id || k == mem.empty_atom_id) {
			continue
		}
		mgid := GlobalSymbolId(sym_base + u32(msym))
		eid := edge_cursor
		edge_cursor++
		p_idx := int(eid >> slab_page_shift)
		if _unlikely_(p_idx != cur_p_idx) {
			cur_p_idx = p_idx
			cur_pg = unsafe { &SlabPage[SymbolChildEdge](child_dir[p_idx]) }
		}
		unsafe {
			mut ep := &cur_pg.items[int(eid & slab_page_mask)]
			ep.name_atom = k
			ep.target = mgid
			if first_e == 0 {
				first_e = eid
			} else {
				last_ep.next = eid
			}
			last_ep = ep
			if edge_idx >= 6 {
				mut dst := &kvs[kv_cursor]
				dst.key = kv_prefix | u64(k)
				dst.target = mgid
				kv_cursor++
			}
		}
		edge_idx++
	}
	if !isnil(last_ep) {
		unsafe {
			last_ep.next = 0
		}
	}
	cur.p_idx = cur_p_idx
	cur.pg = cur_pg
	return edge_cursor, kv_cursor, first_e
}

@[direct_array_access; noinline]
fn emit_parallel_large_edges(bf &binder.BoundFile, tbl &binder.SymbolTableData, gid GlobalSymbolId, edge_cursor_in u32, kv_cursor_in int, kvs &EdgeKV, mut cur EdgePageCursor) (u32, int, u32) {
	mut edge_cursor := edge_cursor_in
	mut kv_cursor := kv_cursor_in
	mut first_e := u32(0)
	mut last_ep := unsafe { &SymbolChildEdge(nil) }
	mut cur_p_idx := cur.p_idx
	mut cur_pg := cur.pg
	mut edge_idx := 0
	sym_base := cur.sym_base
	child_dir := cur.child_dir
	kv_prefix := u64(gid) << 32
	if tbl.use_unmanaged_map {
		ov := unsafe { &bf.symbol_tables.overflow[tbl.small_off] }
		uk_ptr := unsafe { &mem.AtomId(ov.u_keys.data) }
		uk_len := ov.u_keys.len
		has_vals := ov.u_vals.len == uk_len && uk_len > 0
		uv_ptr := if has_vals {
			unsafe { &mem.SymbolId(ov.u_vals.data) }
		} else {
			unsafe { &mem.SymbolId(nil) }
		}
		if _likely_(has_vals && cur_p_idx == int(edge_cursor >> slab_page_shift)
			&& (edge_cursor & slab_page_mask) + u32(uk_len) <= slab_page_size) {
			pg := cur_pg
			start_eid := edge_cursor
			mut ep_cur := unsafe { &pg.items[int(start_eid & slab_page_mask)] }
			for i := 0; i < uk_len; i++ {
				k := unsafe { uk_ptr[i] }
				msym := unsafe { uv_ptr[i] }
				if _unlikely_(msym == mem.nil_symbol_id || k == mem.empty_atom_id) {
					continue
				}
				mgid := GlobalSymbolId(sym_base + u32(msym))
				edge_cursor++
				unsafe {
					ep_cur.name_atom = k
					ep_cur.target = mgid
					ep_cur.next = edge_cursor
					last_ep = ep_cur
					ep_cur++
					if edge_idx >= 6 {
						mut dst := &kvs[kv_cursor]
						dst.key = kv_prefix | u64(k)
						dst.target = mgid
						kv_cursor++
					}
				}
				edge_idx++
			}
			if _likely_(edge_cursor != start_eid) {
				first_e = start_eid
				unsafe {
					last_ep.next = 0
				}
			}
			return edge_cursor, kv_cursor, first_e
		} else {
			for i := 0; i < uk_len; i++ {
				k := unsafe { uk_ptr[i] }
				msym := if has_vals {
					unsafe { uv_ptr[i] }
				} else {
					mem.SymbolId(ov.u_entries.get_or_zero(u32(k)))
				}
				if msym == mem.nil_symbol_id || k == mem.empty_atom_id {
					continue
				}
				mgid := GlobalSymbolId(sym_base + u32(msym))
				eid := edge_cursor
				edge_cursor++
				p_idx := int(eid >> slab_page_shift)
				if _unlikely_(p_idx != cur_p_idx) {
					cur_p_idx = p_idx
					cur_pg = unsafe { &SlabPage[SymbolChildEdge](child_dir[p_idx]) }
				}
				unsafe {
					mut ep := &cur_pg.items[int(eid & slab_page_mask)]
					ep.name_atom = k
					ep.target = mgid
					if first_e == 0 {
						first_e = eid
					} else {
						last_ep.next = eid
					}
					last_ep = ep
					if edge_idx >= 6 {
						mut dst := &kvs[kv_cursor]
						dst.key = kv_prefix | u64(k)
						dst.target = mgid
						kv_cursor++
					}
				}
				edge_idx++
			}
		}
	} else if int(tbl.small_off) < bf.symbol_tables.legacy_overflow.len {
		lov := unsafe { &bf.symbol_tables.legacy_overflow[tbl.small_off] }
		for k in lov.keys {
			if v := lov.entries.get(u32(k)) {
				msym := mem.SymbolId(v)
				if msym == mem.nil_symbol_id || k == mem.empty_atom_id {
					continue
				}
				mgid := GlobalSymbolId(sym_base + u32(msym))
				eid := edge_cursor
				edge_cursor++
				p_idx := int(eid >> slab_page_shift)
				if p_idx != cur_p_idx {
					cur_p_idx = p_idx
					cur_pg = unsafe { &SlabPage[SymbolChildEdge](child_dir[p_idx]) }
				}
				unsafe {
					mut ep := &cur_pg.items[int(eid & slab_page_mask)]
					ep.name_atom = k
					ep.target = mgid
					if first_e == 0 {
						first_e = eid
					} else {
						last_ep.next = eid
					}
					last_ep = ep
					if edge_idx >= 6 {
						mut dst := &kvs[kv_cursor]
						dst.key = kv_prefix | u64(k)
						dst.target = mgid
						kv_cursor++
					}
				}
				edge_idx++
			}
		}
	}
	if !isnil(last_ep) {
		unsafe {
			last_ep.next = 0
		}
	}
	cur.p_idx = cur_p_idx
	cur.pg = cur_pg
	return edge_cursor, kv_cursor, first_e
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) emit_worker_table_edges_multi(bf &binder.BoundFile, tbl &binder.SymbolTableData, s_i int, kvs_ptr &&EdgeKV, cap_ptr &int, len_ptr &int, mut edge_cur EdgePageCursor) u32 {
	mut edge_cursor := edge_cur.edge_cursor
	mut edge_end := edge_cur.edge_end
	cnt := if tbl.use_small {
		int(tbl.small_len)
	} else {
		table_entry_count_fast(bf, tbl)
	}
	if cnt > 0 {
		if _unlikely_(edge_cursor + u32(cnt) > edge_end) {
			edge_cursor, edge_end = env.refill_worker_edges(cnt, edge_end == 0, mut edge_cur)
		}
		if tbl.use_small && cnt <= 6 {
			edge_cursor_out, first_e := emit_parallel_tiny_edges(edge_cur.bf_akeys,
				edge_cur.bf_avals, int(tbl.small_off), cnt, edge_cursor, mut edge_cur)
			edge_cur.edge_cursor = edge_cursor_out
			edge_cur.edge_end = edge_end
			return first_e
		}
		cur_len := unsafe { *len_ptr }
		if _unlikely_(cnt > 6 && cur_len + (cnt - 6) > unsafe { *cap_ptr }) {
			grow_edge_kvs(kvs_ptr, cap_ptr, cur_len, cnt - 6, edge_cur.kv_init)
		}
		gid := GlobalSymbolId(edge_cur.sym_base + u32(s_i))
		mut first_edge := u32(0)
		mut new_len := cur_len
		if tbl.use_small {
			edge_cursor, new_len, first_edge = emit_parallel_many_small_edges(edge_cur.bf_akeys,
				edge_cur.bf_avals, int(tbl.small_off), cnt, gid, edge_cursor, cur_len,
				unsafe { *kvs_ptr }, mut edge_cur)
		} else {
			edge_cursor, new_len, first_edge = emit_parallel_large_edges(bf, tbl, gid,
				edge_cursor, cur_len, unsafe { *kvs_ptr }, mut edge_cur)
		}
		unsafe {
			*len_ptr = new_len
		}
		edge_cur.edge_cursor = edge_cursor
		edge_cur.edge_end = edge_end
		return first_edge
	}
	return 0
}

@[direct_array_access; inline]
fn (mut env ProgramEnv) emit_worker_table_edges(bf &binder.BoundFile, tbl_id binder.SymbolTableId, s_i int, kvs_ptr &&EdgeKV, cap_ptr &int, len_ptr &int, mut edge_cur EdgePageCursor) u32 {
	if int(tbl_id) >= edge_cur.bf_tlen {
		return 0
	}
	tbl := unsafe { &edge_cur.bf_tables[tbl_id] }
	if _likely_(tbl.use_small && tbl.small_len == 1) {
		off := int(tbl.small_off)
		k := unsafe { edge_cur.bf_akeys[off] }
		csym := unsafe { edge_cur.bf_avals[off] }
		if _likely_(csym != mem.nil_symbol_id && k != mem.empty_atom_id) {
			mut edge_cursor := edge_cur.edge_cursor
			if _unlikely_(edge_cursor >= edge_cur.edge_end) {
				edge_cursor, edge_cur.edge_end = env.refill_worker_edges(1, edge_cur.edge_end == 0,
					mut edge_cur)
			}
			eid := edge_cursor
			edge_cur.edge_cursor = edge_cursor + 1
			p_idx := int(eid >> slab_page_shift)
			if _unlikely_(p_idx != edge_cur.p_idx) {
				edge_cur.p_idx = p_idx
				edge_cur.pg = unsafe { &SlabPage[SymbolChildEdge](edge_cur.child_dir[p_idx]) }
			}
			unsafe {
				mut ep := &edge_cur.pg.items[int(eid & slab_page_mask)]
				ep.name_atom = k
				ep.target = GlobalSymbolId(edge_cur.sym_base + u32(csym))
				ep.next = 0
			}
			return eid
		}
		return 0
	}
	if !tbl.use_small || tbl.small_len > 1 {
		return env.emit_worker_table_edges_multi(bf, tbl, s_i, kvs_ptr, cap_ptr, len_ptr,
			mut edge_cur)
	}
	return 0
}

@[direct_array_access; inline]
fn (mut env ProgramEnv) emit_worker_symbol_edges(bf &binder.BoundFile, s_i int, lsym &binder.SymbolData, mut w_out MergeWorkerOutput, mut edge_cur EdgePageCursor) (u32, u32) {
	mut first_m := u32(0)
	if lsym.members != binder.nil_symbol_table_id {
		first_m = env.emit_worker_table_edges(bf, lsym.members, s_i, &w_out.mem_kvs,
			&w_out.mem_cap, &w_out.mem_len, mut edge_cur)
	}
	mut first_e := u32(0)
	if lsym.exports != binder.nil_symbol_table_id {
		first_e = env.emit_worker_table_edges(bf, lsym.exports, s_i, &w_out.exp_kvs,
			&w_out.exp_cap, &w_out.exp_len, mut edge_cur)
	}
	return first_m, first_e
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) merge_huge_file_worker(bf &binder.BoundFile, fid mem.FileId, sym_base u32, sym_n int, decl_c_idx_ptr &u32, decl_base_ptr &u32, decl_data_ptr &&SymbolDecl, decl_len_ptr &int, decl_cap_ptr &int, mut w_out MergeWorkerOutput, mut edge_cur EdgePageCursor, env_syms &CompactGlobalSymbol) {
	bf_syms := unsafe { &binder.SymbolData(bf.symbols.items.data) }
	edge_cur.bf_tables = unsafe { &binder.SymbolTableData(bf.symbol_tables.tables.data) }
	edge_cur.bf_tlen = bf.symbol_tables.tables.len
	edge_cur.bf_akeys = unsafe { &mem.AtomId(bf.symbol_tables.arena_keys.data) }
	edge_cur.bf_avals = unsafe { &mem.SymbolId(bf.symbol_tables.arena_vals.data) }
	bf_decl_nodes := unsafe { &mem.NodeId(bf.decl_arena.data) }
	mut decl_c_idx := unsafe { *decl_c_idx_ptr }
	mut decl_base := unsafe { *decl_base_ptr }
	mut decl_data := unsafe { *decl_data_ptr }
	mut decl_len := unsafe { *decl_len_ptr }
	mut decl_cap := unsafe { *decl_cap_ptr }
	mut sym_ep := unsafe { &env_syms[sym_base + 1] }
	for s_i in 1 .. sym_n {
		lsym_id := mem.SymbolId(s_i)
		lsym := unsafe { &bf_syms[s_i] }
		d_len := lsym.decl_len
		mut d_start := u32(0)
		mut d_inl := false
		if d_len > 0 {
			if use_inline_dlen1 && _likely_(d_len == 1) {
				d_start = lsym.decl_start
				d_inl = true
			} else {
				if _unlikely_(isnil(decl_data) || decl_len + int(d_len) > decl_cap) {
					rem := if use_inline_dlen1 {
						int(d_len)
					} else {
						sym_n - s_i + int(d_len)
					}
					want := if rem > (1 << 20) {
						1 << 20
					} else if use_inline_dlen1 && rem < 4096 {
						4096
					} else {
						rem
					}
					decl_c_idx, decl_data, decl_cap = env.refill_worker_decls(want, decl_c_idx,
						decl_data, decl_len)
					decl_len = 0
					decl_base = decl_c_idx << 20
				}
				d_start = decl_base | u32(decl_len)
				mut decl_dst := unsafe { decl_data + decl_len }
				decl_len += int(d_len)
				if _likely_(d_len == 1) {
					unsafe {
						*decl_dst = SymbolDecl{
							file_id:   fid
							node:      mem.NodeId(lsym.decl_start)
							local_sym: lsym_id
						}
					}
				} else {
					unsafe {
						src_ptr := bf_decl_nodes + lsym.decl_start
						for i in 0 .. int(d_len) {
							decl_dst[i] = SymbolDecl{
								file_id:   fid
								node:      src_ptr[i]
								local_sym: lsym_id
							}
						}
					}
				}
			}
		}
		mut first_m := u32(0)
		mut first_e := u32(0)
		if lsym.members != binder.nil_symbol_table_id
			|| lsym.exports != binder.nil_symbol_table_id {
			first_m, first_e = env.emit_worker_symbol_edges(bf, s_i, lsym, mut w_out,
				mut edge_cur)
		}
		unsafe {
			sym_ep.flags = lsym.flags
			sym_ep.name_atom = lsym.name_atom
			sym_ep.value_file = if lsym.value_decl != mem.nil_node_id {
				fid
			} else {
				mem.nil_file_id
			}
			sym_ep.value_decl = lsym.value_decl
			sym_ep.decl_start = d_start
			sym_ep.decl_len = d_len
			sym_ep.first_member = first_m
			sym_ep.first_export = first_e
			sym_ep.parent = if lsym.parent != mem.nil_symbol_id {
				GlobalSymbolId(sym_base + u32(lsym.parent))
			} else {
				nil_global_symbol_id
			}
			sym_ep.export_symbol = if lsym.export_symbol != mem.nil_symbol_id {
				GlobalSymbolId(sym_base + u32(lsym.export_symbol))
			} else {
				nil_global_symbol_id
			}
			sym_ep.is_builtin = false
			sym_ep.decl_inline = d_inl
			sym_ep++
		}
	}
	unsafe {
		*decl_c_idx_ptr = decl_c_idx
		*decl_base_ptr = decl_base
		*decl_data_ptr = decl_data
		*decl_len_ptr = decl_len
		*decl_cap_ptr = decl_cap
	}
}

@[direct_array_access; noinline]
fn (mut env ProgramEnv) merge_worker_symbol_slow(bf &binder.BoundFile, fid mem.FileId, sym_base u32, s_i int, lsym &binder.SymbolData, bf_decl_nodes &mem.NodeId, decl_base u32, decl_data &SymbolDecl, decl_len_ptr &int, mut w_out MergeWorkerOutput, mut edge_cur EdgePageCursor, mut sym_ep CompactGlobalSymbol) {
	lsym_id := mem.SymbolId(s_i)
	d_len := lsym.decl_len
	mut d_start := u32(0)
	mut d_inl := false
	mut decl_len := unsafe { *decl_len_ptr }
	if use_inline_dlen1 && _likely_(d_len == 1) {
		d_start = lsym.decl_start
		d_inl = true
	} else if _likely_(d_len == 1) {
		d_start = decl_base | u32(decl_len)
		unsafe {
			decl_data[decl_len] = SymbolDecl{
				file_id:   fid
				node:      mem.NodeId(lsym.decl_start)
				local_sym: lsym_id
			}
		}
		decl_len++
	} else if d_len > 1 {
		d_start = decl_base | u32(decl_len)
		mut decl_dst := unsafe { decl_data + decl_len }
		decl_len += int(d_len)
		unsafe {
			src_ptr := bf_decl_nodes + lsym.decl_start
			for i in 0 .. int(d_len) {
				decl_dst[i] = SymbolDecl{
					file_id:   fid
					node:      src_ptr[i]
					local_sym: lsym_id
				}
			}
		}
	}
	unsafe {
		*decl_len_ptr = decl_len
	}
	mut first_m := u32(0)
	mut first_e := u32(0)
	if _unlikely_((u32(lsym.members) | u32(lsym.exports)) != 0) {
		first_m, first_e = env.emit_worker_symbol_edges(bf, s_i, lsym, mut w_out, mut edge_cur)
	}
	sym_ep.flags = lsym.flags
	sym_ep.name_atom = lsym.name_atom
	sym_ep.value_file = if lsym.value_decl != mem.nil_node_id { fid } else { mem.nil_file_id }
	sym_ep.value_decl = lsym.value_decl
	sym_ep.decl_start = d_start
	sym_ep.decl_len = d_len
	sym_ep.first_member = first_m
	sym_ep.first_export = first_e
	sym_ep.parent = if lsym.parent != mem.nil_symbol_id {
		GlobalSymbolId(sym_base + u32(lsym.parent))
	} else {
		nil_global_symbol_id
	}
	sym_ep.export_symbol = if lsym.export_symbol != mem.nil_symbol_id {
		GlobalSymbolId(sym_base + u32(lsym.export_symbol))
	} else {
		nil_global_symbol_id
	}
	sym_ep.is_builtin = false
	sym_ep.decl_inline = d_inl
}

@[direct_array_access]
fn (mut env ProgramEnv) merge_symbols_worker(merge_order &int, huge_len int, heavy_len int, n_workers int, needs_pass1 &u8, is_cjs bool, w_out_ptr &MergeWorkerOutput) {
	mut w_out := unsafe { w_out_ptr }
	n := env.bound_files.len
	env_syms := unsafe { &CompactGlobalSymbol(env.symbols.data) }
	mut kv_init := (env.local_to_global_cap / (if n_workers > 0 { n_workers } else { 1 })) / 16
	if kv_init < 1024 {
		kv_init = 1024
	} else if kv_init > 8192 {
		kv_init = 8192
	}
	mut edge_cur := EdgePageCursor{
		edge_cursor: w_out.edge_init_start
		edge_end:    w_out.edge_init_end
		kv_init:     kv_init
	}
	if edge_cur.edge_end > edge_cur.edge_cursor && !isnil(w_out.edge_init_dir) {
		p_idx0 := int(edge_cur.edge_cursor >> slab_page_shift)
		edge_cur.child_dir = w_out.edge_init_dir
		edge_cur.p_idx = p_idx0
		edge_cur.pg = unsafe { &SlabPage[SymbolChildEdge](edge_cur.child_dir[p_idx0]) }
	}
	mut decl_c_idx := u32(0)
	mut decl_base := u32(0)
	mut decl_data := unsafe { &SymbolDecl(nil) }
	mut decl_len := 0
	mut decl_cap := 0
	small_batch := if n - heavy_len > 1024 { 32 } else { 16 }
	med_batch := 2
	mut batch := if huge_len > 0 {
		1
	} else if heavy_len > 0 {
		med_batch
	} else {
		small_batch
	}
	for {
		cur_batch := batch
		old_f := stdatomic.fetch_add_u64(&env.next_merge_sym, u64(cur_batch))
		if int(old_f) >= n {
			break
		}
		if cur_batch == 1 && int(old_f) >= huge_len {
			batch = if int(old_f) < heavy_len { med_batch } else { small_batch }
		} else if cur_batch == med_batch && int(old_f) >= heavy_len {
			batch = small_batch
		}
		end_f := if int(old_f) + cur_batch > n { n } else { int(old_f) + cur_batch }
		for ord_idx in int(old_f) .. end_f {
			f_idx := unsafe { merge_order[ord_idx] }
			if ord_idx + 1 < end_f {
				next_f := unsafe { merge_order[ord_idx + 1] }
				mem.prefetch_read(env.bound_files[next_f])
			}
			bf := env.bound_files[f_idx]
			sf := env.files[f_idx]
			fid := sf.file_id
			sym_base := env.file_sym_base[f_idx]
			unsafe {
				env_syms[sym_base] = CompactGlobalSymbol{}
			}
			if bf.symbol != mem.nil_symbol_id {
				env.module_symbols[f_idx] = GlobalSymbolId(sym_base + u32(bf.symbol))
			}
			is_ext := bf.is_external_module() || (is_cjs && bf.common_js_module_indicator != mem.nil_node_id)
			if !is_ext || bf.global_exports != binder.nil_symbol_table_id
				|| bf.ambient_modules.len > 0 || bf.pattern_ambient_modules.len > 0
				|| bf.module_augmentations.len > 0 {
				unsafe {
					needs_pass1[f_idx] = if bf.module_augmentations.len > 0 { u8(2) } else { u8(1) }
				}
			}
			edge_cur.sym_base = sym_base
			sym_n := bf.symbols.items.len
			if sym_n < 2 {
				continue
			}
			file_max_decls := if use_inline_dlen1 {
				bf.decl_arena.len
			} else {
				sym_n + bf.decl_arena.len
			}
			if _unlikely_(file_max_decls > (1 << 20)) {
				env.merge_huge_file_worker(bf, fid, sym_base, sym_n, &decl_c_idx, &decl_base,
					&decl_data, &decl_len, &decl_cap, mut w_out, mut edge_cur, env_syms)
				continue
			}
			if _unlikely_(file_max_decls > 0
				&& (isnil(decl_data) || decl_len + file_max_decls > decl_cap)) {
				decl_c_idx, decl_data, decl_cap = env.refill_worker_decls(file_max_decls,
					decl_c_idx, decl_data, decl_len)
				decl_len = 0
				decl_base = decl_c_idx << 20
			}
			bf_syms := unsafe { &binder.SymbolData(bf.symbols.items.data) }
			edge_cur.bf_tables = unsafe { &binder.SymbolTableData(bf.symbol_tables.tables.data) }
			edge_cur.bf_tlen = bf.symbol_tables.tables.len
			edge_cur.bf_akeys = unsafe { &mem.AtomId(bf.symbol_tables.arena_keys.data) }
			edge_cur.bf_avals = unsafe { &mem.SymbolId(bf.symbol_tables.arena_vals.data) }
			bf_decl_nodes := unsafe { &mem.NodeId(bf.decl_arena.data) }
			mut sym_ep := unsafe { &env_syms[sym_base + 1] }
			mut has_merged_alias := false
			for s_i in 1 .. sym_n {
				if (s_i & 1) == 0 && s_i + 6 < sym_n {
					unsafe {
						mem.prefetch_read(&bf_syms[s_i + 6])
						mem.prefetch_write(sym_ep + 6)
					}
				}
				lsym := unsafe { &bf_syms[s_i] }
				if _unlikely_(lsym.decl_len > 1 && (lsym.flags & binder.sym_alias) != 0
					&& (lsym.flags & ~binder.sym_alias) != 0) {
					has_merged_alias = true
				}
				if _likely_(use_inline_dlen1 && lsym.decl_len == 1
					&& (u32(lsym.members) | u32(lsym.exports)) == 0) {
					unsafe {
						sym_ep.flags = lsym.flags
						sym_ep.name_atom = lsym.name_atom
						sym_ep.value_file = if lsym.value_decl != mem.nil_node_id {
							fid
						} else {
							mem.nil_file_id
						}
						sym_ep.value_decl = lsym.value_decl
						sym_ep.decl_start = lsym.decl_start
						sym_ep.decl_len = 1
						sym_ep.first_member = 0
						sym_ep.first_export = 0
						sym_ep.parent = if lsym.parent != mem.nil_symbol_id {
							GlobalSymbolId(sym_base + u32(lsym.parent))
						} else {
							nil_global_symbol_id
						}
						sym_ep.export_symbol = if lsym.export_symbol != mem.nil_symbol_id {
							GlobalSymbolId(sym_base + u32(lsym.export_symbol))
						} else {
							nil_global_symbol_id
						}
						sym_ep.is_builtin = false
						sym_ep.decl_inline = true
						sym_ep++
					}
					continue
				}
				env.merge_worker_symbol_slow(bf, fid, sym_base, s_i, lsym, bf_decl_nodes,
					decl_base, decl_data, &decl_len, mut w_out, mut edge_cur, mut sym_ep)
				unsafe {
					sym_ep++
				}
			}
			if _unlikely_(has_merged_alias) {
				unsafe {
					needs_pass1[f_idx] |= 4
				}
			}
		}
	}
	if !isnil(decl_data) {
		env.decl_arena_mu.lock()
		if int(decl_c_idx) < env.decl_arena.chunks.len {
			env.decl_arena.chunks[decl_c_idx].len = decl_len
		}
		env.decl_arena_mu.unlock()
	}
}

@[direct_array_access]
fn (mut env ProgramEnv) merge_table_to_global(f_idx int, bf &binder.BoundFile, tbl_id binder.SymbolTableId, filter_internal bool) {
	if tbl_id == binder.nil_symbol_table_id || int(tbl_id) >= bf.symbol_tables.tables.len {
		return
	}
	tbl := unsafe { &bf.symbol_tables.tables[tbl_id] }
	if tbl.use_small {
		n := int(tbl.small_len)
		off := int(tbl.small_off)
		ak := unsafe { &mem.AtomId(bf.symbol_tables.arena_keys.data) }
		av := unsafe { &mem.SymbolId(bf.symbol_tables.arena_vals.data) }
		for i := off; i < off + n; i++ {
			k := unsafe { ak[i] }
			lsym_id := unsafe { av[i] }
			if lsym_id == mem.nil_symbol_id || k == mem.empty_atom_id {
				continue
			}
			if filter_internal && !isnil(env.atoms) {
				mut a := unsafe { env.atoms }
				bname := a.text_view(k)
				if bname == '' || bname == 'export=' || bname[0] == 0xfe {
					continue
				}
			}
			src_gid := env.get_global_by_idx(f_idx, lsym_id)
			env.merge_into_global(f_idx, lsym_id, k, src_gid)
		}
		return
	}
	if tbl.use_unmanaged_map && int(tbl.small_off) < bf.symbol_tables.overflow.len {
		ov := unsafe { &bf.symbol_tables.overflow[tbl.small_off] }
		uk := unsafe { &mem.AtomId(ov.u_keys.data) }
		uk_len := ov.u_keys.len
		has_vals := ov.u_vals.len == uk_len && uk_len > 0
		uv := if has_vals {
			unsafe { &mem.SymbolId(ov.u_vals.data) }
		} else {
			unsafe { &mem.SymbolId(nil) }
		}
		for i := 0; i < uk_len; i++ {
			k := unsafe { uk[i] }
			if k == mem.empty_atom_id {
				continue
			}
			if filter_internal && !isnil(env.atoms) {
				mut a := unsafe { env.atoms }
				bname := a.text_view(k)
				if bname == '' || bname == 'export=' || bname[0] == 0xfe {
					continue
				}
			}
			lsym_id := if has_vals {
				unsafe { uv[i] }
			} else {
				mem.SymbolId(ov.u_entries.get_or_zero(u32(k)))
			}
			if lsym_id == mem.nil_symbol_id {
				continue
			}
			src_gid := env.get_global_by_idx(f_idx, lsym_id)
			env.merge_into_global(f_idx, lsym_id, k, src_gid)
		}
		return
	}
	for k in bf.symbol_tables.keys(tbl_id) {
		if filter_internal && !isnil(env.atoms) {
			mut a := unsafe { env.atoms }
			bname := a.text_view(k)
			if bname == '' || bname == 'export=' || bname[0] == 0xfe {
				continue
			}
		}
		lsym_id := bf.symbol_tables.get(tbl_id, k)
		if lsym_id != mem.nil_symbol_id {
			src_gid := env.get_global_by_idx(f_idx, lsym_id)
			env.merge_into_global(f_idx, lsym_id, k, src_gid)
		}
	}
}

@[direct_array_access]
fn (mut env ProgramEnv) merge_table_to_global_reexports(f_idx int, bf &binder.BoundFile, tbl_id binder.SymbolTableId) {
	if tbl_id == binder.nil_symbol_table_id || int(tbl_id) >= bf.symbol_tables.tables.len {
		return
	}
	tbl := unsafe { &bf.symbol_tables.tables[tbl_id] }
	if tbl.use_small {
		n := int(tbl.small_len)
		off := int(tbl.small_off)
		ak := unsafe { &mem.AtomId(bf.symbol_tables.arena_keys.data) }
		av := unsafe { &mem.SymbolId(bf.symbol_tables.arena_vals.data) }
		for i := off; i < off + n; i++ {
			gk := unsafe { ak[i] }
			glsym := unsafe { av[i] }
			if glsym == mem.nil_symbol_id || gk == mem.empty_atom_id {
				continue
			}
			src_gid := env.get_global_by_idx(f_idx, glsym)
			if src_gid == nil_global_symbol_id {
				continue
			}
			resolved_gid := env.follow_reexport_alias(src_gid)
			if existing := env.globals[gk] {
				if existing != resolved_gid && existing != src_gid
					&& env.can_symbols_merge(resolved_gid, existing) {
					env.merge_symbol_data(resolved_gid, existing, true)
					env.globals[gk] = resolved_gid
				}
			} else {
				env.globals[gk] = resolved_gid
			}
		}
		return
	}
	for gk in bf.symbol_tables.keys(tbl_id) {
		glsym := bf.symbol_tables.get(tbl_id, gk)
		if glsym == mem.nil_symbol_id {
			continue
		}
		src_gid := env.get_global_by_idx(f_idx, glsym)
		if src_gid == nil_global_symbol_id {
			continue
		}
		resolved_gid := env.follow_reexport_alias(src_gid)
		if existing := env.globals[gk] {
			if existing != resolved_gid && existing != src_gid
				&& env.can_symbols_merge(resolved_gid, existing) {
				env.merge_symbol_data(resolved_gid, existing, true)
				env.globals[gk] = resolved_gid
			}
		} else {
			env.globals[gk] = resolved_gid
		}
	}
}

fn (mut env ProgramEnv) merge_global_augmentation_locals(f_idx int, sf &ast.SourceFileData, bf &binder.BoundFile, tbl binder.SymbolTableId) {
	if tbl == binder.nil_symbol_table_id {
		return
	}
	_ = sf
	env.merge_table_to_global(f_idx, bf, tbl, true)
}

fn (mut env ProgramEnv) merge_global_augmentation_block(f_idx int, sf &ast.SourceFileData, bf &binder.BoundFile, aug_node mem.NodeId, agid GlobalSymbolId, mut merged_global_augs mem.FlatMapU64[u8]) {
	if agid == nil_global_symbol_id {
		return
	}
	if aug_node != mem.nil_node_id {
		aug_key := (u64(u32(f_idx)) << 32) | u64(u32(aug_node))
		if merged_global_augs.contains(aug_key) {
			return
		}
		merged_global_augs.set(aug_key, 1)
	}
	mut eeid := env.symbols[agid].first_export
	for eeid != 0 {
		edge := env.child_edges.get(eeid)
		ek := edge.name_atom
		ev := edge.target
		eeid = edge.next
		if !isnil(env.atoms) {
			mut a := unsafe { env.atoms }
			ename := a.text_view(ek)
			if ename == '' || ename == 'export=' || ename[0] == 0xfe {
				continue
			}
		}
		env.merge_into_global_symbol(ek, ev, f_idx)
	}
	mut meid := env.symbols[agid].first_member
	for meid != 0 {
		edge := env.child_edges.get(meid)
		mk := edge.name_atom
		mv := edge.target
		meid = edge.next
		if !isnil(env.atoms) {
			mut a := unsafe { env.atoms }
			mname := a.text_view(mk)
			if mname == '' || mname == 'export=' || mname[0] == 0xfe {
				continue
			}
		}
		env.merge_into_global_symbol(mk, mv, f_idx)
	}
	if aug_node != mem.nil_node_id {
		env.merge_global_augmentation_locals(f_idx, sf, bf, bf.locals_of(aug_node))
		env.merge_global_augmentation_locals(f_idx, sf, bf, bf.locals_of(sf.tree.body_of(aug_node)))
	}
}

fn (mut env ProgramEnv) merge_into_global(f_idx int, local_sym mem.SymbolId, atom mem.AtomId, src_gid GlobalSymbolId) {
	if existing := env.globals[atom] {
		if existing == src_gid {
			return
		}
		if !env.can_symbols_merge(existing, src_gid) {
			env.report_merge_conflict(src_gid)
			return
		}
		env.merge_symbol_data(existing, src_gid, true)
		env.set_global_by_idx(f_idx, local_sym, existing)
	} else {
		env.globals[atom] = src_gid
	}
}

fn (mut env ProgramEnv) merge_into_global_symbol(atom mem.AtomId, src_gid GlobalSymbolId, f_idx int) {
	if src_gid == nil_global_symbol_id {
		return
	}
	if existing := env.globals[atom] {
		if existing == src_gid {
			return
		}
		if !env.can_symbols_merge(existing, src_gid) {
			env.report_merge_conflict(src_gid)
			return
		}
		env.merge_symbol_data(existing, src_gid, true)
		if d0 := env.symbol_decl_first(src_gid) {
			ls := d0.local_sym
			if ls != mem.nil_symbol_id {
				env.set_global_by_idx(f_idx, ls, existing)
			}
		}
	} else {
		env.globals[atom] = src_gid
	}
}

fn (env &ProgramEnv) can_symbols_merge(a GlobalSymbolId, b GlobalSymbolId) bool {
	fa := env.symbols[a].flags
	fb := env.symbols[b].flags
	// Value-only / Type-only in disjoint spaces always merge
	a_val := fa & binder.sym_value
	b_val := fb & binder.sym_value
	a_type := fa & binder.sym_type
	b_type := fb & binder.sym_type
	// Both define values: check value merge exclusions
	if a_val != 0 && b_val != 0 {
		if (fa & binder.sym_function_scoped_variable) != 0
			&& (fb & binder.sym_function_scoped_variable) != 0 {
			// var + var merges
		} else if (fa & binder.sym_function) != 0 && (fb & binder.sym_function) != 0 {
			// function overloads merge
		} else if (fa & binder.sym_namespace) != 0 && (fb & binder.sym_namespace) != 0 {
			// namespace + namespace / enum
		} else if ((fa & (binder.sym_function | binder.sym_class | binder.sym_regular_enum)) != 0
			&& (fb & binder.sym_value_module) != 0)
			|| ((fb & (binder.sym_function | binder.sym_class | binder.sym_regular_enum)) != 0
				&& (fa & binder.sym_value_module) != 0) {
			// function/class/enum + namespace merges
		} else if (fa & binder.sym_regular_enum) != 0 && (fb & binder.sym_regular_enum) != 0 {
			// enum + enum merges
		} else {
			return false
		}
	}
	// Both define types: check type merge exclusions
	if a_type != 0 && b_type != 0 {
		if ((fa & (binder.sym_interface | binder.sym_class)) != 0
			&& (fb & binder.sym_interface) != 0)
			|| ((fb & (binder.sym_interface | binder.sym_class)) != 0
				&& (fa & binder.sym_interface) != 0) {
			// interface + interface / interface + class merges
		} else if (fa & binder.sym_regular_enum) != 0 && (fb & binder.sym_regular_enum) != 0 {
			// enum + enum merges
		} else {
			return false
		}
	}
	return true
}

fn (mut env ProgramEnv) report_merge_conflict(src_gid GlobalSymbolId) {
	sym := env.symbols[src_gid]
	d0 := env.symbol_decl_first(src_gid) or { return }
	sf := env.source_file(d0.file_id)
	if isnil(sf) {
		return
	}
	mut err_cache := binder.ErrorTextCache{}
	r := binder.get_error_range_for_node_cached(sf, d0.node, mut err_cache)
	err_cache.free()
	env.merge_diagnostics << diag.new_diagnostic_by_code(sf.file_id, sf.file_name, r.pos,
		r.end - r.pos, 2300, env.atom_text(sym.name_atom))
}

fn (mut env ProgramEnv) merge_symbol_data(dst GlobalSymbolId, src GlobalSymbolId, is_global bool) {
	env.merge_symbol_data_ex(dst, src, is_global, false)
}

fn (mut env ProgramEnv) merge_symbol_data_ex(dst GlobalSymbolId, src GlobalSymbolId, is_global bool, prepend_aug_overloads bool) {
	if dst == src || dst == nil_global_symbol_id || src == nil_global_symbol_id {
		return
	}
	dst_flags := env.symbols[dst].flags
	src_flags := env.symbols[src].flags
	env.symbols[dst].flags |= src_flags
	if env.symbols[dst].value_decl == mem.nil_node_id && env.symbols[src].value_decl != mem.nil_node_id {
		env.symbols[dst].value_file = env.symbols[src].value_file
		env.symbols[dst].value_decl = env.symbols[src].value_decl
	}
	src_cs := env.symbols[src]
	dst_cs := env.symbols[dst]
	if src_cs.decl_len > 0 {
		mut src_buf := []SymbolDecl{cap: int(src_cs.decl_len)}
		env.symbol_decls_into(src, mut src_buf)
		mut dst_buf := []SymbolDecl{cap: int(dst_cs.decl_len)}
		env.symbol_decls_into(dst, mut dst_buf)
		if src_buf.len > 0 {
			for d in src_buf {
				f_idx := env.file_index(d.file_id)
				if d.local_sym != mem.nil_symbol_id {
					env.set_global_by_idx(f_idx, d.local_sym, dst)
				}
			}
			mut keep_n := 0
			if dst_buf.len <= 16 && src_buf.len <= 16 {
				for si in 0 .. src_buf.len {
					sd := src_buf[si]
					mut dup := false
					for di in 0 .. dst_buf.len {
						if dst_buf[di].file_id == sd.file_id && dst_buf[di].node == sd.node {
							dup = true
							break
						}
					}
					if !dup {
						for pi in 0 .. keep_n {
							if src_buf[pi].file_id == sd.file_id && src_buf[pi].node == sd.node {
								dup = true
								break
							}
						}
					}
					if !dup {
						src_buf[keep_n] = sd
						keep_n++
					}
				}
			} else {
				mut seen_decls := mem.new_flat_map_u64[u8](dst_buf.len + src_buf.len + 8)
				for dd in dst_buf {
					seen_decls.set((u64(u32(dd.file_id)) << 32) | u64(u32(dd.node)), 1)
				}
				for si in 0 .. src_buf.len {
					sd := src_buf[si]
					k := (u64(u32(sd.file_id)) << 32) | u64(u32(sd.node))
					if !seen_decls.contains(k) {
						seen_decls.set(k, 1)
						src_buf[keep_n] = sd
						keep_n++
					}
				}
				seen_decls.free()
			}
			if keep_n > 0 {
				m_start, m_len := env.decl_arena.alloc_span(dst_buf.len + keep_n)
				merged := env.decl_arena.get_span(m_start, m_len)
				prepend := prepend_aug_overloads
					&& (dst_flags & (binder.sym_function | binder.sym_method)) != 0
					&& (src_flags & (binder.sym_function | binder.sym_method)) != 0
				unsafe {
					if prepend {
						C.memcpy(merged.data, src_buf.data, uint(keep_n) * sizeof(SymbolDecl))
						if dst_buf.len > 0 {
							C.memcpy(&SymbolDecl(merged.data) + keep_n, dst_buf.data, uint(dst_buf.len) * sizeof(SymbolDecl))
						}
					} else {
						if dst_buf.len > 0 {
							C.memcpy(merged.data, dst_buf.data, uint(dst_buf.len) * sizeof(SymbolDecl))
						}
						C.memcpy(&SymbolDecl(merged.data) + dst_buf.len, src_buf.data, uint(keep_n) * sizeof(SymbolDecl))
					}
				}
				env.symbols[dst].decl_start = m_start
				env.symbols[dst].decl_len = m_len
				env.symbols[dst].decl_inline = false
			}
		}
		unsafe {
			src_buf.free()
			dst_buf.free()
		}
	}
	mut meid := env.symbols[src].first_member
	for meid != 0 {
		edge := env.child_edges.get(meid)
		mk := edge.name_atom
		mv := edge.target
		meid = edge.next
		if existing_m := env.get_member(dst, mk) {
			if existing_m != mv {
				env.merge_symbol_data_ex(existing_m, mv, is_global, prepend_aug_overloads)
			}
		} else {
			env.set_member(dst, mk, mv)
		}
	}
	mut eeid := env.symbols[src].first_export
	if eeid != 0 {
		dst_is_mod := !is_global
			&& (env.symbols[dst].flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0
			&& !isnil(env.atoms)
		exp_eq_atom := if dst_is_mod {
			env.intern_atom(binder.internal_symbol_name_export_equals)
		} else {
			mem.empty_atom_id
		}
		exp_star_atom := if dst_is_mod {
			env.intern_atom(binder.internal_symbol_name_export_star)
		} else {
			mem.empty_atom_id
		}
		for eeid != 0 {
			edge := env.child_edges.get(eeid)
			ek := edge.name_atom
			ev := edge.target
			eeid = edge.next
			if existing_e := env.get_export(dst, ek) {
				if existing_e != ev {
					// If existing export is a re-export alias (`export { a as Assertion }`), resolve to target before merging interface augmentations
					if (env.symbols[existing_e].flags & binder.sym_alias) != 0
						&& (env.symbols[ev].flags & binder.sym_alias) == 0 {
						resolved_e := env.follow_reexport_alias(existing_e)
						if resolved_e != nil_global_symbol_id && resolved_e != existing_e {
							env.merge_symbol_data_ex(resolved_e, ev, is_global,
								prepend_aug_overloads)
							continue
						}
					}
					env.merge_symbol_data_ex(existing_e, ev, is_global, prepend_aug_overloads)
				}
			} else {
				if dst_is_mod && (env.symbols[ev].flags & binder.sym_alias) == 0 {
					mut a := unsafe { env.atoms }
					ek_name := a.text_view(ek)
					if ek_name != '' && ek_name != 'export=' && ek_name[0] != 0xfe {
						re_target := env.lookup_module_export_for_merge_atom(dst, ek,
							exp_eq_atom, exp_star_atom, 0)
						if re_target != nil_global_symbol_id
							&& (env.symbols[re_target].flags & binder.sym_alias) == 0 {
							env.merge_symbol_data_ex(re_target, ev, is_global,
								prepend_aug_overloads)
							env.set_export(dst, ek, re_target)
							continue
						}
						if exp_eq := env.get_export(dst, exp_eq_atom) {
							eq_target := env.follow_reexport_alias(exp_eq)
							if eq_target != nil_global_symbol_id && eq_target != dst
								&& (env.symbols[eq_target].flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0
								&& env.get_export(eq_target, ek) == none {
								env.set_export(eq_target, ek, ev)
							}
						}
					}
				}
				env.set_export(dst, ek, ev)
			}
		}
	}
}

fn (mut env ProgramEnv) follow_reexport_alias(sym_id GlobalSymbolId) GlobalSymbolId {
	mut cur := sym_id
	for _ in 0 .. 12 {
		if cur == nil_global_symbol_id || (env.symbols[cur].flags & binder.sym_alias) == 0 {
			return cur
		}
		d := env.symbol_decl_first(cur) or { return cur }
		sf := env.source_file(d.file_id)
		if isnil(sf) {
			return cur
		}
		dk := sf.kind(d.node)
		if dk == .namespace_export_declaration {
			f_idx := env.file_index(d.file_id)
			if f_idx >= 0 && env.module_symbols[f_idx] != nil_global_symbol_id {
				mod_gid := env.module_symbols[f_idx]
				exp_eq_atom := env.intern_atom('export=')
				if exp_eq := env.get_export(mod_gid, exp_eq_atom) {
					if exp_eq != cur {
						cur = exp_eq
						continue
					}
				}
				return mod_gid
			}
			return cur
		}
		if dk == .export_assignment {
			expr := binder.skip_parentheses(sf, sf.tree.expression_of(d.node))
			if sf.kind(expr) == .identifier {
				bf := env.bound_file(d.file_id)
				if !isnil(bf) {
					nr := binder.new_name_resolver(bf, env.options, binder.nil_symbol_table_id)
					ename := sf.tree.identifier_text(expr)
					mut lsym := nr.resolve(d.node, ename, binder.sym_value | binder.sym_type | binder.sym_namespace)
					if lsym == mem.nil_symbol_id {
						lsym = nr.resolve(d.node, ename, binder.sym_alias)
					}
					if lsym != mem.nil_symbol_id {
						next := env.get_global_id(d.file_id, lsym)
						if next != nil_global_symbol_id && next != cur {
							cur = next
							continue
						}
					}
				}
			}
			return cur
		}
		if dk == .import_clause {
			imp_decl := sf.tree.parent(d.node)
			mod_spec := sf.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
			if mod_spec == mem.nil_node_id {
				return cur
			}
			spec_txt := sf.tree.literal_text(mod_spec)
			target_fid := env.resolve_import_node(d.file_id, mod_spec, spec_txt)
			mut t_mod := nil_global_symbol_id
			if target_fid != mem.nil_file_id {
				t_idx := env.file_index(target_fid)
				if t_idx >= 0 {
					t_mod = env.module_symbols[t_idx]
				}
			} else if spec_txt != '' {
				t_mod = env.lookup_ambient_module(strip_quotes(spec_txt))
			}
			if t_mod == nil_global_symbol_id {
				return cur
			}
			mut next := env.lookup_module_export_for_merge(t_mod, 'default', 0)
			if next == nil_global_symbol_id {
				next = env.lookup_module_export_for_merge(t_mod, binder.internal_symbol_name_export_equals,
					0)
			}
			if next == nil_global_symbol_id || next == cur {
				return cur
			}
			cur = next
			continue
		}
		if dk == .import_equals_declaration {
			mref := sf.tree.get_node_field_row(d.node, &ast.slot_module_reference)
			if mref == mem.nil_node_id {
				return cur
			}
			if sf.kind(mref) == .external_module_reference {
				ms := sf.tree.expression_of(mref)
				if ms != mem.nil_node_id {
					spec_txt := sf.tree.literal_text(ms)
					target_fid := env.resolve_import_node(d.file_id, ms, spec_txt)
					mut t_mod := nil_global_symbol_id
					if target_fid != mem.nil_file_id {
						t_idx := env.file_index(target_fid)
						if t_idx >= 0 {
							t_mod = env.module_symbols[t_idx]
						}
					} else if spec_txt != '' {
						t_mod = env.lookup_ambient_module(strip_quotes(spec_txt))
					}
					if t_mod != nil_global_symbol_id && t_mod != cur {
						cur = t_mod
						continue
					}
				}
			}
			return cur
		}
		if dk == .import_specifier {
			named_imps := sf.tree.parent(d.node)
			ic := sf.tree.parent(named_imps)
			imp_decl := sf.tree.parent(ic)
			mod_spec := sf.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
			if mod_spec == mem.nil_node_id {
				return cur
			}
			spec_txt := sf.tree.literal_text(mod_spec)
			target_fid := env.resolve_import_node(d.file_id, mod_spec, spec_txt)
			mut t_mod := nil_global_symbol_id
			if target_fid != mem.nil_file_id {
				t_idx := env.file_index(target_fid)
				if t_idx >= 0 {
					t_mod = env.module_symbols[t_idx]
				}
			} else if spec_txt != '' {
				t_mod = env.lookup_ambient_module(strip_quotes(spec_txt))
			}
			if t_mod == nil_global_symbol_id {
				return cur
			}
			prop_name := sf.tree.get_node_field_row(d.node, &ast.slot_property_name)
			orig_name := sf.tree.text_of(if prop_name != mem.nil_node_id {
				prop_name
			} else {
				sf.tree.name_of(d.node)
			})
			next := env.lookup_module_export_for_merge(t_mod, orig_name, 0)
			if next == nil_global_symbol_id || next == cur {
				return cur
			}
			cur = next
			continue
		}
		if dk != .export_specifier {
			return cur
		}
		named_exps := sf.tree.parent(d.node)
		exp_decl := sf.tree.parent(named_exps)
		mod_spec := sf.tree.get_node_field_row(exp_decl, &ast.slot_module_specifier)
		prop_name := sf.tree.get_node_field_row(d.node, &ast.slot_property_name)
		exp_name := sf.tree.text_of(if prop_name != mem.nil_node_id {
			prop_name
		} else {
			sf.tree.name_of(d.node)
		})
		if mod_spec == mem.nil_node_id {
			bf := env.bound_file(d.file_id)
			if isnil(bf) || exp_name == '' {
				return cur
			}
			nr := binder.new_name_resolver(bf, env.options, binder.nil_symbol_table_id)
			mut lsym := nr.resolve(d.node, exp_name, binder.sym_value | binder.sym_type | binder.sym_namespace)
			if lsym == mem.nil_symbol_id {
				lsym = nr.resolve(exp_decl, exp_name, binder.sym_alias)
			}
			mut next := if lsym != mem.nil_symbol_id {
				env.get_global_id(d.file_id, lsym)
			} else {
				nil_global_symbol_id
			}
			// If `export { X }` is inside a namespace/module block, NameResolver can match the
			// namespace's own export symbol (`next == cur`). Climb to enclosing scopes / `sf.root`.
			if next == cur || next == nil_global_symbol_id {
				mut climb := sf.tree.parent(exp_decl)
				for climb != mem.nil_node_id {
					ck := sf.kind(climb)
					if ck == .module_block || ck == .module_declaration {
						climb = sf.tree.parent(climb)
						continue
					}
					c_lsym := nr.resolve(climb, exp_name, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
					if c_lsym != mem.nil_symbol_id {
						c_next := env.get_global_id(d.file_id, c_lsym)
						if c_next != nil_global_symbol_id && c_next != cur {
							next = c_next
							break
						}
					}
					climb = sf.tree.parent(climb)
				}
			}
			if next == nil_global_symbol_id || next == cur {
				return cur
			}
			cur = next
			continue
		}
		spec_txt := sf.tree.literal_text(mod_spec)
		target_fid := env.resolve_import_node(d.file_id, mod_spec, spec_txt)
		mut t_mod := nil_global_symbol_id
		if target_fid != mem.nil_file_id {
			t_idx := env.file_index(target_fid)
			if t_idx >= 0 {
				t_mod = env.module_symbols[t_idx]
			}
		} else if spec_txt != '' {
			t_mod = env.lookup_ambient_module(strip_quotes(spec_txt))
		}
		if t_mod == nil_global_symbol_id {
			return cur
		}
		next := env.lookup_module_export_for_merge(t_mod, exp_name, 0)
		if next == nil_global_symbol_id || next == cur {
			return cur
		}
		cur = next
	}
	return cur
}

fn (mut env ProgramEnv) lookup_module_export_for_merge_atom(mod_gid GlobalSymbolId, atom mem.AtomId, exp_eq_atom mem.AtomId, exp_star_atom mem.AtomId, depth int) GlobalSymbolId {
	if mod_gid == nil_global_symbol_id || atom == mem.empty_atom_id || depth > 4 {
		return nil_global_symbol_id
	}
	if depth > 0 {
		if exp := env.get_export(mod_gid, atom) {
			return env.follow_reexport_alias(exp)
		}
	}
	if atom != exp_eq_atom {
		if exp_eq := env.get_export(mod_gid, exp_eq_atom) {
			eq_target := env.follow_reexport_alias(exp_eq)
			if eq_target != nil_global_symbol_id && eq_target != mod_gid {
				if exp := env.get_export(eq_target, atom) {
					return env.follow_reexport_alias(exp)
				}
				found_eq := env.lookup_module_export_for_merge_atom(eq_target, atom,
					exp_eq_atom, exp_star_atom, depth + 1)
				if found_eq != nil_global_symbol_id {
					return found_eq
				}
			}
		}
	}
	star_sym := env.get_export(mod_gid, exp_star_atom) or { return nil_global_symbol_id }
	mut star_decls := []SymbolDecl{cap: env.symbol_decl_count(star_sym)}
	env.symbol_decls_into(star_sym, mut star_decls)
	defer {
		unsafe {
			star_decls.free()
		}
	}
	for d in star_decls {
		sf := env.source_file(d.file_id)
		if isnil(sf) || sf.kind(d.node) != .export_declaration {
			continue
		}
		ev := sf.tree.as_export_decl(d.node)
		if ev.export_clause == mem.nil_node_id && ev.module_specifier != mem.nil_node_id {
			re_spec := strip_quotes(sf.tree.literal_text(ev.module_specifier))
			mut re_mod := nil_global_symbol_id
			p_node := sf.tree.parent(d.node)
			in_mod_decl := p_node != mem.nil_node_id && (sf.kind(p_node) == .module_declaration
				|| (sf.kind(p_node) == .module_block && sf.tree.parent(p_node) != mem.nil_node_id
					&& sf.kind(sf.tree.parent(p_node)) == .module_declaration))
			if in_mod_decl && re_spec != '' && !re_spec.starts_with('.')
				&& !re_spec.starts_with('/') {
				re_mod = env.lookup_ambient_module(re_spec)
			}
			if re_mod == nil_global_symbol_id {
				re_fid := env.resolve_import_node(d.file_id, ev.module_specifier, re_spec)
				if re_fid != mem.nil_file_id {
					t_idx := env.file_index(re_fid)
					if t_idx >= 0 {
						re_mod = env.module_symbols[t_idx]
					}
				} else if re_spec != '' {
					re_mod = env.lookup_ambient_module(re_spec)
				}
			}
			if re_mod != nil_global_symbol_id && re_mod != mod_gid {
				found := env.lookup_module_export_for_merge_atom(re_mod, atom, exp_eq_atom,
					exp_star_atom, depth + 1)
				if found != nil_global_symbol_id {
					return found
				}
			}
		}
	}
	return nil_global_symbol_id
}

fn (mut env ProgramEnv) lookup_module_export_for_merge(mod_gid GlobalSymbolId, export_name string, depth int) GlobalSymbolId {
	if mod_gid == nil_global_symbol_id || export_name == '' || depth > 4 || isnil(env.atoms) {
		return nil_global_symbol_id
	}
	atom := env.intern_atom(export_name)
	if exp := env.get_export(mod_gid, atom) {
		return env.follow_reexport_alias(exp)
	}
	exp_eq_atom := env.intern_atom(binder.internal_symbol_name_export_equals)
	exp_star_atom := env.intern_atom(binder.internal_symbol_name_export_star)
	return env.lookup_module_export_for_merge_atom(mod_gid, atom, exp_eq_atom, exp_star_atom,
		depth)
}

fn (mut env ProgramEnv) register_builtin_globals() {
	mut has_lib_files := false
	for sf in env.files {
		if sf.is_declaration_file && fs.get_base_file_name(sf.file_name).starts_with('lib.') {
			has_lib_files = true
			break
		}
	}
	if has_lib_files {
		gt_atom := env.intern_atom('globalThis')
		if gt_atom !in env.globals {
			gid := env.alloc_global_symbol(binder.sym_block_scoped_variable, gt_atom, 'globalThis')
			env.symbols[gid].is_builtin = true
			env.globals[gt_atom] = gid
		}
		return
	}
	builtins := [
		// Core value + type globals
		['Array', 'type_value'],
		['ReadonlyArray', 'type'],
		['ArrayLike', 'type'],
		['Promise', 'type_value'],
		['PromiseLike', 'type'],
		['Function', 'type_value'],
		['Object', 'type_value'],
		['String', 'type_value'],
		['Number', 'type_value'],
		['Boolean', 'type_value'],
		['Symbol', 'type_value'],
		['BigInt', 'type_value'],
		['RegExp', 'type_value'],
		['Date', 'type_value'],
		['Error', 'type_value'],
		['TypeError', 'type_value'],
		['RangeError', 'type_value'],
		['Map', 'type_value'],
		['WeakMap', 'type_value'],
		['Set', 'type_value'],
		['WeakSet', 'type_value'],
		['Iterable', 'type'],
		['Iterator', 'type'],
		['IterableIterator', 'type'],
		['AsyncIterable', 'type'],
		['AsyncIterator', 'type'],
		['AsyncIterableIterator', 'type'],
		['Generator', 'type'],
		['AsyncGenerator', 'type'],
		['PropertyKey', 'type'],
		['Partial', 'type'],
		['Required', 'type'],
		['Readonly', 'type'],
		['Record', 'type'],
		['Pick', 'type'],
		['Omit', 'type'],
		['Exclude', 'type'],
		['Extract', 'type'],
		['NonNullable', 'type'],
		['Parameters', 'type'],
		['ConstructorParameters', 'type'],
		['ReturnType', 'type'],
		['InstanceType', 'type'],
		['ThisParameterType', 'type'],
		['OmitThisParameter', 'type'],
		['ThisType', 'type'],
		['Awaited', 'type'],
		['NoInfer', 'type'],
		['Uppercase', 'type'],
		['Lowercase', 'type'],
		['Capitalize', 'type'],
		['Uncapitalize', 'type'],
		['TemplateStringsArray', 'type'],
		['IArguments', 'type'],
		['Disposable', 'type'],
		['AsyncDisposable', 'type'],
		['console', 'value'],
		['undefined', 'value'],
		['NaN', 'value'],
		['Infinity', 'value'],
		['Math', 'value'],
		['JSON', 'value'],
		['parseInt', 'value'],
		['parseFloat', 'value'],
		['isNaN', 'value'],
		['isFinite', 'value'],
		['globalThis', 'value'],
	]
	for entry in builtins {
		name := entry[0]
		kind := entry[1]
		atom := env.intern_atom(name)
		if atom in env.globals {
			continue
		}
		flags := match kind {
			'type' { binder.sym_type_alias }
			'value' { binder.sym_block_scoped_variable }
			else { binder.sym_interface | binder.sym_block_scoped_variable }
		}
		gid := env.alloc_global_symbol(flags, atom, name)
		env.symbols[gid].is_builtin = true
		env.globals[atom] = gid
	}
}

const esm_js_exts = ['.ts', '.tsx', '.d.ts', '.mts', '.d.mts', '.cts', '.d.cts']
const esm_mjs_exts = ['.mts', '.d.mts', '.ts', '.tsx', '.d.ts']
const esm_cjs_exts = ['.cts', '.d.cts', '.ts', '.tsx', '.d.ts']

@[direct_array_access; inline]
fn path_hash64(s string) u64 {
	mut h := u64(14695981039346656037)
	p := unsafe { &u8(s.str) }
	n := s.len
	for i := 0; i < n; i++ {
		h ^= u64(unsafe { p[i] })
		h *= u64(1099511628211)
	}
	return if h == 0 { u64(1) } else { h }
}

fn (mut env ProgramEnv) insert_file_path_hash(key string, f_idx int) {
	if key.len == 0 {
		return
	}
	h := path_hash64(key)
	val := u32(f_idx + 1)
	prev := env.file_by_path_hash.get_or_default(h, 0)
	if prev == 0 {
		env.file_by_path_hash.set(h, val)
	} else if prev == 0xFFFFFFFF {
		env.file_by_path[key] = env.files[f_idx].file_id
	} else if prev != val {
		psf := env.files[int(prev - 1)]
		if psf.path == key || psf.file_name == key {
			env.file_by_path_hash.set(h, val)
		} else {
			if psf.path != '' && path_hash64(psf.path) == h {
				env.file_by_path[psf.path] = psf.file_id
			}
			if psf.file_name != '' && psf.file_name != psf.path && path_hash64(psf.file_name) == h {
				env.file_by_path[psf.file_name] = psf.file_id
			}
			env.file_by_path[key] = env.files[f_idx].file_id
			env.file_by_path_hash.set(h, u32(0xFFFFFFFF))
		}
	}
}

@[direct_array_access; inline]
fn (env &ProgramEnv) lookup_file_by_path(cand string) mem.FileId {
	if cand.len == 0 {
		return mem.nil_file_id
	}
	v := env.file_by_path_hash.get_or_default(path_hash64(cand), 0)
	if v != 0 {
		if v != 0xFFFFFFFF {
			sf := env.files[int(v - 1)]
			if sf.path == cand || sf.file_name == cand {
				return sf.file_id
			}
		}
		if fid := env.file_by_path[cand] {
			return fid
		}
	} else if env.file_by_path.len > 0 {
		if fid := env.file_by_path[cand] {
			return fid
		}
	}
	return mem.nil_file_id
}

fn (env_in &ProgramEnv) ensure_file_by_path() {
	if stdatomic.load_u64(unsafe { &env_in.file_by_path_ready }) != 0 {
		return
	}
	mut env := unsafe { env_in }
	env.file_by_path_mu.@lock()
	if stdatomic.load_u64(&env.file_by_path_ready) == 0 {
		env.file_by_path_hash = mem.new_flat_map_u64[u32](env.files.len * 2 + 16)
		for f_idx, sf in env.files {
			if sf.path != '' {
				env.insert_file_path_hash(sf.path, f_idx)
			}
			if sf.file_name != '' && sf.file_name != sf.path {
				env.insert_file_path_hash(sf.file_name, f_idx)
				if sf.file_name.contains('\\') || sf.file_name.contains('/./')
					|| sf.file_name.contains('/../') || sf.file_name.contains('//') {
					norm := fs.normalize_path(sf.file_name)
					if norm != '' && norm != sf.file_name && norm != sf.path {
						env.file_by_path[norm] = sf.file_id
					}
				}
			}
		}
		stdatomic.store_u64(&env.file_by_path_ready, 1)
	}
	env.file_by_path_mu.unlock()
}

@[direct_array_access; noinline]
fn (env &ProgramEnv) resolve_rel_module_spec_fast(from_sf &ast.SourceFileData, spec string) mem.FileId {
	clean := strip_quotes(spec)
	if clean == '' || isnil(from_sf) {
		return mem.nil_file_id
	}
	if !(clean.starts_with('./') || clean.starts_with('../') || clean.starts_with('/')) {
		return mem.nil_file_id
	}
	dir := fs.get_directory_path(from_sf.file_name)
	joined := if clean.starts_with('/') {
		fs.normalize_path(clean)
	} else {
		fs.normalize_path(fs.combine_paths(dir, clean))
	}
	prefix := if clean.ends_with('.mjs') || clean.ends_with('.cjs') {
		joined[..joined.len - 4]
	} else if clean.ends_with('.js') {
		joined[..joined.len - 3]
	} else {
		joined
	}
	mut cand_idx := []int{}
	plen := prefix.len
	for f_idx in 0 .. env.files.len {
		sf := env.files[f_idx]
		if (sf.path.len >= plen && sf.path.starts_with(prefix))
			|| (sf.file_name.len >= plen && sf.file_name.starts_with(prefix)) {
			cand_idx << f_idx
		}
	}
	if cand_idx.len == 0 {
		unsafe {
			cand_idx.free()
		}
		return mem.nil_file_id
	}
	cands := [
		joined,
		'${joined}.ts',
		'${joined}.tsx',
		'${joined}.d.ts',
		'${joined}.mts',
		'${joined}.d.mts',
		'${joined}.cts',
		'${joined}.d.cts',
		'${joined}.js',
		'${joined}.jsx',
		'${joined}.json',
		fs.combine_paths(joined, 'index.ts'),
		fs.combine_paths(joined, 'index.tsx'),
		fs.combine_paths(joined, 'index.d.ts'),
		fs.combine_paths(joined, 'index.d.mts'),
		fs.combine_paths(joined, 'index.d.cts'),
		fs.combine_paths(joined, 'index.js'),
	]
	for c in cands {
		mut matched := mem.nil_file_id
		for fi in cand_idx {
			sf := env.files[fi]
			if sf.path == c || sf.file_name == c {
				matched = sf.file_id
			}
		}
		if matched != mem.nil_file_id {
			unsafe {
				cand_idx.free()
			}
			return matched
		}
	}
	if clean.ends_with('.js') {
		for ext in esm_js_exts {
			c := '${prefix}${ext}'
			mut matched := mem.nil_file_id
			for fi in cand_idx {
				sf := env.files[fi]
				if sf.path == c || sf.file_name == c {
					matched = sf.file_id
				}
			}
			if matched != mem.nil_file_id {
				unsafe {
					cand_idx.free()
				}
				return matched
			}
		}
	} else if clean.ends_with('.mjs') {
		for ext in esm_mjs_exts {
			c := '${prefix}${ext}'
			mut matched := mem.nil_file_id
			for fi in cand_idx {
				sf := env.files[fi]
				if sf.path == c || sf.file_name == c {
					matched = sf.file_id
				}
			}
			if matched != mem.nil_file_id {
				unsafe {
					cand_idx.free()
				}
				return matched
			}
		}
	} else if clean.ends_with('.cjs') {
		for ext in esm_cjs_exts {
			c := '${prefix}${ext}'
			mut matched := mem.nil_file_id
			for fi in cand_idx {
				sf := env.files[fi]
				if sf.path == c || sf.file_name == c {
					matched = sf.file_id
				}
			}
			if matched != mem.nil_file_id {
				unsafe {
					cand_idx.free()
				}
				return matched
			}
		}
	}
	unsafe {
		cand_idx.free()
	}
	return mem.nil_file_id
}

pub fn (env &ProgramEnv) resolve_module_specifier(from_file mem.FileId, spec string) mem.FileId {
	clean := strip_quotes(spec)
	if clean == '' {
		return mem.nil_file_id
	}
	is_path_spec := clean.starts_with('./') || clean.starts_with('../') || clean.starts_with('/')
	if !is_path_spec && stdatomic.load_u64(unsafe { &env.file_by_path_ready }) == 0
		&& !clean.contains('\\') && !clean.contains('/./') && !clean.contains('/../')
		&& !clean.contains('//') {
		for sf in env.files {
			if sf.path == clean || sf.file_name == clean {
				return sf.file_id
			}
		}
		return mem.nil_file_id
	}
	env.ensure_file_by_path()
	// Check explicit resolved_imports key (if keyed by import node elsewhere, caller can query resolve_import_node)
	from_sf := env.source_file(from_file)
	if !isnil(from_sf) {
		dir := fs.get_directory_path(from_sf.file_name)
		if clean.starts_with('./') || clean.starts_with('../') || clean.starts_with('/') {
			joined := if clean.starts_with('/') {
				fs.normalize_path(clean)
			} else {
				fs.normalize_path(fs.combine_paths(dir, clean))
			}
			candidates := [
				joined,
				'${joined}.ts',
				'${joined}.tsx',
				'${joined}.d.ts',
				'${joined}.mts',
				'${joined}.d.mts',
				'${joined}.cts',
				'${joined}.d.cts',
				'${joined}.js',
				'${joined}.jsx',
				'${joined}.json',
				fs.combine_paths(joined, 'index.ts'),
				fs.combine_paths(joined, 'index.tsx'),
				fs.combine_paths(joined, 'index.d.ts'),
				fs.combine_paths(joined, 'index.d.mts'),
				fs.combine_paths(joined, 'index.d.cts'),
				fs.combine_paths(joined, 'index.js'),
			]
			for cand in candidates {
				fid := env.lookup_file_by_path(cand)
				if fid != mem.nil_file_id {
					return fid
				}
			}
			// Handle .js/.mjs/.cjs -> .ts/.mts/.d.mts/.cts/.d.cts ESM specifier mapping
			if clean.ends_with('.js') {
				stem := joined[..joined.len - 3]
				for ext in esm_js_exts {
					fid := env.lookup_file_by_path('${stem}${ext}')
					if fid != mem.nil_file_id {
						return fid
					}
				}
			} else if clean.ends_with('.mjs') {
				stem := joined[..joined.len - 4]
				for ext in esm_mjs_exts {
					fid := env.lookup_file_by_path('${stem}${ext}')
					if fid != mem.nil_file_id {
						return fid
					}
				}
			} else if clean.ends_with('.cjs') {
				stem := joined[..joined.len - 4]
				for ext in esm_cjs_exts {
					fid := env.lookup_file_by_path('${stem}${ext}')
					if fid != mem.nil_file_id {
						return fid
					}
				}
			}
		}
	}
	return env.lookup_file_by_path(clean)
}

struct BareSpecMatchSlot {
mut:
	pair_idx int
	dst_fid  mem.FileId
}

@[direct_array_access; inline]
fn match_raw_bare_spec(raw string, need_ptr &string, need_cnt int, len_mask u64, has_long bool, c0_mask &u64, c1_mask &u64, out_slots &BareSpecMatchSlot, check_unmatched bool) int {
	rlen := raw.len
	if rlen == 0 {
		return -1
	}
	mut off := 0
	mut clen := rlen
	unsafe {
		b0 := raw.str[0]
		be := raw.str[rlen - 1]
		if rlen >= 2 && ((b0 == `"` && be == `"`) || (b0 == `'` && be == `'`)) {
			off = 1
			clen = rlen - 2
		}
		if clen == 0 {
			return -1
		}
		if clen < 64 {
			if ((len_mask >> u64(clen)) & 1) == 0 {
				return -1
			}
		} else if !has_long {
			return -1
		}
		c0 := raw.str[off]
		if (c0_mask[c0 >> 6] & (u64(1) << (c0 & 63))) == 0 {
			return -1
		}
		c1 := raw.str[off + clen - 1]
		if (c1_mask[c1 >> 6] & (u64(1) << (c1 & 63))) == 0 {
			return -1
		}
		p := raw.str + off
		if need_cnt == 1 {
			s0 := need_ptr[0]
			if clen == s0.len && C.memcmp(p, s0.str, uint(clen)) == 0 {
				return 0
			}
			return -1
		}
		for ni in 0 .. need_cnt {
			if check_unmatched && out_slots[ni].pair_idx >= 0 {
				continue
			}
			ns := need_ptr[ni]
			if clen == ns.len && C.memcmp(p, ns.str, uint(clen)) == 0 {
				return ni
			}
		}
	}
	return -1
}

@[direct_array_access]
fn texts_may_contain_bare_spec(texts []string, need_ptr &string, need_cnt int, len_mask u64, has_long bool, c0_mask &u64, c1_mask &u64, out_slots &BareSpecMatchSlot) bool {
	for ti := 1; ti < texts.len; ti++ {
		if match_raw_bare_spec(texts[ti], need_ptr, need_cnt, len_mask, has_long, c0_mask,
			c1_mask, out_slots, need_cnt > 1) >= 0 {
			return true
		}
	}
	return false
}

@[direct_array_access]
fn extract_import_raw_spec(sf &ast.SourceFileData, imp_node mem.NodeId) string {
	ik := sf.kind(imp_node)
	if ik == .string_literal || ik == .no_substitution_template_literal {
		return sf.tree.literal_text(imp_node)
	}
	ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
	if ms != mem.nil_node_id {
		return sf.tree.literal_text(ms)
	}
	if ik == .import_equals_declaration {
		mref := sf.tree.get_node_field_row(imp_node, &ast.slot_module_reference)
		if sf.kind(mref) == .external_module_reference {
			expr := sf.tree.expression_of(mref)
			if expr != mem.nil_node_id {
				return sf.tree.literal_text(expr)
			}
		}
	}
	return ''
}

@[direct_array_access]
fn (env &ProgramEnv) lookup_import_node_target(sf &ast.SourceFileData, imp_node mem.NodeId) mem.FileId {
	from_file := sf.file_id
	if fid := env.resolved_import_nodes.get((u64(from_file) << 32) | u64(imp_node)) {
		return fid
	}
	ik := sf.kind(imp_node)
	if ik != .string_literal {
		ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
		if ms != mem.nil_node_id {
			if fid := env.resolved_import_nodes.get((u64(from_file) << 32) | u64(ms)) {
				return fid
			}
		}
	} else {
		par := sf.tree.parent(imp_node)
		if par != mem.nil_node_id {
			if fid := env.resolved_import_nodes.get((u64(from_file) << 32) | u64(par)) {
				return fid
			}
		}
	}
	return mem.nil_file_id
}

@[direct_array_access]
fn (env &ProgramEnv) scan_bare_spec_files_range(start_fi int, end_fi int, need_ptr &string, need_cnt int, len_mask u64, has_long bool, c0_mask &u64, c1_mask &u64, out_slots &BareSpecMatchSlot) {
	if need_cnt == 0 {
		return
	}
	mut remaining := need_cnt
	for f_idx in start_fi .. end_fi {
		sf := env.files[f_idx]
		if sf.imports.len == 0 || sf.tree_freed || isnil(sf.tree.pool.words.data)
			|| sf.tree.texts.len <= 1 {
			continue
		}
		if sf.tree.texts.len <= 128 {
			if !texts_may_contain_bare_spec(sf.tree.texts, need_ptr, need_cnt, len_mask,
				has_long, c0_mask, c1_mask, out_slots) {
				continue
			}
		}
		for imp_node in sf.imports {
			raw_spec := extract_import_raw_spec(sf, imp_node)
			ni := match_raw_bare_spec(raw_spec, need_ptr, need_cnt, len_mask, has_long,
				c0_mask, c1_mask, out_slots, need_cnt > 1)
			if ni < 0 {
				continue
			}
			dst_fid := env.lookup_import_node_target(sf, imp_node)
			if dst_fid == mem.nil_file_id {
				continue
			}
			if need_cnt == 1 {
				unsafe {
					out_slots[0] = BareSpecMatchSlot{
						pair_idx: f_idx
						dst_fid:  dst_fid
					}
				}
				return
			}
			if unsafe { out_slots[ni].pair_idx } < 0 {
				unsafe {
					out_slots[ni] = BareSpecMatchSlot{
						pair_idx: f_idx
						dst_fid:  dst_fid
					}
				}
				remaining--
				if remaining == 0 {
					return
				}
			}
		}
	}
}

@[noinline]
fn (mut env ProgramEnv) precompute_bare_spec_to_fid_from_cands(cands []BareAugCandidate, max_nw int) {
	if env.bare_spec_ready {
		return
	}
	env.bare_spec_ready = true
	if env.files.len == 0 {
		return
	}
	mut need_strs := []string{}
	mut len_mask := u64(0)
	mut has_long := false
	mut c0_mask := [4]u64{}
	mut c1_mask := [4]u64{}
	for c in cands {
		if env.resolved_import_nodes.contains((u64(c.file_id) << 32) | u64(c.name_node))
			|| env.resolved_import_nodes.contains((u64(c.file_id) << 32) | u64(c.aug_node)) {
			continue
		}
		mod_name := c.mod_name
		mut seen := false
		for ns in need_strs {
			if ns == mod_name {
				seen = true
				break
			}
		}
		if !seen {
			need_strs << mod_name.clone()
			if mod_name.len < 64 {
				len_mask |= u64(1) << u64(mod_name.len)
			} else {
				has_long = true
			}
			c0 := u8(mod_name[0])
			c0_mask[c0 >> 6] |= u64(1) << (c0 & 63)
			c1 := u8(mod_name[mod_name.len - 1])
			c1_mask[c1 >> 6] |= u64(1) << (c1 & 63)
		}
	}
	if need_strs.len == 0 {
		unsafe {
			need_strs.free()
		}
		return
	}
	env.populate_bare_spec_map_from_need(mut need_strs, len_mask, has_long, &c0_mask[0],
		&c1_mask[0], max_nw)
}

@[noinline]
fn (mut env ProgramEnv) populate_bare_spec_map_from_need(mut need_strs []string, len_mask u64, has_long bool, c0p &u64, c1p &u64, max_nw int) {
	need_cnt := need_strs.len
	n := env.files.len
	if need_cnt == 0 || n == 0 {
		unsafe {
			need_strs.free()
		}
		return
	}
	mut nw := max_nw
	if nw > n {
		nw = 1
	}
	total_slots := nw * need_cnt
	slots := mem.alloc_noscan_array[BareSpecMatchSlot](total_slots)
	for si in 0 .. total_slots {
		unsafe {
			slots[si].pair_idx = -1
		}
	}
	need_ptr := unsafe { &string(need_strs.data) }
	if nw <= 1 {
		env.scan_bare_spec_files_range(0, n, need_ptr, need_cnt, len_mask, has_long,
			c0p, c1p, slots)
	} else {
		chunk := (n + nw - 1) / nw
		mut ths := []thread{cap: nw - 1}
		for wi in 0 .. nw - 1 {
			s_fi := wi * chunk
			e_fi := if s_fi + chunk > n { n } else { s_fi + chunk }
			out_ptr := unsafe { &slots[wi * need_cnt] }
			ths << spawn env.scan_bare_spec_files_range(s_fi, e_fi, need_ptr, need_cnt,
				len_mask, has_long, c0p, c1p, out_ptr)
		}
		last_s := (nw - 1) * chunk
		if last_s < n {
			last_out := unsafe { &slots[(nw - 1) * need_cnt] }
			env.scan_bare_spec_files_range(last_s, n, need_ptr, need_cnt, len_mask,
				has_long, c0p, c1p, last_out)
		}
		for th in ths {
			th.wait()
		}
		unsafe {
			ths.free()
		}
	}
	for ni in 0 .. need_cnt {
		mut best_pi := -1
		mut best_fid := mem.nil_file_id
		for wi in 0 .. nw {
			m := unsafe { slots[wi * need_cnt + ni] }
			if m.pair_idx >= 0 && (best_pi < 0 || m.pair_idx < best_pi) {
				best_pi = m.pair_idx
				best_fid = m.dst_fid
			}
		}
		if best_pi >= 0 {
			env.bare_spec_to_fid[need_strs[ni].clone()] = best_fid
		}
	}
	mem.free_noscan(slots)
	unsafe {
		need_strs.free()
	}
}

@[noinline]
fn (mut env ProgramEnv) ensure_bare_spec_to_fid_for_augs(aug_file_indices []int) {
	if env.bare_spec_ready {
		return
	}
	env.bare_spec_ready = true
	if env.files.len == 0 {
		return
	}
	mut need_strs := []string{}
	mut len_mask := u64(0)
	mut has_long := false
	mut c0_mask := [4]u64{}
	mut c1_mask := [4]u64{}
	for f_idx in aug_file_indices {
		bf := env.bound_files[f_idx]
		sf := env.files[f_idx]
		for aug_node in bf.module_augmentations {
			name_node := sf.tree.name_of(aug_node)
			if name_node == mem.nil_node_id {
				continue
			}
			mod_name := strip_quotes(sf.tree.text_of(name_node))
			if mod_name.len == 0 || mod_name[0] == `.` || mod_name[0] == `/` {
				continue
			}
			if is_global_aug_node(sf, aug_node)
				|| (sf.kind(name_node) == .identifier && sf.tree.identifier_text(name_node) == 'global') {
				continue
			}
			if env.resolved_import_nodes.contains((u64(sf.file_id) << 32) | u64(name_node))
				|| env.resolved_import_nodes.contains((u64(sf.file_id) << 32) | u64(aug_node)) {
				continue
			}
			mut seen := false
			for ns in need_strs {
				if ns == mod_name {
					seen = true
					break
				}
			}
			if !seen {
				need_strs << mod_name.clone()
				if mod_name.len < 64 {
					len_mask |= u64(1) << u64(mod_name.len)
				} else {
					has_long = true
				}
				c0 := u8(mod_name[0])
				c0_mask[c0 >> 6] |= u64(1) << (c0 & 63)
				c1 := u8(mod_name[mod_name.len - 1])
				c1_mask[c1 >> 6] |= u64(1) << (c1 & 63)
			}
		}
	}
	if need_strs.len == 0 {
		unsafe {
			need_strs.free()
		}
		return
	}
	n := env.files.len
	cpus := effective_fast_cpus()
	nw := if n >= 2048 && cpus > 1 {
		if cpus > 6 { 6 } else { cpus }
	} else if n >= 512 && cpus > 1 {
		if cpus > 4 { 4 } else { cpus }
	} else {
		1
	}
	env.populate_bare_spec_map_from_need(mut need_strs, len_mask, has_long, &c0_mask[0],
		&c1_mask[0], nw)
}

fn (env &ProgramEnv) ensure_resolved_import_specs() {
	if stdatomic.load_u64(&env.resolved_import_specs_ready) != 0 {
		return
	}
	mut mut_env := unsafe { env }
	mut_env.resolved_import_specs_mu.lock()
	if stdatomic.load_u64(&mut_env.resolved_import_specs_ready) == 0 {
		n := mut_env.resolved_import_pairs_len
		if n > 0 && !isnil(mut_env.resolved_import_pairs) {
			mut_env.resolved_import_specs = mem.new_flat_map_u64[mem.FileId](if n < 16 {
				16
			} else {
				(n * 2) / 3 + 16
			})
			mut last_src_fid := mem.nil_file_id
			mut last_src_sf := unsafe { &ast.SourceFileData(nil) }
			mut spec_cache_h := [64]u64{}
			mut spec_cache_str := [64]string{}
			mut spec_cache_atom := [64]mem.AtomId{}
			for pi in 0 .. n {
				pair := unsafe { mut_env.resolved_import_pairs[pi] }
				k := pair.key
				dst_fid := pair.dst
				src_fid := mem.FileId(k >> 32)
				nid := mem.NodeId(u32(k))
				sf := if src_fid == last_src_fid {
					last_src_sf
				} else {
					last_src_fid = src_fid
					last_src_sf = mut_env.source_file(src_fid)
					last_src_sf
				}
				if !isnil(sf) && !sf.tree_freed && !isnil(sf.tree.pool.words.data)
					&& nid != mem.nil_node_id && int(nid) < sf.tree.pool.words.len {
					raw_spec := if sf.kind(nid) == .string_literal {
						sf.tree.literal_text(nid)
					} else {
						ms := sf.tree.get_node_field_row(nid, &ast.slot_module_specifier)
						if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
					}
					clean := strip_quotes(raw_spec)
					if clean != '' {
						mut h := u64(14695981039346656037)
						for ci in 0 .. clean.len {
							h ^= u64(unsafe { clean.str[ci] })
							h *= u64(1099511628211)
						}
						slot := int(h & 63)
						mut satom := mem.empty_atom_id
						if spec_cache_atom[slot] != mem.empty_atom_id && spec_cache_h[slot] == h
							&& spec_cache_str[slot] == clean {
							satom = spec_cache_atom[slot]
						} else {
							satom = mut_env.intern_atom(clean)
							spec_cache_h[slot] = h
							spec_cache_str[slot] = clean
							spec_cache_atom[slot] = satom
						}
						mut_env.resolved_import_specs.set((u64(src_fid) << 32) | u64(satom),
							dst_fid)
					}
				}
			}
			mem.free_noscan(mut_env.resolved_import_pairs)
			mut_env.resolved_import_pairs = unsafe { nil }
			mut_env.resolved_import_pairs_len = 0
		}
		stdatomic.store_u64(&mut_env.resolved_import_specs_ready, 1)
	}
	mut_env.resolved_import_specs_mu.unlock()
}

pub fn (env &ProgramEnv) resolve_import_node(from_file mem.FileId, node mem.NodeId, spec string) mem.FileId {
	if node != mem.nil_node_id {
		key := (u64(from_file) << 32) | u64(node)
		if fid := env.resolved_import_nodes.get(key) {
			return fid
		}
		sf := env.source_file(from_file)
		if !isnil(sf) && !sf.tree_freed && !isnil(sf.tree.pool.words.data) {
			if sf.kind(node) != .string_literal {
				mut ms := sf.tree.get_node_field_row(node, &ast.slot_module_specifier)
				if ms == mem.nil_node_id {
					ms = sf.tree.name_of(node)
				}
				if ms != mem.nil_node_id {
					ms_key := (u64(from_file) << 32) | u64(ms)
					if fid := env.resolved_import_nodes.get(ms_key) {
						return fid
					}
				}
			} else {
				par := sf.tree.parent(node)
				if par != mem.nil_node_id {
					par_key := (u64(from_file) << 32) | u64(par)
					if fid := env.resolved_import_nodes.get(par_key) {
						return fid
					}
				}
			}
		}
	}
	clean := strip_quotes(spec)
	if clean != '' && !isnil(env.atoms) {
		sf := env.source_file(from_file)
		specs_ready := stdatomic.load_u64(&env.resolved_import_specs_ready) != 0
		if !specs_ready && !isnil(sf) && !sf.tree_freed && !isnil(sf.tree.pool.words.data)
			&& sf.imports.len <= 128 {
			for imp_node in sf.imports {
				ik := sf.kind(imp_node)
				raw_spec := if ik == .string_literal || ik == .no_substitution_template_literal {
					sf.tree.literal_text(imp_node)
				} else {
					ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
					if ms != mem.nil_node_id {
						sf.tree.literal_text(ms)
					} else if ik == .import_equals_declaration {
						mref := sf.tree.get_node_field_row(imp_node, &ast.slot_module_reference)
						if sf.kind(mref) == .external_module_reference {
							expr := sf.tree.expression_of(mref)
							if expr != mem.nil_node_id {
								sf.tree.literal_text(expr)
							} else {
								''
							}
						} else {
							''
						}
					} else {
						''
					}
				}
				if strip_quotes(raw_spec) != clean {
					continue
				}
				if fid := env.resolved_import_nodes.get((u64(from_file) << 32) | u64(imp_node)) {
					return fid
				}
				if ik != .string_literal {
					ms := sf.tree.get_node_field_row(imp_node, &ast.slot_module_specifier)
					if ms != mem.nil_node_id {
						if fid := env.resolved_import_nodes.get((u64(from_file) << 32) | u64(ms)) {
							return fid
						}
					}
				} else {
					par := sf.tree.parent(imp_node)
					if par != mem.nil_node_id {
						if fid := env.resolved_import_nodes.get((u64(from_file) << 32) | u64(par)) {
							return fid
						}
					}
				}
			}
			// Every resolved import entry for a live file originates from sf.imports;
			// avoid materializing the full-program resolved_import_specs map (~24ms on vscode).
			return env.resolve_module_specifier(from_file, spec)
		}
		env.ensure_resolved_import_specs()
		mut a := unsafe { env.atoms }
		if atom := a.get(clean) {
			if fid := env.resolved_import_specs.get((u64(from_file) << 32) | u64(atom)) {
				return fid
			}
		}
	}
	return env.resolve_module_specifier(from_file, spec)
}

pub fn (mut env ProgramEnv) free() {
	env.file_idx_by_id.free()
	env.file_by_path_hash.free()
	env.globals_fast.free()
	env.member_map.free()
	env.export_map.free()
	env.resolved_import_nodes.free()
	if !isnil(env.resolved_import_pairs) {
		mem.free_noscan(env.resolved_import_pairs)
		env.resolved_import_pairs = unsafe { nil }
	}
	env.resolved_import_pairs_len = 0
	env.resolved_import_specs.free()
	env.last_edge_map.free()
	env.global_overrides.free()
	env.child_edges.free()
	env.decl_arena.free()
	if !isnil(env.local_to_global_flat) {
		mem.free_noscan(env.local_to_global_flat)
		env.local_to_global_flat = unsafe { nil }
	}
	env.local_to_global_cap = 0
	unsafe {
		env.file_by_path.free()
		env.globals.free()
		env.ambient_modules.free()
		env.pattern_ambient_modules.free()
		env.resolved_imports.free()
		env.bare_spec_to_fid.free()
		env.file_sym_base.free()
		env.file_sym_len.free()
		env.module_symbols.free()
		if env.unmanaged_symbols {
			if !isnil(env.symbols.data) {
				mem.free_noscan(env.symbols.data)
			}
			env.symbols = []CompactGlobalSymbol{}
		} else {
			env.symbols.free()
		}
		env.merge_diagnostics.free()
	}
	if !isnil(env.owned_atoms) {
		mut a := unsafe { env.owned_atoms }
		if voidptr(env.atoms) == voidptr(a) {
			env.atoms = unsafe { nil }
		}
		a.free()
		$if !gcboehm ? {
			unsafe { free(a) }
		}
		env.owned_atoms = unsafe { nil }
	}
}
