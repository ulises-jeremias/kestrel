module program

import ast
import binder
import diag
import emit
import mem
import module as tsmod
import os
import sync

$if linux && !freestanding && !syscalls {
	#include <sys/mman.h>

	fn C.mmap(addr voidptr, len uint, prot int, flags int, fd int, offset i64) voidptr
	fn C.munmap(addr voidptr, len uint) int
}

const klib_magic = 'KLIB'
const klib_version = u32(7)

fn C.pread(fd int, buf voidptr, count u64, offset i64) i64

fn write_all_fd(fd int, ptr &u8, total int) bool {
	mut off := 0
	for off < total {
		nw := unsafe { C.write(fd, voidptr(ptr + off), total - off) }
		if nw <= 0 {
			if nw < 0 && C.errno == C.EINTR {
				continue
			}
			return false
		}
		off += int(nw)
	}
	return true
}

fn write_file_posix(path string, ptr &u8, total int) bool {
	$if linux && !freestanding && !syscalls {
		fd := unsafe { C.open(&char(path.str), C.O_WRONLY | C.O_CREAT | C.O_TRUNC | C.O_CLOEXEC, 0o644) }
		if fd < 0 {
			return false
		}
		ok := write_all_fd(fd, ptr, total)
		unsafe {
			C.close(fd)
		}
		return ok
	}
	return false
}

const klib_endian_tag = u32(0x12345678)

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
	lib_name               string
	target                 int
	src_size               u64
	src_mtime_sec          i64
	src_mtime_ns           i64
	text_len               u64
	hash0                  u64
	hash1                  u64
	preseeded_count        u32
	content_hash           string
	str_count              u32
	str_offs               []u32
	str_hashes             []u32
	str_blob               []u8
	ident_word_offsets     []u32
	pre_ident_word_offsets []u32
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
	symbols                 []SnapSymbolData // name_atom holds snapshot-local atom ID
	flat_decls              []mem.NodeId
	tbl_lens                []u32
	tbl_keys                []u32
	tbl_vals                []u32
	pair_counts             [11]u32
	pairs_flat              []SnapshotPair
	flows                   []SnapFlowNode
	flat_antecedents        []mem.FlowId
	flat_reduce_antecedents []mem.FlowId
	bind_diagnostics        []diag.Diagnostic
	bf_symbol               mem.SymbolId
	bf_locals               binder.SymbolTableId
	bf_global_exports       binder.SymbolTableId
	ambient_modules         []binder.AmbientModuleInfo
	pattern_ambient_modules []binder.PatternAmbientModule
	bf_module_augmentations []mem.NodeId
	module_export_symbols   []mem.SymbolId
	js_doc_throws           []binder.JSDocThrowsInfo
	bf_ext_mod_indicator    mem.NodeId
	bf_cjs_mod_indicator    mem.NodeId
	has_expando_assignments bool
	assignments             []binder.AssignmentInfo
	private_name_classes    []mem.NodeId
	symbol_count            u32
	flow_count              u32
	unreachable_flow        mem.FlowId
}

pub struct LibSnapshotStore {
pub:
	cache_dir string
	enabled   bool = true
pub mut:
	keep_in_memory bool = true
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

fn snapshot_mem_key(lib_name string, target int) string {
	return '${lib_name}:${target}'
}

fn format_klib_disk_path_buf(cache_dir string, lib_name string, target int, buf &u8, buf_cap int) bool {
	if cache_dir == '' || lib_name == '' || lib_name.contains('/') || lib_name.contains('\\') {
		return false
	}
	need_slash := if cache_dir[cache_dir.len - 1] == `/` { 0 } else { 1 }
	// reserve up to 32 bytes for ".<target>.v<ver>.klib\0"
	if cache_dir.len + need_slash + lib_name.len + 32 > buf_cap {
		return false
	}
	unsafe {
		mut pos := 0
		C.memcpy(buf, cache_dir.str, cache_dir.len)
		pos += cache_dir.len
		if need_slash != 0 {
			buf[pos] = `/`
			pos++
		}
		C.memcpy(buf + pos, lib_name.str, lib_name.len)
		pos += lib_name.len
		buf[pos] = `.`
		pos++
		mut t := target
		if t < 0 {
			buf[pos] = `-`
			pos++
			t = -t
		}
		mut tmp := [16]u8{}
		mut tl := 0
		if t == 0 {
			tmp[0] = `0`
			tl = 1
		} else {
			for t > 0 {
				tmp[tl] = u8(`0` + (t % 10))
				tl++
				t /= 10
			}
		}
		for i := tl - 1; i >= 0; i-- {
			buf[pos] = tmp[i]
			pos++
		}
		buf[pos] = `.`
		buf[pos + 1] = `v`
		pos += 2
		mut v := int(klib_version)
		mut vl := 0
		if v == 0 {
			tmp[0] = `0`
			vl = 1
		} else {
			for v > 0 {
				tmp[vl] = u8(`0` + (v % 10))
				vl++
				v /= 10
			}
		}
		for i := vl - 1; i >= 0; i-- {
			buf[pos] = tmp[i]
			pos++
		}
		C.memcpy(buf + pos, c'.klib', 6) // includes NUL
	}
	return true
}

fn snapshot_disk_path_v6(cache_dir string, lib_name string, target int) string {
	safe_name := if lib_name.contains('/') || lib_name.contains('\\') {
		lib_name.replace('/', '_').replace('\\', '_')
	} else {
		lib_name
	}
	if cache_dir != '' && cache_dir[cache_dir.len - 1] == `/` {
		return '${cache_dir}${safe_name}.${target}.v${klib_version}.klib'
	}
	return '${cache_dir}/${safe_name}.${target}.v${klib_version}.klib'
}

fn stat_os_lib_file(path string) (bool, u64, i64, i64) {
	if path == '' {
		return false, 0, 0, 0
	}
	$if linux && !freestanding && !syscalls {
		mut st := C.stat{}
		unsafe {
			if int(C.syscall(C.SYS_newfstatat, voidptr(i64(-100)), voidptr(path.str),
				voidptr(&st), voidptr(i64(0)))) != 0 {
				return false, 0, 0, 0
			}
			if (st.st_mode & os.s_ifmt) != os.s_ifreg {
				return false, 0, 0, 0
			}
			return true, u64(st.st_size), i64(st.st_mtime), i64(st.st_ino)
		}
	}
	st := os.stat(path) or { return false, 0, 0, 0 }
	if st.get_filetype() != .regular {
		return false, 0, 0, 0
	}
	return true, st.size, i64(st.mtime), 0
}

fn decode_utf16_bytes(raw &u8, n int) string {
	is_le := unsafe { raw[0] == 0xFF }
	mut out := []u8{cap: n}
	mut i := 2
	for i + 1 < n {
		code := if is_le {
			unsafe { u32(raw[i]) | (u32(raw[i + 1]) << 8) }
		} else {
			unsafe { (u32(raw[i]) << 8) | u32(raw[i + 1]) }
		}
		i += 2
		mut cp := code
		if code >= 0xD800 && code <= 0xDBFF && i + 1 < n {
			low := if is_le {
				unsafe { u32(raw[i]) | (u32(raw[i + 1]) << 8) }
			} else {
				unsafe { (u32(raw[i]) << 8) | u32(raw[i + 1]) }
			}
			if low >= 0xDC00 && low <= 0xDFFF {
				cp = 0x10000 + (((code - 0xD800) << 10) | (low - 0xDC00))
				i += 2
			} else {
				cp = 0xFFFD
			}
		} else if code >= 0xDC00 && code <= 0xDFFF {
			cp = 0xFFFD
		}
		if cp < 0x80 {
			out << u8(cp)
		} else if cp < 0x800 {
			out << u8(0xC0 | (cp >> 6))
			out << u8(0x80 | (cp & 0x3F))
		} else if cp < 0x10000 {
			out << u8(0xE0 | (cp >> 12))
			out << u8(0x80 | ((cp >> 6) & 0x3F))
			out << u8(0x80 | (cp & 0x3F))
		} else {
			out << u8(0xF0 | (cp >> 18))
			out << u8(0x80 | ((cp >> 12) & 0x3F))
			out << u8(0x80 | ((cp >> 6) & 0x3F))
			out << u8(0x80 | (cp & 0x3F))
		}
	}
	return out.bytestr()
}

fn read_file_exact_fast(path string, expected_size u64) ?string {
	$if linux && !freestanding && !syscalls {
		fd := int(unsafe { C.syscall(C.SYS_openat, voidptr(i64(-100)), voidptr(path.str), voidptr(i64(C.O_RDONLY | C.O_CLOEXEC)), voidptr(i64(0))) })
		if fd < 0 {
			return none
		}
		sz := int(expected_size)
		if sz <= 0 {
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			return ''
		}
		mut buf := unsafe { malloc_noscan(sz + 1) }
		if isnil(buf) {
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			return none
		}
		mut total := 0
		for total < sz {
			n := int(unsafe { C.syscall(C.SYS_read, voidptr(i64(fd)), voidptr(&u8(buf) + total), voidptr(i64(sz - total))) })
			if n < 0 {
				if C.errno == C.EINTR {
					continue
				}
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
					free(buf)
				}
				return none
			}
			if n == 0 {
				break
			}
			total += n
		}
		unsafe {
			C.syscall(C.SYS_close, voidptr(i64(fd)))
		}
		if total >= 3 && unsafe { buf[0] == 0xEF && buf[1] == 0xBB && buf[2] == 0xBF } {
			unsafe {
				vmemmove(buf, buf + 3, total - 3)
				buf[total - 3] = 0
				return tos(buf, total - 3)
			}
		}
		if total >= 2 && unsafe {
			(buf[0] == 0xFF && buf[1] == 0xFE) || (buf[0] == 0xFE && buf[1] == 0xFF)
		} {
			out := decode_utf16_bytes(unsafe { &u8(buf) }, total)
			unsafe {
				free(buf)
			}
			return out
		}
		unsafe {
			buf[total] = 0
			return tos(buf, total)
		}
	}
	return os.read_file(path) or { return none }
}

// clear_memory drops in-memory decoded snapshots while retaining the on-disk `.klib` cache.
pub fn (mut s LibSnapshotStore) clear_memory() {
	s.mu.lock()
	s.cache.clear()
	s.mu.unlock()
}

@[inline]
fn write_u64_le_at(mut data []u8, off int, v u64) {
	unsafe {
		mut p := &u8(data.data) + off
		p[0] = u8(v)
		p[1] = u8(v >> 8)
		p[2] = u8(v >> 16)
		p[3] = u8(v >> 24)
		p[4] = u8(v >> 32)
		p[5] = u8(v >> 40)
		p[6] = u8(v >> 48)
		p[7] = u8(v >> 56)
	}
}

fn check_klib_v6_stat(data []u8, target int, size u64, mtime_sec i64, mtime_ns i64) bool {
	if data.len < 40 {
		return false
	}
	if data[0] != klib_magic[0] || data[1] != klib_magic[1] || data[2] != klib_magic[2]
		|| data[3] != klib_magic[3] {
		return false
	}
	ver := u32(data[4]) | (u32(data[5]) << 8) | (u32(data[6]) << 16) | (u32(data[7]) << 24)
	if ver != klib_version {
		return false
	}
	tag := u32(data[8]) | (u32(data[9]) << 8) | (u32(data[10]) << 16) | (u32(data[11]) << 24)
	if tag != klib_endian_tag {
		return false
	}
	mut r := BinReader{
		data: data
		pos:  12
	}
	htarget := r.i32() or { return false }
	hsize := r.u64() or { return false }
	hmsec := i64(r.u64() or { return false })
	hmnsec := i64(r.u64() or { return false })
	return htarget == target && hsize != 0 && hsize == size && hmsec == mtime_sec
		&& hmnsec == mtime_ns
}

// try_instantiate_fast checks `(file_size, mtime_sec, mtime_ns)` on disk against `.klib` v6
// BEFORE reading or hashing the `lib.*.d.ts` source text; when `skip_text` is true it avoids
// reading the disk `.d.ts` text altogether and keeps `line_starts` intact from the snapshot.
pub fn (mut s LibSnapshotStore) try_instantiate_fast(lib_name string, file_name string, path string, target int, atoms &mem.AtomTable, file_id mem.FileId, want_hash bool, skip_text bool) ?(&ast.SourceFileData, &binder.BoundFile, string, string) {
	return s.try_instantiate_fast_ex(lib_name, file_name, path, target, atoms, file_id,
		want_hash, skip_text, false)
}

// try_instantiate_fast_ex extends `try_instantiate_fast` with `skip_flows` to omit building
// control-flow slabs/maps on `.d.ts` lib files when type checking skips them.
pub fn (mut s LibSnapshotStore) try_instantiate_fast_ex(lib_name string, file_name string, path string, target int, atoms &mem.AtomTable, file_id mem.FileId, want_hash bool, skip_text bool, skip_flows bool) ?(&ast.SourceFileData, &binder.BoundFile, string, string) {
	mut scratch := []u8{}
	mut dyn_remap_buf := []mem.AtomId{}
	defer {
		if dyn_remap_buf.cap > 0 {
			mem.free_unmanaged_array(mut dyn_remap_buf)
		}
	}
	return s.try_instantiate_fast_ex_buf(lib_name, file_name, path, target, atoms, file_id,
		want_hash, skip_text, skip_flows, false, mut scratch, mut dyn_remap_buf)
}

fn (mut s LibSnapshotStore) try_instantiate_fast_ex_buf(lib_name string, file_name string, path string, target int, atoms &mem.AtomTable, file_id mem.FileId, want_hash bool, skip_text bool, skip_flows bool, list_only bool, mut scratch []u8, mut dyn_remap_buf []mem.AtomId) ?(&ast.SourceFileData, &binder.BoundFile, string, string) {
	sf, bf, txt, chash, _ := s.try_instantiate_fast_ex_buf_with_lines(lib_name, file_name,
		path, target, atoms, file_id, want_hash, skip_text, skip_flows, list_only,
		mut scratch, mut dyn_remap_buf) or { return none }
	return sf, bf, txt, chash
}

