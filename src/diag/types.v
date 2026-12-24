module diag

import mem
import strings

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

// format_template substitutes {0}, {1}, ... placeholders in a diagnostic template string.
pub fn format_template(tmpl string, args []string) string {
	if args.len == 0 || !tmpl.contains('{') {
		return tmpl
	}
	mut sb := strings.new_builder(tmpl.len + args.len * 8)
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
				mut idx := 0
				for k in i + 1 .. j {
					idx = idx * 10 + int(tmpl[k] - `0`)
				}
				if idx >= 0 && idx < args.len {
					sb.write_string(args[idx])
					i = j + 1
					continue
				}
			}
		}
		sb.write_byte(b)
		i++
	}
	return sb.str()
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
	mut sb := strings.new_builder(32)
	sb.write_string('Unknown diagnostic TS')
	sb.write_u_decimal(u64(code))
	return Diagnostic{
		file_id:      file_id
		file_name:    file_name
		start:        start
		length:       length
		code:         code
		category:     .error
		message:      sb.str()
		message_args: args.clone()
	}
}

// new_global_diagnostic constructs a file-less diagnostic from a template and arguments.
pub fn new_global_diagnostic(tmpl &DiagnosticTemplate, args ...string) Diagnostic {
	return new_diagnostic(mem.nil_file_id, '', 0, 0, tmpl, ...args)
}
