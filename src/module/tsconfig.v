module module

import diag
import fs
import mem
import runtime
import sync
import sync.stdatomic

// ============================================================================
// Glob Matcher (TS7 vfsmatch semantics)
// ============================================================================

pub enum GlobUsage as u8 {
	files
	directories
	exclude
}

pub const unlimited_depth = int(1_000_000_000)

enum GlobComponentKind as u8 {
	literal
	wildcard
	double_asterisk
}

enum GlobSegmentKind as u8 {
	literal
	star
	question
}

struct GlobSegment {
	kind    GlobSegmentKind
	literal string
}

struct GlobComponent {
	kind                 GlobComponentKind
	literal              string
	segments             []GlobSegment
	skip_package_folders bool
	has_min_lit          bool
}

struct GlobPattern {
	components     []GlobComponent
	is_exclude     bool
	case_sensitive bool
	exclude_min_js bool
}

pub fn is_implicit_glob(last_component string) bool {
	return !last_component.contains('.') && !last_component.contains('*')
		&& !last_component.contains('?')
}

fn compile_glob_pattern(spec string, base_path string, usage GlobUsage, case_sensitive bool) ?GlobPattern {
	mut parts := fs.get_normalized_path_components(spec, base_path)
	if parts.len == 0 {
		return none
	}
	if usage != .exclude && parts[parts.len - 1] == '**' {
		return none
	}
	parts[0] = fs.remove_trailing_directory_separator(parts[0])
	if is_implicit_glob(parts[parts.len - 1]) {
		parts << '**'
		parts << '*'
	}
	mut comps := []GlobComponent{cap: parts.len}
	for part in parts {
		comps << parse_glob_component(part, usage != .exclude)
	}
	return GlobPattern{
		components:     comps
		is_exclude:     usage == .exclude
		case_sensitive: case_sensitive
		exclude_min_js: usage == .files
	}
}

fn parse_glob_component(s string, is_include bool) GlobComponent {
	if s == '**' {
		return GlobComponent{
			kind: .double_asterisk
		}
	}
	if !s.contains('*') && !s.contains('?') {
		return GlobComponent{
			kind:    .literal
			literal: s
		}
	}
	segs := parse_glob_segments(s)
	mut has_min := false
	for seg in segs {
		if seg.kind == .literal {
			if contains_ignore_ascii_case(seg.literal, '.min.js')
				|| contains_ignore_ascii_case(seg.literal, '.min.') {
				has_min = true
				break
			}
		}
	}
	return GlobComponent{
		kind:                 .wildcard
		segments:             segs
		skip_package_folders: is_include
		has_min_lit:          has_min
	}
}

fn parse_glob_segments(s string) []GlobSegment {
	mut segs := []GlobSegment{}
	mut start := 0
	for i in 0 .. s.len {
		if s[i] == `*` || s[i] == `?` {
			if i > start {
				segs << GlobSegment{
					kind:    .literal
					literal: s[start..i]
				}
			}
			segs << GlobSegment{
				kind: if s[i] == `*` { GlobSegmentKind.star } else { GlobSegmentKind.question }
			}
			start = i + 1
		}
	}
	if start < s.len {
		segs << GlobSegment{
			kind:    .literal
			literal: s[start..]
		}
	}
	return segs
}

@[direct_array_access; inline]
fn next_path_part(s string, offset_in int) (string, int, bool) {
	mut offset := offset_in
	if offset >= s.len {
		return '', offset, false
	}
	if offset == 0 && s[0] == `/` {
		return '', 1, true
	}
	for offset < s.len && s[offset] == `/` {
		offset++
	}
	if offset >= s.len {
		return '', offset, false
	}
	if slash := s.index_after('/', offset) {
		return s[offset..slash], slash, true
	}
	return s[offset..], s.len, true
}

@[inline; noalloc]
fn (p &GlobPattern) pattern_satisfied(comp_idx int) bool {
	for i in comp_idx .. p.components.len {
		if p.components[i].kind != .double_asterisk {
			return false
		}
	}
	return true
}

