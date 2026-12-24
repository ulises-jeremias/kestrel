module diag

import mem
import strings

const ansi_grey = '\x1b[90m'
const ansi_red = '\x1b[91m'
const ansi_yellow = '\x1b[93m'
const ansi_blue = '\x1b[94m'
const ansi_cyan = '\x1b[96m'
const ansi_gutter = '\x1b[7m'
const ansi_reset = '\x1b[0m'

const empty_line_map = LineMap{
	line_starts: [i32(0)]
	is_ascii:    true
}

pub struct FormatOptions {
pub:
	pretty                        bool
	new_line                      string = '\n'
	current_directory             string
	use_case_sensitive_file_names bool = true
}

@[inline]
fn category_ansi(cat DiagnosticCategory) string {
	return match cat {
		.error { ansi_red }
		.warning { ansi_yellow }
		.suggestion { ansi_grey }
		.message { ansi_blue }
	}
}

@[inline]
fn diag_prefix(d Diagnostic) string {
	if d.source.len > 0 {
		return d.source
	}
	return 'TS'
}

@[direct_array_access; inline]
fn ascii_lower_byte(b u8) u8 {
	return if b >= `A` && b <= `Z` { b + 32 } else { b }
}

@[direct_array_access]
fn eq_ignore_ascii_case_prefix(file_name string, prefix string) bool {
	if file_name.len < prefix.len {
		return false
	}
	for i in 0 .. prefix.len {
		if ascii_lower_byte(file_name[i]) != ascii_lower_byte(prefix[i]) {
			return false
		}
	}
	return true
}

@[direct_array_access]
fn write_display_path(mut sb strings.Builder, file_name string, opts FormatOptions) {
	if opts.current_directory.len == 0 || file_name == '' {
		sb.write_string(file_name)
		return
	}
	has_slash := opts.current_directory[opts.current_directory.len - 1] == `/`
	prefix_len := if has_slash {
		opts.current_directory.len
	} else {
		opts.current_directory.len + 1
	}
	if file_name.len <= prefix_len {
		sb.write_string(file_name)
		return
	}
	if opts.use_case_sensitive_file_names {
		if file_name.starts_with(opts.current_directory)
			&& (has_slash || file_name[opts.current_directory.len] == `/`) {
			unsafe {
				sb.write_ptr(&u8(file_name.str) + prefix_len, file_name.len - prefix_len)
			}
			return
		}
	} else if eq_ignore_ascii_case_prefix(file_name, opts.current_directory)
		&& (has_slash || file_name[opts.current_directory.len] == `/`) {
		unsafe {
			sb.write_ptr(&u8(file_name.str) + prefix_len, file_name.len - prefix_len)
		}
		return
	}
	sb.write_string(file_name)
}

fn write_repeat_byte(mut sb strings.Builder, b u8, count int) {
	for _ in 0 .. count {
		sb.write_byte(b)
	}
}

fn write_decimal_digits(n u64) int {
	mut v := n
	mut digits := 1
	for v >= 10 {
		v /= 10
		digits++
	}
	return digits
}

fn append_flattened_message(mut sb strings.Builder, d Diagnostic, nl string) {
	sb.write_string(d.message)
	for child in d.message_chain {
		append_chain_lines(mut sb, child, 1, nl)
	}
}

fn append_chain_lines(mut sb strings.Builder, chain Diagnostic, level int, nl string) {
	sb.write_string(nl)
	write_repeat_byte(mut sb, ` `, level * 2)
	sb.write_string(chain.message)
	for child in chain.message_chain {
		append_chain_lines(mut sb, child, level + 1, nl)
	}
}

fn write_rjust_str(mut sb strings.Builder, s string, width int) {
	if s.len < width {
		write_repeat_byte(mut sb, ` `, width - s.len)
	}
	sb.write_string(s)
}

fn write_rjust_u64(mut sb strings.Builder, val u64, width int) {
	d := write_decimal_digits(val)
	if d < width {
		write_repeat_byte(mut sb, ` `, width - d)
	}
	sb.write_u_decimal(val)
}

fn trim_right_ws_bounds(text string, start int, end int) int {
	mut e := end
	for e > start {
		c := text[e - 1]
		if c == ` ` || c == `\t` || c == `\r` || c == `\n` {
			e--
		} else {
			break
		}
	}
	return e
}

