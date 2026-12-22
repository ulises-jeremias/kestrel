module diag

import mem

pub enum ExitStatus as int {
	success                       = 0
	diagnostics_outputs_skipped   = 1
	diagnostics_outputs_emitted   = 2
	invalid_cli_or_unimplemented  = 3
	project_reference_invalid     = 4
}

pub enum DiagnosticCategory as u8 {
	warning    = 0
	error      = 1
	suggestion = 2
	message    = 3
}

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

// format_template substitutes {0}, {1}, ... placeholders in a diagnostic template string.
pub fn format_template(tmpl string, args []string) string {
	if args.len == 0 || !tmpl.contains('{') {
		return tmpl
	}
	mut out := []u8{cap: tmpl.len + args.len * 8}
	mut i := 0
	n := tmpl.len
	for i < n {
		b := tmpl[i]
		if b == `{` {
			mut j := i + 1
			for j < n && tmpl[j] >= `0` && tmpl[j] <= `9` {
				j++
			}
			if j > i + 1 && j < n && tmpl[j] == `}` {
				idx := tmpl[i + 1..j].int()
				if idx >= 0 && idx < args.len {
					arg := args[idx]
					for k in 0 .. arg.len {
						out << arg[k]
					}
					i = j + 1
					continue
				}
			}
		}
		out << b
		i++
	}
	return out.bytestr()
}

pub fn new_diagnostic(file_id mem.FileId, file_name string, start i32, length i32, tmpl &DiagnosticTemplate, args ...string) Diagnostic {
	msg := format_template(tmpl.text, args)
	return Diagnostic{
		file_id: file_id
		file_name: file_name
		start: start
		length: length
		code: tmpl.code
		category: tmpl.category
		message: msg
		message_key: tmpl.key
		message_args: args.clone()
		reports_unnecessary: tmpl.reports_unnecessary
		reports_deprecated: tmpl.reports_deprecated
	}
}

pub fn new_diagnostic_by_code(file_id mem.FileId, file_name string, start i32, length i32, code u32, args ...string) Diagnostic {
	if tmpl := diagnostic_by_code(code) {
		return new_diagnostic(file_id, file_name, start, length, tmpl, ...args)
	}
	return Diagnostic{
		file_id: file_id
		file_name: file_name
		start: start
		length: length
		code: code
		category: .error
		message: 'Unknown diagnostic TS${code}'
		message_args: args.clone()
	}
}

pub fn new_global_diagnostic(tmpl &DiagnosticTemplate, args ...string) Diagnostic {
	return new_diagnostic(mem.nil_file_id, '', 0, 0, tmpl, ...args)
}