@[direct_array_access; inline]
fn eq_ignore_ascii_case(a string, b string) bool {
	if a.len != b.len {
		return false
	}
	for i in 0 .. a.len {
		mut ca := a[i]
		mut cb := b[i]
		if _unlikely_(ca >= 0x80 || cb >= 0x80) {
			return a.to_lower() == b.to_lower()
		}
		if ca >= `A` && ca <= `Z` {
			ca += `a` - `A`
		}
		if cb >= `A` && cb <= `Z` {
			cb += `a` - `A`
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@[direct_array_access; inline]
fn ends_with_ignore_ascii_case(s string, suffix string) bool {
	if s.len < suffix.len {
		return false
	}
	off := s.len - suffix.len
	for i in 0 .. suffix.len {
		mut ca := s[off + i]
		mut cb := suffix[i]
		if _unlikely_(ca >= 0x80 || cb >= 0x80) {
			return s.to_lower().ends_with(suffix.to_lower())
		}
		if ca >= `A` && ca <= `Z` {
			ca += `a` - `A`
		}
		if cb >= `A` && cb <= `Z` {
			cb += `a` - `A`
		}
		if ca != cb {
			return false
		}
	}
	return true
}

@[direct_array_access]
fn contains_ignore_ascii_case(s string, sub string) bool {
	if sub.len == 0 {
		return true
	}
	if s.len < sub.len {
		return false
	}
	limit := s.len - sub.len + 1
	for i in 0 .. limit {
		mut ok := true
		for j in 0 .. sub.len {
			mut ca := s[i + j]
			mut cb := sub[j]
			if _unlikely_(ca >= 0x80 || cb >= 0x80) {
				return s.to_lower().contains(sub.to_lower())
			}
			if ca >= `A` && ca <= `Z` {
				ca += `a` - `A`
			}
			if cb >= `A` && cb <= `Z` {
				cb += `a` - `A`
			}
			if ca != cb {
				ok = false
				break
			}
		}
		if ok {
			return true
		}
	}
	return false
}

@[inline]
fn (p &GlobPattern) strings_equal(a string, b string) bool {
	if p.case_sensitive {
		return a == b
	}
	return eq_ignore_ascii_case(a, b)
}

@[direct_array_access; inline]
fn is_hidden_path_segment(name string) bool {
	return name.len > 0 && name[0] == `.`
}

@[direct_array_access; inline]
fn is_package_folder(name string) bool {
	if name.len == 12 {
		return eq_ignore_ascii_case(name, 'node_modules')
	}
	if name.len == 13 {
		return eq_ignore_ascii_case(name, 'jspm_packages')
	}
	if name.len == 16 {
		return eq_ignore_ascii_case(name, 'bower_components')
	}
	return false
}

fn (p &GlobPattern) match_segments(segs []GlobSegment, s string) bool {
	mut seg_idx := 0
	mut s_idx := 0
	mut star_seg := -1
	mut star_s := 0
	for s_idx < s.len {
		if seg_idx < segs.len {
			seg := segs[seg_idx]
			match seg.kind {
				.literal {
					end := s_idx + seg.literal.len
					if end <= s.len && p.strings_equal(seg.literal, s[s_idx..end]) {
						s_idx = end
						seg_idx++
						continue
					}
				}
				.question {
					if s[s_idx] != `/` {
						_, sz := diag.decode_utf8_at(s, s_idx)
						s_idx += if sz > 0 { sz } else { 1 }
						seg_idx++
						continue
					}
				}
				.star {
					star_seg = seg_idx
					star_s = s_idx
					seg_idx++
					continue
				}
			}
		}
		if star_seg >= 0 && star_s < s.len && s[star_s] != `/` {
			_, sz := diag.decode_utf8_at(s, star_s)
			star_s += if sz > 0 { sz } else { 1 }
			s_idx = star_s
			seg_idx = star_seg + 1
			continue
		}
		return false
	}
	for seg_idx < segs.len && segs[seg_idx].kind == .star {
		seg_idx++
	}
	return seg_idx >= segs.len
}

@[inline]
fn (p &GlobPattern) should_include_min_js(filename string, segs []GlobSegment) bool {
	if !p.exclude_min_js {
		return true
	}
	has_min := if p.case_sensitive {
		filename.ends_with('.min.js')
	} else {
		ends_with_ignore_ascii_case(filename, '.min.js')
	}
	if !has_min {
		return true
	}
	for seg in segs {
		if seg.kind == .literal {
			if p.case_sensitive {
				if seg.literal.contains('.min.js') || seg.literal.contains('.min.') {
					return true
				}
			} else if contains_ignore_ascii_case(seg.literal, '.min.js')
				|| contains_ignore_ascii_case(seg.literal, '.min.') {
				return true
			}
		}
	}
	return false
}

@[direct_array_access; inline]
fn (p &GlobPattern) should_include_min_js_comp(filename string, comp &GlobComponent) bool {
	if !p.exclude_min_js {
		return true
	}
	if comp.has_min_lit {
		return true
	}
	has_min := if p.case_sensitive {
		filename.ends_with('.min.js')
	} else {
		ends_with_ignore_ascii_case(filename, '.min.js')
	}
	return !has_min
}

@[direct_array_access]
fn (p &GlobPattern) match_wildcard(segs []GlobSegment, s string) bool {
	if !p.is_exclude && segs.len > 0 && is_hidden_path_segment(s)
		&& (segs[0].kind == .star || segs[0].kind == .question) {
		return false
	}
	if segs.len == 2 && segs[0].kind == .star && segs[1].kind == .literal {
		suffix := segs[1].literal
		if s.len < suffix.len || !p.strings_equal(suffix, s[s.len - suffix.len..]) {
			return false
		}
		return p.should_include_min_js(s, segs)
	}
	return p.match_segments(segs, s) && p.should_include_min_js(s, segs)
}

@[direct_array_access]
fn (p &GlobPattern) match_wildcard_comp(comp &GlobComponent, s string) bool {
	segs := comp.segments
	if !p.is_exclude && segs.len > 0 && is_hidden_path_segment(s)
		&& (segs[0].kind == .star || segs[0].kind == .question) {
		return false
	}
	if segs.len == 2 && segs[0].kind == .star && segs[1].kind == .literal {
		suffix := segs[1].literal
		if s.len < suffix.len || !p.strings_equal(suffix, s[s.len - suffix.len..]) {
			return false
		}
		return p.should_include_min_js_comp(s, comp)
	}
	return p.match_segments(segs, s) && p.should_include_min_js_comp(s, comp)
}

fn (p &GlobPattern) match_path(path string, path_offset_in int, comp_idx_in int, prefix_only bool) bool {
	mut path_offset := path_offset_in
	mut comp_idx := comp_idx_in
	for {
		part, next_off, ok := next_path_part(path, path_offset)
		if !ok {
			if prefix_only {
				return true
			}
			return p.pattern_satisfied(comp_idx)
		}
		if comp_idx >= p.components.len {
			return p.is_exclude && !prefix_only
		}
		comp := p.components[comp_idx]
		match comp.kind {
			.double_asterisk {
				if p.match_path(path, path_offset, comp_idx + 1, prefix_only) {
					return true
				}
				if !p.is_exclude
					&& (is_hidden_path_segment(part) || is_package_folder(part)) {
					return false
				}
				path_offset = next_off
				continue
			}
			.literal {
				if !p.strings_equal(comp.literal, part) {
					return false
				}
			}
			.wildcard {
				if comp.skip_package_folders && is_package_folder(part) {
					return false
				}
				if !p.match_wildcard(comp.segments, part) {
					return false
				}
			}
		}
		path_offset = next_off
		comp_idx++
	}
	return false
}

pub struct SpecMatcher {
	includes     []GlobPattern
	excludes     []GlobPattern
	had_includes bool
}

pub fn new_spec_matcher(specs []string, base_path string, usage GlobUsage, case_sensitive bool) ?SpecMatcher {
	if specs.len == 0 {
		return none
	}
	mut includes := []GlobPattern{cap: specs.len}
	for s in specs {
		if p := compile_glob_pattern(s, base_path, usage, case_sensitive) {
			includes << p
		}
	}
	return SpecMatcher{
		includes:     includes
		had_includes: true
	}
}

pub fn (m &SpecMatcher) match_string(path string) bool {
	return m.match_index(path) >= 0
}

pub fn (m &SpecMatcher) match_index(path string) int {
	for ex in m.excludes {
		if ex.match_path(path, 0, 0, false) {
			return -1
		}
	}
	if m.includes.len == 0 {
		return if m.had_includes { -1 } else { 0 }
	}
	for i, inc in m.includes {
		if inc.match_path(path, 0, 0, false) {
			return i
		}
	}
	return -1
}

fn (m &SpecMatcher) match_directory(path string) bool {
	for ex in m.excludes {
		if ex.match_path(path, 0, 0, false) {
			return false
		}
	}
	if m.includes.len == 0 {
		return !m.had_includes
	}
	for inc in m.includes {
		if inc.match_path(path, 0, 0, true) {
			return true
		}
	}
	return false
}

fn new_glob_matcher(include_specs []string, exclude_specs []string, base_path string, case_sensitive bool, usage GlobUsage) SpecMatcher {
	mut includes := []GlobPattern{cap: include_specs.len}
	mut excludes := []GlobPattern{cap: exclude_specs.len}
	for s in include_specs {
		if p := compile_glob_pattern(s, base_path, usage, case_sensitive) {
			includes << p
		}
	}
	for s in exclude_specs {
		if p := compile_glob_pattern(s, base_path, .exclude, case_sensitive) {
			if usage == .directories && p.components.len >= 2
				&& p.components[p.components.len - 1].kind == .wildcard
				&& p.components[p.components.len - 2].kind == .double_asterisk
				&& p.components[p.components.len - 1].segments.len == 1
				&& p.components[p.components.len - 1].segments[0].kind == .star {
				excludes << GlobPattern{
					components:     p.components[..p.components.len - 1]
					is_exclude:     p.is_exclude
					case_sensitive: p.case_sensitive
					exclude_min_js: p.exclude_min_js
				}
			} else {
				excludes << p
			}
		}
	}
	return SpecMatcher{
		includes:     includes
		excludes:     excludes
		had_includes: include_specs.len > 0
	}
}

fn get_include_base_path(absolute string) string {
	star_idx := absolute.index('*') or { -1 }
	q_idx := absolute.index('?') or { -1 }
	mut w_idx := -1
	if star_idx >= 0 && q_idx >= 0 {
		w_idx = if star_idx < q_idx { star_idx } else { q_idx }
	} else if star_idx >= 0 {
		w_idx = star_idx
	} else {
		w_idx = q_idx
	}
	if w_idx < 0 {
		if fs.extension(absolute) == '' {
			return absolute
		}
		return fs.remove_trailing_directory_separator(fs.get_directory_path(absolute))
	}
	slash := absolute[..w_idx].last_index('/') or { 0 }
	return absolute[..slash]
}

fn get_base_paths(path string, includes []string, use_case_sensitive bool) []string {
	mut base_paths := [path]
	if includes.len == 0 {
		return base_paths
	}
	cmp_opts := fs.ComparePathsOptions{
		current_directory:             path
		use_case_sensitive_file_names: use_case_sensitive
	}
	mut inc_bases := []string{cap: includes.len}
	for inc in includes {
		abs := if fs.is_rooted_disk_path(inc) {
			inc
		} else {
			fs.normalize_path(fs.combine_paths(path, inc))
		}
		inc_bases << get_include_base_path(abs)
	}
	inc_bases.sort_with_compare(fn [cmp_opts] (a &string, b &string) int {
		return fs.compare_paths(*a, *b, cmp_opts)
	})
	for ib in inc_bases {
		mut covered := false
		for bp in base_paths {
			if fs.contains_path(bp, ib, cmp_opts) {
				covered = true
				break
			}
		}
		if !covered {
			base_paths << ib
		}
	}
	return base_paths
}

@[direct_array_access; inline]
fn expand_glob_epsilon(p &GlobPattern, mask_in u64) u64 {
	mut m := mask_in
	for i in 0 .. p.components.len {
		if (m & (u64(1) << u64(i))) != 0 && p.components[i].kind == .double_asterisk {
			m |= u64(1) << u64(i + 1)
		}
	}
	return m
}

@[direct_array_access]
fn step_glob_mask(p &GlobPattern, mask u64, part string) u64 {
	if mask == 0 {
		return 0
	}
	n := p.components.len
	mut next := u64(0)
	if p.is_exclude && (mask & (u64(1) << u64(n))) != 0 {
		next |= u64(1) << u64(n)
	}
	for i in 0 .. n {
		if (mask & (u64(1) << u64(i))) == 0 {
			continue
		}
		comp := &p.components[i]
		match comp.kind {
			.double_asterisk {
				if p.is_exclude || (!is_hidden_path_segment(part) && !is_package_folder(part)) {
					next |= u64(1) << u64(i)
				}
			}
			.literal {
				if p.strings_equal(comp.literal, part) {
					next |= u64(1) << u64(i + 1)
				}
			}
			.wildcard {
				if !(comp.skip_package_folders && is_package_folder(part))
					&& p.match_wildcard_comp(comp, part) {
					next |= u64(1) << u64(i + 1)
				}
			}
		}
	}
	return expand_glob_epsilon(p, next)
}

fn init_glob_masks(patterns []GlobPattern, path string) []u64 {
	mut masks := []u64{len: patterns.len}
	for i in 0 .. patterns.len {
		masks[i] = expand_glob_epsilon(&patterns[i], u64(1))
	}
	mut offset := 0
	for {
		part, next_off, ok := next_path_part(path, offset)
		if !ok {
			break
		}
		for i in 0 .. patterns.len {
			masks[i] = step_glob_mask(&patterns[i], masks[i], part)
		}
		offset = next_off
	}
	return masks
}

fn matcher_supports_masks(m &SpecMatcher) bool {
	for p in m.includes {
		if p.components.len > 62 {
			return false
		}
	}
	for p in m.excludes {
		if p.components.len > 62 {
			return false
		}
	}
	return true
}

const max_fast_mask_patterns = 16

struct GlobMaskSet {
mut:
	file_ex [16]u64
	dir_ex  [16]u64
	inc     [16]u64
}

@[direct_array_access; inline]
fn matches_supported_ext_fast(file string, mode u8) bool {
	if file.len < 4 {
		return false
	}
	last := file[file.len - 1]
	if last == `s` {
		if file.ends_with(fs.ext_ts) || file.ends_with(fs.ext_dts)
			|| file.ends_with(fs.ext_mts) || file.ends_with(fs.ext_dmts)
			|| file.ends_with(fs.ext_cts) || file.ends_with(fs.ext_dcts) {
			return true
		}
		if mode >= 3 && (file.ends_with(fs.ext_js) || file.ends_with(fs.ext_mjs)
			|| file.ends_with(fs.ext_cjs)) {
			return true
		}
		return false
	}
	if last == `x` {
		if file.ends_with(fs.ext_tsx) {
			return true
		}
		return mode >= 3 && file.ends_with(fs.ext_jsx)
	}
	if last == `n` {
		return (mode == 2 || mode == 4) && file.ends_with(fs.ext_json)
	}
	return false
}

@[inline]
fn classify_supported_ext_mode(exts []string) u8 {
	mt := get_module_static_tables()
	if exts.data == mt.ts_flat_exts.data
		|| (exts.len == mt.ts_flat_exts.len && exts == mt.ts_flat_exts) {
		return 1
	}
	if exts.data == mt.ts_flat_exts_json.data
		|| (exts.len == mt.ts_flat_exts_json.len && exts == mt.ts_flat_exts_json) {
		return 2
	}
	if exts.data == mt.ts_js_flat_exts.data
		|| (exts.len == mt.ts_js_flat_exts.len && exts == mt.ts_js_flat_exts) {
		return 3
	}
	if exts.data == mt.ts_js_flat_exts_json.data
		|| (exts.len == mt.ts_js_flat_exts_json.len && exts == mt.ts_js_flat_exts_json) {
		return 4
	}
	return 0
}

@[direct_array_access; inline]
fn symlink_list_contains(symlinks []string, target string, sorted bool) bool {
	if symlinks.len == 0 {
		return false
	}
	if !sorted || symlinks.len <= 8 {
		for s in symlinks {
			if s == target {
				return true
			}
		}
		return false
	}
	mut lo := 0
	mut hi := symlinks.len - 1
	for lo <= hi {
		mid := int(u32(lo + hi) >> 1)
		v := symlinks[mid]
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

pub type UnsortedEntriesFn = fn (voidptr, string) fs.AccessibleEntries

pub struct DirEntriesHook {
pub:
	ctx          voidptr
	get_unsorted UnsortedEntriesFn = unsafe { nil }
}

struct GlobDirTask {
	path          string
	abs_path      string
	resolved_real string
	masks         GlobMaskSet
}

@[inline]
fn glob_canon_shard_idx(canon string) int {
	mut h := u64(0xcbf29ce484222325)
	for i in 0 .. canon.len {
		h ^= u64(unsafe { canon.str[i] })
		h *= u64(0x100000001b3)
	}
	return int((h ^ (h >> 16)) & u64(15))
}

struct GlobParallelState {
	host               fs.VFS
	entries_hook       DirEntriesHook
	file_matcher       SpecMatcher
	dir_matcher        SpecMatcher
	extensions         []string
	fast_ext_mode      u8
	use_case_sensitive bool
	bucket_count       int
	nw                 int
mut:
	mu             sync.Mutex
	wake_sem       &sync.Semaphore = unsafe { nil }
	shared_tasks   []GlobDirTask
	active         int
	idle_waiters   int
	done           bool
	need_work      u32
	visited_mus    [16]sync.Mutex
	visited_shards [16]map[string]bool
	out_buckets    [][][]string
}

struct GlobVisitor {
	host               fs.VFS
	entries_hook       DirEntriesHook
	file_matcher       SpecMatcher
	dir_matcher        SpecMatcher
	extensions         []string
	fast_ext_mode      u8
	use_case_sensitive bool
	use_masks          bool
mut:
	parallel_state &GlobParallelState = unsafe { nil }
	visited        map[string]bool
	results        [][]string
}

@[inline]
fn (v &GlobVisitor) fetch_entries(abs_path string) fs.AccessibleEntries {
	if v.entries_hook.get_unsorted != unsafe { nil } {
		return v.entries_hook.get_unsorted(v.entries_hook.ctx, abs_path)
	}
	mut mut_host := unsafe { v.host }
	return mut_host.get_accessible_entries(abs_path)
}

@[inline]
fn (v &GlobVisitor) symlinks_are_sorted() bool {
	return v.entries_hook.get_unsorted == unsafe { nil }
}

@[direct_array_access]
fn (mut v GlobVisitor) visit_fast(path string, abs_path string, depth int, resolved_real string, masks &GlobMaskSet) {
	real_path := if resolved_real != '' { resolved_real } else { v.host.realpath(abs_path) }
	canon := if v.use_case_sensitive {
		real_path
	} else {
		fs.get_canonical_file_name(real_path, false)
	}
	if !isnil(v.parallel_state) {
		si := glob_canon_shard_idx(canon)
		mut already := false
		unsafe {
			v.parallel_state.visited_mus[si].lock()
			if v.parallel_state.visited_shards[si][canon] {
				already = true
			} else {
				v.parallel_state.visited_shards[si][canon] = true
			}
			v.parallel_state.visited_mus[si].unlock()
		}
		if already {
			return
		}
	} else {
		if v.visited[canon] {
			return
		}
		v.visited[canon] = true
	}

	entries := v.fetch_entries(abs_path)
	if entries.files.len == 0 && entries.directories.len == 0 {
		return
	}
	path_prefix := fs.ensure_trailing_directory_separator(path)

	for file in entries.files {
		if v.fast_ext_mode != 0 {
			if !matches_supported_ext_fast(file, v.fast_ext_mode) {
				continue
			}
		} else if v.extensions.len > 0 && !fs.file_extension_is_one_of(file, v.extensions) {
			continue
		}
		mut excluded := false
		for i in 0 .. v.file_matcher.excludes.len {
			ex := unsafe { &v.file_matcher.excludes[i] }
			nm := step_glob_mask(ex, masks.file_ex[i], file)
			if (nm & (u64(1) << u64(ex.components.len))) != 0 {
				excluded = true
				break
			}
		}
		if excluded {
			continue
		}
		mut matched_idx := -1
		if v.file_matcher.includes.len == 0 {
			if !v.file_matcher.had_includes {
				matched_idx = 0
			}
		} else {
			for i in 0 .. v.file_matcher.includes.len {
				inc := unsafe { &v.file_matcher.includes[i] }
				nm := step_glob_mask(inc, masks.inc[i], file)
				if (nm & (u64(1) << u64(inc.components.len))) != 0 {
					matched_idx = i
					break
				}
			}
		}
		if matched_idx >= 0 && matched_idx < v.results.len {
			if v.results[matched_idx].cap == 0 {
				init_cap := if entries.files.len > 64 { entries.files.len } else { 64 }
				v.results[matched_idx] = []string{cap: init_cap}
			}
			v.results[matched_idx] << path_prefix + file
		}
	}

	if entries.directories.len == 0 {
		return
	}
	mut next_depth := depth
	if depth != unlimited_depth {
		next_depth--
		if next_depth <= 0 {
			return
		}
	}

	same_path_abs := abs_path == path
	same_abs_real := real_path == abs_path
	abs_prefix := if same_path_abs {
		path_prefix
	} else {
		fs.ensure_trailing_directory_separator(abs_path)
	}
	real_prefix := if same_abs_real {
		abs_prefix
	} else {
		fs.ensure_trailing_directory_separator(real_path)
	}
	has_symlinks := entries.symlinks.len > 0
	sym_sorted := v.symlinks_are_sorted()
	for dir in entries.directories {
		mut next_masks := GlobMaskSet{}
		mut excluded := false
		for i in 0 .. v.dir_matcher.excludes.len {
			ex := unsafe { &v.dir_matcher.excludes[i] }
			nm := step_glob_mask(ex, masks.dir_ex[i], dir)
			if (nm & (u64(1) << u64(ex.components.len))) != 0 {
				excluded = true
				break
			}
			next_masks.dir_ex[i] = nm
		}
		if excluded {
			continue
		}
		mut inc_ok := false
		if v.dir_matcher.includes.len == 0 {
			inc_ok = !v.dir_matcher.had_includes
		} else {
			for i in 0 .. v.dir_matcher.includes.len {
				inc := unsafe { &v.dir_matcher.includes[i] }
				nm := step_glob_mask(inc, masks.inc[i], dir)
				next_masks.inc[i] = nm
				if nm != 0 {
					inc_ok = true
				}
			}
		}
		if !inc_ok {
			continue
		}
		for i in 0 .. v.file_matcher.excludes.len {
			ex := unsafe { &v.file_matcher.excludes[i] }
			next_masks.file_ex[i] = step_glob_mask(ex, masks.file_ex[i], dir)
		}
		child_path := path_prefix + dir
		child_abs := if same_path_abs { child_path } else { abs_prefix + dir }
		child_real := if has_symlinks && symlink_list_contains(entries.symlinks, dir, sym_sorted) {
			''
		} else if same_abs_real {
			child_abs
		} else {
			real_prefix + dir
		}
		v.visit_fast(child_path, child_abs, next_depth, child_real, &next_masks)
	}
}

@[direct_array_access]
fn (mut v GlobVisitor) visit_fast_expand_one(path string, abs_path string, resolved_real string, masks &GlobMaskSet, mut child_tasks []GlobDirTask) {
	real_path := if resolved_real != '' { resolved_real } else { v.host.realpath(abs_path) }
	canon := if v.use_case_sensitive {
		real_path
	} else {
		fs.get_canonical_file_name(real_path, false)
	}
	if !isnil(v.parallel_state) {
		si := glob_canon_shard_idx(canon)
		mut already := false
		unsafe {
			v.parallel_state.visited_mus[si].lock()
			if v.parallel_state.visited_shards[si][canon] {
				already = true
			} else {
				v.parallel_state.visited_shards[si][canon] = true
			}
			v.parallel_state.visited_mus[si].unlock()
		}
		if already {
			return
		}
	} else {
		if v.visited[canon] {
			return
		}
		v.visited[canon] = true
	}

	entries := v.fetch_entries(abs_path)
	if entries.files.len == 0 && entries.directories.len == 0 {
		return
	}
	path_prefix := fs.ensure_trailing_directory_separator(path)

	for file in entries.files {
		if v.fast_ext_mode != 0 {
			if !matches_supported_ext_fast(file, v.fast_ext_mode) {
				continue
			}
		} else if v.extensions.len > 0 && !fs.file_extension_is_one_of(file, v.extensions) {
			continue
		}
		mut excluded := false
		for i in 0 .. v.file_matcher.excludes.len {
			ex := unsafe { &v.file_matcher.excludes[i] }
			nm := step_glob_mask(ex, masks.file_ex[i], file)
			if (nm & (u64(1) << u64(ex.components.len))) != 0 {
				excluded = true
				break
			}
		}
		if excluded {
			continue
		}
		mut matched_idx := -1
		if v.file_matcher.includes.len == 0 {
			if !v.file_matcher.had_includes {
				matched_idx = 0
			}
		} else {
			for i in 0 .. v.file_matcher.includes.len {
				inc := unsafe { &v.file_matcher.includes[i] }
				nm := step_glob_mask(inc, masks.inc[i], file)
				if (nm & (u64(1) << u64(inc.components.len))) != 0 {
					matched_idx = i
					break
				}
			}
		}
		if matched_idx >= 0 && matched_idx < v.results.len {
			if v.results[matched_idx].cap == 0 {
				init_cap := if entries.files.len > 64 { entries.files.len } else { 64 }
				v.results[matched_idx] = []string{cap: init_cap}
			}
			v.results[matched_idx] << path_prefix + file
		}
	}

	if entries.directories.len == 0 {
		return
	}
	same_path_abs := abs_path == path
	same_abs_real := real_path == abs_path
	abs_prefix := if same_path_abs {
		path_prefix
	} else {
		fs.ensure_trailing_directory_separator(abs_path)
	}
	real_prefix := if same_abs_real {
		abs_prefix
	} else {
		fs.ensure_trailing_directory_separator(real_path)
	}
	has_symlinks := entries.symlinks.len > 0
	sym_sorted := v.symlinks_are_sorted()
	for dir in entries.directories {
		mut next_masks := GlobMaskSet{}
		mut excluded := false
		for i in 0 .. v.dir_matcher.excludes.len {
			ex := unsafe { &v.dir_matcher.excludes[i] }
			nm := step_glob_mask(ex, masks.dir_ex[i], dir)
			if (nm & (u64(1) << u64(ex.components.len))) != 0 {
				excluded = true
				break
			}
			next_masks.dir_ex[i] = nm
		}
		if excluded {
			continue
		}
		mut inc_ok := false
		if v.dir_matcher.includes.len == 0 {
			inc_ok = !v.dir_matcher.had_includes
		} else {
			for i in 0 .. v.dir_matcher.includes.len {
				inc := unsafe { &v.dir_matcher.includes[i] }
				nm := step_glob_mask(inc, masks.inc[i], dir)
				next_masks.inc[i] = nm
				if nm != 0 {
					inc_ok = true
				}
			}
		}
		if !inc_ok {
			continue
		}
		for i in 0 .. v.file_matcher.excludes.len {
			ex := unsafe { &v.file_matcher.excludes[i] }
			next_masks.file_ex[i] = step_glob_mask(ex, masks.file_ex[i], dir)
		}
		child_path := path_prefix + dir
		child_abs := if same_path_abs { child_path } else { abs_prefix + dir }
		child_real := if has_symlinks && symlink_list_contains(entries.symlinks, dir, sym_sorted) {
			''
		} else if same_abs_real {
			child_abs
		} else {
			real_prefix + dir
		}
		child_tasks << GlobDirTask{
			path:          child_path
			abs_path:      child_abs
			resolved_real: child_real
			masks:         next_masks
		}
	}
}

@[direct_array_access]
fn run_glob_worker(mut pstate GlobParallelState, wi int) {
	mut wv := GlobVisitor{
		host:               pstate.host
		entries_hook:       pstate.entries_hook
		file_matcher:       pstate.file_matcher
		dir_matcher:        pstate.dir_matcher
		extensions:         pstate.extensions
		fast_ext_mode:      pstate.fast_ext_mode
		use_case_sensitive: pstate.use_case_sensitive
		use_masks:          true
		parallel_state:     unsafe { &pstate }
		results:            [][]string{len: pstate.bucket_count, init: []string{cap: 64}}
	}
	nw_cap := pstate.nw * 4
	mut stack := []GlobDirTask{cap: 64}
	mut is_active := false
	for {
		mut task := GlobDirTask{}
		if stack.len > 0 {
			task = stack.pop()
		} else {
			mut should_wait := false
			pstate.mu.lock()
			if is_active {
				pstate.active--
				is_active = false
			}
			if pstate.done {
				pstate.mu.unlock()
				break
			}
			if pstate.shared_tasks.len > 0 {
				task = pstate.shared_tasks.pop()
				pstate.active++
				is_active = true
				stdatomic.store_u32(&pstate.need_work, if pstate.shared_tasks.len < nw_cap {
					u32(1)
				} else {
					u32(0)
				})
			} else if pstate.active == 0 {
				pstate.done = true
				w := pstate.idle_waiters
				pstate.idle_waiters = 0
				stdatomic.store_u32(&pstate.need_work, 0)
				pstate.mu.unlock()
				for _ in 0 .. w {
					pstate.wake_sem.post()
				}
				break
			} else {
				stdatomic.store_u32(&pstate.need_work, 1)
				pstate.idle_waiters++
				should_wait = true
			}
			pstate.mu.unlock()
			if should_wait {
				pstate.wake_sem.wait()
				continue
			}
		}
		wv.visit_fast_expand_one(task.path, task.abs_path, task.resolved_real, &task.masks, mut
			stack)
		if stack.len >= 2 && stdatomic.load_u32(&pstate.need_work) != 0 {
			donate_n := stack.len >> 1
			mut to_wake := 0
			pstate.mu.lock()
			// Push shallowest entries in reverse so largest subtrees pop first from the back.
			for di := donate_n - 1; di >= 0; di-- {
				pstate.shared_tasks << stack[di]
			}
			rem_n := stack.len - donate_n
			for ri in 0 .. rem_n {
				stack[ri] = stack[ri + donate_n]
			}
			unsafe {
				stack.len = rem_n
			}
			stdatomic.store_u32(&pstate.need_work, if pstate.shared_tasks.len < nw_cap {
				u32(1)
			} else {
				u32(0)
			})
			if pstate.idle_waiters > 0 {
				to_wake = if pstate.shared_tasks.len < pstate.idle_waiters {
					pstate.shared_tasks.len
				} else {
					pstate.idle_waiters
				}
				pstate.idle_waiters -= to_wake
			}
			pstate.mu.unlock()
			for _ in 0 .. to_wake {
				pstate.wake_sem.post()
			}
		}
	}
	unsafe {
		stack.free()
	}
	for bi in 0 .. pstate.bucket_count {
		if wv.results[bi].len > 1 {
			wv.results[bi].sort()
		}
	}
	pstate.out_buckets[wi] = wv.results
}

@[direct_array_access]
fn (mut v GlobVisitor) visit(path string, abs_path string, depth int, resolved_real string, file_ex_masks []u64, dir_ex_masks []u64, inc_masks []u64) {
	real_path := if resolved_real != '' { resolved_real } else { v.host.realpath(abs_path) }
	canon := if v.use_case_sensitive {
		real_path
	} else {
		fs.get_canonical_file_name(real_path, false)
	}
	if v.visited[canon] {
		return
	}
	v.visited[canon] = true

	entries := v.fetch_entries(abs_path)
	path_prefix := fs.ensure_trailing_directory_separator(path)
	abs_prefix := fs.ensure_trailing_directory_separator(abs_path)
	real_prefix := fs.ensure_trailing_directory_separator(real_path)

	for file in entries.files {
		if v.extensions.len > 0 && !fs.file_extension_is_one_of(file, v.extensions) {
			continue
		}
		if v.use_masks {
			mut excluded := false
			for i, ex in v.file_matcher.excludes {
				nm := step_glob_mask(&ex, file_ex_masks[i], file)
				if (nm & (u64(1) << u64(ex.components.len))) != 0 {
					excluded = true
					break
				}
			}
			if excluded {
				continue
			}
			mut matched_idx := -1
			if v.file_matcher.includes.len == 0 {
				if !v.file_matcher.had_includes {
					matched_idx = 0
				}
			} else {
				for i, inc in v.file_matcher.includes {
					nm := step_glob_mask(&inc, inc_masks[i], file)
					if (nm & (u64(1) << u64(inc.components.len))) != 0 {
						matched_idx = i
						break
					}
				}
			}
			if matched_idx >= 0 && matched_idx < v.results.len {
				v.results[matched_idx] << path_prefix + file
			}
		} else {
			full_abs := abs_prefix + file
			idx := v.file_matcher.match_index(full_abs)
			if idx >= 0 && idx < v.results.len {
				v.results[idx] << path_prefix + file
			}
		}
	}

	mut next_depth := depth
	if depth != unlimited_depth {
		next_depth--
		if next_depth <= 0 {
			return
		}
	}

	has_symlinks := entries.symlinks.len > 0
	sym_sorted := v.symlinks_are_sorted()
	for dir in entries.directories {
		if v.use_masks {
			mut excluded := false
			mut next_dir_ex := []u64{len: dir_ex_masks.len}
			for i, ex in v.dir_matcher.excludes {
				nm := step_glob_mask(&ex, dir_ex_masks[i], dir)
				if (nm & (u64(1) << u64(ex.components.len))) != 0 {
					excluded = true
					break
				}
				next_dir_ex[i] = nm
			}
			if excluded {
				continue
			}
			mut next_inc := []u64{len: inc_masks.len}
			mut inc_ok := false
			if v.dir_matcher.includes.len == 0 {
				inc_ok = !v.dir_matcher.had_includes
			} else {
				for i, inc in v.dir_matcher.includes {
					nm := step_glob_mask(&inc, inc_masks[i], dir)
					next_inc[i] = nm
					if nm != 0 {
						inc_ok = true
					}
				}
			}
			if !inc_ok {
				continue
			}
			mut next_file_ex := []u64{len: file_ex_masks.len}
			for i, ex in v.file_matcher.excludes {
				next_file_ex[i] = step_glob_mask(&ex, file_ex_masks[i], dir)
			}
			child_real := if has_symlinks && symlink_list_contains(entries.symlinks, dir, sym_sorted) {
				''
			} else {
				real_prefix + dir
			}
			v.visit(path_prefix + dir, abs_prefix + dir, next_depth, child_real, next_file_ex,
				next_dir_ex, next_inc)
		} else {
			full_dir := abs_prefix + dir
			if !v.dir_matcher.match_directory(full_dir) {
				continue
			}
			child_real := if has_symlinks && symlink_list_contains(entries.symlinks, dir, sym_sorted) {
				''
			} else {
				real_prefix + dir
			}
			v.visit(path_prefix + dir, full_dir, next_depth, child_real, file_ex_masks,
				dir_ex_masks, inc_masks)
		}
	}
}

@[noinline]
pub fn read_directory(host fs.VFS, current_dir string, path_in string, extensions []string, excludes []string, includes []string, depth int) []string {
	return read_directory_ex(host, current_dir, path_in, extensions, excludes, includes,
		depth, true, DirEntriesHook{})
}

// read_directory_ex recursively matches files under `path_in` with optional parallelism and unsorted entry hook.
@[noinline]
pub fn read_directory_ex(host fs.VFS, current_dir string, path_in string, extensions []string, excludes []string, includes []string, depth int, allow_parallel bool, entries_hook DirEntriesHook) []string {
	path := fs.normalize_path(path_in)
	cur_dir := fs.normalize_path(current_dir)
	case_sensitive := host.use_case_sensitive_file_names()
	key_base := fs.get_normalized_absolute_path(path, cur_dir)

	file_matcher := new_glob_matcher(includes, excludes, key_base, case_sensitive, .files)
	dir_matcher := new_glob_matcher(includes, excludes, key_base, case_sensitive, .directories)
	use_masks := matcher_supports_masks(&file_matcher) && matcher_supports_masks(&dir_matcher)

	bucket_count := if includes.len > 0 { includes.len } else { 1 }
	mut visitor := GlobVisitor{
		host:               host
		entries_hook:       entries_hook
		file_matcher:       file_matcher
		dir_matcher:        dir_matcher
		extensions:         extensions
		fast_ext_mode:      classify_supported_ext_mode(extensions)
		use_case_sensitive: case_sensitive
		use_masks:          use_masks
		results:            [][]string{len: bucket_count}
	}

	base_paths := get_base_paths(path, includes, case_sensitive)
	nr_cpus := runtime.nr_cpus()
	can_parallel := allow_parallel && use_masks && depth == unlimited_depth && nr_cpus > 1
		&& (host is fs.OsFS || host.type_name() == 'ShardedDirCache')
	mut seed_tasks := []GlobDirTask{}
	for bp in base_paths {
		if bp != path && !host.directory_exists(bp) {
			continue
		}
		abs_bp := fs.get_normalized_absolute_path(bp, cur_dir)
		if use_masks {
			f_ex := init_glob_masks(file_matcher.excludes, abs_bp)
			d_ex := init_glob_masks(dir_matcher.excludes, abs_bp)
			inc_m := init_glob_masks(file_matcher.includes, abs_bp)
			if f_ex.len <= max_fast_mask_patterns && d_ex.len <= max_fast_mask_patterns
				&& inc_m.len <= max_fast_mask_patterns {
				mut fast_m := GlobMaskSet{}
				for i in 0 .. f_ex.len {
					fast_m.file_ex[i] = f_ex[i]
				}
				for i in 0 .. d_ex.len {
					fast_m.dir_ex[i] = d_ex[i]
				}
				for i in 0 .. inc_m.len {
					fast_m.inc[i] = inc_m[i]
				}
				if can_parallel {
					visitor.visit_fast_expand_one(bp, abs_bp, '', &fast_m, mut seed_tasks)
				} else {
					visitor.visit_fast(bp, abs_bp, depth, '', &fast_m)
				}
			} else {
				visitor.visit(bp, abs_bp, depth, '', f_ex, d_ex, inc_m)
			}
		} else {
			visitor.visit(bp, abs_bp, depth, '', []u64{}, []u64{}, []u64{})
		}
	}
	mut buckets_sorted := false
	if seed_tasks.len > 0 {
		mut head := 0
		for head < seed_tasks.len && (seed_tasks.len - head) < 32 {
			t := seed_tasks[head]
			head++
			visitor.visit_fast_expand_one(t.path, t.abs_path, t.resolved_real, &t.masks, mut
				seed_tasks)
		}
		rem := seed_tasks.len - head
		if rem >= 24 {
			run_glob_parallel_and_merge(mut visitor, host, entries_hook, file_matcher,
				dir_matcher, extensions, case_sensitive, bucket_count, nr_cpus, unsafe { seed_tasks[head..] })
			buckets_sorted = true
		} else {
			for i in head .. seed_tasks.len {
				t := unsafe { &seed_tasks[i] }
				visitor.visit_fast(t.path, t.abs_path, unlimited_depth, t.resolved_real,
					&t.masks)
			}
		}
		unsafe {
			seed_tasks.free()
		}
	}

	if visitor.results.len == 1 {
		mut res := visitor.results[0]
		if !buckets_sorted && res.len > 1 {
			res.sort()
		}
		unsafe {
			(&array(voidptr(&visitor.results))).free()
		}
		return res
	}
	mut total := 0
	for i in 0 .. visitor.results.len {
		total += visitor.results[i].len
	}
	mut out := []string{cap: total}
	for i in 0 .. visitor.results.len {
		if !buckets_sorted && visitor.results[i].len > 1 {
			visitor.results[i].sort()
		}
		for item in visitor.results[i] {
			out << item
		}
		unsafe {
			(&array(voidptr(&visitor.results[i]))).free()
		}
	}
	unsafe {
		(&array(voidptr(&visitor.results))).free()
	}
	return out
}

@[direct_array_access]
fn merge_sorted_string_runs(runs [][]string, total int) []string {
	mut out := []string{cap: total}
	mut pos := [9]int{}
	n_runs := runs.len
	for {
		mut best := -1
		mut best_s := ''
		for ri in 0 .. n_runs {
			pi := pos[ri]
			if pi < runs[ri].len {
				cand := runs[ri][pi]
				if best < 0 || cand < best_s {
					best = ri
					best_s = cand
				}
			}
		}
		if best < 0 {
			break
		}
		out << best_s
		pos[best]++
	}
	return out
}

@[noinline]
fn run_glob_parallel_and_merge(mut visitor GlobVisitor, host fs.VFS, entries_hook DirEntriesHook, file_matcher SpecMatcher, dir_matcher SpecMatcher, extensions []string, case_sensitive bool, bucket_count int, nr_cpus int, tasks []GlobDirTask) {
	max_w := if nr_cpus > 8 { 8 } else { nr_cpus }
	nw := if tasks.len < max_w { tasks.len } else { max_w }
	mut shared_init := []GlobDirTask{cap: tasks.len * 2}
	for i := tasks.len - 1; i >= 0; i-- {
		shared_init << tasks[i]
	}
	mut pstate := &GlobParallelState{
		host:               host
		entries_hook:       entries_hook
		file_matcher:       file_matcher
		dir_matcher:        dir_matcher
		extensions:         extensions
		fast_ext_mode:      visitor.fast_ext_mode
		use_case_sensitive: case_sensitive
		bucket_count:       bucket_count
		nw:                 nw
		wake_sem:           sync.new_semaphore()
		shared_tasks:       shared_init
		need_work:          if shared_init.len < nw * 4 { u32(1) } else { u32(0) }
		out_buckets:        [][][]string{len: nw}
	}
	for k, v_flag in visitor.visited {
		if v_flag {
			si := glob_canon_shard_idx(k)
			pstate.visited_shards[si][k] = true
		}
	}
	unsafe {
		visitor.visited.free()
	}
	mut threads := []thread{cap: nw - 1}
	for wi in 1 .. nw {
		threads << spawn run_glob_worker(mut pstate, wi)
	}
	run_glob_worker(mut pstate, 0)
	for th in threads {
		th.wait()
	}
	unsafe {
		threads.free()
	}
	if !isnil(pstate.wake_sem) {
		pstate.wake_sem.destroy()
	}
	unsafe {
		pstate.shared_tasks.free()
	}
	mut runs := [][]string{cap: nw + 1}
	for bi in 0 .. bucket_count {
		runs.clear()
		mut total := 0
		if visitor.results[bi].len > 0 {
			if visitor.results[bi].len > 1 {
				visitor.results[bi].sort()
			}
			runs << visitor.results[bi]
			total += visitor.results[bi].len
		}
		for wi in 0 .. nw {
			if pstate.out_buckets[wi][bi].len > 0 {
				runs << pstate.out_buckets[wi][bi]
				total += pstate.out_buckets[wi][bi].len
			}
		}
		if runs.len == 1 {
			if visitor.results[bi].len == 0 {
				unsafe {
					(&array(voidptr(&visitor.results[bi]))).free()
				}
				visitor.results[bi] = runs[0]
				for wi in 0 .. nw {
					if pstate.out_buckets[wi][bi].data == visitor.results[bi].data {
						pstate.out_buckets[wi][bi] = []string{}
						break
					}
				}
			}
		} else if runs.len > 1 {
			merged := merge_sorted_string_runs(runs, total)
			unsafe {
				(&array(voidptr(&visitor.results[bi]))).free()
			}
			visitor.results[bi] = merged
		}
	}
	unsafe {
		runs.free()
	}
	for wi in 0 .. nw {
		for bi in 0 .. bucket_count {
			unsafe {
				(&array(voidptr(&pstate.out_buckets[wi][bi]))).free()
			}
		}
		unsafe {
			(&array(voidptr(&pstate.out_buckets[wi]))).free()
		}
	}
	unsafe {
		(&array(voidptr(&pstate.out_buckets))).free()
		for si in 0 .. 16 {
			pstate.visited_shards[si].free()
		}
	}
}

// ============================================================================
// ExtendedConfigCache (Thread-Safe extends cache)
// ============================================================================

pub struct ExtendedConfigEntry {
pub mut:
	extended_source_files []string
	options               CompilerOptions
	type_acquisition      TypeAcquisition
	raw                   JsonValue
	errors                []diag.Diagnostic
}

@[nocopy]
pub struct ExtendedConfigCache {
mut:
	mu    sync.RwMutex
	cache map[string]ExtendedConfigEntry
}

pub fn new_extended_config_cache() &ExtendedConfigCache {
	return &ExtendedConfigCache{}
}

// ============================================================================
// ParsedCommandLine & Config File Specs
// ============================================================================

pub struct ConfigFileSpecs {
pub mut:
	validated_files_spec    []string
	validated_include_specs []string
	validated_exclude_specs []string
	is_default_include_spec bool
	has_files               bool
	has_include             bool
	has_exclude             bool
}

pub struct ParsedCommandLine {
pub mut:
	compiler_options       CompilerOptions
	type_acquisition       TypeAcquisition
	watch_options          WatchOptions
	file_names             []string
	project_references     []ProjectReference
	errors                 []diag.Diagnostic
	raw                    JsonValue
	compile_on_save        bool
	config_file_name       string
	base_path              string
	extended_source_files  []string
	config_specs           ConfigFileSpecs
	wildcard_directories   map[string]bool
	literal_file_names_len int
}

@[noalloc]
pub fn (p &ParsedCommandLine) has_errors() bool {
	return p.errors.len > 0
}

// ============================================================================
// TSConfig Loader (`parse_tsconfig` / `parse_tsconfig_from_text`)
// ============================================================================

pub fn parse_tsconfig(config_file_name string, host fs.VFS, current_dir string, existing_options ?CompilerOptions, ext_cache ?&ExtendedConfigCache) ParsedCommandLine {
	return parse_tsconfig_ex(config_file_name, host, current_dir, existing_options,
		ext_cache, DirEntriesHook{})
}

// parse_tsconfig_ex loads and parses a tsconfig file using an optional unsorted directory entries hook.
pub fn parse_tsconfig_ex(config_file_name string, host fs.VFS, current_dir string, existing_options ?CompilerOptions, ext_cache ?&ExtendedConfigCache, entries_hook DirEntriesHook) ParsedCommandLine {
	abs_config := fs.get_normalized_absolute_path(config_file_name, current_dir)
	text := host.read_file(abs_config) or {
		return ParsedCommandLine{
			config_file_name: abs_config
			base_path:        fs.get_directory_path(abs_config)
			errors:           [diag.new_diagnostic_by_code(0, abs_config, 0, 0, 5083, abs_config)]
		}
	}
	return parse_tsconfig_from_text_ex(abs_config, text, host, current_dir, existing_options,
		ext_cache, entries_hook)
}

@[noinline]
fn parse_tsconfig_files_and_refs(raw JsonValue, abs_config string, base_path string, mut specs ConfigFileSpecs, mut errors []diag.Diagnostic) ([]string, []ProjectReference) {
	mut raw_files := []string{}
	if fval := raw.get('files') {
		if fval.kind == .array_kind {
			specs.has_files = true
			if fval.elements.len > 0 {
				raw_files = []string{cap: fval.elements.len}
			}
			for elem in fval.elements {
				if elem.kind == .string_kind {
					raw_files << elem.str_val
				} else {
					errors << diag.new_diagnostic_by_code(0, abs_config, elem.pos, elem.end - elem.pos,
						5024, 'files', 'string')
				}
			}
		} else if fval.kind != .null_kind {
			errors << diag.new_diagnostic_by_code(0, abs_config, fval.pos, fval.end - fval.pos,
				5024, 'files', 'Array')
		}
	}

	mut refs := []ProjectReference{}
	if rval := raw.get('references') {
		if rval.kind == .array_kind {
			if rval.elements.len > 0 {
				refs = []ProjectReference{cap: rval.elements.len}
			}
			for elem in rval.elements {
				if elem.kind != .object_kind {
					errors << diag.new_diagnostic_by_code(0, abs_config, elem.pos, elem.end - elem.pos,
						5024, 'references', 'object')
					continue
				}
				p_prop := elem.get('path') or {
					errors << diag.new_diagnostic_by_code(0, abs_config, elem.pos, elem.end - elem.pos,
						5024, 'reference.path', 'string')
					continue
				}
				if p_prop.kind != .string_kind {
					errors << diag.new_diagnostic_by_code(0, abs_config, p_prop.pos, p_prop.end - p_prop.pos,
						5024, 'reference.path', 'string')
					continue
				}
				if p_prop.str_val == '' {
					errors << diag.new_diagnostic_by_code(0, abs_config, p_prop.pos, p_prop.end - p_prop.pos,
						6368, 'reference.path')
					continue
				}
				mut is_circ := false
				if c_prop := elem.get('circular') {
					if c_prop.kind == .bool_kind {
						is_circ = c_prop.bool_val
					} else {
						errors << diag.new_diagnostic_by_code(0, abs_config, c_prop.pos,
							c_prop.end - c_prop.pos, 5024, 'reference.circular', 'boolean')
					}
				}
				refs << ProjectReference{
					path:          fs.get_normalized_absolute_path(p_prop.str_val, base_path)
					original_path: p_prop.str_val
					circular:      is_circ
				}
			}
		} else if rval.kind != .null_kind {
			errors << diag.new_diagnostic_by_code(0, abs_config, rval.pos, rval.end - rval.pos,
				5024, 'references', 'Array')
		}
	}

	if specs.has_files && raw_files.len == 0 && refs.len == 0 && !raw.has('extends') {
		errors << diag.new_diagnostic_by_code(0, abs_config, 0, 0, 18002, abs_config)
	}
	return raw_files, refs
}

@[noinline]
fn parse_tsconfig_include_exclude_specs(raw JsonValue, compiler_opts &CompilerOptions, abs_config string, base_path string, raw_files []string, mut specs ConfigFileSpecs, mut errors []diag.Diagnostic) ([]string, []string) {
	mut raw_include := []string{}
	mut raw_include_elems := []JsonValue{}
	if ival := raw.get('include') {
		if ival.kind == .array_kind {
			specs.has_include = true
			if ival.elements.len > 0 {
				raw_include = []string{cap: ival.elements.len}
				raw_include_elems = []JsonValue{cap: ival.elements.len}
			}
			for elem in ival.elements {
				if elem.kind == .string_kind {
					raw_include << elem.str_val
					raw_include_elems << elem
				} else if elem.kind != .null_kind {
					errors << diag.new_diagnostic_by_code(0, abs_config, elem.pos, elem.end - elem.pos,
						5024, 'include', 'string')
				}
			}
		} else if ival.kind != .null_kind {
			errors << diag.new_diagnostic_by_code(0, abs_config, ival.pos, ival.end - ival.pos,
				5024, 'include', 'Array')
		}
	}

	mut raw_exclude := []string{}
	mut raw_exclude_elems := []JsonValue{}
	if eval := raw.get('exclude') {
		if eval.kind == .array_kind {
			specs.has_exclude = true
			if eval.elements.len > 0 {
				raw_exclude = []string{cap: eval.elements.len}
				raw_exclude_elems = []JsonValue{cap: eval.elements.len}
			}
			for elem in eval.elements {
				if elem.kind == .string_kind {
					raw_exclude << elem.str_val
					raw_exclude_elems << elem
				} else if elem.kind != .null_kind {
					errors << diag.new_diagnostic_by_code(0, abs_config, elem.pos, elem.end - elem.pos,
						5024, 'exclude', 'string')
				}
			}
		} else if eval.kind != .null_kind {
			errors << diag.new_diagnostic_by_code(0, abs_config, eval.pos, eval.end - eval.pos,
				5024, 'exclude', 'Array')
		}
	}

	if !specs.has_exclude {
		if compiler_opts.out_dir != '' {
			raw_exclude << compiler_opts.out_dir
			raw_exclude_elems << JsonValue{
				kind:    .string_kind
				str_val: compiler_opts.out_dir
			}
			specs.has_exclude = true
		}
		if compiler_opts.declaration_dir != ''
			&& compiler_opts.declaration_dir != compiler_opts.out_dir {
			raw_exclude << compiler_opts.declaration_dir
			raw_exclude_elems << JsonValue{
				kind:    .string_kind
				str_val: compiler_opts.declaration_dir
			}
			specs.has_exclude = true
		}
	}
	if !specs.has_files && !specs.has_include {
		raw_include = ['**/*']
		raw_include_elems = [JsonValue{
			kind:    .string_kind
			str_val: '**/*'
		}]
		specs.has_include = true
		specs.is_default_include_spec = true
	}

	if specs.has_include {
		valid_inc := validate_spec_entries(raw_include_elems, true, abs_config, mut errors)
		specs.validated_include_specs = substitute_config_dir_array(valid_inc, base_path)
	}
	if specs.has_exclude {
		valid_exc := validate_spec_entries(raw_exclude_elems, false, abs_config, mut errors)
		specs.validated_exclude_specs = substitute_config_dir_array(valid_exc, base_path)
	}
	if specs.has_files {
		specs.validated_files_spec = substitute_config_dir_array(raw_files, base_path)
	}
	return raw_include, raw_exclude
}

@[noinline]
fn report_tsconfig_no_inputs_cold(raw_include []string, raw_exclude []string, abs_config string, mut errors []diag.Diagnostic) {
	inc_str := JsonValue{
		kind:     .array_kind
		elements: raw_include.map(JsonValue{
			kind:    .string_kind
			str_val: it
		})
	}.stringify()
	exc_str := JsonValue{
		kind:     .array_kind
		elements: raw_exclude.map(JsonValue{
			kind:    .string_kind
			str_val: it
		})
	}.stringify()
	errors << diag.new_diagnostic_by_code(0, abs_config, 0, 0, 18003, abs_config, inc_str,
		exc_str)
}

pub fn parse_tsconfig_from_text(config_file_name string, json_text string, host fs.VFS, current_dir string, existing_options ?CompilerOptions, ext_cache ?&ExtendedConfigCache) ParsedCommandLine {
	return parse_tsconfig_from_text_ex(config_file_name, json_text, host, current_dir,
		existing_options, ext_cache, DirEntriesHook{})
}

// parse_tsconfig_from_text_ex parses tsconfig JSONC text using an optional unsorted directory entries hook.
pub fn parse_tsconfig_from_text_ex(config_file_name string, json_text string, host fs.VFS, current_dir string, existing_options ?CompilerOptions, ext_cache ?&ExtendedConfigCache, entries_hook DirEntriesHook) ParsedCommandLine {
	abs_config := fs.get_normalized_absolute_path(config_file_name, current_dir)
	base_path := fs.get_directory_path(abs_config)
	parsed := parse_jsonc(json_text, JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		allow_duplicate_keys:  true
		file_name:             abs_config
	})
	mut errors := parsed.diagnostics.clone()
	mut root := parsed.root
	if root.kind == .not_present {
		root = JsonValue{
			kind: .object_kind
		}
	} else if root.kind != .object_kind {
		base_name := if fs.get_base_file_name(abs_config) == 'jsconfig.json' {
			'jsconfig.json'
		} else {
			'tsconfig.json'
		}
		errors << diag.new_diagnostic_by_code(0, abs_config, root.pos, root.end - root.pos,
			5092, base_name)
		if root.kind == .array_kind && root.elements.len > 0
			&& root.elements[0].kind == .object_kind {
			root = root.elements[0]
		} else {
			root = JsonValue{
				kind: .object_kind
			}
		}
	}

	mut resolution_stack := []string{cap: 4}
	mut compiler_opts, mut type_acq, mut watch_opts, mut raw, mut extended_files, cfg_errors := parse_config_recursive(root, abs_config, base_path, host, current_dir, mut resolution_stack, ext_cache)
	errors << cfg_errors

	if existing := existing_options {
		merge_compiler_options(mut compiler_opts, &existing, JsonValue{})
	}
	handle_config_dir_substitution(mut compiler_opts, base_path)
	compiler_opts.config_file_path = fs.normalize_slashes(abs_config)

	// Enforce composite: true => declaration: true and incremental: true
	enforce_and_validate_compiler_options_with_raw(mut compiler_opts, abs_config, raw, mut
		errors)

	// Extract files, include, exclude, references, compileOnSave
	mut compile_on_save := false
	if cos := raw.get('compileOnSave') {
		if cos.kind == .bool_kind {
			compile_on_save = cos.bool_val
		}
	}

	mut specs := ConfigFileSpecs{}
	raw_files, refs := parse_tsconfig_files_and_refs(raw, abs_config, base_path, mut specs, mut
		errors)
	raw_include, raw_exclude := parse_tsconfig_include_exclude_specs(raw, &compiler_opts,
		abs_config, base_path, raw_files, mut specs, mut errors)

	file_names, literal_len := get_file_names_from_config_specs(&specs, base_path, &compiler_opts,
		host, entries_hook)
	if file_names.len == 0 && !specs.has_files && refs.len == 0 {
		report_tsconfig_no_inputs_cold(raw_include, raw_exclude, abs_config, mut errors)
	}

	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: host.use_case_sensitive_file_names()
		current_directory:             base_path
	}
	wildcard_dirs := get_wildcard_directories(specs.validated_include_specs, specs.validated_exclude_specs,
		cmp_opts)

	return ParsedCommandLine{
		compiler_options:       compiler_opts
		type_acquisition:       type_acq
		watch_options:          watch_opts
		file_names:             file_names
		project_references:     refs
		errors:                 errors
		raw:                    raw
		compile_on_save:        compile_on_save
		config_file_name:       abs_config
		base_path:              base_path
		extended_source_files:  extended_files
		config_specs:           specs
		wildcard_directories:   wildcard_dirs
		literal_file_names_len: literal_len
	}
}

fn default_compiler_options_for_config(config_file_name string) CompilerOptions {
	if config_file_name != '' && fs.get_base_file_name(config_file_name) == 'jsconfig.json' {
		return CompilerOptions{
			allow_js:                 .ts_true
			max_node_module_js_depth: 2
			skip_lib_check:           .ts_true
			no_emit:                  .ts_true
		}
	}
	return CompilerOptions{}
}

fn default_type_acquisition_for_config(config_file_name string) TypeAcquisition {
	if config_file_name != '' && fs.get_base_file_name(config_file_name) == 'jsconfig.json' {
		return TypeAcquisition{
			enable: .ts_true
		}
	}
	return TypeAcquisition{}
}

@[noinline]
fn merge_extended_configs_recursive(own_opts CompilerOptions, root JsonValue, canon_path string, norm_base string, extended_paths []string, host fs.VFS, current_dir string, mut resolution_stack []string, ext_cache ?&ExtendedConfigCache, mut errors []diag.Diagnostic) (CompilerOptions, JsonValue, []string) {
	mut out_raw := root
	mut extended_files := []string{}
	resolution_stack << canon_path
	defer {
		resolution_stack.pop()
	}
	mut base_opts := CompilerOptions{}
	mut inherited_include := ?JsonValue(none)
	mut inherited_exclude := ?JsonValue(none)
	mut inherited_files := ?JsonValue(none)
	mut inherited_cos := ?bool(none)

	for ext_path in extended_paths {
		ext_opts, ext_raw, ext_srcs, ext_errs := load_extended_config(ext_path, host,
			current_dir, mut resolution_stack, ext_cache)
		errors << ext_errs
		for sf in ext_srcs {
			if sf !in extended_files {
				extended_files << sf
			}
		}
		if ext_path !in extended_files {
			extended_files << ext_path
		}
		if ext_raw.kind == .object_kind {
			ext_dir := fs.get_directory_path(ext_path)
			cmp_opts := fs.ComparePathsOptions{
				use_case_sensitive_file_names: host.use_case_sensitive_file_names()
				current_directory:             norm_base
			}
			rel_diff := fs.convert_to_relative_path(ext_dir, cmp_opts)
			if !out_raw.has('include') {
				if inc := ext_raw.get('include') {
					if inc.kind == .array_kind {
						inherited_include = rebase_path_array(inc, rel_diff)
					}
				}
			}
			if !out_raw.has('exclude') {
				if exc := ext_raw.get('exclude') {
					if exc.kind == .array_kind {
						inherited_exclude = rebase_path_array(exc, rel_diff)
					}
				}
			}
			if !out_raw.has('files') {
				if fls := ext_raw.get('files') {
					if fls.kind == .array_kind {
						inherited_files = rebase_path_array(fls, rel_diff)
					}
				}
			}
			if !out_raw.has('compileOnSave') {
				if cos := ext_raw.get('compileOnSave') {
					if cos.kind == .bool_kind {
						inherited_cos = cos.bool_val
					}
				}
			}
		}
		ext_co_raw := ext_raw.get('compilerOptions') or { JsonValue{} }
		merge_compiler_options(mut base_opts, &ext_opts, ext_co_raw)
	}

	if ii := inherited_include {
		out_raw.set_prop('include', ii)
	}
	if ie := inherited_exclude {
		out_raw.set_prop('exclude', ie)
	}
	if ifl := inherited_files {
		out_raw.set_prop('files', ifl)
	}
	if icos := inherited_cos {
		out_raw.set_prop('compileOnSave', JsonValue{
			kind:     .bool_kind
			bool_val: icos
		})
	}
	own_co_raw := root.get('compilerOptions') or { JsonValue{} }
	merge_compiler_options(mut base_opts, &own_opts, own_co_raw)
	return base_opts, out_raw, extended_files
}

@[noinline]
fn parse_config_recursive(root JsonValue, config_file_name string, base_path string, host fs.VFS, current_dir string, mut resolution_stack []string, ext_cache ?&ExtendedConfigCache) (CompilerOptions, TypeAcquisition, WatchOptions, JsonValue, []string, []diag.Diagnostic) {
	norm_base := fs.normalize_slashes(base_path)
	canon_path := fs.to_path(config_file_name, current_dir, host.use_case_sensitive_file_names())
	mut errors := []diag.Diagnostic{}

	if canon_path in resolution_stack {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 18000, config_file_name)
		return default_compiler_options_for_config(config_file_name), default_type_acquisition_for_config(config_file_name), WatchOptions{}, root, []string{}, errors
	}

	mut own_opts, mut own_ta, own_watch, mut extended_paths, mut own_errors := parse_own_config(root, config_file_name, norm_base, host)
	errors << own_errors

	if p := own_opts.paths {
		if p.len() > 0 {
			own_opts.paths_base_path = norm_base
		}
	}

	mut out_raw := root
	mut extended_files := []string{}

	if extended_paths.len > 0 {
		own_opts, out_raw, extended_files = merge_extended_configs_recursive(own_opts,
			root, canon_path, norm_base, extended_paths, host, current_dir, mut resolution_stack,
			ext_cache, mut errors)
	}

	return own_opts, own_ta, own_watch, out_raw, extended_files, errors
}

fn rebase_path_array(arr JsonValue, rel_diff string) JsonValue {
	mut elems := []JsonValue{cap: arr.elements.len}
	for el in arr.elements {
		if el.kind == .string_kind {
			s := el.str_val
			if starts_with_config_dir_template(s) || fs.is_rooted_disk_path(s) {
				elems << el
			} else {
				elems << JsonValue{
					kind:    .string_kind
					str_val: fs.combine_paths(rel_diff, s)
				}
			}
		} else {
			elems << el
		}
	}
	return JsonValue{
		kind:     .array_kind
		elements: elems
	}
}

fn load_extended_config(ext_file string, host fs.VFS, current_dir string, mut resolution_stack []string, ext_cache ?&ExtendedConfigCache) (CompilerOptions, JsonValue, []string, []diag.Diagnostic) {
	canon := fs.to_path(ext_file, current_dir, host.use_case_sensitive_file_names())
	if canon !in resolution_stack {
		if mut cache := ext_cache {
			cache.mu.rlock()
			if cached := cache.cache[canon] {
				cache.mu.runlock()
				return cached.options, cached.raw, cached.extended_source_files, cached.errors
			}
			cache.mu.runlock()
		}
	}

	text := host.read_file(ext_file) or {
		errs := [diag.new_diagnostic_by_code(0, ext_file, 0, 0, 5083, ext_file)]
		return CompilerOptions{}, JsonValue{}, []string{}, errs
	}
	parsed := parse_jsonc(text, JsonParseOptions{
		allow_comments:        true
		allow_trailing_commas: true
		allow_duplicate_keys:  true
		file_name:             ext_file
	})
	mut errs := parsed.diagnostics.clone()
	if errs.len > 0 {
		return CompilerOptions{}, parsed.root, []string{}, errs
	}
	opts, _, _, raw, ext_srcs, rec_errs := parse_config_recursive(parsed.root, ext_file,
		fs.get_directory_path(ext_file), host, current_dir, mut resolution_stack, ext_cache)
	errs << rec_errs

	if canon !in resolution_stack {
		if mut cache := ext_cache {
			cache.mu.lock()
			cache.cache[canon] = ExtendedConfigEntry{
				extended_source_files: ext_srcs
				options:               opts
				raw:                   raw
				errors:                errs
			}
			cache.mu.unlock()
		}
	}
	return opts, raw, ext_srcs, errs
}

fn parse_own_config(root JsonValue, config_file_name string, base_path string, host fs.VFS) (CompilerOptions, TypeAcquisition, WatchOptions, []string, []diag.Diagnostic) {
	mut opts := default_compiler_options_for_config(config_file_name)
	mut ta := default_type_acquisition_for_config(config_file_name)
	mut watch_opts := WatchOptions{}
	mut extended_paths := []string{}
	mut errors := []diag.Diagnostic{}

	compiler_map := get_compiler_option_name_map()
	ta_map := get_ta_option_name_map()
	watch_map := get_watch_option_name_map()

	mut root_compiler_opt_props := []JsonProperty{}

	if root.kind == .object_kind {
		for prop in root.properties {
			match prop.key {
				'excludes' {
					errors << diag.new_diagnostic_by_code(0, config_file_name, prop.key_pos,
						prop.key_end - prop.key_pos, 6087)
				}
				'compilerOptions' {
					if prop.value.kind == .object_kind {
						for co in prop.value.properties {
							decl := compiler_map.get(co.key) or {
								if sug := compiler_map.get_spelling_suggestion(co.key) {
									errors << diag.new_diagnostic_by_code(0, config_file_name,
										co.key_pos, co.key_end - co.key_pos, 5025,
										co.key, sug.name)
								} else {
									errors << diag.new_diagnostic_by_code(0, config_file_name,
										co.key_pos, co.key_end - co.key_pos, 5023,
										co.key)
								}
								continue
							}
							if decl.name != co.key {
								errors << diag.new_diagnostic_by_code(0, config_file_name,
									co.key_pos, co.key_end - co.key_pos, 5025, co.key,
									decl.name)
								continue
							}
							converted, ok := convert_json_option(decl, co.value, base_path,
								config_file_name, mut errors)
							if ok {
								apply_compiler_option_value(mut opts, decl.name, converted)
							}
						}
					} else if prop.value.kind != .null_kind {
						errors << diag.new_diagnostic_by_code(0, config_file_name, prop.value.pos,
							prop.value.end - prop.value.pos, 5024, 'compilerOptions',
							'object')
					}
				}
				'typeAcquisition' {
					if prop.value.kind == .object_kind {
						for tp in prop.value.properties {
							decl := ta_map.get(tp.key) or {
								if sug := ta_map.get_spelling_suggestion(tp.key) {
									errors << diag.new_diagnostic_by_code(0, config_file_name,
										tp.key_pos, tp.key_end - tp.key_pos, 5025,
										tp.key, sug.name)
								} else {
									errors << diag.new_diagnostic_by_code(0, config_file_name,
										tp.key_pos, tp.key_end - tp.key_pos, 5023,
										tp.key)
								}
								continue
							}
							converted, ok := convert_json_option(decl, tp.value, base_path,
								config_file_name, mut errors)
							if ok {
								match decl.name {
									'enable' { ta.enable = json_to_tristate(converted) }
									'include' { ta.include = json_to_string_array(converted) }
									'exclude' { ta.exclude = json_to_string_array(converted) }
									'disableFilenameBasedTypeAcquisition' {
										ta.disable_filename_based_type_acquisition = json_to_tristate(converted)
									}
									else {}
								}
							}
						}
					}
				}
				'watchOptions' {
					if prop.value.kind == .object_kind {
						for wp in prop.value.properties {
							decl := watch_map.get(wp.key) or {
								if sug := watch_map.get_spelling_suggestion(wp.key) {
									errors << diag.new_diagnostic_by_code(0, config_file_name,
										wp.key_pos, wp.key_end - wp.key_pos, 5079,
										wp.key, sug.name)
								} else {
									errors << diag.new_diagnostic_by_code(0, config_file_name,
										wp.key_pos, wp.key_end - wp.key_pos, 5078,
										wp.key)
								}
								continue
							}
							converted, ok := convert_json_option(decl, wp.value, base_path,
								config_file_name, mut errors)
							if ok {
								match decl.name {
									'watchInterval' {
										if converted.kind == .number_kind {
											watch_opts.interval = int(converted.num_val)
										}
									}
									'watchFile' {
										if converted.kind == .number_kind {
											watch_opts.file_kind = unsafe { WatchFileKind(int(converted.num_val)) }
										}
									}
									'watchDirectory' {
										if converted.kind == .number_kind {
											watch_opts.directory_kind = unsafe { WatchDirectoryKind(int(converted.num_val)) }
										}
									}
									'fallbackPolling' {
										if converted.kind == .number_kind {
											watch_opts.fallback_polling = unsafe { PollingKind(int(converted.num_val)) }
										}
									}
									'synchronousWatchDirectory' {
										watch_opts.sync_watch_dir = json_to_tristate(converted)
									}
									'excludeDirectories' {
										watch_opts.exclude_dir = json_to_string_array(converted)
									}
									'excludeFiles' {
										watch_opts.exclude_files = json_to_string_array(converted)
									}
									else {}
								}
							}
						}
					}
				}
				'extends' {
					ext_dir := if config_file_name != '' {
						fs.get_directory_path(fs.get_normalized_absolute_path(config_file_name,
							base_path))
					} else {
						base_path
					}
					if prop.value.kind == .string_kind {
						if p := resolve_extends_path(prop.value.str_val, host, ext_dir,
							config_file_name, prop.value.pos, prop.value.end, mut errors) {
							extended_paths << p
						}
					} else if prop.value.kind == .array_kind {
						for elem in prop.value.elements {
							if elem.kind == .string_kind {
								if p := resolve_extends_path(elem.str_val, host, ext_dir,
									config_file_name, elem.pos, elem.end, mut errors) {
									extended_paths << p
								}
							} else {
								errors << diag.new_diagnostic_by_code(0, config_file_name,
									elem.pos, elem.end - elem.pos, 5024, 'extends', 'string')
							}
						}
					} else {
						errors << diag.new_diagnostic_by_code(0, config_file_name, prop.value.pos,
							prop.value.end - prop.value.pos, 5024, 'extends', 'string or Array')
					}
				}
				else {
					if _ := compiler_map.get(prop.key) {
						root_compiler_opt_props << prop
					}
				}
			}
		}
	}

	if root_compiler_opt_props.len > 0 && !root.has('compilerOptions') {
		p := root_compiler_opt_props[0]
		errors << diag.new_diagnostic_by_code(0, config_file_name, p.key_pos, p.key_end - p.key_pos,
			6258, p.key)
	}

	return opts, ta, watch_opts, extended_paths, errors
}

fn resolve_extends_path(raw_ext string, host fs.VFS, base_path string, config_file_name string, pos i32, end i32, mut errors []diag.Diagnostic) ?string {
	ext := fs.normalize_slashes(raw_ext)
	if ext == '' {
		errors << diag.new_diagnostic_by_code(0, config_file_name, pos, end - pos, 6368,
			'extends')
		return none
	}
	if fs.is_rooted_disk_path(ext) || ext.starts_with('./') || ext.starts_with('../') {
		mut cand := fs.get_normalized_absolute_path(ext, base_path)
		if !host.file_exists(cand) && !cand.ends_with(fs.ext_json) {
			cand += fs.ext_json
			if !host.file_exists(cand) {
				errors << diag.new_diagnostic_by_code(0, config_file_name, pos, end - pos,
					6053, ext)
				return none
			}
		}
		return cand
	}
	mut resolver := new_module_resolver(host, base_path, CompilerOptions{
		module_resolution: .nodenext
	})
	resolved := resolver.resolve_config(ext, fs.combine_paths(base_path, 'tsconfig.json'))
	if resolved.is_resolved() {
		return resolved.resolved_file_name
	}
	errors << diag.new_diagnostic_by_code(0, config_file_name, pos, end - pos, 6053,
		raw_ext)
	return none
}

fn convert_json_option(decl OptionDeclaration, val JsonValue, base_path string, config_file_name string, mut errors []diag.Diagnostic) (JsonValue, bool) {
	if decl.is_command_line_only {
		errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
			6066, decl.name)
		return JsonValue{}, false
	}
	if val.kind == .null_kind {
		return val, true
	}
	match decl.kind {
		.boolean_kind {
			if val.kind != .bool_kind {
				errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
					5024, decl.name, 'boolean')
				return JsonValue{}, false
			}
			return val, true
		}
		.number_kind {
			if val.kind != .number_kind {
				errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
					5024, decl.name, 'number')
				return JsonValue{}, false
			}
			if int(val.num_val) < decl.min_value {
				errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
					6235, decl.name, '${decl.min_value}')
				return JsonValue{}, false
			}
			return val, true
		}
		.string_kind {
			if val.kind != .string_kind {
				errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
					5024, decl.name, 'string')
				return JsonValue{}, false
			}
			mut s := val.str_val
			if decl.is_file_path {
				s = fs.normalize_slashes(s)
				if !starts_with_config_dir_template(s) {
					s = fs.get_normalized_absolute_path(s, base_path)
				}
				if s == '' {
					s = '.'
				}
			}
			return JsonValue{
				kind:    .string_kind
				pos:     val.pos
				end:     val.end
				str_val: s
			}, true
		}
		.enum_kind {
			if val.kind != .string_kind {
				errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
					5024, decl.name, 'enum')
				return JsonValue{}, false
			}
			if val.str_val == '' {
				return JsonValue{
					kind: .null_kind
				}, true
			}
			if enum_val := lookup_enum_value(decl.name, val.str_val) {
				return JsonValue{
					kind:    .number_kind
					pos:     val.pos
					end:     val.end
					num_val: f64(enum_val)
				}, true
			}
			errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
				6046, '--${decl.name}', format_enum_valid_keys(decl.name))
			return JsonValue{}, false
		}
		.list_kind {
			if val.kind != .array_kind {
				errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
					5024, decl.name, 'Array')
				return JsonValue{}, false
			}
			mut out_elems := []JsonValue{cap: val.elements.len}
			for elem in val.elements {
				if elem.kind == .null_kind {
					continue
				}
				if decl.element_kind == .enum_kind && decl.name == 'lib' {
					if elem.kind != .string_kind {
						errors << diag.new_diagnostic_by_code(0, config_file_name, elem.pos,
							elem.end - elem.pos, 5024, 'lib', 'enum')
						continue
					}
					if lib_file := get_lib_file_name(elem.str_val) {
						out_elems << JsonValue{
							kind:    .string_kind
							str_val: lib_file
						}
					} else {
						errors << diag.new_diagnostic_by_code(0, config_file_name, elem.pos,
							elem.end - elem.pos, 6046, '--lib', format_enum_valid_keys('lib'))
					}
				} else if decl.element_kind == .object_kind {
					if elem.kind == .object_kind {
						out_elems << elem
					} else {
						errors << diag.new_diagnostic_by_code(0, config_file_name, elem.pos,
							elem.end - elem.pos, 5024, decl.name, 'object')
					}
				} else {
					if elem.kind != .string_kind {
						errors << diag.new_diagnostic_by_code(0, config_file_name, elem.pos,
							elem.end - elem.pos, 5024, decl.name, 'string')
						continue
					}
					mut s := elem.str_val
					if s == '' && !decl.list_preserve_falsy_values {
						continue
					}
					if decl.element_is_file_path {
						s = fs.normalize_slashes(s)
						if !starts_with_config_dir_template(s) {
							s = fs.get_normalized_absolute_path(s, base_path)
						}
					}
					out_elems << JsonValue{
						kind:    .string_kind
						str_val: s
					}
				}
			}
			return JsonValue{
				kind:     .array_kind
				elements: out_elems
			}, true
		}
		.object_kind {
			if val.kind != .object_kind {
				errors << diag.new_diagnostic_by_code(0, config_file_name, val.pos, val.end - val.pos,
					5024, decl.name, 'object')
				return JsonValue{}, false
			}
			return val, true
		}
		.list_or_element_kind {
			return val, true
		}
	}
}

