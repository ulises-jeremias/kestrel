module diag

import mem

pub enum ExitStatus as int {
	success                      = 0
	diagnostics_outputs_skipped  = 1
	diagnostics_outputs_emitted  = 2
	invalid_cli_or_unimplemented = 3
	project_reference_invalid    = 4
}

pub enum DiagnosticCategory as u8 {
	warning    = 0
	error      = 1
	suggestion = 2
	message    = 3
}

// str returns the lowercase category label ('warning', 'error', 'suggestion', or 'message').
pub fn (c DiagnosticCategory) str() string {
	return match c {
		.warning { 'warning' }
		.error { 'error' }
		.suggestion { 'suggestion' }
		.message { 'message' }
	}
}

pub struct DiagnosticTemplate {
pub:
	code                            u32
	category                        DiagnosticCategory
	key                             string
	text                            string
	reports_unnecessary             bool
	reports_deprecated              bool
	elided_in_compatibility_pyramid bool
}

pub struct Diagnostic {
pub mut:
	file_id             mem.FileId
	file_name           string
	start               i32
	length              i32
	code                u32
	category            DiagnosticCategory = .error
	source              string
	message             string
	message_key         string
	message_args        []string
	message_chain       []Diagnostic
	related             []Diagnostic
	reports_unnecessary bool
	reports_deprecated  bool
	skipped_on_no_emit  bool
}

// free releases heap-owned message strings and child slices on this Diagnostic.
// Idempotent; safe when `message` is a static string literal (is_lit == 1).
pub fn (mut d Diagnostic) free() {
	for i in 0 .. d.message_chain.len {
		mut c := unsafe { &d.message_chain[i] }
		c.free()
	}
	for i in 0 .. d.related.len {
		mut r := unsafe { &d.related[i] }
		r.free()
	}
	unsafe {
		d.message.free()
		d.message = ''
		d.message_args.free()
		d.message_chain.free()
		d.related.free()
	}
}

// free_diagnostics releases every Diagnostic in `diags` and frees the slice buffer.
pub fn free_diagnostics(mut diags []Diagnostic) {
	for i in 0 .. diags.len {
		mut d := unsafe { &diags[i] }
		d.free()
	}
	unsafe {
		diags.free()
	}
}

// DiagnosticCollection manages an owned list of Diagnostics with zero-leak sorting,
// in-place O(N) deduplication, and deterministic cleanup under -gc none.
pub struct DiagnosticCollection {
mut:
	items []Diagnostic
}

// new_diagnostic_collection creates an empty DiagnosticCollection with `initial_cap`.
@[must_use]
pub fn new_diagnostic_collection(initial_cap int) DiagnosticCollection {
	if initial_cap <= 0 {
		return DiagnosticCollection{}
	}
	return DiagnosticCollection{
		items: []Diagnostic{cap: initial_cap}
	}
}

// add appends an owned Diagnostic to the collection.
@[inline]
pub fn (mut c DiagnosticCollection) add(d Diagnostic) {
	c.items << d
}

// add_all appends a slice of Diagnostics to the collection.
pub fn (mut c DiagnosticCollection) add_all(diags []Diagnostic) {
	if diags.len == 0 {
		return
	}
	c.items << diags
}

// len returns the number of diagnostics in the collection.
@[inline; noalloc]
pub fn (c &DiagnosticCollection) len() int {
	return c.items.len
}

// is_empty returns true if the collection has no diagnostics.
@[inline; noalloc]
pub fn (c &DiagnosticCollection) is_empty() bool {
	return c.items.len == 0
}

// items returns a read-only slice view of the collected diagnostics.
@[inline]
pub fn (c &DiagnosticCollection) items() []Diagnostic {
	return c.items
}

// sort sorts diagnostics deterministically according to `file_order` and span with zero leaks.
pub fn (mut c DiagnosticCollection) sort(file_order map[u32]int) {
	sort_diagnostics(mut c.items, file_order)
}

// deduplicate removes duplicates in-place while preserving order and freeing dropped entries.
pub fn (mut c DiagnosticCollection) deduplicate() {
	deduplicate_diagnostics_in_place(mut c.items)
}

// clear frees all owned diagnostics while preserving the backing array capacity.
pub fn (mut c DiagnosticCollection) clear() {
	for i in 0 .. c.items.len {
		mut d := unsafe { &c.items[i] }
		d.free()
	}
	unsafe {
		c.items.trim(0)
	}
}

// free releases all owned diagnostics and the backing array.
pub fn (mut c DiagnosticCollection) free() {
	free_diagnostics(mut c.items)
}

