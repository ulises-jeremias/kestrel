module module

import diag
import fs
import mem
import strings
import sync
import sync.stdatomic

pub struct TraceEntry {
pub:
	code u32
	args []string
}

pub fn (t &TraceEntry) format() string {
	d := diag.new_diagnostic_by_code(0, '', 0, 0, t.code, ...t.args)
	return d.message
}

pub struct PackageId {
pub mut:
	name              string
	sub_module_name   string
	version           string
	peer_dependencies string
}

pub fn (p &PackageId) package_name() string {
	if p.sub_module_name != '' {
		return p.name + '/' + p.sub_module_name
	}
	return p.name
}

pub fn (p &PackageId) str() string {
	if p.name == '' {
		return ''
	}
	pn := p.package_name()
	if p.peer_dependencies == '' {
		return pn + '@' + p.version
	}
	return pn + '@' + p.version + p.peer_dependencies
}

pub struct ResolvedModule {
pub mut:
	resolution_diagnostics      []diag.Diagnostic
	resolved_file_name          string
	original_path               string
	extension                   string
	resolved_using_ts_extension bool
	resolved_using_extra_ext    bool
	package_id                  PackageId
	is_external_library_import  bool
	alternate_result            string
}

pub fn (r &ResolvedModule) is_resolved() bool {
	return r.resolved_file_name != ''
}

pub struct ResolvedTypeReferenceDirective {
pub mut:
	resolution_diagnostics     []diag.Diagnostic
	primary                    bool
	resolved_file_name         string
	original_path              string
	package_id                 PackageId
	is_external_library_import bool
}

pub fn (r &ResolvedTypeReferenceDirective) is_resolved() bool {
	return r.resolved_file_name != ''
}

pub struct ResolvedProjectRef {
pub:
	config_name      string
	compiler_options CompilerOptions
}

// ============================================================================
// Pattern Matching (tsconfig paths & package.json typesVersions / exports)
// ============================================================================

pub struct Pattern {
pub:
	text       string
	star_index int = -1
}

pub fn try_parse_pattern(pat string) Pattern {
	idx := pat.index('*') or {
		return Pattern{
			text:       pat
			star_index: -1
		}
	}
	if pat[idx + 1..].contains('*') {
		return Pattern{}
	}
	return Pattern{
		text:       pat
		star_index: idx
	}
}

pub fn (p &Pattern) is_valid() bool {
	return p.text != '' && (p.star_index == -1 || p.star_index < p.text.len)
}

pub fn (p &Pattern) matches(candidate string) bool {
	if !p.is_valid() {
		return false
	}
	if p.star_index == -1 {
		return p.text == candidate
	}
	return candidate.len >= p.text.len - 1 && candidate.starts_with(p.text[..p.star_index])
		&& candidate.ends_with(p.text[p.star_index + 1..])
}

pub fn (p &Pattern) matched_text(candidate string) string {
	if p.star_index == -1 {
		return ''
	}
	return candidate[p.star_index..candidate.len - p.text.len + p.star_index + 1]
}

pub struct ParsedPatterns {
pub mut:
	exact_set map[string]bool
	patterns  []Pattern
}

pub fn try_parse_patterns(mappings &OrderedPaths) ParsedPatterns {
	return try_parse_patterns_val(*mappings)
}

fn try_parse_patterns_val(mappings OrderedPaths) ParsedPatterns {
	mut exact_set := map[string]bool{}
	mut patterns := []Pattern{}
	for entry in mappings.entries {
		pat := try_parse_pattern(entry.pattern)
		if pat.is_valid() {
			if pat.star_index == -1 {
				exact_set[entry.pattern] = true
			} else {
				patterns << pat
			}
		}
	}
	return ParsedPatterns{
		exact_set: exact_set
		patterns:  patterns
	}
}

pub fn match_pattern_or_exact(pp &ParsedPatterns, candidate string) Pattern {
	return match_pattern_or_exact_val(*pp, candidate)
}

fn match_pattern_or_exact_val(pp ParsedPatterns, candidate string) Pattern {
	if candidate in pp.exact_set {
		return Pattern{
			text:       candidate
			star_index: -1
		}
	}
	mut best := Pattern{}
	mut longest_prefix := -1
	for pat in pp.patterns {
		if (pat.star_index == -1 || pat.star_index > longest_prefix) && pat.matches(candidate) {
			best = pat
			longest_prefix = pat.star_index
		}
	}
	return best
}

// ============================================================================
// Package Name & Path Utilities
// ============================================================================

pub fn is_applicable_versioned_types_key(key string) bool {
	if !key.starts_with('types@') {
		return false
	}
	range_ := try_parse_version_range(key['types@'.len..]) or { return false }
	return range_.test(get_ts_semver_version())
}

pub fn parse_node_module_from_path(resolved_path string, is_folder bool) string {
	path := if res_is_clean_abs_posix(resolved_path) {
		resolved_path
	} else {
		fs.normalize_path(resolved_path)
	}
	idx := path.last_index('/node_modules/') or { return '' }
	after_nm := idx + '/node_modules/'.len
	if after_nm >= path.len {
		return ''
	}
	mut after_pkg := move_to_next_dir_sep(path, after_nm, is_folder)
	if path[after_nm] == `@` {
		after_pkg = move_to_next_dir_sep(path, after_pkg, is_folder)
	}
	return path[..after_pkg]
}

fn move_to_next_dir_sep(path string, prev_idx int, is_folder bool) int {
	offset := prev_idx + 1
	if offset <= path.len {
		if rel := path[offset..].index('/') {
			return rel + offset
		}
	}
	if is_folder {
		return path.len
	}
	return prev_idx
}

@[direct_array_access; inline]
fn res_str_view(s string, start int, end int) string {
	if end <= start {
		return ''
	}
	return unsafe {
		string{
			str:    s.str + start
			len:    end - start
			is_lit: 1
		}
	}
}

@[direct_array_access; inline]
fn parse_package_name_view(module_name string) (string, string) {
	mut idx := res_index_u8(module_name, `/`)
	if module_name.len > 0 && module_name[0] == `@` && idx >= 0 {
		offset := idx + 1
		mut next_idx := -1
		for i in offset .. module_name.len {
			if module_name[i] == `/` {
				next_idx = i
				break
			}
		}
		idx = next_idx
	}
	if idx < 0 {
		return module_name, ''
	}
	return res_str_view(module_name, 0, idx), res_str_view(module_name, idx + 1, module_name.len)
}

@[direct_array_access; inline]
pub fn parse_package_name(module_name string) (string, string) {
	mut idx := res_index_u8(module_name, `/`)
	if module_name.len > 0 && module_name[0] == `@` && idx >= 0 {
		offset := idx + 1
		mut next_idx := -1
		for i in offset .. module_name.len {
			if module_name[i] == `/` {
				next_idx = i
				break
			}
		}
		idx = next_idx
	}
	if idx < 0 {
		return module_name, ''
	}
	return module_name[..idx], module_name[idx + 1..]
}

@[inline]
fn append_path_segment(dir string, seg string) string {
	if dir.len == 0 {
		return seg
	}
	if dir[dir.len - 1] == `/` || dir[dir.len - 1] == `\\` {
		return dir + seg
	}
	return dir + '/' + seg
}

@[inline]
fn res_heap_clone(s string) string {
	if s.len == 0 {
		return ''
	}
	unsafe {
		buf := malloc_noscan(s.len + 1)
		if isnil(buf) {
			return s
		}
		vmemcpy(buf, s.str, s.len)
		buf[s.len] = 0
		return tos(buf, s.len)
	}
}

@[direct_array_access; inline]
fn stack_join_segment_ptr(buf &u8, buf_cap int, dir string, seg string) (string, bool) {
	if dir.len == 0 {
		return '', false
	}
	need_slash := dir[dir.len - 1] != `/` && dir[dir.len - 1] != `\\`
	total := dir.len + if need_slash { 1 } else { 0 } + seg.len
	if total >= buf_cap {
		return '', false
	}
	unsafe {
		vmemcpy(buf, dir.str, dir.len)
		mut pos := dir.len
		if need_slash {
			buf[pos] = `/`
			pos++
		}
		if seg.len > 0 {
			vmemcpy(buf + pos, seg.str, seg.len)
			pos += seg.len
		}
		buf[pos] = 0
		return string{
			str:    buf
			len:    pos
			is_lit: 1
		}, true
	}
}

@[direct_array_access; inline]
fn stack_join_suffix_ptr(buf &u8, buf_cap int, prefix string, suffix string) (string, bool) {
	total := prefix.len + suffix.len
	if total == 0 || total >= buf_cap {
		return '', false
	}
	unsafe {
		if prefix.len > 0 {
			vmemcpy(buf, prefix.str, prefix.len)
		}
		if suffix.len > 0 {
			vmemcpy(buf + prefix.len, suffix.str, suffix.len)
		}
		buf[total] = 0
		return string{
			str:    buf
			len:    total
			is_lit: 1
		}, true
	}
}

@[direct_array_access; inline]
fn stack_splice_export_ptr(buf &u8, buf_cap int, pkg_dir string, tstr_rest string, subpath string, is_pattern bool) (string, bool) {
	if !res_is_clean_abs_posix(pkg_dir) || pkg_dir[pkg_dir.len - 1] == `/` {
		return '', false
	}
	if tstr_rest.contains('..') || tstr_rest.contains('//') || tstr_rest.contains('\\')
		|| tstr_rest == '.' || tstr_rest.starts_with('./') {
		return '', false
	}
	if subpath.contains('..') || subpath.contains('//') || subpath.contains('\\') {
		return '', false
	}
	mut star_idx := -1
	if is_pattern {
		for i in 0 .. tstr_rest.len {
			if tstr_rest[i] == `*` {
				if star_idx >= 0 {
					return '', false
				}
				star_idx = i
			}
		}
	}
	est_len := pkg_dir.len + 1 + tstr_rest.len + subpath.len
	if est_len >= buf_cap {
		return '', false
	}
	unsafe {
		vmemcpy(buf, pkg_dir.str, pkg_dir.len)
		mut pos := pkg_dir.len
		if tstr_rest.len > 0 || (subpath.len > 0 && !is_pattern) {
			buf[pos] = `/`
			pos++
		}
		if is_pattern && star_idx >= 0 {
			if star_idx > 0 {
				vmemcpy(buf + pos, tstr_rest.str, star_idx)
				pos += star_idx
			}
			if subpath.len > 0 {
				vmemcpy(buf + pos, subpath.str, subpath.len)
				pos += subpath.len
			}
			rem := tstr_rest.len - star_idx - 1
			if rem > 0 {
				vmemcpy(buf + pos, &tstr_rest.str[star_idx + 1], rem)
				pos += rem
			}
		} else {
			if tstr_rest.len > 0 {
				vmemcpy(buf + pos, tstr_rest.str, tstr_rest.len)
				pos += tstr_rest.len
			}
			if subpath.len > 0 {
				vmemcpy(buf + pos, subpath.str, subpath.len)
				pos += subpath.len
			}
		}
		for pos > 1 && buf[pos - 1] == `/` {
			pos--
		}
		buf[pos] = 0
		return string{
			str:    buf
			len:    pos
			is_lit: 1
		}, true
	}
}

@[direct_array_access]
pub fn mangle_scoped_package_name(package_name string) string {
	if package_name.len > 0 && package_name[0] == `@` {
		idx := res_index_u8(package_name, `/`)
		if idx < 0 {
			return package_name
		}
		return package_name[1..idx] + '__' + package_name[idx + 1..]
	}
	return package_name
}

pub fn unmangle_scoped_package_name(package_name string) string {
	if idx := package_name.index('__') {
		return '@' + package_name[..idx] + '/' + package_name[idx + 2..]
	}
	return package_name
}

pub fn get_types_package_name(package_name string) string {
	return '@types/' + mangle_scoped_package_name(package_name)
}

pub fn get_package_name_from_types_package_name(mangled_name string) string {
	if mangled_name.starts_with('@types/') {
		return unmangle_scoped_package_name(mangled_name['@types/'.len..])
	}
	return mangled_name
}

pub fn compare_pattern_keys(a string, b string) int {
	a_star := a.index('*') or { -1 }
	b_star := b.index('*') or { -1 }
	base_a := if a_star >= 0 { a_star + 1 } else { a.len }
	base_b := if b_star >= 0 { b_star + 1 } else { b.len }
	if base_a > base_b {
		return -1
	}
	if base_b > base_a {
		return 1
	}
	if a_star < 0 && b_star >= 0 {
		return 1
	}
	if b_star < 0 && a_star >= 0 {
		return -1
	}
	if a.len > b.len {
		return -1
	}
	if b.len > a.len {
		return 1
	}
	return 0
}

pub fn get_resolution_diagnostic_code(options &CompilerOptions, resolved &ResolvedModule, is_declaration_file bool) ?u32 {
	if resolved.resolved_using_extra_ext {
		return none
	}
	match resolved.extension {
		fs.ext_ts, fs.ext_dts, fs.ext_mts, fs.ext_dmts, fs.ext_cts, fs.ext_dcts {
			return none
		}
		fs.ext_tsx {
			if options.jsx == .none_ {
				return 6142
			}
			return none
		}
		fs.ext_jsx {
			if options.jsx == .none_ {
				return 6142
			}
			if !options.get_allow_js()
				&& options.no_implicit_any.default_if_unknown(options.strict).is_true() {
				return 7016
			}
			return none
		}
		fs.ext_js, fs.ext_mjs, fs.ext_cjs {
			if !options.get_allow_js()
				&& options.no_implicit_any.default_if_unknown(options.strict).is_true() {
				return 7016
			}
			return none
		}
		fs.ext_json {
			if !options.get_resolve_json_module() {
				return 7042
			}
			return none
		}
		else {
			if is_declaration_file || options.allow_arbitrary_extensions.is_true() {
				return none
			}
			return 6263
		}
	}
}

pub fn try_get_js_extension_for_file(file_name string, options &CompilerOptions) string {
	ext := fs.try_get_extension_from_path(file_name)
	return match ext {
		fs.ext_ts, fs.ext_dts {
			fs.ext_js
		}
		fs.ext_tsx {
			if options.jsx == .preserve { fs.ext_jsx } else { fs.ext_js }
		}
		fs.ext_js, fs.ext_jsx, fs.ext_json {
			ext
		}
		fs.ext_dmts, fs.ext_mts, fs.ext_mjs {
			fs.ext_mjs
		}
		fs.ext_dcts, fs.ext_cts, fs.ext_cjs {
			fs.ext_cjs
		}
		else {
			''
		}
	}
}

// ============================================================================
// Resolution Caches (Thread-safe concurrent caches)
// ============================================================================

struct ModuleCacheKey {
	containing_dir       string
	module_name          string
	resolution_mode      int
	redirect_config_name string
}

struct TypeRefCacheKey {
	containing_dir       string
	type_ref_name        string
	resolution_mode      int
	redirect_config_name string
	from_inferred_types  bool
}

const resolver_cache_shards = 64
const resolver_inflight_shards = 64
const resolver_inflight_mask = u64(resolver_inflight_shards - 1)
const dir_listing_shards = 64
const resolver_probe_cap = 512
const resolver_dir_buf_cap = 256
const resolver_lazy_sort_threshold = 12

fn res_entries_push[T](mut arr []T, item T) {
	$if !gcboehm ? {
		if arr.len >= arr.cap {
			new_cap := if arr.cap < 32 { 32 } else { arr.cap * 2 }
			elem_sz := uint(sizeof(T))
			next := if arr.data == unsafe { nil } {
				mem.alloc_noscan_raw(uint(new_cap) * elem_sz)
			} else {
				unsafe { C.realloc(arr.data, uint(new_cap) * elem_sz) }
			}
			if _unlikely_(next == unsafe { nil }) {
				panic('res_entries_push: out of memory')
			}
			arr = unsafe {
				array{
					data:         next
					len:          arr.len
					cap:          new_cap
					element_size: int(sizeof(T))
					flags:        .noscan_data
				}
			}
		}
		unsafe {
			(&T(arr.data))[arr.len] = item
			arr.len++
		}
		return
	}
	arr << item
}

@[inline; unsafe]
fn res_entries_alloc_slot[T](mut arr []T) &T {
	$if !gcboehm ? {
		if arr.len >= arr.cap {
			new_cap := if arr.cap < 32 { 32 } else { arr.cap * 2 }
			elem_sz := uint(sizeof(T))
			next := if arr.data == unsafe { nil } {
				mem.alloc_noscan_raw(uint(new_cap) * elem_sz)
			} else {
				unsafe { C.realloc(arr.data, uint(new_cap) * elem_sz) }
			}
			if _unlikely_(next == unsafe { nil }) {
				panic('res_entries_alloc_slot: out of memory')
			}
			arr = unsafe {
				array{
					data:         next
					len:          arr.len
					cap:          new_cap
					element_size: int(sizeof(T))
					flags:        .noscan_data
				}
			}
		}
		idx := arr.len
		arr.len++
		return unsafe { &(&T(arr.data))[idx] }
	}
	arr << T{}
	return unsafe { &arr[arr.len - 1] }
}

struct ResolvedModuleExtra {
	package_id             PackageId
	original_path          string
	alternate_result       string
	fallback_ext           string
	resolution_diagnostics []diag.Diagnostic
}

const mod_cache_empty = u8(1)
const mod_cache_ts_ext = u8(2)
const mod_cache_extra_ext = u8(4)
const mod_cache_external = u8(8)

@[inline]
fn ext_str_to_code(ext string) u8 {
	if ext.len == 0 {
		return 0
	}
	return match ext {
		fs.ext_ts { u8(1) }
		fs.ext_dts { u8(2) }
		fs.ext_tsx { u8(3) }
		fs.ext_mts { u8(4) }
		fs.ext_dmts { u8(5) }
		fs.ext_cts { u8(6) }
		fs.ext_dcts { u8(7) }
		fs.ext_js { u8(8) }
		fs.ext_jsx { u8(9) }
		fs.ext_mjs { u8(10) }
		fs.ext_cjs { u8(11) }
		fs.ext_json { u8(12) }
		else { u8(0) }
	}
}

@[inline]
fn ext_code_to_str(code u8) string {
	return match code {
		1 { fs.ext_ts }
		2 { fs.ext_dts }
		3 { fs.ext_tsx }
		4 { fs.ext_mts }
		5 { fs.ext_dmts }
		6 { fs.ext_cts }
		7 { fs.ext_dcts }
		8 { fs.ext_js }
		9 { fs.ext_jsx }
		10 { fs.ext_mjs }
		11 { fs.ext_cjs }
		12 { fs.ext_json }
		else { '' }
	}
}

struct ModuleCacheItem {
mut:
	hash               u64
	ctx_sig            u64
	containing_dir     string
	module_name        string
	redirect_name      string
	resolved_file_name string
	fs_gen             u32
	next               i32 = -1
	extra_idx          i32 = -1
	mode               u8
	ext_code           u8
	flags              u8
}

struct ModuleCacheShard {
mut:
	mu      sync.RwMutex
	heads   mem.SwissMapU64[int]
	entries []ModuleCacheItem
	extras  []ResolvedModuleExtra
}

@[heap]
struct ModInflightSlot {
mut:
	hash           u64
	ctx_sig        u64
	containing_dir string
	module_name    string
	redirect_name  string
	fs_gen         u32
	mode           u8
	waiters        int
	pending_refs   int
	sem            &sync.Semaphore = unsafe { nil }
}

struct ModInflightShard {
mut:
	mu         sync.Mutex
	active     []&ModInflightSlot
	free_slots []&ModInflightSlot
}

@[heap]
struct NonRelInflightSlot {
mut:
	hash          u64
	ctx_sig       u64
	chain_sig     u64
	chain_len     int
	top_nm        string
	scope_dir     string
	module_name   string
	redirect_name string
	fs_gen        u32
	mode          u8
	in_nm         bool
	waiters       int
	pending_refs  int
	sem           &sync.Semaphore = unsafe { nil }
}

struct NonRelInflightShard {
mut:
	mu         sync.Mutex
	active     []&NonRelInflightSlot
	free_slots []&NonRelInflightSlot
}

struct TypeRefCacheItem {
	hash           u64
	containing_dir string
	type_ref_name  string
	redirect_name  string
	val            ResolvedTypeReferenceDirective
	next           i32 = -1
	mode           u8
	from_inferred  bool
}

struct TypeRefCacheShard {
mut:
	mu      sync.RwMutex
	heads   mem.SwissMapU64[int]
	entries []TypeRefCacheItem
}

struct PkgScopeCacheItem {
mut:
	hash   u64
	fs_gen u64
	dir    string
	info   ?&InfoCacheEntry
	next   i32 = -1
	found  bool
}

struct PkgScopeShard {
mut:
	mu      sync.RwMutex
	heads   mem.SwissMapU64[int]
	entries []PkgScopeCacheItem
}

struct NmDirPair {
	nm_dir    string
	types_dir string
	has_types bool
}

struct NmChainCacheItem {
mut:
	hash       u64
	fs_gen     u64
	dir        string
	chain      []NmDirPair
	chain_sig  u64
	top_nm     string
	scope_dir  string
	next       i32 = -1
	has_nm_seg bool
}

struct NmChainShard {
mut:
	mu      sync.RwMutex
	heads   mem.SwissMapU64[int]
	entries []NmChainCacheItem
}

struct NonRelCacheItem {
mut:
	hash               u64
	ctx_sig            u64
	chain_sig          u64
	chain_len          int
	top_nm             string
	scope_dir          string
	module_name        string
	redirect_name      string
	resolved_file_name string
	fs_gen             u32
	next               i32 = -1
	extra_idx          i32 = -1
	mode               u8
	in_nm              bool
	ext_code           u8
	flags              u8
}

struct NonRelCacheShard {
mut:
	mu      sync.RwMutex
	heads   mem.SwissMapU64[int]
	entries []NonRelCacheItem
	extras  []ResolvedModuleExtra
}

struct FsCacheEntry {
mut:
	dir_gen      u64
	file_gen     u64
	real_gen     u64
	dir_state    u8
	file_state   u8
	realpath_set bool
	realpath     string
}

struct FsCacheShard {
mut:
	mu    sync.RwMutex
	items map[string]FsCacheEntry
}

struct DirListingEntry {
mut:
	fs_gen       u64
	state        u8 // 1 = missing dir, 2 = existing dir
	sorted_files bool
	sorted_dirs  bool
	files        []string
	dirs         []string
}

struct DirListingShard {
mut:
	mu    sync.RwMutex
	items map[string]DirListingEntry
}