fn write_line_replacing_tabs(mut sb strings.Builder, text string, start int, end int) {
	for i in start .. end {
		c := text[i]
		if c == `\t` {
			sb.write_byte(` `)
		} else {
			sb.write_byte(c)
		}
	}
}

fn utf16_len_line_replacing_tabs(text string, start int, end int) int {
	// Tab becomes a single space ' ' (1 UTF-16 code unit), same as tab itself (1 unit).
	return utf16_len_slice(text, start, end)
}

@[noinline]
fn append_code_snippet(mut sb strings.Builder, text string, lm &LineMap, start int, length int, squiggle_color string, indent string, nl string) {
	if text == '' || lm.line_starts.len == 0 {
		return
	}
	clamped_start := if start < 0 {
		0
	} else if start > text.len {
		text.len
	} else {
		start
	}
	raw_end := start + if length < 0 { 0 } else { length }
	clamped_end := if raw_end < clamped_start {
		clamped_start
	} else if raw_end > text.len {
		text.len
	} else {
		raw_end
	}

	first_line, first_col := lm.line_and_utf16_column(text, clamped_start)
	mut last_line, mut last_col := lm.line_and_utf16_column(text, clamped_end)
	if length == 0 {
		last_col++
	}
	last_line_of_file := lm.line_count() - 1
	has_more_than_five := last_line - first_line >= 4
	mut gutter_width := write_decimal_digits(u64(last_line + 1))
	if has_more_than_five && gutter_width < 3 {
		gutter_width = 3
	}

	mut i := first_line
	for i <= last_line {
		sb.write_string(nl)
		if has_more_than_five && first_line + 1 < i && i < last_line - 1 {
			sb.write_string(indent)
			sb.write_string(ansi_gutter)
			write_rjust_str(mut sb, '...', gutter_width)
			sb.write_string(ansi_reset)
			sb.write_byte(` `)
			sb.write_string(nl)
			i = last_line - 1
		}
		l_start, mut l_end := lm.line_bounds(text.len, i)
		if i == last_line_of_file {
			l_end = text.len
		}
		trimmed_end := trim_right_ws_bounds(text, l_start, l_end)
		sb.write_string(indent)
		sb.write_string(ansi_gutter)
		write_rjust_u64(mut sb, u64(i + 1), gutter_width)
		sb.write_string(ansi_reset)
		sb.write_byte(` `)
		write_line_replacing_tabs(mut sb, text, l_start, trimmed_end)
		sb.write_string(nl)

		sb.write_string(indent)
		sb.write_string(ansi_gutter)
		write_repeat_byte(mut sb, ` `, gutter_width)
		sb.write_string(ansi_reset)
		sb.write_byte(` `)
		sb.write_string(squiggle_color)
		if i == first_line {
			last_char := if i == last_line {
				last_col
			} else {
				utf16_len_line_replacing_tabs(text, l_start, trimmed_end)
			}
			count := if last_char > first_col { last_char - first_col } else { 1 }
			write_repeat_byte(mut sb, ` `, first_col)
			write_repeat_byte(mut sb, `~`, count)
		} else if i == last_line {
			count := if last_col > 0 { last_col } else { 1 }
			write_repeat_byte(mut sb, `~`, count)
		} else {
			count := utf16_len_line_replacing_tabs(text, l_start, trimmed_end)
			write_repeat_byte(mut sb, `~`, if count > 0 { count } else { 1 })
		}
		sb.write_string(ansi_reset)
		i++
	}
}

