module main

// Offline diagnostic catalog generator for Kestrel.
// Reads TypeScript-Go diagnostics_generated.go or diagnosticMessages.json
// and emits src/diag/catalog.v.

import os
import x.json2

struct CatalogEntry {
	var_name                        string
	code                            u32
	category                        string
	key                             string
	text                            string
	reports_unnecessary             bool
	reports_deprecated              bool
	elided_in_compatibility_pyramid bool
}

fn unquote_go_string(s string) !string {
	if s.len < 2 || s[0] != `"` || s[s.len - 1] != `"` {
		return error('expected double-quoted string, got: ${s}')
	}
	mut out := []u8{cap: s.len - 2}
	mut i := 1
	end := s.len - 1
	for i < end {
		c := s[i]
		if c == `\\` && i + 1 < end {
			next := s[i + 1]
			match next {
				`n` {
					out << `\n`
					i += 2
				}
				`r` {
					out << `\r`
					i += 2
				}
				`t` {
					out << `\t`
					i += 2
				}
				`"` {
					out << `"`
					i += 2
				}
				`\\` {
					out << `\\`
					i += 2
				}
				else {
					out << next
					i += 2
				}
			}
			continue
		}
		out << c
		i++
	}
	return out.bytestr()
}

fn extract_quoted_field(line string, prefix string) !string {
	idx := line.index(prefix) or { return error('missing ${prefix}') }
	start := idx + prefix.len
	if start >= line.len || line[start] != `"` {
		return error('expected quote after ${prefix}')
	}
	mut i := start + 1
	for i < line.len {
		if line[i] == `\\` {
			i += 2
			continue
		}
		if line[i] == `"` {
			return unquote_go_string(line[start..i + 1])
		}
		i++
	}
	return error('unterminated quote in ${line}')
}

fn parse_go_generated(path string) ![]CatalogEntry {
	content := os.read_file(path)!
	lines := content.split_into_lines()
	mut entries := []CatalogEntry{cap: 2500}
	for raw_line in lines {
		line := raw_line.trim_space()
		if !line.starts_with('var ') || !line.contains(' = &Message{') {
			continue
		}
		eq_idx := line.index(' = &Message{') or { continue }
		var_name := line[4..eq_idx].trim_space()

		code_idx := line.index('code: ') or { continue }
		rest_code := line[code_idx + 6..]
		comma_idx := rest_code.index(',') or { continue }
		code_val := rest_code[..comma_idx].int()
		if code_val < 0 {
			continue
		}

		cat_idx := line.index('category: Category') or { continue }
		rest_cat := line[cat_idx + 18..]
		cat_comma := rest_cat.index(',') or { continue }
		cat_raw := rest_cat[..cat_comma].trim_space()
		cat := match cat_raw {
			'Warning' { 'warning' }
			'Error' { 'error' }
			'Suggestion' { 'suggestion' }
			'Message' { 'message' }
			else { return error('unknown category ${cat_raw}') }
		}

		key := extract_quoted_field(line, 'key: ')!
		text := extract_quoted_field(line, 'text: ')!

		entries << CatalogEntry{
			var_name: var_name
			code: u32(code_val)
			category: cat
			key: key
			text: text
			reports_unnecessary: line.contains('reportsUnnecessary: true')
			reports_deprecated: line.contains('reportsDeprecated: true')
			elided_in_compatibility_pyramid: line.contains('elidedInCompatibilityPyramid: true')
		}
	}
	return entries
}

fn make_diagnostic_key(orig string, code u32) string {
	mut out := []u8{cap: orig.len + 16}
	mut prev_us := false
	for i in 0 .. orig.len {
		c := orig[i]
		match c {
			`*` {
				out << `_`
				out << `A`
				out << `s`
				out << `t`
				out << `e`
				out << `r`
				out << `i`
				out << `s`
				out << `k`
				prev_us = false
			}
			`/` {
				out << `_`
				out << `S`
				out << `l`
				out << `a`
				out << `s`
				out << `h`
				prev_us = false
			}
			`:` {
				out << `_`
				out << `C`
				out << `o`
				out << `l`
				out << `o`
				out << `n`
				prev_us = false
			}
			else {
				if (c >= `a` && c <= `z`) || (c >= `A` && c <= `Z`) || (c >= `0` && c <= `9`) {
					out << c
					prev_us = false
				} else if !prev_us {
					out << `_`
					prev_us = true
				}
			}
		}
	}
	mut s := out.bytestr().trim('_')
	if s.len > 100 {
		s = s[..100]
	}
	return '${s}_${code}'
}

fn parse_json_messages(path string) ![]CatalogEntry {
	content := os.read_file(path)!
	raw := json2.decode[json2.Any](content)!
	mp := raw.as_map()
	mut entries := []CatalogEntry{cap: mp.len}
	for text, val in mp {
		obj := val.as_map()
		code_val := obj['code'] or { continue }.int()
		cat_raw := obj['category'] or { json2.Any('Error') }.str().to_lower()
		cat := match cat_raw {
			'warning' { 'warning' }
			'error' { 'error' }
			'suggestion' { 'suggestion' }
			'message' { 'message' }
			else { 'error' }
		}
		key := make_diagnostic_key(text, u32(code_val))
		entries << CatalogEntry{
			var_name: key
			code: u32(code_val)
			category: cat
			key: key
			text: text
			reports_unnecessary: (obj['reportsUnnecessary'] or { json2.Any(false) }).bool()
			reports_deprecated: (obj['reportsDeprecated'] or { json2.Any(false) }).bool()
			elided_in_compatibility_pyramid: (obj['elidedInCompatabilityPyramid'] or {
				json2.Any(false)
			}).bool()
		}
	}
	return entries
}