@[inline]
fn ensure_klib_scratch(mut scratch []u8, need_cap int, need_len int) {
	if scratch.cap < need_cap {
		$if !gcboehm ? {
			if scratch.cap > 0 && !scratch.flags.has(.nofree) {
				unsafe {
					scratch.free()
				}
			}
			scratch = make_unmanaged_array_raw[u8](need_cap, need_len)
		} $else {
			scratch = []u8{len: need_len, cap: need_cap}
		}
	} else {
		unsafe {
			scratch.len = need_len
		}
	}
}

fn (mut s LibSnapshotStore) try_instantiate_fast_ex_buf_with_lines(lib_name string, file_name string, path string, target int, atoms &mem.AtomTable, file_id mem.FileId, want_hash bool, skip_text bool, skip_flows bool, list_only bool, mut scratch []u8, mut dyn_remap_buf []mem.AtomId) ?(&ast.SourceFileData, &binder.BoundFile, string, string, u32) {
	if !s.enabled {
		return none
	}
	stat_ok, st_size, st_msec, st_mnsec := stat_os_lib_file(file_name)
	if !stat_ok || st_size == 0 {
		return none
	}
	if s.keep_in_memory {
		key := snapshot_mem_key(lib_name, target)
		s.mu.rlock()
		snap := s.cache[key] or { unsafe { nil } }
		s.mu.runlock()
		if !isnil(snap) && snap.src_size == st_size && snap.src_mtime_sec == st_msec
			&& snap.src_mtime_ns == st_mnsec {
			text := if skip_text && !want_hash {
				''
			} else {
				read_file_exact_fast(file_name, st_size) or { return none }
			}
			sf, bf := instantiate_snapshot_ex(snap, file_name, path, text, atoms, file_id,
				skip_flows)
			chash := if want_hash {
				if snap.content_hash != '' {
					snap.content_hash
				} else {
					emit.compute_content_hash(text)
				}
			} else {
				''
			}
			return sf, bf, text, chash, u32(snap.line_starts.len)
		}
	}

	if s.cache_dir == '' {
		return none
	}
	$if linux && !freestanding && !syscalls {
		if !s.keep_in_memory {
			mut fd := -1
			ensure_klib_scratch(mut scratch, 4096, 4096)
			if format_klib_disk_path_buf(s.cache_dir, lib_name, target, unsafe { &u8(scratch.data) },
				scratch.cap) {
				fd = int(unsafe { C.syscall(C.SYS_openat, voidptr(i64(-100)), scratch.data, voidptr(i64(C.O_RDONLY | C.O_CLOEXEC)), voidptr(i64(0))) })
			} else {
				disk_path := snapshot_disk_path_v6(s.cache_dir, lib_name, target)
				fd = int(unsafe { C.syscall(C.SYS_openat, voidptr(i64(-100)), voidptr(disk_path.str), voidptr(i64(C.O_RDONLY | C.O_CLOEXEC)), voidptr(i64(0))) })
			}
			if fd < 0 {
				return none
			}
			if list_only && !want_hash {
				mut got0 := 0
				for got0 < 4096 {
					nr := int(unsafe { C.syscall(C.SYS_read, voidptr(i64(fd)), voidptr(&u8(scratch.data) + got0), voidptr(i64(4096 - got0))) })
					if nr < 0 {
						if C.errno == C.EINTR {
							continue
						}
						break
					}
					if nr == 0 {
						break
					}
					got0 += nr
				}
				if got0 > 40 {
					unsafe {
						scratch.len = got0
					}
					if !check_klib_v6_stat(scratch, target, st_size, st_msec, st_mnsec) {
						unsafe {
							C.syscall(C.SYS_close, voidptr(i64(fd)))
						}
						return none
					}
					if sf0, bf0, _, lcnt0 := instantiate_klib_v6_direct_ex_buf(scratch,
						file_name, path, '', atoms, file_id, false, skip_flows, true,
						mut dyn_remap_buf) {
						unsafe {
							C.syscall(C.SYS_close, voidptr(i64(fd)))
						}
						return sf0, bf0, '', '', lcnt0
					}
					if got0 < 4096 {
						unsafe {
							C.syscall(C.SYS_close, voidptr(i64(fd)))
						}
						if sf1, bf1, _, lcnt1 := instantiate_klib_v6_direct_ex_buf(scratch,
							file_name, path, '', atoms, file_id, false, skip_flows, false,
							mut dyn_remap_buf) {
							return sf1, bf1, '', '', lcnt1
						}
						return none
					}
				}
			}
			if !list_only && (lib_name.starts_with('lib.dom') || lib_name.starts_with('lib.webworker')
				|| lib_name.starts_with('lib.es5')) {
				mut kst := C.stat{}
				if unsafe { C.fstat(fd, &kst) } == 0 && (kst.st_mode & os.s_ifmt) == os.s_ifreg
					&& kst.st_size > 256 * 1024 {
					ksz := int(kst.st_size)
					mptr := unsafe { C.mmap(nil, uint(ksz), C.PROT_READ, C.MAP_PRIVATE, fd, 0) }
					unsafe {
						C.syscall(C.SYS_close, voidptr(i64(fd)))
					}
					if mptr == unsafe { voidptr(-1) } || isnil(mptr) {
						return none
					}
					view := unsafe {
						array{
							data:         mptr
							len:          ksz
							cap:          ksz
							element_size: 1
							flags:        .nofree
						}
					}
					view_bytes := *unsafe { &[]u8(&view) }
					if !check_klib_v6_stat(view_bytes, target, st_size, st_msec, st_mnsec) {
						unsafe {
							C.munmap(mptr, uint(ksz))
						}
						return none
					}
					text := if skip_text && !want_hash {
						''
					} else {
						read_file_exact_fast(file_name, st_size) or {
							unsafe {
								C.munmap(mptr, uint(ksz))
							}
							return none
						}
					}
					sf, bf, chash_hdr, lcnt := instantiate_klib_v6_direct_ex_buf(view_bytes,
						file_name, path, text, atoms, file_id, want_hash, skip_flows,
						list_only, mut dyn_remap_buf) or {
						unsafe {
							C.munmap(mptr, uint(ksz))
						}
						return none
					}
					unsafe {
						C.munmap(mptr, uint(ksz))
					}
					chash := if want_hash {
						if chash_hdr != '' { chash_hdr } else { emit.compute_content_hash(text) }
					} else {
						''
					}
					return sf, bf, text, chash, lcnt
				}
			}
			read_cap := 262144
			ensure_klib_scratch(mut scratch, read_cap, read_cap)
			mut got := 0
			for got < read_cap {
				nr := int(unsafe { C.syscall(C.SYS_read, voidptr(i64(fd)), voidptr(&u8(scratch.data) + got), voidptr(i64(read_cap - got))) })
				if nr < 0 {
					if C.errno == C.EINTR {
						continue
					}
					got = -1
					break
				}
				if nr == 0 {
					break
				}
				got += nr
				// Regular local .klib cache files < read_cap complete in one read
				if got < read_cap {
					break
				}
			}
			if got < 0 {
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				return none
			}
			if got < read_cap {
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				if got <= 40 {
					return none
				}
				unsafe {
					scratch.len = got
				}
				if !check_klib_v6_stat(scratch, target, st_size, st_msec, st_mnsec) {
					return none
				}
				text := if skip_text && !want_hash {
					''
				} else {
					read_file_exact_fast(file_name, st_size) or { return none }
				}
				sf, bf, chash_hdr, lcnt := instantiate_klib_v6_direct_ex_buf(scratch,
					file_name, path, text, atoms, file_id, want_hash, skip_flows, list_only,
					mut dyn_remap_buf) or { return none }
				chash := if want_hash {
					if chash_hdr != '' { chash_hdr } else { emit.compute_content_hash(text) }
				} else {
					''
				}
				return sf, bf, text, chash, lcnt
			}
			mut kst := C.stat{}
			if unsafe { C.fstat(fd, &kst) } != 0 || (kst.st_mode & os.s_ifmt) != os.s_ifreg {
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				return none
			}
			ksz := int(kst.st_size)
			if ksz <= 1048576 {
				if ksz > got {
					ensure_klib_scratch(mut scratch, ksz, ksz)
					mut cur_got := got
					for cur_got < ksz {
						nr2 := int(unsafe { C.syscall(C.SYS_read, voidptr(i64(fd)), voidptr(&u8(scratch.data) + cur_got), voidptr(i64(ksz - cur_got))) })
						if nr2 < 0 {
							if C.errno == C.EINTR {
								continue
							}
							cur_got = -1
							break
						}
						if nr2 == 0 {
							break
						}
						cur_got += nr2
					}
					unsafe {
						C.syscall(C.SYS_close, voidptr(i64(fd)))
					}
					if cur_got <= 40 {
						return none
					}
					unsafe {
						scratch.len = cur_got
					}
				} else {
					unsafe {
						C.syscall(C.SYS_close, voidptr(i64(fd)))
						scratch.len = ksz
					}
				}
				if !check_klib_v6_stat(scratch, target, st_size, st_msec, st_mnsec) {
					return none
				}
				text := if skip_text && !want_hash {
					''
				} else {
					read_file_exact_fast(file_name, st_size) or { return none }
				}
				sf, bf, chash_hdr, lcnt := instantiate_klib_v6_direct_ex_buf(scratch,
					file_name, path, text, atoms, file_id, want_hash, skip_flows, list_only,
					mut dyn_remap_buf) or { return none }
				chash := if want_hash {
					if chash_hdr != '' { chash_hdr } else { emit.compute_content_hash(text) }
				} else {
					''
				}
				return sf, bf, text, chash, lcnt
			}
			if ksz > 40 && kst.st_size > 256 * 1024 {
				mptr := unsafe { C.mmap(nil, uint(ksz), C.PROT_READ, C.MAP_PRIVATE, fd, 0) }
				unsafe {
					C.syscall(C.SYS_close, voidptr(i64(fd)))
				}
				if mptr == unsafe { voidptr(-1) } || isnil(mptr) {
					return none
				}
				view := unsafe {
					array{
						data:         mptr
						len:          ksz
						cap:          ksz
						element_size: 1
						flags:        .nofree
					}
				}
				view_bytes := *unsafe { &[]u8(&view) }
				if !check_klib_v6_stat(view_bytes, target, st_size, st_msec, st_mnsec) {
					unsafe {
						C.munmap(mptr, uint(ksz))
					}
					return none
				}
				text := if skip_text && !want_hash {
					''
				} else {
					read_file_exact_fast(file_name, st_size) or {
						unsafe {
							C.munmap(mptr, uint(ksz))
						}
						return none
					}
				}
				sf, bf, chash_hdr, lcnt := instantiate_klib_v6_direct_ex_buf(view_bytes,
					file_name, path, text, atoms, file_id, want_hash, skip_flows, list_only,
					mut dyn_remap_buf) or {
					unsafe {
						C.munmap(mptr, uint(ksz))
					}
					return none
				}
				unsafe {
					C.munmap(mptr, uint(ksz))
				}
				chash := if want_hash {
					if chash_hdr != '' { chash_hdr } else { emit.compute_content_hash(text) }
				} else {
					''
				}
				return sf, bf, text, chash, lcnt
			}
			unsafe {
				C.syscall(C.SYS_close, voidptr(i64(fd)))
			}
			return none
		}
	}
	disk_path := snapshot_disk_path_v6(s.cache_dir, lib_name, target)
	if mut mp := os.mmap_open(disk_path, .read_only) {
		view := unsafe { mp.bytes() }
		if !check_klib_v6_stat(view, target, st_size, st_msec, st_mnsec) {
			mp.close()
			return none
		}
		text := if skip_text && !want_hash {
			''
		} else {
			read_file_exact_fast(file_name, st_size) or {
				mp.close()
				return none
			}
		}
		if !s.keep_in_memory {
			sf, bf, chash_hdr := instantiate_klib_v6_direct_ex(view, file_name, path, text,
				atoms, file_id, skip_flows) or {
				mp.close()
				return none
			}
			mp.close()
			chash := if want_hash {
				if chash_hdr != '' { chash_hdr } else { emit.compute_content_hash(text) }
			} else {
				''
			}
			return sf, bf, text, chash, u32(sf.line_map.line_count())
		}
		dec := decode_lib_snapshot(view) or {
			mp.close()
			return none
		}
		mp.close()
		key := snapshot_mem_key(lib_name, target)
		mut snap := unsafe { dec }
		s.mu.lock()
		if existing := s.cache[key] {
			if existing.src_size == st_size && existing.src_mtime_sec == st_msec
				&& existing.src_mtime_ns == st_mnsec {
				snap = existing
			} else {
				s.cache[key] = snap
			}
		} else {
			s.cache[key] = snap
		}
		s.mu.unlock()
		sf, bf := instantiate_snapshot_ex(snap, file_name, path, text, atoms, file_id,
			skip_flows)
		chash := if want_hash {
			if snap.content_hash != '' {
				snap.content_hash
			} else {
				emit.compute_content_hash(text)
			}
		} else {
			''
		}
		return sf, bf, text, chash, u32(snap.line_starts.len)
	}
	return none
}

