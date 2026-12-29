module emit

import encoding.base64
import fs
import strings

pub const source_index_not_set = -1
pub const name_index_not_set = -1

const vlq_base64_chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

pub struct DecodedMapping {
pub:
	generated_line   int
	generated_column int
	source_index     int
	source_line      int
	source_column    int
	name_index       int
	has_source       bool
	has_name         bool
}

pub struct RawSourceMap {
pub:
	version         int
	file            string
	source_root     string
	sources         []string
	names           []string
	mappings        string
	sources_content []?string
}

pub struct SourceMapGenerator {
pub mut:
	path_options                fs.ComparePathsOptions
	file                        string
	source_root                 string
	sources_directory_path      string
	raw_sources                 []string
	sources                     []string
	source_to_source_index      map[string]int
	sources_content             []?string
	names                       []string
	name_to_name_index          map[string]int
	mappings                    strings.Builder
	last_generated_line         int
	last_generated_character    int
	last_source_index           int
	last_source_line            int
	last_source_character       int
	last_name_index             int
	has_last                    bool
	pending_generated_line      int
	pending_generated_character int
	pending_source_index        int
	pending_source_line         int
	pending_source_character    int
	pending_name_index          int
	has_pending                 bool
	has_pending_source          bool
	has_pending_name            bool
}

// new_source_map_generator implements the emit new source map generator operation.
pub fn new_source_map_generator(file string, source_root string, sources_directory_path string, options fs.ComparePathsOptions) SourceMapGenerator {
	return SourceMapGenerator{
		path_options:             options
		file:                     file
		source_root:              source_root
		sources_directory_path:   sources_directory_path
		source_to_source_index:   map[string]int{}
		name_to_name_index:       map[string]int{}
		mappings:                 strings.new_builder(256)
		pending_source_index:     source_index_not_set
		pending_source_line:      -1
		pending_source_character: -1
		pending_name_index:       name_index_not_set
	}
}

@[inline]
fn new_empty_source_map_generator() SourceMapGenerator {
	return SourceMapGenerator{
		source_to_source_index:   map[string]int{}
		name_to_name_index:       map[string]int{}
		mappings:                 strings.new_builder(0)
		pending_source_index:     source_index_not_set
		pending_source_line:      -1
		pending_source_character: -1
		pending_name_index:       name_index_not_set
	}
}

// add_source implements the emit add source operation.
pub fn (mut gen SourceMapGenerator) add_source(file_name string) int {
	source := if gen.sources_directory_path.len > 0 {
		fs.get_relative_path_from_directory(gen.sources_directory_path, file_name, gen.path_options)
	} else {
		fs.normalize_slashes(file_name)
	}
	if idx := gen.source_to_source_index[source] {
		if unsafe { source.str != file_name.str } {
			unsafe { source.free() }
		}
		return idx
	}
	idx := gen.sources.len
	owned_source := if unsafe { source.str == file_name.str } { source.clone() } else { source }
	gen.sources << owned_source
	gen.raw_sources << file_name.clone()
	gen.source_to_source_index[owned_source] = idx
	return idx
}

// set_source_content implements the emit set source content operation.
pub fn (mut gen SourceMapGenerator) set_source_content(source_index int, content string) ! {
	if source_index < 0 || source_index >= gen.sources.len {
		return error('sourceIndex is out of range')
	}
	for gen.sources_content.len <= source_index {
		gen.sources_content << ?string(none)
	}
	if old := gen.sources_content[source_index] {
		unsafe { old.free() }
	}
	gen.sources_content[source_index] = content.clone()
}

// add_name implements the emit add name operation.
pub fn (mut gen SourceMapGenerator) add_name(name string) int {
	if idx := gen.name_to_name_index[name] {
		return idx
	}
	idx := gen.names.len
	owned_name := name.clone()
	gen.names << owned_name
	gen.name_to_name_index[owned_name] = idx
	return idx
}

@[inline]
fn (gen &SourceMapGenerator) is_new_generated_position(generated_line int, generated_character int) bool {
	return !gen.has_pending || gen.pending_generated_line != generated_line
		|| gen.pending_generated_character != generated_character
}