// ============================================================================
// Option Validation & Composite Enforcement
// ============================================================================

pub fn enforce_and_validate_compiler_options(mut opts CompilerOptions, config_file_name string, mut errors []diag.Diagnostic) {
	enforce_and_validate_compiler_options_with_raw(mut opts, config_file_name, JsonValue{}, mut
		errors)
}

fn find_paths_prop(paths_json JsonValue, pattern string) ?JsonProperty {
	if paths_json.kind != .object_kind {
		return none
	}
	for prop in paths_json.properties {
		if prop.key == pattern {
			return prop
		}
	}
	return none
}

fn find_paths_sub_span(prop ?JsonProperty, sub_idx int) (i32, i32) {
	if p := prop {
		if p.value.kind == .array_kind {
			mut str_i := 0
			for elem in p.value.elements {
				if elem.kind == .null_kind {
					continue
				}
				if elem.kind == .string_kind {
					if str_i == sub_idx {
						return elem.pos, elem.end - elem.pos
					}
					str_i++
				}
			}
		}
	}
	return 0, 0
}

@[noinline]
fn enforce_and_validate_compiler_options_with_raw(mut opts CompilerOptions, config_file_name string, raw JsonValue, mut errors []diag.Diagnostic) {
	if opts.composite.is_true() {
		if opts.declaration.is_false() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 6304)
		}
		if opts.incremental.is_false() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 6379)
		}
		// Enforce composite implies declaration = true & incremental = true
		opts.declaration = .ts_true
		opts.incremental = .ts_true
		if opts.no_emit.is_true() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5053,
				'composite', 'noEmit')
		}
	}

	if opts.exact_optional_property_types.is_true()
		&& !opts.get_strict_option_value(opts.strict_null_checks) {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5052, 'exactOptionalPropertyTypes',
			'strictNullChecks')
	}

	if opts.isolated_declarations.is_true() {
		if opts.get_allow_js() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5053,
				'allowJs', 'isolatedDeclarations')
		}
		if !opts.get_emit_declarations() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5069,
				'isolatedDeclarations', 'declaration', 'composite')
		}
	}

	if opts.inline_source_map.is_true() {
		if opts.source_map.is_true() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5053,
				'sourceMap', 'inlineSourceMap')
		}
		if opts.map_root != '' {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5053,
				'mapRoot', 'inlineSourceMap')
		}
	}

	if !opts.source_map.is_true() && !opts.inline_source_map.is_true() {
		if opts.inline_sources.is_true() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5051,
				'inlineSources')
		}
		if opts.source_root != '' {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5051,
				'sourceRoot')
		}
	}

	if opts.map_root != '' && !opts.source_map.is_true() && !opts.declaration_map.is_true() {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5069, 'mapRoot',
			'sourceMap', 'declarationMap')
	}

	if opts.declaration_dir != '' && !opts.get_emit_declarations() {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5069, 'declarationDir',
			'declaration', 'composite')
	}

	if opts.declaration_map.is_true() && !opts.get_emit_declarations() {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5069, 'declarationMap',
			'declaration', 'composite')
	}

	if opts.emit_declaration_only.is_true() && !opts.get_emit_declarations() {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5069, 'emitDeclarationOnly',
			'declaration', 'composite')
	}

	if _ := opts.lib {
		if opts.no_lib.is_true() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5053,
				'lib', 'noLib')
		}
	}

	if opts.isolated_modules.is_true() || opts.verbatim_module_syntax.is_true() {
		if opts.preserve_const_enums.is_false() {
			opt_name := if opts.verbatim_module_syntax.is_true() {
				'verbatimModuleSyntax'
			} else {
				'isolatedModules'
			}
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5091, opt_name)
		}
	}

	if opts.check_js.is_true() && !opts.get_allow_js() {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5052, 'checkJs',
			'allowJs')
	}

	if opts.emit_decorator_metadata.is_true() && !opts.experimental_decorators.is_true() {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5052, 'emitDecoratorMetadata',
			'experimentalDecorators')
	}

	if opts.allow_importing_ts_extensions.is_true() {
		if !opts.no_emit.is_true() && !opts.emit_declaration_only.is_true()
			&& !opts.rewrite_relative_import_extensions.is_true() {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5096)
		}
	}

	if opts.resolve_json_module.is_true() {
		if opts.module_resolution == .classic {
			errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5070)
		}
	}

	if opts.incremental.is_true() && opts.ts_build_info_file == '' && opts.config_file_path == '' {
		errors << diag.new_diagnostic_by_code(0, config_file_name, 0, 0, 5074)
	}

	if paths := opts.paths {
		mut paths_json := JsonValue{}
		if co := raw.get('compilerOptions') {
			if pval := co.get('paths') {
				paths_json = pval
			}
		}
		for entry in paths.entries {
			prop := find_paths_prop(paths_json, entry.pattern)
			key_pos, key_len := if p := prop {
				p.key_pos, p.key_end - p.key_pos
			} else {
				i32(0), i32(0)
			}
			val_pos, val_len := if p := prop {
				p.value.pos, p.value.end - p.value.pos
			} else {
				i32(0), i32(0)
			}
			if entry.pattern.count('*') > 1 {
				errors << diag.new_diagnostic_by_code(0, config_file_name, key_pos, key_len,
					5061, entry.pattern)
			}
			if subs := entry.substitutions {
				if subs.len == 0 {
					errors << diag.new_diagnostic_by_code(0, config_file_name, val_pos,
						val_len, 5066, entry.pattern)
				}
				for sub_idx, sub in subs {
					sub_pos, sub_len := find_paths_sub_span(prop, sub_idx)
					if sub.count('*') > 1 {
						errors << diag.new_diagnostic_by_code(0, config_file_name, sub_pos,
							sub_len, 5062, sub, entry.pattern)
					}
					if !fs.path_is_relative(sub) && !fs.path_is_absolute(sub)
						&& !starts_with_config_dir_template(sub) {
						errors << diag.new_diagnostic_by_code(0, config_file_name, sub_pos,
							sub_len, 5090)
					}
				}
			} else {
				errors << diag.new_diagnostic_by_code(0, config_file_name, val_pos, val_len,
					5063, entry.pattern)
			}
		}
	}
}

