module module

import fs
import mem
import strconv
import sync
import sync.stdatomic

pub const ts_version_string = '7.2.0'
pub const ts_version_major_minor = '7.2'

// ============================================================================
// Pure-V Semver Version & Range Matcher (TS7 typesVersions & types@<range>)
// ============================================================================

pub struct SemverVersion {
pub:
	major      u32
	minor      u32
	patch      u32
	prerelease []string
	build      []string
}

pub fn (v SemverVersion) str() string {
	mut base := '${v.major}.${v.minor}.${v.patch}'
	if v.prerelease.len > 0 {
		base += '-' + v.prerelease.join('.')
	}
	if v.build.len > 0 {
		base += '+' + v.build.join('.')
	}
	return base
}

pub fn (v SemverVersion) increment_major() SemverVersion {
	return SemverVersion{
		major: v.major + 1
	}
}

pub fn (v SemverVersion) increment_minor() SemverVersion {
	return SemverVersion{
		major: v.major
		minor: v.minor + 1
	}
}

pub fn (v SemverVersion) increment_patch() SemverVersion {
	return SemverVersion{
		major: v.major
		minor: v.minor
		patch: v.patch + 1
	}
}

pub fn (a SemverVersion) compare(b SemverVersion) int {
	if a.major != b.major {
		return if a.major < b.major { -1 } else { 1 }
	}
	if a.minor != b.minor {
		return if a.minor < b.minor { -1 } else { 1 }
	}
	if a.patch != b.patch {
		return if a.patch < b.patch { -1 } else { 1 }
	}
	return compare_prerelease_list(a.prerelease, b.prerelease)
}

fn compare_prerelease_list(left []string, right []string) int {
	if left.len == 0 && right.len == 0 {
		return 0
	}
	if left.len == 0 {
		return 1
	}
	if right.len == 0 {
		return -1
	}
	n := if left.len < right.len { left.len } else { right.len }
	for i in 0 .. n {
		c := compare_prerelease_id(left[i], right[i])
		if c != 0 {
			return c
		}
	}
	if left.len < right.len {
		return -1
	}
	if left.len > right.len {
		return 1
	}
	return 0
}

fn is_numeric_ident(s string) bool {
	if s.len == 0 {
		return false
	}
	if s.len > 1 && s[0] == `0` {
		return false
	}
	for i in 0 .. s.len {
		if s[i] < `0` || s[i] > `9` {
			return false
		}
	}
	return true
}

fn compare_prerelease_id(left string, right string) int {
	if left == right {
		return 0
	}
	ln := is_numeric_ident(left)
	rn := is_numeric_ident(right)
	if ln && rn {
		lv := strconv.atoi(left) or { 0 }
		rv := strconv.atoi(right) or { 0 }
		if lv < rv {
			return -1
		}
		if lv > rv {
			return 1
		}
		return 0
	}
	if ln {
		return -1
	}
	if rn {
		return 1
	}
	return if left < right { -1 } else { 1 }
}

struct PartialVersion {
	version   SemverVersion
	major_str string
	minor_str string
	patch_str string
}

fn is_wildcard_str(s string) bool {
	return s == '*' || s == 'x' || s == 'X'
}

fn parse_uint_component(s string) ?u32 {
	if s.len == 0 {
		return none
	}
	if s.len > 1 && s[0] == `0` {
		return none
	}
	for i in 0 .. s.len {
		if s[i] < `0` || s[i] > `9` {
			return none
		}
	}
	v := strconv.atoi(s) or { return none }
	if v < 0 {
		return none
	}
	return u32(v)
}