// append_formatted_diagnostic writes a single formatted diagnostic into `sb`.
@[noinline]
pub fn append_formatted_diagnostic(mut sb strings.Builder, d Diagnostic, text string, lm &LineMap, opts FormatOptions) {
	nl := if opts.new_line.len == 0 { '\n' } else { opts.new_line }
	prefix := diag_prefix(d)

	if !opts.pretty {
		if d.file_name.len > 0 {
			line, col := lm.line_and_utf16_column(text, int(d.start))
			write_display_path(mut sb, d.file_name, opts)
			sb.write_byte(`(`)
			sb.write_decimal(i64(line + 1))
			sb.write_byte(`,`)
			sb.write_decimal(i64(col + 1))
			sb.write_string('): ')
		}
		sb.write_string(d.category.str())
		sb.write_byte(` `)
		sb.write_string(prefix)
		sb.write_u_decimal(u64(d.code))
		sb.write_string(': ')
		append_flattened_message(mut sb, d, nl)
		sb.write_string(nl)
		return
	}

	if d.file_name.len > 0 {
		line, col := lm.line_and_utf16_column(text, int(d.start))
		sb.write_string(ansi_cyan)
		write_display_path(mut sb, d.file_name, opts)
		sb.write_string(ansi_reset)
		sb.write_byte(`:`)
		sb.write_string(ansi_yellow)
		sb.write_decimal(i64(line + 1))
		sb.write_string(ansi_reset)
		sb.write_byte(`:`)
		sb.write_string(ansi_yellow)
		sb.write_decimal(i64(col + 1))
		sb.write_string(ansi_reset)
		sb.write_string(' - ')
	}
	cat_color := category_ansi(d.category)
	sb.write_string(cat_color)
	sb.write_string(d.category.str())
	sb.write_string(ansi_reset)
	sb.write_string(ansi_grey)
	sb.write_byte(` `)
	sb.write_string(prefix)
	sb.write_u_decimal(u64(d.code))
	sb.write_string(': ')
	sb.write_string(ansi_reset)
	append_flattened_message(mut sb, d, nl)
	if d.file_name.len > 0 && d.code != 6500 && text != '' {
		sb.write_string(nl)
		append_code_snippet(mut sb, text, lm, int(d.start), int(d.length), cat_color, '', nl)
		sb.write_string(nl)
	}
	for rel_info in d.related {
		if rel_info.file_name.len > 0 {
			sb.write_string(nl)
			sb.write_string('  ')
			same_file := rel_info.file_name == d.file_name
			rel_lm := if same_file { lm } else { &empty_line_map }
			rel_text := if same_file { text } else { '' }
			r_line, r_col := rel_lm.line_and_utf16_column(rel_text, int(rel_info.start))
			sb.write_string(ansi_cyan)
			write_display_path(mut sb, rel_info.file_name, opts)
			sb.write_string(ansi_reset)
			sb.write_byte(`:`)
			sb.write_string(ansi_yellow)
			sb.write_decimal(i64(r_line + 1))
			sb.write_string(ansi_reset)
			sb.write_byte(`:`)
			sb.write_string(ansi_yellow)
			sb.write_decimal(i64(r_col + 1))
			sb.write_string(ansi_reset)
			sb.write_string(' - ')
			append_flattened_message(mut sb, rel_info, nl)
			if same_file && text != '' {
				append_code_snippet(mut sb, text, lm, int(rel_info.start), int(rel_info.length),
					ansi_cyan, '    ', nl)
			}
		}
		sb.write_string(nl)
	}
}

// format_diagnostic formats one diagnostic into a newly allocated string.
@[noinline]
pub fn format_diagnostic(d Diagnostic, text string, lm &LineMap, opts FormatOptions) string {
	mut sb := strings.new_builder(if opts.pretty { 256 } else { 96 })
	append_formatted_diagnostic(mut sb, d, text, lm, opts)
	return sb.str()
}

// format_diagnostics formats a slice of diagnostics into one combined output string.
@[noinline]
pub fn format_diagnostics(diags []Diagnostic, get_text fn (string) string, get_linemap fn (string) &LineMap, opts FormatOptions) string {
	if diags.len == 0 {
		return ''
	}
	nl := if opts.new_line.len == 0 { '\n' } else { opts.new_line }
	mut sb := strings.new_builder(diags.len * if opts.pretty { 256 } else { 96 })
	for i, d in diags {
		if opts.pretty && i > 0 {
			sb.write_string(nl)
		}
		if d.file_name.len > 0 {
			txt := get_text(d.file_name)
			lm := get_linemap(d.file_name)
			append_formatted_diagnostic(mut sb, d, txt, lm, opts)
		} else {
			append_formatted_diagnostic(mut sb, d, '', &empty_line_map, opts)
		}
	}
	return sb.str()
}