// try_instantiate loads or looks up a pre-parsed/pre-bound library snapshot and instantiates it.
pub fn (mut s LibSnapshotStore) try_instantiate(lib_name string, file_name string, path string, text string, target int, atoms &mem.AtomTable, file_id mem.FileId) ?(&ast.SourceFileData, &binder.BoundFile) {
	if !s.enabled {
		return none
	}
	h0, h1 := compute_text_fingerprint(text)
	key := snapshot_mem_key(lib_name, target)

	mut snap := unsafe { &LibSnapshot(nil) }
	if s.keep_in_memory {
		s.mu.rlock()
		cand := s.cache[key] or { unsafe { nil } }
		s.mu.runlock()
		if !isnil(cand) && cand.target == target && cand.text_len == u64(text.len)
			&& cand.hash0 == h0 && cand.hash1 == h1 {
			snap = cand
		}
	}

	if isnil(snap) && s.cache_dir != '' {
		disk_path := snapshot_disk_path_v6(s.cache_dir, lib_name, target)
		if mut mp := os.mmap_open(disk_path, .read_only) {
			view := unsafe { mp.bytes() }
			if !s.keep_in_memory {
				if check_klib_v6_text(view, target, u64(text.len), h0, h1) {
					mut need_heal := false
					mut st_sz := u64(0)
					mut st_ms := i64(0)
					mut st_mns := i64(0)
					if file_name != '' && view.len >= 40 {
						stat_ok, ssz, sms, smns := stat_os_lib_file(file_name)
						if stat_ok && !check_klib_v6_stat(view, target, ssz, sms, smns) {
							need_heal = true
							st_sz = ssz
							st_ms = sms
							st_mns = smns
						}
					}
					if sf_dir, bf_dir, _ := instantiate_klib_v6_direct(view, file_name,
						path, text, atoms, file_id) {
						mut wrote_heal := false
						mut tmp_path := ''
						if need_heal {
							tmp_path = '${disk_path}.heal.${os.getpid()}.${u64(voidptr(sf_dir))}'
							$if linux && !freestanding && !syscalls {
								wfd := unsafe { C.open(&char(tmp_path.str), C.O_WRONLY | C.O_CREAT | C.O_TRUNC | C.O_CLOEXEC, 0o644) }
								if wfd >= 0 {
									mut hdr := []u8{len: 40}
									unsafe {
										C.memcpy(hdr.data, view.data, 40)
									}
									write_u64_le_at(mut hdr, 16, st_sz)
									write_u64_le_at(mut hdr, 24, u64(st_ms))
									write_u64_le_at(mut hdr, 32, u64(st_mns))
									ok1 := write_all_fd(wfd, unsafe { &u8(hdr.data) },
										40)
									ok2 := if ok1 && view.len > 40 {
										write_all_fd(wfd, unsafe { &u8(view.data) + 40 },
											view.len - 40)
									} else {
										ok1
									}
									unsafe {
										C.close(wfd)
										hdr.free()
									}
									wrote_heal = ok1 && ok2
									if !wrote_heal {
										os.rm(tmp_path) or {}
									}
								}
							} $else {
								mut healed := []u8{len: view.len}
								unsafe {
									C.memcpy(healed.data, view.data, uint(view.len))
								}
								write_u64_le_at(mut healed, 16, st_sz)
								write_u64_le_at(mut healed, 24, u64(st_ms))
								write_u64_le_at(mut healed, 32, u64(st_mns))
								if _ := os.write_file_array(tmp_path, healed) {
									wrote_heal = true
								} else {
									os.rm(tmp_path) or {}
								}
								unsafe {
									healed.free()
								}
							}
						}
						mp.close()
						if wrote_heal {
							os.mv(tmp_path, disk_path) or {
								os.rm(tmp_path) or {}
							}
						}
						return sf_dir, bf_dir
					}
				}
				mp.close()
				return none
			}
			decoded := decode_lib_snapshot(view) or {
				mp.close()
				return none
			}
			mp.close()
			if decoded.target == target && decoded.text_len == u64(text.len)
				&& decoded.hash0 == h0 && decoded.hash1 == h1 {
				snap = decoded
				s.mu.lock()
				s.cache[key] = snap
				s.mu.unlock()
			}
		} else if bytes := os.read_bytes(disk_path) {
			if decoded := decode_lib_snapshot(bytes) {
				if decoded.target == target && decoded.text_len == u64(text.len)
					&& decoded.hash0 == h0 && decoded.hash1 == h1 {
					snap = decoded
					if s.keep_in_memory {
						s.mu.lock()
						s.cache[key] = snap
						s.mu.unlock()
					}
				}
			}
		}
	}

	if isnil(snap) {
		return none
	}
	return instantiate_snapshot(snap, file_name, path, text, atoms, file_id)
}

fn check_klib_v6_text(data []u8, target int, text_len u64, h0 u64, h1 u64) bool {
	if data.len < 64 {
		return false
	}
	if data[0] != klib_magic[0] || data[1] != klib_magic[1] || data[2] != klib_magic[2]
		|| data[3] != klib_magic[3] {
		return false
	}
	ver := u32(data[4]) | (u32(data[5]) << 8) | (u32(data[6]) << 16) | (u32(data[7]) << 24)
	if ver != klib_version {
		return false
	}
	tag := u32(data[8]) | (u32(data[9]) << 8) | (u32(data[10]) << 16) | (u32(data[11]) << 24)
	if tag != klib_endian_tag {
		return false
	}
	mut r := BinReader{
		data: data
		pos:  12
	}
	htarget := r.i32() or { return false }
	_ = r.u64() or { return false }
	_ = r.u64() or { return false }
	_ = r.u64() or { return false }
	tlen := r.u64() or { return false }
	hh0 := r.u64() or { return false }
	hh1 := r.u64() or { return false }
	return htarget == target && tlen == text_len && hh0 == h0 && hh1 == h1
}

// save_snapshot encodes and persists a library snapshot to memory and `.klib` disk cache.
pub fn (mut s LibSnapshotStore) save_snapshot(lib_name string, text string, target int, sf &ast.SourceFileData, bf &binder.BoundFile) {
	s.save_snapshot_with_stat(lib_name, '', text, '', target, sf, bf)
}

// save_snapshot_with_stat encodes and persists a library snapshot with `(size, mtime)` metadata.
pub fn (mut s LibSnapshotStore) save_snapshot_with_stat(lib_name string, file_name string, text string, content_hash string, target int, sf &ast.SourceFileData, bf &binder.BoundFile) {
	if !s.enabled {
		return
	}
	h0, h1 := compute_text_fingerprint(text)
	key := snapshot_mem_key(lib_name, target)

	if s.keep_in_memory {
		s.mu.rlock()
		existing := s.cache[key] or { unsafe { nil } }
		s.mu.runlock()
		if !isnil(existing) && existing.text_len == u64(text.len) && existing.hash0 == h0
			&& existing.hash1 == h1 {
			return
		}
	}

	mut src_size := u64(0)
	mut src_msec := i64(0)
	mut src_mnsec := i64(0)
	if file_name != '' {
		stat_ok, st_sz, st_ms, st_mns := stat_os_lib_file(file_name)
		if stat_ok {
			src_size = st_sz
			src_msec = st_ms
			src_mnsec = st_mns
		}
	}
	eff_chash := if content_hash != '' { content_hash } else { emit.compute_content_hash(text) }
	snap_ptr := build_lib_snapshot(lib_name, text, eff_chash, target, src_size, src_msec,
		src_mnsec, h0, h1, sf, bf)

	if s.keep_in_memory {
		s.mu.lock()
		s.cache[key] = snap_ptr
		s.mu.unlock()
	}

	if s.cache_dir != '' {
		disk_path := snapshot_disk_path_v6(s.cache_dir, lib_name, target)
		if !os.is_dir(s.cache_dir) {
			os.mkdir_all(s.cache_dir) or { return }
		}
		encoded := encode_lib_snapshot(snap_ptr)
		tmp_path := '${disk_path}.tmp.${os.getpid()}'
		mut wrote := false
		$if linux && !freestanding && !syscalls {
			wrote = write_file_posix(tmp_path, unsafe { &u8(encoded.data) }, encoded.len)
			if !wrote {
				os.rm(tmp_path) or {}
			}
		} $else {
			if _ := os.write_file_array(tmp_path, encoded) {
				wrote = true
			} else {
				os.rm(tmp_path) or {}
			}
		}
		if wrote {
			os.mv(tmp_path, disk_path) or {
				os.rm(tmp_path) or {}
			}
		}
	}
}

struct SnapAtomBuilder {
mut:
	src_atoms       &mem.AtomTable
	preseeded_count u32
	offs            []u32
	hashes          []u32
	blob            []u8
	map_idx         mem.FlatMapU32
	count           u32
}

fn new_snap_atom_builder(src &mem.AtomTable) SnapAtomBuilder {
	pre := if !isnil(src) && src.is_preseeded() { u32(src.preseeded_atom_count()) } else { u32(0) }
	mut offs := []u32{cap: 512}
	offs << 0
	return SnapAtomBuilder{
		src_atoms:       unsafe { src }
		preseeded_count: pre
		offs:            offs
		hashes:          []u32{cap: 512}
		blob:            []u8{cap: 8192}
		map_idx:         mem.new_flat_map_u32(256)
		count:           0
	}
}

fn (mut b SnapAtomBuilder) free() {
	b.map_idx.free()
}