fn escape_v_string(s string) string {
	mut out := []u8{cap: s.len + 8}
	out << `'`
	for i in 0 .. s.len {
		c := s[i]
		match c {
			`\\` {
				out << `\\`
				out << `\\`
			}
			`'` {
				out << `\\`
				out << `'`
			}
			`\n` {
				out << `\\`
				out << `n`
			}
			`\r` {
				out << `\\`
				out << `r`
			}
			`\t` {
				out << `\\`
				out << `t`
			}
			`$` {
				out << `\\`
				out << `$`
			}
			else {
				out << c
			}
		}
	}
	out << `'`
	return out.bytestr()
}

struct KeyIndex {
	key string
	idx int
}

fn main() {
	mut input_path := '/home/ulisesjcf/.ai-workspace/repos/github.com/microsoft/typescript-go/internal/diagnostics/diagnostics_generated.go'
	mut output_path := 'src/diag/catalog.v'
	mut is_json := false

	mut i := 1
	for i < os.args.len {
		arg := os.args[i]
		if arg == '--input' && i + 1 < os.args.len {
			input_path = os.args[i + 1]
			i += 2
		} else if arg == '--output' && i + 1 < os.args.len {
			output_path = os.args[i + 1]
			i += 2
		} else if arg == '--json' {
			is_json = true
			i++
		} else {
			i++
		}
	}

	if input_path.ends_with('.json') {
		is_json = true
	}

	mut entries := if is_json {
		parse_json_messages(input_path) or {
			eprintln('diag_gen error: ${err}')
			exit(1)
		}
	} else {
		parse_go_generated(input_path) or {
			eprintln('diag_gen error: ${err}')
			exit(1)
		}
	}

	if entries.len == 0 {
		eprintln('diag_gen error: 0 entries parsed from ${input_path}')
		exit(1)
	}

	entries.sort(a.code < b.code)

	// Deduplicate by code (keep last if duplicate)
	mut unique := []CatalogEntry{cap: entries.len}
	for entry in entries {
		if unique.len > 0 && unique[unique.len - 1].code == entry.code {
			unique[unique.len - 1] = entry
		} else {
			unique << entry
		}
	}

	mut key_indices := []KeyIndex{cap: unique.len}
	for idx, entry in unique {
		key_indices << KeyIndex{
			key: entry.key
			idx: idx
		}
	}
	key_indices.sort(a.key < b.key)

	mut sb := []string{cap: unique.len + 64}
	sb << '// Code generated by tools/diag_gen.v; DO NOT EDIT.'
	sb << '// Source: ${input_path}'
	sb << 'module diag'
	sb << ''
	sb << 'pub const diagnostic_catalog = ['
	for entry in unique {
		sb << '\tDiagnosticTemplate{'
		sb << '\t\tcode: ${entry.code}'
		sb << '\t\tcategory: .${entry.category}'
		sb << '\t\tkey: ${escape_v_string(entry.key)}'
		sb << '\t\ttext: ${escape_v_string(entry.text)}'
		if entry.reports_unnecessary {
			sb << '\t\treports_unnecessary: true'
		}
		if entry.reports_deprecated {
			sb << '\t\treports_deprecated: true'
		}
		if entry.elided_in_compatibility_pyramid {
			sb << '\t\telided_in_compatibility_pyramid: true'
		}
		sb << '\t},'
	}
	sb << ']!'
	sb << ''
	sb << 'struct DiagnosticKeyIndex {'
	sb << '\tkey string'
	sb << '\tidx int'
	sb << '}'
	sb << ''
	sb << 'const diagnostic_key_index = ['
	for ki in key_indices {
		sb << '\tDiagnosticKeyIndex{key: ${escape_v_string(ki.key)}, idx: ${ki.idx}},'
	}
	sb << ']!'
	sb << ''
	sb << '@[direct_array_access]'
	sb << 'pub fn diagnostic_by_code(code u32) ?&DiagnosticTemplate {'
	sb << '\tmut lo := 0'
	sb << '\tmut hi := diagnostic_catalog.len'
	sb << '\tfor lo < hi {'
	sb << '\t\tmid := lo + ((hi - lo) >> 1)'
	sb << '\t\tc := diagnostic_catalog[mid].code'
	sb << '\t\tif c == code {'
	sb << '\t\t\treturn &diagnostic_catalog[mid]'
	sb << '\t\t}'
	sb << '\t\tif c < code {'
	sb << '\t\t\tlo = mid + 1'
	sb << '\t\t} else {'
	sb << '\t\t\thi = mid'
	sb << '\t\t}'
	sb << '\t}'
	sb << '\treturn none'
	sb << '}'
	sb << ''
	sb << '@[direct_array_access]'
	sb << 'pub fn diagnostic_by_key(key string) ?&DiagnosticTemplate {'
	sb << '\tmut lo := 0'
	sb << '\tmut hi := diagnostic_key_index.len'
	sb << '\tfor lo < hi {'
	sb << '\t\tmid := lo + ((hi - lo) >> 1)'
	sb << '\t\tk := diagnostic_key_index[mid].key'
	sb << '\t\tif k == key {'
	sb << '\t\t\treturn &diagnostic_catalog[diagnostic_key_index[mid].idx]'
	sb << '\t\t}'
	sb << '\t\tif k < key {'
	sb << '\t\t\tlo = mid + 1'
	sb << '\t\t} else {'
	sb << '\t\t\thi = mid'
	sb << '\t\t}'
	sb << '\t}'
	sb << '\treturn none'
	sb << '}'

	os.write_file(output_path, sb.join('\n') + '\n') or {
		eprintln('diag_gen write error: ${err}')
		exit(1)
	}
	println('generated ${unique.len} diagnostics into ${output_path}')
}