fn parse_partial_version(text string) ?PartialVersion {
	if text.len == 0 {
		return none
	}
	mut main_part := text
	mut prerelease := []string{}
	mut build := []string{}

	if plus_idx := main_part.index('+') {
		build_str := main_part[plus_idx + 1..]
		if build_str.len == 0 {
			return none
		}
		build = build_str.split('.')
		main_part = main_part[..plus_idx]
	}
	if dash_idx := main_part.index('-') {
		pre_str := main_part[dash_idx + 1..]
		if pre_str.len == 0 {
			return none
		}
		prerelease = pre_str.split('.')
		main_part = main_part[..dash_idx]
	}

	parts := main_part.split('.')
	if parts.len < 1 || parts.len > 3 {
		return none
	}
	major_str := parts[0]
	minor_str := if parts.len >= 2 { parts[1] } else { '*' }
	patch_str := if parts.len >= 3 { parts[2] } else { '*' }

	mut maj := u32(0)
	mut min := u32(0)
	mut pat := u32(0)
	if !is_wildcard_str(major_str) {
		maj = parse_uint_component(major_str) or { return none }
		if !is_wildcard_str(minor_str) {
			min = parse_uint_component(minor_str) or { return none }
			if !is_wildcard_str(patch_str) {
				pat = parse_uint_component(patch_str) or { return none }
			}
		}
	}

	return PartialVersion{
		version:   SemverVersion{
			major:      maj
			minor:      min
			patch:      pat
			prerelease: prerelease
			build:      build
		}
		major_str: major_str
		minor_str: minor_str
		patch_str: patch_str
	}
}

pub fn try_parse_version(text string) ?SemverVersion {
	p := parse_partial_version(text.trim_space()) or { return none }
	if is_wildcard_str(p.major_str) || is_wildcard_str(p.minor_str) || is_wildcard_str(p.patch_str) {
		// Allow X or X.Y as X.0.0 / X.Y.0 if no wildcard chars
		if p.major_str == '*' || p.major_str == 'x' || p.major_str == 'X' {
			return none
		}
		if p.minor_str == 'x' || p.minor_str == 'X' || p.patch_str == 'x' || p.patch_str == 'X' {
			return none
		}
	}
	return p.version
}

enum ComparatorOp as u8 {
	lt
	le
	eq
	ge
	gt
}

struct VersionComparator {
	op      ComparatorOp
	operand SemverVersion
}

pub struct SemverRange {
	alternatives [][]VersionComparator
}