fn (mut b SnapAtomBuilder) map_atom(atom mem.AtomId) u32 {
	if atom == mem.empty_atom_id {
		return 0
	}
	raw := u32(atom)
	if raw <= b.preseeded_count {
		return raw
	}
	if idx := b.map_idx.get(raw) {
		return idx
	}
	txt := b.src_atoms.text(atom)
	dyn_idx := b.count
	b.count++
	snap_id := b.preseeded_count + 1 + dyn_idx
	old_len := b.blob.len
	if txt.len > 0 {
		unsafe {
			b.blob.grow_len(txt.len)
			C.memcpy(&b.blob[old_len], txt.str, txt.len)
		}
	}
	b.offs << u32(old_len + txt.len)
	b.hashes << mem.hash_string_32(txt)
	b.map_idx.set(raw, snap_id)
	return snap_id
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

@[direct_array_access]
fn build_lib_snapshot(lib_name string, text string, content_hash string, target int, src_size u64, src_msec i64, src_mnsec i64, h0 u64, h1 u64, sf &ast.SourceFileData, bf &binder.BoundFile) &LibSnapshot {
	mut ab := new_snap_atom_builder(sf.tree.atoms)
	defer {
		ab.free()
	}
	mut words := sf.tree.pool.words.clone()
	mut dyn_ident_offsets := []u32{cap: sf.identifier_count + 16}
	mut pre_ident_offsets := []u32{cap: sf.identifier_count + 16}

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
				mapped := ab.map_atom(atom)
				words[w_idx] = mapped
				if mapped > ab.preseeded_count {
					dyn_ident_offsets << w_idx
				} else if mapped != 0 {
					pre_ident_offsets << w_idx
				}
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
	for s_i, sym in bf.symbols.items {
		d_off := u32(flat_decls.len)
		d_len := sym.decl_len
		if d_len == 1 {
			flat_decls << mem.NodeId(sym.decl_start)
		} else if d_len > 1 {
			flat_decls << bf.symbol_decls(mem.SymbolId(s_i))
		}
		snap_syms << SnapSymbolData{
			flags:             sym.flags
			check_flags:       sym.check_flags
			name_atom:         ab.map_atom(sym.name_atom)
			value_declaration: sym.value_decl
			decl_off:          d_off
			decl_len:          d_len
			members:           sym.members
			exports:           sym.exports
			parent:            sym.parent
			export_symbol:     sym.export_symbol
		}
	}

	tbl_n := bf.symbol_tables.tables.len
	mut tbl_lens := []u32{cap: tbl_n}
	mut tbl_keys := []u32{cap: tbl_n * 2}
	mut tbl_vals := []u32{cap: tbl_n * 2}
	for tid in 0 .. tbl_n {
		sid := binder.SymbolTableId(tid)
		t_keys := bf.symbol_tables.keys(sid)
		tbl_lens << u32(t_keys.len)
		for k_atom in t_keys {
			tbl_keys << ab.map_atom(k_atom)
			tbl_vals << u32(bf.symbol_tables.get(sid, k_atom))
		}
	}

	is_lazy := (bf.lazy_init_mask & binder.bf_lazy_sentinel) != 0
	mut pairs_flat := []SnapshotPair{cap: node_ids.len}
	mut pair_counts := [11]u32{}
	if bf.use_unmanaged_maps {
		pair_counts[0] = append_unmanaged_node_pairs(node_ids, &bf.u_sym, mut pairs_flat)
		pair_counts[1] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_local_symbol) != 0 {
			append_unmanaged_node_pairs(node_ids, &bf.u_local_sym, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[2] = append_unmanaged_node_pairs(node_ids, &bf.u_locals, mut pairs_flat)
		pair_counts[3] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_next_container) != 0 {
			append_unmanaged_node_pairs(node_ids, &bf.u_next_cont, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[4] = append_unmanaged_node_pairs(node_ids, &bf.u_flow, mut pairs_flat)
		pair_counts[5] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_end_flow) != 0 {
			append_unmanaged_node_pairs(node_ids, &bf.u_end_flow, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[6] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_return_flow) != 0 {
			append_unmanaged_node_pairs(node_ids, &bf.u_ret_flow, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[7] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_fallthrough_flow) != 0 {
			append_unmanaged_node_pairs(node_ids, &bf.u_fall_flow, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[8] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_added_flags) != 0 {
			append_unmanaged_node_pairs(node_ids, &bf.u_add_flags, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[9] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_cleared_flags) != 0 {
			append_unmanaged_node_pairs(node_ids, &bf.u_clr_flags, mut pairs_flat)
		} else {
			u32(0)
		}
	} else {
		pair_counts[0] = append_node_pairs(node_ids, &bf.node_to_symbol, mut pairs_flat)
		pair_counts[1] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_local_symbol) != 0 {
			append_node_pairs(node_ids, &bf.node_to_local_symbol, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[2] = append_node_pairs(node_ids, &bf.node_to_locals, mut pairs_flat)
		pair_counts[3] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_next_container) != 0 {
			append_node_pairs(node_ids, &bf.node_to_next_container, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[4] = append_node_pairs(node_ids, &bf.node_to_flow, mut pairs_flat)
		pair_counts[5] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_end_flow) != 0 {
			append_node_pairs(node_ids, &bf.node_to_end_flow, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[6] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_return_flow) != 0 {
			append_node_pairs(node_ids, &bf.node_to_return_flow, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[7] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_fallthrough_flow) != 0 {
			append_node_pairs(node_ids, &bf.node_to_fallthrough_flow, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[8] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_added_flags) != 0 {
			append_node_pairs(node_ids, &bf.added_node_flags, mut pairs_flat)
		} else {
			u32(0)
		}
		pair_counts[9] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_cleared_flags) != 0 {
			append_node_pairs(node_ids, &bf.cleared_node_flags, mut pairs_flat)
		} else {
			u32(0)
		}
	}
	pair_counts[10] = if !is_lazy || (bf.lazy_init_mask & binder.bf_map_jsdoc_throws) != 0 {
		append_node_pairs(node_ids, &bf.node_to_jsdoc_throws, mut pairs_flat)
	} else {
		u32(0)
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
		src_size:                   src_size
		src_mtime_sec:              src_msec
		src_mtime_ns:               src_mnsec
		text_len:                   u64(text.len)
		hash0:                      h0
		hash1:                      h1
		preseeded_count:            ab.preseeded_count
		content_hash:               content_hash.clone()
		str_count:                  ab.count
		str_offs:                   ab.offs
		str_hashes:                 ab.hashes
		str_blob:                   ab.blob
		ident_word_offsets:         dyn_ident_offsets
		pre_ident_word_offsets:     pre_ident_offsets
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
		tbl_lens:                   tbl_lens
		tbl_keys:                   tbl_keys
		tbl_vals:                   tbl_vals
		pair_counts:                pair_counts
		pairs_flat:                 pairs_flat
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
fn append_unmanaged_node_pairs(node_ids []mem.NodeId, m &binder.UnmanagedMapU32, mut out []SnapshotPair) u32 {
	if m.count() == 0 {
		return 0
	}
	start := out.len
	for nid in node_ids {
		if v := m.get(u32(nid)) {
			out << SnapshotPair{
				key: u32(nid)
				val: v
			}
		}
	}
	return u32(out.len - start)
}

@[direct_array_access]
fn append_node_pairs(node_ids []mem.NodeId, m &mem.FlatMapU32, mut out []SnapshotPair) u32 {
	if m.count() == 0 {
		return 0
	}
	start := out.len
	for nid in node_ids {
		if v := m.get(u32(nid)) {
			out << SnapshotPair{
				key: u32(nid)
				val: v
			}
		}
	}
	return u32(out.len - start)
}

struct UnalignedBytesView {
	ptr &u8 = unsafe { nil }
	len int
}

@[direct_array_access; inline]
fn (v UnalignedBytesView) u32_at(i int) u32 {
	unsafe {
		p := v.ptr + i * 4
		return u32(p[0]) | (u32(p[1]) << 8) | (u32(p[2]) << 16) | (u32(p[3]) << 24)
	}
}

@[inline]
fn view_of_slice[T](arr []T) UnalignedBytesView {
	return UnalignedBytesView{
		ptr: unsafe { &u8(arr.data) }
		len: arr.len
	}
}

@[direct_array_access]
fn populate_unmanaged_node_pairs_slice(pairs UnalignedBytesView, off int, cnt int) binder.UnmanagedMapU32 {
	mut m := binder.new_unmanaged_map_u32(cnt)
	end := off + cnt
	for i := off; i < end; i++ {
		base := i * 2
		k := pairs.u32_at(base)
		v := pairs.u32_at(base + 1)
		if _likely_(k != 0) {
			m.insert_absent_nonzero(k, v)
		} else {
			m.set(0, v)
		}
	}
	return m
}

@[direct_array_access]
fn populate_flat_node_pairs_slice(pairs UnalignedBytesView, off int, cnt int) mem.FlatMapU32 {
	mut m := mem.new_flat_map_u32(cnt)
	end := off + cnt
	for i in off .. end {
		base := i * 2
		m.set(pairs.u32_at(base), pairs.u32_at(base + 1))
	}
	return m
}

@[inline]
fn remap_snap_atom(sid u32, snap_preseeded u32, dyn_remap []mem.AtomId, pre_remap []mem.AtomId, fast_preseed bool) mem.AtomId {
	if sid == 0 {
		return mem.empty_atom_id
	}
	if sid <= snap_preseeded {
		if fast_preseed {
			return mem.AtomId(sid)
		}
		return if sid < u32(pre_remap.len) { pre_remap[sid] } else { mem.empty_atom_id }
	}
	d_idx := sid - snap_preseeded - 1
	return if d_idx < u32(dyn_remap.len) { dyn_remap[d_idx] } else { mem.empty_atom_id }
}

fn build_preseed_fallback_remap(snap_preseeded u32, eff_atoms &mem.AtomTable) []mem.AtomId {
	mut pre_remap := mem.make_unmanaged_array[mem.AtomId](int(snap_preseeded) + 1, int(snap_preseeded) + 1)
	wk_max := u32(mem.well_known_atom_count())
	limit := if snap_preseeded < wk_max { snap_preseeded } else { wk_max }
	mut a := unsafe { eff_atoms }
	for i in u32(1) .. limit + 1 {
		txt := mem.well_known_atom_text(mem.AtomId(i))
		if txt.len > 0 {
			pre_remap[i] = unsafe { a.intern_ptr_with_hash(txt.str, txt.len, mem.well_known_atom_hash(mem.AtomId(i))) }
		}
	}
	return pre_remap
}

@[direct_array_access]
fn populate_symbol_tables_unmanaged(tbl_lens UnalignedBytesView, tbl_keys UnalignedBytesView, tbl_vals UnalignedBytesView, snap_preseeded u32, dyn_remap []mem.AtomId, pre_remap []mem.AtomId, fast_preseed bool) binder.SymbolTablePool {
	tbl_n := tbl_lens.len
	if tbl_n <= 1 {
		return binder.new_symbol_table_pool_ex(tbl_n, 0, true)
	}
	mut small_arena_need := 0
	mut overflow_n := 0
	for i in 1 .. tbl_n {
		ln := int(tbl_lens.u32_at(i))
		if ln > 8 {
			overflow_n++
		} else if ln > 0 {
			small_arena_need += ln
		}
	}
	mut pool := binder.new_symbol_table_pool_ex(tbl_n, small_arena_need, true)
	if small_arena_need > 0 {
		unsafe {
			pool.arena_keys.len = small_arena_need
			pool.arena_vals.len = small_arena_need
		}
	}
	if overflow_n > 0 {
		pool.overflow = make_unmanaged_array_raw[binder.UnmanagedSymbolTableOverflow](overflow_n,
			0)
	}
	unsafe {
		pool.tables.len = tbl_n
	}
	mut kv_cursor := 0
	if tbl_n > 0 {
		kv_cursor += int(tbl_lens.u32_at(0))
	}
	mut arena_cursor := 0
	for tid in 1 .. tbl_n {
		tlen := int(tbl_lens.u32_at(tid))
		if tlen <= 8 {
			mut slot := unsafe { &(&binder.SymbolTableData(pool.tables.data))[tid] }
			slot.use_small = true
			slot.use_unmanaged_map = false
			if tlen > 0 {
				slot.small_off = u32(arena_cursor)
				slot.small_len = u16(tlen)
				slot.small_cap = u16(tlen)
				if fast_preseed {
					for j in 0 .. tlen {
						sk := tbl_keys.u32_at(kv_cursor + j)
						sv := mem.SymbolId(tbl_vals.u32_at(kv_cursor + j))
						mapped := if sk > snap_preseeded {
							d_idx := sk - snap_preseeded - 1
							if d_idx < u32(dyn_remap.len) {
								dyn_remap[d_idx]
							} else {
								mem.empty_atom_id
							}
						} else {
							mem.AtomId(sk)
						}
						pool.arena_keys[arena_cursor + j] = mapped
						pool.arena_vals[arena_cursor + j] = sv
					}
				} else {
					for j in 0 .. tlen {
						sk := tbl_keys.u32_at(kv_cursor + j)
						sv := mem.SymbolId(tbl_vals.u32_at(kv_cursor + j))
						mapped := remap_snap_atom(sk, snap_preseeded, dyn_remap, pre_remap,
							false)
						pool.arena_keys[arena_cursor + j] = mapped
						pool.arena_vals[arena_cursor + j] = sv
					}
				}
				arena_cursor += tlen
			} else {
				slot.small_off = 0
				slot.small_len = 0
				slot.small_cap = 0
			}
		} else {
			mut u_entries := binder.new_unmanaged_map_u32(tlen)
			mut u_keys := make_unmanaged_array_raw[mem.AtomId](tlen, tlen)
			mut u_vals := make_unmanaged_array_raw[mem.SymbolId](tlen, tlen)
			if fast_preseed {
				for j in 0 .. tlen {
					sk := tbl_keys.u32_at(kv_cursor + j)
					sv := tbl_vals.u32_at(kv_cursor + j)
					mapped := if sk > snap_preseeded {
						d_idx := sk - snap_preseeded - 1
						if d_idx < u32(dyn_remap.len) {
							dyn_remap[d_idx]
						} else {
							mem.empty_atom_id
						}
					} else {
						mem.AtomId(sk)
					}
					unsafe {
						(&mem.AtomId(u_keys.data))[j] = mapped
						(&mem.SymbolId(u_vals.data))[j] = mem.SymbolId(sv)
					}
					if _likely_(u32(mapped) != 0) {
						u_entries.insert_absent_nonzero(u32(mapped), sv)
					} else {
						u_entries.set(0, sv)
					}
				}
			} else {
				for j in 0 .. tlen {
					sk := tbl_keys.u32_at(kv_cursor + j)
					sv := tbl_vals.u32_at(kv_cursor + j)
					mapped := remap_snap_atom(sk, snap_preseeded, dyn_remap, pre_remap,
						false)
					unsafe {
						(&mem.AtomId(u_keys.data))[j] = mapped
						(&mem.SymbolId(u_vals.data))[j] = mem.SymbolId(sv)
					}
					if _likely_(u32(mapped) != 0) {
						u_entries.insert_absent_nonzero(u32(mapped), sv)
					} else {
						u_entries.set(0, sv)
					}
				}
			}
			ov_idx := u32(pool.overflow.len)
			unsafe {
				mut ov := &(&binder.UnmanagedSymbolTableOverflow(pool.overflow.data))[ov_idx]
				*ov = binder.UnmanagedSymbolTableOverflow{
					u_entries: u_entries
					u_keys:    u_keys
					u_vals:    u_vals
				}
				pool.overflow.len++
				mut slot := &(&binder.SymbolTableData(pool.tables.data))[tid]
				slot.small_off = ov_idx
				slot.small_len = 0
				slot.small_cap = 0
				slot.use_small = false
				slot.use_unmanaged_map = true
			}
		}
		kv_cursor += tlen
	}
	return pool
}

@[inline]
fn make_unmanaged_array_raw[T](cap int, init_len int) []T {
	c := if cap < 16 {
		16
	} else if cap < init_len {
		init_len
	} else {
		cap
	}
	ptr := mem.alloc_noscan_raw(uint(c) * uint(sizeof(T)))
	return unsafe {
		array{
			data:         ptr
			len:          init_len
			cap:          c
			element_size: int(sizeof(T))
			flags:        .noscan_data
		}
	}
}

@[direct_array_access]
fn build_bound_file_from_parts(sf &ast.SourceFileData, eff_atoms &mem.AtomTable, snap_preseeded u32, dyn_remap []mem.AtomId, pre_remap []mem.AtomId, fast_preseed bool, snap_syms UnalignedBytesView, flat_decls UnalignedBytesView, sym_tables &binder.SymbolTablePool, pair_counts &[11]u32, pairs_flat UnalignedBytesView, snap_flows UnalignedBytesView, flat_ants UnalignedBytesView, flat_reds UnalignedBytesView, bind_diagnostics []diag.Diagnostic, bf_symbol mem.SymbolId, bf_locals binder.SymbolTableId, bf_global_exports binder.SymbolTableId, ambient_modules []binder.AmbientModuleInfo, pattern_ambient_modules []binder.PatternAmbientModule, bf_module_augmentations []mem.NodeId, module_export_symbols []mem.SymbolId, js_doc_throws []binder.JSDocThrowsInfo, bf_ext_mod_indicator mem.NodeId, bf_cjs_mod_indicator mem.NodeId, has_expando_assignments bool, assignments []binder.AssignmentInfo, private_name_classes []mem.NodeId, symbol_count u32, flow_count u32, unreachable_flow mem.FlowId, skip_flows bool) &binder.BoundFile {
	mut multi_total := 0
	for i in 0 .. snap_syms.len {
		dl := snap_syms.u32_at(i * 10 + 5)
		if dl > 1 {
			multi_total += int(dl)
		}
	}
	has_unmanaged_da := multi_total > 0 && flat_decls.len > 0
	decl_arena := if has_unmanaged_da {
		make_unmanaged_array_raw[mem.NodeId](multi_total, multi_total)
	} else {
		[]mem.NodeId{}
	}

	mut syms := make_unmanaged_array_raw[binder.SymbolData](snap_syms.len, snap_syms.len)
	da_ptr := unsafe { &mem.NodeId(decl_arena.data) }
	mut da_cursor := u32(0)
	for i in 0 .. snap_syms.len {
		base := i * 10
		s_flags := snap_syms.u32_at(base)
		s_check := snap_syms.u32_at(base + 1)
		s_atom := snap_syms.u32_at(base + 2)
		s_vdecl := snap_syms.u32_at(base + 3)
		s_doff := snap_syms.u32_at(base + 4)
		d_len := snap_syms.u32_at(base + 5)
		s_members := snap_syms.u32_at(base + 6)
		s_exports := snap_syms.u32_at(base + 7)
		s_parent := snap_syms.u32_at(base + 8)
		s_exp_sym := snap_syms.u32_at(base + 9)
		mapped_atom := if fast_preseed {
			if s_atom > snap_preseeded {
				d_idx := s_atom - snap_preseeded - 1
				if d_idx < u32(dyn_remap.len) {
					dyn_remap[d_idx]
				} else {
					mem.empty_atom_id
				}
			} else {
				mem.AtomId(s_atom)
			}
		} else {
			remap_snap_atom(s_atom, snap_preseeded, dyn_remap, pre_remap, false)
		}
		mut d_start := u32(0)
		if d_len == 1 && int(s_doff) < flat_decls.len {
			d_start = flat_decls.u32_at(int(s_doff))
		} else if d_len > 1 && has_unmanaged_da {
			d_start = da_cursor
			if d_len <= 4 {
				src_off := int(s_doff)
				for dk in 0 .. int(d_len) {
					unsafe {
						da_ptr[da_cursor + u32(dk)] = mem.NodeId(flat_decls.u32_at(src_off + dk))
					}
				}
			} else {
				unsafe {
					C.memcpy(da_ptr + da_cursor, flat_decls.ptr + int(s_doff) * 4,
						uint(d_len) * sizeof(mem.NodeId))
				}
			}
			da_cursor += d_len
		}
		syms[i] = binder.SymbolData{
			flags:         binder.SymbolFlags(s_flags)
			check_flags:   binder.CheckFlags(s_check)
			name_atom:     mapped_atom
			value_decl:    mem.NodeId(s_vdecl)
			decl_start:    d_start
			decl_len:      d_len
			members:       binder.SymbolTableId(s_members)
			exports:       binder.SymbolTableId(s_exports)
			parent:        mem.SymbolId(s_parent)
			export_symbol: mem.SymbolId(s_exp_sym)
		}
	}

	mut flows := []binder.FlowNode{}
	mut list_buf := []mem.FlowId{}
	if !skip_flows && snap_flows.len > 0 {
		total_lb := flat_ants.len + flat_reds.len
		flows = make_unmanaged_array_raw[binder.FlowNode](snap_flows.len, snap_flows.len)
		list_buf = if total_lb > 0 {
			make_unmanaged_array_raw[mem.FlowId](total_lb, 0)
		} else {
			[]mem.FlowId{}
		}
		mut lb_cursor := 0
		for i in 0 .. snap_flows.len {
			base := i * 12
			fl_flags := binder.FlowFlags(snap_flows.u32_at(base))
			fl_node := mem.NodeId(snap_flows.u32_at(base + 1))
			fl_cont := mem.NodeId(snap_flows.u32_at(base + 2))
			fl_ant := mem.FlowId(snap_flows.u32_at(base + 3))
			fl_ant_off := snap_flows.u32_at(base + 4)
			fl_ant_len := snap_flows.u32_at(base + 5)
			fl_sw := mem.NodeId(snap_flows.u32_at(base + 6))
			fl_cs := i32(snap_flows.u32_at(base + 7))
			fl_ce := i32(snap_flows.u32_at(base + 8))
			fl_red_tgt := mem.FlowId(snap_flows.u32_at(base + 9))
			fl_red_off := snap_flows.u32_at(base + 10)
			fl_red_len := snap_flows.u32_at(base + 11)
			mut l_start := u32(0)
			mut l_len := u16(0)
			if fl_red_len > 0 {
				l_start = u32(lb_cursor)
				l_len = u16(fl_red_len)
				unsafe {
					C.memcpy(&(&mem.FlowId(list_buf.data))[lb_cursor], flat_reds.ptr + int(fl_red_off) * 4,
						uint(fl_red_len) * sizeof(mem.FlowId))
				}
				lb_cursor += int(fl_red_len)
			} else if fl_ant_len > 0 {
				l_start = u32(lb_cursor)
				l_len = u16(fl_ant_len)
				unsafe {
					C.memcpy(&(&mem.FlowId(list_buf.data))[lb_cursor], flat_ants.ptr + int(fl_ant_off) * 4,
						uint(fl_ant_len) * sizeof(mem.FlowId))
				}
				lb_cursor += int(fl_ant_len)
			}
			flows[i] = binder.FlowNode{
				flags:            fl_flags
				node:             fl_node
				flow_container:   fl_cont
				antecedent:       fl_ant
				switch_statement: fl_sw
				clause_start:     fl_cs
				clause_end:       fl_ce
				reduce_target:    fl_red_tgt
				list_start:       l_start
				list_len:         l_len
				list_cap:         l_len
			}
		}
		if total_lb > 0 {
			unsafe {
				list_buf.len = lb_cursor
			}
		}
	}

	mut bf := unsafe {
		$if !gcboehm ? {
			&binder.BoundFile(C.calloc(1, sizeof(binder.BoundFile)))
		} $else {
			&binder.BoundFile(malloc(int(sizeof(binder.BoundFile))))
		}
	}
	unsafe {
		mut sf_slot := &&ast.SourceFileData(&bf.sf)
		*sf_slot = sf
	}
	bf.atoms = unsafe { eff_atoms }
	bf.symbols = binder.SymbolSlab{
		items:     syms
		unmanaged: true
	}
	bf.decl_arena = decl_arena
	bf.unmanaged_decl_arena = has_unmanaged_da
	bf.symbol_tables = unsafe { *sym_tables }
	bf.flows = binder.FlowPool{
		nodes:     flows
		list_buf:  list_buf
		unmanaged: !skip_flows && snap_flows.len > 0
	}
	bf.bind_diagnostics = bind_diagnostics
	bf.symbol = bf_symbol
	bf.locals = bf_locals
	bf.global_exports = bf_global_exports
	bf.ambient_modules = ambient_modules
	bf.pattern_ambient_modules = pattern_ambient_modules
	bf.module_augmentations = bf_module_augmentations
	bf.module_export_symbols = module_export_symbols
	bf.js_doc_throws = js_doc_throws
	bf.external_module_indicator = bf_ext_mod_indicator
	bf.common_js_module_indicator = bf_cjs_mod_indicator
	bf.has_expando_assignments = has_expando_assignments
	bf.assignments = assignments
	bf.private_name_classes = private_name_classes
	bf.use_unmanaged_maps = true
	bf.lazy_init_mask = binder.bf_lazy_sentinel
	bf.symbol_count = symbol_count
	bf.flow_count = flow_count
	bf.unreachable_flow = if skip_flows { mem.nil_flow_id } else { unreachable_flow }

	mut p_off := 0
	if pair_counts[0] > 0 {
		bf.u_sym = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[0]))
		bf.lazy_init_mask |= binder.bf_map_symbol
	}
	p_off += int(pair_counts[0])
	if !skip_flows && pair_counts[1] > 0 {
		bf.u_local_sym = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[1]))
		bf.lazy_init_mask |= binder.bf_map_local_symbol
	}
	p_off += int(pair_counts[1])
	if pair_counts[2] > 0 {
		bf.u_locals = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[2]))
		bf.lazy_init_mask |= binder.bf_map_locals
	}
	p_off += int(pair_counts[2])
	if !skip_flows && pair_counts[3] > 0 {
		bf.u_next_cont = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[3]))
		bf.lazy_init_mask |= binder.bf_map_next_container
	}
	p_off += int(pair_counts[3])
	if !skip_flows && pair_counts[4] > 0 {
		bf.u_flow = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[4]))
		bf.lazy_init_mask |= binder.bf_map_flow
	}
	p_off += int(pair_counts[4])
	if !skip_flows && pair_counts[5] > 0 {
		bf.u_end_flow = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[5]))
		bf.lazy_init_mask |= binder.bf_map_end_flow
	}
	p_off += int(pair_counts[5])
	if !skip_flows && pair_counts[6] > 0 {
		bf.u_ret_flow = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[6]))
		bf.lazy_init_mask |= binder.bf_map_return_flow
	}
	p_off += int(pair_counts[6])
	if !skip_flows && pair_counts[7] > 0 {
		bf.u_fall_flow = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[7]))
		bf.lazy_init_mask |= binder.bf_map_fallthrough_flow
	}
	p_off += int(pair_counts[7])
	if !skip_flows && pair_counts[8] > 0 {
		bf.u_add_flags = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[8]))
		bf.lazy_init_mask |= binder.bf_map_added_flags
	}
	p_off += int(pair_counts[8])
	if !skip_flows && pair_counts[9] > 0 {
		bf.u_clr_flags = populate_unmanaged_node_pairs_slice(pairs_flat, p_off, int(pair_counts[9]))
		bf.lazy_init_mask |= binder.bf_map_cleared_flags
	}
	p_off += int(pair_counts[9])
	if !skip_flows && pair_counts[10] > 0 {
		bf.node_to_jsdoc_throws = populate_flat_node_pairs_slice(pairs_flat, p_off, int(pair_counts[10]))
		bf.lazy_init_mask |= binder.bf_map_jsdoc_throws
	}
	if !bf.has_expando_assignments && bf.symbols.items.len >= 24 && bf.symbols.items.len <= 8192 {
		bf.build_atom_bloom()
	}
	return bf
}