// ============================================================================
// ${configDir} Substitution & Spec Validation
// ============================================================================

const config_dir_template = '\${configDir}'

fn starts_with_config_dir_template(val string) bool {
	if val.len < config_dir_template.len {
		return false
	}
	return val[..config_dir_template.len].to_lower() == config_dir_template.to_lower()
}

fn substitute_config_dir_path(val string, base_path string) string {
	if !starts_with_config_dir_template(val) {
		return val
	}
	replaced := './' + val[config_dir_template.len..]
	return fs.get_normalized_absolute_path(replaced, base_path)
}

fn substitute_config_dir_array(list []string, base_path string) []string {
	mut has_tpl := false
	for s in list {
		if starts_with_config_dir_template(s) {
			has_tpl = true
			break
		}
	}
	if !has_tpl {
		return list
	}
	mut out := []string{cap: list.len}
	for s in list {
		out << substitute_config_dir_path(s, base_path)
	}
	return out
}

@[noinline]
fn handle_config_dir_substitution(mut opts CompilerOptions, base_path string) {
	if p := opts.paths {
		mut new_p := OrderedPaths{}
		for entry in p.entries {
			if subs := entry.substitutions {
				new_p.set(entry.pattern, substitute_config_dir_array(subs, base_path))
			} else {
				new_p.set(entry.pattern, none)
			}
		}
		opts.paths = new_p
	}
	if rd := opts.root_dirs {
		opts.root_dirs = substitute_config_dir_array(rd, base_path)
	}
	if tr := opts.type_roots {
		opts.type_roots = substitute_config_dir_array(tr, base_path)
	}
	if starts_with_config_dir_template(opts.generate_cpu_profile) {
		opts.generate_cpu_profile = substitute_config_dir_path(opts.generate_cpu_profile,
			base_path)
	}
	if starts_with_config_dir_template(opts.generate_trace) {
		opts.generate_trace = substitute_config_dir_path(opts.generate_trace, base_path)
	}
	if starts_with_config_dir_template(opts.out_file) {
		opts.out_file = substitute_config_dir_path(opts.out_file, base_path)
	}
	if starts_with_config_dir_template(opts.out_dir) {
		opts.out_dir = substitute_config_dir_path(opts.out_dir, base_path)
	}
	if starts_with_config_dir_template(opts.root_dir) {
		opts.root_dir = substitute_config_dir_path(opts.root_dir, base_path)
	}
	if starts_with_config_dir_template(opts.ts_build_info_file) {
		opts.ts_build_info_file = substitute_config_dir_path(opts.ts_build_info_file,
			base_path)
	}
	if starts_with_config_dir_template(opts.base_url) {
		opts.base_url = substitute_config_dir_path(opts.base_url, base_path)
	}
	if starts_with_config_dir_template(opts.declaration_dir) {
		opts.declaration_dir = substitute_config_dir_path(opts.declaration_dir, base_path)
	}
}