@[direct_array_access]
fn sorted_contains_str(arr []string, target string) bool {
	mut lo := 0
	mut hi := arr.len - 1
	for lo <= hi {
		mid := int(u32(lo + hi) >> 1)
		v := arr[mid]
		if v == target {
			return true
		}
		if v < target {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return false
}

@[direct_array_access; inline]
fn dir_listing_contains(arr []string, sorted bool, target string) bool {
	if arr.len == 0 {
		return false
	}
	if sorted {
		return sorted_contains_str(arr, target)
	}
	for item in arr {
		if item == target {
			return true
		}
	}
	return false
}

@[direct_array_access; inline]
fn res_has_u8(s string, b u8) bool {
	if s.len >= 16 {
		return mem.find_byte_str_simd(s, 0, b) >= 0
	}
	for i in 0 .. s.len {
		if s[i] == b {
			return true
		}
	}
	return false
}

@[direct_array_access; inline]
fn res_index_u8(s string, b u8) int {
	if s.len >= 16 {
		return mem.find_byte_str_simd(s, 0, b)
	}
	for i in 0 .. s.len {
		if s[i] == b {
			return i
		}
	}
	return -1
}

@[direct_array_access; inline; noalloc]
fn res_last_index_u8(s string, b u8) int {
	for i := s.len - 1; i >= 0; i-- {
		if s[i] == b {
			return i
		}
	}
	return -1
}

@[direct_array_access; inline; noalloc]
fn res_has_double_slash(s string) bool {
	for i := 0; i + 1 < s.len; i++ {
		if s[i] == `/` && s[i + 1] == `/` {
			return true
		}
	}
	return false
}

@[direct_array_access; inline; noalloc]
fn res_has_dot_segments(s string) bool {
	if s.len < 3 {
		return false
	}
	for i := 0; i + 2 < s.len; i++ {
		if s[i] == `/` && s[i + 1] == `.` {
			if s[i + 2] == `/` {
				return true
			}
			if s[i + 2] == `.` && i + 3 < s.len && s[i + 3] == `/` {
				return true
			}
		}
	}
	return false
}

@[direct_array_access; inline; noalloc]
fn res_is_clean_abs_posix(s string) bool {
	if s.len == 0 || s[0] != `/` {
		return false
	}
	mut prev_slash := true
	for i in 1 .. s.len {
		c := s[i]
		if c == `\\` {
			return false
		}
		if c == `/` {
			if prev_slash {
				return false
			}
			prev_slash = true
			continue
		}
		if c == `.` && prev_slash {
			if i + 1 < s.len && s[i + 1] == `/` {
				return false
			}
			if i + 2 < s.len && s[i + 1] == `.` && s[i + 2] == `/` {
				return false
			}
		}
		prev_slash = false
	}
	return true
}

@[direct_array_access; inline; noalloc]
fn res_is_clean_rel_subpath(s string) bool {
	if s.len == 0 {
		return false
	}
	c0 := s[0]
	if c0 == `/` || c0 == `\\` || c0 == `^` || s[s.len - 1] == `/` {
		return false
	}
	mut prev_slash := true
	mut before_slash := true
	for i in 0 .. s.len {
		c := s[i]
		if c == `\\` {
			return false
		}
		if c == `/` {
			if prev_slash {
				return false
			}
			prev_slash = true
			before_slash = false
			continue
		}
		if before_slash && c == `:` {
			return false
		}
		if c == `.` && prev_slash {
			if i + 1 == s.len || s[i + 1] == `/` {
				return false
			}
			if s[i + 1] == `.` && (i + 2 == s.len || s[i + 2] == `/`) {
				return false
			}
		}
		prev_slash = false
	}
	return true
}

@[direct_array_access; inline]
fn res_base_name_view(path string) string {
	mut slash := -1
	for i := path.len - 1; i >= 0; i-- {
		c := path[i]
		if c == `/` || c == `\\` {
			slash = i
			break
		}
	}
	if slash < 0 {
		return path
	}
	return unsafe {
		string{
			str:    path.str + slash + 1
			len:    path.len - slash - 1
			is_lit: 1
		}
	}
}

@[inline]
fn res_is_declaration_file_name(file_name string) bool {
	base := res_base_name_view(file_name)
	for ext in fs.supported_declaration_extensions {
		if base.ends_with(ext) {
			return true
		}
	}
	return base.ends_with(fs.ext_ts) && base.contains('.d.')
}

@[inline]
fn res_has_impl_ts_file_extension(path string) bool {
	return fs.file_extension_is_one_of(path, fs.supported_ts_implementation_extensions)
		&& !res_is_declaration_file_name(path)
}

// split_parent_base_view returns non-owning (parent, base) string views into `path` with zero
// heap allocation. Callers must NOT pass `parent` to C char* APIs without cloning first.
@[direct_array_access; inline]
fn split_parent_base_view(path string) (string, string) {
	if path == '' || res_has_u8(path, `\\`) || res_has_double_slash(path) {
		return '', ''
	}
	slash := res_last_index_u8(path, `/`)
	if slash < 0 {
		return '', ''
	}
	base := unsafe {
		string{
			str:    path.str + slash + 1
			len:    path.len - slash - 1
			is_lit: 1
		}
	}
	if base == '' || base == '.' || base == '..' {
		return '', ''
	}
	parent := if slash == 0 {
		'/'
	} else {
		unsafe {
			string{
				str:    path.str
				len:    slash
				is_lit: 1
			}
		}
	}
	$if windows {
		if parent.ends_with(':') {
			return '', ''
		}
	}
	return parent, base
}

@[direct_array_access; inline]
fn res_dir_view_checked(path string) (string, bool) {
	if path.len > 1 && path[0] == `/` && path[1] != `/` && path[path.len - 1] != `/`
		&& !res_has_u8(path, `\\`) {
		last_slash := res_last_index_u8(path, `/`)
		if last_slash <= 0 {
			return '/', true
		}
		return unsafe {
			string{
				str:    path.str
				len:    last_slash
				is_lit: 1
			}
		}, true
	}
	dir := fs.get_directory_path(path)
	return dir, dir.str == path.str
}

@[inline]
fn res_free_unowned(s string, borrowed bool) {
	$if !gcboehm ? {
		if !borrowed && s.len > 0 && s.is_lit == 0 {
			unsafe {
				s.free()
			}
		}
	}
}

@[direct_array_access; inline]
fn trim_trailing_sep_view(path string) string {
	if path.len > 1 && (path[path.len - 1] == `/` || path[path.len - 1] == `\\`) {
		mut end := path.len
		for end > 1 && (path[end - 1] == `/` || path[end - 1] == `\\`) {
			end--
		}
		return unsafe {
			string{
				str:    path.str
				len:    end
				is_lit: 1
			}
		}
	}
	return path
}

@[direct_array_access; inline]
fn dir_shard_for_key(k string) int {
	if k.len == 0 {
		return 0
	}
	h := mem.hash_ptr_32(unsafe { &u8(k.str) }, k.len)
	return int(h & u32(dir_listing_shards - 1))
}

@[direct_array_access; inline]
fn hash_str64(s string) u64 {
	if s.len == 0 {
		return u64(14695981039346656037)
	}
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(s.len)
	mut i := 0
	ptr := unsafe { &u8(s.str) }
	for i + 8 <= s.len {
		mut w := u64(0)
		unsafe {
			C.memcpy(&w, ptr + i, 8)
		}
		h = mem.hash_u64(h ^ w)
		i += 8
	}
	if i < s.len {
		mut tail := u64(0)
		unsafe {
			C.memcpy(&tail, ptr + i, s.len - i)
		}
		h = mem.hash_u64(h ^ tail)
	}
	return h
}

@[direct_array_access; inline]
fn fnv_hash64_str(h_in u64, s string) u64 {
	return mem.hash_u64(h_in ^ hash_str64(s))
}

@[direct_array_access; inline]
fn hash_module_cache_key(a string, b string, mode int, redir string) u64 {
	mut h := u64(14695981039346656037)
	h = fnv_hash64_str(h, a)
	h = fnv_hash64_str(h, b)
	h ^= u64(u32(mode))
	h *= 1099511628211
	h = fnv_hash64_str(h, redir)
	return h
}

@[direct_array_access; inline]
fn hash_module_cache_key_ex(a string, b string, mode int, redir string, ctx_sig u64) u64 {
	mut h := hash_module_cache_key(a, b, mode, redir)
	h = mem.hash_u64(h ^ ctx_sig)
	return h
}

@[inline]
fn combine_resolver_ctx_sig(opts_sig u64, cond_sig u64) u64 {
	return opts_sig ^ mem.hash_u64(cond_sig)
}

fn compute_resolver_opts_sig(opts &CompilerOptions, typings_location string, extra_extensions []string) u64 {
	eff_kind := if opts.module_resolution == .classic || opts.module_resolution == .node10 {
		opts.module_resolution
	} else {
		opts.get_module_resolution_kind()
	}
	mut h := u64(14695981039346656037)
	h = mem.hash_u64(h ^ u64(int(eff_kind)))
	h = mem.hash_u64(h ^ u64(if opts.get_allow_js() { 1 } else { 0 }))
	h = mem.hash_u64(h ^ u64(if opts.no_dts_resolution == .ts_true { 2 } else { 0 }))
	h = mem.hash_u64(h ^ u64(if opts.get_resolve_json_module() { 4 } else { 0 }))
	h = mem.hash_u64(h ^ u64(if opts.preserve_symlinks == .ts_true { 8 } else { 0 }))
	h = mem.hash_u64(h ^ u64(get_node_resolution_features(opts)))
	h = fnv_hash64_str(h, opts.base_url)
	h = fnv_hash64_str(h, opts.paths_base_path)
	if p := opts.paths {
		h = mem.hash_u64(h ^ u64(p.entries.len) ^ u64(0x55aa))
	}
	if rd := opts.root_dirs {
		h = mem.hash_u64(h ^ u64(rd.len))
		for d in rd {
			h = fnv_hash64_str(h, d)
		}
	}
	if ms := opts.module_suffixes {
		h = mem.hash_u64(h ^ u64(ms.len) ^ u64(0x33cc))
		for s in ms {
			h = fnv_hash64_str(h, s)
		}
	}
	if cc := opts.custom_conditions {
		h = mem.hash_u64(h ^ u64(cc.len) ^ u64(0x9911))
		for c in cc {
			h = fnv_hash64_str(h, c)
		}
	}
	h = fnv_hash64_str(h, typings_location)
	for ext in extra_extensions {
		h = fnv_hash64_str(h, ext)
	}
	return h
}

fn compute_resolver_cond_sig(opts &CompilerOptions, resolution_mode ResolutionMode) u64 {
	eff_kind := if opts.module_resolution == .classic || opts.module_resolution == .node10 {
		opts.module_resolution
	} else {
		opts.get_module_resolution_kind()
	}
	if eff_kind == .node10 || eff_kind == .classic {
		return u64(1)
	}
	conds := get_conditions(opts, resolution_mode)
	mut h := u64(14695981039346656037) ^ u64(conds.len)
	for c in conds {
		h = fnv_hash64_str(h, c)
	}
	return h
}

@[direct_array_access; inline]
fn hash_type_ref_key(a string, b string, mode int, redir string, from_inferred bool) u64 {
	mut h := hash_module_cache_key(a, b, mode, redir)
	h ^= if from_inferred { u64(1) } else { u64(2) }
	h *= 1099511628211
	return h
}

@[direct_array_access; inline]
fn shard_for_key(k string) int {
	if k.len == 0 {
		return 0
	}
	h := mem.hash_ptr_32(unsafe { &u8(k.str) }, k.len)
	return int(h & u32(resolver_cache_shards - 1))
}

// ============================================================================
// ModuleResolver
// ============================================================================

const ext_flag_ts = 1 << 0
const ext_flag_js = 1 << 1
const ext_flag_dts = 1 << 2
const ext_flag_json = 1 << 3
const ext_flag_impl = ext_flag_ts | ext_flag_js

const feature_imports = 1 << 0
const feature_self_name = 1 << 1
const feature_exports = 1 << 2
const feature_exports_trailers = 1 << 3
const feature_imports_root = 1 << 4
const feature_node16_default = feature_imports | feature_self_name | feature_exports | feature_exports_trailers
const feature_nodenext_default = feature_node16_default | feature_imports_root
const feature_bundler_default = feature_nodenext_default

@[nocopy]
pub struct ModuleResolver {
pub:
	current_directory             string
	use_case_sensitive_file_names bool
	compiler_options              CompilerOptions
	typings_location              string
	project_name                  string
	extra_extensions              []string
pub mut:
	vfs                fs.VFS
	package_json_cache &PackageJsonCache
mut:
	use_local_fs_cache     bool
	single_threaded        bool
	local_fs_gen           u64  = 1
	fs_gen_ptr             &u64 = unsafe { nil }
	unsorted_entries_fn    fn (voidptr, string) fs.AccessibleEntries = unsafe { nil }
	unsorted_entries_ctx   voidptr = unsafe { nil }
	base_opts_sig          u64
	base_cond_sigs         [3]u64
	base_ctx_sigs          [3]u64
	mod_shards             []ModuleCacheShard
	nonrel_shards          []NonRelCacheShard
	type_shards            []TypeRefCacheShard
	fs_shards              []FsCacheShard
	dir_listing_shards     []DirListingShard
	pkg_scope_shards       []PkgScopeShard
	nm_chain_shards        []NmChainShard
	mod_inflight_shards    []ModInflightShard
	nonrel_inflight_shards []NonRelInflightShard
	pkg_load_mu            [256]sync.Mutex
	paths_once_mu          sync.Mutex
	paths_parsed           bool
	paths_parsed_atomic    u64
	parsed_patterns        ParsedPatterns
}

pub fn (mut r ModuleResolver) set_single_threaded(v bool) {
	r.single_threaded = v
}

pub fn (mut r ModuleResolver) set_fs_generation_ptr(p &u64) {
	r.fs_gen_ptr = unsafe { p }
}

pub fn (mut r ModuleResolver) bump_fs_generation() {
	stdatomic.add_u64(&r.local_fs_gen, 1)
}

@[inline]
pub fn (r &ModuleResolver) current_fs_generation() u64 {
	if !isnil(r.fs_gen_ptr) {
		return stdatomic.load_u64(r.fs_gen_ptr)
	}
	return stdatomic.load_u64(&unsafe { r }.local_fs_gen)
}

pub fn (mut r ModuleResolver) set_unsorted_entries_hook(ctx voidptr, hook fn (voidptr, string) fs.AccessibleEntries) {
	r.unsorted_entries_ctx = ctx
	r.unsorted_entries_fn = hook
}

pub fn new_module_resolver(vfs_in fs.VFS, current_dir string, options CompilerOptions) &ModuleResolver {
	return new_module_resolver_with_options(vfs_in, current_dir, options, '', '', []string{},
		new_package_json_cache(current_dir, vfs_in.use_case_sensitive_file_names()))
}

@[noinline]
fn init_resolver_shards(mut r ModuleResolver, use_local bool) {
	r.mod_shards = []ModuleCacheShard{cap: resolver_cache_shards}
	r.nonrel_shards = []NonRelCacheShard{cap: resolver_cache_shards}
	r.type_shards = []TypeRefCacheShard{cap: resolver_cache_shards}
	r.fs_shards = []FsCacheShard{cap: resolver_cache_shards}
	r.pkg_scope_shards = []PkgScopeShard{cap: resolver_cache_shards}
	r.nm_chain_shards = []NmChainShard{cap: resolver_cache_shards}
	r.mod_inflight_shards = []ModInflightShard{cap: resolver_inflight_shards}
	r.nonrel_inflight_shards = []NonRelInflightShard{cap: resolver_inflight_shards}
	for _ in 0 .. resolver_cache_shards {
		r.mod_shards << ModuleCacheShard{}
		r.nonrel_shards << NonRelCacheShard{}
		r.type_shards << TypeRefCacheShard{}
		r.fs_shards << FsCacheShard{}
		r.pkg_scope_shards << PkgScopeShard{}
		r.nm_chain_shards << NmChainShard{}
	}
	for _ in 0 .. resolver_inflight_shards {
		r.mod_inflight_shards << ModInflightShard{}
		r.nonrel_inflight_shards << NonRelInflightShard{}
	}
	if use_local {
		r.dir_listing_shards = []DirListingShard{cap: dir_listing_shards}
		for _ in 0 .. dir_listing_shards {
			r.dir_listing_shards << DirListingShard{}
		}
	}
}

pub fn new_module_resolver_with_options(vfs_in fs.VFS, current_dir string, options CompilerOptions, typings_location string, project_name string, extra_extensions []string, pkg_cache &PackageJsonCache) &ModuleResolver {
	norm_dir := fs.normalize_path(current_dir)
	use_local := (vfs_in is fs.OsFS) || (vfs_in is fs.OverlayFS)
	mut r := &ModuleResolver{
		vfs:                           vfs_in
		current_directory:             norm_dir
		use_case_sensitive_file_names: vfs_in.use_case_sensitive_file_names()
		compiler_options:              options
		typings_location:              typings_location
		project_name:                  project_name
		extra_extensions:              extra_extensions
		package_json_cache:            pkg_cache
		use_local_fs_cache:            use_local
		base_opts_sig:                 compute_resolver_opts_sig(&options, typings_location,
			extra_extensions)
	}
	r.base_cond_sigs[0] = compute_resolver_cond_sig(&options, .none_)
	r.base_cond_sigs[1] = compute_resolver_cond_sig(&options, .commonjs)
	r.base_cond_sigs[2] = compute_resolver_cond_sig(&options, .esnext)
	r.base_ctx_sigs[0] = combine_resolver_ctx_sig(r.base_opts_sig, r.base_cond_sigs[0])
	r.base_ctx_sigs[1] = combine_resolver_ctx_sig(r.base_opts_sig, r.base_cond_sigs[1])
	r.base_ctx_sigs[2] = combine_resolver_ctx_sig(r.base_opts_sig, r.base_cond_sigs[2])
	init_resolver_shards(mut r, use_local)
	return r
}

pub fn (mut r ModuleResolver) clear_caches() {
	mut freed_chains := map[u64]bool{}
	mut freed_nm_strs := map[u64]bool{}
	for i in 0 .. resolver_cache_shards {
		r.mod_shards[i].mu.lock()
		r.mod_shards[i].heads.free()
		$if !gcboehm ? {
			for item in r.mod_shards[i].entries {
				if item.containing_dir.len > 0 && item.containing_dir.is_lit == 0 {
					unsafe {
						item.containing_dir.free()
					}
				}
				if item.module_name.len > 0 && item.module_name.is_lit == 0 {
					unsafe {
						item.module_name.free()
					}
				}
			}
		}
		$if !gcboehm ? {
			unsafe {
				r.mod_shards[i].extras.free()
			}
		}
		unsafe {
			r.mod_shards[i].entries.free()
		}
		r.mod_shards[i].entries = []ModuleCacheItem{}
		r.mod_shards[i].extras = []ResolvedModuleExtra{}
		r.mod_shards[i].mu.unlock()
		r.nonrel_shards[i].mu.lock()
		r.nonrel_shards[i].heads.free()
		$if !gcboehm ? {
			for item in r.nonrel_shards[i].entries {
				if item.module_name.len > 0 && item.module_name.is_lit == 0 {
					unsafe {
						item.module_name.free()
					}
				}
			}
			unsafe {
				r.nonrel_shards[i].extras.free()
			}
		}
		unsafe {
			r.nonrel_shards[i].entries.free()
		}
		r.nonrel_shards[i].entries = []NonRelCacheItem{}
		r.nonrel_shards[i].extras = []ResolvedModuleExtra{}
		r.nonrel_shards[i].mu.unlock()
		r.type_shards[i].mu.lock()
		r.type_shards[i].heads.free()
		$if !gcboehm ? {
			for item in r.type_shards[i].entries {
				if item.containing_dir.len > 0 && item.containing_dir.is_lit == 0 {
					unsafe {
						item.containing_dir.free()
					}
				}
				if item.type_ref_name.len > 0 && item.type_ref_name.is_lit == 0 {
					unsafe {
						item.type_ref_name.free()
					}
				}
			}
		}
		unsafe {
			r.type_shards[i].entries.free()
		}
		r.type_shards[i].entries = []TypeRefCacheItem{}
		r.type_shards[i].mu.unlock()
		r.fs_shards[i].mu.lock()
		$if !gcboehm ? {
			for k, _ in r.fs_shards[i].items {
				if k.len > 0 && k.is_lit == 0 {
					unsafe {
						k.free()
					}
				}
			}
		}
		unsafe {
			r.fs_shards[i].items.free()
		}
		r.fs_shards[i].items = map[string]FsCacheEntry{}
		r.fs_shards[i].mu.unlock()
		r.pkg_scope_shards[i].mu.lock()
		r.pkg_scope_shards[i].heads.free()
		$if !gcboehm ? {
			for item in r.pkg_scope_shards[i].entries {
				if item.dir.len > 0 && item.dir.is_lit == 0 {
					unsafe {
						item.dir.free()
					}
				}
			}
		}
		unsafe {
			r.pkg_scope_shards[i].entries.free()
		}
		r.pkg_scope_shards[i].entries = []PkgScopeCacheItem{}
		r.pkg_scope_shards[i].mu.unlock()
		r.nm_chain_shards[i].mu.lock()
		r.nm_chain_shards[i].heads.free()
		for item in r.nm_chain_shards[i].entries {
			$if !gcboehm ? {
				if item.dir.len > 0 && item.dir.is_lit == 0 {
					unsafe {
						item.dir.free()
					}
				}
			}
			if item.chain.len > 0 {
				ptr := u64(item.chain.data)
				if ptr !in freed_chains {
					freed_chains[ptr] = true
					$if !gcboehm ? {
						for pair in item.chain {
							if pair.nm_dir.len > 0 && pair.nm_dir.is_lit == 0 {
								nm_ptr := u64(pair.nm_dir.str)
								if nm_ptr !in freed_nm_strs {
									freed_nm_strs[nm_ptr] = true
									unsafe {
										pair.nm_dir.free()
									}
								}
							}
							if pair.types_dir.len > 0 && pair.types_dir.is_lit == 0 {
								types_ptr := u64(pair.types_dir.str)
								if types_ptr !in freed_nm_strs {
									freed_nm_strs[types_ptr] = true
									unsafe {
										pair.types_dir.free()
									}
								}
							}
						}
					}
					unsafe {
						item.chain.free()
					}
				}
			}
		}
		unsafe {
			r.nm_chain_shards[i].entries.free()
		}
		r.nm_chain_shards[i].entries = []NmChainCacheItem{}
		r.nm_chain_shards[i].mu.unlock()
	}
	unsafe {
		freed_chains.free()
		freed_nm_strs.free()
	}
	for i in 0 .. r.dir_listing_shards.len {
		r.dir_listing_shards[i].mu.lock()
		$if !gcboehm ? {
			for k, _ in r.dir_listing_shards[i].items {
				if k.len > 0 && k.is_lit == 0 {
					unsafe {
						k.free()
					}
				}
			}
		}
		unsafe {
			r.dir_listing_shards[i].items.free()
		}
		r.dir_listing_shards[i].items = map[string]DirListingEntry{}
		r.dir_listing_shards[i].mu.unlock()
	}
	for i in 0 .. r.mod_inflight_shards.len {
		r.mod_inflight_shards[i].mu.lock()
		for slot in r.mod_inflight_shards[i].free_slots {
			if !isnil(slot) && !isnil(slot.sem) {
				slot.sem.destroy()
			}
		}
		for slot in r.mod_inflight_shards[i].active {
			if !isnil(slot) && !isnil(slot.sem) {
				slot.sem.destroy()
			}
		}
		unsafe {
			r.mod_inflight_shards[i].free_slots.free()
			r.mod_inflight_shards[i].active.free()
		}
		r.mod_inflight_shards[i].free_slots = []&ModInflightSlot{}
		r.mod_inflight_shards[i].active = []&ModInflightSlot{}
		r.mod_inflight_shards[i].mu.unlock()
	}
	for i in 0 .. r.nonrel_inflight_shards.len {
		r.nonrel_inflight_shards[i].mu.lock()
		for slot in r.nonrel_inflight_shards[i].free_slots {
			if !isnil(slot) && !isnil(slot.sem) {
				slot.sem.destroy()
			}
		}
		for slot in r.nonrel_inflight_shards[i].active {
			if !isnil(slot) && !isnil(slot.sem) {
				slot.sem.destroy()
			}
		}
		unsafe {
			r.nonrel_inflight_shards[i].free_slots.free()
			r.nonrel_inflight_shards[i].active.free()
		}
		r.nonrel_inflight_shards[i].free_slots = []&NonRelInflightSlot{}
		r.nonrel_inflight_shards[i].active = []&NonRelInflightSlot{}
		r.nonrel_inflight_shards[i].mu.unlock()
	}
	r.package_json_cache.clear()
}

fn (mut r ModuleResolver) get_or_load_dir_listing(parent string) DirListingEntry {
	cur_gen := r.current_fs_generation()
	psi := dir_shard_for_key(parent)
	if !r.single_threaded {
		r.dir_listing_shards[psi].mu.rlock()
	}
	if ent := r.dir_listing_shards[psi].items[parent] {
		if ent.fs_gen == cur_gen {
			if !r.single_threaded {
				r.dir_listing_shards[psi].mu.runlock()
			}
			return ent
		}
	}
	if !r.single_threaded {
		r.dir_listing_shards[psi].mu.runlock()
	}

	gp, pbase := split_parent_base_view(parent)
	if gp != '' && pbase != '' {
		gsi := dir_shard_for_key(gp)
		if !r.single_threaded {
			r.dir_listing_shards[gsi].mu.rlock()
		}
		if gent := r.dir_listing_shards[gsi].items[gp] {
			if gent.fs_gen == cur_gen {
				missing_in_parent := gent.state == 1
					|| !dir_listing_contains(gent.dirs, gent.sorted_dirs, pbase)
				if !r.single_threaded {
					r.dir_listing_shards[gsi].mu.runlock()
				}
				if missing_in_parent {
					miss := DirListingEntry{
						fs_gen: cur_gen
						state:  1
					}
					owned_miss := res_heap_clone(parent)
					mut inserted := false
					if !r.single_threaded {
						r.dir_listing_shards[psi].mu.lock()
					}
					if prev_m := r.dir_listing_shards[psi].items[owned_miss] {
						if prev_m.fs_gen != cur_gen {
							r.dir_listing_shards[psi].items[owned_miss] = miss
						}
					} else {
						r.dir_listing_shards[psi].items[owned_miss] = miss
						inserted = true
					}
					if !r.single_threaded {
						r.dir_listing_shards[psi].mu.unlock()
					}
					$if !gcboehm ? {
						if !inserted && owned_miss.len > 0 && owned_miss.is_lit == 0 {
							unsafe {
								owned_miss.free()
							}
						}
					}
					return miss
				}
			} else if !r.single_threaded {
				r.dir_listing_shards[gsi].mu.runlock()
			}
		} else if !r.single_threaded {
			r.dir_listing_shards[gsi].mu.runlock()
		}
	}

	// Ensure NUL-terminated string before calling VFS (which passes char* to libc stat/opendir).
	owned_parent := res_heap_clone(parent)
	entries := if !isnil(r.unsorted_entries_fn) {
		hook := r.unsorted_entries_fn
		hook(r.unsorted_entries_ctx, owned_parent)
	} else {
		r.vfs.get_accessible_entries(owned_parent)
	}
	exists := entries.files.len > 0 || entries.directories.len > 0 || entries.symlinks.len > 0
		|| r.vfs.directory_exists(owned_parent)
	mut s_files := entries.files.len <= 1
	mut s_dirs := entries.directories.len <= 1
	files_arr := if entries.files.len > resolver_lazy_sort_threshold {
		s_files = true
		mut f := entries.files.clone()
		f.sort()
		f
	} else {
		entries.files
	}
	dirs_arr := if entries.directories.len > resolver_lazy_sort_threshold {
		s_dirs = true
		mut d := entries.directories.clone()
		d.sort()
		d
	} else {
		entries.directories
	}
	loaded := DirListingEntry{
		fs_gen:       cur_gen
		state:        if exists { u8(2) } else { u8(1) }
		sorted_files: s_files
		sorted_dirs:  s_dirs
		files:        files_arr
		dirs:         dirs_arr
	}
	mut inserted := false
	if !r.single_threaded {
		r.dir_listing_shards[psi].mu.lock()
	}
	if existing := r.dir_listing_shards[psi].items[owned_parent] {
		if existing.fs_gen == cur_gen {
			if !r.single_threaded {
				r.dir_listing_shards[psi].mu.unlock()
			}
			$if !gcboehm ? {
				if owned_parent.len > 0 && owned_parent.is_lit == 0 {
					unsafe {
						owned_parent.free()
					}
				}
			}
			return existing
		}
		r.dir_listing_shards[psi].items[owned_parent] = loaded
	} else {
		r.dir_listing_shards[psi].items[owned_parent] = loaded
		inserted = true
	}
	if !r.single_threaded {
		r.dir_listing_shards[psi].mu.unlock()
	}
	$if !gcboehm ? {
		if !inserted && owned_parent.len > 0 && owned_parent.is_lit == 0 {
			unsafe {
				owned_parent.free()
			}
		}
	}
	return loaded
}

@[inline]
fn (mut r ModuleResolver) cached_dir_exists(path string) bool {
	if !r.use_local_fs_cache {
		return r.vfs.directory_exists(path)
	}
	cur_gen := r.current_fs_generation()
	if r.use_case_sensitive_file_names {
		trimmed := trim_trailing_sep_view(path)
		parent, base := split_parent_base_view(trimmed)
		if parent != '' && base != '' && !parent.ends_with('/node_modules')
			&& !parent.ends_with('/@types') {
			if base == 'node_modules' || base == '@types' {
				psi := dir_shard_for_key(parent)
				if !r.single_threaded {
					r.dir_listing_shards[psi].mu.rlock()
				}
				if ent := r.dir_listing_shards[psi].items[parent] {
					if ent.fs_gen == cur_gen {
						has_sub := ent.state == 2
							&& dir_listing_contains(ent.dirs, ent.sorted_dirs, base)
						if !r.single_threaded {
							r.dir_listing_shards[psi].mu.runlock()
						}
						return has_sub
					}
				}
				if !r.single_threaded {
					r.dir_listing_shards[psi].mu.runlock()
				}
			} else {
				ent := r.get_or_load_dir_listing(parent)
				return ent.state == 2 && dir_listing_contains(ent.dirs, ent.sorted_dirs, base)
			}
		}
	}
	si := shard_for_key(path)
	if !r.single_threaded {
		r.fs_shards[si].mu.rlock()
	}
	if entry := r.fs_shards[si].items[path] {
		if entry.dir_state != 0 && entry.dir_gen == cur_gen {
			if !r.single_threaded {
				r.fs_shards[si].mu.runlock()
			}
			return entry.dir_state == 2
		}
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.runlock()
	}
	owned_path := if path.is_lit != 0 && path.len > 0 && unsafe { path.str[path.len] != 0 } {
		res_heap_clone(path)
	} else {
		path
	}
	v := r.vfs.directory_exists(owned_path)
	$if !gcboehm ? {
		if owned_path.str != path.str && owned_path.len > 0 && owned_path.is_lit == 0 {
			unsafe {
				owned_path.free()
			}
		}
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.lock()
	}
	mut entry := r.fs_shards[si].items[path] or { FsCacheEntry{} }
	entry.dir_gen = cur_gen
	entry.dir_state = if v { u8(2) } else { u8(1) }
	if path !in r.fs_shards[si].items {
		r.fs_shards[si].items[res_heap_clone(path)] = entry
	} else {
		r.fs_shards[si].items[path] = entry
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.unlock()
	}
	return v
}

@[inline]
fn (mut r ModuleResolver) cached_file_exists(path string) bool {
	if !r.use_local_fs_cache {
		return r.vfs.file_exists(path)
	}
	cur_gen := r.current_fs_generation()
	if r.use_case_sensitive_file_names {
		parent, base := split_parent_base_view(path)
		if parent != '' && base != '' && !parent.ends_with('/node_modules')
			&& !parent.ends_with('/@types') {
			ent := r.get_or_load_dir_listing(parent)
			return ent.state == 2 && dir_listing_contains(ent.files, ent.sorted_files, base)
		}
	}
	si := shard_for_key(path)
	if !r.single_threaded {
		r.fs_shards[si].mu.rlock()
	}
	if entry := r.fs_shards[si].items[path] {
		if entry.file_state != 0 && entry.file_gen == cur_gen {
			if !r.single_threaded {
				r.fs_shards[si].mu.runlock()
			}
			return entry.file_state == 2
		}
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.runlock()
	}
	owned_path := if path.is_lit != 0 && path.len > 0 && unsafe { path.str[path.len] != 0 } {
		res_heap_clone(path)
	} else {
		path
	}
	v := r.vfs.file_exists(owned_path)
	$if !gcboehm ? {
		if owned_path.str != path.str && owned_path.len > 0 && owned_path.is_lit == 0 {
			unsafe {
				owned_path.free()
			}
		}
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.lock()
	}
	mut entry := r.fs_shards[si].items[path] or { FsCacheEntry{} }
	entry.file_gen = cur_gen
	entry.file_state = if v { u8(2) } else { u8(1) }
	if path !in r.fs_shards[si].items {
		r.fs_shards[si].items[res_heap_clone(path)] = entry
	} else {
		r.fs_shards[si].items[path] = entry
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.unlock()
	}
	return v
}

@[inline]
fn (mut r ModuleResolver) cached_realpath(path string) string {
	cur_gen := r.current_fs_generation()
	si := shard_for_key(path)
	if !r.single_threaded {
		r.fs_shards[si].mu.rlock()
	}
	if entry := r.fs_shards[si].items[path] {
		if entry.realpath_set && entry.real_gen == cur_gen {
			if !r.single_threaded {
				r.fs_shards[si].mu.runlock()
			}
			return entry.realpath
		}
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.runlock()
	}
	raw_real := r.vfs.realpath(path)
	norm_real := if res_is_clean_abs_posix(raw_real) {
		raw_real
	} else {
		fs.normalize_path(raw_real)
	}
	v := if norm_real.str == path.str || norm_real.is_lit != 0 {
		res_heap_clone(norm_real)
	} else {
		norm_real
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.lock()
	}
	mut entry := r.fs_shards[si].items[path] or { FsCacheEntry{} }
	entry.real_gen = cur_gen
	entry.realpath_set = true
	entry.realpath = v
	if path !in r.fs_shards[si].items {
		r.fs_shards[si].items[res_heap_clone(path)] = entry
	} else {
		r.fs_shards[si].items[path] = entry
	}
	if !r.single_threaded {
		r.fs_shards[si].mu.unlock()
	}
	return v
}

@[inline]
fn is_empty_unresolved_module(val &ResolvedModule) bool {
	return val.resolved_file_name.len == 0 && val.resolution_diagnostics.len == 0
		&& val.alternate_result.len == 0 && val.original_path.len == 0 && val.extension.len == 0
		&& !val.resolved_using_ts_extension && !val.resolved_using_extra_ext
		&& !val.is_external_library_import && val.package_id.name.len == 0
}

@[inline]
fn clear_resolved_module_if_dirty(mut out ResolvedModule) {
	if !is_empty_unresolved_module(&out) {
		out = ResolvedModule{}
	}
}

@[inline]
fn clear_resolved_module_extra_if_dirty(mut out ResolvedModule) {
	if out.package_id.name.len != 0 || out.package_id.sub_module_name.len != 0
		|| out.package_id.version.len != 0 || out.package_id.peer_dependencies.len != 0
		|| out.original_path.len != 0 || out.alternate_result.len != 0
		|| out.resolution_diagnostics.len != 0 {
		out.package_id = PackageId{}
		out.original_path = ''
		out.alternate_result = ''
		out.resolution_diagnostics = []diag.Diagnostic{}
	}
}

@[inline]
fn pack_resolved_module_fields(val &ResolvedModule, mut extras []ResolvedModuleExtra) (string, u8, u8, i32) {
	if isnil(val) || is_empty_unresolved_module(val) {
		return '', 0, mod_cache_empty, -1
	}
	mut flags := u8(0)
	if val.resolved_using_ts_extension {
		flags |= mod_cache_ts_ext
	}
	if val.resolved_using_extra_ext {
		flags |= mod_cache_extra_ext
	}
	if val.is_external_library_import {
		flags |= mod_cache_external
	}
	ext_code := ext_str_to_code(val.extension)
	needs_fallback_ext := val.extension.len > 0 && ext_code == 0
	mut ex_idx := i32(-1)
	if val.package_id.name.len > 0 || val.original_path.len > 0 || val.alternate_result.len > 0
		|| val.resolution_diagnostics.len > 0 || needs_fallback_ext {
		if extras.cap == 0 {
			extras = []ResolvedModuleExtra{cap: 16}
		}
		ex_idx = i32(extras.len)
		extras << ResolvedModuleExtra{
			package_id:             val.package_id
			original_path:          val.original_path
			alternate_result:       val.alternate_result
			fallback_ext:           if needs_fallback_ext { val.extension } else { '' }
			resolution_diagnostics: val.resolution_diagnostics
		}
	}
	return val.resolved_file_name, ext_code, flags, ex_idx
}

@[inline]
fn unpack_resolved_module_fields(resolved_file_name string, ext_code u8, flags u8, extra_idx i32, extras []ResolvedModuleExtra, mut out ResolvedModule) {
	out.resolved_file_name = resolved_file_name
	out.resolved_using_ts_extension = (flags & mod_cache_ts_ext) != 0
	out.resolved_using_extra_ext = (flags & mod_cache_extra_ext) != 0
	out.is_external_library_import = (flags & mod_cache_external) != 0
	if extra_idx >= 0 {
		ex := &extras[extra_idx]
		out.extension = if ext_code != 0 { ext_code_to_str(ext_code) } else { ex.fallback_ext }
		out.package_id = ex.package_id
		out.original_path = ex.original_path
		out.alternate_result = ex.alternate_result
		out.resolution_diagnostics = ex.resolution_diagnostics
	} else {
		out.extension = ext_code_to_str(ext_code)
		clear_resolved_module_extra_if_dirty(mut out)
	}
}

@[direct_array_access]
fn (mut r ModuleResolver) get_cached_module_into_ex(containing_dir string, module_name string, mode ResolutionMode, redirect_name string, fs_gen u32, ctx_sig u64, mut out ResolvedModule) u8 {
	m := int(mode)
	h := hash_module_cache_key_ex(containing_dir, module_name, m, redirect_name, ctx_sig)
	si := int(h & u64(resolver_cache_shards - 1))
	if !r.single_threaded {
		r.mod_shards[si].mu.rlock()
	}
	mut idx_plus1 := r.mod_shards[si].heads.get_or_default(h, 0)
	for idx_plus1 != 0 {
		item := &r.mod_shards[si].entries[idx_plus1 - 1]
		if item.hash == h && item.fs_gen == fs_gen && item.ctx_sig == ctx_sig
			&& int(item.mode) == m && item.module_name == module_name
			&& item.containing_dir == containing_dir && item.redirect_name == redirect_name {
			if (item.flags & mod_cache_empty) != 0 {
				if !r.single_threaded {
					r.mod_shards[si].mu.runlock()
				}
				clear_resolved_module_if_dirty(mut out)
				return 1
			}
			unpack_resolved_module_fields(item.resolved_file_name, item.ext_code, item.flags,
				item.extra_idx, r.mod_shards[si].extras, mut out)
			if !r.single_threaded {
				r.mod_shards[si].mu.runlock()
			}
			return 2
		}
		idx_plus1 = int(item.next) + 1
	}
	if !r.single_threaded {
		r.mod_shards[si].mu.runlock()
	}
	return 0
}

@[direct_array_access]
fn (mut r ModuleResolver) get_cached_module_into(containing_dir string, module_name string, mode ResolutionMode, redirect_name string, mut out ResolvedModule) u8 {
	ctx_sig := if int(mode) >= 0 && int(mode) < 3 && redirect_name == '' {
		r.base_ctx_sigs[int(mode)]
	} else {
		combine_resolver_ctx_sig(r.base_opts_sig, compute_resolver_cond_sig(&r.compiler_options,
			mode))
	}
	return r.get_cached_module_into_ex(containing_dir, module_name, mode, redirect_name,
		u32(r.current_fs_generation()), ctx_sig, mut out)
}

@[direct_array_access]
pub fn (mut r ModuleResolver) get_cached_module(containing_dir string, module_name string, mode ResolutionMode, redirect_name string) ?ResolvedModule {
	mut out := ResolvedModule{}
	hit := r.get_cached_module_into(containing_dir, module_name, mode, redirect_name, mut
		out)
	if hit != 0 {
		return out
	}
	return none
}

@[direct_array_access; noinline]
fn (mut r ModuleResolver) set_cached_module_ptr_ex(containing_dir string, module_name string, mode ResolutionMode, redirect_name string, fs_gen u32, ctx_sig u64, val &ResolvedModule) {
	m := int(mode)
	h := hash_module_cache_key_ex(containing_dir, module_name, m, redirect_name, ctx_sig)
	si := int(h & u64(resolver_cache_shards - 1))
	if !r.single_threaded {
		r.mod_shards[si].mu.lock()
	}
	head_plus1 := r.mod_shards[si].heads.get_or_default(h, 0)
	mut cur := head_plus1
	for cur != 0 {
		mut item := &r.mod_shards[si].entries[cur - 1]
		if item.hash == h && item.ctx_sig == ctx_sig && int(item.mode) == m
			&& item.module_name == module_name && item.containing_dir == containing_dir
			&& item.redirect_name == redirect_name {
			if item.fs_gen == fs_gen {
				if !r.single_threaded {
					r.mod_shards[si].mu.unlock()
				}
				return
			}
			mut sh_upd := &r.mod_shards[si]
			rfn, ec, fl, ex_idx := pack_resolved_module_fields(val, mut sh_upd.extras)
			item.fs_gen = fs_gen
			item.resolved_file_name = rfn
			item.extra_idx = ex_idx
			item.ext_code = ec
			item.flags = fl
			if !r.single_threaded {
				sh_upd.mu.unlock()
			}
			return
		}
		cur = int(item.next) + 1
	}
	new_idx := r.mod_shards[si].entries.len
	mut sh := &r.mod_shards[si]
	rfn, ec, fl, ex_idx := pack_resolved_module_fields(val, mut sh.extras)
	mut slot := unsafe { res_entries_alloc_slot(mut sh.entries) }
	slot.hash = h
	slot.fs_gen = fs_gen
	slot.ctx_sig = ctx_sig
	slot.containing_dir = containing_dir.clone()
	slot.module_name = module_name.clone()
	slot.redirect_name = redirect_name
	slot.resolved_file_name = rfn
	slot.next = i32(head_plus1 - 1)
	slot.extra_idx = ex_idx
	slot.mode = u8(m)
	slot.ext_code = ec
	slot.flags = fl
	sh.heads.set(h, new_idx + 1)
	if !r.single_threaded {
		sh.mu.unlock()
	}
}

@[direct_array_access]
fn (mut r ModuleResolver) set_cached_module_ptr(containing_dir string, module_name string, mode ResolutionMode, redirect_name string, val &ResolvedModule) {
	ctx_sig := if int(mode) >= 0 && int(mode) < 3 && redirect_name == '' {
		r.base_ctx_sigs[int(mode)]
	} else {
		combine_resolver_ctx_sig(r.base_opts_sig, compute_resolver_cond_sig(&r.compiler_options,
			mode))
	}
	r.set_cached_module_ptr_ex(containing_dir, module_name, mode, redirect_name, u32(r.current_fs_generation()),
		ctx_sig, val)
}

@[direct_array_access]
fn (mut r ModuleResolver) set_cached_module(containing_dir string, module_name string, mode ResolutionMode, redirect_name string, val ResolvedModule) {
	r.set_cached_module_ptr(containing_dir, module_name, mode, redirect_name, &val)
}

@[direct_array_access; inline]
fn hash_nonrel_cache_key(chain_sig u64, chain_len int, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string) u64 {
	mut h := chain_sig ^ u64(chain_len)
	h *= 1099511628211
	h = fnv_hash64_str(h, scope_dir)
	h ^= if in_nm { u64(1) } else { u64(2) }
	h *= 1099511628211
	h = fnv_hash64_str(h, module_name)
	h ^= u64(u32(mode))
	h *= 1099511628211
	h = fnv_hash64_str(h, redirect_name)
	return h
}

@[direct_array_access; inline]
fn hash_nonrel_cache_key_ex(chain_sig u64, chain_len int, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string, ctx_sig u64) u64 {
	mut h := hash_nonrel_cache_key(chain_sig, chain_len, scope_dir, in_nm, module_name,
		mode, redirect_name)
	h = mem.hash_u64(h ^ ctx_sig)
	return h
}

@[direct_array_access]
fn (mut r ModuleResolver) get_cached_nonrel_into_ex(chain_sig u64, chain_len int, top_nm string, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string, fs_gen u32, ctx_sig u64, mut out ResolvedModule) u8 {
	h := hash_nonrel_cache_key_ex(chain_sig, chain_len, scope_dir, in_nm, module_name,
		mode, redirect_name, ctx_sig)
	si := int(h & u64(resolver_cache_shards - 1))
	if !r.single_threaded {
		r.nonrel_shards[si].mu.rlock()
	}
	mut cur := r.nonrel_shards[si].heads.get_or_default(h, 0)
	for cur != 0 {
		item := &r.nonrel_shards[si].entries[cur - 1]
		if item.hash == h && item.fs_gen == fs_gen && item.ctx_sig == ctx_sig
			&& item.chain_sig == chain_sig && item.chain_len == chain_len
			&& item.in_nm == in_nm && int(item.mode) == mode && item.module_name == module_name
			&& item.top_nm == top_nm && item.scope_dir == scope_dir
			&& item.redirect_name == redirect_name {
			if (item.flags & mod_cache_empty) != 0 {
				if !r.single_threaded {
					r.nonrel_shards[si].mu.runlock()
				}
				clear_resolved_module_if_dirty(mut out)
				return 1
			}
			unpack_resolved_module_fields(item.resolved_file_name, item.ext_code, item.flags,
				item.extra_idx, r.nonrel_shards[si].extras, mut out)
			if !r.single_threaded {
				r.nonrel_shards[si].mu.runlock()
			}
			return 2
		}
		cur = int(item.next) + 1
	}
	if !r.single_threaded {
		r.nonrel_shards[si].mu.runlock()
	}
	return 0
}

@[direct_array_access]
fn (mut r ModuleResolver) get_cached_nonrel_into(chain_sig u64, chain_len int, top_nm string, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string, mut out ResolvedModule) u8 {
	ctx_sig := if mode >= 0 && mode < 3 && redirect_name == '' {
		r.base_ctx_sigs[mode]
	} else {
		combine_resolver_ctx_sig(r.base_opts_sig, compute_resolver_cond_sig(&r.compiler_options,
			unsafe { ResolutionMode(mode) }))
	}
	return r.get_cached_nonrel_into_ex(chain_sig, chain_len, top_nm, scope_dir, in_nm,
		module_name, mode, redirect_name, u32(r.current_fs_generation()), ctx_sig, mut out)
}

@[direct_array_access; noinline]
fn (mut r ModuleResolver) set_cached_nonrel_ptr_ex(chain_sig u64, chain_len int, top_nm string, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string, fs_gen u32, ctx_sig u64, val &ResolvedModule) {
	h := hash_nonrel_cache_key_ex(chain_sig, chain_len, scope_dir, in_nm, module_name,
		mode, redirect_name, ctx_sig)
	si := int(h & u64(resolver_cache_shards - 1))
	if !r.single_threaded {
		r.nonrel_shards[si].mu.lock()
	}
	head_plus1 := r.nonrel_shards[si].heads.get_or_default(h, 0)
	mut cur := head_plus1
	for cur != 0 {
		mut item := &r.nonrel_shards[si].entries[cur - 1]
		if item.hash == h && item.ctx_sig == ctx_sig && item.chain_sig == chain_sig
			&& item.chain_len == chain_len && item.in_nm == in_nm && int(item.mode) == mode
			&& item.module_name == module_name && item.top_nm == top_nm
			&& item.scope_dir == scope_dir && item.redirect_name == redirect_name {
			if item.fs_gen == fs_gen {
				if !r.single_threaded {
					r.nonrel_shards[si].mu.unlock()
				}
				return
			}
			mut sh_upd := &r.nonrel_shards[si]
			rfn, ec, fl, ex_idx := pack_resolved_module_fields(val, mut sh_upd.extras)
			item.fs_gen = fs_gen
			item.resolved_file_name = rfn
			item.extra_idx = ex_idx
			item.ext_code = ec
			item.flags = fl
			if !r.single_threaded {
				sh_upd.mu.unlock()
			}
			return
		}
		cur = int(item.next) + 1
	}
	new_idx := r.nonrel_shards[si].entries.len
	mut sh := &r.nonrel_shards[si]
	rfn, ec, fl, ex_idx := pack_resolved_module_fields(val, mut sh.extras)
	mut slot := unsafe { res_entries_alloc_slot(mut sh.entries) }
	slot.hash = h
	slot.fs_gen = fs_gen
	slot.ctx_sig = ctx_sig
	slot.chain_sig = chain_sig
	slot.chain_len = chain_len
	slot.top_nm = top_nm
	slot.scope_dir = scope_dir
	slot.module_name = module_name.clone()
	slot.redirect_name = redirect_name
	slot.resolved_file_name = rfn
	slot.next = i32(head_plus1 - 1)
	slot.extra_idx = ex_idx
	slot.mode = u8(mode)
	slot.in_nm = in_nm
	slot.ext_code = ec
	slot.flags = fl
	sh.heads.set(h, new_idx + 1)
	if !r.single_threaded {
		sh.mu.unlock()
	}
}

@[direct_array_access]
fn (mut r ModuleResolver) set_cached_nonrel_ptr(chain_sig u64, chain_len int, top_nm string, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string, val &ResolvedModule) {
	ctx_sig := if mode >= 0 && mode < 3 && redirect_name == '' {
		r.base_ctx_sigs[mode]
	} else {
		combine_resolver_ctx_sig(r.base_opts_sig, compute_resolver_cond_sig(&r.compiler_options,
			unsafe { ResolutionMode(mode) }))
	}
	r.set_cached_nonrel_ptr_ex(chain_sig, chain_len, top_nm, scope_dir, in_nm, module_name,
		mode, redirect_name, u32(r.current_fs_generation()), ctx_sig, val)
}

@[direct_array_access]
fn (mut r ModuleResolver) get_cached_nonrel(chain_sig u64, chain_len int, top_nm string, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string) ?ResolvedModule {
	mut out := ResolvedModule{}
	hit := r.get_cached_nonrel_into(chain_sig, chain_len, top_nm, scope_dir, in_nm, module_name,
		mode, redirect_name, mut out)
	if hit != 0 {
		return out
	}
	return none
}

@[direct_array_access]
fn (mut r ModuleResolver) set_cached_nonrel(chain_sig u64, chain_len int, top_nm string, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string, val ResolvedModule) {
	r.set_cached_nonrel_ptr(chain_sig, chain_len, top_nm, scope_dir, in_nm, module_name,
		mode, redirect_name, &val)
}

pub fn (mut r ModuleResolver) get_parsed_patterns_for_paths(opts &CompilerOptions) ParsedPatterns {
	if p := opts.paths {
		if opts.paths_base_path == r.compiler_options.paths_base_path
			&& opts.base_url == r.compiler_options.base_url {
			if stdatomic.load_u64(&r.paths_parsed_atomic) != 0 {
				return r.parsed_patterns
			}
			r.paths_once_mu.lock()
			if !r.paths_parsed {
				r.parsed_patterns = try_parse_patterns_val(p)
				r.paths_parsed = true
				stdatomic.store_u64(&r.paths_parsed_atomic, 1)
			}
			res := r.parsed_patterns
			r.paths_once_mu.unlock()
			return res
		}
		return try_parse_patterns_val(p)
	}
	return ParsedPatterns{}
}

const empty_trace_entries = []TraceEntry{}
const empty_nm_chain = []NmDirPair{}

@[direct_array_access; inline]
fn str_slice_contains(arr []string, target string) bool {
	for s in arr {
		if s == target {
			return true
		}
	}
	return false
}

pub fn get_conditions(options &CompilerOptions, resolution_mode ResolutionMode) []string {
	mr := options.get_module_resolution_kind()
	mut mode := resolution_mode
	if mode == .none_ && mr == .bundler {
		mode = .esnext
	}
	is_esm := mode == .esnext
	has_types := options.no_dts_resolution != .ts_true
	has_node := mr != .bundler
	if custom := options.custom_conditions {
		if custom.len > 0 {
			mut conds := []string{cap: 3 + custom.len}
			conds << if is_esm { 'import' } else { 'require' }
			if has_types {
				conds << 'types'
			}
			if has_node {
				conds << 'node'
			}
			for c in custom {
				conds << c
			}
			return conds
		}
	}
	mt := get_module_static_tables()
	if is_esm {
		if has_types {
			return if has_node { mt.conds_import_types_node } else { mt.conds_import_types }
		}
		return if has_node { mt.conds_import_node } else { mt.conds_import }
	}
	if has_types {
		return if has_node { mt.conds_require_types_node } else { mt.conds_require_types }
	}
	return if has_node { mt.conds_require_node } else { mt.conds_require }
}

fn resolution_kind_trace_name(k ModuleResolutionKind) string {
	return match k {
		.node16 { 'Node16' }
		.nodenext { 'NodeNext' }
		.bundler { 'Bundler' }
		.node10 { 'Node10' }
		.classic { 'Classic' }
		.unknown { 'Bundler' }
	}
}

fn format_conditions_trace(conditions []string) string {
	if conditions.len == 0 {
		return ''
	}
	mut sb := strings.new_builder(conditions.len * 10)
	sb.write_u8(`'`)
	sb.write_string(conditions[0])
	sb.write_u8(`'`)
	for i in 1 .. conditions.len {
		sb.write_string(", '")
		sb.write_string(conditions[i])
		sb.write_u8(`'`)
	}
	return unsafe { sb.str_and_free() }
}

fn format_extensions_trace(exts int) string {
	mut parts := []string{cap: 4}
	if (exts & ext_flag_ts) != 0 {
		parts << 'TypeScript'
	}
	if (exts & ext_flag_js) != 0 {
		parts << 'JavaScript'
	}
	if (exts & ext_flag_dts) != 0 {
		parts << 'Declaration'
	}
	if (exts & ext_flag_json) != 0 {
		parts << 'JSON'
	}
	return parts.join(', ')
}

fn get_node_resolution_features(options &CompilerOptions) int {
	mut features := match options.get_module_resolution_kind() {
		.node16 { feature_node16_default }
		.nodenext { feature_nodenext_default }
		.bundler { feature_bundler_default }
		else { 0 }
	}
	if options.resolve_package_json_exports == .ts_true {
		features |= feature_exports
	} else if options.resolve_package_json_exports == .ts_false {
		features &= ~feature_exports
	}
	if options.resolve_package_json_imports == .ts_true {
		features |= feature_imports
	} else if options.resolve_package_json_imports == .ts_false {
		features &= ~feature_imports
	}
	return features
}

pub fn (mut r ModuleResolver) resolve_module_name(module_name string, containing_file string, resolution_mode ResolutionMode, redirect ?ResolvedProjectRef) (ResolvedModule, []TraceEntry) {
	mut out := ResolvedModule{}
	traces := r.resolve_module_name_with_traces_into(module_name, containing_file, resolution_mode,
		redirect, mut out)
	return out, traces
}

// resolve_module_name_into resolves a module specifier directly into `out` without returning a value tuple,
// returning true when resolved (or false when unresolved).
pub fn (mut r ModuleResolver) resolve_module_name_into(module_name string, containing_file string, resolution_mode ResolutionMode, redirect ?ResolvedProjectRef, mut out ResolvedModule) bool {
	_ = r.resolve_module_name_with_traces_into(module_name, containing_file, resolution_mode,
		redirect, mut out)
	return out.is_resolved()
}

struct ModInflightAcquire {
	slot     &ModInflightSlot = unsafe { nil }
	waited   bool
	cache_ok bool
}

struct NonRelInflightAcquire {
	slot      &NonRelInflightSlot = unsafe { nil }
	waited    bool
	cache_hit u8
}

fn (mut r ModuleResolver) acquire_or_wait_mod_inflight(h u64, fs_gen u32, ctx_sig u64, containing_dir string, module_name string, mode ResolutionMode, redirect_name string, mut out ResolvedModule) ModInflightAcquire {
	msi := int(h & resolver_inflight_mask)
	m := u8(int(mode))
	mut sh := &r.mod_inflight_shards[msi]
	sh.mu.lock()
	if sh.active.len > 0 {
		for idx in 0 .. sh.active.len {
			mut s := sh.active[idx]
			if s.hash == h && s.fs_gen == fs_gen && s.ctx_sig == ctx_sig && s.mode == m
				&& s.module_name == module_name && s.containing_dir == containing_dir
				&& s.redirect_name == redirect_name {
				if isnil(s.sem) {
					s.sem = sync.new_semaphore()
				}
				s.waiters++
				s.pending_refs++
				sem := s.sem
				sh.mu.unlock()
				sem.wait()
				sh.mu.lock()
				s.pending_refs--
				if s.pending_refs == 0 {
					sh.free_slots << s
				}
				sh.mu.unlock()
				hit := r.get_cached_module_into_ex(containing_dir, module_name, mode,
					redirect_name, fs_gen, ctx_sig, mut out)
				return ModInflightAcquire{
					waited:   true
					cache_ok: hit != 0
				}
			}
		}
	}
	mut slot := if sh.free_slots.len > 0 {
		popped := sh.free_slots[sh.free_slots.len - 1]
		sh.free_slots.len--
		popped
	} else {
		&ModInflightSlot{}
	}
	slot.hash = h
	slot.fs_gen = fs_gen
	slot.ctx_sig = ctx_sig
	slot.containing_dir = containing_dir
	slot.module_name = module_name
	slot.redirect_name = redirect_name
	slot.mode = m
	slot.waiters = 0
	slot.pending_refs = 0
	sh.active << slot
	sh.mu.unlock()
	return ModInflightAcquire{
		slot: slot
	}
}

fn (mut r ModuleResolver) complete_mod_inflight(h u64, slot_in &ModInflightSlot) {
	if isnil(slot_in) {
		return
	}
	mut slot := unsafe { slot_in }
	msi := int(h & resolver_inflight_mask)
	mut sh := &r.mod_inflight_shards[msi]
	sh.mu.lock()
	for idx, s in sh.active {
		if s == slot {
			last := sh.active.len - 1
			if idx != last {
				sh.active[idx] = sh.active[last]
			}
			sh.active.len--
			break
		}
	}
	w := slot.waiters
	sem := slot.sem
	slot.containing_dir = ''
	slot.module_name = ''
	slot.redirect_name = ''
	if slot.pending_refs == 0 {
		sh.free_slots << slot
	}
	sh.mu.unlock()
	if w > 0 && !isnil(sem) {
		for _ in 0 .. w {
			sem.post()
		}
	}
}

fn (mut r ModuleResolver) acquire_or_wait_nonrel_inflight(h u64, fs_gen u32, ctx_sig u64, chain_sig u64, chain_len int, top_nm string, scope_dir string, in_nm bool, module_name string, mode int, redirect_name string, mut out ResolvedModule) NonRelInflightAcquire {
	nrsi := int(h & resolver_inflight_mask)
	m := u8(mode)
	mut sh := &r.nonrel_inflight_shards[nrsi]
	sh.mu.lock()
	if sh.active.len > 0 {
		for idx in 0 .. sh.active.len {
			mut s := sh.active[idx]
			if s.hash == h && s.fs_gen == fs_gen && s.ctx_sig == ctx_sig
				&& s.chain_sig == chain_sig && s.chain_len == chain_len && s.in_nm == in_nm
				&& s.mode == m && s.module_name == module_name && s.top_nm == top_nm
				&& s.scope_dir == scope_dir && s.redirect_name == redirect_name {
				if isnil(s.sem) {
					s.sem = sync.new_semaphore()
				}
				s.waiters++
				s.pending_refs++
				sem := s.sem
				sh.mu.unlock()
				sem.wait()
				sh.mu.lock()
				s.pending_refs--
				if s.pending_refs == 0 {
					sh.free_slots << s
				}
				sh.mu.unlock()
				hit := r.get_cached_nonrel_into_ex(chain_sig, chain_len, top_nm, scope_dir,
					in_nm, module_name, mode, redirect_name, fs_gen, ctx_sig, mut out)
				return NonRelInflightAcquire{
					waited:    true
					cache_hit: hit
				}
			}
		}
	}
	mut slot := if sh.free_slots.len > 0 {
		popped := sh.free_slots[sh.free_slots.len - 1]
		sh.free_slots.len--
		popped
	} else {
		&NonRelInflightSlot{}
	}
	slot.hash = h
	slot.fs_gen = fs_gen
	slot.ctx_sig = ctx_sig
	slot.chain_sig = chain_sig
	slot.chain_len = chain_len
	slot.top_nm = top_nm
	slot.scope_dir = scope_dir
	slot.module_name = module_name
	slot.redirect_name = redirect_name
	slot.mode = m
	slot.in_nm = in_nm
	slot.waiters = 0
	slot.pending_refs = 0
	sh.active << slot
	sh.mu.unlock()
	return NonRelInflightAcquire{
		slot: slot
	}
}

fn (mut r ModuleResolver) complete_nonrel_inflight(h u64, slot_in &NonRelInflightSlot) {
	if isnil(slot_in) {
		return
	}
	mut slot := unsafe { slot_in }
	nrsi := int(h & resolver_inflight_mask)
	mut sh := &r.nonrel_inflight_shards[nrsi]
	sh.mu.lock()
	for idx, s in sh.active {
		if s == slot {
			last := sh.active.len - 1
			if idx != last {
				sh.active[idx] = sh.active[last]
			}
			sh.active.len--
			break
		}
	}
	w := slot.waiters
	sem := slot.sem
	slot.top_nm = ''
	slot.scope_dir = ''
	slot.module_name = ''
	slot.redirect_name = ''
	if slot.pending_refs == 0 {
		sh.free_slots << slot
	}
	sh.mu.unlock()
	if w > 0 && !isnil(sem) {
		for _ in 0 .. w {
			sem.post()
		}
	}
}

fn (mut r ModuleResolver) resolve_module_name_with_traces_into(module_name string, containing_file string, resolution_mode ResolutionMode, redirect ?ResolvedProjectRef, mut out ResolvedModule) []TraceEntry {
	containing_dir, dir_borrowed := res_dir_view_checked(containing_file)
	redirect_name := if red := redirect { red.config_name } else { '' }
	trace_enabled := r.compiler_options.trace_resolution.is_true()
	opts_ptr := if red := redirect {
		&red.compiler_options
	} else {
		&r.compiler_options
	}
	mut cur_fs_gen := u32(r.current_fs_generation())
	ctx_sig := if redirect == none && int(resolution_mode) >= 0 && int(resolution_mode) < 3 {
		r.base_ctx_sigs[int(resolution_mode)]
	} else {
		opts_sig := if redirect != none {
			compute_resolver_opts_sig(opts_ptr, r.typings_location, r.extra_extensions)
		} else {
			r.base_opts_sig
		}
		cond_sig := compute_resolver_cond_sig(opts_ptr, resolution_mode)
		combine_resolver_ctx_sig(opts_sig, cond_sig)
	}

	if !trace_enabled {
		if r.get_cached_module_into_ex(containing_dir, module_name, resolution_mode, redirect_name,
			cur_fs_gen, ctx_sig, mut out) != 0 {
			res_free_unowned(containing_dir, dir_borrowed)
			return empty_trace_entries
		}
	}

	mut eff_kind := ModuleResolutionKind.unknown
	mut allow_js_opt := false
	mut no_dts := false
	mut resolve_json := false
	mut node_features := 0
	mut node_conds := []string{}
	eff_kind = if opts_ptr.module_resolution == .classic
		|| opts_ptr.module_resolution == .node10 {
		opts_ptr.module_resolution
	} else {
		opts_ptr.get_module_resolution_kind()
	}
	allow_js_opt = opts_ptr.get_allow_js()
	no_dts = opts_ptr.no_dts_resolution == .ts_true
	resolve_json = opts_ptr.get_resolve_json_module()
	if eff_kind == .bundler {
		node_features = get_node_resolution_features(opts_ptr)
	}
	effective_kind := eff_kind

	can_nonrel := !trace_enabled && effective_kind != .classic
		&& r.typings_location == '' && res_is_clean_abs_posix(containing_dir)
		&& !fs.is_external_module_name_relative(module_name) && !module_name.starts_with('#')
	mut mod_h := u64(0)
	mut mod_slot := unsafe { &ModInflightSlot(nil) }
	if !trace_enabled && !r.single_threaded && !can_nonrel {
		mod_h = hash_module_cache_key_ex(containing_dir, module_name, int(resolution_mode),
			redirect_name, ctx_sig)
		acq := r.acquire_or_wait_mod_inflight(mod_h, cur_fs_gen, ctx_sig, containing_dir,
			module_name, resolution_mode, redirect_name, mut out)
		if acq.waited && acq.cache_ok {
			res_free_unowned(containing_dir, dir_borrowed)
			return empty_trace_entries
		}
		mod_slot = acq.slot
		if acq.waited && !acq.cache_ok {
			cur_fs_gen = u32(r.current_fs_generation())
		}
	}

	mut nonrel_chain := unsafe { empty_nm_chain }
	mut has_nonrel_chain := false
	mut nonrel_chain_sig := u64(0)
	mut nonrel_chain_len := 0
	mut nonrel_top_nm := ''
	mut nonrel_scope_dir := ''
	mut nonrel_in_nm := false
	mut nr_h := u64(0)
	mut nr_slot := unsafe { &NonRelInflightSlot(nil) }
	if can_nonrel {
		mut has_nm_seg := false
		nonrel_chain, nonrel_chain_sig, nonrel_top_nm, nonrel_scope_dir, has_nm_seg = r.get_or_build_nm_chain_full(containing_dir)
		has_nonrel_chain = true
		nonrel_chain_len = nonrel_chain.len
		if nonrel_scope_dir != '' {
			nonrel_in_nm = allow_js_opt && has_nm_seg
		}
		nr_h = hash_nonrel_cache_key_ex(nonrel_chain_sig, nonrel_chain_len, nonrel_scope_dir,
			nonrel_in_nm, module_name, int(resolution_mode), redirect_name, ctx_sig)
		nr_hit := r.get_cached_nonrel_into_ex(nonrel_chain_sig, nonrel_chain_len, nonrel_top_nm,
			nonrel_scope_dir, nonrel_in_nm, module_name, int(resolution_mode), redirect_name,
			cur_fs_gen, ctx_sig, mut out)
		if nr_hit != 0 {
			r.set_cached_module_ptr_ex(containing_dir, module_name, resolution_mode, redirect_name,
				cur_fs_gen, ctx_sig, if nr_hit == 1 {
					unsafe { &ResolvedModule(nil) }
				} else {
					&out
				})
			res_free_unowned(containing_dir, dir_borrowed)
			return empty_trace_entries
		}
		if !r.single_threaded {
			nr_acq := r.acquire_or_wait_nonrel_inflight(nr_h, cur_fs_gen, ctx_sig, nonrel_chain_sig,
				nonrel_chain_len, nonrel_top_nm, nonrel_scope_dir, nonrel_in_nm, module_name,
				int(resolution_mode), redirect_name, mut out)
			if nr_acq.waited && nr_acq.cache_hit != 0 {
				r.set_cached_module_ptr_ex(containing_dir, module_name, resolution_mode,
					redirect_name, cur_fs_gen, ctx_sig, if nr_acq.cache_hit == 1 {
						unsafe { &ResolvedModule(nil) }
					} else {
						&out
					})
				res_free_unowned(containing_dir, dir_borrowed)
				return empty_trace_entries
			}
			nr_slot = nr_acq.slot
			if nr_acq.waited && nr_acq.cache_hit == 0 {
				cur_fs_gen = u32(r.current_fs_generation())
			}
		}
	}
	if eff_kind != .node10 && eff_kind != .classic {
		node_conds = get_conditions(opts_ptr, resolution_mode)
	}

	mut traces := unsafe { empty_trace_entries }
	if _unlikely_(trace_enabled) {
		traces = r.init_module_trace_header(module_name, containing_file, redirect, effective_kind)
	}

	mut state := ResolutionState{
		resolver:             unsafe { r }
		trace_enabled:        trace_enabled
		name:                 module_name
		containing_directory: containing_dir
		compiler_options:     unsafe { opts_ptr }
		nm_chain:             nonrel_chain
		has_nm_chain:         has_nonrel_chain
	}
	if no_dts {
		state.extensions = ext_flag_impl
	} else {
		state.extensions = ext_flag_ts | ext_flag_js | ext_flag_dts
	}
	if resolve_json {
		state.extensions |= ext_flag_json
	}

	mut result := ResolvedModule{}
	match effective_kind {
		.node16 {
			state.features = feature_node16_default
			state.esm_mode = resolution_mode == .esnext
			state.conditions = node_conds
			if _unlikely_(trace_enabled) {
				state.trace(6402, if state.esm_mode { 'ESM' } else { 'CJS' }, format_conditions_trace(state.conditions))
			}
			result = state.resolve_node_like()
		}
		.nodenext {
			state.features = feature_nodenext_default
			state.esm_mode = resolution_mode == .esnext
			state.conditions = node_conds
			if _unlikely_(trace_enabled) {
				state.trace(6402, if state.esm_mode { 'ESM' } else { 'CJS' }, format_conditions_trace(state.conditions))
			}
			result = state.resolve_node_like()
		}
		.bundler {
			state.features = node_features
			state.conditions = node_conds
			if _unlikely_(trace_enabled) {
				state.trace(6402, if state.esm_mode { 'ESM' } else { 'CJS' }, format_conditions_trace(state.conditions))
			}
			result = state.resolve_node_like()
		}
		.node10 {
			state.features = 0
			state.esm_mode = false
			result = state.resolve_node_like()
		}
		.classic {
			result = state.resolve_classic()
		}
		.unknown {
			state.features = feature_bundler_default
			state.conditions = node_conds
			if _unlikely_(trace_enabled) {
				state.trace(6402, if state.esm_mode { 'ESM' } else { 'CJS' }, format_conditions_trace(state.conditions))
			}
			result = state.resolve_node_like()
		}
	}

	if _unlikely_(trace_enabled) {
		append_module_trace_result(mut traces, state.traces, module_name, &result)
	}

	if r.typings_location == '' || fs.is_external_module_name_relative(module_name)
		|| (result.resolved_file_name != '' && (fs.has_ts_file_extension(result.resolved_file_name)
			|| fs.has_json_file_extension(result.resolved_file_name))) {
		if !trace_enabled {
			if can_nonrel {
				r.set_cached_nonrel_ptr_ex(nonrel_chain_sig, nonrel_chain_len, nonrel_top_nm,
					nonrel_scope_dir, nonrel_in_nm, module_name, int(resolution_mode),
					redirect_name, cur_fs_gen, ctx_sig, &result)
				r.complete_nonrel_inflight(nr_h, nr_slot)
			}
			r.set_cached_module_ptr_ex(containing_dir, module_name, resolution_mode, redirect_name,
				cur_fs_gen, ctx_sig, &result)
			if !can_nonrel {
				r.complete_mod_inflight(mod_h, mod_slot)
			}
		} else {
			if can_nonrel {
				r.set_cached_nonrel_ptr_ex(nonrel_chain_sig, nonrel_chain_len, nonrel_top_nm,
					nonrel_scope_dir, nonrel_in_nm, module_name, int(resolution_mode),
					redirect_name, cur_fs_gen, ctx_sig, &result)
			}
			r.set_cached_module_ptr_ex(containing_dir, module_name, resolution_mode, redirect_name,
				cur_fs_gen, ctx_sig, &result)
		}
		res_free_unowned(containing_dir, dir_borrowed)
		if is_empty_unresolved_module(&result) {
			clear_resolved_module_if_dirty(mut out)
		} else {
			out = result
		}
		return traces
	}

	final_result := r.try_resolve_from_typings_location(module_name, containing_dir, result,
		trace_enabled)
	if !trace_enabled {
		if can_nonrel {
			r.set_cached_nonrel_ptr_ex(nonrel_chain_sig, nonrel_chain_len, nonrel_top_nm,
				nonrel_scope_dir, nonrel_in_nm, module_name, int(resolution_mode),
				redirect_name, cur_fs_gen, ctx_sig, &final_result)
			r.complete_nonrel_inflight(nr_h, nr_slot)
		}
		r.set_cached_module_ptr_ex(containing_dir, module_name, resolution_mode, redirect_name,
			cur_fs_gen, ctx_sig, &final_result)
		if !can_nonrel {
			r.complete_mod_inflight(mod_h, mod_slot)
		}
	} else {
		if can_nonrel {
			r.set_cached_nonrel_ptr_ex(nonrel_chain_sig, nonrel_chain_len, nonrel_top_nm,
				nonrel_scope_dir, nonrel_in_nm, module_name, int(resolution_mode),
				redirect_name, cur_fs_gen, ctx_sig, &final_result)
		}
		r.set_cached_module_ptr_ex(containing_dir, module_name, resolution_mode, redirect_name,
			cur_fs_gen, ctx_sig, &final_result)
	}
	res_free_unowned(containing_dir, dir_borrowed)
	if is_empty_unresolved_module(&final_result) {
		clear_resolved_module_if_dirty(mut out)
	} else {
		out = final_result
	}
	return traces
}

pub fn (mut r ModuleResolver) resolve_config(module_name string, containing_file string) ResolvedModule {
	containing_dir, dir_borrowed := res_dir_view_checked(containing_file)
	opts := CompilerOptions{
		module_resolution: .nodenext
	}
	mut state := ResolutionState{
		resolver:             unsafe { r }
		name:                 module_name
		containing_directory: containing_dir
		is_config_lookup:     true
		extensions:           ext_flag_json
		features:             feature_nodenext_default
		esm_mode:             false
		conditions:           get_conditions(&opts, .commonjs)
		compiler_options:     unsafe { &opts }
	}
	res := state.resolve_node_like()
	res_free_unowned(containing_dir, dir_borrowed)
	return res
}

pub fn (mut r ModuleResolver) resolve_type_reference_directive(type_ref_name string, containing_file string, resolution_mode ResolutionMode, redirect ?ResolvedProjectRef) (ResolvedTypeReferenceDirective, []TraceEntry) {
	opts := if red := redirect { &red.compiler_options } else { &r.compiler_options }
	redirect_name := if red := redirect { red.config_name } else { '' }
	from_inferred := containing_file.ends_with('__inferred type names__.ts')
	mut containing_dir, mut dir_borrowed := res_dir_view_checked(containing_file)
	if from_inferred && opts.config_file_path != '' {
		cfg_dir, cfg_borrowed := res_dir_view_checked(opts.config_file_path)
		if cfg_dir != '' {
			res_free_unowned(containing_dir, dir_borrowed)
			containing_dir = cfg_dir
			dir_borrowed = cfg_borrowed
		} else {
			res_free_unowned(cfg_dir, cfg_borrowed)
		}
	}
	mr := opts.get_module_resolution_kind()
	effective_mode := if from_inferred && resolution_mode == .commonjs && mr == .bundler {
		ResolutionMode.none_
	} else {
		resolution_mode
	}
	trace_enabled := r.compiler_options.trace_resolution.is_true()

	mode_int := int(effective_mode)
	h := hash_type_ref_key(containing_dir, type_ref_name, mode_int, redirect_name, from_inferred)
	si := int(h & u64(resolver_cache_shards - 1))
	if !trace_enabled {
		if !r.single_threaded {
			r.type_shards[si].mu.rlock()
		}
		mut cur := r.type_shards[si].heads.get_or_default(h, 0)
		for cur != 0 {
			item := &r.type_shards[si].entries[cur - 1]
			if item.hash == h && int(item.mode) == mode_int
				&& item.from_inferred == from_inferred && item.type_ref_name == type_ref_name
				&& item.containing_dir == containing_dir && item.redirect_name == redirect_name {
				cached := item.val
				if !r.single_threaded {
					r.type_shards[si].mu.runlock()
				}
				res_free_unowned(containing_dir, dir_borrowed)
				return cached, empty_trace_entries
			}
			cur = int(item.next) + 1
		}
		if !r.single_threaded {
			r.type_shards[si].mu.runlock()
		}
	}

	type_roots, from_config := opts.get_effective_type_roots(r.current_directory)
	mut state := ResolutionState{
		resolver:             unsafe { r }
		trace_enabled:        trace_enabled
		name:                 type_ref_name
		containing_directory: containing_dir
		extensions:           ext_flag_dts
		compiler_options:     unsafe { opts }
	}
	if _unlikely_(trace_enabled) {
		state.trace(6116, type_ref_name, containing_file, type_roots.join(','))
	}
	if mr == .node16 || mr == .nodenext || mr == .bundler {
		state.features = match mr {
			.node16 { feature_node16_default }
			.nodenext { feature_nodenext_default }
			else { get_node_resolution_features(opts) }
		}
		state.esm_mode = (mr == .node16 || mr == .nodenext) && effective_mode == .esnext
		state.conditions = get_conditions(opts, effective_mode)
	}

	res := state.resolve_type_reference_directive(type_roots, from_config, from_inferred)
	if _unlikely_(trace_enabled) {
		if !res.is_resolved() {
			state.trace(6120, type_ref_name)
		} else if res.package_id.name != '' {
			state.trace(6219, type_ref_name, res.resolved_file_name, res.package_id.str(),
				if res.primary { 'true' } else { 'false' })
		} else {
			state.trace(6119, type_ref_name, res.resolved_file_name, if res.primary {
				'true'
			} else {
				'false'
			})
		}
	}
	if !r.single_threaded {
		r.type_shards[si].mu.lock()
	}
	head_plus1 := r.type_shards[si].heads.get_or_default(h, 0)
	new_idx := r.type_shards[si].entries.len
	res_entries_push(mut r.type_shards[si].entries, TypeRefCacheItem{
		hash:           h
		containing_dir: containing_dir.clone()
		type_ref_name:  type_ref_name.clone()
		redirect_name:  redirect_name
		val:            res
		next:           i32(head_plus1 - 1)
		mode:           u8(mode_int)
		from_inferred:  from_inferred
	})
	r.type_shards[si].heads.set(h, new_idx + 1)
	if !r.single_threaded {
		r.type_shards[si].mu.unlock()
	}
	res_free_unowned(containing_dir, dir_borrowed)
	return res, state.traces
}

@[noinline]
fn (r &ModuleResolver) init_module_trace_header(module_name string, containing_file string, redirect ?ResolvedProjectRef, effective_kind ModuleResolutionKind) []TraceEntry {
	mut traces := []TraceEntry{cap: 16}
	traces << TraceEntry{
		code: 6086
		args: [module_name, containing_file]
	}
	mr_raw := if red := redirect {
		red.compiler_options.module_resolution
	} else {
		r.compiler_options.module_resolution
	}
	if mr_raw == .unknown {
		traces << TraceEntry{
			code: 6088
			args: [resolution_kind_trace_name(effective_kind)]
		}
	} else {
		traces << TraceEntry{
			code: 6087
			args: [resolution_kind_trace_name(effective_kind)]
		}
	}
	return traces
}

@[noinline]
fn append_module_trace_result(mut traces []TraceEntry, state_traces []TraceEntry, module_name string, result &ResolvedModule) {
	traces << state_traces
	if result.is_resolved() {
		if result.package_id.name != '' {
			traces << TraceEntry{
				code: 6218
				args: [module_name, result.resolved_file_name, result.package_id.str()]
			}
		} else {
			traces << TraceEntry{
				code: 6089
				args: [module_name, result.resolved_file_name]
			}
		}
	} else {
		traces << TraceEntry{
			code: 6090
			args: [module_name]
		}
	}
}

struct RawPkgJsonCacheEntry {
	pkg_dir    string
	exists     bool
	dir_exists bool
}

// collect_package_json_paths returns normalized realpaths of existing and missing package.json
// lookups recorded in package_json_cache (matching TS7 ensurePackageJsonsForState).
@[noinline]
pub fn (mut r ModuleResolver) collect_package_json_paths() ([]string, []string) {
	mut raw := []RawPkgJsonCacheEntry{}
	mut seen_dirs := map[string]bool{}
	for i in 0 .. package_json_cache_shards {
		r.package_json_cache.shards[i].mu.rlock()
		for _, item in r.package_json_cache.shards[i].dir_entries {
			if !isnil(item.entry) && item.entry.package_directory != ''
				&& item.entry.package_directory !in seen_dirs {
				seen_dirs[item.entry.package_directory] = true
				raw << RawPkgJsonCacheEntry{
					pkg_dir:    item.entry.package_directory
					exists:     item.entry.exists()
					dir_exists: item.entry.directory_exists
				}
			}
		}
		for _, entry in r.package_json_cache.shards[i].cache {
			if !isnil(entry) && entry.package_directory != ''
				&& entry.package_directory !in seen_dirs {
				seen_dirs[entry.package_directory] = true
				raw << RawPkgJsonCacheEntry{
					pkg_dir:    entry.package_directory
					exists:     entry.exists()
					dir_exists: entry.directory_exists
				}
			}
		}
		r.package_json_cache.shards[i].mu.runlock()
	}
	mut present := []string{}
	mut missing := []string{}
	for item in raw {
		pj := append_path_segment(item.pkg_dir, 'package.json')
		final_pj := if item.exists || item.dir_exists {
			fs.normalize_path(r.cached_realpath(pj))
		} else {
			pj
		}
		if item.exists {
			present << final_pj
		} else if final_pj.contains('/node_modules/') {
			missing << final_pj
		}
	}
	return dedup_sorted_strings(mut present), dedup_sorted_strings(mut missing)
}

@[noinline]
fn dedup_sorted_strings(mut arr []string) []string {
	if arr.len <= 1 {
		return arr
	}
	arr.sort()
	mut out := []string{cap: arr.len}
	mut prev := ''
	for i, s in arr {
		if i == 0 || s != prev {
			out << s
			prev = s
		}
	}
	return out
}

pub fn (mut r ModuleResolver) get_package_scope_for_path(directory string) ?&InfoCacheEntry {
	if !r.compiler_options.trace_resolution.is_true() && r.typings_location == '' {
		hit, cached := r.get_cached_pkg_scope(directory)
		if hit {
			return cached
		}
	}
	mut state := ResolutionState{
		resolver:             unsafe { r }
		trace_enabled:        r.compiler_options.trace_resolution.is_true()
		skip_pkg_cache_write: r.compiler_options.trace_resolution.is_true()
		compiler_options:     unsafe { &r.compiler_options }
	}
	return state.get_package_scope_for_path(directory)
}

pub fn (mut r ModuleResolver) get_default_resolution_mode_for_file(file_name string) ResolutionMode {
	mode, _ := r.get_default_resolution_mode_and_scope_dir(file_name)
	return mode
}

pub fn (mut r ModuleResolver) get_default_resolution_mode_and_scope_dir(file_name string) (ResolutionMode, string) {
	if fs.file_extension_is(file_name, fs.ext_mjs)
		|| fs.file_extension_is(file_name, fs.ext_mts)
		|| fs.file_extension_is(file_name, fs.ext_dmts) {
		return .esnext, ''
	}
	if fs.file_extension_is(file_name, fs.ext_cjs)
		|| fs.file_extension_is(file_name, fs.ext_cts)
		|| fs.file_extension_is(file_name, fs.ext_dcts) {
		return .commonjs, ''
	}
	mk := r.compiler_options.get_emit_module_kind()
	mr := r.compiler_options.get_module_resolution_kind()
	if mk == .node16 || mk == .node18 || mk == .node20 || mk == .nodenext
		|| mr == .node16 || mr == .nodenext {
		file_dir, file_dir_borrowed := res_dir_view_checked(file_name)
		scope_opt := r.get_package_scope_for_path(file_dir)
		res_free_unowned(file_dir, file_dir_borrowed)
		if scope := scope_opt {
			scope_dir := scope.package_directory
			if pkg := scope.contents {
				if pkg.fields.pkg_type.value == 'module' {
					return .esnext, scope_dir
				}
				return .commonjs, scope_dir
			}
			return .commonjs, scope_dir
		}
		return .commonjs, ''
	}
	if mk.is_non_node_esm() || mk == .preserve {
		return .esnext, ''
	}
	return .commonjs, ''
}

fn (mut r ModuleResolver) try_resolve_from_typings_location(module_name string, containing_dir string, original ResolvedModule, trace_enabled bool) ResolvedModule {
	if r.typings_location == '' || fs.is_external_module_name_relative(module_name) {
		return original
	}
	if original.resolved_file_name != '' && (fs.has_ts_file_extension(original.resolved_file_name)
		|| fs.has_json_file_extension(original.resolved_file_name)) {
		return original
	}
	mut state := ResolutionState{
		resolver:             unsafe { r }
		trace_enabled:        trace_enabled
		name:                 module_name
		containing_directory: containing_dir
		extensions:           ext_flag_dts
		compiler_options:     unsafe { &r.compiler_options }
	}
	global_res_opt := state.load_module_from_immediate_node_modules_directory(ext_flag_dts,
		r.typings_location, false)
	if global_res := global_res_opt {
		mut res := state.create_resolved_module(global_res, true)
		if original.resolution_diagnostics.len > 0 {
			mut combined := original.resolution_diagnostics.clone()
			combined << res.resolution_diagnostics
			res.resolution_diagnostics = combined
		}
		return res
	}
	return original
}

pub fn get_automatic_type_directive_names(options &CompilerOptions, host fs.VFS, current_dir string) []string {
	return get_automatic_type_directive_names_cached(options, host, current_dir, unsafe { nil })
}

pub fn (mut r ModuleResolver) get_automatic_type_directive_names(options &CompilerOptions, current_dir string) []string {
	return get_automatic_type_directive_names_cached(options, r.vfs, current_dir, r.package_json_cache)
}

fn get_automatic_type_directive_names_cached(options &CompilerOptions, host fs.VFS, current_dir string, pkg_cache &PackageJsonCache) []string {
	if !options.uses_wildcard_types() {
		if types := options.types {
			return types.clone()
		}
		return []string{}
	}
	mut wildcard_matches := []string{}
	type_roots, _ := options.get_effective_type_roots(current_dir)
	mut mut_host := unsafe { host }
	mut pcache := unsafe { pkg_cache }
	can_dir_cache := !isnil(pcache) && host.use_case_sensitive_file_names()
	for root in type_roots {
		if host.directory_exists(root) {
			entries := mut_host.get_accessible_entries(root)
			for dir in entries.directories {
				norm := fs.normalize_path(dir)
				pkg_dir := fs.combine_paths(root, norm)
				pkg_json_path := fs.combine_paths(pkg_dir, 'package.json')
				mut is_not_needed := false
				if !isnil(pcache) {
					if existing := pcache.get_by_dir(pkg_dir) {
						if pkg_c := existing.contents {
							is_not_needed = pkg_c.fields.typings.is_null
						}
						if !is_not_needed {
							base := fs.get_base_file_name(norm)
							if !base.starts_with('.') {
								wildcard_matches << base
							}
						}
						continue
					}
				}
				mut real_pkg_dir := ''
				if can_dir_cache && !isnil(pcache) && pkg_dir.len > 1 && res_is_clean_abs_posix(pkg_dir) {
					raw_rdir := mut_host.realpath(pkg_dir)
					if raw_rdir != '' && raw_rdir != pkg_dir && res_is_clean_abs_posix(raw_rdir) {
						real_pkg_dir = raw_rdir
						if existing_real := pcache.get_by_dir(real_pkg_dir) {
							heap_pkg_dir := res_heap_clone(pkg_dir)
							aliased := existing_real.with_package_directory(heap_pkg_dir)
							pcache.set_by_dir(heap_pkg_dir, aliased)
							if pkg_c := existing_real.contents {
								is_not_needed = pkg_c.fields.typings.is_null
							}
							if !is_not_needed {
								base := fs.get_base_file_name(norm)
								if !base.starts_with('.') {
									wildcard_matches << base
								}
							}
							continue
						}
					}
				}
				if contents := host.read_file(pkg_json_path) {
					fields, parseable := parse_package_json_selective(contents)
					is_not_needed = fields.typings.is_null
					if !isnil(pcache) {
						heap_pkg_dir := res_heap_clone(pkg_dir)
						entry := &InfoCacheEntry{
							package_directory: heap_pkg_dir
							directory_exists:  true
							dir_state:         2
							contents:          &PackageJson{
								fields:    fields
								parseable: parseable
							}
						}
						if can_dir_cache && pkg_dir.len > 1 && res_is_clean_abs_posix(pkg_dir) {
							stored := pcache.set_by_dir(heap_pkg_dir, entry)
							if real_pkg_dir != '' {
								heap_rdir := res_heap_clone(real_pkg_dir)
								pcache.set_by_dir(heap_rdir, stored.with_package_directory(heap_rdir))
							}
						} else {
							stored := pcache.set(pkg_json_path, entry)
							if can_dir_cache {
								pcache.set_by_dir(heap_pkg_dir, stored)
							}
						}
					}
				} else if !isnil(pcache) {
					heap_pkg_dir := res_heap_clone(pkg_dir)
					miss := &InfoCacheEntry{
						package_directory: heap_pkg_dir
						directory_exists:  true
						dir_state:         2
					}
					if can_dir_cache && pkg_dir.len > 1 && res_is_clean_abs_posix(pkg_dir) {
						pcache.set_by_dir(heap_pkg_dir, miss)
					} else {
						pcache.set(pkg_json_path, miss)
						if can_dir_cache {
							pcache.set_by_dir(heap_pkg_dir, miss)
						}
					}
				}
				if !is_not_needed {
					base := fs.get_base_file_name(norm)
					if !base.starts_with('.') {
						wildcard_matches << base
					}
				}
			}
		}
	}
	mut result := []string{}
	mut seen := map[string]bool{}
	if types := options.types {
		for t in types {
			if t == '*' {
				for wm in wildcard_matches {
					if !seen[wm] {
						seen[wm] = true
						result << wm
					}
				}
			} else if !seen[t] {
				seen[t] = true
				result << t
			}
		}
	}
	return result
}

// ============================================================================
// Internal ResolutionState
// ============================================================================

struct InternalResolved {
mut:
	path                     string
	extension                string
	package_id               PackageId
	original_path            string
	resolved_using_ts_ext    bool
	resolved_using_extra_ext bool
	is_explicit_null_block   bool
}

struct ResolutionState {
mut:
	resolver                     &ModuleResolver
	trace_enabled                bool
	skip_pkg_cache_write         bool
	traces                       []TraceEntry
	name                         string
	containing_directory         string
	is_config_lookup             bool
	features                     int
	esm_mode                     bool
	conditions                   []string
	extensions                   int
	compiler_options             &CompilerOptions = unsafe { nil }
	resolve_package_dir_only     bool
	candidate_ending_from_config bool
	paths_matched                bool
	resolved_package_directory   bool
	diagnostics                  []diag.Diagnostic
	nm_chain                     []NmDirPair
	has_nm_chain                 bool
	probe_nm                     [resolver_probe_cap]u8
	probe_cand                   [resolver_probe_cap]u8
	probe_sub                    [resolver_probe_cap]u8
	probe_exp                    [resolver_probe_cap]u8
	probe_pj                     [resolver_probe_cap]u8
	probe_ext                    [resolver_probe_cap]u8
	dir0_buf                     [resolver_dir_buf_cap]u8
	dir1_buf                     [resolver_dir_buf_cap]u8
	dir0_len                     int
	dir1_len                     int
	dir0_ent                     DirListingEntry
	dir1_ent                     DirListingEntry
	next_dir_slot                u8
	ext_probe_buf                [256]u8
	ext_files                    []string
	ext_files_sorted             bool
	ext_stem                     string
	ext_use_listed               bool
}

@[direct_array_access; inline]
fn (mut s ResolutionState) dir_listing_for(parent string) DirListingEntry {
	plen := parent.len
	if plen <= resolver_dir_buf_cap {
		if s.dir0_len == plen && plen > 0
			&& unsafe { mem.mem_eq_simd(&s.dir0_buf[0], parent.str, plen) } {
			return s.dir0_ent
		}
		if s.dir1_len == plen && plen > 0
			&& unsafe { mem.mem_eq_simd(&s.dir1_buf[0], parent.str, plen) } {
			return s.dir1_ent
		}
		ent := s.resolver.get_or_load_dir_listing(parent)
		if s.next_dir_slot == 0 {
			unsafe {
				vmemcpy(&s.dir0_buf[0], parent.str, plen)
			}
			s.dir0_len = plen
			s.dir0_ent = ent
			s.next_dir_slot = 1
		} else {
			unsafe {
				vmemcpy(&s.dir1_buf[0], parent.str, plen)
			}
			s.dir1_len = plen
			s.dir1_ent = ent
			s.next_dir_slot = 0
		}
		return ent
	}
	return s.resolver.get_or_load_dir_listing(parent)
}

@[inline]
fn (mut s ResolutionState) cached_dir_exists(path string) bool {
	if s.resolver.use_local_fs_cache && s.resolver.use_case_sensitive_file_names {
		trimmed := trim_trailing_sep_view(path)
		parent, base := split_parent_base_view(trimmed)
		if parent != '' && base != '' && !parent.ends_with('/node_modules')
			&& !parent.ends_with('/@types') {
			ent := s.dir_listing_for(parent)
			return ent.state == 2 && dir_listing_contains(ent.dirs, ent.sorted_dirs, base)
		}
	}
	return s.resolver.cached_dir_exists(path)
}

@[inline]
fn (mut s ResolutionState) cached_file_exists(path string) bool {
	if s.resolver.use_local_fs_cache && s.resolver.use_case_sensitive_file_names {
		parent, base := split_parent_base_view(path)
		if parent != '' && base != '' && !parent.ends_with('/node_modules')
			&& !parent.ends_with('/@types') {
			ent := s.dir_listing_for(parent)
			return ent.state == 2 && ent.files.len > 0
				&& dir_listing_contains(ent.files, ent.sorted_files, base)
		}
	}
	return s.resolver.cached_file_exists(path)
}

fn (mut s ResolutionState) trace(code u32, args ...string) {
	if s.trace_enabled {
		mut cloned := []string{cap: args.len}
		for a in args {
			cloned << a.clone()
		}
		s.traces << TraceEntry{
			code: code
			args: cloned
		}
	}
}

fn (mut s ResolutionState) resolve_type_reference_directive(type_roots []string, from_config bool, from_inferred bool) ResolvedTypeReferenceDirective {
	if type_roots.len > 0 {
		if _unlikely_(s.trace_enabled) {
			s.trace(6121, type_roots.join(', '))
		}
		for type_root in type_roots {
			candidate := s.get_candidate_from_type_root(type_root)
			if !s.cached_dir_exists(type_root) {
				if _unlikely_(s.trace_enabled) {
					s.trace(6148, type_root)
				}
				continue
			}
			if from_config {
				if r := s.load_module_from_file(ext_flag_dts, candidate) {
					if !r.is_explicit_null_block && r.path != '' {
						mut res := r
						pkg_dir := parse_node_module_from_path(res.path, false)
						if pkg_dir != '' {
							if pkg := s.get_package_json_info(pkg_dir) {
								res.package_id = s.get_package_id(res.path, pkg)
							}
						}
						return s.create_resolved_type_ref(res, true)
					}
				}
			}
			if r := s.load_node_module_from_directory(ext_flag_dts, candidate, true) {
				if !r.is_explicit_null_block && r.path != '' {
					return s.create_resolved_type_ref(r, true)
				}
			}
		}
	} else if _unlikely_(s.trace_enabled) {
		s.trace(6122)
	}
	if !from_config || !from_inferred {
		if _unlikely_(s.trace_enabled) {
			s.trace(6125, s.containing_directory)
		}
		if !fs.is_external_module_name_relative(s.name) {
			if r := s.load_module_from_nearest_node_modules_directory(false) {
				if !r.is_explicit_null_block && r.path != '' {
					return s.create_resolved_type_ref(r, false)
				}
			}
		} else {
			cand := normalize_path_for_cjs_resolution(s.containing_directory, s.name)
			if r := s.node_load_module_by_relative_name(ext_flag_dts, cand, true) {
				if !r.is_explicit_null_block && r.path != '' {
					return s.create_resolved_type_ref(r, false)
				}
			}
		}
	} else if _unlikely_(s.trace_enabled) {
		s.trace(6265)
	}
	return ResolvedTypeReferenceDirective{
		resolution_diagnostics: s.diagnostics
	}
}

fn (s &ResolutionState) get_candidate_from_type_root(type_root string) string {
	name_for_lookup := if type_root.ends_with('/node_modules/@types')
		|| type_root.ends_with('/node_modules/@types/') {
		mangle_scoped_package_name(s.name)
	} else {
		s.name
	}
	return fs.combine_paths(type_root, name_for_lookup)
}

fn (mut s ResolutionState) create_resolved_type_ref(r InternalResolved, primary bool) ResolvedTypeReferenceDirective {
	mut out := ResolvedTypeReferenceDirective{
		resolution_diagnostics:     s.diagnostics
		resolved_file_name:         r.path
		primary:                    primary
		package_id:                 r.package_id
		is_external_library_import: r.path.contains('/node_modules/')
	}
	if s.compiler_options.preserve_symlinks != .ts_true && r.path != '' {
		orig, real := s.get_original_and_resolved_file_name(r.path)
		if orig != '' {
			out.resolved_file_name = real
			out.original_path = orig
		}
	}
	return out
}

fn (mut s ResolutionState) resolve_classic() ResolvedModule {
	if r := s.try_load_module_using_optional_resolution_settings() {
		if r.is_explicit_null_block {
			return s.create_resolved_module(none, false)
		}
		return s.create_resolved_module_handling_symlink(r)
	}
	if fs.is_external_module_name_relative(s.name) {
		cand := fs.normalize_path(fs.combine_paths(s.containing_directory, s.name))
		if r := s.load_module_from_file(s.extensions, cand) {
			if !r.is_explicit_null_block {
				return s.create_resolved_module(r, r.path.contains('/node_modules/'))
			}
		}
		return s.create_resolved_module(none, false)
	}
	// Walk ancestor directories looking for <dir>/<name>.ts etc.
	mut dir := s.containing_directory
	for {
		cand := fs.combine_paths(dir, s.name)
		if r := s.load_module_from_file(s.extensions, cand) {
			if !r.is_explicit_null_block {
				return s.create_resolved_module(r, r.path.contains('/node_modules/'))
			}
		}
		parent := fs.get_directory_path(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return s.create_resolved_module(none, false)
}

fn (mut s ResolutionState) resolve_node_like() ResolvedModule {
	mut result := s.resolve_node_like_worker()
	if s.resolved_package_directory && !s.is_config_lookup
		&& (s.features & feature_exports) != 0
		&& (s.extensions & (ext_flag_ts | ext_flag_dts)) != 0
		&& !fs.is_external_module_name_relative(s.name) && result.is_resolved()
		&& result.is_external_library_import
		&& !extension_is_ok(ext_flag_ts | ext_flag_dts, result.extension)
		&& str_slice_contains(s.conditions, 'import') {
		save_features := s.features
		save_ext := s.extensions
		diag_count := s.diagnostics.len
		if _unlikely_(s.trace_enabled) {
			s.trace(6277)
		}
		s.features &= ~feature_exports
		s.extensions &= (ext_flag_ts | ext_flag_dts)
		alt := s.resolve_node_like_worker()
		if alt.is_resolved() && alt.is_external_library_import {
			result.alternate_result = alt.resolved_file_name
		}
		s.features = save_features
		s.extensions = save_ext
		if s.diagnostics.len > diag_count {
			s.diagnostics = s.diagnostics[..diag_count]
		}
	}
	return result
}

fn (mut s ResolutionState) resolve_node_like_worker() ResolvedModule {
	if r := s.try_load_module_using_optional_resolution_settings() {
		if r.is_explicit_null_block {
			return s.create_resolved_module(none, false)
		}
		return s.create_resolved_module_handling_symlink(r)
	}
	if !fs.is_external_module_name_relative(s.name) {
		if (s.features & feature_imports) != 0 && s.name.starts_with('#') {
			if r := s.load_module_from_imports() {
				if r.is_explicit_null_block {
					return s.create_resolved_module(none, false)
				}
				return s.create_resolved_module_handling_symlink(r)
			}
		}
		if (s.features & feature_self_name) != 0 {
			if r := s.load_module_from_self_name_reference() {
				if r.is_explicit_null_block {
					return s.create_resolved_module(none, false)
				}
				return s.create_resolved_module_handling_symlink(r)
			}
		}
		if s.name.len > 0 && res_has_u8(s.name, `:`) {
			if _unlikely_(s.trace_enabled) {
				s.trace(6164, s.name, format_extensions_trace(s.extensions))
			}
			return s.create_resolved_module(none, false)
		}
		if r := s.load_module_from_nearest_node_modules_directory(false) {
			if r.is_explicit_null_block {
				return s.create_resolved_module(none, false)
			}
			return s.create_resolved_module_handling_symlink(r)
		}
		if (s.extensions & ext_flag_dts) != 0 {
			if r := s.resolve_from_type_root() {
				if !r.is_explicit_null_block {
					return s.create_resolved_module_handling_symlink(r)
				}
			}
		}
	} else {
		cand := normalize_path_for_cjs_resolution(s.containing_directory, s.name)
		if r := s.node_load_module_by_relative_name(s.extensions, cand, true) {
			if r.is_explicit_null_block {
				return s.create_resolved_module(none, false)
			}
			return s.create_resolved_module(r, r.path.contains('/node_modules/'))
		}
	}
	return s.create_resolved_module(none, false)
}

fn (mut s ResolutionState) resolve_from_type_root() ?InternalResolved {
	type_roots := s.compiler_options.type_roots or { return none }
	for root in type_roots {
		cand := s.get_candidate_from_type_root(root)
		if !s.cached_dir_exists(root) {
			continue
		}
		if rf := s.load_module_from_file(ext_flag_dts, cand) {
			if !rf.is_explicit_null_block {
				mut res := rf
				pkg_dir := parse_node_module_from_path(res.path, false)
				if pkg_dir != '' {
					if pkg := s.get_package_json_info(pkg_dir) {
						res.package_id = s.get_package_id(res.path, pkg)
					}
				}
				return res
			}
		}
		if rd := s.load_node_module_from_directory(ext_flag_dts, cand, true) {
			if !rd.is_explicit_null_block {
				return rd
			}
		}
	}
	return none
}

fn (mut s ResolutionState) try_load_module_using_optional_resolution_settings() ?InternalResolved {
	s.paths_matched = false
	if r := s.try_load_module_using_paths_if_eligible() {
		return r
	}
	if !fs.is_external_module_name_relative(s.name) {
		if !s.paths_matched {
			if r := s.try_load_module_using_base_url() {
				return r
			}
		}
		return none
	}
	return s.try_load_module_using_root_dirs()
}

fn (mut s ResolutionState) try_load_module_using_base_url() ?InternalResolved {
	if s.compiler_options.base_url == '' {
		return none
	}
	base := fs.get_normalized_absolute_path(s.compiler_options.base_url, s.resolver.current_directory)
	cand := fs.normalize_path(fs.combine_paths(base, s.name))
	if r := s.node_load_module_by_relative_name(s.extensions, cand, true) {
		return r
	}
	return none
}

fn (mut s ResolutionState) try_load_module_using_paths_if_eligible() ?InternalResolved {
	paths := s.compiler_options.paths or { return none }
	if paths.len() == 0 || fs.path_is_relative(s.name) {
		return none
	}
	if _unlikely_(s.trace_enabled) {
		s.trace(6091, s.name)
	}
	base_dir := s.compiler_options.get_paths_base_path(s.resolver.current_directory)
	pp := s.resolver.get_parsed_patterns_for_paths(&s.resolver.compiler_options)
	if s.compiler_options.paths_base_path == s.resolver.compiler_options.paths_base_path
		&& s.compiler_options.base_url == s.resolver.compiler_options.base_url {
		return s.try_load_module_using_paths(s.extensions, s.name, base_dir, paths, pp,
			fn (mut st ResolutionState, exts int, cand string) ?InternalResolved {
				return st.node_load_module_by_relative_name(exts, cand, true)
			})
	}
	pp_custom := try_parse_patterns_val(paths)
	return s.try_load_module_using_paths(s.extensions, s.name, base_dir, paths, pp_custom,
		fn (mut st ResolutionState, exts int, cand string) ?InternalResolved {
			return st.node_load_module_by_relative_name(exts, cand, true)
		})
}

type PathLoader = fn (mut st ResolutionState, exts int, cand string) ?InternalResolved

fn (mut s ResolutionState) try_load_module_using_paths(exts int, module_name string, containing_dir string, paths OrderedPaths, pp ParsedPatterns, loader PathLoader) ?InternalResolved {
	matched := match_pattern_or_exact_val(pp, module_name)
	if !matched.is_valid() {
		return none
	}
	s.paths_matched = true
	if _unlikely_(s.trace_enabled) {
		s.trace(6092, module_name, matched.text)
	}
	matched_star := matched.matched_text(module_name)
	subs := paths.get(matched.text) or { return none }
	for subst in subs {
		replaced := if res_has_u8(subst, `*`) {
			subst.replace_once('*', matched_star)
		} else {
			subst
		}
		if _unlikely_(s.trace_enabled) {
			s.trace(6093, subst, replaced)
		}
		combined := fs.combine_path2(containing_dir, replaced)
		cand := if res_is_clean_abs_posix(combined) {
			fs.remove_trailing_directory_separator(combined)
		} else {
			fs.normalize_path(combined)
		}
		ext_from_subst := fs.try_get_extension_from_path(subst)
		if ext_from_subst != '' {
			p, ok := s.try_file(cand)
			if ok {
				return InternalResolved{
					path:      p
					extension: ext_from_subst
				}
			}
		}
		save_cfg := s.candidate_ending_from_config
		if ext_from_subst != '' {
			s.candidate_ending_from_config = true
		}
		res := loader(mut s, exts, cand)
		s.candidate_ending_from_config = save_cfg
		if r := res {
			return r
		}
	}
	return none
}

fn (mut s ResolutionState) try_load_module_using_root_dirs() ?InternalResolved {
	root_dirs := s.compiler_options.root_dirs or { return none }
	if root_dirs.len == 0 {
		return none
	}
	cand := fs.normalize_path(fs.combine_paths(s.containing_directory, s.name))
	mut matched_root := ''
	mut matched_prefix := ''
	for rd in root_dirs {
		mut norm_root := fs.normalize_path(rd)
		if !norm_root.ends_with('/') {
			norm_root += '/'
		}
		if cand.starts_with(norm_root)
			&& (matched_prefix == '' || matched_prefix.len < norm_root.len) {
			matched_prefix = norm_root
			matched_root = rd
		}
	}
	if matched_prefix == '' {
		return none
	}
	suffix := cand[matched_prefix.len..]
	if r := s.node_load_module_by_relative_name(s.extensions, cand, true) {
		return r
	}
	for rd in root_dirs {
		if rd == matched_root {
			continue
		}
		other_cand := fs.combine_paths(fs.normalize_path(rd), suffix)
		if r := s.node_load_module_by_relative_name(s.extensions, other_cand, true) {
			return r
		}
	}
	return none
}

@[direct_array_access]
fn (mut r ModuleResolver) get_cached_pkg_scope(directory string) (bool, ?&InfoCacheEntry) {
	if r.typings_location != '' || directory == '' {
		return false, none
	}
	cur_gen := r.current_fs_generation()
	h := hash_str64(directory)
	si := int(h & u64(resolver_cache_shards - 1))
	if !r.single_threaded {
		r.pkg_scope_shards[si].mu.rlock()
	}
	mut cur := r.pkg_scope_shards[si].heads.get_or_default(h, 0)
	for cur != 0 {
		item := &r.pkg_scope_shards[si].entries[cur - 1]
		if item.hash == h && item.fs_gen == cur_gen && item.dir == directory {
			found := item.found
			info := item.info
			if !r.single_threaded {
				r.pkg_scope_shards[si].mu.runlock()
			}
			if found {
				return true, info
			}
			return true, none
		}
		cur = int(item.next) + 1
	}
	if !r.single_threaded {
		r.pkg_scope_shards[si].mu.runlock()
	}
	return false, none
}

@[direct_array_access]
fn (mut s ResolutionState) get_package_scope_for_path(directory string) ?&InfoCacheEntry {
	if !s.trace_enabled && s.resolver.typings_location == '' {
		if directory == '' {
			return none
		}
		cur_gen := s.resolver.current_fs_generation()
		h := hash_str64(directory)
		si := int(h & u64(resolver_cache_shards - 1))
		if !s.resolver.single_threaded {
			s.resolver.pkg_scope_shards[si].mu.rlock()
		}
		mut cur := s.resolver.pkg_scope_shards[si].heads.get_or_default(h, 0)
		for cur != 0 {
			item := &s.resolver.pkg_scope_shards[si].entries[cur - 1]
			if item.hash == h && item.fs_gen == cur_gen && item.dir == directory {
				found := item.found
				info := item.info
				if !s.resolver.single_threaded {
					s.resolver.pkg_scope_shards[si].mu.runlock()
				}
				if found {
					return info
				}
				return none
			}
			cur = int(item.next) + 1
		}
		if !s.resolver.single_threaded {
			s.resolver.pkg_scope_shards[si].mu.runlock()
		}

		mut res := ?&InfoCacheEntry(none)
		is_container := directory.ends_with('/node_modules') || directory == 'node_modules'
			|| directory.ends_with('/.pnpm') || directory.ends_with('/@types')
		if !is_container {
			if info := s.get_package_json_info_worker(directory, false) {
				res = info
			}
		}
		if res == none {
			parent, parent_borrowed := res_dir_view_checked(directory)
			if parent != directory && parent != '' {
				res = s.get_package_scope_for_path(parent)
			}
			res_free_unowned(parent, parent_borrowed)
		}
		if !s.resolver.single_threaded {
			s.resolver.pkg_scope_shards[si].mu.lock()
		}
		head_plus1 := s.resolver.pkg_scope_shards[si].heads.get_or_default(h, 0)
		mut c2 := head_plus1
		has_res := if _ := res { true } else { false }
		for c2 != 0 {
			mut item := &s.resolver.pkg_scope_shards[si].entries[c2 - 1]
			if item.hash == h && item.dir == directory {
				if item.fs_gen == cur_gen {
					if !s.resolver.single_threaded {
						s.resolver.pkg_scope_shards[si].mu.unlock()
					}
					return res
				}
				item.fs_gen = cur_gen
				item.info = res
				item.found = has_res
				if !s.resolver.single_threaded {
					s.resolver.pkg_scope_shards[si].mu.unlock()
				}
				return res
			}
			c2 = int(item.next) + 1
		}
		new_idx := s.resolver.pkg_scope_shards[si].entries.len
		res_entries_push(mut s.resolver.pkg_scope_shards[si].entries, PkgScopeCacheItem{
			hash:   h
			fs_gen: cur_gen
			dir:    res_heap_clone(directory)
			info:   res
			next:   i32(head_plus1 - 1)
			found:  has_res
		})
		s.resolver.pkg_scope_shards[si].heads.set(h, new_idx + 1)
		if !s.resolver.single_threaded {
			s.resolver.pkg_scope_shards[si].mu.unlock()
		}
		return res
	}
	mut dir := directory
	for {
		if s.resolver.typings_location != '' && dir == s.resolver.typings_location {
			return none
		}
		if info := s.get_package_json_info(dir) {
			return info
		}
		parent := fs.get_directory_path(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return none
}

@[direct_array_access]
fn (mut s ResolutionState) load_module_from_self_name_reference() ?InternalResolved {
	dir_path := if fs.get_root_length(s.containing_directory) > 0
		&& !s.containing_directory.contains('\\') && !s.containing_directory.contains('/./')
		&& !s.containing_directory.contains('/../') {
		s.containing_directory
	} else {
		fs.get_normalized_absolute_path(s.containing_directory, s.resolver.current_directory)
	}
	scope := s.get_package_scope_for_path(dir_path) or { return none }
	pkg := scope.contents or { return none }
	if pkg.fields.exports.is_falsy() {
		return none
	}
	name, ok := pkg.fields.name.get_value()
	if !ok || name == '' {
		return none
	}
	mut subpath := ''
	if s.name == name {
		subpath = '.'
	} else if s.name.len > name.len && s.name[name.len] == `/` && s.name.starts_with(name) {
		subpath = '.' + s.name[name.len..]
	} else {
		return none
	}
	if s.compiler_options.get_allow_js() && !s.containing_directory.contains('/node_modules/') {
		return s.load_module_from_exports(scope, s.extensions, subpath)
	}
	priority := s.extensions & (ext_flag_ts | ext_flag_dts)
	secondary := s.extensions & ~(ext_flag_ts | ext_flag_dts)
	if r := s.load_module_from_exports(scope, priority, subpath) {
		return r
	}
	return s.load_module_from_exports(scope, secondary, subpath)
}

fn (mut s ResolutionState) load_module_from_imports() ?InternalResolved {
	if s.name == '#'
		|| (s.name.starts_with('#/') && (s.features & feature_imports_root) == 0) {
		if _unlikely_(s.trace_enabled) {
			s.trace(6272, s.name)
		}
		return none
	}
	dir_path := fs.get_normalized_absolute_path(s.containing_directory, s.resolver.current_directory)
	scope := s.get_package_scope_for_path(dir_path) or {
		if _unlikely_(s.trace_enabled) {
			s.trace(6270, dir_path)
		}
		return none
	}
	pkg := scope.contents or {
		if _unlikely_(s.trace_enabled) {
			s.trace(6270, dir_path)
		}
		return none
	}
	if pkg.fields.imports.kind != .object_kind {
		if _unlikely_(s.trace_enabled) {
			s.trace(6273, scope.package_directory)
		}
		return none
	}
	if res := s.load_module_from_exports_or_imports(s.extensions, s.name, &pkg.fields.imports,
		scope, true) {
		return res
	}
	if _unlikely_(s.trace_enabled) {
		s.trace(6271, s.name, scope.package_directory)
	}
	return none
}

fn (mut s ResolutionState) load_module_from_exports(scope &InfoCacheEntry, exts int, subpath string) ?InternalResolved {
	pkg := scope.contents or { return none }
	if pkg.fields.exports.is_falsy() {
		return none
	}
	if subpath == '.' {
		mut main_export := JsonValue{}
		match pkg.fields.exports.kind {
			.string_kind, .array_kind {
				main_export = pkg.fields.exports
			}
			.object_kind {
				kind := classify_exports_or_imports(&pkg.fields.exports)
				if kind == .conditions {
					main_export = pkg.fields.exports
				} else if dot := pkg.fields.exports.get('.') {
					main_export = dot
				}
			}
			else {}
		}
		if main_export.kind != .not_present {
			return s.load_module_from_target_export_or_import(exts, subpath, scope, false,
				main_export, '', false, '.')
		}
	} else if pkg.fields.exports.kind == .object_kind
		&& classify_exports_or_imports(&pkg.fields.exports) == .subpaths {
		if r := s.load_module_from_exports_or_imports(exts, subpath, &pkg.fields.exports,
			scope, false) {
			return r
		}
	}
	if _unlikely_(s.trace_enabled) {
		s.trace(6276, subpath, scope.package_directory)
	}
	return none
}

fn (mut s ResolutionState) load_module_from_exports_or_imports(exts int, module_name string, lookup_table &JsonValue, scope &InfoCacheEntry, is_imports bool) ?InternalResolved {
	if !module_name.ends_with('/') && !module_name.contains('*') {
		if target := lookup_table.get(module_name) {
			return s.load_module_from_target_export_or_import(exts, module_name, scope,
				is_imports, target, '', false, module_name)
		}
	}
	mut indices := []int{}
	if pkg := scope.contents {
		mut mut_pkg := unsafe { pkg }
		indices = mut_pkg.get_pattern_indices(is_imports)
	}
	if indices.len == 0 {
		return none
	}
	for idx in indices {
		prop := lookup_table.properties[idx]
		pot := prop.key
		target := prop.value
		if (s.features & feature_exports_trailers) != 0
			&& matches_pattern_with_trailer(pot, module_name) {
			star_pos := res_index_u8(pot, `*`)
			if star_pos < 0 {
				continue
			}
			subpath := res_str_view(module_name, star_pos, module_name.len - (pot.len - 1 - star_pos))
			return s.load_module_from_target_export_or_import(exts, module_name, scope,
				is_imports, target, subpath, true, pot)
		} else if pot.ends_with('*') && module_name.starts_with(res_str_view(pot, 0, pot.len - 1)) {
			subpath := res_str_view(module_name, pot.len - 1, module_name.len)
			return s.load_module_from_target_export_or_import(exts, module_name, scope,
				is_imports, target, subpath, true, pot)
		} else if module_name.starts_with(pot) {
			subpath := res_str_view(module_name, pot.len, module_name.len)
			return s.load_module_from_target_export_or_import(exts, module_name, scope,
				is_imports, target, subpath, false, pot)
		}
	}
	return none
}

@[direct_array_access]
fn has_disallowed_export_segment(s string) bool {
	mut i := 0
	for i < s.len {
		for i < s.len && s[i] == `/` {
			i++
		}
		if i >= s.len {
			break
		}
		start := i
		for i < s.len && s[i] != `/` {
			i++
		}
		seg_len := i - start
		if seg_len == 1 && s[start] == `.` {
			return true
		}
		if seg_len == 2 && s[start] == `.` && s[start + 1] == `.` {
			return true
		}
		if seg_len == 12 && res_str_view(s, start, i) == 'node_modules' {
			return true
		}
	}
	return false
}

fn (mut s ResolutionState) load_module_from_target_export_or_import(exts int, module_name string, scope &InfoCacheEntry, is_imports bool, target JsonValue, subpath string, is_pattern bool, key string) ?InternalResolved {
	match target.kind {
		.string_kind {
			tstr := target.str_val
			if !is_pattern && subpath.len > 0 && !tstr.ends_with('/') {
				if _unlikely_(s.trace_enabled) {
					s.trace(6275, scope.package_directory, module_name)
				}
				return none
			}
			if !tstr.starts_with('./') {
				if is_imports && !tstr.starts_with('../') && !tstr.starts_with('/')
					&& !fs.is_rooted_disk_path(tstr) {
					combined_lookup := if is_pattern {
						tstr.replace('*', subpath)
					} else {
						tstr + subpath
					}
					scope_dir := fs.ensure_trailing_directory_separator(scope.package_directory)
					if _unlikely_(s.trace_enabled) {
						s.trace(6404, 'imports', key, combined_lookup)
						s.trace(6086, combined_lookup, scope_dir)
					}
					save_name := s.name
					save_dir := s.containing_directory
					s.name = combined_lookup
					s.containing_directory = scope_dir
					res := s.resolve_node_like()
					s.name = save_name
					s.containing_directory = save_dir
					if res.is_resolved() {
						return InternalResolved{
							path:                  res.resolved_file_name
							extension:             res.extension
							package_id:            res.package_id
							original_path:         res.original_path
							resolved_using_ts_ext: res.resolved_using_ts_extension
						}
					}
					return none
				}
				if _unlikely_(s.trace_enabled) {
					s.trace(6275, scope.package_directory, module_name)
				}
				return none
			}
			tstr_rel := res_str_view(tstr, 2, tstr.len)
			if has_disallowed_export_segment(tstr_rel) || has_disallowed_export_segment(subpath) {
				if _unlikely_(s.trace_enabled) {
					s.trace(6275, scope.package_directory, module_name)
				}
				return none
			}
			mut used_stack := false
			mut final_path := ''
			if !s.trace_enabled {
				probe_fp, ok_fp := stack_splice_export_ptr(unsafe { &s.probe_exp[0] },
					resolver_probe_cap, scope.package_directory, tstr_rel, subpath, is_pattern)
				if ok_fp {
					final_path = probe_fp
					used_stack = true
				}
			}
			if !used_stack {
				resolved_target := if res_is_clean_abs_posix(scope.package_directory)
					&& scope.package_directory[scope.package_directory.len - 1] != `/`
					&& res_is_clean_rel_subpath(tstr_rel) {
					append_path_segment(scope.package_directory, tstr_rel)
				} else {
					fs.combine_path2(scope.package_directory, tstr)
				}
				raw_final := if is_pattern {
					resolved_target.replace('*', subpath)
				} else if subpath.len > 0 {
					resolved_target + subpath
				} else {
					resolved_target
				}
				final_path = if res_is_clean_abs_posix(raw_final) {
					fs.remove_trailing_directory_separator(raw_final)
				} else {
					fs.get_normalized_absolute_path(raw_final, s.resolver.current_directory)
				}
			}
			if _unlikely_(s.trace_enabled) {
				msg_target := if is_pattern {
					tstr.replace('*', subpath)
				} else if subpath.len > 0 {
					tstr + subpath
				} else {
					tstr
				}
				s.trace(6404, if is_imports { 'imports' } else { 'exports' }, key, msg_target)
			}
			if input_link := s.try_load_input_file_for_path(final_path, subpath, scope.package_directory,
				is_imports) {
				mut il := input_link
				if used_stack && il.path.str == final_path.str {
					il.path = res_heap_clone(il.path)
				}
				if !il.is_explicit_null_block {
					il.package_id = s.get_package_id(il.path, scope)
				}
				return il
			}
			if res := s.load_file_name_from_package_json_field(exts, final_path, tstr) {
				mut r := res
				if used_stack && r.path.str == final_path.str {
					r.path = res_heap_clone(r.path)
				}
				r.package_id = s.get_package_id(r.path, scope)
				return r
			}
			return none
		}
		.object_kind {
			if _unlikely_(s.trace_enabled) {
				s.trace(6413)
			}
			for prop in target.properties {
				cond := prop.key
				if s.condition_matches(cond) {
					if _unlikely_(s.trace_enabled) {
						s.trace(6403, if is_imports { 'imports' } else { 'exports' }, cond)
					}
					if res := s.load_module_from_target_export_or_import(exts, module_name,
						scope, is_imports, prop.value, subpath, is_pattern, key) {
						if _unlikely_(s.trace_enabled) && !res.is_explicit_null_block {
							s.trace(6414, cond)
						}
						if _unlikely_(s.trace_enabled) {
							s.trace(6416)
						}
						return res
					}
					if _unlikely_(s.trace_enabled) {
						s.trace(6415, cond)
					}
				} else if _unlikely_(s.trace_enabled) {
					s.trace(6405, cond)
				}
			}
			if _unlikely_(s.trace_enabled) {
				s.trace(6416)
			}
			return none
		}
		.array_kind {
			if target.elements.len == 0 {
				if _unlikely_(s.trace_enabled) {
					s.trace(6275, scope.package_directory, module_name)
				}
				return none
			}
			for elem in target.elements {
				if res := s.load_module_from_target_export_or_import(exts, module_name,
					scope, is_imports, elem, subpath, is_pattern, key) {
					return res
				}
			}
			return none
		}
		.null_kind {
			if _unlikely_(s.trace_enabled) {
				s.trace(6274, scope.package_directory, module_name)
			}
			return InternalResolved{
				is_explicit_null_block: true
			}
		}
		else {
			if _unlikely_(s.trace_enabled) {
				s.trace(6275, scope.package_directory, module_name)
			}
			return none
		}
	}
}

fn (mut s ResolutionState) try_load_input_file_for_path(final_path string, entry string, package_dir string, is_imports bool) ?InternalResolved {
	if s.is_config_lookup
		|| (s.compiler_options.declaration_dir == '' && s.compiler_options.out_dir == '')
		|| final_path.contains('/node_modules/') {
		return none
	}
	if s.compiler_options.config_file_path != '' {
		cmp_opts := fs.ComparePathsOptions{
			use_case_sensitive_file_names: s.resolver.use_case_sensitive_file_names
			current_directory:             s.resolver.current_directory
		}
		if !fs.contains_path(package_dir, s.compiler_options.config_file_path, cmp_opts) {
			return none
		}
	}
	mut root_dir := ''
	if s.compiler_options.root_dir != '' {
		root_dir = s.compiler_options.root_dir
	} else if s.compiler_options.config_file_path != '' {
		root_dir = fs.get_directory_path(s.compiler_options.config_file_path)
	} else {
		code := if is_imports { u32(2210) } else { u32(2209) }
		package_path := append_path_segment(package_dir, 'package.json')
		s.diagnostics << diag.new_diagnostic_by_code(0, '', 0, 0, code, if entry == '' {
			'.'
		} else {
			entry
		}, package_path)
		return InternalResolved{
			is_explicit_null_block: true
		}
	}
	cand_dirs := s.get_output_directories_for_base_dir(root_dir)
	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: s.resolver.use_case_sensitive_file_names
		current_directory:             s.resolver.current_directory
	}
	for cdir in cand_dirs {
		if fs.contains_path(cdir, final_path, cmp_opts) {
			frag := if final_path.len > cdir.len { final_path[cdir.len + 1..] } else { '' }
			possible_base := fs.combine_paths(root_dir, frag)
			out_exts := [fs.ext_mjs, fs.ext_cjs, fs.ext_js, fs.ext_json, fs.ext_dmts, fs.ext_dcts,
				fs.ext_dts]
			for ext in out_exts {
				if fs.file_extension_is(possible_base, ext) {
					input_exts := get_possible_original_input_extension(possible_base)
					for pext in input_exts {
						if !extension_is_ok(s.extensions, pext) {
							continue
						}
						cand_input := fs.change_extension(possible_base, pext)
						if s.cached_file_exists(cand_input) {
							if res := s.load_file_name_from_package_json_field(s.extensions,
								cand_input, '') {
								return res
							}
						}
					}
				}
			}
		}
	}
	return none
}

fn get_possible_original_input_extension(path string) []string {
	if fs.file_extension_is(path, fs.ext_dmts) || fs.file_extension_is(path, fs.ext_mjs) {
		return [fs.ext_mts]
	}
	if fs.file_extension_is(path, fs.ext_dcts) || fs.file_extension_is(path, fs.ext_cjs) {
		return [fs.ext_cts]
	}
	if fs.file_extension_is(path, fs.ext_dts) || fs.file_extension_is(path, fs.ext_js)
		|| fs.file_extension_is(path, fs.ext_jsx) {
		return [fs.ext_tsx, fs.ext_ts]
	}
	if fs.file_extension_is(path, fs.ext_json) {
		return [fs.ext_json]
	}
	return []string{}
}

fn (s &ResolutionState) get_output_directories_for_base_dir(common_guess string) []string {
	cur := if s.compiler_options.config_file_path != '' {
		s.resolver.current_directory
	} else {
		common_guess
	}
	mut dirs := []string{}
	if s.compiler_options.declaration_dir != '' {
		dirs << fs.get_normalized_absolute_path(fs.combine_paths(cur, s.compiler_options.declaration_dir),
			s.resolver.current_directory)
	}
	if s.compiler_options.out_dir != ''
		&& s.compiler_options.out_dir != s.compiler_options.declaration_dir {
		dirs << fs.get_normalized_absolute_path(fs.combine_paths(cur, s.compiler_options.out_dir),
			s.resolver.current_directory)
	}
	return dirs
}

@[direct_array_access]
fn (mut r ModuleResolver) get_or_build_nm_chain(containing_dir string) []NmDirPair {
	chain, _, _ := r.get_or_build_nm_chain_info(containing_dir)
	return chain
}

@[direct_array_access]
fn (mut r ModuleResolver) get_or_build_nm_chain_info(containing_dir string) ([]NmDirPair, u64, string) {
	chain, csig, top_nm, _, _ := r.get_or_build_nm_chain_full(containing_dir)
	return chain, csig, top_nm
}

@[direct_array_access]
fn (mut r ModuleResolver) get_or_build_nm_chain_full(containing_dir string) ([]NmDirPair, u64, string, string, bool) {
	cur_gen := r.current_fs_generation()
	h := hash_str64(containing_dir)
	si := int(h & u64(resolver_cache_shards - 1))
	if !r.single_threaded {
		r.nm_chain_shards[si].mu.rlock()
	}
	mut cur := r.nm_chain_shards[si].heads.get_or_default(h, 0)
	for cur != 0 {
		item := &r.nm_chain_shards[si].entries[cur - 1]
		if item.hash == h && item.fs_gen == cur_gen && item.dir == containing_dir {
			res := item.chain
			sig := item.chain_sig
			top := item.top_nm
			sdir := item.scope_dir
			hnm := item.has_nm_seg
			if !r.single_threaded {
				r.nm_chain_shards[si].mu.runlock()
			}
			return res, sig, top, sdir, hnm
		}
		cur = int(item.next) + 1
	}
	if !r.single_threaded {
		r.nm_chain_shards[si].mu.runlock()
	}

	parent, parent_borrowed := res_dir_view_checked(containing_dir)
	mut parent_chain := []NmDirPair{}
	mut parent_sig := u64(14695981039346656037)
	mut parent_top := ''
	if parent != containing_dir && parent != '' {
		parent_chain, parent_sig, parent_top, _, _ = r.get_or_build_nm_chain_full(parent)
	}
	res_free_unowned(parent, parent_borrowed)

	mut has_local := false
	mut local_pair := NmDirPair{}
	if !containing_dir.ends_with('/node_modules') && containing_dir != 'node_modules' {
		mut nm_buf := [resolver_probe_cap]u8{}
		nm_probe, ok_nm := stack_join_segment_ptr(unsafe { &nm_buf[0] }, resolver_probe_cap,
			containing_dir, 'node_modules')
		nm_exists := if ok_nm {
			r.cached_dir_exists(nm_probe)
		} else {
			r.cached_dir_exists(append_path_segment(containing_dir, 'node_modules'))
		}
		if nm_exists {
			nm_folder := if ok_nm {
				res_heap_clone(nm_probe)
			} else {
				append_path_segment(containing_dir, 'node_modules')
			}
			mut t_buf := [resolver_probe_cap]u8{}
			t_probe, ok_t := stack_join_segment_ptr(unsafe { &t_buf[0] }, resolver_probe_cap,
				nm_folder, '@types')
			has_t := if ok_t {
				r.cached_dir_exists(t_probe)
			} else {
				r.cached_dir_exists(append_path_segment(nm_folder, '@types'))
			}
			local_pair = NmDirPair{
				nm_dir:    nm_folder
				types_dir: if has_t { append_path_segment(nm_folder, '@types') } else { '' }
				has_types: has_t
			}
			has_local = true
		}
	}

	chain := if has_local {
		mut c := []NmDirPair{cap: 1 + parent_chain.len}
		c << local_pair
		for p in parent_chain {
			c << p
		}
		c
	} else {
		parent_chain
	}
	mut csig := parent_sig
	mut top_nm := parent_top
	if has_local {
		csig = fnv_hash64_str(parent_sig, local_pair.nm_dir)
		csig ^= if local_pair.has_types { u64(3) } else { u64(5) }
		csig *= 1099511628211
		top_nm = local_pair.nm_dir
	}

	mut scope_dir := ''
	scope_opt := r.get_package_scope_for_path(containing_dir)
	if scope := scope_opt {
		if pkg := scope.contents {
			if !pkg.fields.exports.is_falsy() {
				scope_dir = scope.package_directory
			}
		}
	}
	has_nm_seg := containing_dir.contains('/node_modules/')

	if !r.single_threaded {
		r.nm_chain_shards[si].mu.lock()
	}
	head_plus1 := r.nm_chain_shards[si].heads.get_or_default(h, 0)
	mut c2 := head_plus1
	for c2 != 0 {
		mut item := &r.nm_chain_shards[si].entries[c2 - 1]
		if item.hash == h && item.dir == containing_dir {
			if item.fs_gen == cur_gen {
				res := item.chain
				sig := item.chain_sig
				top := item.top_nm
				sdir := item.scope_dir
				hnm := item.has_nm_seg
				if !r.single_threaded {
					r.nm_chain_shards[si].mu.unlock()
				}
				if has_local {
					$if !gcboehm ? {
						if local_pair.nm_dir.len > 0 && local_pair.nm_dir.is_lit == 0 {
							unsafe {
								local_pair.nm_dir.free()
							}
						}
						if local_pair.types_dir.len > 0 && local_pair.types_dir.is_lit == 0 {
							unsafe {
								local_pair.types_dir.free()
							}
						}
						if chain.cap > 0 {
							unsafe {
								chain.free()
							}
						}
					}
				}
				return res, sig, top, sdir, hnm
			}
			item.fs_gen = cur_gen
			item.chain = chain
			item.chain_sig = csig
			item.top_nm = top_nm
			item.scope_dir = scope_dir
			item.has_nm_seg = has_nm_seg
			if !r.single_threaded {
				r.nm_chain_shards[si].mu.unlock()
			}
			return chain, csig, top_nm, scope_dir, has_nm_seg
		}
		c2 = int(item.next) + 1
	}
	new_idx := r.nm_chain_shards[si].entries.len
	res_entries_push(mut r.nm_chain_shards[si].entries, NmChainCacheItem{
		hash:       h
		fs_gen:     cur_gen
		dir:        res_heap_clone(containing_dir)
		chain:      chain
		chain_sig:  csig
		top_nm:     top_nm
		scope_dir:  scope_dir
		next:       i32(head_plus1 - 1)
		has_nm_seg: has_nm_seg
	})
	r.nm_chain_shards[si].heads.set(h, new_idx + 1)
	if !r.single_threaded {
		r.nm_chain_shards[si].mu.unlock()
	}
	return chain, csig, top_nm, scope_dir, has_nm_seg
}

fn (mut s ResolutionState) load_module_from_nearest_node_modules_directory(types_scope_only bool) ?InternalResolved {
	if _unlikely_(s.trace_enabled) {
		s.trace(6098, s.name, format_extensions_trace(s.extensions))
		priority := s.extensions & (ext_flag_ts | ext_flag_dts)
		secondary := s.extensions & ~(ext_flag_ts | ext_flag_dts)
		if priority != 0 {
			s.trace(6417, format_extensions_trace(priority))
			if r := s.load_module_from_nearest_node_modules_worker(priority, types_scope_only) {
				return r
			}
		}
		if secondary != 0 && !types_scope_only {
			s.trace(6418, format_extensions_trace(secondary))
			return s.load_module_from_nearest_node_modules_worker(secondary, types_scope_only)
		}
		return none
	}
	chain := if s.has_nm_chain {
		s.nm_chain
	} else {
		s.resolver.get_or_build_nm_chain(s.containing_directory)
	}
	if chain.len == 0 {
		return none
	}
	priority := s.extensions & (ext_flag_ts | ext_flag_dts)
	secondary := s.extensions & ~(ext_flag_ts | ext_flag_dts)
	if priority != 0 {
		mut mangled_types_name := ''
		mut mangled_computed := false
		for pair in chain {
			if !types_scope_only {
				if r := s.load_module_from_specific_node_modules_directory(priority, s.name,
					pair.nm_dir) {
					return r
				}
			}
			if (priority & ext_flag_dts) != 0 && pair.has_types {
				if !mangled_computed {
					mangled_types_name = mangle_scoped_package_name(s.name)
					mangled_computed = true
				}
				if r := s.load_module_from_specific_node_modules_directory(ext_flag_dts,
					mangled_types_name, pair.types_dir) {
					return r
				}
			}
		}
	}
	if secondary != 0 && !types_scope_only {
		for pair in chain {
			if r := s.load_module_from_specific_node_modules_directory(secondary, s.name,
				pair.nm_dir) {
				return r
			}
		}
	}
	return none
}

fn (mut s ResolutionState) load_module_from_nearest_node_modules_worker(exts int, types_scope_only bool) ?InternalResolved {
	mut dir := s.containing_directory
	for {
		if fs.get_base_file_name(dir) != 'node_modules' {
			if r := s.load_module_from_immediate_node_modules_directory(exts, dir, types_scope_only) {
				return r
			}
		}
		parent := fs.get_directory_path(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return none
}

fn (mut s ResolutionState) load_module_from_immediate_node_modules_directory(exts int, directory string, types_scope_only bool) ?InternalResolved {
	nm_folder := append_path_segment(directory, 'node_modules')
	if !s.cached_dir_exists(nm_folder) {
		if _unlikely_(s.trace_enabled) {
			s.trace(6148, nm_folder)
		}
		return none
	}
	if !types_scope_only {
		if r := s.load_module_from_specific_node_modules_directory(exts, s.name, nm_folder) {
			return r
		}
	}
	if (exts & ext_flag_dts) != 0 {
		nm_types := append_path_segment(nm_folder, '@types')
		if !s.cached_dir_exists(nm_types) {
			if _unlikely_(s.trace_enabled) {
				s.trace(6148, nm_types)
			}
			return none
		}
		return s.load_module_from_specific_node_modules_directory(ext_flag_dts, mangle_scoped_package_name(s.name),
			nm_types)
	}
	return none
}

@[inline]
fn rpi_dir_or_clone(pi &InfoCacheEntry, fallback string) string {
	if pi.package_directory != '' {
		return pi.package_directory
	}
	return res_heap_clone(fallback)
}

fn (mut s ResolutionState) load_module_from_specific_node_modules_directory(exts int, module_name string, nm_dir string) ?InternalResolved {
	clean_nm := !s.trace_enabled && !s.resolve_package_dir_only && res_is_clean_abs_posix(nm_dir)
		&& nm_dir[nm_dir.len - 1] != `/` && res_is_clean_rel_subpath(module_name)
	pkg_name, rest := parse_package_name_view(module_name)

	if rest != '' {
		if clean_nm && pkg_name != '' {
			pkg_probe, ok_pkg := stack_join_segment_ptr(unsafe { &s.probe_nm[0] }, resolver_probe_cap,
				nm_dir, pkg_name)
			if ok_pkg {
				rl := s.get_package_json_info_with_dir_state(pkg_probe, true)
				if rl.dir_missing {
					return none
				}
				root_pkg_info := if !isnil(rl.entry) {
					?&InfoCacheEntry(rl.entry)
				} else {
					?&InfoCacheEntry(none)
				}
				mut root_has_exports := false
				if rpi := root_pkg_info {
					if rpi.exists() {
						if rpkg := rpi.contents {
							root_has_exports = rpkg.fields.exports.kind != .not_present
							if (s.features & feature_exports) != 0
								&& !rpkg.fields.exports.is_falsy() {
								s.resolved_package_directory = true
								if rest.len + 2 < resolver_probe_cap {
									sub_rel, _ := stack_join_suffix_ptr(unsafe { &s.probe_sub[0] },
										resolver_probe_cap, './', rest)
									return s.load_module_from_exports(rpi, exts, sub_rel)
								}
								return s.load_module_from_exports(rpi, exts, './' + rest)
							}
						}
					}
				}
				cand_probe, ok_cand := stack_join_segment_ptr(unsafe { &s.probe_cand[0] },
					resolver_probe_cap, nm_dir, module_name)
				if ok_cand {
					cl := s.get_package_json_info_with_dir_state(cand_probe, true)
					mut pkg_info := if !isnil(cl.entry) {
						?&InfoCacheEntry(cl.entry)
					} else {
						?&InfoCacheEntry(none)
					}
					cand_dir_missing := cl.dir_missing
					if !root_has_exports && !isnil(cl.entry) {
						if rf := s.load_module_from_file(exts, cand_probe) {
							if pi := pkg_info {
								mut res := rf
								if res.path.str == cand_probe.str {
									res.path = res_heap_clone(res.path)
								}
								res.package_id = s.get_package_id(res.path, pi)
								return res
							}
							return rf
						}
						if !cand_dir_missing {
							if rd := s.load_node_module_from_directory_worker_checked(exts,
								cand_probe, pkg_info, true, false) {
								mut res := rd
								if res.path.str == cand_probe.str {
									res.path = res_heap_clone(res.path)
								}
								if pi := pkg_info {
									res.package_id = s.get_package_id(res.path, pi)
								}
								return res
							}
						}
					}
					pkg_info = root_pkg_info
					if pi := pkg_info {
						s.resolved_package_directory = true
						if pi.exists() {
							if pkg := pi.contents {
								if (s.features & feature_exports) != 0
									&& !pkg.fields.exports.is_falsy() {
									if rest.len + 2 < resolver_probe_cap {
										sub_rel, _ := stack_join_suffix_ptr(unsafe { &s.probe_sub[0] },
											resolver_probe_cap, './', rest)
										return s.load_module_from_exports(pi, exts, sub_rel)
									}
									return s.load_module_from_exports(pi, exts, './' + rest)
								}
								mut mut_pkg := unsafe { pkg }
								vp := mut_pkg.get_version_paths(mut s.traces, s.trace_enabled)
								if vp.exists {
									if _unlikely_(s.trace_enabled) && vp.version != '' {
										s.trace(6208, vp.version, ts_version_string, rest)
									}
									pp := try_parse_patterns_val(vp.paths)
									if fp := s.try_load_module_using_paths(exts, rest,
										rpi_dir_or_clone(pi, pkg_probe), vp.paths, pp,
										fn [pi] (mut st ResolutionState, ex int, c string) ?InternalResolved {
											return st.load_nm_loader(ex, c, pi, '')
										}) {
										return fp
									}
								}
							}
						}
					}
					if res := s.load_nm_loader_checked(exts, cand_probe, pkg_info, rest,
						if cand_dir_missing {
							DirCheckState.confirmed_missing
						} else {
							DirCheckState.confirmed_exists
						}) {
						mut out := res
						if out.path.str == cand_probe.str {
							out.path = res_heap_clone(out.path)
						}
						return out
					}
					return none
				}
			}
		}
	} else if clean_nm {
		cand_probe, ok_cand := stack_join_segment_ptr(unsafe { &s.probe_cand[0] }, resolver_probe_cap,
			nm_dir, module_name)
		if ok_cand {
			cl0 := s.get_package_json_info_with_dir_state(cand_probe, true)
			pkg_info := if !isnil(cl0.entry) {
				?&InfoCacheEntry(cl0.entry)
			} else {
				?&InfoCacheEntry(none)
			}
			cand_dir_missing := cl0.dir_missing
			if pi := pkg_info {
				s.resolved_package_directory = true
				if pi.exists() {
					if pkg := pi.contents {
						if (s.features & feature_exports) != 0
							&& !pkg.fields.exports.is_falsy() {
							return s.load_module_from_exports(pi, exts, '.')
						}
					}
				}
			}
			return s.load_nm_loader_checked(exts, cand_probe, pkg_info, '', if cand_dir_missing {
				DirCheckState.confirmed_missing
			} else {
				DirCheckState.confirmed_exists
			})
		}
	}

	cand := if res_is_clean_abs_posix(nm_dir) && nm_dir[nm_dir.len - 1] != `/`
		&& res_is_clean_rel_subpath(module_name) {
		append_path_segment(nm_dir, module_name)
	} else {
		fs.remove_trailing_directory_separator(fs.normalize_path(fs.combine_path2(nm_dir,
			module_name)))
	}
	pkg_dir := if pkg_name == '' || rest == '' {
		cand
	} else if res_is_clean_abs_posix(nm_dir) && nm_dir[nm_dir.len - 1] != `/`
		&& res_is_clean_rel_subpath(pkg_name) {
		append_path_segment(nm_dir, pkg_name)
	} else {
		fs.combine_path2(nm_dir, pkg_name)
	}

	if s.resolve_package_dir_only {
		if s.cached_dir_exists(pkg_dir) {
			return InternalResolved{
				path: pkg_dir
			}
		}
		return none
	}

	if rest != '' {
		rl := s.get_package_json_info_with_dir_state(pkg_dir, true)
		if rl.dir_missing {
			return none
		}
		root_pkg_info := if !isnil(rl.entry) {
			?&InfoCacheEntry(rl.entry)
		} else {
			?&InfoCacheEntry(none)
		}
		mut root_has_exports := false
		if rpi := root_pkg_info {
			if rpi.exists() {
				if rpkg := rpi.contents {
					root_has_exports = rpkg.fields.exports.kind != .not_present
					if (s.features & feature_exports) != 0 && !rpkg.fields.exports.is_falsy() {
						s.resolved_package_directory = true
						sub_rel := if res_is_clean_rel_subpath(rest) {
							'./' + rest
						} else {
							fs.combine_path2('.', rest)
						}
						return s.load_module_from_exports(rpi, exts, sub_rel)
					}
				}
			}
		}
		cl := s.get_package_json_info_with_dir_state(cand, true)
		mut pkg_info := if !isnil(cl.entry) {
			?&InfoCacheEntry(cl.entry)
		} else {
			?&InfoCacheEntry(none)
		}
		cand_dir_missing := cl.dir_missing
		if !root_has_exports && !isnil(cl.entry) {
			if rf := s.load_module_from_file(exts, cand) {
				if pi := pkg_info {
					mut res := rf
					res.package_id = s.get_package_id(res.path, pi)
					return res
				}
				return rf
			}
			if !cand_dir_missing {
				if rd := s.load_node_module_from_directory_worker_checked(exts, cand, pkg_info,
					true, false) {
					mut res := rd
					if pi := pkg_info {
						res.package_id = s.get_package_id(res.path, pi)
					}
					return res
				}
			}
		}
		pkg_info = root_pkg_info
		if pi := pkg_info {
			s.resolved_package_directory = true
			if pi.exists() {
				if pkg := pi.contents {
					if (s.features & feature_exports) != 0 && !pkg.fields.exports.is_falsy() {
						sub_rel := if res_is_clean_rel_subpath(rest) {
							'./' + rest
						} else {
							fs.combine_path2('.', rest)
						}
						return s.load_module_from_exports(pi, exts, sub_rel)
					}
					mut mut_pkg := unsafe { pkg }
					vp := mut_pkg.get_version_paths(mut s.traces, s.trace_enabled)
					if vp.exists {
						if _unlikely_(s.trace_enabled) && vp.version != '' {
							s.trace(6208, vp.version, ts_version_string, rest)
						}
						pp := try_parse_patterns_val(vp.paths)
						if fp := s.try_load_module_using_paths(exts, rest, pkg_dir, vp.paths,
							pp, fn [pi] (mut st ResolutionState, ex int, c string) ?InternalResolved {
								return st.load_nm_loader(ex, c, pi, '')
							}) {
							return fp
						}
					}
				}
			}
		}
		return s.load_nm_loader_checked(exts, cand, pkg_info, rest, if cand_dir_missing {
			DirCheckState.confirmed_missing
		} else {
			DirCheckState.confirmed_exists
		})
	}

	cl0 := s.get_package_json_info_with_dir_state(cand, true)
	pkg_info := if !isnil(cl0.entry) { ?&InfoCacheEntry(cl0.entry) } else { ?&InfoCacheEntry(none) }
	cand_dir_missing := cl0.dir_missing
	if pi := pkg_info {
		s.resolved_package_directory = true
		if pi.exists() {
			if pkg := pi.contents {
				if (s.features & feature_exports) != 0 && !pkg.fields.exports.is_falsy() {
					return s.load_module_from_exports(pi, exts, '.')
				}
			}
		}
	}

	return s.load_nm_loader_checked(exts, cand, pkg_info, '', if cand_dir_missing {
		DirCheckState.confirmed_missing
	} else {
		DirCheckState.confirmed_exists
	})
}

enum DirCheckState as u8 {
	unknown
	confirmed_exists
	confirmed_missing
}

fn (mut s ResolutionState) load_nm_loader(exts int, cand string, pkg_info ?&InfoCacheEntry, rest string) ?InternalResolved {
	return s.load_nm_loader_checked(exts, cand, pkg_info, rest, .unknown)
}

fn (mut s ResolutionState) load_nm_loader_checked(exts int, cand string, pkg_info ?&InfoCacheEntry, rest string, dir_state DirCheckState) ?InternalResolved {
	if rest != '' || !s.esm_mode {
		if rf := s.load_module_from_file(exts, cand) {
			mut res := rf
			if pi := pkg_info {
				res.package_id = s.get_package_id(res.path, pi)
			}
			return res
		}
	}
	should_try_dir := if dir_state != .confirmed_missing {
		true
	} else if pi := pkg_info {
		if pi.exists() {
			if pkg := pi.contents {
				pkg.fields.types_versions.kind == .object_kind
			} else {
				false
			}
		} else {
			false
		}
	} else {
		false
	}
	if should_try_dir {
		if rd := s.load_node_module_from_directory_worker_checked(exts, cand, pkg_info,
			dir_state == .confirmed_exists, dir_state == .confirmed_missing) {
			mut res := rd
			if pi := pkg_info {
				res.package_id = s.get_package_id(res.path, pi)
			}
			return res
		}
	}
	if rest == '' && s.esm_mode {
		if pi := pkg_info {
			if pi.exists() {
				if pkg := pi.contents {
					if pkg.fields.exports.kind == .not_present
						|| pkg.fields.exports.kind == .null_kind {
						idx_cand, ok_idx := if !s.trace_enabled {
							stack_join_segment_ptr(unsafe { &s.probe_pj[0] }, resolver_probe_cap,
								cand, 'index.js')
						} else {
							'', false
						}
						idx_res := if ok_idx {
							s.load_module_from_file(exts, idx_cand)
						} else {
							s.load_module_from_file(exts, append_path_segment(cand, 'index.js'))
						}
						if res := idx_res {
							mut res2 := res
							if ok_idx && res2.path.str == idx_cand.str {
								res2.path = res_heap_clone(res2.path)
							}
							res2.package_id = s.get_package_id(res2.path, pi)
							return res2
						}
					}
				}
			}
		}
	}
	return none
}

fn (mut s ResolutionState) node_load_module_by_relative_name(exts int, cand string, consider_pkg_json bool) ?InternalResolved {
	if _unlikely_(s.trace_enabled) {
		s.trace(6095, cand, format_extensions_trace(exts))
	}
	if !fs.has_trailing_directory_separator(cand) {
		parent, parent_borrowed := res_dir_view_checked(cand)
		if !s.trace_enabled && s.resolver.use_local_fs_cache
			&& s.resolver.use_case_sensitive_file_names && parent != ''
			&& !parent.ends_with('/node_modules') && !parent.ends_with('/@types') {
			ent := s.dir_listing_for(parent)
			res_free_unowned(parent, parent_borrowed)
			if ent.state != 2 {
				return none
			}
			if ent.files.len > 0 {
				if rf := s.load_module_from_file_checked(exts, cand, true) {
					mut res := rf
					if consider_pkg_json {
						pkg_dir := parse_node_module_from_path(res.path, false)
						if pkg_dir != '' {
							if pi := s.get_package_json_info(pkg_dir) {
								res.package_id = s.get_package_id(res.path, pi)
							}
						}
					}
					return res
				}
			}
		} else {
			dir_ok := s.cached_dir_exists(parent)
			if !dir_ok {
				if _unlikely_(s.trace_enabled) {
					s.trace(6148, parent)
				}
				res_free_unowned(parent, parent_borrowed)
				return none
			}
			res_free_unowned(parent, parent_borrowed)
			if rf := s.load_module_from_file_checked(exts, cand, true) {
				mut res := rf
				if consider_pkg_json {
					pkg_dir := parse_node_module_from_path(res.path, false)
					if pkg_dir != '' {
						if pi := s.get_package_json_info(pkg_dir) {
							res.package_id = s.get_package_id(res.path, pi)
						}
					}
				}
				return res
			}
		}
	}
	if !s.cached_dir_exists(cand) {
		if _unlikely_(s.trace_enabled) {
			s.trace(6148, cand)
		}
		return none
	}
	if !s.esm_mode {
		return s.load_node_module_from_directory_checked(exts, cand, consider_pkg_json,
			true)
	}
	return none
}

fn (mut s ResolutionState) load_module_from_file(exts int, cand string) ?InternalResolved {
	return s.load_module_from_file_checked(exts, cand, false)
}

fn (mut s ResolutionState) load_module_from_file_checked(exts int, cand string, parent_checked bool) ?InternalResolved {
	if r := s.load_module_from_file_no_implicit_extensions_checked(exts, cand, parent_checked) {
		return r
	}
	if !s.esm_mode {
		return s.try_adding_extensions_checked(cand, exts, '', parent_checked)
	}
	return none
}

fn (mut s ResolutionState) load_module_from_file_no_implicit_extensions(exts int, cand string) ?InternalResolved {
	return s.load_module_from_file_no_implicit_extensions_checked(exts, cand, false)
}

@[direct_array_access; noalloc]
fn has_dot_in_base_name(path string) bool {
	for i := path.len - 1; i >= 0; i-- {
		c := path[i]
		if c == `/` || c == `\\` {
			return false
		}
		if c == `.` {
			return true
		}
	}
	return false
}

fn (mut s ResolutionState) load_module_from_file_no_implicit_extensions_checked(exts int, cand string, parent_checked bool) ?InternalResolved {
	if !has_dot_in_base_name(cand) {
		return none
	}
	mut extensionless := fs.remove_file_extension(cand)
	if extensionless == cand {
		mut ext := get_longest_extension_from_path(cand, s.resolver.extra_extensions,
			false)
		if ext == '' {
			if idx := cand.last_index('.') {
				ext = res_str_view(cand, idx, cand.len)
			}
		}
		if ext != '' && cand.ends_with(ext) {
			extensionless = res_str_view(cand, 0, cand.len - ext.len)
		}
	}
	ext := res_str_view(cand, extensionless.len, cand.len)
	if _unlikely_(s.trace_enabled) {
		s.trace(6132, cand, ext)
	}
	res := s.try_adding_extensions_checked(extensionless, exts, ext, parent_checked)
	$if !gcboehm ? {
		if !s.trace_enabled && extensionless.str != cand.str && extensionless.len > 0
			&& extensionless.is_lit == 0 {
			unsafe {
				extensionless.free()
			}
		}
	}
	return res
}

fn get_longest_extension_from_path(path string, extra []string, ignore_case bool) string {
	mut longest := ''
	for ext in extra {
		matched := if ignore_case {
			ends_with_ignore_ascii_case(path, ext)
		} else {
			path.ends_with(ext)
		}
		if matched && ext.len > longest.len {
			longest = ext
		}
	}
	return longest
}

fn (mut s ResolutionState) try_adding_extensions(extensionless string, exts int, orig_ext string) ?InternalResolved {
	return s.try_adding_extensions_checked(extensionless, exts, orig_ext, false)
}

fn (mut s ResolutionState) try_adding_extensions_checked(extensionless string, exts int, orig_ext string, parent_checked bool) ?InternalResolved {
	if !s.trace_enabled && s.resolver.use_local_fs_cache
		&& s.resolver.use_case_sensitive_file_names {
		has_suffixes := if suffixes := s.compiler_options.module_suffixes {
			suffixes.len > 0
		} else {
			false
		}
		if !has_suffixes {
			parent, stem := split_parent_base_view(extensionless)
			if parent != '' && stem != '' && stem.len < 224
				&& !parent.ends_with('/node_modules') && !parent.ends_with('/@types') {
				ent := s.dir_listing_for(parent)
				if ent.state != 2 || ent.files.len == 0 {
					return none
				}
				prev_listed := s.ext_use_listed
				prev_files := s.ext_files
				prev_sorted := s.ext_files_sorted
				prev_stem := s.ext_stem
				s.ext_use_listed = true
				s.ext_files = ent.files
				s.ext_files_sorted = ent.sorted_files
				s.ext_stem = stem
				res := s.try_adding_extensions_dispatch(extensionless, exts, orig_ext)
				s.ext_use_listed = prev_listed
				s.ext_files = prev_files
				s.ext_files_sorted = prev_sorted
				s.ext_stem = prev_stem
				return res
			}
		}
	}
	if !parent_checked {
		dir, dir_borrowed := res_dir_view_checked(extensionless)
		if dir != '' && !s.cached_dir_exists(dir) {
			if _unlikely_(s.trace_enabled) {
				s.trace(6148, dir)
			}
			res_free_unowned(dir, dir_borrowed)
			return none
		}
		res_free_unowned(dir, dir_borrowed)
	}
	return s.try_adding_extensions_dispatch(extensionless, exts, orig_ext)
}

fn (mut s ResolutionState) try_adding_extensions_dispatch(extensionless string, exts int, orig_ext string) ?InternalResolved {
	match orig_ext {
		fs.ext_mjs, fs.ext_mts, fs.ext_dmts {
			is_ts := orig_ext == fs.ext_mts || orig_ext == fs.ext_dmts
			if (exts & ext_flag_ts) != 0 {
				if r := s.try_extension(fs.ext_mts, extensionless, is_ts) {
					return r
				}
			}
			if (exts & ext_flag_dts) != 0 {
				if r := s.try_extension(fs.ext_dmts, extensionless, is_ts) {
					return r
				}
			}
			if (exts & ext_flag_js) != 0 {
				if r := s.try_extension(fs.ext_mjs, extensionless, false) {
					return r
				}
			}
			return none
		}
		fs.ext_cjs, fs.ext_cts, fs.ext_dcts {
			is_ts := orig_ext == fs.ext_cts || orig_ext == fs.ext_dcts
			if (exts & ext_flag_ts) != 0 {
				if r := s.try_extension(fs.ext_cts, extensionless, is_ts) {
					return r
				}
			}
			if (exts & ext_flag_dts) != 0 {
				if r := s.try_extension(fs.ext_dcts, extensionless, is_ts) {
					return r
				}
			}
			if (exts & ext_flag_js) != 0 {
				if r := s.try_extension(fs.ext_cjs, extensionless, false) {
					return r
				}
			}
			return none
		}
		fs.ext_json {
			if (exts & ext_flag_dts) != 0 {
				if r := s.try_extension('.d.json.ts', extensionless, false) {
					return r
				}
			}
			if (exts & ext_flag_json) != 0 {
				if r := s.try_extension(fs.ext_json, extensionless, false) {
					return r
				}
			}
			return none
		}
		fs.ext_tsx, fs.ext_jsx {
			is_tsx := orig_ext == fs.ext_tsx
			if (exts & ext_flag_ts) != 0 {
				if r := s.try_extension(fs.ext_tsx, extensionless, is_tsx) {
					return r
				}
				if r := s.try_extension(fs.ext_ts, extensionless, is_tsx) {
					return r
				}
			}
			if (exts & ext_flag_dts) != 0 {
				if r := s.try_extension(fs.ext_dts, extensionless, is_tsx) {
					return r
				}
			}
			if (exts & ext_flag_js) != 0 {
				if r := s.try_extension(fs.ext_jsx, extensionless, false) {
					return r
				}
				if r := s.try_extension(fs.ext_js, extensionless, false) {
					return r
				}
			}
			return none
		}
		fs.ext_ts, fs.ext_dts, fs.ext_js, '' {
			is_ts := orig_ext == fs.ext_ts || orig_ext == fs.ext_dts
			if (exts & ext_flag_ts) != 0 {
				if r := s.try_extension(fs.ext_ts, extensionless, is_ts) {
					return r
				}
				if r := s.try_extension(fs.ext_tsx, extensionless, is_ts) {
					return r
				}
			}
			if (exts & ext_flag_dts) != 0 {
				if r := s.try_extension(fs.ext_dts, extensionless, is_ts) {
					return r
				}
			}
			if (exts & ext_flag_js) != 0 {
				if r := s.try_extension(fs.ext_js, extensionless, false) {
					return r
				}
				if r := s.try_extension(fs.ext_jsx, extensionless, false) {
					return r
				}
			}
			if s.is_config_lookup {
				if r := s.try_extension(fs.ext_json, extensionless, false) {
					return r
				}
			}
			return none
		}
		else {
			if str_slice_contains(s.resolver.extra_extensions, orig_ext) {
				if r := s.try_extension(orig_ext, extensionless, false) {
					mut res := r
					res.resolved_using_extra_ext = true
					return res
				}
			}
			if (exts & ext_flag_dts) != 0
				&& !res_is_declaration_file_name(extensionless + orig_ext) {
				if r := s.try_extension('.d' + orig_ext + '.ts', extensionless, false) {
					return r
				}
			}
			return none
		}
	}
}

fn (mut s ResolutionState) try_extension(ext string, extensionless string, resolved_using_ts bool) ?InternalResolved {
	if s.ext_use_listed && s.ext_stem.len + ext.len < 256 {
		probe, ok_probe := stack_join_suffix_ptr(unsafe { &s.ext_probe_buf[0] }, 256,
			s.ext_stem, ext)
		if ok_probe {
			if dir_listing_contains(s.ext_files, s.ext_files_sorted, probe) {
				return InternalResolved{
					path:                  extensionless + ext
					extension:             ext
					resolved_using_ts_ext: !s.candidate_ending_from_config && resolved_using_ts
				}
			}
			return none
		}
	}
	if !s.trace_enabled {
		has_suffixes := if suffixes := s.compiler_options.module_suffixes {
			suffixes.len > 0
		} else {
			false
		}
		if !has_suffixes {
			probe, ok_probe := stack_join_suffix_ptr(unsafe { &s.probe_ext[0] },
				resolver_probe_cap, extensionless, ext)
			if ok_probe {
				if s.cached_file_exists(probe) {
					return InternalResolved{
						path:                  extensionless + ext
						extension:             ext
						resolved_using_ts_ext: !s.candidate_ending_from_config && resolved_using_ts
					}
				}
				return none
			}
		}
	}
	file_name := extensionless + ext
	path, ok := s.try_file(file_name)
	if ok {
		return InternalResolved{
			path:                  path
			extension:             ext
			resolved_using_ts_ext: !s.candidate_ending_from_config && resolved_using_ts
		}
	}
	return none
}

fn (mut s ResolutionState) try_file(file_name string) (string, bool) {
	if suffixes := s.compiler_options.module_suffixes {
		if suffixes.len > 0 {
			ext := fs.try_get_extension_from_path(file_name)
			no_ext := if ext != '' && file_name.ends_with(ext) {
				file_name[..file_name.len - ext.len]
			} else {
				file_name
			}
			for suffix in suffixes {
				path := no_ext + suffix + ext
				if s.try_file_lookup(path) {
					return path, true
				}
			}
			return file_name, false
		}
	}
	return file_name, s.try_file_lookup(file_name)
}

fn (mut s ResolutionState) try_file_lookup(file_name string) bool {
	if s.cached_file_exists(file_name) {
		if _unlikely_(s.trace_enabled) {
			s.trace(6097, file_name)
		}
		return true
	}
	if _unlikely_(s.trace_enabled) {
		s.trace(6096, file_name)
	}
	return false
}

fn (mut s ResolutionState) load_node_module_from_directory(exts int, cand string, consider_pkg_json bool) ?InternalResolved {
	return s.load_node_module_from_directory_checked(exts, cand, consider_pkg_json, false)
}

fn (mut s ResolutionState) load_node_module_from_directory_checked(exts int, cand string, consider_pkg_json bool, dir_exists_checked bool) ?InternalResolved {
	pkg_info := if consider_pkg_json {
		s.get_package_json_info_worker(cand, !dir_exists_checked)
	} else {
		?&InfoCacheEntry(none)
	}
	return s.load_node_module_from_directory_worker_checked(exts, cand, pkg_info, dir_exists_checked,
		false)
}

fn (mut s ResolutionState) load_node_module_from_directory_worker(exts int, cand string, pkg_info ?&InfoCacheEntry) ?InternalResolved {
	return s.load_node_module_from_directory_worker_checked(exts, cand, pkg_info, false,
		false)
}

fn (mut s ResolutionState) load_node_module_from_directory_worker_checked(exts int, cand string, pkg_info ?&InfoCacheEntry, dir_exists_checked bool, skip_index_lookup bool) ?InternalResolved {
	mut package_file := ''
	mut vp := VersionPaths{}
	mut is_cjs_pkg := true
	if pi := pkg_info {
		if pi.exists() {
			if pkg := pi.contents {
				is_cjs_pkg = pkg.fields.pkg_type.value != 'module'
				mut mut_pkg := unsafe { pkg }
				vp = mut_pkg.get_version_paths(mut s.traces, s.trace_enabled)
				cmp_opts := fs.ComparePathsOptions{
					use_case_sensitive_file_names: s.resolver.use_case_sensitive_file_names
				}
				if cand == pi.package_directory
					|| fs.compare_paths(cand, pi.package_directory, cmp_opts) == 0 {
					f, ok := s.get_package_file(exts, pi)
					if ok {
						package_file = f
					}
				}
			}
		}
	}

	if vp.exists
		&& (package_file == '' || fs.contains_path(cand, package_file, fs.ComparePathsOptions{})) {
		mod_name := if package_file != '' {
			fs.get_relative_path_from_directory(cand, package_file, fs.ComparePathsOptions{})
		} else {
			idx := if s.is_config_lookup {
				append_path_segment(cand, 'tsconfig')
			} else {
				append_path_segment(cand, 'index')
			}
			fs.get_relative_path_from_directory(cand, idx, fs.ComparePathsOptions{})
		}
		if _unlikely_(s.trace_enabled) && vp.version != '' {
			s.trace(6208, vp.version, ts_version_string, mod_name)
		}
		pp := try_parse_patterns_val(vp.paths)
		if res := s.try_load_module_using_paths(exts, mod_name, cand, vp.paths, pp,
			fn [package_file, is_cjs_pkg] (mut st ResolutionState, ex int, c string) ?InternalResolved {
				return st.dir_field_loader(ex, c, package_file, is_cjs_pkg)
			}) {
			return res
		}
	}

	if package_file != '' {
		if res := s.dir_field_loader(exts, package_file, package_file, is_cjs_pkg) {
			return res
		}
	}

	if !s.esm_mode && !skip_index_lookup {
		if !dir_exists_checked && !s.cached_dir_exists(cand) {
			return none
		}
		idx_seg := if s.is_config_lookup { 'tsconfig' } else { 'index' }
		if !s.trace_enabled {
			idx_probe, ok_idx := stack_join_segment_ptr(unsafe { &s.probe_pj[0] },
				resolver_probe_cap, cand, idx_seg)
			if ok_idx {
				return s.load_module_from_file_checked(exts, idx_probe, true)
			}
		}
		return s.load_module_from_file_checked(exts, append_path_segment(cand, idx_seg),
			true)
	}
	return none
}

fn (mut s ResolutionState) dir_field_loader(exts int, cand string, package_file string, is_cjs_pkg bool) ?InternalResolved {
	if res := s.load_file_name_from_package_json_field(exts, cand, package_file) {
		return res
	}
	expanded := if exts == ext_flag_dts { ext_flag_ts | ext_flag_dts } else { exts }
	save_esm := s.esm_mode
	save_cfg := s.candidate_ending_from_config
	s.candidate_ending_from_config = true
	if is_cjs_pkg {
		s.esm_mode = false
	}
	res := s.node_load_module_by_relative_name(expanded, cand, false)
	s.esm_mode = save_esm
	s.candidate_ending_from_config = save_cfg
	return res
}

fn (mut s ResolutionState) load_file_name_from_package_json_field(exts int, cand string, pkg_json_val string) ?InternalResolved {
	if ((exts & ext_flag_ts) != 0 && res_has_impl_ts_file_extension(cand))
		|| ((exts & ext_flag_dts) != 0 && res_is_declaration_file_name(cand)) {
		path, ok := s.try_file(cand)
		if ok {
			ext := try_extract_ts_extension(path)
			resolved_ts := pkg_json_val.ends_with('*') && ext != ''
			return InternalResolved{
				path:                  path
				extension:             ext
				resolved_using_ts_ext: resolved_ts
			}
		}
		return none
	}
	if s.is_config_lookup && (exts & ext_flag_json) != 0
		&& fs.file_extension_is(cand, fs.ext_json) {
		path, ok := s.try_file(cand)
		if ok {
			return InternalResolved{
				path:      path
				extension: fs.ext_json
			}
		}
	}
	return s.load_module_from_file_no_implicit_extensions(exts, cand)
}

fn try_extract_ts_extension(file_name string) string {
	for ext in fs.supported_ts_extensions_flat {
		if fs.file_extension_is(file_name, ext) {
			return ext
		}
	}
	return ''
}

fn (mut s ResolutionState) get_package_file(exts int, pkg_info &InfoCacheEntry) (string, bool) {
	pkg := pkg_info.contents or { return '', false }
	if s.is_config_lookup {
		return s.get_pkg_json_path_field('tsconfig', &pkg.fields.tsconfig, pkg_info.package_directory)
	}
	if (exts & ext_flag_dts) != 0 {
		f1, ok1 := s.get_pkg_json_path_field('typings', &pkg.fields.typings, pkg_info.package_directory)
		if ok1 {
			return f1, true
		}
		f2, ok2 := s.get_pkg_json_path_field('types', &pkg.fields.types, pkg_info.package_directory)
		if ok2 {
			return f2, true
		}
	}
	if (exts & (ext_flag_impl | ext_flag_dts)) != 0 {
		return s.get_pkg_json_path_field('main', &pkg.fields.main, pkg_info.package_directory)
	}
	return '', false
}

fn (mut s ResolutionState) get_pkg_json_path_field(field_name string, field &ExpectedString, dir string) (string, bool) {
	if !field.present {
		if _unlikely_(s.trace_enabled) {
			s.trace(6100, field_name)
		}
		return '', false
	}
	if !field.valid {
		if _unlikely_(s.trace_enabled) {
			actual := if field.actual_type != '' { field.actual_type } else { 'unknown' }
			s.trace(6105, field_name, 'string', actual)
		}
		return '', false
	}
	if field.value == '' {
		if _unlikely_(s.trace_enabled) {
			s.trace(6220, field_name)
		}
		return '', false
	}
	val := field.value
	resolved := if val.starts_with('./') && res_is_clean_abs_posix(dir) && dir[dir.len - 1] != `/`
		&& res_is_clean_rel_subpath(val[2..]) {
		append_path_segment(dir, val[2..])
	} else {
		fs.normalize_path(fs.combine_path2(dir, val))
	}
	if _unlikely_(s.trace_enabled) {
		s.trace(6101, field_name, val, resolved)
	}
	return resolved, true
}

fn (mut s ResolutionState) get_package_json_info(pkg_dir string) ?&InfoCacheEntry {
	return s.get_package_json_info_worker(pkg_dir, true)
}

fn (mut s ResolutionState) get_package_json_info_worker(pkg_dir string, check_dir_exists bool) ?&InfoCacheEntry {
	l := s.get_package_json_info_with_dir_state(pkg_dir, check_dir_exists)
	if !isnil(l.entry) {
		return l.entry
	}
	return none
}

struct PkgJsonLookup {
	entry       &InfoCacheEntry = unsafe { nil }
	dir_missing bool
}

@[direct_array_access; inline]
fn is_node_modules_pkg_root(pkg_dir string) bool {
	idx := pkg_dir.last_index('/node_modules/') or { return false }
	tail_start := idx + 14
	if tail_start >= pkg_dir.len {
		return false
	}
	tail := pkg_dir[tail_start..]
	if tail == '.pnpm' || tail == '@types' || tail == '.bin' || tail == 'node_modules' {
		return false
	}
	slash := tail.index_u8(`/`)
	if slash < 0 {
		return true
	}
	if tail[0] != `@` || slash == 0 || slash + 1 >= tail.len {
		return false
	}
	return tail[slash + 1..].index_u8(`/`) < 0
}

fn (mut s ResolutionState) get_package_json_info_with_dir_state(pkg_dir string, check_dir_exists bool) PkgJsonLookup {
	return s.get_package_json_info_with_dir_state_ex(pkg_dir, check_dir_exists, true)
}

fn (mut s ResolutionState) get_package_json_info_with_dir_state_ex(pkg_dir string, check_dir_exists bool, allow_realpath_dedup bool) PkgJsonLookup {
	can_dir_cache := s.resolver.use_case_sensitive_file_names
	is_clean_dir := can_dir_cache && pkg_dir.len > 1 && pkg_dir[pkg_dir.len - 1] != `/`
		&& res_is_clean_abs_posix(pkg_dir)
	if is_clean_dir {
		if existing := s.resolver.package_json_cache.get_by_dir(pkg_dir) {
			if existing.exists() {
				if _unlikely_(s.trace_enabled) {
					tmp_pj := append_path_segment(pkg_dir, 'package.json')
					s.trace(6239, tmp_pj)
					unsafe {
						tmp_pj.free()
					}
				}
				out_entry := if existing.package_directory == pkg_dir {
					existing
				} else {
					existing.with_package_directory(res_heap_clone(pkg_dir))
				}
				return PkgJsonLookup{
					entry: out_entry
				}
			}
			if !check_dir_exists || existing.dir_state != 0 {
				if _unlikely_(s.trace_enabled) && existing.directory_exists {
					tmp_pj := append_path_segment(pkg_dir, 'package.json')
					s.trace(6240, tmp_pj)
					unsafe {
						tmp_pj.free()
					}
				}
				return PkgJsonLookup{
					dir_missing: existing.dir_state == 1
				}
			}
			dir_ok := s.cached_dir_exists(pkg_dir)
			if _unlikely_(s.trace_enabled) && dir_ok {
				tmp_pj := append_path_segment(pkg_dir, 'package.json')
				s.trace(6240, tmp_pj)
				unsafe {
					tmp_pj.free()
				}
			}
			return PkgJsonLookup{
				dir_missing: !dir_ok
			}
		}
	}
	skip_path_cache := is_clean_dir
		&& stdatomic.load_u64(&s.resolver.package_json_cache.has_path_entries) == 0
	mut pj_probe := ''
	mut ok_pj := false
	if !s.trace_enabled {
		pj_probe, ok_pj = stack_join_segment_ptr(unsafe { &s.probe_pj[0] }, resolver_probe_cap,
			pkg_dir, 'package.json')
	}
	mut pkg_json_path := ''
	if !skip_path_cache {
		lookup_pj := if ok_pj {
			pj_probe
		} else {
			pkg_json_path = append_path_segment(pkg_dir, 'package.json')
			pkg_json_path
		}
		if existing := s.resolver.package_json_cache.get(lookup_pj) {
			if can_dir_cache {
				s.resolver.package_json_cache.set_by_dir(res_heap_clone(pkg_dir), existing)
			}
			if existing.exists() {
				if _unlikely_(s.trace_enabled) {
					s.trace(6239, lookup_pj)
				}
				out_entry := if existing.package_directory == pkg_dir {
					existing
				} else {
					existing.with_package_directory(res_heap_clone(pkg_dir))
				}
				return PkgJsonLookup{
					entry: out_entry
				}
			}
			if !check_dir_exists || existing.dir_state != 0 {
				if _unlikely_(s.trace_enabled) && existing.directory_exists {
					s.trace(6240, lookup_pj)
				}
				return PkgJsonLookup{
					dir_missing: existing.dir_state == 1
				}
			}
			dir_ok := s.cached_dir_exists(pkg_dir)
			if _unlikely_(s.trace_enabled) && dir_ok {
				s.trace(6240, lookup_pj)
			}
			return PkgJsonLookup{
				dir_missing: !dir_ok
			}
		}
	}
	if allow_realpath_dedup && check_dir_exists && !s.trace_enabled && is_clean_dir
		&& is_node_modules_pkg_root(pkg_dir) {
		if !check_dir_exists || s.cached_dir_exists(pkg_dir) {
			real_pkg_dir := s.resolver.cached_realpath(pkg_dir)
			if real_pkg_dir != '' && real_pkg_dir != pkg_dir
				&& res_is_clean_abs_posix(real_pkg_dir) {
				real_res := s.get_package_json_info_with_dir_state_ex(real_pkg_dir,
					check_dir_exists, false)
				heap_pkg_dir := res_heap_clone(pkg_dir)
				if !isnil(real_res.entry) {
					aliased := real_res.entry.with_package_directory(heap_pkg_dir)
					stored := s.resolver.package_json_cache.set_by_dir(heap_pkg_dir, aliased)
					return PkgJsonLookup{
						entry: stored.with_package_directory(heap_pkg_dir)
					}
				}
				miss := &InfoCacheEntry{
					package_directory: heap_pkg_dir
					directory_exists:  !real_res.dir_missing && check_dir_exists
					dir_state:         if check_dir_exists {
						if real_res.dir_missing { u8(1) } else { u8(2) }
					} else {
						u8(0)
					}
				}
				s.resolver.package_json_cache.set_by_dir(heap_pkg_dir, miss)
				return PkgJsonLookup{
					dir_missing: real_res.dir_missing
				}
			}
		} else {
			heap_pkg_dir := res_heap_clone(pkg_dir)
			miss := &InfoCacheEntry{
				package_directory: heap_pkg_dir
				directory_exists:  false
				dir_state:         1
			}
			s.resolver.package_json_cache.set_by_dir(heap_pkg_dir, miss)
			return PkgJsonLookup{
				dir_missing: true
			}
		}
	}
	return s.load_package_json_info_locked(pkg_dir, check_dir_exists, is_clean_dir, can_dir_cache,
		skip_path_cache, pj_probe, ok_pj, pkg_json_path)
}

fn (mut s ResolutionState) load_package_json_info_locked(pkg_dir string, check_dir_exists bool, is_clean_dir bool, can_dir_cache bool, skip_path_cache bool, pj_probe string, ok_pj bool, pkg_json_path_in string) PkgJsonLookup {
	pj_mu_idx := if pkg_dir.len > 0 { int(hash_str64(pkg_dir) & 255) } else { 0 }
	if !s.resolver.single_threaded {
		s.resolver.pkg_load_mu[pj_mu_idx].lock()
	}
	defer {
		if !s.resolver.single_threaded {
			s.resolver.pkg_load_mu[pj_mu_idx].unlock()
		}
	}
	if is_clean_dir {
		if existing := s.resolver.package_json_cache.get_by_dir(pkg_dir) {
			if existing.exists() {
				if _unlikely_(s.trace_enabled) {
					tmp_pj := append_path_segment(pkg_dir, 'package.json')
					s.trace(6239, tmp_pj)
					unsafe {
						tmp_pj.free()
					}
				}
				out_entry := if existing.package_directory == pkg_dir {
					existing
				} else {
					existing.with_package_directory(res_heap_clone(pkg_dir))
				}
				return PkgJsonLookup{
					entry: out_entry
				}
			}
			if !check_dir_exists || existing.dir_state != 0 {
				if _unlikely_(s.trace_enabled) && existing.directory_exists {
					tmp_pj := append_path_segment(pkg_dir, 'package.json')
					s.trace(6240, tmp_pj)
					unsafe {
						tmp_pj.free()
					}
				}
				return PkgJsonLookup{
					dir_missing: existing.dir_state == 1
				}
			}
			dir_ok := s.cached_dir_exists(pkg_dir)
			if _unlikely_(s.trace_enabled) && dir_ok {
				tmp_pj := append_path_segment(pkg_dir, 'package.json')
				s.trace(6240, tmp_pj)
				unsafe {
					tmp_pj.free()
				}
			}
			return PkgJsonLookup{
				dir_missing: !dir_ok
			}
		}
	}
	mut pkg_json_path := pkg_json_path_in
	if !skip_path_cache {
		lookup_pj := if ok_pj {
			pj_probe
		} else {
			if pkg_json_path == '' {
				pkg_json_path = append_path_segment(pkg_dir, 'package.json')
			}
			pkg_json_path
		}
		if existing := s.resolver.package_json_cache.get(lookup_pj) {
			if can_dir_cache {
				s.resolver.package_json_cache.set_by_dir(res_heap_clone(pkg_dir), existing)
			}
			if existing.exists() {
				if _unlikely_(s.trace_enabled) {
					s.trace(6239, lookup_pj)
				}
				out_entry := if existing.package_directory == pkg_dir {
					existing
				} else {
					existing.with_package_directory(res_heap_clone(pkg_dir))
				}
				return PkgJsonLookup{
					entry: out_entry
				}
			}
			if !check_dir_exists || existing.dir_state != 0 {
				if _unlikely_(s.trace_enabled) && existing.directory_exists {
					s.trace(6240, lookup_pj)
				}
				return PkgJsonLookup{
					dir_missing: existing.dir_state == 1
				}
			}
			dir_ok := s.cached_dir_exists(pkg_dir)
			if _unlikely_(s.trace_enabled) && dir_ok {
				s.trace(6240, lookup_pj)
			}
			return PkgJsonLookup{
				dir_missing: !dir_ok
			}
		}
	}
	dir_exists := if check_dir_exists || s.trace_enabled {
		s.cached_dir_exists(pkg_dir)
	} else {
		true
	}
	if dir_exists {
		probe_pj := if ok_pj {
			pj_probe
		} else {
			if pkg_json_path == '' {
				pkg_json_path = append_path_segment(pkg_dir, 'package.json')
			}
			pkg_json_path
		}
		mut found_pj := false
		mut contents := ''
		if !s.trace_enabled && !s.resolver.use_local_fs_cache {
			if read_txt := s.resolver.vfs.read_file(probe_pj) {
				contents = read_txt
				found_pj = true
			}
		} else if s.cached_file_exists(probe_pj) {
			if _unlikely_(s.trace_enabled) {
				s.trace(6099, probe_pj)
			}
			contents = s.resolver.vfs.read_file(probe_pj) or { '' }
			found_pj = true
		}
		if found_pj {
			fields, parseable := parse_package_json_selective(contents)
			unsafe {
				contents.free()
			}
			heap_pkg_dir := res_heap_clone(pkg_dir)
			entry := &InfoCacheEntry{
				package_directory: heap_pkg_dir
				directory_exists:  true
				dir_state:         2
				contents:          &PackageJson{
					fields:    fields
					parseable: parseable
				}
			}
			if s.skip_pkg_cache_write {
				return PkgJsonLookup{
					entry: entry
				}
			}
			if is_clean_dir {
				stored := s.resolver.package_json_cache.set_by_dir(heap_pkg_dir, entry)
				return PkgJsonLookup{
					entry: stored.with_package_directory(heap_pkg_dir)
				}
			}
			if pkg_json_path == '' {
				pkg_json_path = append_path_segment(heap_pkg_dir, 'package.json')
			}
			stored := s.resolver.package_json_cache.set(pkg_json_path, entry)
			if s.resolver.use_case_sensitive_file_names {
				s.resolver.package_json_cache.set_by_dir(heap_pkg_dir, stored)
			}
			return PkgJsonLookup{
				entry: stored.with_package_directory(heap_pkg_dir)
			}
		}
	}
	if dir_exists && _unlikely_(s.trace_enabled) {
		if pkg_json_path == '' {
			pkg_json_path = append_path_segment(pkg_dir, 'package.json')
		}
		s.trace(6096, pkg_json_path)
	}
	dstate := if check_dir_exists || s.trace_enabled {
		if dir_exists { u8(2) } else { u8(1) }
	} else {
		u8(0)
	}
	heap_pkg_dir := res_heap_clone(pkg_dir)
	miss := &InfoCacheEntry{
		package_directory: heap_pkg_dir
		directory_exists:  if check_dir_exists || s.trace_enabled { dir_exists } else { false }
		dir_state:         dstate
	}
	if is_clean_dir {
		s.resolver.package_json_cache.set_by_dir(heap_pkg_dir, miss)
	} else {
		if pkg_json_path == '' {
			pkg_json_path = append_path_segment(heap_pkg_dir, 'package.json')
		}
		s.resolver.package_json_cache.set(pkg_json_path, miss)
		if s.resolver.use_case_sensitive_file_names {
			s.resolver.package_json_cache.set_by_dir(heap_pkg_dir, miss)
		}
	}
	return PkgJsonLookup{
		dir_missing: dstate == 1
	}
}

fn (mut s ResolutionState) get_package_id(resolved_file string, pkg_info &InfoCacheEntry) PackageId {
	pkg := pkg_info.contents or { return PackageId{} }
	name, ok_name := pkg.fields.name.get_value()
	version, ok_ver := pkg.fields.version.get_value()
	if !ok_name || !ok_ver {
		return PackageId{}
	}
	sub := if resolved_file.len > pkg_info.package_directory.len {
		resolved_file[pkg_info.package_directory.len + 1..]
	} else {
		''
	}
	return PackageId{
		name:              name
		version:           version
		sub_module_name:   sub
		peer_dependencies: s.read_peer_deps(pkg_info)
	}
}

fn (mut s ResolutionState) read_peer_deps(pkg_info &InfoCacheEntry) string {
	pkg := pkg_info.contents or { return '' }
	peers, ok := pkg.fields.peer_dependencies.get_value()
	if !ok {
		if _unlikely_(s.trace_enabled) {
			if pkg.fields.peer_dependencies.present {
				actual := if pkg.fields.peer_dependencies.actual_type != '' {
					pkg.fields.peer_dependencies.actual_type
				} else {
					'unknown'
				}
				s.trace(6105, 'peerDependencies', 'object', actual)
			} else {
				s.trace(6100, 'peerDependencies')
			}
		}
		return ''
	}
	if peers.len == 0 {
		return ''
	}
	if !s.trace_enabled {
		mut mut_pkg := unsafe { pkg }
		mut_pkg.mu.lock()
		if mut_pkg.peer_deps_loaded {
			cached := mut_pkg.peer_deps_str
			mut_pkg.mu.unlock()
			return cached
		}
		mut_pkg.mu.unlock()
	} else {
		s.trace(6281)
	}
	real_dir := s.real_path(pkg_info.package_directory)
	nm_idx := real_dir.last_index('/node_modules') or { return '' }
	nm_root := real_dir[..nm_idx + '/node_modules'.len] + '/'
	mut names := peers.keys()
	names.sort()
	mut out := []u8{cap: 32}
	for name in names {
		peer_probe, ok_peer := stack_join_suffix_ptr(unsafe { &s.probe_ext[0] },
			resolver_probe_cap, nm_root, name)
		peer_pkg := if ok_peer {
			s.get_package_json_info_worker(peer_probe, s.trace_enabled)
		} else {
			tmp := nm_root + name
			r := s.get_package_json_info_worker(tmp, s.trace_enabled)
			unsafe {
				tmp.free()
			}
			r
		}
		if ppkg := peer_pkg {
			if p := ppkg.contents {
				ver := p.fields.version.value
				out << `+`
				for i in 0 .. name.len {
					out << name[i]
				}
				out << `@`
				for i in 0 .. ver.len {
					out << ver[i]
				}
				if _unlikely_(s.trace_enabled) {
					s.trace(6282, name, ver)
				}
			} else if _unlikely_(s.trace_enabled) {
				s.trace(6283, name)
			}
		} else if _unlikely_(s.trace_enabled) {
			s.trace(6283, name)
		}
	}
	unsafe {
		(&array(voidptr(&names))).free()
		if nm_root.len > 0 {
			nm_root.free()
		}
	}
	res := out.bytestr()
	if !s.trace_enabled {
		mut mut_pkg := unsafe { pkg }
		mut_pkg.mu.lock()
		if !mut_pkg.peer_deps_loaded {
			mut_pkg.peer_deps_str = res
			mut_pkg.peer_deps_loaded = true
		}
		mut_pkg.mu.unlock()
	}
	return res
}

fn (mut s ResolutionState) create_resolved_module_handling_symlink(r InternalResolved) ResolvedModule {
	is_ext := r.path.contains('/node_modules/')
	mut res := r
	if s.compiler_options.preserve_symlinks != .ts_true && is_ext && res.original_path == ''
		&& !fs.is_external_module_name_relative(s.name) {
		orig, real := s.get_original_and_resolved_file_name(res.path)
		if orig != '' {
			res.path = real
			res.original_path = orig
		}
	}
	return s.create_resolved_module(res, is_ext)
}

fn (s &ResolutionState) create_resolved_module(r ?InternalResolved, is_external bool) ResolvedModule {
	mut out := ResolvedModule{
		resolution_diagnostics: s.diagnostics
	}
	if res := r {
		out.resolved_file_name = res.path
		out.original_path = res.original_path
		out.is_external_library_import = is_external
		out.resolved_using_ts_extension = res.resolved_using_ts_ext
		out.resolved_using_extra_ext = res.resolved_using_extra_ext
		out.extension = res.extension
		out.package_id = res.package_id
	}
	return out
}

fn (mut s ResolutionState) real_path(path string) string {
	resolved := fs.normalize_path(s.resolver.cached_realpath(path))
	if _unlikely_(s.trace_enabled) {
		s.trace(6130, path, resolved)
	}
	return resolved
}

fn (mut s ResolutionState) get_original_and_resolved_file_name(file_name string) (string, string) {
	resolved_name := s.real_path(file_name)
	if file_name == resolved_name {
		return '', file_name
	}
	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: s.resolver.use_case_sensitive_file_names
		current_directory:             s.resolver.current_directory
	}
	if fs.compare_paths(file_name, resolved_name, cmp_opts) == 0 {
		return '', file_name
	}
	return file_name, resolved_name
}

fn (s &ResolutionState) condition_matches(cond string) bool {
	if cond == 'default' || str_slice_contains(s.conditions, cond) {
		return true
	}
	if !str_slice_contains(s.conditions, 'types') {
		return false
	}
	return is_applicable_versioned_types_key(cond)
}

@[direct_array_access]
fn normalize_path_for_cjs_resolution(containing_dir string, module_name string) string {
	is_dot_tail := module_name == '.' || module_name == '..' || module_name.ends_with('/.')
		|| module_name.ends_with('/..') || module_name.ends_with('\\.')
		|| module_name.ends_with('\\..')
	if !is_dot_tail && containing_dir.len > 0 && containing_dir[0] == `/`
		&& module_name.len >= 3 && module_name[0] == `.` && module_name[1] == `/`
		&& !res_has_u8(module_name, `\\`) && !res_has_dot_segments(module_name)
		&& !res_has_double_slash(module_name) {
		return append_path_segment(containing_dir, res_str_view(module_name, 2, module_name.len))
	}
	combined := fs.combine_path2(containing_dir, module_name)
	norm := fs.normalize_path(combined)
	if is_dot_tail {
		return fs.ensure_trailing_directory_separator(norm)
	}
	return norm
}

fn matches_pattern_with_trailer(target string, name string) bool {
	if target.ends_with('*') || name.len + 1 < target.len {
		return false
	}
	idx := res_index_u8(target, `*`)
	if idx < 0 {
		return false
	}
	before := res_str_view(target, 0, idx)
	after := res_str_view(target, idx + 1, target.len)
	return name.starts_with(before) && name.ends_with(after)
}

@[inline]
fn extension_is_ok(exts int, ext string) bool {
	if (exts & ext_flag_js) != 0
		&& (ext == fs.ext_js || ext == fs.ext_jsx || ext == fs.ext_mjs || ext == fs.ext_cjs) {
		return true
	}
	if (exts & ext_flag_ts) != 0
		&& (ext == fs.ext_ts || ext == fs.ext_tsx || ext == fs.ext_mts || ext == fs.ext_cts) {
		return true
	}
	if (exts & ext_flag_dts) != 0
		&& (ext == fs.ext_dts || ext == fs.ext_dmts || ext == fs.ext_dcts) {
		return true
	}
	if (exts & ext_flag_json) != 0 && ext == fs.ext_json {
		return true
	}
	return false
}