fn instantiate_snapshot(snap &LibSnapshot, file_name string, path string, text string, atoms &mem.AtomTable, file_id mem.FileId) (&ast.SourceFileData, &binder.BoundFile) {
	return instantiate_snapshot_ex(snap, file_name, path, text, atoms, file_id, false)
}

@[direct_array_access]
fn instantiate_snapshot_ex(snap &LibSnapshot, file_name string, path string, text string, atoms &mem.AtomTable, file_id mem.FileId, skip_flows bool) (&ast.SourceFileData, &binder.BoundFile) {
	mut eff_atoms := if isnil(atoms) { mem.new_preseeded_atom_table() } else { unsafe { atoms } }
	snap_pre := snap.preseeded_count
	fast_preseed := snap_pre == 0 || (eff_atoms.is_preseeded()
		&& snap_pre == u32(eff_atoms.preseeded_atom_count()))
	mut pre_remap := if !fast_preseed && snap_pre > 0 {
		build_preseed_fallback_remap(snap_pre, eff_atoms)
	} else {
		[]mem.AtomId{}
	}
	defer {
		if pre_remap.cap > 0 {
			mem.free_unmanaged_array(mut pre_remap)
		}
	}
	scount := int(snap.str_count)
	mut dyn_remap := if scount > 0 {
		make_unmanaged_array_raw[mem.AtomId](scount, scount)
	} else {
		[]mem.AtomId{}
	}
	defer {
		if dyn_remap.cap > 0 {
			mem.free_unmanaged_array(mut dyn_remap)
		}
	}
	if scount > 0 {
		blob_ptr := unsafe { &u8(snap.str_blob.data) }
		for i in 0 .. scount {
			s0 := snap.str_offs[i]
			s1 := snap.str_offs[i + 1]
			slen := int(s1 - s0)
			if slen > 0 {
				unsafe {
					dyn_remap[i] = eff_atoms.intern_ptr_with_hash(blob_ptr + s0, slen, snap.str_hashes[i])
				}
			} else {
				dyn_remap[i] = mem.empty_atom_id
			}
		}
	}

	mut words := if snap.pool_words.len > 0 {
		make_unmanaged_array_raw[u32](snap.pool_words.len, snap.pool_words.len)
	} else {
		mem.make_unmanaged_array[u32](16, mem.node_header_words)
	}
	if snap.pool_words.len > 0 {
		unsafe {
			C.memcpy(words.data, snap.pool_words.data, uint(snap.pool_words.len) * 4)
		}
	}
	for w_idx in snap.ident_word_offsets {
		words[w_idx] = u32(remap_snap_atom(words[w_idx], snap_pre, dyn_remap, pre_remap,
			fast_preseed))
	}
	if !fast_preseed && snap_pre > 0 {
		for w_idx in snap.pre_ident_word_offsets {
			words[w_idx] = u32(remap_snap_atom(words[w_idx], snap_pre, dyn_remap, pre_remap,
				false))
		}
	}

	lmetas := if snap.list_metas.len > 0 {
		make_unmanaged_array_raw[ast.NodeListMeta](snap.list_metas.len, snap.list_metas.len)
	} else {
		mem.make_unmanaged_array[ast.NodeListMeta](0, 0)
	}
	if snap.list_metas.len > 0 {
		unsafe {
			C.memcpy(lmetas.data, snap.list_metas.data, uint(snap.list_metas.len) * sizeof(ast.NodeListMeta))
		}
	}
	mut lnodes := if snap.list_nodes.len > 0 {
		make_unmanaged_array_raw[mem.NodeId](snap.list_nodes.len, snap.list_nodes.len)
	} else {
		mem.make_unmanaged_array[mem.NodeId](0, 0)
	}
	if snap.list_nodes.len > 0 {
		unsafe {
			C.memcpy(lnodes.data, snap.list_nodes.data, uint(snap.list_nodes.len) * sizeof(mem.NodeId))
		}
	}

	diags_copy := clone_diags(snap.parse_diagnostics, file_id, file_name)
	lm_starts := clone_i32_if_nonempty(snap.line_starts)
	lm := diag.LineMap{
		line_starts: lm_starts
		is_ascii:    snap.line_is_ascii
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
		identifiers:                []mem.AtomId{}
		referenced_files:           clone_file_refs(snap.referenced_files)
		type_reference_directives:  clone_file_refs(snap.type_reference_directives)
		lib_directives:             clone_file_refs(snap.lib_directives)
		amd_dependencies:           clone_string_array(snap.amd_dependencies)
		imports:                    clone_u32_if_nonempty(snap.imports)
		module_augmentations:       clone_u32_if_nonempty(snap.module_augmentations)
		ambient_module_names:       clone_string_array(snap.ambient_module_names)
		comment_directives:         if !skip_flows && snap.comment_directives.len > 0 {
			snap.comment_directives.clone()
		} else {
			[]ast.CommentDirective{}
		}
		pragmas:                    if !skip_flows {
			clone_pragmas(snap.pragmas)
		} else {
			[]ast.Pragma{}
		}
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
		text_len_cached:            u32(snap.text_len)
		jsdoc_cache:                ast.empty_jsdoc_cache
		tree:                       ast.AstTree{
			pool:            mem.NodeSlabPool{
				words:     words
				count:     snap.pool_count
				unmanaged: true
			}
			list_metas:      lmetas
			list_nodes:      lnodes
			texts:           clone_string_array(snap.texts)
			atoms:           eff_atoms
			next_id:         snap.next_id
			frozen:          true
			unmanaged_lists: true
		}
		frozen:                     true
	}

	sym_tables := populate_symbol_tables_unmanaged(view_of_slice(snap.tbl_lens), view_of_slice(snap.tbl_keys),
		view_of_slice(snap.tbl_vals), snap_pre, dyn_remap, pre_remap, fast_preseed)
	b_diags := clone_diags(snap.bind_diagnostics, file_id, file_name)
	bf := build_bound_file_from_parts(sf, eff_atoms, snap_pre, dyn_remap, pre_remap, fast_preseed,
		view_of_slice(snap.symbols), view_of_slice(snap.flat_decls), &sym_tables, &snap.pair_counts,
		view_of_slice(snap.pairs_flat), view_of_slice(snap.flows), view_of_slice(snap.flat_antecedents),
		view_of_slice(snap.flat_reduce_antecedents), b_diags, snap.bf_symbol, snap.bf_locals,
		snap.bf_global_exports, clone_ambient_modules(snap.ambient_modules), clone_pattern_ambient_modules(snap.pattern_ambient_modules),
		clone_u32_if_nonempty(snap.bf_module_augmentations), clone_u32_if_nonempty(snap.module_export_symbols),
		if snap.js_doc_throws.len > 0 {
			snap.js_doc_throws.clone()
		} else {
			[]binder.JSDocThrowsInfo{}
		}, snap.bf_ext_mod_indicator, snap.bf_cjs_mod_indicator, snap.has_expando_assignments,
		if snap.assignments.len > 0 {
			snap.assignments.clone()
		} else {
			[]binder.AssignmentInfo{}
		}, clone_u32_if_nonempty(snap.private_name_classes), snap.symbol_count, snap.flow_count,
		snap.unreachable_flow, skip_flows)

	return sf, bf
}