@[inline]
fn (gen &SourceMapGenerator) is_backtracking_source_position(source_index int, source_line int, source_character int) bool {
	return source_index != source_index_not_set && source_line >= 0 && source_character >= 0
		&& gen.pending_source_index == source_index
		&& (gen.pending_source_line > source_line
			|| (gen.pending_source_line == source_line && gen.pending_source_character > source_character))
}

@[inline]
fn (gen &SourceMapGenerator) should_commit_mapping() bool {
	return gen.has_pending && (!gen.has_last || gen.last_generated_line != gen.pending_generated_line
		|| gen.last_generated_character != gen.pending_generated_character
		|| gen.last_source_index != gen.pending_source_index
		|| gen.last_source_line != gen.pending_source_line
		|| gen.last_source_character != gen.pending_source_character
		|| gen.last_name_index != gen.pending_name_index)
}

// encode_vlq_into implements the emit encode vlq into operation.
pub fn encode_vlq_into(mut sb strings.Builder, in_value int) {
	mut v := if in_value < 0 { ((-in_value) << 1) + 1 } else { in_value << 1 }
	for {
		mut digit := v & 31
		v = v >> 5
		if v > 0 {
			digit |= 32
		}
		sb.write_u8(vlq_base64_chars[digit])
		if v <= 0 {
			break
		}
	}
}

// encode_vlq implements the emit encode vlq operation.
pub fn encode_vlq(in_value int) string {
	mut sb := strings.new_builder(8)
	encode_vlq_into(mut sb, in_value)
	return unsafe { sb.str_and_free() }
}

fn decode_base64_digit(ch u8) int {
	if ch >= `A` && ch <= `Z` {
		return int(ch - `A`)
	}
	if ch >= `a` && ch <= `z` {
		return int(ch - `a`) + 26
	}
	if ch >= `0` && ch <= `9` {
		return int(ch - `0`) + 52
	}
	if ch == `+` {
		return 62
	}
	if ch == `/` {
		return 63
	}
	return -1
}

// decode_vlq_at implements the emit decode vlq at operation.
pub fn decode_vlq_at(s string, start int) (int, int, bool) {
	if start >= s.len {
		return 0, start, false
	}
	mut result := 0
	mut shift := 0
	mut pos := start
	for pos < s.len {
		digit := decode_base64_digit(s[pos])
		if digit < 0 {
			return 0, pos, false
		}
		pos++
		cont := (digit & 32) != 0
		result += (digit & 31) << shift
		shift += 5
		if !cont {
			neg := (result & 1) == 1
			val := result >> 1
			return if neg { -val } else { val }, pos, true
		}
	}
	return 0, pos, false
}

// decode_mappings implements the emit decode mappings operation.
pub fn decode_mappings(mappings string) []DecodedMapping {
	mut out := []DecodedMapping{}
	if mappings == '' {
		return out
	}
	mut gen_line := 0
	mut gen_col := 0
	mut src_idx := 0
	mut src_line := 0
	mut src_col := 0
	mut name_idx := 0
	mut i := 0
	for i < mappings.len {
		ch := mappings[i]
		if ch == `;` {
			gen_line++
			gen_col = 0
			i++
			continue
		}
		if ch == `,` {
			i++
			continue
		}
		d_gen_col, p1, ok1 := decode_vlq_at(mappings, i)
		if !ok1 {
			break
		}
		i = p1
		gen_col += d_gen_col
		mut has_source := false
		mut has_name := false
		if i < mappings.len && mappings[i] != `,` && mappings[i] != `;` {
			d_src, p2, ok2 := decode_vlq_at(mappings, i)
			d_sline, p3, ok3 := decode_vlq_at(mappings, p2)
			d_scol, p4, ok4 := decode_vlq_at(mappings, p3)
			if ok2 && ok3 && ok4 {
				src_idx += d_src
				src_line += d_sline
				src_col += d_scol
				has_source = true
				i = p4
				if i < mappings.len && mappings[i] != `,` && mappings[i] != `;` {
					d_name, p5, ok5 := decode_vlq_at(mappings, i)
					if ok5 {
						name_idx += d_name
						has_name = true
						i = p5
					}
				}
			}
		}
		out << DecodedMapping{
			generated_line:   gen_line
			generated_column: gen_col
			source_index:     src_idx
			source_line:      src_line
			source_column:    src_col
			name_index:       name_idx
			has_source:       has_source
			has_name:         has_name
		}
	}
	return out
}