// compare_diagnostics defines deterministic ordering:
// (file_order, start, length, code, category, source, message).
pub fn compare_diagnostics(a &Diagnostic, b &Diagnostic, file_order map[u32]int) int {
	fa := if a.file_id == 0 { -1 } else { file_order[u32(a.file_id)] or { int(a.file_id) } }
	fb := if b.file_id == 0 { -1 } else { file_order[u32(b.file_id)] or { int(b.file_id) } }
	if fa != fb {
		return if fa < fb { -1 } else { 1 }
	}
	if a.file_name != b.file_name {
		return if a.file_name < b.file_name { -1 } else { 1 }
	}
	if a.start != b.start {
		return if a.start < b.start { -1 } else { 1 }
	}
	if a.length != b.length {
		return if a.length < b.length { -1 } else { 1 }
	}
	if a.code != b.code {
		return if a.code < b.code { -1 } else { 1 }
	}
	if int(a.category) != int(b.category) {
		return if int(a.category) < int(b.category) { -1 } else { 1 }
	}
	if a.source != b.source {
		return if a.source < b.source { -1 } else { 1 }
	}
	if a.message != b.message {
		return if a.message < b.message { -1 } else { 1 }
	}
	return 0
}

// sort_diagnostics sorts diagnostics deterministically according to `file_order` and span.
pub fn sort_diagnostics(mut diags []Diagnostic, file_order map[u32]int) {
	diags.sort_with_compare(fn [file_order] (a &Diagnostic, b &Diagnostic) int {
		return compare_diagnostics(a, b, file_order)
	})
}

// equal_diagnostics returns true if `a` and `b` are structurally identical.
pub fn equal_diagnostics(a &Diagnostic, b &Diagnostic) bool {
	if a.file_id != b.file_id || a.file_name != b.file_name || a.start != b.start
		|| a.length != b.length || a.code != b.code || a.category != b.category
		|| a.source != b.source || a.message != b.message {
		return false
	}
	if a.message_chain.len != b.message_chain.len || a.related.len != b.related.len {
		return false
	}
	for i in 0 .. a.message_chain.len {
		if !equal_diagnostics(&a.message_chain[i], &b.message_chain[i]) {
			return false
		}
	}
	for i in 0 .. a.related.len {
		if !equal_diagnostics(&a.related[i], &b.related[i]) {
			return false
		}
	}
	return true
}

@[inline]
fn diag_bucket_hash(d &Diagnostic) u64 {
	mut h := mem.hash_u64((u64(d.file_id) << 32) ^ u64(u32(d.start)))
	h ^= mem.hash_u64((u64(d.code) << 32) ^ (u64(u32(d.length)) << 8) ^ u64(d.category))
	h ^= u64(mem.hash_string_32(d.message)) << 1
	return h
}

// deduplicate_diagnostics removes duplicate diagnostics while preserving first-seen order.
pub fn deduplicate_diagnostics(diags []Diagnostic) []Diagnostic {
	if diags.len <= 1 {
		return diags.clone()
	}
	mut out := []Diagnostic{cap: diags.len}
	if diags.len <= 16 {
		for d in diags {
			mut dup := false
			for idx := out.len - 1; idx >= 0; idx-- {
				if equal_diagnostics(unsafe { &out[idx] }, &d) {
					dup = true
					break
				}
			}
			if !dup {
				out << d
			}
		}
		return out
	}
	mut heads := mem.new_flat_map_u64[u32](diags.len)
	mut next := mem.make_unmanaged_array[int](diags.len, diags.len)
	for d in diags {
		hk := diag_bucket_hash(&d)
		head_1 := heads.get_or_default(hk, 0)
		mut cur := int(head_1) - 1
		mut dup := false
		for cur >= 0 {
			if equal_diagnostics(unsafe { &out[cur] }, &d) {
				dup = true
				break
			}
			cur = next[cur]
		}
		if !dup {
			new_idx := out.len
			next[new_idx] = int(head_1) - 1
			heads.set(hk, u32(new_idx + 1))
			out << d
		}
	}
	mem.free_unmanaged_array(mut next)
	heads.free()
	return out
}

// compute_exit_status derives the TS exit code from diagnostics and emit state.
pub fn compute_exit_status(diags []Diagnostic, outputs_emitted bool) ExitStatus {
	mut has_error := false
	for d in diags {
		if d.category == .error {
			has_error = true
			break
		}
	}
	if !has_error {
		return .success
	}
	return if outputs_emitted {
		ExitStatus.diagnostics_outputs_emitted
	} else {
		ExitStatus.diagnostics_outputs_skipped
	}
}