fn instantiate_klib_v6_direct(data []u8, file_name string, path string, text string, atoms &mem.AtomTable, file_id mem.FileId) !(&ast.SourceFileData, &binder.BoundFile, string) {
	return instantiate_klib_v6_direct_ex(data, file_name, path, text, atoms, file_id,
		false)
}

@[direct_array_access]
fn instantiate_klib_v6_direct_ex(data []u8, file_name string, path string, text string, atoms &mem.AtomTable, file_id mem.FileId, skip_flows bool) !(&ast.SourceFileData, &binder.BoundFile, string) {
	mut dyn_remap_buf := []mem.AtomId{}
	defer {
		if dyn_remap_buf.cap > 0 {
			mem.free_unmanaged_array(mut dyn_remap_buf)
		}
	}
	sf, bf, chash, _ := instantiate_klib_v6_direct_ex_buf(data, file_name, path, text, atoms,
		file_id, true, skip_flows, false, mut dyn_remap_buf)!
	return sf, bf, chash
}

@[direct_array_access; noinline]
fn instantiate_klib_v6_list_only_sf(file_name string, path string, text string, file_id mem.FileId, eff_atoms &mem.AtomTable, sf_root mem.NodeId, script_kind ast.ScriptKind, language_variant ast.LanguageVariant, is_declaration_file bool, external_module_indicator u32, common_js_module_indicator u32, node_count int, identifier_count int, referenced_files []ast.FileReference, type_reference_directives []ast.FileReference, lib_directives []ast.FileReference, imports []mem.NodeId, hdr_text_len u64, hdr_symbol_count u32) (&ast.SourceFileData, &binder.BoundFile) {
	mut sf_lo := &ast.SourceFileData{
		file_id:                    file_id
		file_name:                  file_name
		path:                       path
		text:                       text
		root:                       sf_root
		script_kind:                script_kind
		language_variant:           language_variant
		is_declaration_file:        is_declaration_file
		external_module_indicator:  external_module_indicator
		common_js_module_indicator: common_js_module_indicator
		node_count:                 node_count
		identifier_count:           identifier_count
		referenced_files:           referenced_files
		type_reference_directives:  type_reference_directives
		lib_directives:             lib_directives
		imports:                    imports
		text_len_cached:            u32(hdr_text_len)
		jsdoc_cache:                ast.empty_jsdoc_cache
		tree:                       ast.AstTree{
			atoms:           unsafe { eff_atoms }
			frozen:          true
			unmanaged_lists: true
		}
		frozen:                     true
	}
	return sf_lo, &binder.BoundFile{
		symbol_count: hdr_symbol_count
	}
}

@[direct_array_access; noinline]
fn remap_v6_pool_fallback(mut words []u32, dyn_ident_word_offsets UnalignedBytesView, pre_ident_word_offsets UnalignedBytesView, snap_pre u32, dyn_remap []mem.AtomId, pre_remap []mem.AtomId) {
	for di in 0 .. dyn_ident_word_offsets.len {
		w_idx := dyn_ident_word_offsets.u32_at(di)
		words[w_idx] = u32(remap_snap_atom(words[w_idx], snap_pre, dyn_remap, pre_remap,
			false))
	}
	if pre_ident_word_offsets.len > 0 && snap_pre > 0 {
		for pi in 0 .. pre_ident_word_offsets.len {
			w_idx := pre_ident_word_offsets.u32_at(pi)
			words[w_idx] = u32(remap_snap_atom(words[w_idx], snap_pre, dyn_remap, pre_remap,
				false))
		}
	}
}