@[noinline]
fn validate_spec_entries(entries []JsonValue, disallow_trailing_recursion bool, config_file_name string, mut errors []diag.Diagnostic) []string {
	mut out := []string{cap: entries.len}
	for entry in entries {
		spec := entry.str_val
		span_pos := if entry.end > entry.pos { entry.pos } else { i32(0) }
		span_len := if entry.end > entry.pos { entry.end - entry.pos } else { i32(0) }
		if disallow_trailing_recursion && invalid_trailing_recursion(spec) {
			errors << diag.new_diagnostic_by_code(0, config_file_name, span_pos, span_len,
				5010, spec)
			continue
		}
		if invalid_dot_dot_after_recursive_wildcard(spec) {
			errors << diag.new_diagnostic_by_code(0, config_file_name, span_pos, span_len,
				5065, spec)
			continue
		}
		out << spec
	}
	return out
}

fn invalid_trailing_recursion(spec string) bool {
	s := spec.trim_right('/')
	return s == '**' || s.ends_with('/**')
}

fn invalid_dot_dot_after_recursive_wildcard(s string) bool {
	w_idx := if s.starts_with('**/') {
		0
	} else {
		s.index('/**/') or { -1 }
	}
	if w_idx < 0 {
		return false
	}
	last_dot := if s.ends_with('/..') {
		s.len
	} else {
		s.last_index('/../') or { -1 }
	}
	return last_dot > w_idx
}

