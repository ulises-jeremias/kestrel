module diag

const ansi_grey = '\x1b[90m'
const ansi_red = '\x1b[91m'
const ansi_yellow = '\x1b[93m'
const ansi_blue = '\x1b[94m'
const ansi_cyan = '\x1b[96m'
const ansi_gutter = '\x1b[7m'
const ansi_reset = '\x1b[0m'

pub struct FormatOptions {
pub:
	pretty                        bool
	new_line                      string = '\n'
	current_directory             string
	use_case_sensitive_file_names bool = true
}

fn category_ansi(cat DiagnosticCategory) string {
	return match cat {
		.error { ansi_red }
		.warning { ansi_yellow }
		.suggestion { ansi_grey }
		.message { ansi_blue }
	}
}

fn diag_prefix(d Diagnostic) string {
	if d.source.len > 0 {
		return d.source
	}
	return 'TS'
}

fn display_path(file_name string, opts FormatOptions) string {
	if opts.current_directory.len == 0 || file_name.len == 0 {
		return file_name
	}
	prefix := if opts.current_directory.ends_with('/') {
		opts.current_directory
	} else {
		opts.current_directory + '/'
	}
	if opts.use_case_sensitive_file_names {
		if file_name.starts_with(prefix) {
			return file_name[prefix.len..]
		}
	} else {
		if file_name.to_lower().starts_with(prefix.to_lower()) {
			return file_name[prefix.len..]
		}
	}
	return file_name
}

fn flatten_message(d Diagnostic, nl string) string {
	if d.message_chain.len == 0 {
		return d.message
	}
	mut out := []string{}
	out << d.message
	for child in d.message_chain {
		append_chain_lines(mut out, child, 1)
	}
	return out.join(nl)
}

fn append_chain_lines(mut out []string, chain Diagnostic, level int) {
	indent := '  '.repeat(level)
	out << '${indent}${chain.message}'
	for child in chain.message_chain {
		append_chain_lines(mut out, child, level + 1)
	}
}

fn rjust_str(s string, width int) string {
	if s.len >= width {
		return s
	}
	return ' '.repeat(width - s.len) + s
}

fn trim_right_ws(s string) string {
	mut end := s.len
	for end > 0 {
		c := s[end - 1]
		if c == ` ` || c == `\t` || c == `\r` || c == `\n` {
			end--
		} else {
			break
		}
	}
	return s[..end]
}

fn format_code_snippet(text string, lm &LineMap, start int, length int, squiggle_color string, indent string, nl string) string {
	if text.len == 0 || lm.line_starts.len == 0 {
		return ''
	}
	first_line, first_col := lm.line_and_utf16_column(text, start)
	mut last_line, mut last_col := lm.line_and_utf16_column(text, start + length)
	if length == 0 {
		last_col++
	}
	last_line_of_file := lm.line_count() - 1
	has_more_than_five := last_line - first_line >= 4
	mut gutter_width := '${last_line + 1}'.len
	if has_more_than_five && gutter_width < 3 {
		gutter_width = 3
	}

	mut out := []string{}
	mut i := first_line
	for i <= last_line {
		out << nl
		if has_more_than_five && first_line + 1 < i && i < last_line - 1 {
			ell := rjust_str('...', gutter_width)
			out << '${indent}${ansi_gutter}${ell}${ansi_reset} ${nl}'
			i = last_line - 1
		}
		l_start, mut l_end := lm.line_bounds(text.len, i)
		if i == last_line_of_file {
			l_end = text.len
		}
		line_content := trim_right_ws(text[l_start..l_end]).replace('\t', ' ')
		num_str := rjust_str('${i + 1}', gutter_width)
		out << '${indent}${ansi_gutter}${num_str}${ansi_reset} ${line_content}${nl}'

		pad_str := ' '.repeat(gutter_width)
		mut squiggle := ''
		if i == first_line {
			last_char := if i == last_line { last_col } else { utf16_len(line_content) }
			count := if last_char > first_col { last_char - first_col } else { 1 }
			squiggle = ' '.repeat(first_col) + '~'.repeat(count)
		} else if i == last_line {
			count := if last_col > 0 { last_col } else { 1 }
			squiggle = '~'.repeat(count)
		} else {
			count := utf16_len(line_content)
			squiggle = '~'.repeat(if count > 0 { count } else { 1 })
		}
		out << '${indent}${ansi_gutter}${pad_str}${ansi_reset} ${squiggle_color}${squiggle}${ansi_reset}'
		i++
	}
	return out.join('')
}

