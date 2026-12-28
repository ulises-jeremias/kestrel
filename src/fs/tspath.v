module fs

import math.bits
import mem

pub const directory_separator = `/`
pub const url_scheme_separator = '://'

pub const ext_ts = '.ts'
pub const ext_tsx = '.tsx'
pub const ext_dts = '.d.ts'
pub const ext_js = '.js'
pub const ext_jsx = '.jsx'
pub const ext_json = '.json'
pub const ext_tsbuildinfo = '.tsbuildinfo'
pub const ext_mjs = '.mjs'
pub const ext_mts = '.mts'
pub const ext_dmts = '.d.mts'
pub const ext_cjs = '.cjs'
pub const ext_cts = '.cts'
pub const ext_dcts = '.d.cts'

pub const supported_declaration_extensions = [ext_dts, ext_dcts, ext_dmts]
pub const supported_ts_implementation_extensions = [ext_ts, ext_tsx, ext_mts, ext_cts]
pub const supported_ts_extensions_flat = [ext_ts, ext_tsx, ext_dts, ext_cts, ext_dcts, ext_mts,
	ext_dmts]
pub const supported_js_extensions_flat = [ext_js, ext_jsx, ext_mjs, ext_cjs]
pub const extensions_to_remove = [ext_dts, ext_dmts, ext_dcts, ext_mjs, ext_mts, ext_cjs, ext_cts,
	ext_ts, ext_js, ext_tsx, ext_jsx, ext_json]

pub struct ComparePathsOptions {
pub:
	use_case_sensitive_file_names bool = true
	current_directory             string
}

@[inline]
fn is_any_dir_sep(c u8) bool {
	return c == `/` || c == `\\`
}