// ============================================================================
// Config File Enumeration & Extension Priority
// ============================================================================

struct ModuleStaticTables {
	ts_ext_groups            [][]string
	ts_js_ext_groups         [][]string
	ts_flat_exts             []string
	ts_flat_exts_json        []string
	ts_js_flat_exts          []string
	ts_js_flat_exts_json     []string
	conds_import_types_node  []string
	conds_import_types       []string
	conds_import_node        []string
	conds_import             []string
	conds_require_types_node []string
	conds_require_types      []string
	conds_require_node       []string
	conds_require            []string
}

struct ModuleStaticTablesHolder {
mut:
	state u32
	tbl   &ModuleStaticTables = unsafe { nil }
}

const g_module_static_tables = &ModuleStaticTablesHolder{}

@[noinline]
fn init_module_static_tables_slow() &ModuleStaticTables {
	mut h := unsafe { g_module_static_tables }
	for {
		st := stdatomic.load_u32(&h.state)
		if st == 2 {
			return h.tbl
		}
		if st == 0 && stdatomic.compare_and_swap_u32(&h.state, 0, 1) {
			t := &ModuleStaticTables{
				ts_ext_groups:            [
					[fs.ext_ts, fs.ext_tsx, fs.ext_dts],
					[fs.ext_cts, fs.ext_dcts],
					[fs.ext_mts, fs.ext_dmts],
				]
				ts_js_ext_groups:         [
					[fs.ext_ts, fs.ext_tsx, fs.ext_dts],
					[fs.ext_cts, fs.ext_dcts],
					[fs.ext_mts, fs.ext_dmts],
					[fs.ext_js, fs.ext_jsx],
					[fs.ext_cjs],
					[fs.ext_mjs],
				]
				ts_flat_exts:             [fs.ext_ts, fs.ext_tsx, fs.ext_dts, fs.ext_cts, fs.ext_dcts,
					fs.ext_mts, fs.ext_dmts]
				ts_flat_exts_json:        [fs.ext_ts, fs.ext_tsx, fs.ext_dts, fs.ext_cts, fs.ext_dcts,
					fs.ext_mts, fs.ext_dmts, fs.ext_json]
				ts_js_flat_exts:          [fs.ext_ts, fs.ext_tsx, fs.ext_dts, fs.ext_cts, fs.ext_dcts,
					fs.ext_mts, fs.ext_dmts, fs.ext_js, fs.ext_jsx, fs.ext_cjs, fs.ext_mjs]
				ts_js_flat_exts_json:     [fs.ext_ts, fs.ext_tsx, fs.ext_dts, fs.ext_cts, fs.ext_dcts,
					fs.ext_mts, fs.ext_dmts, fs.ext_js, fs.ext_jsx, fs.ext_cjs, fs.ext_mjs,
					fs.ext_json]
				conds_import_types_node:  ['import', 'types', 'node']
				conds_import_types:       ['import', 'types']
				conds_import_node:        ['import', 'node']
				conds_import:             ['import']
				conds_require_types_node: ['require', 'types', 'node']
				conds_require_types:      ['require', 'types']
				conds_require_node:       ['require', 'node']
				conds_require:            ['require']
			}
			h.tbl = t
			stdatomic.store_u32(&h.state, 2)
			return t
		}
	}
	return h.tbl
}