pub fn format_diagnostic(d Diagnostic, text string, lm &LineMap, opts FormatOptions) string {
	nl := if opts.new_line.len == 0 { '\n' } else { opts.new_line }
	prefix := diag_prefix(d)
	msg := flatten_message(d, nl)

	if !opts.pretty {
		if d.file_name.len > 0 {
			line, col := lm.line_and_utf16_column(text, int(d.start))
			rel := display_path(d.file_name, opts)
			return '${rel}(${line + 1},${col + 1}): ${d.category.str()} ${prefix}${d.code}: ${msg}${nl}'
		}
		return '${d.category.str()} ${prefix}${d.code}: ${msg}${nl}'
	}

	mut out := []string{}
	if d.file_name.len > 0 {
		line, col := lm.line_and_utf16_column(text, int(d.start))
		rel := display_path(d.file_name, opts)
		out << '${ansi_cyan}${rel}${ansi_reset}:${ansi_yellow}${line + 1}${ansi_reset}:${ansi_yellow}${col + 1}${ansi_reset} - '
	}
	cat_color := category_ansi(d.category)
	out << '${cat_color}${d.category.str()}${ansi_reset}'
	out << '${ansi_grey} ${prefix}${d.code}: ${ansi_reset}'
	out << msg
	if d.file_name.len > 0 && d.code != 6500 && text.len > 0 {
		out << nl
		out << format_code_snippet(text, lm, int(d.start), int(d.length), cat_color, '', nl)
		out << nl
	}
	for rel_info in d.related {
		if rel_info.file_name.len > 0 {
			out << nl
			out << '  '
			rel_path := display_path(rel_info.file_name, opts)
			// Note: caller can pre-resolve related file line_map; fallback to single-line if same file
			rel_lm := if rel_info.file_name == d.file_name { lm } else { &LineMap{
				line_starts: [i32(0)]
				is_ascii: true
			} }
			r_line, r_col := rel_lm.line_and_utf16_column(if rel_info.file_name == d.file_name {
				text
			} else {
				''
			}, int(rel_info.start))
			out << '${ansi_cyan}${rel_path}${ansi_reset}:${ansi_yellow}${r_line + 1}${ansi_reset}:${ansi_yellow}${r_col + 1}${ansi_reset} - '
			out << flatten_message(rel_info, nl)
			if rel_info.file_name == d.file_name && text.len > 0 {
				out << format_code_snippet(text, lm, int(rel_info.start), int(rel_info.length),
					ansi_cyan, '    ', nl)
			}
		}
		out << nl
	}
	return out.join('')
}

pub fn format_diagnostics(diags []Diagnostic, get_text fn (string) string, get_linemap fn (string) &LineMap, opts FormatOptions) string {
	if diags.len == 0 {
		return ''
	}
	nl := if opts.new_line.len == 0 { '\n' } else { opts.new_line }
	mut out := []string{cap: diags.len}
	for i, d in diags {
		if opts.pretty && i > 0 {
			out << nl
		}
		if d.file_name.len > 0 {
			txt := get_text(d.file_name)
			lm := get_linemap(d.file_name)
			out << format_diagnostic(d, txt, lm, opts)
		} else {
			empty_lm := LineMap{
				line_starts: [i32(0)]
				is_ascii: true
			}
			out << format_diagnostic(d, '', &empty_lm, opts)
		}
	}
	return out.join('')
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

pub fn sort_diagnostics(mut diags []Diagnostic, file_order map[u32]int) {
	diags.sort_with_compare(fn [file_order] (a &Diagnostic, b &Diagnostic) int {
		return compare_diagnostics(a, b, file_order)
	})
}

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

pub fn deduplicate_diagnostics(diags []Diagnostic) []Diagnostic {
	if diags.len <= 1 {
		return diags.clone()
	}
	mut out := []Diagnostic{cap: diags.len}
	for d in diags {
		mut dup := false
		// Check recent items with same location/code first (works for both sorted & unsorted)
		for idx := out.len - 1; idx >= 0; idx-- {
			existing := out[idx]
			if equal_diagnostics(&existing, &d) {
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