// format_template substitutes {0}, {1}, ... placeholders in a diagnostic template string
// using a single exact-sized allocation (zero intermediate builder/slice leaks under -gc none).
@[direct_array_access]
pub fn format_template(tmpl string, args []string) string {
	if args.len == 0 || !tmpl.contains('{') {
		return tmpl
	}
	n := tmpl.len
	// Pass 1: compute exact output byte length and verify at least one valid placeholder exists.
	mut out_len := 0
	mut has_match := false
	mut i := 0
	for i < n {
		if tmpl[i] == `{` {
			mut j := i + 1
			for j < n && tmpl[j] >= `0` && tmpl[j] <= `9` {
				j++
			}
			if j > i + 1 && j < n && tmpl[j] == `}` {
				mut idx := 0
				for k in i + 1 .. j {
					idx = idx * 10 + int(tmpl[k] - `0`)
				}
				if idx >= 0 && idx < args.len {
					out_len += args[idx].len
					has_match = true
					i = j + 1
					continue
				}
			}
		}
		out_len++
		i++
	}
	if !has_match {
		return tmpl
	}
	if out_len == 0 {
		return ''
	}
	mut buf := unsafe { malloc_noscan(out_len + 1) }
	mut out_pos := 0
	mut seg_start := 0
	i = 0
	for i < n {
		if tmpl[i] == `{` {
			mut j := i + 1
			for j < n && tmpl[j] >= `0` && tmpl[j] <= `9` {
				j++
			}
			if j > i + 1 && j < n && tmpl[j] == `}` {
				mut idx := 0
				for k in i + 1 .. j {
					idx = idx * 10 + int(tmpl[k] - `0`)
				}
				if idx >= 0 && idx < args.len {
					seg_len := i - seg_start
					if seg_len > 0 {
						unsafe {
							C.memcpy(buf + out_pos, &u8(tmpl.str) + seg_start, seg_len)
						}
						out_pos += seg_len
					}
					arg := args[idx]
					if arg.len > 0 {
						unsafe {
							C.memcpy(buf + out_pos, arg.str, arg.len)
						}
						out_pos += arg.len
					}
					i = j + 1
					seg_start = i
					continue
				}
			}
		}
		i++
	}
	tail_len := n - seg_start
	if tail_len > 0 {
		unsafe {
			C.memcpy(buf + out_pos, &u8(tmpl.str) + seg_start, tail_len)
		}
		out_pos += tail_len
	}
	unsafe {
		buf[out_pos] = 0
		return tos(buf, out_pos)
	}
}

fn format_unknown_diag_code(code u32) string {
	prefix := 'Unknown diagnostic TS'
	mut digits := [16]u8{}
	mut d_len := 0
	mut v := code
	if v == 0 {
		digits[0] = `0`
		d_len = 1
	} else {
		for v > 0 {
			digits[d_len] = u8(`0` + (v % 10))
			v /= 10
			d_len++
		}
	}
	total := prefix.len + d_len
	mut buf := unsafe { malloc_noscan(total + 1) }
	unsafe {
		C.memcpy(buf, prefix.str, prefix.len)
		for k in 0 .. d_len {
			buf[prefix.len + k] = digits[d_len - 1 - k]
		}
		buf[total] = 0
		return tos(buf, total)
	}
}

// new_diagnostic constructs a Diagnostic from a template and formatting arguments.
pub fn new_diagnostic(file_id mem.FileId, file_name string, start i32, length i32, tmpl &DiagnosticTemplate, args ...string) Diagnostic {
	msg := format_template(tmpl.text, args)
	return Diagnostic{
		file_id:             file_id
		file_name:           file_name
		start:               start
		length:              length
		code:                tmpl.code
		category:            tmpl.category
		message:             msg
		message_key:         tmpl.key
		message_args:        if args.len == 0 { []string{} } else { args.clone() }
		reports_unnecessary: tmpl.reports_unnecessary
		reports_deprecated:  tmpl.reports_deprecated
	}
}

// new_diagnostic_by_code looks up `code` in diagnostic_catalog and constructs a Diagnostic.
@[noinline]
pub fn new_diagnostic_by_code(file_id mem.FileId, file_name string, start i32, length i32, code u32, args ...string) Diagnostic {
	if tmpl := diagnostic_by_code(code) {
		return new_diagnostic(file_id, file_name, start, length, tmpl, ...args)
	}
	return Diagnostic{
		file_id:      file_id
		file_name:    file_name
		start:        start
		length:       length
		code:         code
		category:     .error
		message:      format_unknown_diag_code(code)
		message_args: if args.len == 0 { []string{} } else { args.clone() }
	}
}

// new_global_diagnostic constructs a file-less diagnostic from a template and arguments.
pub fn new_global_diagnostic(tmpl &DiagnosticTemplate, args ...string) Diagnostic {
	return new_diagnostic(mem.nil_file_id, '', 0, 0, tmpl, ...args)
}