@[inline]
fn get_module_static_tables() &ModuleStaticTables {
	h := unsafe { g_module_static_tables }
	if _likely_(stdatomic.load_u32(&h.state) == 2) {
		return h.tbl
	}
	return init_module_static_tables_slow()
}

@[inline]
fn get_flat_supported_extensions(allow_js bool, include_json bool) []string {
	mt := get_module_static_tables()
	if allow_js {
		return if include_json { mt.ts_js_flat_exts_json } else { mt.ts_js_flat_exts }
	}
	return if include_json { mt.ts_flat_exts_json } else { mt.ts_flat_exts }
}

@[noinline]
fn has_file_with_higher_priority_extension(file string, groups [][]string, literal_map &map[string]string, wildcard_map &map[string]string, case_sensitive bool) bool {
	for g in groups {
		if !fs.file_extension_is_one_of(file, g) {
			continue
		}
		for ext in g {
			if fs.file_extension_is(file, ext)
				&& (ext != fs.ext_ts || !fs.file_extension_is(file, fs.ext_dts)) {
				return false
			}
			cand := fs.change_extension(file, ext)
			key := fs.get_canonical_file_name(cand, case_sensitive)
			if key in literal_map || key in wildcard_map {
				if ext == fs.ext_dts
					&& (fs.file_extension_is(file, fs.ext_js)
						|| fs.file_extension_is(file, fs.ext_jsx)) {
					continue
				}
				return true
			}
		}
		return false
	}
	return false
}

@[noinline]
fn remove_lower_priority_wildcard_files(file string, mut wildcard_map map[string]string, mut wildcard_idx map[string]int, mut wildcard_files []string, mut had_tombstone &bool, groups [][]string, case_sensitive bool) {
	for g in groups {
		if !fs.file_extension_is_one_of(file, g) {
			continue
		}
		for i := g.len - 1; i >= 0; i-- {
			ext := g[i]
			if fs.file_extension_is(file, ext) {
				return
			}
			lower := fs.change_extension(file, ext)
			key := fs.get_canonical_file_name(lower, case_sensitive)
			if key in wildcard_map {
				wildcard_map.delete(key)
				if idx := wildcard_idx[key] {
					if idx >= 0 && idx < wildcard_files.len {
						wildcard_files[idx] = ''
						unsafe {
							*had_tombstone = true
						}
					}
					wildcard_idx.delete(key)
				}
			}
		}
		return
	}
}

@[direct_array_access; inline]
fn classify_ts_js_ext(file string) (int, int) {
	if file.len < 4 {
		return -1, 0
	}
	last := file[file.len - 1]
	if last == `s` {
		if file.len > 5 && file.ends_with(fs.ext_dts) {
			return 0, 5
		}
		if file.ends_with(fs.ext_ts) {
			return 0, 3
		}
		if file.ends_with(fs.ext_js) {
			return 3, 3
		}
		if file.len > 6 && file.ends_with(fs.ext_dcts) {
			return 1, 6
		}
		if file.ends_with(fs.ext_cts) {
			return 1, 4
		}
		if file.len > 6 && file.ends_with(fs.ext_dmts) {
			return 2, 6
		}
		if file.ends_with(fs.ext_mts) {
			return 2, 4
		}
		if file.ends_with(fs.ext_cjs) {
			return 4, 4
		}
		if file.ends_with(fs.ext_mjs) {
			return 5, 4
		}
		return -1, 0
	}
	if last == `x` {
		if file.ends_with(fs.ext_tsx) {
			return 0, 4
		}
		if file.ends_with(fs.ext_jsx) {
			return 3, 4
		}
	}
	return -1, 0
}

@[noinline]
fn collect_literal_root_files(validated_files_spec []string, base_path string, case_sensitive bool) (map[string]string, []string) {
	mut literal_map := map[string]string{}
	mut literal_order := []string{cap: validated_files_spec.len}
	for f in validated_files_spec {
		abs := fs.get_normalized_absolute_path(f, base_path)
		key := fs.get_canonical_file_name(abs, case_sensitive)
		if key !in literal_map {
			literal_map[key] = abs
			literal_order << key
		}
	}
	return literal_map, literal_order
}

@[noinline]
fn build_wildcard_json_matcher(specs &ConfigFileSpecs, base_path string, case_sensitive bool) ?SpecMatcher {
	mut has_json_inc := false
	for inc in specs.validated_include_specs {
		if inc.ends_with(fs.ext_json) {
			has_json_inc = true
			break
		}
	}
	if !has_json_inc {
		return none
	}
	mut json_includes := []string{cap: specs.validated_include_specs.len}
	for inc in specs.validated_include_specs {
		if inc.ends_with(fs.ext_json) {
			json_includes << inc
		}
	}
	return new_spec_matcher(json_includes, base_path, .files, case_sensitive)
}