pub fn (r &SemverRange) test(ver SemverVersion) bool {
	if r.alternatives.len == 0 {
		return true
	}
	for alt in r.alternatives {
		mut ok := true
		for comp in alt {
			c := ver.compare(comp.operand)
			matched := match comp.op {
				.lt { c < 0 }
				.le { c <= 0 }
				.eq { c == 0 }
				.ge { c >= 0 }
				.gt { c > 0 }
			}
			if !matched {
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

pub fn try_parse_version_range(text string) ?SemverRange {
	trimmed := text.trim_space()
	or_parts := trimmed.split('||')
	mut alternatives := [][]VersionComparator{}
	for part in or_parts {
		r := part.trim_space()
		if r == '' {
			continue
		}
		mut comps := []VersionComparator{}
		if hy := r.index(' - ') {
			left := r[..hy].trim_space()
			right := r[hy + 3..].trim_space()
			parsed_hy := parse_hyphen_range(left, right) or { return none }
			comps << parsed_hy
		} else {
			tokens := split_whitespace(r)
			for tok in tokens {
				op, ver_str := split_range_op(tok)
				parsed := parse_comparator(op, ver_str) or { return none }
				comps << parsed
			}
		}
		alternatives << comps
	}
	return SemverRange{
		alternatives: alternatives
	}
}

fn split_whitespace(s string) []string {
	mut out := []string{}
	mut start := -1
	for i in 0 .. s.len {
		is_ws := s[i] == ` ` || s[i] == `\t` || s[i] == `\n` || s[i] == `\r`
		if is_ws {
			if start >= 0 {
				out << s[start..i]
				start = -1
			}
		} else if start < 0 {
			start = i
		}
	}
	if start >= 0 {
		out << s[start..]
	}
	return out
}

fn split_range_op(tok string) (string, string) {
	if tok.starts_with('<=') || tok.starts_with('>=') {
		return tok[..2], tok[2..].trim_space()
	}
	if tok.len > 0 && (tok[0] == `<` || tok[0] == `>` || tok[0] == `=` || tok[0] == `~`
		|| tok[0] == `^`) {
		return tok[..1], tok[1..].trim_space()
	}
	return '', tok
}

fn parse_hyphen_range(left string, right string) ?[]VersionComparator {
	lr := parse_partial_version(left) or { return none }
	rr := parse_partial_version(right) or { return none }
	mut comps := []VersionComparator{}
	if !is_wildcard_str(lr.major_str) {
		comps << VersionComparator{
			op:      .ge
			operand: lr.version
		}
	}
	if !is_wildcard_str(rr.major_str) {
		if is_wildcard_str(rr.minor_str) {
			comps << VersionComparator{
				op:      .lt
				operand: rr.version.increment_major()
			}
		} else if is_wildcard_str(rr.patch_str) {
			comps << VersionComparator{
				op:      .lt
				operand: rr.version.increment_minor()
			}
		} else {
			comps << VersionComparator{
				op:      .le
				operand: rr.version
			}
		}
	}
	return comps
}

fn parse_comparator(op string, ver_str string) ?[]VersionComparator {
	p := parse_partial_version(ver_str) or { return none }
	mut res := []VersionComparator{}
	if is_wildcard_str(p.major_str) {
		if op == '<' || op == '>' {
			res << VersionComparator{
				op:      .lt
				operand: SemverVersion{
					prerelease: ['0']
				}
			}
		}
		return res
	}
	match op {
		'~' {
			second := if is_wildcard_str(p.minor_str) {
				p.version.increment_major()
			} else {
				p.version.increment_minor()
			}
			res << VersionComparator{.ge, p.version}
			res << VersionComparator{.lt, second}
		}
		'^' {
			second := if p.version.major > 0 || is_wildcard_str(p.minor_str) {
				p.version.increment_major()
			} else if p.version.minor > 0 || is_wildcard_str(p.patch_str) {
				p.version.increment_minor()
			} else {
				p.version.increment_patch()
			}
			res << VersionComparator{.ge, p.version}
			res << VersionComparator{.lt, second}
		}
		'<', '>=' {
			mut v := p.version
			if is_wildcard_str(p.minor_str) || is_wildcard_str(p.patch_str) {
				v = SemverVersion{
					major:      v.major
					minor:      v.minor
					patch:      v.patch
					prerelease: ['0']
					build:      v.build
				}
			}
			res << VersionComparator{if op == '<' { ComparatorOp.lt } else { ComparatorOp.ge }, v}
		}
		'<=', '>' {
			mut v := p.version
			mut final_op := if op == '<=' { ComparatorOp.le } else { ComparatorOp.gt }
			if is_wildcard_str(p.minor_str) {
				final_op = if op == '<=' { ComparatorOp.lt } else { ComparatorOp.ge }
				inc := v.increment_major()
				v = SemverVersion{
					major:      inc.major
					prerelease: ['0']
				}
			} else if is_wildcard_str(p.patch_str) {
				final_op = if op == '<=' { ComparatorOp.lt } else { ComparatorOp.ge }
				inc := v.increment_minor()
				v = SemverVersion{
					major:      inc.major
					minor:      inc.minor
					prerelease: ['0']
				}
			}
			res << VersionComparator{final_op, v}
		}
		'=', '' {
			if is_wildcard_str(p.minor_str) || is_wildcard_str(p.patch_str) {
				first := SemverVersion{
					major:      p.version.major
					minor:      p.version.minor
					patch:      p.version.patch
					prerelease: ['0']
				}
				inc := if is_wildcard_str(p.minor_str) {
					p.version.increment_major()
				} else {
					p.version.increment_minor()
				}
				second := SemverVersion{
					major:      inc.major
					minor:      inc.minor
					patch:      inc.patch
					prerelease: ['0']
				}
				res << VersionComparator{.ge, first}
				res << VersionComparator{.lt, second}
			} else {
				res << VersionComparator{.eq, p.version}
			}
		}
		else {
			return none
		}
	}
	return res
}

pub fn get_ts_semver_version() SemverVersion {
	return SemverVersion{
		major: 7
		minor: 2
		patch: 0
	}
}

// ============================================================================
// Package.json Field Types & Exports/Imports
// ============================================================================

pub struct ExpectedString {
pub mut:
	present     bool
	is_null     bool
	valid       bool
	actual_type string
	value       string
}

pub fn (e &ExpectedString) get_value() (string, bool) {
	return e.value, e.valid
}

pub struct ExpectedStringMap {
pub mut:
	present     bool
	is_null     bool
	valid       bool
	actual_type string
	value       map[string]string
}

pub fn (e &ExpectedStringMap) get_value() (map[string]string, bool) {
	return e.value, e.valid
}

pub enum ExportsObjectKind as u8 {
	unknown
	subpaths
	conditions
	imports
	invalid
}

pub fn classify_exports_or_imports(v &JsonValue) ExportsObjectKind {
	if v.kind != .object_kind {
		return .unknown
	}
	if v.properties.len == 0 {
		return .conditions
	}
	mut seen_dot := false
	mut seen_hash := false
	mut seen_other := false
	for prop in v.properties {
		k := prop.key
		if k.len > 0 {
			if k[0] == `.` {
				seen_dot = true
			} else if k[0] == `#` {
				seen_hash = true
			} else {
				seen_other = true
			}
			if seen_other && (seen_dot || seen_hash) {
				return .invalid
			}
		}
	}
	if seen_dot {
		return .subpaths
	}
	if seen_hash {
		return .imports
	}
	return .conditions
}

pub struct VersionPaths {
pub mut:
	version string
	paths   OrderedPaths
	exists  bool
}

pub struct PackageJsonFields {
pub mut:
	name                  ExpectedString
	version               ExpectedString
	pkg_type              ExpectedString
	tsconfig              ExpectedString
	main                  ExpectedString
	module_field          ExpectedString
	types                 ExpectedString
	typings               ExpectedString
	side_effects          JsonValue
	types_versions        JsonValue
	imports               JsonValue
	exports               JsonValue
	dependencies          ExpectedStringMap
	dev_dependencies      ExpectedStringMap
	peer_dependencies     ExpectedStringMap
	optional_dependencies ExpectedStringMap
}

pub fn (df &PackageJsonFields) has_dependency(name string) bool {
	if df.dependencies.valid && name in df.dependencies.value {
		return true
	}
	if df.dev_dependencies.valid && name in df.dev_dependencies.value {
		return true
	}
	if df.peer_dependencies.valid && name in df.peer_dependencies.value {
		return true
	}
	if df.optional_dependencies.valid && name in df.optional_dependencies.value {
		return true
	}
	return false
}

@[heap]
pub struct PackageJson {
pub mut:
	fields               PackageJsonFields
	parseable            bool
	version_paths_loaded bool
	version_paths        VersionPaths
	version_traces       []TraceEntry
	peer_deps_loaded     bool
	peer_deps_str        string
	export_keys_loaded   bool
	export_key_indices   []int
	import_keys_loaded   bool
	import_key_indices   []int
	cleared              bool
	mu                   sync.Mutex
}

fn compute_sorted_pattern_indices(lookup_table &JsonValue) []int {
	mut indices := []int{cap: lookup_table.properties.len}
	for i, prop in lookup_table.properties {
		k := prop.key
		if k.count('*') == 1 || k.ends_with('/') {
			indices << i
		}
	}
	if indices.len > 1 {
		props := lookup_table.properties
		indices.sort_with_compare(fn [props] (a &int, b &int) int {
			return compare_pattern_keys(props[*a].key, props[*b].key)
		})
	}
	return indices
}

pub fn (mut p PackageJson) get_pattern_indices(is_imports bool) []int {
	p.mu.lock()
	if is_imports {
		if p.import_keys_loaded {
			res := p.import_key_indices
			p.mu.unlock()
			return res
		}
		p.import_keys_loaded = true
		p.import_key_indices = compute_sorted_pattern_indices(&p.fields.imports)
		res := p.import_key_indices
		p.mu.unlock()
		return res
	}
	if p.export_keys_loaded {
		res := p.export_key_indices
		p.mu.unlock()
		return res
	}
	p.export_keys_loaded = true
	p.export_key_indices = compute_sorted_pattern_indices(&p.fields.exports)
	res := p.export_key_indices
	p.mu.unlock()
	return res
}

fn free_expected_string_map(mut m ExpectedStringMap) {
	if m.value.len > 0 {
		for _, v in m.value {
			unsafe {
				if v.len > 0 {
					v.free()
				}
			}
		}
	}
	unsafe {
		m.value.free()
	}
	m.value = map[string]string{}
	m.valid = false
}

pub fn free_package_json(mut p PackageJson) {
	p.mu.lock()
	if p.cleared {
		p.mu.unlock()
		return
	}
	p.cleared = true
	// Keep fields.name.value, fields.version.value, peer_deps_str intact because PackageId
	// shallow-copies them into ResolvedModule / Program outputs.
	unsafe {
		if p.fields.pkg_type.value.len > 0 {
			p.fields.pkg_type.value.free()
			p.fields.pkg_type.value = ''
		}
		if p.fields.tsconfig.value.len > 0 {
			p.fields.tsconfig.value.free()
			p.fields.tsconfig.value = ''
		}
		if p.fields.main.value.len > 0 {
			p.fields.main.value.free()
			p.fields.main.value = ''
		}
		if p.fields.module_field.value.len > 0 {
			p.fields.module_field.value.free()
			p.fields.module_field.value = ''
		}
		if p.fields.types.value.len > 0 {
			p.fields.types.value.free()
			p.fields.types.value = ''
		}
		if p.fields.typings.value.len > 0 {
			p.fields.typings.value.free()
			p.fields.typings.value = ''
		}
	}
	free_json_value(mut p.fields.side_effects)
	free_json_value(mut p.fields.types_versions)
	free_json_value(mut p.fields.imports)
	free_json_value(mut p.fields.exports)
	free_expected_string_map(mut p.fields.dependencies)
	free_expected_string_map(mut p.fields.dev_dependencies)
	free_expected_string_map(mut p.fields.peer_dependencies)
	free_expected_string_map(mut p.fields.optional_dependencies)
	unsafe {
		// Strings in version_paths (pattern, version, subs elements) alias JsonValue strings
		// already freed by free_json_value(mut p.fields.types_versions), so free array backing only.
		for mut e in p.version_paths.paths.entries {
			if mut subs := e.substitutions {
				(&array(voidptr(&subs))).free()
			}
		}
		(&array(voidptr(&p.version_paths.paths.entries))).free()
		p.version_paths = VersionPaths{}
		for mut t in p.version_traces {
			(&array(voidptr(&t.args))).free()
		}
		(&array(voidptr(&p.version_traces))).free()
		p.version_traces = []TraceEntry{}
		p.export_key_indices.free()
		p.export_key_indices = []int{}
		p.import_key_indices.free()
		p.import_key_indices = []int{}
	}
	p.mu.unlock()
}

pub fn (mut p PackageJson) get_version_paths(mut trace_out []TraceEntry, record_trace bool) VersionPaths {
	p.mu.lock()
	if !p.version_paths_loaded {
		p.version_paths_loaded = true
		p.compute_version_paths()
	}
	vp := p.version_paths
	if !record_trace || p.version_traces.len == 0 {
		p.mu.unlock()
		return vp
	}
	traces := p.version_traces.clone()
	p.mu.unlock()

	for t in traces {
		trace_out << t
	}
	return vp
}

fn (mut p PackageJson) compute_version_paths() {
	tv := p.fields.types_versions
	if tv.kind == .not_present {
		p.version_traces << TraceEntry{
			code: 6100 // 'package.json' does not have a '{0}' field.
			args: ['typesVersions']
		}
		return
	}
	if tv.kind != .object_kind {
		p.version_traces << TraceEntry{
			code: 6105 // Expected type of '{0}' field in 'package.json' to be '{1}', got '{2}'.
			args: ['typesVersions', 'object', tv.kind.str()]
		}
		return
	}
	p.version_traces << TraceEntry{
		code: 6206 // 'package.json' has a 'typesVersions' field with version-specific path mappings.
		args: []string{}
	}
	ts_ver := get_ts_semver_version()
	for prop in tv.properties {
		key := prop.key
		val := prop.value
		key_range := try_parse_version_range(key) or {
			p.version_traces << TraceEntry{
				code: 6209 // 'package.json' has a 'typesVersions' entry '{0}' that is not a valid semver range.
				args: [key]
			}
			continue
		}
		if key_range.test(ts_ver) {
			if val.kind != .object_kind {
				p.version_traces << TraceEntry{
					code: 6105
					args: ["typesVersions['" + key + "']", 'object', val.kind.str()]
				}
				return
			}
			mut op := OrderedPaths{}
			for entry in val.properties {
				if entry.value.kind != .array_kind {
					continue
				}
				mut subs := []string{cap: entry.value.elements.len}
				for elem in entry.value.elements {
					if elem.kind == .string_kind {
						subs << elem.str_val
					}
				}
				op.set(entry.key, subs)
			}
			p.version_paths = VersionPaths{
				version: key
				paths:   op
				exists:  true
			}
			return
		}
	}
	p.version_traces << TraceEntry{
		code: 6207 // 'package.json' has a 'typesVersions' entry that matches version '{0}'. -> fallback mismatch
		args: [ts_version_major_minor]
	}
}

pub fn parse_package_json(data string) (PackageJsonFields, bool) {
	parsed := parse_strict_json(data, 'package.json')
	if parsed.has_errors() || parsed.root.kind != .object_kind {
		return PackageJsonFields{}, false
	}
	mut fields := PackageJsonFields{}
	for prop in parsed.root.properties {
		match prop.key {
			'name' { fields.name = parse_expected_string(prop.value) }
			'version' { fields.version = parse_expected_string(prop.value) }
			'type' { fields.pkg_type = parse_expected_string(prop.value) }
			'tsconfig' { fields.tsconfig = parse_expected_string(prop.value) }
			'main' { fields.main = parse_expected_string(prop.value) }
			'module' { fields.module_field = parse_expected_string(prop.value) }
			'types' { fields.types = parse_expected_string(prop.value) }
			'typings' { fields.typings = parse_expected_string(prop.value) }
			'sideEffects' { fields.side_effects = prop.value }
			'typesVersions' { fields.types_versions = prop.value }
			'imports' { fields.imports = prop.value }
			'exports' { fields.exports = prop.value }
			'dependencies' { fields.dependencies = parse_expected_string_map(prop.value) }
			'devDependencies' { fields.dev_dependencies = parse_expected_string_map(prop.value) }
			'peerDependencies' { fields.peer_dependencies = parse_expected_string_map(prop.value) }
			'optionalDependencies' {
				fields.optional_dependencies = parse_expected_string_map(prop.value)
			}
			else {}
		}
	}
	return fields, true
}

fn parse_expected_string(v JsonValue) ExpectedString {
	if v.kind == .not_present {
		return ExpectedString{}
	}
	if v.kind == .null_kind {
		return ExpectedString{
			present:     true
			is_null:     true
			valid:       false
			actual_type: 'null'
		}
	}
	if v.kind == .string_kind {
		return ExpectedString{
			present:     true
			valid:       true
			actual_type: 'string'
			value:       v.str_val
		}
	}
	return ExpectedString{
		present:     true
		valid:       false
		actual_type: v.kind.str()
	}
}

fn parse_expected_string_map(v JsonValue) ExpectedStringMap {
	if v.kind == .not_present {
		return ExpectedStringMap{}
	}
	if v.kind == .null_kind {
		return ExpectedStringMap{
			present:     true
			is_null:     true
			valid:       false
			actual_type: 'null'
		}
	}
	if v.kind == .object_kind {
		mut m := map[string]string{}
		for prop in v.properties {
			if prop.value.kind == .string_kind {
				m[prop.key] = prop.value.str_val
			}
		}
		return ExpectedStringMap{
			present:     true
			valid:       true
			actual_type: 'object'
			value:       m
		}
	}
	return ExpectedStringMap{
		present:     true
		valid:       false
		actual_type: v.kind.str()
	}
}

// ============================================================================
// Thread-Safe PackageJsonCache
// ============================================================================

@[heap]
pub struct InfoCacheEntry {
pub mut:
	package_directory string
	directory_exists  bool
	dir_state         u8 // 0 = unknown, 1 = confirmed missing dir, 2 = confirmed exists dir
	contents          ?&PackageJson
}

pub fn (e &InfoCacheEntry) exists() bool {
	if _ := e.contents {
		return true
	}
	return false
}

pub fn (e &InfoCacheEntry) with_package_directory(pkg_dir string) &InfoCacheEntry {
	if e.package_directory == pkg_dir {
		return unsafe { e }
	}
	return &InfoCacheEntry{
		package_directory: pkg_dir
		directory_exists:  e.directory_exists
		dir_state:         e.dir_state
		contents:          e.contents
	}
}

const package_json_cache_shards = 16

struct PackageJsonDirItem {
	hash  u64
	dir   string
	next  int             = -1
	entry &InfoCacheEntry = unsafe { nil }
}

struct PackageJsonCacheShard {
mut:
	mu          sync.RwMutex
	cache       map[string]&InfoCacheEntry
	dir_heads   mem.SwissMapU64[int]
	dir_entries []PackageJsonDirItem
}

@[direct_array_access; inline]
fn pkg_json_shard_idx(key string) int {
	mut h := u32(2166136261)
	for i in 0 .. key.len {
		h ^= u32(key[i])
		h *= 16777619
	}
	return int(h & u32(package_json_cache_shards - 1))
}

@[direct_array_access; inline]
fn pkg_json_hash64(s string) u64 {
	mut h := u64(14695981039346656037)
	for i in 0 .. s.len {
		h ^= u64(s[i])
		h *= 1099511628211
	}
	return h
}

@[direct_array_access; inline]
fn is_clean_abs_posix_path(p string) bool {
	if p.len < 2 || p[0] != `/` || p[p.len - 1] == `/` {
		return false
	}
	mut prev_slash := true
	for i in 1 .. p.len {
		c := p[i]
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
			if i + 1 == p.len || p[i + 1] == `/` {
				return false
			}
			if p[i + 1] == `.` && (i + 2 == p.len || p[i + 2] == `/`) {
				return false
			}
		}
		prev_slash = false
	}
	return true
}

@[heap; nocopy]
pub struct PackageJsonCache {
pub:
	current_directory             string
	use_case_sensitive_file_names bool
mut:
	has_path_entries u64
	shards           [package_json_cache_shards]PackageJsonCacheShard
}

pub fn new_package_json_cache(current_dir string, use_case_sensitive bool) &PackageJsonCache {
	return &PackageJsonCache{
		current_directory:             current_dir
		use_case_sensitive_file_names: use_case_sensitive
	}
}

@[inline]
fn (c &PackageJsonCache) normalize_key(package_json_path string) string {
	if c.use_case_sensitive_file_names && is_clean_abs_posix_path(package_json_path) {
		return package_json_path
	}
	return fs.to_path(package_json_path, c.current_directory, c.use_case_sensitive_file_names)
}

pub fn (mut c PackageJsonCache) get(package_json_path string) ?&InfoCacheEntry {
	key := c.normalize_key(package_json_path)
	if stdatomic.load_u64(&c.has_path_entries) != 0 {
		si := pkg_json_shard_idx(key)
		c.shards[si].mu.rlock()
		if entry := c.shards[si].cache[key] {
			c.shards[si].mu.runlock()
			return entry
		}
		c.shards[si].mu.runlock()
	}
	if c.use_case_sensitive_file_names && key.len > 13 && key.ends_with('/package.json') {
		return c.get_by_dir(key[..key.len - 13])
	}
	return none
}

@[inline]
fn pkg_heap_clone(s string) string {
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

pub fn (mut c PackageJsonCache) set(package_json_path string, info &InfoCacheEntry) &InfoCacheEntry {
	stdatomic.store_u64(&c.has_path_entries, 1)
	key := c.normalize_key(package_json_path)
	si := pkg_json_shard_idx(key)
	c.shards[si].mu.lock()
	if existing := c.shards[si].cache[key] {
		c.shards[si].mu.unlock()
		return existing
	}
	c.shards[si].cache[pkg_heap_clone(key)] = info
	c.shards[si].mu.unlock()
	return info
}

// get_by_dir looks up a cached package.json entry directly by package directory.
@[direct_array_access]
pub fn (mut c PackageJsonCache) get_by_dir(pkg_dir string) ?&InfoCacheEntry {
	if !c.use_case_sensitive_file_names || !is_clean_abs_posix_path(pkg_dir) {
		return none
	}
	h := pkg_json_hash64(pkg_dir)
	si := int(h & u64(package_json_cache_shards - 1))
	c.shards[si].mu.rlock()
	mut cur := c.shards[si].dir_heads.get_or_default(h, 0)
	for cur != 0 {
		item := &c.shards[si].dir_entries[cur - 1]
		if item.hash == h && item.dir == pkg_dir {
			e := item.entry
			c.shards[si].mu.runlock()
			return e
		}
		cur = item.next + 1
	}
	c.shards[si].mu.runlock()
	return none
}

// set_by_dir caches a package.json entry directly by package directory.
@[direct_array_access]
pub fn (mut c PackageJsonCache) set_by_dir(pkg_dir string, info &InfoCacheEntry) &InfoCacheEntry {
	if !c.use_case_sensitive_file_names || !is_clean_abs_posix_path(pkg_dir) {
		return c.set(fs.combine_path2(pkg_dir, 'package.json'), info)
	}
	h := pkg_json_hash64(pkg_dir)
	si := int(h & u64(package_json_cache_shards - 1))
	c.shards[si].mu.lock()
	head_plus1 := c.shards[si].dir_heads.get_or_default(h, 0)
	mut cur := head_plus1
	for cur != 0 {
		item := &c.shards[si].dir_entries[cur - 1]
		if item.hash == h && item.dir == pkg_dir {
			e := item.entry
			c.shards[si].mu.unlock()
			return e
		}
		cur = item.next + 1
	}
	new_idx := c.shards[si].dir_entries.len
	c.shards[si].dir_entries << PackageJsonDirItem{
		hash:  h
		dir:   pkg_dir
		next:  head_plus1 - 1
		entry: unsafe { info }
	}
	c.shards[si].dir_heads.set(h, new_idx + 1)
	c.shards[si].mu.unlock()
	return info
}

pub fn (mut c PackageJsonCache) clear() {
	stdatomic.store_u64(&c.has_path_entries, 0)
	for i in 0 .. package_json_cache_shards {
		c.shards[i].mu.lock()
		for _, entry in c.shards[i].cache {
			if !isnil(entry) {
				if mut pj := entry.contents {
					free_package_json(mut pj)
				}
			}
		}
		for _, item in c.shards[i].dir_entries {
			if !isnil(item.entry) {
				if mut pj := item.entry.contents {
					free_package_json(mut pj)
				}
			}
		}
		unsafe {
			c.shards[i].cache.free()
			c.shards[i].dir_entries.free()
		}
		c.shards[i].cache = map[string]&InfoCacheEntry{}
		c.shards[i].dir_entries = []PackageJsonDirItem{}
		c.shards[i].dir_heads.free()
		c.shards[i].mu.unlock()
	}
}