fn (mut gen SourceMapGenerator) commit_pending_mapping() {
	if !gen.should_commit_mapping() {
		return
	}
	if gen.last_generated_line < gen.pending_generated_line {
		for gen.last_generated_line < gen.pending_generated_line {
			gen.mappings.write_u8(`;`)
			gen.last_generated_line++
		}
		gen.last_generated_character = 0
	} else {
		if gen.last_generated_line != gen.pending_generated_line {
			panic('generatedLine cannot backtrack')
		}
		if gen.has_last {
			gen.mappings.write_u8(`,`)
		}
	}

	encode_vlq_into(mut gen.mappings, gen.pending_generated_character - gen.last_generated_character)
	gen.last_generated_character = gen.pending_generated_character

	if gen.has_pending_source {
		encode_vlq_into(mut gen.mappings, gen.pending_source_index - gen.last_source_index)
		gen.last_source_index = gen.pending_source_index

		encode_vlq_into(mut gen.mappings, gen.pending_source_line - gen.last_source_line)
		gen.last_source_line = gen.pending_source_line

		encode_vlq_into(mut gen.mappings, gen.pending_source_character - gen.last_source_character)
		gen.last_source_character = gen.pending_source_character

		if gen.has_pending_name {
			encode_vlq_into(mut gen.mappings, gen.pending_name_index - gen.last_name_index)
			gen.last_name_index = gen.pending_name_index
		}
	}
	gen.has_last = true
}

fn (mut gen SourceMapGenerator) add_mapping(generated_line int, generated_character int, source_index int, source_line int, source_character int, name_index int) {
	if gen.is_new_generated_position(generated_line, generated_character)
		|| gen.is_backtracking_source_position(source_index, source_line, source_character) {
		gen.commit_pending_mapping()
		gen.pending_generated_line = generated_line
		gen.pending_generated_character = generated_character
		gen.has_pending_source = false
		gen.has_pending_name = false
		gen.has_pending = true
	}

	if source_index != source_index_not_set && source_line >= 0 && source_character >= 0 {
		gen.pending_source_index = source_index
		gen.pending_source_line = source_line
		gen.pending_source_character = source_character
		gen.has_pending_source = true
		if name_index != name_index_not_set {
			gen.pending_name_index = name_index
			gen.has_pending_name = true
		}
	}
}

// add_generated_mapping implements the emit add generated mapping operation.
pub fn (mut gen SourceMapGenerator) add_generated_mapping(generated_line int, generated_character int) ! {
	if generated_line < gen.pending_generated_line {
		return error('generatedLine cannot backtrack')
	}
	if generated_character < 0 {
		return error('generatedCharacter cannot be negative')
	}
	gen.add_mapping(generated_line, generated_character, source_index_not_set, -1, -1,
		name_index_not_set)
}

// add_source_mapping implements the emit add source mapping operation.
pub fn (mut gen SourceMapGenerator) add_source_mapping(generated_line int, generated_character int, source_index int, source_line int, source_character int) ! {
	if generated_line < gen.pending_generated_line {
		return error('generatedLine cannot backtrack')
	}
	if generated_character < 0 {
		return error('generatedCharacter cannot be negative')
	}
	if source_index < 0 || source_index >= gen.sources.len {
		return error('sourceIndex is out of range')
	}
	if source_line < 0 || source_character < 0 {
		return error('sourceLine/sourceCharacter cannot be negative')
	}
	gen.add_mapping(generated_line, generated_character, source_index, source_line, source_character,
		name_index_not_set)
}

// add_named_source_mapping implements the emit add named source mapping operation.
pub fn (mut gen SourceMapGenerator) add_named_source_mapping(generated_line int, generated_character int, source_index int, source_line int, source_character int, name_index int) ! {
	if generated_line < gen.pending_generated_line {
		return error('generatedLine cannot backtrack')
	}
	if generated_character < 0 {
		return error('generatedCharacter cannot be negative')
	}
	if source_index < 0 || source_index >= gen.sources.len {
		return error('sourceIndex is out of range')
	}
	if source_line < 0 || source_character < 0 {
		return error('sourceLine/sourceCharacter cannot be negative')
	}
	if name_index < 0 || name_index >= gen.names.len {
		return error('nameIndex is out of range')
	}
	gen.add_mapping(generated_line, generated_character, source_index, source_line, source_character,
		name_index)
}