@[noinline]
fn collect_wildcard_with_literals(matched []string, json_matcher ?SpecMatcher, groups [][]string, case_sensitive bool, literal_map &map[string]string, mut wildcard_map map[string]string, mut wildcard_idx map[string]int, mut wildcard_files []string, mut had_tombstone &bool, mut json_map map[string]string, mut json_order []string) {
	for file in matched {
		key := fs.get_canonical_file_name(file, case_sensitive)
		if fs.file_extension_is(file, fs.ext_json) {
			if jm := json_matcher {
				if jm.match_string(file) && key !in literal_map && key !in json_map {
					json_map[key] = file
					json_order << key
				}
			}
			continue
		}
		if has_file_with_higher_priority_extension(file, groups, literal_map, &wildcard_map,
			case_sensitive) {
			continue
		}
		remove_lower_priority_wildcard_files(file, mut wildcard_map, mut wildcard_idx, mut
			wildcard_files, mut had_tombstone, groups, case_sensitive)
		if key !in literal_map && key !in wildcard_map {
			wildcard_map[key] = file
			wildcard_idx[key] = wildcard_files.len
			wildcard_files << file
		}
	}
}

struct WildcardStemSlot {
mut:
	hash u64
	val  u64
}

struct WildcardStemTable {
mut:
	slots []WildcardStemSlot
	mask  u32
	len   int
	grow  int
}

fn new_wildcard_stem_table(expected int) WildcardStemTable {
	mut cap := 64
	target := expected * 2 + 16
	for cap < target {
		cap <<= 1
	}
	$if gcboehm ? {
		return WildcardStemTable{
			slots: []WildcardStemSlot{len: cap}
			mask:  u32(cap - 1)
			grow:  (cap * 3) >> 2
		}
	}
	return WildcardStemTable{
		slots: mem.make_unmanaged_array[WildcardStemSlot](cap, cap)
		mask:  u32(cap - 1)
		grow:  (cap * 3) >> 2
	}
}

@[direct_array_access]
fn (mut t WildcardStemTable) rehash(new_cap int) {
	mut old := unsafe { t.slots }
	$if gcboehm ? {
		t.slots = []WildcardStemSlot{len: new_cap}
	} $else {
		t.slots = mem.make_unmanaged_array[WildcardStemSlot](new_cap, new_cap)
	}
	t.mask = u32(new_cap - 1)
	t.grow = (new_cap * 3) >> 2
	t.len = 0
	for i in 0 .. old.len {
		s := old[i]
		if s.hash != 0 {
			mut idx := u32(s.hash) & t.mask
			for t.slots[idx].hash != 0 {
				idx = (idx + 1) & t.mask
			}
			t.slots[idx] = s
			t.len++
		}
	}
	$if !gcboehm ? {
		mem.free_unmanaged_array(mut old)
	}
}

@[direct_array_access; inline]
fn hash_ptr64(ptr &u8, n int) u64 {
	if n == 0 {
		return u64(14695981039346656037)
	}
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(n)
	mut i := 0
	for i + 8 <= n {
		mut w := u64(0)
		unsafe {
			C.memcpy(&w, ptr + i, 8)
		}
		h = mem.hash_u64(h ^ w)
		i += 8
	}
	if i < n {
		mut tail := u64(0)
		unsafe {
			C.memcpy(&tail, ptr + i, n - i)
		}
		h = mem.hash_u64(h ^ tail)
	}
	return h
}

@[direct_array_access; inline]
fn hash_stem_str64(s string) u64 {
	return hash_str64(s) | u64(1)
}

@[direct_array_access; inline]
fn (mut t WildcardStemTable) find_or_insert(h u64, stem string, wildcard_files &[]string, case_sensitive bool, new_val u64) (u64, int) {
	if t.len >= t.grow {
		t.rehash(t.slots.len * 2)
	}
	mut idx := u32(h) & t.mask
	for {
		s := t.slots[idx]
		if s.hash == 0 {
			t.slots[idx] = WildcardStemSlot{
				hash: h
				val:  new_val
			}
			t.len++
			return 0, int(idx)
		}
		if s.hash == h {
			old_idx := int(s.val >> 8) - 1
			old_file := unsafe { (*wildcard_files)[old_idx] }
			_, old_ext_len := classify_ts_js_ext(old_file)
			if old_ext_len > 0 {
				old_stem_len := old_file.len - old_ext_len
				if case_sensitive {
					if old_stem_len == stem.len
						&& unsafe { mem.mem_eq_simd(old_file.str, stem.str, stem.len) } {
						return s.val, int(idx)
					}
				} else {
					old_canon := fs.get_canonical_file_name(old_file[..old_stem_len], false)
					if old_canon.len == stem.len
						&& unsafe { mem.mem_eq_simd(old_canon.str, stem.str, stem.len) } {
						return s.val, int(idx)
					}
				}
			}
		}
		idx = (idx + 1) & t.mask
	}
	return 0, 0
}

@[noinline]
fn resolve_wildcard_stem_collision_tbl(file string, slot_idx int, prev u64, groups [][]string, case_sensitive bool, literal_map &map[string]string, mut stem_tbl WildcardStemTable, mut wildcard_map map[string]string, mut wildcard_idx map[string]int, mut wildcard_files []string, mut had_tombstone &bool, gbit u64) {
	if (prev & 0x40) == 0 {
		old_idx := int(prev >> 8) - 1
		old_file := wildcard_files[old_idx]
		old_key := if case_sensitive {
			old_file
		} else {
			fs.get_canonical_file_name(old_file, false)
		}
		wildcard_map[old_key] = old_file
		wildcard_idx[old_key] = old_idx
		stem_tbl.slots[slot_idx].val = prev | 0x40
	}
	key := if case_sensitive { file } else { fs.get_canonical_file_name(file, false) }
	if has_file_with_higher_priority_extension(file, groups, literal_map, &wildcard_map,
		case_sensitive) {
		return
	}
	remove_lower_priority_wildcard_files(file, mut wildcard_map, mut wildcard_idx, mut
		wildcard_files, mut had_tombstone, groups, case_sensitive)
	if key !in wildcard_map {
		new_idx := wildcard_files.len
		wildcard_map[key] = file
		wildcard_idx[key] = new_idx
		wildcard_files << file
		// Point the stem slot at the surviving file so later same-stem entries never see a tombstone.
		stem_tbl.slots[slot_idx].val = (u64(new_idx + 1) << 8) | (stem_tbl.slots[slot_idx].val & 0x7f) | gbit
	}
}

@[noinline]
fn collect_wildcard_root_files(specs &ConfigFileSpecs, base_path string, opts &CompilerOptions, host fs.VFS, entries_hook DirEntriesHook, case_sensitive bool, literal_map &map[string]string, mut wildcard_map map[string]string, mut wildcard_idx map[string]int, mut json_map map[string]string, mut json_order []string) ([]string, bool) {
	allow_js := opts.get_allow_js()
	mt := get_module_static_tables()
	groups := if allow_js { mt.ts_js_ext_groups } else { mt.ts_ext_groups }
	all_exts := get_flat_supported_extensions(allow_js, opts.get_resolve_json_module())
	matched := read_directory_ex(host, base_path, base_path, all_exts, specs.validated_exclude_specs,
		specs.validated_include_specs, unlimited_depth, !opts.single_threaded.is_true(),
		entries_hook)
	mut wildcard_files := []string{cap: matched.len}
	mut had_tombstone := false
	json_matcher := build_wildcard_json_matcher(specs, base_path, case_sensitive)

	has_literals := literal_map.len > 0
	if has_literals {
		collect_wildcard_with_literals(matched, json_matcher, groups, case_sensitive, literal_map, mut
			wildcard_map, mut wildcard_idx, mut wildcard_files, mut &had_tombstone, mut
			json_map, mut json_order)
	} else {
		mut stem_tbl := new_wildcard_stem_table(matched.len)
		defer {
			$if !gcboehm ? {
				mem.free_unmanaged_array(mut stem_tbl.slots)
			}
		}
		mut last_dir_ptr := unsafe { &u8(nil) }
		mut last_dir_len := 0
		mut last_dir_h := u64(0)
		for file in matched {
			ext_group, ext_len := classify_ts_js_ext(file)
			if ext_group >= 0 {
				stem_len := file.len - ext_len
				mut stem_src := ''
				mut h := u64(0)
				if case_sensitive {
					stem_src = unsafe {
						string{
							str:    file.str
							len:    stem_len
							is_lit: 1
						}
					}
					mut slash := -1
					for si := stem_len - 1; si >= 0; si-- {
						if unsafe { file.str[si] } == `/` {
							slash = si
							break
						}
					}
					dir_len := slash + 1
					if dir_len == last_dir_len && dir_len > 0
						&& unsafe { mem.mem_eq_simd(file.str, last_dir_ptr, dir_len) } {
						h = last_dir_h
					} else {
						h = if dir_len > 0 {
							hash_ptr64(file.str, dir_len)
						} else {
							u64(14695981039346656037)
						}
						last_dir_ptr = file.str
						last_dir_len = dir_len
						last_dir_h = h
					}
					base_h := hash_ptr64(unsafe { file.str + dir_len }, stem_len - dir_len)
					h = mem.hash_u64(h ^ base_h) | u64(1)
				} else {
					stem_src = fs.get_canonical_file_name(file[..stem_len], false)
					h = hash_stem_str64(stem_src)
				}
				gbit := u64(1) << u64(ext_group)
				prev, slot_idx := stem_tbl.find_or_insert(h, stem_src, &wildcard_files,
					case_sensitive, (u64(wildcard_files.len + 1) << 8) | gbit)
				if prev == 0 {
					wildcard_files << file
					continue
				}
				resolve_wildcard_stem_collision_tbl(file, slot_idx, prev, groups, case_sensitive,
					literal_map, mut stem_tbl, mut wildcard_map, mut wildcard_idx, mut
					wildcard_files, mut &had_tombstone, gbit)
				continue
			}
			key := if case_sensitive {
				file
			} else {
				fs.get_canonical_file_name(file, false)
			}
			if fs.file_extension_is(file, fs.ext_json) {
				if jm := json_matcher {
					if jm.match_string(file) && key !in literal_map && key !in json_map {
						json_map[key] = file
						json_order << key
					}
				}
			}
		}
	}
	unsafe {
		(&array(voidptr(&matched))).free()
	}
	return wildcard_files, had_tombstone
}

@[noinline]
fn build_combined_root_file_list(literal_map &map[string]string, mut literal_order []string, mut wildcard_files []string, json_map &map[string]string, mut json_order []string) ([]string, int) {
	mut result := []string{cap: literal_order.len + wildcard_files.len + json_order.len}
	for k in literal_order {
		result << literal_map[k]
	}
	for w in wildcard_files {
		if w != '' {
			result << w
		}
	}
	for k in json_order {
		result << json_map[k]
	}
	n_literals := literal_order.len
	unsafe {
		(&array(voidptr(&literal_order))).free()
		(&array(voidptr(&wildcard_files))).free()
		(&array(voidptr(&json_order))).free()
	}
	return result, n_literals
}

@[noinline]
fn get_file_names_from_config_specs(specs &ConfigFileSpecs, base_path_in string, opts &CompilerOptions, host fs.VFS, entries_hook DirEntriesHook) ([]string, int) {
	base_path := fs.normalize_path(base_path_in)
	case_sensitive := host.use_case_sensitive_file_names()
	literal_map, mut literal_order := collect_literal_root_files(specs.validated_files_spec,
		base_path, case_sensitive)

	mut wildcard_map := map[string]string{}
	mut wildcard_idx := map[string]int{}
	mut wildcard_files := []string{}
	mut had_tombstone := false
	mut json_map := map[string]string{}
	mut json_order := []string{}

	if specs.validated_include_specs.len > 0 {
		wildcard_files, had_tombstone = collect_wildcard_root_files(specs, base_path, opts,
			host, entries_hook, case_sensitive, &literal_map, mut wildcard_map, mut wildcard_idx, mut
			json_map, mut json_order)
	}

	if literal_order.len == 0 && json_order.len == 0 && !had_tombstone {
		return wildcard_files, 0
	}
	return build_combined_root_file_list(&literal_map, mut literal_order, mut wildcard_files,
		&json_map, mut json_order)
}

@[noinline]
pub fn get_wildcard_directories(include []string, exclude []string, cmp_opts fs.ComparePathsOptions) map[string]bool {
	mut dirs := map[string]bool{}
	if include.len == 0 {
		return dirs
	}
	exclude_matcher := new_spec_matcher(exclude, cmp_opts.current_directory, .exclude,
		cmp_opts.use_case_sensitive_file_names)
	mut key_to_path := map[string]string{}
	mut recursive_keys := []string{}

	for file in include {
		spec := fs.normalize_path(fs.combine_paths(cmp_opts.current_directory, file))
		if em := exclude_matcher {
			if em.match_string(spec) {
				continue
			}
		}
		mut matched_path := ''
		mut recursive := false
		mut found := false

		mut first_w := -1
		for i in 0 .. spec.len {
			if spec[i] == `*` || spec[i] == `?` {
				first_w = i
				break
			}
		}
		if first_w >= 0 {
			last_sep_before := spec[..first_w].last_index('/') or { -1 }
			if last_sep_before >= 0 {
				matched_path = spec[..last_sep_before]
				last_sep := spec.last_index('/') or { -1 }
				recursive = first_w < last_sep
				found = true
			}
		} else if last_sep := spec.last_index('/') {
			last_seg := spec[last_sep + 1..]
			if is_implicit_glob(last_seg) {
				matched_path = fs.remove_trailing_directory_separator(spec)
				recursive = true
				found = true
			}
		}
		if found {
			key := fs.get_canonical_file_name(matched_path, cmp_opts.use_case_sensitive_file_names)
			existing_path := key_to_path[key] or { '' }
			existing_rec := if existing_path != '' { dirs[existing_path] } else { false }
			if existing_path == '' || (!existing_rec && recursive) {
				use_path := if existing_path != '' { existing_path } else { matched_path }
				dirs[use_path] = recursive
				if existing_path == '' {
					key_to_path[key] = matched_path
				}
				if recursive && key !in recursive_keys {
					recursive_keys << key
				}
			}
		}
		// Prune subpaths under recursive parents
		if dirs.len > 1 && recursive_keys.len > 0 {
			mut to_delete := []string{}
			for p, _ in dirs {
				k := fs.get_canonical_file_name(p, cmp_opts.use_case_sensitive_file_names)
				for rk in recursive_keys {
					if k != rk && fs.contains_path(rk, k, cmp_opts) {
						to_delete << p
						break
					}
				}
			}
			for d in to_delete {
				dirs.delete(d)
			}
		}
	}
	return dirs
}