@[noinline]
fn read_v6_sf_tail(mut r BinReader, file_id mem.FileId, file_name string, skip_flows bool) !([]ast.CommentDirective, []ast.Pragma, bool, ast.CheckJsDirective, []diag.Diagnostic) {
	cdn := int(r.u32()!)
	mut comment_directives := if !skip_flows && cdn > 0 {
		[]ast.CommentDirective{cap: cdn}
	} else {
		[]ast.CommentDirective{}
	}
	if skip_flows {
		r.need(cdn * 9)!
		r.pos += cdn * 9
	} else {
		for _ in 0 .. cdn {
			comment_directives << ast.CommentDirective{
				loc:  ast.TextRange{
					pos: r.i32()!
					end: r.i32()!
				}
				kind: unsafe { ast.CommentDirectiveKind(r.u8()!) }
			}
		}
	}
	prn := int(r.u32()!)
	mut pragmas := if !skip_flows && prn > 0 {
		[]ast.Pragma{cap: prn}
	} else {
		[]ast.Pragma{}
	}
	if skip_flows {
		for _ in 0 .. prn {
			r.skip_str()!
			r.need(10)!
			r.pos += 10
			pan := int(r.u32()!)
			for _ in 0 .. pan {
				r.skip_str()!
				r.skip_str()!
				r.need(8)!
				r.pos += 8
			}
		}
	} else {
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
	parse_diagnostics := r.diags_with_file(file_id, file_name)!
	return comment_directives, pragmas, has_check_js, check_js, parse_diagnostics
}

@[noinline]
fn instantiate_klib_v6_bound_file(mut r BinReader, data []u8, sf &ast.SourceFileData, file_id mem.FileId, file_name string, eff_atoms &mem.AtomTable, snap_pre u32, dyn_remap []mem.AtomId, pre_remap []mem.AtomId, fast_preseed bool, skip_flows bool) !&binder.BoundFile {
	sym_n := int(r.u32()!)
	snap_syms_view := r.pod_bytes_view(sym_n, int(sizeof(SnapSymbolData)))!

	flat_decls := r.u32_bytes_view_len()!
	tbl_lens := r.u32_bytes_view_len()!
	tbl_keys := r.u32_bytes_view_len()!
	tbl_vals := r.u32_bytes_view_len()!
	sym_tables := populate_symbol_tables_unmanaged(tbl_lens, tbl_keys, tbl_vals, snap_pre,
		dyn_remap, pre_remap, fast_preseed)

	mut pair_counts := [11]u32{}
	for g in 0 .. 11 {
		pair_counts[g] = r.u32()!
	}
	pf_n := int(r.u32()!)
	pairs_view := r.pod_bytes_view(pf_n, int(sizeof(SnapshotPair)))!

	fl_n := int(r.u32()!)
	fl_view := r.pod_bytes_view(fl_n, int(sizeof(SnapFlowNode)))!
	flows_view := if !skip_flows && fl_n > 0 { fl_view } else { UnalignedBytesView{} }

	mut flat_ants := UnalignedBytesView{}
	mut flat_reds := UnalignedBytesView{}
	if skip_flows {
		ants_n := int(r.u32()!)
		r.need(ants_n * 4)!
		r.pos += ants_n * 4
		reds_n := int(r.u32()!)
		r.need(reds_n * 4)!
		r.pos += reds_n * 4
	} else {
		flat_ants = r.u32_bytes_view_len()!
		flat_reds = r.u32_bytes_view_len()!
	}
	bind_diagnostics := r.diags_with_file(file_id, file_name)!
	bf_symbol := r.u32()!
	bf_locals := binder.SymbolTableId(r.u32()!)
	bf_global_exports := binder.SymbolTableId(r.u32()!)

	am_info_n := int(r.u32()!)
	mut ambient_modules := if am_info_n > 0 {
		[]binder.AmbientModuleInfo{cap: am_info_n}
	} else {
		[]binder.AmbientModuleInfo{}
	}
	for _ in 0 .. am_info_n {
		ambient_modules << binder.AmbientModuleInfo{
			name:   r.read_str()!
			node:   r.u32()!
			symbol: r.u32()!
		}
	}
	pam_n := int(r.u32()!)
	mut pattern_ambient_modules := if pam_n > 0 {
		[]binder.PatternAmbientModule{cap: pam_n}
	} else {
		[]binder.PatternAmbientModule{}
	}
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
	jt_bytes := jt_n * int(sizeof(binder.JSDocThrowsInfo))
	r.need(jt_bytes)!
	mut js_doc_throws := []binder.JSDocThrowsInfo{}
	if !skip_flows && jt_bytes > 0 {
		jt_ptr := unsafe { malloc_noscan(jt_bytes) }
		unsafe {
			C.memcpy(jt_ptr, &data[r.pos], uint(jt_bytes))
		}
		jt_arr := unsafe {
			array{
				data:         jt_ptr
				len:          jt_n
				cap:          jt_n
				element_size: int(sizeof(binder.JSDocThrowsInfo))
			}
		}
		js_doc_throws = *unsafe { &[]binder.JSDocThrowsInfo(&jt_arr) }
	}
	r.pos += jt_bytes
	bf_ext_mod_indicator := r.u32()!
	bf_cjs_mod_indicator := r.u32()!
	has_expando_assignments := r.bool()!

	asgn_n := int(r.u32()!)
	asgn_bytes := asgn_n * int(sizeof(binder.AssignmentInfo))
	r.need(asgn_bytes)!
	mut assignments := []binder.AssignmentInfo{}
	if !skip_flows && asgn_bytes > 0 {
		asgn_ptr := unsafe { malloc_noscan(asgn_bytes) }
		unsafe {
			C.memcpy(asgn_ptr, &data[r.pos], uint(asgn_bytes))
		}
		asgn_arr := unsafe {
			array{
				data:         asgn_ptr
				len:          asgn_n
				cap:          asgn_n
				element_size: int(sizeof(binder.AssignmentInfo))
			}
		}
		assignments = *unsafe { &[]binder.AssignmentInfo(&asgn_arr) }
	}
	r.pos += asgn_bytes
	mut private_name_classes := []mem.NodeId{}
	if skip_flows {
		pnc_n := int(r.u32()!)
		r.need(pnc_n * 4)!
		r.pos += pnc_n * 4
	} else {
		private_name_classes = r.u32_arr()!
	}
	symbol_count := r.u32()!
	flow_count := r.u32()!
	unreachable_flow := r.u32()!

	return build_bound_file_from_parts(sf, eff_atoms, snap_pre, dyn_remap, pre_remap,
		fast_preseed, snap_syms_view, flat_decls, &sym_tables, &pair_counts, pairs_view,
		flows_view, flat_ants, flat_reds, bind_diagnostics, bf_symbol, bf_locals, bf_global_exports,
		ambient_modules, pattern_ambient_modules, bf_module_augmentations, module_export_symbols,
		js_doc_throws, bf_ext_mod_indicator, bf_cjs_mod_indicator, has_expando_assignments,
		assignments, private_name_classes, symbol_count, flow_count, unreachable_flow,
		skip_flows)
}

@[direct_array_access; noinline]
fn instantiate_klib_v6_direct_ex_buf(data []u8, file_name string, path string, text string, atoms &mem.AtomTable, file_id mem.FileId, want_hash bool, skip_flows bool, list_only bool, mut dyn_remap_buf []mem.AtomId) !(&ast.SourceFileData, &binder.BoundFile, string, u32) {
	mut r := BinReader{
		data: data
	}
	r.need(12)!
	if data[0] != klib_magic[0] || data[1] != klib_magic[1] || data[2] != klib_magic[2]
		|| data[3] != klib_magic[3] {
		return error('klib: bad magic')
	}
	r.pos = 4
	ver := r.u32()!
	if ver != klib_version {
		return error('klib: unsupported version ${ver}')
	}
	tag := r.u32()!
	if tag != klib_endian_tag {
		return error('klib: endian mismatch')
	}
	_ = r.i32()! // target
	_ = r.u64()! // src_size
	_ = r.u64()! // src_mtime_sec
	_ = r.u64()! // src_mtime_ns
	hdr_text_len := r.u64()!
	_ = r.u64()! // hash0
	_ = r.u64()! // hash1
	snap_pre := r.u32()!
	content_hash := if want_hash {
		r.read_str()!
	} else {
		r.skip_str()!
		''
	}
	r.skip_str()! // lib_name

	// v7 fast prefix metadata (allows O(1) 4KB pread without mmap/skip on list_only & noCheck)
	sf_root := mem.NodeId(r.u32()!)
	script_kind := unsafe { ast.ScriptKind(r.i32()!) }
	language_variant := unsafe { ast.LanguageVariant(r.u8()!) }
	is_declaration_file := r.bool()!
	node_count := r.i32()!
	identifier_count := r.i32()!
	hdr_symbol_count := r.u32()!
	hdr_line_count := r.u32()!
	external_module_indicator := r.u32()!
	common_js_module_indicator := r.u32()!
	referenced_files := r.file_refs()!
	type_reference_directives := r.file_refs()!
	lib_directives := r.file_refs()!
	imports := r.u32_arr()!

	mut eff_atoms := if isnil(atoms) { mem.new_preseeded_atom_table() } else { unsafe { atoms } }
	if list_only {
		if imports.len > 0 {
			return error('klib: list_only requires tree for imports')
		}
		sf_lo, bf_lo := instantiate_klib_v6_list_only_sf(file_name, path, text, file_id,
			eff_atoms, sf_root, script_kind, language_variant, is_declaration_file, external_module_indicator,
			common_js_module_indicator, node_count, identifier_count, referenced_files,
			type_reference_directives, lib_directives, imports, hdr_text_len, hdr_symbol_count)
		return sf_lo, bf_lo, content_hash, hdr_line_count
	}

	// Direct zero-copy view into mmap dynamic atom string blob + precomputed hashes
	str_count := int(r.u32()!)
	offs_slice := r.pod_bytes_view(str_count + 1, 4)!
	hashes_slice := r.pod_bytes_view(str_count, 4)!
	blob_len := int(r.u32()!)
	r.need(blob_len)!
	blob_off := r.pos
	r.pos += blob_len

	fast_preseed := snap_pre == 0 || (eff_atoms.is_preseeded()
		&& snap_pre == u32(eff_atoms.preseeded_atom_count()))
	mut pre_remap := if !fast_preseed && snap_pre > 0 {
		build_preseed_fallback_remap(snap_pre, eff_atoms)
	} else {
		[]mem.AtomId{}
	}
	defer {
		if pre_remap.cap > 0 {
			mem.free_unmanaged_array(mut pre_remap)
		}
	}
	mut dyn_remap := []mem.AtomId{}
	if str_count > 0 {
		if dyn_remap_buf.cap < str_count {
			if dyn_remap_buf.cap > 0 {
				mem.free_unmanaged_array(mut dyn_remap_buf)
			}
			new_cap := if str_count < 256 { 256 } else { str_count }
			dyn_remap_buf = make_unmanaged_array_raw[mem.AtomId](new_cap, str_count)
		} else {
			unsafe {
				dyn_remap_buf.len = str_count
			}
		}
		dyn_remap = unsafe { dyn_remap_buf }
		blob_ptr := unsafe { &u8(&data[blob_off]) }
		for i in 0 .. str_count {
			s0 := offs_slice.u32_at(i)
			s1 := offs_slice.u32_at(i + 1)
			slen := int(s1 - s0)
			if slen > 0 {
				unsafe {
					dyn_remap[i] = eff_atoms.intern_ptr_with_hash(blob_ptr + s0, slen, hashes_slice.u32_at(i))
				}
			} else {
				dyn_remap[i] = mem.empty_atom_id
			}
		}
	}

	dyn_ident_word_offsets := r.u32_bytes_view_len()!
	pre_ident_word_offsets := r.u32_bytes_view_len()!
	pool_words_view := r.u32_bytes_view_len()!
	mut words := if !list_only && pool_words_view.len > 0 {
		make_unmanaged_array_raw[u32](pool_words_view.len, pool_words_view.len)
	} else if !list_only {
		mem.make_unmanaged_array[u32](16, mem.node_header_words)
	} else {
		[]u32{}
	}
	if !list_only && pool_words_view.len > 0 {
		unsafe {
			C.memcpy(words.data, pool_words_view.ptr, uint(pool_words_view.len) * 4)
		}
		if fast_preseed {
			for di in 0 .. dyn_ident_word_offsets.len {
				w_idx := dyn_ident_word_offsets.u32_at(di)
				d_idx := words[w_idx] - snap_pre - 1
				if d_idx < u32(dyn_remap.len) {
					words[w_idx] = u32(dyn_remap[d_idx])
				}
			}
		} else {
			remap_v6_pool_fallback(mut words, dyn_ident_word_offsets, pre_ident_word_offsets,
				snap_pre, dyn_remap, pre_remap)
		}
	}
	pool_count := r.u32()!
	next_id := r.u32()!

	lmn := int(r.u32()!)
	lm_bytes := lmn * int(sizeof(ast.NodeListMeta))
	r.need(lm_bytes)!
	mut lmetas := []ast.NodeListMeta{}
	if !list_only {
		lmetas = if lmn > 0 {
			make_unmanaged_array_raw[ast.NodeListMeta](lmn, lmn)
		} else {
			mem.make_unmanaged_array[ast.NodeListMeta](0, 0)
		}
		if lm_bytes > 0 {
			unsafe {
				C.memcpy(lmetas.data, &data[r.pos], uint(lm_bytes))
			}
		}
	}
	r.pos += lm_bytes

	ln_view := r.u32_bytes_view_len()!
	mut lnodes := []mem.NodeId{}
	if !list_only {
		lnodes = if ln_view.len > 0 {
			make_unmanaged_array_raw[mem.NodeId](ln_view.len, ln_view.len)
		} else {
			mem.make_unmanaged_array[mem.NodeId](0, 0)
		}
		if ln_view.len > 0 {
			unsafe {
				C.memcpy(lnodes.data, ln_view.ptr, uint(ln_view.len) * 4)
			}
		}
	}

	tn := int(r.u32()!)
	mut texts := if tn > 0 { []string{cap: tn} } else { []string{} }
	for _ in 0 .. tn {
		texts << r.read_str()!
	}

	line_starts := r.i32_arr()!
	line_is_ascii := r.bool()!
	has_decorated_parameter := r.bool()!
	has_enum_declaration := r.bool()!
	export_statements := r.i32()!
	has_arguments_identifier := r.bool()!

	idents_n := int(r.u32()!)
	r.need(idents_n * 4)!
	r.pos += idents_n * 4

	adn := int(r.u32()!)
	mut amd_deps := if adn > 0 { []string{cap: adn} } else { []string{} }
	for _ in 0 .. adn {
		amd_deps << r.read_str()!
	}
	module_augmentations := r.u32_arr()!
	amn := int(r.u32()!)
	mut ambient_module_names := if amn > 0 { []string{cap: amn} } else { []string{} }
	for _ in 0 .. amn {
		ambient_module_names << r.read_str()!
	}
	comment_directives, pragmas, has_check_js, check_js, parse_diagnostics := read_v6_sf_tail(mut r,
		file_id, file_name, skip_flows)!

	mut sf := &ast.SourceFileData{
		file_id:                    file_id
		file_name:                  file_name
		path:                       path
		text:                       text
		line_map:                   diag.LineMap{
			line_starts: line_starts
			is_ascii:    line_is_ascii
		}
		line_starts:                line_starts
		root:                       sf_root
		script_kind:                script_kind
		language_variant:           language_variant
		parse_diagnostics:          parse_diagnostics
		identifiers:                []mem.AtomId{}
		referenced_files:           referenced_files
		type_reference_directives:  type_reference_directives
		lib_directives:             lib_directives
		amd_dependencies:           amd_deps
		imports:                    imports
		module_augmentations:       module_augmentations
		ambient_module_names:       ambient_module_names
		comment_directives:         comment_directives
		pragmas:                    pragmas
		check_js_directive:         if has_check_js {
			check_js
		} else {
			?ast.CheckJsDirective(none)
		}
		is_declaration_file:        is_declaration_file
		external_module_indicator:  external_module_indicator
		common_js_module_indicator: common_js_module_indicator
		node_count:                 node_count
		identifier_count:           identifier_count
		has_decorated_parameter:    has_decorated_parameter
		has_enum_declaration:       has_enum_declaration
		export_statements:          export_statements
		has_arguments_identifier:   has_arguments_identifier
		text_len_cached:            u32(hdr_text_len)
		jsdoc_cache:                ast.empty_jsdoc_cache
		tree:                       ast.AstTree{
			pool:            mem.NodeSlabPool{
				words:     words
				count:     pool_count
				unmanaged: true
			}
			list_metas:      lmetas
			list_nodes:      lnodes
			texts:           texts
			atoms:           eff_atoms
			next_id:         next_id
			frozen:          true
			unmanaged_lists: true
		}
		frozen:                     true
	}

	bf := instantiate_klib_v6_bound_file(mut r, data, sf, file_id, file_name, eff_atoms,
		snap_pre, dyn_remap, pre_remap, fast_preseed, skip_flows)!

	return sf, bf, content_hash, hdr_line_count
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

fn (mut w BinWriter) pod_bytes(ptr voidptr, n_bytes int) {
	if n_bytes > 0 {
		old := w.buf.len
		unsafe {
			w.buf.grow_len(n_bytes)
			C.memcpy(&w.buf[old], ptr, n_bytes)
		}
	}
}

fn (mut w BinWriter) u32_arr(arr []u32) {
	w.u32(u32(arr.len))
	if arr.len > 0 {
		w.pod_bytes(arr.data, arr.len * 4)
	}
}

fn (mut w BinWriter) i32_arr(arr []i32) {
	w.u32(u32(arr.len))
	if arr.len > 0 {
		w.pod_bytes(arr.data, arr.len * 4)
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

// encode_lib_snapshot serializes a LibSnapshot into `.klib` v6 POD binary format.
pub fn encode_lib_snapshot(s &LibSnapshot) []u8 {
	mut w := BinWriter{
		buf: []u8{cap: 65536}
	}
	for b in klib_magic {
		w.u8(b)
	}
	w.u32(klib_version)
	w.u32(klib_endian_tag)
	w.i32(s.target)
	w.u64(s.src_size)
	w.u64(u64(s.src_mtime_sec))
	w.u64(u64(s.src_mtime_ns))
	w.u64(s.text_len)
	w.u64(s.hash0)
	w.u64(s.hash1)
	w.u32(s.preseeded_count)
	w.write_str(s.content_hash)
	w.write_str(s.lib_name)

	w.u32(s.sf_root)
	w.i32(int(s.script_kind))
	w.u8(u8(s.language_variant))
	w.bool(s.is_declaration_file)
	w.i32(s.node_count)
	w.i32(s.identifier_count)
	w.u32(s.symbol_count)
	w.u32(u32(s.line_starts.len))
	w.u32(s.external_module_indicator)
	w.u32(s.common_js_module_indicator)
	w.file_refs(s.referenced_files)
	w.file_refs(s.type_reference_directives)
	w.file_refs(s.lib_directives)
	w.u32_arr(s.imports)

	w.u32(s.str_count)
	w.pod_bytes(s.str_offs.data, (int(s.str_count) + 1) * 4)
	w.pod_bytes(s.str_hashes.data, int(s.str_count) * 4)
	w.u32(u32(s.str_blob.len))
	if s.str_blob.len > 0 {
		w.pod_bytes(s.str_blob.data, s.str_blob.len)
	}

	w.u32_arr(s.ident_word_offsets)
	w.u32_arr(s.pre_ident_word_offsets)
	w.u32_arr(s.pool_words)
	w.u32(s.pool_count)
	w.u32(s.next_id)

	w.u32(u32(s.list_metas.len))
	if s.list_metas.len > 0 {
		w.pod_bytes(s.list_metas.data, s.list_metas.len * int(sizeof(ast.NodeListMeta)))
	}
	w.u32_arr(s.list_nodes)
	w.u32(u32(s.texts.len))
	for t in s.texts {
		w.write_str(t)
	}

	w.i32_arr(s.line_starts)
	w.bool(s.line_is_ascii)
	w.bool(s.has_decorated_parameter)
	w.bool(s.has_enum_declaration)
	w.i32(s.export_statements)
	w.bool(s.has_arguments_identifier)
	w.u32_arr(s.identifiers)
	w.u32(u32(s.amd_dependencies.len))
	for ad in s.amd_dependencies {
		w.write_str(ad)
	}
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

	// BoundFile POD blocks
	w.u32(u32(s.symbols.len))
	if s.symbols.len > 0 {
		w.pod_bytes(s.symbols.data, s.symbols.len * int(sizeof(SnapSymbolData)))
	}
	w.u32_arr(s.flat_decls)
	w.u32_arr(s.tbl_lens)
	w.u32_arr(s.tbl_keys)
	w.u32_arr(s.tbl_vals)

	for g in 0 .. 11 {
		w.u32(s.pair_counts[g])
	}
	w.u32(u32(s.pairs_flat.len))
	if s.pairs_flat.len > 0 {
		w.pod_bytes(s.pairs_flat.data, s.pairs_flat.len * int(sizeof(SnapshotPair)))
	}

	w.u32(u32(s.flows.len))
	if s.flows.len > 0 {
		w.pod_bytes(s.flows.data, s.flows.len * int(sizeof(SnapFlowNode)))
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
	if s.js_doc_throws.len > 0 {
		w.pod_bytes(s.js_doc_throws.data, s.js_doc_throws.len * int(sizeof(binder.JSDocThrowsInfo)))
	}
	w.u32(s.bf_ext_mod_indicator)
	w.u32(s.bf_cjs_mod_indicator)
	w.bool(s.has_expando_assignments)
	w.u32(u32(s.assignments.len))
	if s.assignments.len > 0 {
		w.pod_bytes(s.assignments.data, s.assignments.len * int(sizeof(binder.AssignmentInfo)))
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

@[inline]
fn (mut r BinReader) need(n int) ! {
	if n < 0 || r.pos + n > r.data.len {
		return error('klib: truncated snapshot')
	}
}

@[inline]
fn (mut r BinReader) u8() !u8 {
	r.need(1)!
	v := r.data[r.pos]
	r.pos++
	return v
}

@[inline]
fn (mut r BinReader) bool() !bool {
	return r.u8()! != 0
}

@[inline]
fn (mut r BinReader) u16() !u16 {
	r.need(2)!
	v := u16(r.data[r.pos]) | (u16(r.data[r.pos + 1]) << 8)
	r.pos += 2
	return v
}

@[inline]
fn (mut r BinReader) u32() !u32 {
	r.need(4)!
	v := u32(r.data[r.pos]) | (u32(r.data[r.pos + 1]) << 8) | (u32(r.data[r.pos + 2]) << 16) | (u32(r.data[r.pos + 3]) << 24)
	r.pos += 4
	return v
}

@[inline]
fn (mut r BinReader) i32() !i32 {
	return i32(r.u32()!)
}

@[inline]
fn (mut r BinReader) u64() !u64 {
	lo := u64(r.u32()!)
	hi := u64(r.u32()!)
	return lo | (hi << 32)
}

fn (mut r BinReader) skip_str() ! {
	n := int(r.u32()!)
	r.need(n)!
	r.pos += n
}

@[direct_array_access]
fn (mut r BinReader) read_str() !string {
	n := int(r.u32()!)
	r.need(n)!
	if n == 0 {
		return ''
	}
	unsafe {
		buf := malloc_noscan(n + 1)
		src := &r.data[r.pos]
		if n <= 24 {
			for i in 0 .. n {
				buf[i] = src[i]
			}
		} else {
			C.memcpy(buf, src, n)
		}
		buf[n] = 0
		r.pos += n
		return tos(buf, n)
	}
}

fn (mut r BinReader) pod_bytes_view(n int, elem_size int) !UnalignedBytesView {
	if n < 0 {
		return error('klib: negative length')
	}
	bytes := n * elem_size
	r.need(bytes)!
	if n == 0 {
		return UnalignedBytesView{}
	}
	ptr := unsafe { &r.data[r.pos] }
	r.pos += bytes
	return UnalignedBytesView{
		ptr: ptr
		len: n
	}
}

fn (mut r BinReader) u32_bytes_view_len() !UnalignedBytesView {
	n := int(r.u32()!)
	return r.pod_bytes_view(n, 4)!
}

fn (mut r BinReader) u32_arr() ![]u32 {
	n := int(r.u32()!)
	if n < 0 {
		return error('klib: negative length')
	}
	if n == 0 {
		return []u32{}
	}
	r.need(n * 4)!
	ptr := unsafe { malloc_noscan(n * 4) }
	unsafe {
		C.memcpy(ptr, &r.data[r.pos], uint(n) * 4)
	}
	r.pos += n * 4
	arr := unsafe {
		array{
			data:         ptr
			len:          n
			cap:          n
			element_size: 4
		}
	}
	return *unsafe { &[]u32(&arr) }
}

fn (mut r BinReader) i32_arr() ![]i32 {
	n := int(r.u32()!)
	if n < 0 {
		return error('klib: negative length')
	}
	if n == 0 {
		return []i32{}
	}
	r.need(n * 4)!
	ptr := unsafe { malloc_noscan(n * 4) }
	unsafe {
		C.memcpy(ptr, &r.data[r.pos], uint(n) * 4)
	}
	r.pos += n * 4
	arr := unsafe {
		array{
			data:         ptr
			len:          n
			cap:          n
			element_size: 4
		}
	}
	return *unsafe { &[]i32(&arr) }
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

fn (mut r BinReader) diags_with_file(file_id mem.FileId, file_name string) ![]diag.Diagnostic {
	n := int(r.u32()!)
	if n == 0 {
		return []diag.Diagnostic{}
	}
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
			file_id:      file_id
			file_name:    file_name.clone()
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

// decode_lib_snapshot deserializes a `.klib` v4 POD binary buffer into a LibSnapshot.
pub fn decode_lib_snapshot(data []u8) !&LibSnapshot {
	mut r := BinReader{
		data: data
	}
	r.need(12)!
	if data[0] != klib_magic[0] || data[1] != klib_magic[1] || data[2] != klib_magic[2]
		|| data[3] != klib_magic[3] {
		return error('klib: bad magic')
	}
	r.pos = 4
	ver := r.u32()!
	if ver != klib_version {
		return error('klib: unsupported version ${ver}')
	}
	tag := r.u32()!
	if tag != klib_endian_tag {
		return error('klib: endian mismatch')
	}
	target := r.i32()!
	src_size := r.u64()!
	src_mtime_sec := i64(r.u64()!)
	src_mtime_ns := i64(r.u64()!)
	text_len := r.u64()!
	hash0 := r.u64()!
	hash1 := r.u64()!
	preseeded_count := r.u32()!
	content_hash := r.read_str()!
	lib_name := r.read_str()!

	sf_root := mem.NodeId(r.u32()!)
	script_kind := unsafe { ast.ScriptKind(r.i32()!) }
	language_variant := unsafe { ast.LanguageVariant(r.u8()!) }
	is_declaration_file := r.bool()!
	node_count := r.i32()!
	identifier_count := r.i32()!
	_ = r.u32()! // symbol_count
	_ = r.u32()! // line_count
	external_module_indicator := r.u32()!
	common_js_module_indicator := r.u32()!
	referenced_files := r.file_refs()!
	type_reference_directives := r.file_refs()!
	lib_directives := r.file_refs()!
	imports := r.u32_arr()!

	str_count := r.u32()!
	sc := int(str_count)
	r.need((sc + 1) * 4)!
	mut str_offs := []u32{len: sc + 1}
	unsafe {
		C.memcpy(str_offs.data, &data[r.pos], uint(sc + 1) * 4)
	}
	r.pos += (sc + 1) * 4

	r.need(sc * 4)!
	mut str_hashes := []u32{len: sc}
	if sc > 0 {
		unsafe {
			C.memcpy(str_hashes.data, &data[r.pos], uint(sc) * 4)
		}
		r.pos += sc * 4
	}
	blob_len := int(r.u32()!)
	r.need(blob_len)!
	mut str_blob := []u8{len: blob_len}
	if blob_len > 0 {
		unsafe {
			C.memcpy(str_blob.data, &data[r.pos], uint(blob_len))
		}
		r.pos += blob_len
	}

	ident_word_offsets := r.u32_arr()!
	pre_ident_word_offsets := r.u32_arr()!
	pool_words := r.u32_arr()!
	pool_count := r.u32()!
	next_id := r.u32()!

	lmn := int(r.u32()!)
	lm_bytes := lmn * int(sizeof(ast.NodeListMeta))
	r.need(lm_bytes)!
	mut list_metas := []ast.NodeListMeta{len: lmn}
	if lm_bytes > 0 {
		unsafe {
			C.memcpy(list_metas.data, &data[r.pos], uint(lm_bytes))
		}
		r.pos += lm_bytes
	}
	list_nodes := r.u32_arr()!
	tn := int(r.u32()!)
	mut texts := []string{cap: tn}
	for _ in 0 .. tn {
		texts << r.read_str()!
	}

	line_starts := r.i32_arr()!
	line_is_ascii := r.bool()!
	has_decorated_parameter := r.bool()!
	has_enum_declaration := r.bool()!
	export_statements := r.i32()!
	has_arguments_identifier := r.bool()!
	identifiers := r.u32_arr()!
	adn := int(r.u32()!)
	mut amd_deps := []string{cap: adn}
	for _ in 0 .. adn {
		amd_deps << r.read_str()!
	}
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
	parse_diagnostics := r.diags_with_file(mem.FileId(0), '')!

	sym_n := int(r.u32()!)
	sym_bytes := sym_n * int(sizeof(SnapSymbolData))
	r.need(sym_bytes)!
	mut symbols := []SnapSymbolData{len: sym_n}
	if sym_bytes > 0 {
		unsafe {
			C.memcpy(symbols.data, &data[r.pos], uint(sym_bytes))
		}
		r.pos += sym_bytes
	}
	flat_decls := r.u32_arr()!
	tbl_lens := r.u32_arr()!
	tbl_keys := r.u32_arr()!
	tbl_vals := r.u32_arr()!

	mut pair_counts := [11]u32{}
	for g in 0 .. 11 {
		pair_counts[g] = r.u32()!
	}
	pf_n := int(r.u32()!)
	pf_bytes := pf_n * int(sizeof(SnapshotPair))
	r.need(pf_bytes)!
	mut pairs_flat := []SnapshotPair{len: pf_n}
	if pf_bytes > 0 {
		unsafe {
			C.memcpy(pairs_flat.data, &data[r.pos], uint(pf_bytes))
		}
		r.pos += pf_bytes
	}

	fl_n := int(r.u32()!)
	fl_bytes := fl_n * int(sizeof(SnapFlowNode))
	r.need(fl_bytes)!
	mut flows := []SnapFlowNode{len: fl_n}
	if fl_bytes > 0 {
		unsafe {
			C.memcpy(flows.data, &data[r.pos], uint(fl_bytes))
		}
		r.pos += fl_bytes
	}
	flat_ants := r.u32_arr()!
	flat_reds := r.u32_arr()!
	bind_diagnostics := r.diags_with_file(mem.FileId(0), '')!
	bf_symbol := r.u32()!
	bf_locals := binder.SymbolTableId(r.u32()!)
	bf_global_exports := binder.SymbolTableId(r.u32()!)

	am_info_n := int(r.u32()!)
	mut ambient_modules := if am_info_n > 0 {
		[]binder.AmbientModuleInfo{cap: am_info_n}
	} else {
		[]binder.AmbientModuleInfo{}
	}
	for _ in 0 .. am_info_n {
		ambient_modules << binder.AmbientModuleInfo{
			name:   r.read_str()!
			node:   r.u32()!
			symbol: r.u32()!
		}
	}
	pam_n := int(r.u32()!)
	mut pattern_ambient_modules := if pam_n > 0 {
		[]binder.PatternAmbientModule{cap: pam_n}
	} else {
		[]binder.PatternAmbientModule{}
	}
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
	jt_bytes := jt_n * int(sizeof(binder.JSDocThrowsInfo))
	r.need(jt_bytes)!
	mut js_doc_throws := []binder.JSDocThrowsInfo{}
	if jt_bytes > 0 {
		jt_ptr := unsafe { malloc_noscan(jt_bytes) }
		unsafe {
			C.memcpy(jt_ptr, &data[r.pos], uint(jt_bytes))
		}
		jt_arr := unsafe {
			array{
				data:         jt_ptr
				len:          jt_n
				cap:          jt_n
				element_size: int(sizeof(binder.JSDocThrowsInfo))
			}
		}
		js_doc_throws = *unsafe { &[]binder.JSDocThrowsInfo(&jt_arr) }
	}
	r.pos += jt_bytes
	bf_ext_mod_indicator := r.u32()!
	bf_cjs_mod_indicator := r.u32()!
	has_expando_assignments := r.bool()!

	asgn_n := int(r.u32()!)
	asgn_bytes := asgn_n * int(sizeof(binder.AssignmentInfo))
	r.need(asgn_bytes)!
	mut assignments := []binder.AssignmentInfo{}
	if asgn_bytes > 0 {
		asgn_ptr := unsafe { malloc_noscan(asgn_bytes) }
		unsafe {
			C.memcpy(asgn_ptr, &data[r.pos], uint(asgn_bytes))
		}
		asgn_arr := unsafe {
			array{
				data:         asgn_ptr
				len:          asgn_n
				cap:          asgn_n
				element_size: int(sizeof(binder.AssignmentInfo))
			}
		}
		assignments = *unsafe { &[]binder.AssignmentInfo(&asgn_arr) }
	}
	r.pos += asgn_bytes
	private_name_classes := r.u32_arr()!
	symbol_count := r.u32()!
	flow_count := r.u32()!
	unreachable_flow := r.u32()!

	return &LibSnapshot{
		lib_name:                   lib_name
		target:                     target
		src_size:                   src_size
		src_mtime_sec:              src_mtime_sec
		src_mtime_ns:               src_mtime_ns
		text_len:                   text_len
		hash0:                      hash0
		hash1:                      hash1
		preseeded_count:            preseeded_count
		content_hash:               content_hash
		str_count:                  str_count
		str_offs:                   str_offs
		str_hashes:                 str_hashes
		str_blob:                   str_blob
		ident_word_offsets:         ident_word_offsets
		pre_ident_word_offsets:     pre_ident_word_offsets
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
		tbl_lens:                   tbl_lens
		tbl_keys:                   tbl_keys
		tbl_vals:                   tbl_vals
		pair_counts:                pair_counts
		pairs_flat:                 pairs_flat
		flows:                      flows
		flat_antecedents:           flat_ants
		flat_reduce_antecedents:    flat_reds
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