fn clone_string_array(arr []string) []string {
	mut out := []string{cap: arr.len}
	for s in arr {
		out << s.clone()
	}
	return out
}

fn clone_optional_string_array(arr []?string) []?string {
	mut out := []?string{cap: arr.len}
	for item in arr {
		if s := item {
			out << ?string(s.clone())
		} else {
			out << ?string(none)
		}
	}
	return out
}

// clone_raw_sources returns deep-cloned raw source filenames owned by the caller.
pub fn (gen &SourceMapGenerator) clone_raw_sources() []string {
	return clone_string_array(gen.raw_sources)
}

// raw_source_map implements the emit raw source map operation.
pub fn (mut gen SourceMapGenerator) raw_source_map() RawSourceMap {
	gen.commit_pending_mapping()
	return RawSourceMap{
		version:         3
		file:            gen.file.clone()
		source_root:     gen.source_root.clone()
		sources:         clone_string_array(gen.sources)
		names:           clone_string_array(gen.names)
		mappings:        gen.mappings.str()
		sources_content: clone_optional_string_array(gen.sources_content)
	}
}

// append_json_string implements the emit append json string operation.
pub fn append_json_string(mut sb strings.Builder, s string) {
	sb.write_u8(`"`)
	for i := 0; i < s.len; i++ {
		b := s[i]
		match b {
			`"` { sb.write_string('\\"') }
			`\\` { sb.write_string('\\\\') }
			`\b` { sb.write_string('\\b') }
			`\f` { sb.write_string('\\f') }
			`\n` { sb.write_string('\\n') }
			`\r` { sb.write_string('\\r') }
			`\t` { sb.write_string('\\t') }
			else {
				if b < 0x20 {
					sb.write_string('\\u00')
					hex := '0123456789abcdef'
					sb.write_u8(hex[b >> 4])
					sb.write_u8(hex[b & 0xf])
				} else {
					sb.write_u8(b)
				}
			}
		}
	}
	sb.write_u8(`"`)
}

// to_json implements the emit to json operation.
pub fn (mut gen SourceMapGenerator) to_json() string {
	gen.commit_pending_mapping()
	mappings := gen.mappings.str()
	mut sb := strings.new_builder(256 + mappings.len)
	sb.write_string('{"version":3,"file":')
	append_json_string(mut sb, gen.file)
	if gen.source_root.len > 0 {
		sb.write_string(',"sourceRoot":')
		append_json_string(mut sb, gen.source_root)
	}
	sb.write_string(',"sources":[')
	for i, s in gen.sources {
		if i > 0 {
			sb.write_u8(`,`)
		}
		append_json_string(mut sb, s)
	}
	sb.write_string('],"names":[')
	for i, n in gen.names {
		if i > 0 {
			sb.write_u8(`,`)
		}
		append_json_string(mut sb, n)
	}
	sb.write_string('],"mappings":')
	append_json_string(mut sb, mappings)
	if gen.sources_content.len > 0 {
		sb.write_string(',"sourcesContent":[')
		for i, c in gen.sources_content {
			if i > 0 {
				sb.write_u8(`,`)
			}
			if content := c {
				append_json_string(mut sb, content)
			} else {
				sb.write_string('null')
			}
		}
		sb.write_u8(`]`)
	}
	sb.write_u8(`}`)
	unsafe {
		mappings.free()
	}
	return unsafe { sb.str_and_free() }
}

// free releases the source map generator's builder and lookup tables.
pub fn (mut gen SourceMapGenerator) free() {
	unsafe {
		gen.mappings.free()
		gen.source_to_source_index.free()
		gen.name_to_name_index.free()
		gen.sources.free()
		gen.raw_sources.free()
		gen.names.free()
		gen.sources_content.free()
	}
}

// base64_data_url implements the emit base64 data url operation.
pub fn (mut gen SourceMapGenerator) base64_data_url() string {
	json_str := gen.to_json()
	encoded := base64.encode_str(json_str)
	unsafe {
		json_str.free()
	}
	out := 'data:application/json;base64,' + encoded
	unsafe {
		encoded.free()
	}
	return out
}