@[inline]
pub fn is_volume_char(c u8) bool {
	return (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`)
}

@[direct_array_access; inline]
pub fn normalize_slashes(path string) string {
	if path.len >= 16 {
		if mem.find_byte_str_simd(path, 0, `\\`) >= 0 {
			return path.replace('\\', '/')
		}
		return path
	}
	for i in 0 .. path.len {
		if path[i] == `\\` {
			return path.replace('\\', '/')
		}
	}
	return path
}

fn get_file_url_volume_separator_end(url string, start int) int {
	if url.len <= start {
		return -1
	}
	ch0 := url[start]
	if ch0 == `:` {
		return start + 1
	}
	if ch0 == `%` && url.len > start + 2 && url[start + 1] == `3` {
		ch2 := url[start + 2]
		if ch2 == `a` || ch2 == `A` {
			return start + 3
		}
	}
	return -1
}

pub fn get_encoded_root_length(path string) int {
	ln := path.len
	if ln == 0 {
		return 0
	}
	ch0 := path[0]
	if ch0 == `.` {
		return 0
	}

	// POSIX or UNC
	if ch0 == `/` || ch0 == `\\` {
		if ln == 1 || path[1] != ch0 {
			return 1
		}
		offset := 2
		mut p1 := -1
		for i in offset .. ln {
			if path[i] == ch0 {
				p1 = i - offset
				break
			}
		}
		if p1 < 0 {
			return ln
		}
		return p1 + offset + 1
	}

	// DOS
	if is_volume_char(ch0) && ln > 1 && path[1] == `:` {
		if ln == 2 {
			return 2
		}
		ch2 := path[2]
		if ch2 == `/` || ch2 == `\\` {
			return 3
		}
	}

	// Untitled dynamic path: "^/"
	if ch0 == `^` && ln > 1 && path[1] == `/` {
		return 2
	}

	// URL: a scheme cannot contain '/', so stop immediately if '/' precedes ':'.
	mut has_colon := false
	for i in 0 .. ln {
		c := path[i]
		if c == `/` || c == `\\` {
			break
		}
		if c == `:` {
			has_colon = true
			break
		}
	}
	if has_colon {
		if scheme_end := path.index(url_scheme_separator) {
			authority_start := scheme_end + url_scheme_separator.len
			if authority_len := path[authority_start..].index('/') {
				authority_end := authority_start + authority_len
				scheme := path[..scheme_end]
				authority := path[authority_start..authority_end]
				if scheme == 'file' && (authority == '' || authority == 'localhost')
					&& path.len > authority_end + 2 && is_volume_char(path[authority_end + 1]) {
					vol_end := get_file_url_volume_separator_end(path, authority_end + 2)
					if vol_end != -1 {
						if vol_end == path.len {
							return ~vol_end
						}
						if path[vol_end] == `/` {
							return ~(vol_end + 1)
						}
					}
				}
				return ~(authority_end + 1)
			}
			return ~ln
		}
	}

	return 0
}

pub fn get_root_length(path string) int {
	encoded := get_encoded_root_length(path)
	return if encoded < 0 { ~encoded } else { encoded }
}

pub fn is_url(path string) bool {
	return get_encoded_root_length(path) < 0
}

pub fn is_rooted_disk_path(path string) bool {
	return get_encoded_root_length(path) > 0
}

pub fn is_disk_path_root(path string) bool {
	rl := get_encoded_root_length(path)
	return rl > 0 && rl == path.len
}

pub fn is_dynamic_file_name(file_name string) bool {
	return file_name.starts_with('^/')
}

pub fn path_is_absolute(path string) bool {
	return get_encoded_root_length(path) != 0
}

pub fn path_is_relative(path string) bool {
	if path == '.' || path == '..' {
		return true
	}
	if path.len >= 2 && path[0] == `.` && (path[1] == `/` || path[1] == `\\`) {
		return true
	}
	if path.len >= 3 && path[0] == `.` && path[1] == `.` && (path[2] == `/` || path[2] == `\\`) {
		return true
	}
	return false
}

@[direct_array_access; inline]
pub fn has_trailing_directory_separator(path string) bool {
	return path.len > 0 && is_any_dir_sep(path[path.len - 1])
}

@[direct_array_access; inline]
pub fn remove_trailing_directory_separator(path string) string {
	if has_trailing_directory_separator(path) {
		return path[..path.len - 1]
	}
	return path
}

@[direct_array_access]
pub fn remove_trailing_directory_separators(path string) string {
	mut p := path
	for has_trailing_directory_separator(p) {
		p = p[..p.len - 1]
	}
	return p
}

@[direct_array_access; inline]
pub fn ensure_trailing_directory_separator(path string) string {
	if !has_trailing_directory_separator(path) {
		return path + '/'
	}
	return path
}

@[direct_array_access; inline]
fn is_clean_relative_join(s string) bool {
	if s.len == 0 {
		return false
	}
	c0 := s[0]
	if c0 == `/` || c0 == `\\` || c0 == `^` {
		return false
	}
	if s.len > 1 && is_volume_char(c0) && s[1] == `:` {
		return false
	}
	mut before_slash := true
	for i in 0 .. s.len {
		c := s[i]
		if c == `\\` {
			return false
		}
		if c == `/` {
			before_slash = false
		} else if before_slash && c == `:` {
			return false
		}
	}
	return true
}

// combine_path2 joins two path segments without varargs allocation.
@[direct_array_access]
pub fn combine_path2(first_path string, second_path string) string {
	if second_path.len == 0 {
		return normalize_slashes(first_path)
	}
	if first_path.len > 0 && first_path[0] == `/` && is_clean_relative_join(second_path)
		&& (first_path.len < 16 || mem.find_byte_str_simd(first_path, 0, `\\`) < 0)
		&& (first_path.len >= 16 || !first_path.contains('\\')) {
		if first_path[first_path.len - 1] == `/` {
			return first_path + second_path
		}
		return first_path + '/' + second_path
	}
	tp := normalize_slashes(second_path)
	if first_path.len == 0 || get_root_length(tp) != 0 {
		return tp
	}
	res := normalize_slashes(first_path)
	if !has_trailing_directory_separator(res) {
		return res + '/' + tp
	}
	return res + tp
}

@[direct_array_access]
pub fn combine_paths(first_path string, paths ...string) string {
	mut res := normalize_slashes(first_path)
	for trailing in paths {
		if trailing.len == 0 {
			continue
		}
		tp := normalize_slashes(trailing)
		if res.len == 0 || get_root_length(tp) != 0 {
			res = tp
		} else {
			if !has_trailing_directory_separator(res) {
				res += '/' + tp
			} else {
				res += tp
			}
		}
	}
	return res
}

@[direct_array_access; inline]
fn tspath_last_index_u8(s string, b u8) int {
	for i := s.len - 1; i >= 0; i-- {
		if s[i] == b {
			return i
		}
	}
	return -1
}

@[direct_array_access; inline]
fn tspath_has_slash_dot_slash(p string) bool {
	if p.len < 3 {
		return false
	}
	for i := 0; i + 2 < p.len; i++ {
		if p[i] == `/` && p[i + 1] == `.` && p[i + 2] == `/` {
			return true
		}
	}
	return false
}

@[direct_array_access]
pub fn get_directory_path(path string) string {
	p := normalize_slashes(path)
	if p.len > 1 && p[0] == `/` && p[1] != `/` && p[p.len - 1] != `/` {
		last_slash := tspath_last_index_u8(p, `/`)
		return if last_slash <= 0 { p[..1] } else { p[..last_slash] }
	}
	rl := get_root_length(p)
	if rl == p.len {
		return p
	}
	trimmed := remove_trailing_directory_separator(p)
	last_slash := tspath_last_index_u8(trimmed, `/`)
	cut := if rl > last_slash { rl } else { last_slash }
	return trimmed[..cut]
}

@[direct_array_access]
pub fn get_base_file_name(path string) string {
	p := normalize_slashes(path)
	if p.len > 1 && p[0] == `/` && p[1] != `/` && p[p.len - 1] != `/` {
		last_slash := tspath_last_index_u8(p, `/`)
		return p[last_slash + 1..]
	}
	rl := get_root_length(p)
	if rl == p.len {
		return ''
	}
	trimmed := remove_trailing_directory_separator(p)
	last_slash := tspath_last_index_u8(trimmed, `/`)
	start := if rl > last_slash + 1 { rl } else { last_slash + 1 }
	return trimmed[start..]
}

@[direct_array_access]
fn has_relative_path_segment(p string) bool {
	n := p.len
	if n == 0 {
		return false
	}
	if p == '.' || p == '..' {
		return true
	}
	if p[0] == `.` {
		if n >= 2 && p[1] == `/` {
			return true
		}
		if n >= 3 && p[1] == `.` && p[2] == `/` {
			return true
		}
	}
	if p[n - 1] == `.` {
		if n >= 2 && p[n - 2] == `/` {
			return true
		}
		if n >= 3 && p[n - 2] == `.` && p[n - 3] == `/` {
			return true
		}
	}
	// Only //, /./ and /../ remain. Compare adjacent bytes, including
	// the pair straddling each vector boundary. Dotfiles are ordinary names.
	mut i := 0
	if n >= 17 {
		slash := mem.splat_u8x16_fast(`/`)
		dot := mem.splat_u8x16_fast(`.`)
		for {
			left := mem.load_u8x16_ptr(unsafe { p.str + i })
			right := mem.load_u8x16_ptr(unsafe { p.str + i + 1 })
			mut mask := left.eq(slash).and(right.eq(slash).or(right.eq(dot))).bitmask()
			for mask != 0 {
				if relative_segment_after_slash(p, i + bits.trailing_zeros_16(mask)) {
					return true
				}
				mask &= mask - 1
			}
			if i == n - 17 {
				return false
			}
			// Overlap the final block to keep both loads inside the string.
			i = if i + 16 < n - 17 { i + 16 } else { n - 17 }
		}
	}
	for i + 1 < n {
		if p[i] == `/` && relative_segment_after_slash(p, i) {
			return true
		}
		i++
	}
	return false
}

@[direct_array_access; inline]
fn relative_segment_after_slash(p string, i int) bool {
	if p[i + 1] != `.` {
		return p[i + 1] == `/`
	}
	return (p.len - i >= 3 && p[i + 2] == `/`)
		|| (p.len - i >= 4 && p[i + 2] == `.` && p[i + 3] == `/`)
}

@[direct_array_access]
fn simple_normalize_path(path string) (string, bool) {
	if !has_relative_path_segment(path) {
		return path, true
	}
	has_sds := tspath_has_slash_dot_slash(path)
	if !has_sds && !path.starts_with('./') {
		return '', false
	}
	simplified := if has_sds { path.replace('/./', '/') } else { path }
	trimmed := if simplified.starts_with('./') { simplified[2..] } else { simplified }
	if trimmed != path && !has_relative_path_segment(trimmed)
		&& !(trimmed != simplified && trimmed.starts_with('/')) {
		return trimmed, true
	}
	return '', false
}

fn reduce_path_components(components []string) []string {
	if components.len == 0 {
		return []string{}
	}
	mut reduced := [components[0]]
	for i in 1 .. components.len {
		comp := components[i]
		if comp == '' || comp == '.' {
			continue
		}
		if comp == '..' {
			if reduced.len > 1 {
				if reduced[reduced.len - 1] != '..' {
					reduced.pop()
					continue
				}
			} else if reduced[0] != '' {
				continue
			}
		}
		reduced << comp
	}
	return reduced
}

pub fn get_path_components(path string, current_directory string) []string {
	combined := combine_paths(current_directory, path)
	rl := get_root_length(combined)
	root := combined[..rl]
	mut rest := combined[rl..].split('/')
	if rest.len > 0 && rest[rest.len - 1] == '' {
		rest.pop()
	}
	mut out := []string{cap: 1 + rest.len}
	out << root
	for r in rest {
		out << r
	}
	return out
}

pub fn get_path_from_path_components(components []string) string {
	if components.len == 0 {
		return ''
	}
	mut root := components[0]
	if root != '' {
		root = ensure_trailing_directory_separator(root)
	}
	if components.len == 1 {
		return root
	}
	return root + components[1..].join('/')
}

pub fn get_normalized_path_components(path string, current_directory string) []string {
	return reduce_path_components(get_path_components(path, current_directory))
}

// fast_reduce_abs_posix_path reduces `/a/b/../c/./d` in one stack pass without
// allocating intermediate []string slices from split('/') / join('/').
@[direct_array_access]
fn fast_reduce_abs_posix_path(p string, keep_trailing_slash bool) (string, bool) {
	if p.len == 0 || p[0] != `/` || (p.len > 1 && p[1] == `/`) {
		return '', false
	}
	mut seg_starts := [128]int{}
	mut seg_lens := [128]int{}
	mut depth := 0
	mut i := 1
	n := p.len
	for i < n {
		for i < n && p[i] == `/` {
			i++
		}
		if i >= n {
			break
		}
		start := i
		for i < n && p[i] != `/` {
			i++
		}
		slen := i - start
		if slen == 1 && p[start] == `.` {
			continue
		}
		if slen == 2 && p[start] == `.` && p[start + 1] == `.` {
			if depth > 0 {
				depth--
			}
			continue
		}
		if depth >= 128 {
			return '', false
		}
		seg_starts[depth] = start
		seg_lens[depth] = slen
		depth++
	}
	if depth == 0 {
		return '/', true
	}
	mut out_len := 1 // leading '/'
	for k in 0 .. depth {
		if k > 0 {
			out_len++
		}
		out_len += seg_lens[k]
	}
	if keep_trailing_slash {
		out_len++
	}
	mut buf := []u8{len: out_len}
	buf[0] = `/`
	mut pos := 1
	for k in 0 .. depth {
		if k > 0 {
			buf[pos] = `/`
			pos++
		}
		slen := seg_lens[k]
		unsafe {
			C.memcpy(&buf[pos], &p.str[seg_starts[k]], slen)
		}
		pos += slen
	}
	if keep_trailing_slash {
		buf[pos] = `/`
	}
	return buf.bytestr(), true
}

pub fn get_normalized_absolute_path(file_name string, current_directory string) string {
	rl0 := get_root_length(file_name)
	combined := if rl0 == 0 && current_directory != '' {
		combine_path2(current_directory, file_name)
	} else {
		normalize_slashes(file_name)
	}
	rl := get_root_length(combined)
	simple, ok := simple_normalize_path(combined)
	if ok {
		if simple.len > rl {
			return remove_trailing_directory_separator(simple)
		}
		if simple.len == rl && rl != 0 {
			return ensure_trailing_directory_separator(simple)
		}
		return simple
	}
	if rl == 1 {
		reduced, fast_ok := fast_reduce_abs_posix_path(combined, false)
		if fast_ok {
			return reduced
		}
	}
	comps := get_normalized_path_components(combined, '')
	res := get_path_from_path_components(comps)
	if res.len > rl {
		return remove_trailing_directory_separators(res)
	}
	if res.len == rl && rl != 0 {
		return ensure_trailing_directory_separator(res)
	}
	return res
}

pub fn normalize_path(path string) string {
	p := normalize_slashes(path)
	simple, ok := simple_normalize_path(p)
	if ok {
		return simple
	}
	if p.len >= 1 && p[0] == `/` && (p.len == 1 || p[1] != `/`) {
		reduced, fast_ok := fast_reduce_abs_posix_path(p, has_trailing_directory_separator(p))
		if fast_ok {
			return reduced
		}
	}
	mut norm := get_normalized_absolute_path(p, '')
	if norm != '' && has_trailing_directory_separator(p) {
		norm = ensure_trailing_directory_separator(norm)
	}
	return norm
}

pub fn resolve_path(path string, paths ...string) string {
	combined := if paths.len > 0 {
		combine_paths(path, ...paths)
	} else {
		normalize_slashes(path)
	}
	return normalize_path(combined)
}

pub fn to_file_name_lower_case(file_name string) string {
	mut ascii := true
	mut needs_lower := false
	for i in 0 .. file_name.len {
		c := file_name[i]
		if c >= 0x80 {
			ascii = false
			break
		}
		if c >= `A` && c <= `Z` {
			needs_lower = true
		}
	}
	if ascii {
		if !needs_lower {
			return file_name
		}
		mut b := []u8{len: file_name.len}
		for i in 0 .. file_name.len {
			mut c := file_name[i]
			if c >= `A` && c <= `Z` {
				c += `a` - `A`
			}
			b[i] = c
		}
		return b.bytestr()
	}
	// Non-ASCII: preserve U+0130 (Latin Capital Letter I With Dot Above) per TS7
	mut out := []u8{cap: file_name.len}
	mut i := 0
	for i < file_name.len {
		b0 := file_name[i]
		if b0 < 0x80 {
			mut c := b0
			if c >= `A` && c <= `Z` {
				c += `a` - `A`
			}
			out << c
			i++
			continue
		}
		// U+0130 in UTF-8 is 0xC4 0xB0
		if b0 == 0xc4 && i + 1 < file_name.len && file_name[i + 1] == 0xb0 {
			out << b0
			out << 0xb0
			i += 2
			continue
		}
		// Fallback to rune lowercasing via V string slice
		mut char_len := 1
		if (b0 & 0xe0) == 0xc0 {
			char_len = 2
		} else if (b0 & 0xf0) == 0xe0 {
			char_len = 3
		} else if (b0 & 0xf8) == 0xf0 {
			char_len = 4
		}
		end := if i + char_len <= file_name.len { i + char_len } else { file_name.len }
		lowered := file_name[i..end].to_lower()
		for k in 0 .. lowered.len {
			out << lowered[k]
		}
		i = end
	}
	return out.bytestr()
}

@[inline]
pub fn get_canonical_file_name(file_name string, use_case_sensitive bool) string {
	if use_case_sensitive {
		return file_name
	}
	return to_file_name_lower_case(file_name)
}

pub fn to_path(file_name string, base_path string, use_case_sensitive bool) string {
	non_canon := if is_rooted_disk_path(file_name) {
		normalize_path(file_name)
	} else {
		get_normalized_absolute_path(file_name, base_path)
	}
	return get_canonical_file_name(non_canon, use_case_sensitive)
}

@[inline]
pub fn file_extension_is(path string, ext string) bool {
	return path.len > ext.len && path.ends_with(ext)
}

@[inline]
pub fn file_extension_is_one_of(path string, extensions []string) bool {
	for ext in extensions {
		if file_extension_is(path, ext) {
			return true
		}
	}
	return false
}

pub fn get_declaration_file_extension(file_name string) string {
	base := get_base_file_name(file_name)
	for ext in supported_declaration_extensions {
		if base.ends_with(ext) {
			return ext
		}
	}
	if base.ends_with(ext_ts) {
		if idx := base.index('.d.') {
			return base[idx..]
		}
	}
	return ''
}

pub fn is_declaration_file_name(file_name string) bool {
	return get_declaration_file_extension(file_name) != ''
}

pub fn has_ts_file_extension(path string) bool {
	return file_extension_is_one_of(path, supported_ts_extensions_flat)
}

pub fn has_implementation_ts_file_extension(path string) bool {
	return file_extension_is_one_of(path, supported_ts_implementation_extensions)
		&& !is_declaration_file_name(path)
}

pub fn has_js_file_extension(path string) bool {
	return file_extension_is_one_of(path, supported_js_extensions_flat)
}

pub fn has_json_file_extension(path string) bool {
	return file_extension_is(path, ext_json)
}

@[direct_array_access]
pub fn extension(path string) string {
	base := get_base_file_name(path)
	idx := tspath_last_index_u8(base, `.`)
	if idx >= 0 {
		return base[idx..]
	}
	return ''
}

@[direct_array_access]
pub fn try_get_extension_from_path(p string) string {
	if p.len < 4 {
		return ''
	}
	last := p[p.len - 1]
	if last != `s` && last != `x` && last != `n` {
		return ''
	}
	for ext in extensions_to_remove {
		if file_extension_is(p, ext) {
			return ext
		}
	}
	return ''
}

@[direct_array_access]
pub fn remove_file_extension(path string) string {
	if path.len < 3 {
		return path
	}
	last := path[path.len - 1]
	if last != `s` && last != `x` && last != `n` {
		return path
	}
	for ext in extensions_to_remove {
		if path.ends_with(ext) {
			return path[..path.len - ext.len]
		}
	}
	return path
}

pub fn remove_any_file_extension(path string) string {
	without := remove_file_extension(path)
	if without != path {
		return without
	}
	ext := extension(remove_trailing_directory_separator(path))
	if ext != '' {
		return path[..path.len - ext.len]
	}
	return path
}

pub fn change_extension(path string, new_ext string) string {
	ext := try_get_extension_from_path(remove_trailing_directory_separator(path))
	if ext == '' {
		return path
	}
	stem := path[..path.len - ext.len]
	if new_ext == '' {
		return stem
	}
	if new_ext.starts_with('.') {
		return stem + new_ext
	}
	return stem + '.' + new_ext
}

pub fn change_full_extension(path string, new_ext string) string {
	decl_ext := get_declaration_file_extension(path)
	if decl_ext != '' {
		ext := if new_ext.starts_with('.') { new_ext } else { '.' + new_ext }
		return path[..path.len - decl_ext.len] + ext
	}
	return change_extension(path, new_ext)
}

pub fn get_declaration_emit_extension_for_path(path string) string {
	if file_extension_is(path, ext_mjs) || file_extension_is(path, ext_mts) {
		return ext_dmts
	}
	if file_extension_is(path, ext_cjs) || file_extension_is(path, ext_cts) {
		return ext_dcts
	}
	if file_extension_is(path, ext_ts) || file_extension_is(path, ext_tsx)
		|| file_extension_is(path, ext_js) || file_extension_is(path, ext_jsx) {
		return ext_dts
	}
	ext := extension(remove_trailing_directory_separator(path))
	if ext != '' {
		return '.d' + ext + '.ts'
	}
	return ext_dts
}

@[direct_array_access]
fn compare_strings_case_sensitivity(a string, b string, case_sensitive bool) int {
	if case_sensitive {
		if a < b {
			return -1
		}
		if a > b {
			return 1
		}
		return 0
	}
	min_len := if a.len < b.len { a.len } else { b.len }
	for i in 0 .. min_len {
		mut ca := a[i]
		mut cb := b[i]
		if _unlikely_(ca >= 0x80 || cb >= 0x80) {
			la := to_file_name_lower_case(a)
			lb := to_file_name_lower_case(b)
			if la < lb {
				return -1
			}
			if la > lb {
				return 1
			}
			return 0
		}
		if ca >= `A` && ca <= `Z` {
			ca += `a` - `A`
		}
		if cb >= `A` && cb <= `Z` {
			cb += `a` - `A`
		}
		if ca < cb {
			return -1
		}
		if ca > cb {
			return 1
		}
	}
	if a.len < b.len {
		return -1
	}
	if a.len > b.len {
		return 1
	}
	return 0
}

@[direct_array_access]
pub fn compare_paths(a_in string, b_in string, opts ComparePathsOptions) int {
	if opts.current_directory == '' && a_in == b_in {
		return 0
	}
	a := if opts.current_directory == '' {
		normalize_slashes(a_in)
	} else {
		combine_paths(opts.current_directory, a_in)
	}
	b := if opts.current_directory == '' {
		normalize_slashes(b_in)
	} else {
		combine_paths(opts.current_directory, b_in)
	}
	if a == b {
		return 0
	}
	if a == '' {
		return -1
	}
	if b == '' {
		return 1
	}
	a_rl := get_root_length(a)
	b_rl := get_root_length(b)
	a_root := a[..a_rl]
	b_root := b[..b_rl]
	root_cmp := compare_strings_case_sensitivity(a_root, b_root, false)
	if root_cmp != 0 {
		return root_cmp
	}
	a_rest := a[a_rl..]
	b_rest := b[b_rl..]
	if !has_relative_path_segment(a_rest) && !has_relative_path_segment(b_rest) {
		return compare_strings_case_sensitivity(a_rest, b_rest, opts.use_case_sensitive_file_names)
	}
	ac := reduce_path_components(get_path_components(a, ''))
	bc := reduce_path_components(get_path_components(b, ''))
	shared := if ac.len < bc.len { ac.len } else { bc.len }
	for i in 1 .. shared {
		cmp_val := compare_strings_case_sensitivity(ac[i], bc[i], opts.use_case_sensitive_file_names)
		if cmp_val != 0 {
			return cmp_val
		}
	}
	if ac.len < bc.len {
		return -1
	}
	if ac.len > bc.len {
		return 1
	}
	return 0
}

@[direct_array_access]
pub fn contains_path(parent_in string, child_in string, opts ComparePathsOptions) bool {
	if parent_in == '' || child_in == '' {
		return false
	}
	parent := if opts.current_directory == '' {
		normalize_slashes(parent_in)
	} else {
		combine_paths(opts.current_directory, parent_in)
	}
	child := if opts.current_directory == '' {
		normalize_slashes(child_in)
	} else {
		combine_paths(opts.current_directory, child_in)
	}
	if parent == '' || child == '' {
		return false
	}
	if parent == child {
		return true
	}
	p_rl := get_root_length(parent)
	c_rl := get_root_length(child)
	p_trimmed := if parent.len > p_rl {
		remove_trailing_directory_separator(parent)
	} else {
		parent
	}
	c_trimmed := if child.len > c_rl { remove_trailing_directory_separator(child) } else { child }
	p_rest := p_trimmed[p_rl..]
	c_rest := c_trimmed[c_rl..]
	if !has_relative_path_segment(p_rest) && !has_relative_path_segment(c_rest) {
		if compare_strings_case_sensitivity(parent[..p_rl], child[..c_rl], false) != 0 {
			return false
		}
		if c_rest.len < p_rest.len {
			return false
		}
		if c_rest.len == p_rest.len {
			return compare_strings_case_sensitivity(p_rest, c_rest, opts.use_case_sensitive_file_names) == 0
		}
		if p_rest.len == 0 {
			return true
		}
		return c_rest[p_rest.len] == `/`
			&& compare_strings_case_sensitivity(p_rest, c_rest[..p_rest.len], opts.use_case_sensitive_file_names) == 0
	}
	pc := reduce_path_components(get_path_components(parent, ''))
	cc := reduce_path_components(get_path_components(child, ''))
	if cc.len < pc.len {
		return false
	}
	for i in 0 .. pc.len {
		cs := if i == 0 { false } else { opts.use_case_sensitive_file_names }
		if compare_strings_case_sensitivity(pc[i], cc[i], cs) != 0 {
			return false
		}
	}
	return true
}

@[direct_array_access]
pub fn starts_with_directory(file_name string, dir_name string, use_case_sensitive bool) bool {
	if dir_name == '' {
		return false
	}
	cf := get_canonical_file_name(file_name, use_case_sensitive)
	mut cd := get_canonical_file_name(dir_name, use_case_sensitive)
	cd = remove_trailing_directory_separators(cd)
	return cf.len > cd.len && cf.starts_with(cd) && (cf[cd.len] == `/` || cf[cd.len] == `\\`)
}

pub fn ensure_path_is_non_module_name(path string) string {
	if !path_is_absolute(path) && !path_is_relative(path) {
		return './' + path
	}
	return path
}

pub fn is_external_module_name_relative(module_name string) bool {
	return path_is_relative(module_name) || is_rooted_disk_path(module_name)
}

pub fn get_path_components_relative_to(from string, to string, opts ComparePathsOptions) []string {
	fc := reduce_path_components(get_path_components(from, opts.current_directory))
	tc := reduce_path_components(get_path_components(to, opts.current_directory))
	max_common := if fc.len < tc.len { fc.len } else { tc.len }
	mut start := 0
	for start < max_common {
		cs := if start == 0 { false } else { opts.use_case_sensitive_file_names }
		if compare_strings_case_sensitivity(fc[start], tc[start], cs) != 0 {
			break
		}
		start++
	}
	if start == 0 {
		return tc
	}
	num_up := fc.len - start
	mut res := []string{cap: 1 + num_up + (tc.len - start)}
	res << ''
	for _ in 0 .. num_up {
		res << '..'
	}
	for i in start .. tc.len {
		res << tc[i]
	}
	return res
}

pub fn get_relative_path_from_directory(from_dir string, to string, opts ComparePathsOptions) string {
	if (get_root_length(from_dir) > 0) != (get_root_length(to) > 0) {
		return to
	}
	return get_path_from_path_components(get_path_components_relative_to(from_dir, to, opts))
}

pub fn get_relative_path_from_file(from string, to string, opts ComparePathsOptions) string {
	return ensure_path_is_non_module_name(get_relative_path_from_directory(get_directory_path(from),
		to, opts))
}

pub fn convert_to_relative_path(path string, opts ComparePathsOptions) string {
	if !is_rooted_disk_path(path) {
		return path
	}
	return get_relative_path_from_directory(opts.current_directory, path, opts)
}
