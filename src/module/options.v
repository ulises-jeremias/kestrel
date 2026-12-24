module module

import diag
import fs
import strconv

// ============================================================================
// Tristate & Core Compiler Enums (1:1 TS7 values)
// ============================================================================

pub enum Tristate as u8 {
	unknown  = 0
	ts_false = 1
	ts_true  = 2
}

@[inline]
pub fn bool_to_tristate(b bool) Tristate {
	return if b { Tristate.ts_true } else { Tristate.ts_false }
}

@[inline]
pub fn (t Tristate) is_true() bool {
	return t == .ts_true
}

@[inline]
pub fn (t Tristate) is_true_or_unknown() bool {
	return t == .ts_true || t == .unknown
}

@[inline]
pub fn (t Tristate) is_false() bool {
	return t == .ts_false
}

@[inline]
pub fn (t Tristate) is_false_or_unknown() bool {
	return t == .ts_false || t == .unknown
}

@[inline]
pub fn (t Tristate) is_unknown() bool {
	return t == .unknown
}

@[inline]
pub fn (t Tristate) default_if_unknown(value Tristate) Tristate {
	if t == .unknown {
		return value
	}
	return t
}

pub fn (t Tristate) str() string {
	return match t {
		.unknown { 'TSUnknown' }
		.ts_false { 'TSFalse' }
		.ts_true { 'TSTrue' }
	}
}

pub enum ScriptTarget as int {
	none_  = 0
	es5    = 1
	es2015 = 2
	es2016 = 3
	es2017 = 4
	es2018 = 5
	es2019 = 6
	es2020 = 7
	es2021 = 8
	es2022 = 9
	es2023 = 10
	es2024 = 11
	es2025 = 12
	es2026 = 13
	esnext = 99
	json   = 100
}

pub const script_target_latest = ScriptTarget.esnext
pub const script_target_latest_standard = ScriptTarget.es2026

pub fn (t ScriptTarget) str() string {
	return match t {
		.none_ { 'None' }
		.es5 { 'ES5' }
		.es2015 { 'ES2015' }
		.es2016 { 'ES2016' }
		.es2017 { 'ES2017' }
		.es2018 { 'ES2018' }
		.es2019 { 'ES2019' }
		.es2020 { 'ES2020' }
		.es2021 { 'ES2021' }
		.es2022 { 'ES2022' }
		.es2023 { 'ES2023' }
		.es2024 { 'ES2024' }
		.es2025 { 'ES2025' }
		.es2026 { 'ES2026' }
		.esnext { 'ESNext' }
		.json { 'JSON' }
	}
}

pub enum ModuleKind as int {
	none_    = 0
	commonjs = 1
	amd      = 2
	umd      = 3
	system   = 4
	es2015   = 5
	es2020   = 6
	es2022   = 7
	esnext   = 99
	node16   = 100
	node18   = 101
	node20   = 102
	nodenext = 199
	preserve = 200
}

pub type ResolutionMode = ModuleKind

pub const resolution_mode_none = ResolutionMode.none_
pub const resolution_mode_commonjs = ResolutionMode.commonjs
pub const resolution_mode_esm = ResolutionMode.esnext

pub fn (m ModuleKind) is_non_node_esm() bool {
	return int(m) >= int(ModuleKind.es2015) && int(m) <= int(ModuleKind.esnext)
}

pub fn (m ModuleKind) supports_import_attributes() bool {
	return (int(m) >= int(ModuleKind.node18) && int(m) <= int(ModuleKind.nodenext))
		|| m == .preserve || m == .esnext
}

pub fn (m ModuleKind) supports_deferred_imports() bool {
	return m == .esnext || m == .preserve
}

pub fn (m ModuleKind) supports_source_phase_imports() bool {
	return m == .esnext || m == .nodenext || m == .preserve
}

pub fn (m ModuleKind) str() string {
	return match m {
		.none_ { 'None' }
		.commonjs { 'CommonJS' }
		.amd { 'AMD' }
		.umd { 'UMD' }
		.system { 'System' }
		.es2015 { 'ES2015' }
		.es2020 { 'ES2020' }
		.es2022 { 'ES2022' }
		.esnext { 'ESNext' }
		.node16 { 'Node16' }
		.node18 { 'Node18' }
		.node20 { 'Node20' }
		.nodenext { 'NodeNext' }
		.preserve { 'Preserve' }
	}
}

pub enum ModuleResolutionKind as int {
	unknown  = 0
	classic  = 1
	node10   = 2
	node16   = 3
	nodenext = 99
	bundler  = 100
}

pub fn (r ModuleResolutionKind) str() string {
	return match r {
		.unknown { 'Unknown' }
		.classic { 'Classic' }
		.node10 { 'Node10' }
		.node16 { 'Node16' }
		.nodenext { 'NodeNext' }
		.bundler { 'Bundler' }
	}
}

pub enum ModuleDetectionKind as int {
	none_  = 0
	auto   = 1
	legacy = 2
	force  = 3
}

pub fn (d ModuleDetectionKind) str() string {
	return match d {
		.none_ { 'None' }
		.auto { 'auto' }
		.legacy { 'legacy' }
		.force { 'force' }
	}
}

pub enum NewLineKind as int {
	none_ = 0
	crlf  = 1
	lf    = 2
}

pub fn get_new_line_kind(s string) NewLineKind {
	return match s {
		'\r\n' { .crlf }
		'\n' { .lf }
		else { .none_ }
	}
}

pub fn (n NewLineKind) get_new_line_character() string {
	return if n == .crlf { '\r\n' } else { '\n' }
}

pub enum JsxEmit as int {
	none_        = 0
	preserve     = 1
	react        = 2
	react_native = 3
	react_jsx    = 4
	react_jsxdev = 5
}

pub fn (j JsxEmit) str() string {
	return match j {
		.none_ { 'none' }
		.preserve { 'preserve' }
		.react { 'react' }
		.react_native { 'react-native' }
		.react_jsx { 'react-jsx' }
		.react_jsxdev { 'react-jsxdev' }
	}
}

pub enum ScriptKind as int {
	unknown = 0
	js      = 1
	jsx     = 2
	ts      = 3
	tsx     = 4
	json    = 6
}

pub enum WatchFileKind as int {
	none_                       = 0
	fixed_polling_interval      = 1
	priority_polling_interval   = 2
	dynamic_priority_polling    = 3
	fixed_chunk_size_polling    = 4
	use_fs_events               = 5
	use_fs_events_on_parent_dir = 6
}

pub enum WatchDirectoryKind as int {
	none_                    = 0
	use_fs_events            = 1
	fixed_polling_interval   = 2
	dynamic_priority_polling = 3
	fixed_chunk_size_polling = 4
}

pub enum PollingKind as int {
	none_             = 0
	fixed_interval    = 1
	priority_interval = 2
	dynamic_priority  = 3
	fixed_chunk_size  = 4
}

// ============================================================================
// Structured Option Types
// ============================================================================

pub struct PluginImport {
pub mut:
	name string
}

pub struct ProjectReference {
pub mut:
	path          string
	original_path string
	circular      bool
}

pub fn resolve_project_reference_path(ref &ProjectReference) string {
	return resolve_config_file_name_of_project_reference(ref.path)
}

pub fn resolve_config_file_name_of_project_reference(path string) string {
	if fs.file_extension_is(path, fs.ext_json) {
		return path
	}
	return fs.combine_paths(path, 'tsconfig.json')
}

pub struct TypeAcquisition {
pub mut:
	enable                                  Tristate
	include                                 ?[]string
	exclude                                 ?[]string
	disable_filename_based_type_acquisition Tristate
}

pub struct WatchOptions {
pub mut:
	interval         ?int
	file_kind        WatchFileKind
	directory_kind   WatchDirectoryKind
	fallback_polling PollingKind
	sync_watch_dir   Tristate
	exclude_dir      ?[]string
	exclude_files    ?[]string
}

pub struct BuildOptions {
pub mut:
	dry                  Tristate
	force                Tristate
	verbose              Tristate
	builders             ?int
	stop_build_on_errors Tristate
	clean                Tristate
}

pub struct PathMapping {
pub mut:
	pattern       string
	substitutions ?[]string
}

pub struct OrderedPaths {
pub mut:
	entries []PathMapping
}

pub fn (p &OrderedPaths) len() int {
	return p.entries.len
}

pub fn (p &OrderedPaths) has(key string) bool {
	for e in p.entries {
		if e.pattern == key {
			return true
		}
	}
	return false
}

pub fn (p &OrderedPaths) get(key string) ?[]string {
	for e in p.entries {
		if e.pattern == key {
			return e.substitutions
		}
	}
	return none
}

pub fn (mut p OrderedPaths) set(key string, subs ?[]string) {
	for i in 0 .. p.entries.len {
		if p.entries[i].pattern == key {
			p.entries[i].substitutions = subs
			return
		}
	}
	p.entries << PathMapping{
		pattern:       key
		substitutions: subs
	}
}

pub fn (p &OrderedPaths) clone() OrderedPaths {
	mut cloned := []PathMapping{cap: p.entries.len}
	for e in p.entries {
		mut subs := ?[]string(none)
		if s := e.substitutions {
			subs = s.clone()
		}
		cloned << PathMapping{
			pattern:       e.pattern
			substitutions: subs
		}
	}
	return OrderedPaths{
		entries: cloned
	}
}

pub fn (p &OrderedPaths) equals(other &OrderedPaths) bool {
	if p.entries.len != other.entries.len {
		return false
	}
	for i in 0 .. p.entries.len {
		if p.entries[i].pattern != other.entries[i].pattern {
			return false
		}
		a_subs := p.entries[i].substitutions
		b_subs := other.entries[i].substitutions
		if (a_subs == none) != (b_subs == none) {
			return false
		}
		if a_s := a_subs {
			if b_s := b_subs {
				if a_s != b_s {
					return false
				}
			}
		}
	}
	return true
}

// ============================================================================
// CompilerOptions (Complete TS7 + Kestrel CLI fields)
// ============================================================================

pub struct CompilerOptions {
pub mut:
	allow_js                                       Tristate
	allow_arbitrary_extensions                     Tristate
	allow_importing_ts_extensions                  Tristate
	allow_non_ts_extensions                        Tristate
	allow_umd_global_access                        Tristate
	allow_unreachable_code                         Tristate
	allow_unused_labels                            Tristate
	assume_changes_only_affect_direct_dependencies Tristate
	check_js                                       Tristate
	custom_conditions                              ?[]string
	composite                                      Tristate
	emit_declaration_only                          Tristate
	emit_bom                                       Tristate
	emit_decorator_metadata                        Tristate
	declaration                                    Tristate
	declaration_dir                                string
	declaration_map                                Tristate
	deduplicate_packages                           Tristate
	disable_size_limit                             Tristate
	disable_source_of_project_reference_redirect   Tristate
	disable_solution_searching                     Tristate
	disable_referenced_project_load                Tristate
	erasable_syntax_only                           Tristate
	exact_optional_property_types                  Tristate
	experimental_decorators                        Tristate
	force_consistent_casing_in_file_names          Tristate
	isolated_modules                               Tristate
	isolated_declarations                          Tristate
	ignore_config                                  Tristate
	ignore_deprecations                            string
	import_helpers                                 Tristate
	inline_source_map                              Tristate
	inline_sources                                 Tristate
	init                                           Tristate
	incremental                                    Tristate
	jsx                                            JsxEmit
	jsx_factory                                    string
	jsx_fragment_factory                           string
	jsx_import_source                              string
	lib                                            ?[]string
	lib_replacement                                Tristate
	locale                                         string
	map_root                                       string
	module                                         ModuleKind
	module_resolution                              ModuleResolutionKind
	module_suffixes                                ?[]string
	module_detection                               ModuleDetectionKind
	new_line                                       NewLineKind
	no_emit                                        Tristate
	no_check                                       Tristate
	no_error_truncation                            Tristate
	no_fallthrough_cases_in_switch                 Tristate
	no_implicit_any                                Tristate
	no_implicit_this                               Tristate
	no_implicit_returns                            Tristate
	no_emit_helpers                                Tristate
	no_lib                                         Tristate
	no_property_access_from_index_signature        Tristate
	no_unchecked_indexed_access                    Tristate
	no_emit_on_error                               Tristate
	no_unused_locals                               Tristate
	no_unused_parameters                           Tristate
	no_resolve                                     Tristate
	no_implicit_override                           Tristate
	no_unchecked_side_effect_imports               Tristate
	out_dir                                        string
	paths                                          ?OrderedPaths
	plugins                                        ?[]PluginImport
	preserve_const_enums                           Tristate
	preserve_symlinks                              Tristate
	project                                        string
	resolve_json_module                            Tristate
	resolve_package_json_exports                   Tristate
	resolve_package_json_imports                   Tristate
	remove_comments                                Tristate
	disable_dynamic_import_extension_rewriting     Tristate
	rewrite_relative_import_extensions             Tristate
	react_namespace                                string
	root_dir                                       string
	root_dirs                                      ?[]string
	skip_lib_check                                 Tristate
	stable_type_ordering                           Tristate
	strict                                         Tristate
	strict_bind_call_apply                         Tristate
	strict_builtin_iterator_return                 Tristate
	strict_function_types                          Tristate
	strict_null_checks                             Tristate
	strict_property_initialization                 Tristate
	strip_internal                                 Tristate
	skip_default_lib_check                         Tristate
	source_map                                     Tristate
	source_root                                    string
	suppress_output_path_check                     Tristate
	target                                         ScriptTarget
	trace_resolution                               Tristate
	ts_build_info_file                             string
	type_roots                                     ?[]string
	types                                          ?[]string
	use_define_for_class_fields                    Tristate
	use_unknown_in_catch_variables                 Tristate
	verbatim_module_syntax                         Tristate
	max_node_module_js_depth                       ?int

	// Deprecated fields
	allow_synthetic_default_imports Tristate
	always_strict                   Tristate
	base_url                        string
	downlevel_iteration             Tristate
	es_module_interop               Tristate
	out_file                        string

	// Internal / CLI / Kestrel fields
	config_file_path      string
	no_dts_resolution     Tristate
	paths_base_path       string
	diagnostics           Tristate
	extended_diagnostics  Tristate
	generate_cpu_profile  string
	generate_trace        string
	list_emitted_files    Tristate
	list_files            Tristate
	explain_files         Tristate
	list_files_only       Tristate
	no_emit_for_js_files  Tristate
	preserve_watch_output Tristate
	pretty                Tristate
	version               Tristate
	watch                 Tristate
	show_config           Tristate
	build                 Tristate
	help                  Tristate
	all                   Tristate
	run_external_code     Tristate
	pprof_dir             string
	single_threaded       Tristate
	quiet                 Tristate
	checkers              ?int
	fast                  Tristate
}

pub fn (o &CompilerOptions) get_emit_script_target() ScriptTarget {
	if o.target != .none_ {
		return o.target
	}
	return script_target_latest_standard
}

pub fn (o &CompilerOptions) get_emit_module_kind() ModuleKind {
	if o.module != .none_ {
		return o.module
	}
	target := o.get_emit_script_target()
	if target == .esnext {
		return .esnext
	}
	if int(target) >= int(ScriptTarget.es2022) {
		return .es2022
	}
	if int(target) >= int(ScriptTarget.es2020) {
		return .es2020
	}
	if int(target) >= int(ScriptTarget.es2015) {
		return .es2015
	}
	return .commonjs
}

pub fn (o &CompilerOptions) get_module_resolution_kind() ModuleResolutionKind {
	return match o.module_resolution {
		.unknown, .classic, .node10 {
			match o.get_emit_module_kind() {
				.node16, .node18, .node20 { ModuleResolutionKind.node16 }
				.nodenext { ModuleResolutionKind.nodenext }
				else { ModuleResolutionKind.bundler }
			}
		}
		else {
			o.module_resolution
		}
	}
}

pub fn (o &CompilerOptions) get_emit_module_detection_kind() ModuleDetectionKind {
	if o.module_detection != .none_ {
		return o.module_detection
	}
	m := o.get_emit_module_kind()
	if int(m) >= int(ModuleKind.node16) && int(m) <= int(ModuleKind.nodenext) {
		return .force
	}
	return .auto
}

pub fn (o &CompilerOptions) get_resolve_package_json_exports() bool {
	if o.resolve_package_json_exports != .unknown {
		return o.resolve_package_json_exports == .ts_true
	}
	mr := o.get_module_resolution_kind()
	return mr == .node16 || mr == .nodenext || mr == .bundler
}

pub fn (o &CompilerOptions) get_resolve_package_json_imports() bool {
	if o.resolve_package_json_imports != .unknown {
		return o.resolve_package_json_imports == .ts_true
	}
	mr := o.get_module_resolution_kind()
	return mr == .node16 || mr == .nodenext || mr == .bundler
}

pub fn (o &CompilerOptions) get_allow_importing_ts_extensions() bool {
	return o.allow_importing_ts_extensions.is_true()
		|| o.rewrite_relative_import_extensions.is_true()
}

pub fn (o &CompilerOptions) allow_importing_ts_extensions_from(file_name string) bool {
	return o.get_allow_importing_ts_extensions() || fs.is_declaration_file_name(file_name)
}

pub fn (o &CompilerOptions) get_resolve_json_module() bool {
	if o.resolve_json_module != .unknown {
		return o.resolve_json_module == .ts_true
	}
	m := o.get_emit_module_kind()
	if m == .node20 || m == .nodenext {
		return true
	}
	return o.get_module_resolution_kind() == .bundler
}

pub fn (o &CompilerOptions) should_preserve_const_enums() bool {
	return o.preserve_const_enums == .ts_true || o.get_isolated_modules()
}

pub fn (o &CompilerOptions) get_no_unchecked_side_effect_imports() bool {
	if o.no_unchecked_side_effect_imports != .unknown {
		return o.no_unchecked_side_effect_imports == .ts_true
	}
	return true
}

pub fn (o &CompilerOptions) get_allow_js() bool {
	if o.allow_js != .unknown {
		return o.allow_js == .ts_true
	}
	return o.check_js == .ts_true
}

pub fn (o &CompilerOptions) get_jsx_transform_enabled() bool {
	return o.jsx == .react || o.jsx == .react_jsx || o.jsx == .react_jsxdev
}

pub fn (o &CompilerOptions) get_strict_option_value(value Tristate) bool {
	if value != .unknown {
		return value == .ts_true
	}
	// TS7 strict defaults to true unless explicitly false? Wait: in TS7 compileroptions.go:
	// `self.strict != Tristate::False` -> Wait: let's check whether strict defaults to true in TS6/TS7!
	// In TS7 (options.rt line 417): `self.strict != Tristate::False`!
	return o.strict != .ts_false
}

pub fn (o &CompilerOptions) get_effective_type_roots(current_directory string) ([]string, bool) {
	if tr := o.type_roots {
		return tr.clone(), true
	}
	base_dir := if o.config_file_path != '' {
		fs.get_directory_path(o.config_file_path)
	} else {
		current_directory
	}
	if base_dir == '' {
		return []string{}, false
	}
	mut roots := []string{}
	mut dir := base_dir
	for {
		roots << fs.combine_paths(dir, 'node_modules', '@types')
		parent := fs.get_directory_path(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return roots, false
}

pub fn (o &CompilerOptions) uses_wildcard_types() bool {
	if types := o.types {
		for t in types {
			if t == '*' {
				return true
			}
		}
	}
	return false
}

pub fn (o &CompilerOptions) get_isolated_modules() bool {
	return o.isolated_modules == .ts_true || o.verbatim_module_syntax == .ts_true
}

pub fn (o &CompilerOptions) is_incremental() bool {
	return o.incremental.is_true() || o.composite.is_true()
}

pub fn (o &CompilerOptions) get_emit_standard_class_fields() bool {
	return o.use_define_for_class_fields != .ts_false
		&& int(o.get_emit_script_target()) >= int(ScriptTarget.es2022)
}

pub fn (o &CompilerOptions) get_use_define_for_class_fields() bool {
	if o.use_define_for_class_fields == .unknown {
		return int(o.get_emit_script_target()) >= int(ScriptTarget.es2022)
	}
	return o.use_define_for_class_fields == .ts_true
}

pub fn (o &CompilerOptions) get_emit_declarations() bool {
	return o.declaration.is_true() || o.composite.is_true()
}

pub fn (o &CompilerOptions) get_are_declaration_maps_enabled() bool {
	return o.declaration_map == .ts_true && o.get_emit_declarations()
}

pub fn (o &CompilerOptions) get_paths_base_path(current_directory string) string {
	if p := o.paths {
		if p.len() == 0 {
			return ''
		}
		if o.paths_base_path != '' {
			return o.paths_base_path
		}
		if o.base_url != '' {
			return o.base_url
		}
		return current_directory
	}
	return ''
}

pub fn (o &CompilerOptions) clone() CompilerOptions {
	mut c := *o
	if cc := o.custom_conditions {
		c.custom_conditions = cc.clone()
	}
	if lib := o.lib {
		c.lib = lib.clone()
	}
	if ms := o.module_suffixes {
		c.module_suffixes = ms.clone()
	}
	if p := o.paths {
		c.paths = p.clone()
	}
	if pl := o.plugins {
		c.plugins = pl.clone()
	}
	if rd := o.root_dirs {
		c.root_dirs = rd.clone()
	}
	if tr := o.type_roots {
		c.type_roots = tr.clone()
	}
	if ty := o.types {
		c.types = ty.clone()
	}
	return c
}

// ============================================================================
// OptionDeclaration Metadata Table
// ============================================================================

pub enum OptionKind as u8 {
	string_kind
	number_kind
	boolean_kind
	object_kind
	list_kind
	list_or_element_kind
	enum_kind
}

pub fn (k OptionKind) str() string {
	return match k {
		.string_kind { 'string' }
		.number_kind { 'number' }
		.boolean_kind { 'boolean' }
		.object_kind { 'object' }
		.list_kind { 'Array' }
		.list_or_element_kind { 'string or Array' }
		.enum_kind { 'enum' }
	}
}

pub enum ExtraValidation as u8 {
	none_
	spec
	locale
}

pub struct OptionDeclaration {
pub:
	name                                   string
	short_name                             string
	kind                                   OptionKind
	is_file_path                           bool
	is_tsconfig_only                       bool
	is_command_line_only                   bool
	allow_config_dir_template_substitution bool
	list_preserve_falsy_values             bool
	affects_declaration_path               bool
	affects_program_structure              bool
	affects_semantic_diagnostics           bool
	affects_build_info                     bool
	affects_bind_diagnostics               bool
	affects_source_file                    bool
	affects_module_resolution              bool
	affects_emit                           bool
	allow_js_flag                          bool
	strict_flag                            bool
	min_value                              int
	show_in_simplified_help                bool
	category                               string
	description                            string
	default_value_desc                     string
	extra_validation                       ExtraValidation
	element_kind                           OptionKind = .string_kind
	element_is_file_path                   bool
}

pub const lib_map_entries = [
	['es5', 'lib.es5.d.ts'],
	['es6', 'lib.es2015.d.ts'],
	['es2015', 'lib.es2015.d.ts'],
	['es7', 'lib.es2016.d.ts'],
	['es2016', 'lib.es2016.d.ts'],
	['es2017', 'lib.es2017.d.ts'],
	['es2018', 'lib.es2018.d.ts'],
	['es2019', 'lib.es2019.d.ts'],
	['es2020', 'lib.es2020.d.ts'],
	['es2021', 'lib.es2021.d.ts'],
	['es2022', 'lib.es2022.d.ts'],
	['es2023', 'lib.es2023.d.ts'],
	['es2024', 'lib.es2024.d.ts'],
	['es2025', 'lib.es2025.d.ts'],
	['es2026', 'lib.es2026.d.ts'],
	['esnext', 'lib.esnext.d.ts'],
	['dom', 'lib.dom.d.ts'],
	['dom.iterable', 'lib.dom.iterable.d.ts'],
	['dom.asynciterable', 'lib.dom.asynciterable.d.ts'],
	['webworker', 'lib.webworker.d.ts'],
	['webworker.importscripts', 'lib.webworker.importscripts.d.ts'],
	['webworker.iterable', 'lib.webworker.iterable.d.ts'],
	['webworker.asynciterable', 'lib.webworker.asynciterable.d.ts'],
	['scripthost', 'lib.scripthost.d.ts'],
	['es2015.core', 'lib.es2015.core.d.ts'],
	['es2015.collection', 'lib.es2015.collection.d.ts'],
	['es2015.generator', 'lib.es2015.generator.d.ts'],
	['es2015.iterable', 'lib.es2015.iterable.d.ts'],
	['es2015.promise', 'lib.es2015.promise.d.ts'],
	['es2015.proxy', 'lib.es2015.proxy.d.ts'],
	['es2015.reflect', 'lib.es2015.reflect.d.ts'],
	['es2015.symbol', 'lib.es2015.symbol.d.ts'],
	['es2015.symbol.wellknown', 'lib.es2015.symbol.wellknown.d.ts'],
	['es2016.array.include', 'lib.es2016.array.include.d.ts'],
	['es2016.intl', 'lib.es2016.intl.d.ts'],
	['es2017.arraybuffer', 'lib.es2017.arraybuffer.d.ts'],
	['es2017.date', 'lib.es2017.date.d.ts'],
	['es2017.object', 'lib.es2017.object.d.ts'],
	['es2017.sharedmemory', 'lib.es2017.sharedmemory.d.ts'],
	['es2017.string', 'lib.es2017.string.d.ts'],
	['es2017.intl', 'lib.es2017.intl.d.ts'],
	['es2017.typedarrays', 'lib.es2017.typedarrays.d.ts'],
	['es2018.asyncgenerator', 'lib.es2018.asyncgenerator.d.ts'],
	['es2018.asynciterable', 'lib.es2018.asynciterable.d.ts'],
	['es2018.intl', 'lib.es2018.intl.d.ts'],
	['es2018.promise', 'lib.es2018.promise.d.ts'],
	['es2018.regexp', 'lib.es2018.regexp.d.ts'],
	['es2019.array', 'lib.es2019.array.d.ts'],
	['es2019.object', 'lib.es2019.object.d.ts'],
	['es2019.string', 'lib.es2019.string.d.ts'],
	['es2019.symbol', 'lib.es2019.symbol.d.ts'],
	['es2019.intl', 'lib.es2019.intl.d.ts'],
	['es2020.bigint', 'lib.es2020.bigint.d.ts'],
	['es2020.date', 'lib.es2020.date.d.ts'],
	['es2020.promise', 'lib.es2020.promise.d.ts'],
	['es2020.sharedmemory', 'lib.es2020.sharedmemory.d.ts'],
	['es2020.string', 'lib.es2020.string.d.ts'],
	['es2020.symbol.wellknown', 'lib.es2020.symbol.wellknown.d.ts'],
	['es2020.intl', 'lib.es2020.intl.d.ts'],
	['es2020.number', 'lib.es2020.number.d.ts'],
	['es2021.promise', 'lib.es2021.promise.d.ts'],
	['es2021.string', 'lib.es2021.string.d.ts'],
	['es2021.weakref', 'lib.es2021.weakref.d.ts'],
	['es2021.intl', 'lib.es2021.intl.d.ts'],
	['es2022.array', 'lib.es2022.array.d.ts'],
	['es2022.error', 'lib.es2022.error.d.ts'],
	['es2022.intl', 'lib.es2022.intl.d.ts'],
	['es2022.object', 'lib.es2022.object.d.ts'],
	['es2022.string', 'lib.es2022.string.d.ts'],
	['es2022.regexp', 'lib.es2022.regexp.d.ts'],
	['es2023.array', 'lib.es2023.array.d.ts'],
	['es2023.collection', 'lib.es2023.collection.d.ts'],
	['es2023.intl', 'lib.es2023.intl.d.ts'],
	['es2024.arraybuffer', 'lib.es2024.arraybuffer.d.ts'],
	['es2024.collection', 'lib.es2024.collection.d.ts'],
	['es2024.object', 'lib.es2024.object.d.ts'],
	['es2024.promise', 'lib.es2024.promise.d.ts'],
	['es2024.regexp', 'lib.es2024.regexp.d.ts'],
	['es2024.sharedmemory', 'lib.es2024.sharedmemory.d.ts'],
	['es2024.string', 'lib.es2024.string.d.ts'],
	['es2025.collection', 'lib.es2025.collection.d.ts'],
	['es2025.float16', 'lib.es2025.float16.d.ts'],
	['es2025.intl', 'lib.es2025.intl.d.ts'],
	['es2025.iterator', 'lib.es2025.iterator.d.ts'],
	['es2025.promise', 'lib.es2025.promise.d.ts'],
	['es2025.regexp', 'lib.es2025.regexp.d.ts'],
	['es2026.array', 'lib.es2026.array.d.ts'],
	['es2026.collection', 'lib.es2026.collection.d.ts'],
	['es2026.error', 'lib.es2026.error.d.ts'],
	['es2026.iterator', 'lib.es2026.iterator.d.ts'],
	['es2026.json', 'lib.es2026.json.d.ts'],
	['es2026.math', 'lib.es2026.math.d.ts'],
	['es2026.typedarrays', 'lib.es2026.typedarrays.d.ts'],
	['esnext.asynciterable', 'lib.es2018.asynciterable.d.ts'],
	['esnext.symbol', 'lib.es2019.symbol.d.ts'],
	['esnext.bigint', 'lib.es2020.bigint.d.ts'],
	['esnext.weakref', 'lib.es2021.weakref.d.ts'],
	['esnext.object', 'lib.es2024.object.d.ts'],
	['esnext.regexp', 'lib.es2024.regexp.d.ts'],
	['esnext.string', 'lib.es2024.string.d.ts'],
	['esnext.float16', 'lib.es2025.float16.d.ts'],
	['esnext.array', 'lib.es2026.array.d.ts'],
	['esnext.collection', 'lib.es2026.collection.d.ts'],
	['esnext.error', 'lib.es2026.error.d.ts'],
	['esnext.typedarrays', 'lib.es2026.typedarrays.d.ts'],
	['esnext.iterator', 'lib.esnext.iterator.d.ts'],
	['esnext.promise', 'lib.esnext.promise.d.ts'],
	['esnext.date', 'lib.esnext.date.d.ts'],
	['esnext.decorators', 'lib.esnext.decorators.d.ts'],
	['esnext.disposable', 'lib.esnext.disposable.d.ts'],
	['esnext.intl', 'lib.esnext.intl.d.ts'],
	['esnext.modulesource', 'lib.esnext.modulesource.d.ts'],
	['esnext.sharedmemory', 'lib.esnext.sharedmemory.d.ts'],
	['esnext.temporal', 'lib.esnext.temporal.d.ts'],
	['decorators', 'lib.decorators.d.ts'],
	['decorators.legacy', 'lib.decorators.legacy.d.ts'],
]

pub fn get_lib_file_name(lib_name string) ?string {
	lower := fs.to_file_name_lower_case(lib_name)
	for entry in lib_map_entries {
		if entry[0] == lower || entry[1] == lower {
			return entry[1]
		}
	}
	return none
}

pub fn get_default_lib_file_name(options &CompilerOptions) string {
	return match options.get_emit_script_target() {
		.esnext { 'lib.esnext.full.d.ts' }
		.es2026 { 'lib.es2026.full.d.ts' }
		.es2025 { 'lib.es2025.full.d.ts' }
		.es2024 { 'lib.es2024.full.d.ts' }
		.es2023 { 'lib.es2023.full.d.ts' }
		.es2022 { 'lib.es2022.full.d.ts' }
		.es2021 { 'lib.es2021.full.d.ts' }
		.es2020 { 'lib.es2020.full.d.ts' }
		.es2019 { 'lib.es2019.full.d.ts' }
		.es2018 { 'lib.es2018.full.d.ts' }
		.es2017 { 'lib.es2017.full.d.ts' }
		.es2016 { 'lib.es2016.full.d.ts' }
		.es2015 { 'lib.es6.d.ts' }
		else { 'lib.d.ts' }
	}
}

pub struct EnumEntry {
pub:
	key        string
	value      int
	deprecated bool
}

const enum_entries_target = [
	EnumEntry{'es5', int(ScriptTarget.es5), true},
	EnumEntry{'es6', int(ScriptTarget.es2015), false},
	EnumEntry{'es2015', int(ScriptTarget.es2015), false},
	EnumEntry{'es2016', int(ScriptTarget.es2016), false},
	EnumEntry{'es2017', int(ScriptTarget.es2017), false},
	EnumEntry{'es2018', int(ScriptTarget.es2018), false},
	EnumEntry{'es2019', int(ScriptTarget.es2019), false},
	EnumEntry{'es2020', int(ScriptTarget.es2020), false},
	EnumEntry{'es2021', int(ScriptTarget.es2021), false},
	EnumEntry{'es2022', int(ScriptTarget.es2022), false},
	EnumEntry{'es2023', int(ScriptTarget.es2023), false},
	EnumEntry{'es2024', int(ScriptTarget.es2024), false},
	EnumEntry{'es2025', int(ScriptTarget.es2025), false},
	EnumEntry{'es2026', int(ScriptTarget.es2026), false},
	EnumEntry{'esnext', int(ScriptTarget.esnext), false},
]

const enum_entries_module = [
	EnumEntry{'commonjs', int(ModuleKind.commonjs), false},
	EnumEntry{'amd', int(ModuleKind.amd), true},
	EnumEntry{'system', int(ModuleKind.system), true},
	EnumEntry{'umd', int(ModuleKind.umd), true},
	EnumEntry{'es6', int(ModuleKind.es2015), false},
	EnumEntry{'es2015', int(ModuleKind.es2015), false},
	EnumEntry{'es2020', int(ModuleKind.es2020), false},
	EnumEntry{'es2022', int(ModuleKind.es2022), false},
	EnumEntry{'esnext', int(ModuleKind.esnext), false},
	EnumEntry{'node16', int(ModuleKind.node16), false},
	EnumEntry{'node18', int(ModuleKind.node18), false},
	EnumEntry{'node20', int(ModuleKind.node20), false},
	EnumEntry{'nodenext', int(ModuleKind.nodenext), false},
	EnumEntry{'preserve', int(ModuleKind.preserve), false},
]

const enum_entries_module_resolution = [
	EnumEntry{'node16', int(ModuleResolutionKind.node16), false},
	EnumEntry{'nodenext', int(ModuleResolutionKind.nodenext), false},
	EnumEntry{'bundler', int(ModuleResolutionKind.bundler), false},
	EnumEntry{'classic', int(ModuleResolutionKind.classic), true},
	EnumEntry{'node', int(ModuleResolutionKind.node10), true},
	EnumEntry{'node10', int(ModuleResolutionKind.node10), true},
]

const enum_entries_module_detection = [
	EnumEntry{'auto', int(ModuleDetectionKind.auto), false},
	EnumEntry{'legacy', int(ModuleDetectionKind.legacy), false},
	EnumEntry{'force', int(ModuleDetectionKind.force), false},
]

const enum_entries_jsx = [
	EnumEntry{'preserve', int(JsxEmit.preserve), false},
	EnumEntry{'react-native', int(JsxEmit.react_native), false},
	EnumEntry{'react-jsx', int(JsxEmit.react_jsx), false},
	EnumEntry{'react-jsxdev', int(JsxEmit.react_jsxdev), false},
	EnumEntry{'react', int(JsxEmit.react), false},
]

const enum_entries_new_line = [
	EnumEntry{'crlf', int(NewLineKind.crlf), false},
	EnumEntry{'lf', int(NewLineKind.lf), false},
]

const enum_entries_watch_file = [
	EnumEntry{'fixedpollinginterval', int(WatchFileKind.fixed_polling_interval), false},
	EnumEntry{'prioritypollinginterval', int(WatchFileKind.priority_polling_interval), false},
	EnumEntry{'dynamicprioritypolling', int(WatchFileKind.dynamic_priority_polling), false},
	EnumEntry{'fixedchunksizepolling', int(WatchFileKind.fixed_chunk_size_polling), false},
	EnumEntry{'usefsevents', int(WatchFileKind.use_fs_events), false},
	EnumEntry{'usefseventsonparentdirectory', int(WatchFileKind.use_fs_events_on_parent_dir), false},
]

const enum_entries_watch_directory = [
	EnumEntry{'usefsevents', int(WatchDirectoryKind.use_fs_events), false},
	EnumEntry{'fixedpollinginterval', int(WatchDirectoryKind.fixed_polling_interval), false},
	EnumEntry{'dynamicprioritypolling', int(WatchDirectoryKind.dynamic_priority_polling), false},
	EnumEntry{'fixedchunksizepolling', int(WatchDirectoryKind.fixed_chunk_size_polling), false},
]

const enum_entries_fallback_polling = [
	EnumEntry{'fixedinterval', int(PollingKind.fixed_interval), false},
	EnumEntry{'priorityinterval', int(PollingKind.priority_interval), false},
	EnumEntry{'dynamicpriority', int(PollingKind.dynamic_priority), false},
	EnumEntry{'fixedchunksize', int(PollingKind.fixed_chunk_size), false},
]

pub fn option_enum_entries(option_name string) []EnumEntry {
	return match option_name {
		'target' { enum_entries_target }
		'module' { enum_entries_module }
		'moduleResolution' { enum_entries_module_resolution }
		'moduleDetection' { enum_entries_module_detection }
		'jsx' { enum_entries_jsx }
		'newLine' { enum_entries_new_line }
		'watchFile' { enum_entries_watch_file }
		'watchDirectory' { enum_entries_watch_directory }
		'fallbackPolling' { enum_entries_fallback_polling }
		else { []EnumEntry{} }
	}
}

pub fn lookup_enum_value(option_name string, raw string) ?int {
	key := raw.to_lower()
	for e in option_enum_entries(option_name) {
		if e.key == key {
			return e.value
		}
	}
	return none
}

fn build_enum_valid_keys_uncached(option_name string) string {
	if option_name == 'lib' {
		mut lib_keys := []string{cap: lib_map_entries.len}
		for e in lib_map_entries {
			lib_keys << "'${e[0]}'"
		}
		return lib_keys.join(', ')
	}
	entries := option_enum_entries(option_name)
	mut keys := []string{cap: entries.len}
	for e in entries {
		if !e.deprecated {
			keys << "'${e.key}'"
		}
	}
	return keys.join(', ')
}

pub fn format_enum_valid_keys(option_name string) string {
	if s := cached_option_tables.enum_valid_keys[option_name] {
		return s
	}
	return ''
}

pub fn common_options_with_build() []OptionDeclaration {
	return cached_option_tables.common_decls.clone()
}

fn build_common_options_with_build() []OptionDeclaration {
	return [
		OptionDeclaration{
			name:                    'help'
			short_name:              'h'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			is_command_line_only:    true
			category:                'Command-line Options'
			description:             'Print this message.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                 'help'
			short_name:           '?'
			kind:                 .boolean_kind
			is_command_line_only: true
			category:             'Command-line Options'
			default_value_desc:   'false'
		},
		OptionDeclaration{
			name:                    'watch'
			short_name:              'w'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			is_command_line_only:    true
			category:                'Command-line Options'
			description:             'Watch input files.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:               'preserveWatchOutput'
			kind:               .boolean_kind
			category:           'Output Formatting'
			description:        'Disable wiping the console in watch mode.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'listFiles'
			kind:               .boolean_kind
			category:           'Compiler Diagnostics'
			description:        'Print all of the files read during the compilation.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'explainFiles'
			kind:               .boolean_kind
			category:           'Compiler Diagnostics'
			description:        'Print files read during the compilation including why it was included.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'listEmittedFiles'
			kind:               .boolean_kind
			category:           'Compiler Diagnostics'
			description:        'Print the names of emitted files after a compilation.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                    'pretty'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			category:                'Output Formatting'
			description:             'Enable color and formatting in TypeScript output.'
			default_value_desc:      'true'
		},
		OptionDeclaration{
			name:               'traceResolution'
			kind:               .boolean_kind
			category:           'Compiler Diagnostics'
			description:        'Log paths used during the moduleResolution process.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'diagnostics'
			kind:               .boolean_kind
			category:           'Compiler Diagnostics'
			description:        'Output compiler performance information after building.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'extendedDiagnostics'
			kind:               .boolean_kind
			category:           'Compiler Diagnostics'
			description:        'Output more detailed compiler performance information after building.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                                   'generateCpuProfile'
			kind:                                   .string_kind
			is_file_path:                           true
			allow_config_dir_template_substitution: true
			category:                               'Compiler Diagnostics'
			description:                            'Emit a CPU profile of the compiler run for debugging.'
			default_value_desc:                     'profile.cpuprofile'
		},
		OptionDeclaration{
			name:                                   'generateTrace'
			kind:                                   .string_kind
			is_file_path:                           true
			allow_config_dir_template_substitution: true
			category:                               'Compiler Diagnostics'
			description:                            'Generates an event trace and a list of types.'
		},
		OptionDeclaration{
			name:               'incremental'
			short_name:         'i'
			kind:               .boolean_kind
			category:           'Projects'
			description:        'Save .tsbuildinfo files to allow for incremental compilation of projects.'
			default_value_desc: 'false, unless composite is set'
		},
		OptionDeclaration{
			name:                    'declaration'
			short_name:              'd'
			kind:                    .boolean_kind
			affects_build_info:      true
			show_in_simplified_help: true
			category:                'Emit'
			description:             'Generate .d.ts files from TypeScript and JavaScript files in your project.'
			default_value_desc:      'false, unless composite is set'
		},
		OptionDeclaration{
			name:                    'declarationMap'
			kind:                    .boolean_kind
			affects_build_info:      true
			show_in_simplified_help: true
			category:                'Emit'
			description:             'Create sourcemaps for d.ts files.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                    'emitDeclarationOnly'
			kind:                    .boolean_kind
			affects_build_info:      true
			show_in_simplified_help: true
			category:                'Emit'
			description:             'Only output d.ts files and not JavaScript files.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                    'sourceMap'
			kind:                    .boolean_kind
			affects_build_info:      true
			show_in_simplified_help: true
			category:                'Emit'
			description:             'Create source map files for emitted JavaScript files.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:               'inlineSourceMap'
			kind:               .boolean_kind
			affects_build_info: true
			category:           'Emit'
			description:        'Include sourcemap files inside the emitted JavaScript.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'noCheck'
			kind:               .boolean_kind
			category:           'Compiler Diagnostics'
			description:        'Disable full type checking (only critical parse and emit errors will be reported).'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                      'deduplicatePackages'
			kind:                      .boolean_kind
			affects_program_structure: true
			category:                  'Type Checking'
			description:               'Deduplicate packages with the same name and version.'
			default_value_desc:        'true'
		},
		OptionDeclaration{
			name:                    'noEmit'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			category:                'Emit'
			description:             'Disable emitting files from a compilation.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                         'assumeChangesOnlyAffectDirectDependencies'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_emit:                 true
			affects_build_info:           true
			category:                     'Watch and Build Modes'
			description:                  'Have recompiles in projects that use incremental and watch mode assume that changes within a file will only affect files directly depending on it.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                 'locale'
			kind:                 .string_kind
			is_command_line_only: true
			extra_validation:     .locale
			category:             'Command-line Options'
			description:          'Set the language of the messaging from TypeScript.'
		},
		OptionDeclaration{
			name:        'quiet'
			short_name:  'q'
			kind:        .boolean_kind
			category:    'Command-line Options'
			description: 'Do not print diagnostics.'
		},
		OptionDeclaration{
			name:        'singleThreaded'
			kind:        .boolean_kind
			category:    'Command-line Options'
			description: 'Run in single-threaded mode.'
		},
		OptionDeclaration{
			name:                 'fast'
			kind:                 .boolean_kind
			is_command_line_only: true
			category:             'Command-line Options'
			description:          'Enable shared-store work-stealing type checking.'
			default_value_desc:   'false'
		},
		OptionDeclaration{
			name:         'pprofDir'
			kind:         .string_kind
			is_file_path: true
			category:     'Command-line Options'
			description:  'Generate CPU/memory profiles to the given directory.'
		},
		OptionDeclaration{
			name:               'checkers'
			kind:               .number_kind
			min_value:          1
			category:           'Command-line Options'
			description:        'Set the number of checkers per project.'
			default_value_desc: '4, unless singleThreaded is passed'
		},
		OptionDeclaration{
			name:                 'runExternalCode'
			kind:                 .boolean_kind
			is_command_line_only: true
			category:             'Command-line Options'
			description:          'Allow loading external content mapper plugins.'
			default_value_desc:   'false'
		},
	]
}

pub fn options_declarations() []OptionDeclaration {
	return cached_option_tables.compiler_decls.clone()
}

fn build_compiler_options_declarations(common []OptionDeclaration) []OptionDeclaration {
	mut res := []OptionDeclaration{cap: common.len + 115}
	for c in common {
		res << c
	}
	for d in [
		OptionDeclaration{
			name:                    'all'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			category:                'Command-line Options'
			description:             'Show all compiler options.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                    'version'
			short_name:              'v'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			category:                'Command-line Options'
			description:             'Print the compiler version.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                    'init'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			category:                'Command-line Options'
			description:             'Initializes a TypeScript project and creates a tsconfig.json file.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                    'project'
			short_name:              'p'
			kind:                    .string_kind
			is_file_path:            true
			show_in_simplified_help: true
			category:                'Command-line Options'
			description:             'Compile the project given the path to its configuration file, or to a folder with a tsconfig.json.'
		},
		OptionDeclaration{
			name:                    'showConfig'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			is_command_line_only:    true
			category:                'Command-line Options'
			description:             'Print the final configuration instead of building.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                 'listFilesOnly'
			kind:                 .boolean_kind
			is_command_line_only: true
			category:             'Command-line Options'
			description:          'Print names of files that are part of the compilation and then stop processing.'
			default_value_desc:   'false'
		},
		OptionDeclaration{
			name:                    'ignoreConfig'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			is_command_line_only:    true
			category:                'Command-line Options'
			description:             'Ignore the tsconfig found and build with commandline options and files.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:                      'target'
			short_name:                't'
			kind:                      .enum_kind
			affects_source_file:       true
			affects_module_resolution: true
			affects_emit:              true
			affects_build_info:        true
			show_in_simplified_help:   true
			category:                  'Language and Environment'
			description:               'Set the JavaScript language version for emitted JavaScript and include compatible library declarations.'
			default_value_desc:        'ES2026'
		},
		OptionDeclaration{
			name:                      'module'
			short_name:                'm'
			kind:                      .enum_kind
			affects_module_resolution: true
			affects_emit:              true
			affects_build_info:        true
			show_in_simplified_help:   true
			category:                  'Modules'
			description:               'Specify what module code is generated.'
		},
		OptionDeclaration{
			name:                      'lib'
			kind:                      .list_kind
			element_kind:              .enum_kind
			affects_program_structure: true
			show_in_simplified_help:   true
			category:                  'Language and Environment'
			description:               'Specify a set of bundled library declaration files that describe the target runtime environment.'
		},
		OptionDeclaration{
			name:                    'allowJs'
			kind:                    .boolean_kind
			allow_js_flag:           true
			affects_build_info:      true
			show_in_simplified_help: true
			category:                'JavaScript Support'
			description:             'Allow JavaScript files to be a part of your program.'
			default_value_desc:      'false, unless checkJs is set'
		},
		OptionDeclaration{
			name:                         'checkJs'
			kind:                         .boolean_kind
			affects_module_resolution:    true
			affects_semantic_diagnostics: true
			affects_build_info:           true
			show_in_simplified_help:      true
			category:                     'JavaScript Support'
			description:                  'Enable error reporting in type-checked JavaScript files.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'jsx'
			kind:                         .enum_kind
			affects_source_file:          true
			affects_emit:                 true
			affects_build_info:           true
			affects_module_resolution:    true
			affects_semantic_diagnostics: true
			show_in_simplified_help:      true
			category:                     'Language and Environment'
			description:                  'Specify what JSX code is generated.'
		},
		OptionDeclaration{
			name:                                   'outFile'
			kind:                                   .string_kind
			affects_emit:                           true
			affects_build_info:                     true
			affects_declaration_path:               true
			is_file_path:                           true
			allow_config_dir_template_substitution: true
			show_in_simplified_help:                true
			category:                               'Emit'
			description:                            'Specify a file that bundles all outputs into one JavaScript file.'
		},
		OptionDeclaration{
			name:                                   'outDir'
			kind:                                   .string_kind
			affects_emit:                           true
			affects_build_info:                     true
			affects_declaration_path:               true
			is_file_path:                           true
			allow_config_dir_template_substitution: true
			show_in_simplified_help:                true
			category:                               'Emit'
			description:                            'Specify an output folder for all emitted files.'
		},
		OptionDeclaration{
			name:                                   'rootDir'
			kind:                                   .string_kind
			affects_emit:                           true
			affects_build_info:                     true
			affects_declaration_path:               true
			is_file_path:                           true
			allow_config_dir_template_substitution: true
			category:                               'Modules'
			description:                            'Specify the root folder within your source files.'
		},
		OptionDeclaration{
			name:               'composite'
			kind:               .boolean_kind
			affects_build_info: true
			is_tsconfig_only:   true
			category:           'Projects'
			description:        'Enable constraints that allow a TypeScript project to be used with project references.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                                   'tsBuildInfoFile'
			kind:                                   .string_kind
			affects_emit:                           true
			affects_build_info:                     true
			is_file_path:                           true
			allow_config_dir_template_substitution: true
			category:                               'Projects'
			default_value_desc:                     '.tsbuildinfo'
			description:                            'Specify the path to .tsbuildinfo incremental compilation file.'
		},
		OptionDeclaration{
			name:                    'removeComments'
			kind:                    .boolean_kind
			affects_emit:            true
			affects_build_info:      true
			show_in_simplified_help: true
			category:                'Emit'
			default_value_desc:      'false'
			description:             'Disable emitting comments.'
		},
		OptionDeclaration{
			name:                'importHelpers'
			kind:                .boolean_kind
			affects_emit:        true
			affects_build_info:  true
			affects_source_file: true
			category:            'Emit'
			description:         'Allow importing helper functions from tslib once per project.'
			default_value_desc:  'false'
		},
		OptionDeclaration{
			name:               'downlevelIteration'
			kind:               .boolean_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Emit more compliant, but verbose and less performant JavaScript for iteration.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'isolatedModules'
			kind:               .boolean_kind
			category:           'Interop Constraints'
			description:        'Ensure that each file can be safely transpiled without relying on other imports.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                         'verbatimModuleSyntax'
			kind:                         .boolean_kind
			affects_emit:                 true
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Interop Constraints'
			description:                  'Do not transform or elide any imports or exports not marked as type-only.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'isolatedDeclarations'
			kind:                         .boolean_kind
			affects_build_info:           true
			affects_semantic_diagnostics: true
			category:                     'Interop Constraints'
			description:                  'Require sufficient annotation on exports so other tools can trivially generate declaration files.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'erasableSyntaxOnly'
			kind:                         .boolean_kind
			affects_build_info:           true
			affects_semantic_diagnostics: true
			category:                     'Interop Constraints'
			description:                  'Do not allow runtime constructs that are not part of ECMAScript.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                      'libReplacement'
			kind:                      .boolean_kind
			affects_program_structure: true
			category:                  'Language and Environment'
			description:               'Enable lib replacement.'
			default_value_desc:        'false'
		},
		OptionDeclaration{
			name:                    'strict'
			kind:                    .boolean_kind
			affects_build_info:      true
			show_in_simplified_help: true
			category:                'Type Checking'
			description:             'Enable all strict type-checking options.'
			default_value_desc:      'true'
		},
		OptionDeclaration{
			name:                         'noImplicitAny'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			strict_flag:                  true
			category:                     'Type Checking'
			description:                  'Enable error reporting for expressions and declarations with an implied any type.'
			default_value_desc:           'true, unless strict is false'
		},
		OptionDeclaration{
			name:                         'strictNullChecks'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			strict_flag:                  true
			category:                     'Type Checking'
			description:                  'When type checking, take into account null and undefined.'
			default_value_desc:           'true, unless strict is false'
		},
		OptionDeclaration{
			name:                         'strictFunctionTypes'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			strict_flag:                  true
			category:                     'Type Checking'
			description:                  'When assigning functions, check to ensure parameters and the return values are subtype-compatible.'
			default_value_desc:           'true, unless strict is false'
		},
		OptionDeclaration{
			name:                         'strictBindCallApply'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			strict_flag:                  true
			category:                     'Type Checking'
			description:                  'Check that the arguments for bind, call, and apply methods match the original function.'
			default_value_desc:           'true, unless strict is false'
		},
		OptionDeclaration{
			name:                         'strictPropertyInitialization'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			strict_flag:                  true
			category:                     'Type Checking'
			description:                  'Check for class properties that are declared but not set in the constructor.'
			default_value_desc:           'true, unless strict is false'
		},
		OptionDeclaration{
			name:                         'strictBuiltinIteratorReturn'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			strict_flag:                  true
			category:                     'Type Checking'
			description:                  'Built-in iterators are instantiated with a TReturn type of undefined instead of any.'
			default_value_desc:           'true, unless strict is false'
		},
		OptionDeclaration{
			name:                         'noImplicitThis'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			strict_flag:                  true
			category:                     'Type Checking'
			description:                  'Enable error reporting when this is given the type any.'
			default_value_desc:           'true, unless strict is false'
		},
		OptionDeclaration{
			name:                         'useUnknownInCatchVariables'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			strict_flag:                  true
			category:                     'Type Checking'
			description:                  'Default catch clause variables as unknown instead of any.'
			default_value_desc:           'true, unless strict is false'
		},
		OptionDeclaration{
			name:                'alwaysStrict'
			kind:                .boolean_kind
			affects_source_file: true
			affects_emit:        true
			affects_build_info:  true
			category:            'Type Checking'
			description:         'Ensure use strict is always emitted.'
			default_value_desc:  'true'
		},
		OptionDeclaration{
			name:                         'stableTypeOrdering'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Ensure types are ordered stably and deterministically across compilations.'
			default_value_desc:           'true'
		},
		OptionDeclaration{
			name:                         'noUnusedLocals'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Enable error reporting when local variables are not read.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'noUnusedParameters'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Raise an error when a function parameter is not read.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'exactOptionalPropertyTypes'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Interpret optional property types as written, rather than adding undefined.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'noImplicitReturns'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Enable error reporting for codepaths that do not explicitly return in a function.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'noFallthroughCasesInSwitch'
			kind:                         .boolean_kind
			affects_bind_diagnostics:     true
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Enable error reporting for fallthrough cases in switch statements.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'noUncheckedIndexedAccess'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Add undefined to a type when accessed using an index.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'noImplicitOverride'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Ensure overriding members in derived classes are marked with an override modifier.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'noPropertyAccessFromIndexSignature'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Enforces using indexed accessors for keys declared using an indexed type.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                      'moduleResolution'
			kind:                      .enum_kind
			affects_module_resolution: true
			category:                  'Modules'
			description:               'Specify how TypeScript looks up a file from a given module specifier.'
			default_value_desc:        'nodenext if module is nodenext; node16 if module is node16/node18; otherwise bundler'
		},
		OptionDeclaration{
			name:                                   'baseUrl'
			kind:                                   .string_kind
			affects_module_resolution:              true
			is_file_path:                           true
			allow_config_dir_template_substitution: true
			category:                               'Modules'
			description:                            'Specify the base directory to resolve non-relative module names.'
		},
		OptionDeclaration{
			name:                                   'paths'
			kind:                                   .object_kind
			affects_module_resolution:              true
			allow_config_dir_template_substitution: true
			is_tsconfig_only:                       true
			category:                               'Modules'
			description:                            'Specify a set of entries that re-map imports to additional lookup locations.'
		},
		OptionDeclaration{
			name:                                   'rootDirs'
			kind:                                   .list_kind
			element_kind:                           .string_kind
			element_is_file_path:                   true
			is_tsconfig_only:                       true
			affects_module_resolution:              true
			allow_config_dir_template_substitution: true
			category:                               'Modules'
			description:                            'Allow multiple folders to be treated as one when resolving modules.'
		},
		OptionDeclaration{
			name:                                   'typeRoots'
			kind:                                   .list_kind
			element_kind:                           .string_kind
			element_is_file_path:                   true
			affects_module_resolution:              true
			allow_config_dir_template_substitution: true
			category:                               'Modules'
			description:                            'Specify multiple folders that act like ./node_modules/@types.'
		},
		OptionDeclaration{
			name:                      'types'
			kind:                      .list_kind
			element_kind:              .string_kind
			affects_program_structure: true
			show_in_simplified_help:   true
			category:                  'Modules'
			description:               'Specify type package names to be included without being referenced in a source file.'
		},
		OptionDeclaration{
			name:                         'allowSyntheticDefaultImports'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Interop Constraints'
			description:                  'Allow import x from y when a module does not have a default export.'
			default_value_desc:           'true'
		},
		OptionDeclaration{
			name:                         'esModuleInterop'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_emit:                 true
			affects_build_info:           true
			show_in_simplified_help:      true
			category:                     'Interop Constraints'
			description:                  'Emit additional JavaScript to ease support for importing CommonJS modules.'
			default_value_desc:           'true'
		},
		OptionDeclaration{
			name:               'preserveSymlinks'
			kind:               .boolean_kind
			category:           'Interop Constraints'
			description:        'Disable resolving symlinks to their realpath.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                         'allowUmdGlobalAccess'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Modules'
			description:                  'Allow accessing UMD globals from modules.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                       'moduleSuffixes'
			kind:                       .list_kind
			element_kind:               .string_kind
			list_preserve_falsy_values: true
			affects_module_resolution:  true
			category:                   'Modules'
			description:                'List of file name suffixes to search when resolving a module.'
		},
		OptionDeclaration{
			name:                         'allowImportingTsExtensions'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Modules'
			description:                  'Allow imports to include TypeScript file extensions.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'rewriteRelativeImportExtensions'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Modules'
			description:                  'Rewrite .ts, .tsx, .mts, and .cts file extensions in relative import paths to their JavaScript equivalent.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                      'resolvePackageJsonExports'
			kind:                      .boolean_kind
			affects_module_resolution: true
			category:                  'Modules'
			description:               'Use the package.json exports field when resolving package imports.'
		},
		OptionDeclaration{
			name:                      'resolvePackageJsonImports'
			kind:                      .boolean_kind
			affects_module_resolution: true
			category:                  'Modules'
			description:               'Use the package.json imports field when resolving imports.'
		},
		OptionDeclaration{
			name:                      'customConditions'
			kind:                      .list_kind
			element_kind:              .string_kind
			affects_module_resolution: true
			category:                  'Modules'
			description:               'Conditions to set in addition to the resolver-specific defaults when resolving imports.'
		},
		OptionDeclaration{
			name:                         'noUncheckedSideEffectImports'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Modules'
			description:                  'Check side effect imports.'
			default_value_desc:           'true'
		},
		OptionDeclaration{
			name:               'sourceRoot'
			kind:               .string_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Specify the root path for debuggers to find the reference source code.'
		},
		OptionDeclaration{
			name:               'mapRoot'
			kind:               .string_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Specify the location where debugger should locate map files instead of generated locations.'
		},
		OptionDeclaration{
			name:               'inlineSources'
			kind:               .boolean_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Include source code in the sourcemaps inside the emitted JavaScript.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                         'experimentalDecorators'
			kind:                         .boolean_kind
			affects_emit:                 true
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Language and Environment'
			description:                  'Enable experimental support for legacy experimental decorators.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                         'emitDecoratorMetadata'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_emit:                 true
			affects_build_info:           true
			category:                     'Language and Environment'
			description:                  'Emit design-type metadata for decorated declarations in source files.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:               'jsxFactory'
			kind:               .string_kind
			category:           'Language and Environment'
			description:        'Specify the JSX factory function used when targeting React JSX emit.'
			default_value_desc: 'React.createElement'
		},
		OptionDeclaration{
			name:               'jsxFragmentFactory'
			kind:               .string_kind
			category:           'Language and Environment'
			description:        'Specify the JSX Fragment reference used for fragments when targeting React JSX emit.'
			default_value_desc: 'React.Fragment'
		},
		OptionDeclaration{
			name:                         'jsxImportSource'
			kind:                         .string_kind
			affects_semantic_diagnostics: true
			affects_emit:                 true
			affects_build_info:           true
			affects_module_resolution:    true
			affects_source_file:          true
			category:                     'Language and Environment'
			description:                  'Specify module specifier used to import the JSX factory functions.'
			default_value_desc:           'react'
		},
		OptionDeclaration{
			name:                      'resolveJsonModule'
			kind:                      .boolean_kind
			affects_module_resolution: true
			category:                  'Modules'
			description:               'Enable importing .json files.'
			default_value_desc:        'false'
		},
		OptionDeclaration{
			name:                      'allowArbitraryExtensions'
			kind:                      .boolean_kind
			affects_program_structure: true
			category:                  'Modules'
			description:               'Enable importing files with any extension, provided a declaration file is present.'
			default_value_desc:        'false'
		},
		OptionDeclaration{
			name:               'reactNamespace'
			kind:               .string_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Language and Environment'
			description:        'Specify the object invoked for createElement.'
			default_value_desc: 'React'
		},
		OptionDeclaration{
			name:               'skipDefaultLibCheck'
			kind:               .boolean_kind
			affects_build_info: true
			category:           'Completeness'
			description:        'Skip type checking .d.ts files that are included with TypeScript.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'emitBOM'
			kind:               .boolean_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Emit a UTF-8 Byte Order Mark (BOM) in the beginning of output files.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'newLine'
			kind:               .enum_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Set the newline character for emitting files.'
			default_value_desc: 'lf'
		},
		OptionDeclaration{
			name:                         'noErrorTruncation'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Output Formatting'
			description:                  'Disable truncating types in error messages.'
			default_value_desc:           'false'
		},
		OptionDeclaration{
			name:                      'noLib'
			kind:                      .boolean_kind
			affects_program_structure: true
			category:                  'Language and Environment'
			description:               'Disable including any library files, including the default lib.d.ts.'
			default_value_desc:        'false'
		},
		OptionDeclaration{
			name:                      'noResolve'
			kind:                      .boolean_kind
			affects_module_resolution: true
			category:                  'Modules'
			description:               'Disallow imports, requires or references from expanding the number of files.'
			default_value_desc:        'false'
		},
		OptionDeclaration{
			name:               'stripInternal'
			kind:               .boolean_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Disable emitting declarations that have @internal in their JSDoc comments.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                      'disableSizeLimit'
			kind:                      .boolean_kind
			affects_program_structure: true
			category:                  'Editor Support'
			description:               'Remove the 20mb cap on total source code size for JavaScript files.'
			default_value_desc:        'false'
		},
		OptionDeclaration{
			name:               'disableSourceOfProjectReferenceRedirect'
			kind:               .boolean_kind
			is_tsconfig_only:   true
			category:           'Projects'
			description:        'Disable preferring source files instead of declaration files when referencing composite projects.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'disableSolutionSearching'
			kind:               .boolean_kind
			is_tsconfig_only:   true
			category:           'Projects'
			description:        'Opt a project out of multi-project reference checking when editing.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'disableReferencedProjectLoad'
			kind:               .boolean_kind
			is_tsconfig_only:   true
			category:           'Projects'
			description:        'Reduce the number of projects loaded automatically by TypeScript.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'noEmitHelpers'
			kind:               .boolean_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Disable generating custom helper functions like __extends in compiled output.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'noEmitOnError'
			kind:               .boolean_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Disable emitting files if any type checking errors are reported.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'preserveConstEnums'
			kind:               .boolean_kind
			affects_emit:       true
			affects_build_info: true
			category:           'Emit'
			description:        'Disable erasing const enum declarations in generated code.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                                   'declarationDir'
			kind:                                   .string_kind
			affects_emit:                           true
			affects_build_info:                     true
			affects_declaration_path:               true
			is_file_path:                           true
			allow_config_dir_template_substitution: true
			category:                               'Emit'
			description:                            'Specify the output directory for generated declaration files.'
		},
		OptionDeclaration{
			name:               'skipLibCheck'
			kind:               .boolean_kind
			affects_build_info: true
			category:           'Completeness'
			description:        'Skip type checking all .d.ts files.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:                         'allowUnusedLabels'
			kind:                         .boolean_kind
			affects_bind_diagnostics:     true
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Disable error reporting for unused labels.'
		},
		OptionDeclaration{
			name:                         'allowUnreachableCode'
			kind:                         .boolean_kind
			affects_bind_diagnostics:     true
			affects_semantic_diagnostics: true
			affects_build_info:           true
			category:                     'Type Checking'
			description:                  'Disable error reporting for unreachable code.'
		},
		OptionDeclaration{
			name:                      'forceConsistentCasingInFileNames'
			kind:                      .boolean_kind
			affects_module_resolution: true
			category:                  'Interop Constraints'
			description:               'Ensure that casing is correct in imports.'
			default_value_desc:        'true'
		},
		OptionDeclaration{
			name:                      'maxNodeModuleJsDepth'
			kind:                      .number_kind
			affects_module_resolution: true
			category:                  'JavaScript Support'
			description:               'Specify the maximum folder depth used for checking JavaScript files from node_modules.'
			default_value_desc:        '0'
		},
		OptionDeclaration{
			name:                         'useDefineForClassFields'
			kind:                         .boolean_kind
			affects_semantic_diagnostics: true
			affects_emit:                 true
			affects_build_info:           true
			category:                     'Language and Environment'
			description:                  'Emit ECMAScript-standard-compliant class fields.'
		},
		OptionDeclaration{
			name:             'plugins'
			kind:             .list_kind
			element_kind:     .object_kind
			is_tsconfig_only: true
			category:         'Editor Support'
			description:      'Specify a list of language service plugins to include.'
		},
		OptionDeclaration{
			name:                      'moduleDetection'
			kind:                      .enum_kind
			affects_source_file:       true
			affects_module_resolution: true
			category:                  'Language and Environment'
			description:               'Control what method is used to detect module-format JS files.'
		},
		OptionDeclaration{
			name: 'ignoreDeprecations'
			kind: .string_kind
		},
		OptionDeclaration{
			name: 'allowNonTsExtensions'
			kind: .boolean_kind
		},
		OptionDeclaration{
			name: 'noDtsResolution'
			kind: .boolean_kind
		},
		OptionDeclaration{
			name: 'noEmitForJsFiles'
			kind: .boolean_kind
		},
		OptionDeclaration{
			name: 'suppressOutputPathCheck'
			kind: .boolean_kind
		},
		OptionDeclaration{
			name: 'disableDynamicImportExtensionRewriting'
			kind: .boolean_kind
		},
	]! {
		res << d
	}
	return res
}

pub fn build_options_declarations() []OptionDeclaration {
	return cached_option_tables.build_decls.clone()
}

pub fn options_for_build() []OptionDeclaration {
	return cached_option_tables.build_only_decls.clone()
}

fn build_options_for_build() []OptionDeclaration {
	return [
		OptionDeclaration{
			name:                    'build'
			short_name:              'b'
			kind:                    .boolean_kind
			show_in_simplified_help: true
			category:                'Command-line Options'
			description:             'Build one or more projects and their dependencies, if out of date.'
			default_value_desc:      'false'
		},
		OptionDeclaration{
			name:               'verbose'
			short_name:         'v'
			kind:               .boolean_kind
			category:           'Command-line Options'
			description:        'Enable verbose logging.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'dry'
			short_name:         'd'
			kind:               .boolean_kind
			category:           'Command-line Options'
			description:        'Show what would be built (or deleted, if specified with --clean).'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'force'
			short_name:         'f'
			kind:               .boolean_kind
			category:           'Command-line Options'
			description:        'Build all projects, including those that appear to be up to date.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'clean'
			kind:               .boolean_kind
			category:           'Command-line Options'
			description:        'Delete the outputs of all projects.'
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:               'builders'
			kind:               .number_kind
			min_value:          1
			category:           'Command-line Options'
			description:        'Set the number of projects to build concurrently.'
			default_value_desc: '4, unless singleThreaded is passed'
		},
		OptionDeclaration{
			name:               'stopBuildOnErrors'
			kind:               .boolean_kind
			category:           'Command-line Options'
			description:        'Skip building downstream projects on error in upstream project.'
			default_value_desc: 'false'
		},
	]
}

pub fn watch_options_declarations() []OptionDeclaration {
	return cached_option_tables.watch_decls.clone()
}

fn build_watch_options_declarations() []OptionDeclaration {
	return [
		OptionDeclaration{
			name:     'watchInterval'
			kind:     .number_kind
			category: 'Watch and Build Modes'
		},
		OptionDeclaration{
			name:        'watchFile'
			kind:        .enum_kind
			category:    'Watch and Build Modes'
			description: 'Specify how the TypeScript watch mode works.'
		},
		OptionDeclaration{
			name:        'watchDirectory'
			kind:        .enum_kind
			category:    'Watch and Build Modes'
			description: 'Specify how directories are watched on systems that lack recursive file-watching functionality.'
		},
		OptionDeclaration{
			name:        'fallbackPolling'
			kind:        .enum_kind
			category:    'Watch and Build Modes'
			description: 'Specify what approach the watcher should use if the system runs out of native file watchers.'
		},
		OptionDeclaration{
			name:        'synchronousWatchDirectory'
			kind:        .boolean_kind
			category:    'Watch and Build Modes'
			description: 'Synchronously call callbacks and update the state of directory watchers on platforms that do not support recursive watching natively.'
		},
		OptionDeclaration{
			name:                                   'excludeDirectories'
			kind:                                   .list_kind
			element_kind:                           .string_kind
			element_is_file_path:                   true
			allow_config_dir_template_substitution: true
			category:                               'Watch and Build Modes'
			description:                            'Remove a list of directories from the watch process.'
		},
		OptionDeclaration{
			name:                                   'excludeFiles'
			kind:                                   .list_kind
			element_kind:                           .string_kind
			element_is_file_path:                   true
			allow_config_dir_template_substitution: true
			category:                               'Watch and Build Modes'
			description:                            'Remove a list of files from the watch mode processing.'
		},
	]
}

pub fn type_acquisition_declarations() []OptionDeclaration {
	return cached_option_tables.ta_decls.clone()
}

fn build_type_acquisition_declarations() []OptionDeclaration {
	return [
		OptionDeclaration{
			name:               'enable'
			kind:               .boolean_kind
			default_value_desc: 'false'
		},
		OptionDeclaration{
			name:         'include'
			kind:         .list_kind
			element_kind: .string_kind
		},
		OptionDeclaration{
			name:         'exclude'
			kind:         .list_kind
			element_kind: .string_kind
		},
		OptionDeclaration{
			name:               'disableFilenameBasedTypeAcquisition'
			kind:               .boolean_kind
			default_value_desc: 'false'
		},
	]
}

struct ExplicitNullSet {
	items map[string]bool
}

struct OptionTablesCache {
	common_decls          []OptionDeclaration
	compiler_decls        []OptionDeclaration
	build_only_decls      []OptionDeclaration
	build_decls           []OptionDeclaration
	watch_decls           []OptionDeclaration
	ta_decls              []OptionDeclaration
	compiler_map          OptionNameMap
	build_map             OptionNameMap
	options_for_build_map OptionNameMap
	watch_map             OptionNameMap
	ta_map                OptionNameMap
	enum_valid_keys       map[string]string
	empty_nulls           ExplicitNullSet
}

fn init_option_tables() OptionTablesCache {
	common := build_common_options_with_build()
	compiler := build_compiler_options_declarations(common)
	build_only := build_options_for_build()
	mut build_all := common.clone()
	build_all << build_only
	watch := build_watch_options_declarations()
	ta := build_type_acquisition_declarations()

	mut valid_keys := map[string]string{}
	for k in ['lib', 'target', 'module', 'moduleResolution', 'moduleDetection', 'jsx', 'newLine',
		'watchFile', 'watchDirectory', 'fallbackPolling'] {
		valid_keys[k] = build_enum_valid_keys_uncached(k)
	}

	return OptionTablesCache{
		common_decls:          common
		compiler_decls:        compiler
		build_only_decls:      build_only
		build_decls:           build_all
		watch_decls:           watch
		ta_decls:              ta
		compiler_map:          new_option_name_map(compiler)
		build_map:             new_option_name_map(build_all)
		options_for_build_map: new_option_name_map(build_only)
		watch_map:             new_option_name_map(watch)
		ta_map:                new_option_name_map(ta)
		enum_valid_keys:       valid_keys
		empty_nulls:           ExplicitNullSet{
			items: map[string]bool{}
		}
	}
}

const cached_option_tables = init_option_tables()

fn get_compiler_option_name_map() &OptionNameMap {
	return &cached_option_tables.compiler_map
}

fn get_watch_option_name_map() &OptionNameMap {
	return &cached_option_tables.watch_map
}

fn get_ta_option_name_map() &OptionNameMap {
	return &cached_option_tables.ta_map
}

// ============================================================================
// Option NameMap + Spelling Suggestion
// ============================================================================

pub struct OptionNameMap {
pub:
	decls        []OptionDeclaration
	by_lower     map[string]int
	short_to_key map[string]string
}

pub fn new_option_name_map(decls []OptionDeclaration) OptionNameMap {
	mut by_lower := map[string]int{}
	mut short_to_key := map[string]string{}
	for i, d in decls {
		by_lower[d.name.to_lower()] = i
		if d.short_name != '' {
			short_to_key[d.short_name.to_lower()] = d.name.to_lower()
		}
	}
	return OptionNameMap{
		decls:        decls
		by_lower:     by_lower
		short_to_key: short_to_key
	}
}

pub fn (m &OptionNameMap) get(name string) ?OptionDeclaration {
	if idx := m.by_lower[name.to_lower()] {
		return m.decls[idx]
	}
	return none
}

pub fn (m &OptionNameMap) get_from_short(short_name string) ?OptionDeclaration {
	if full := m.short_to_key[short_name.to_lower()] {
		return m.get(full)
	}
	return none
}

pub fn (m &OptionNameMap) get_option_declaration_from_name(option_name string, allow_short bool) ?OptionDeclaration {
	mut key := option_name.to_lower()
	if allow_short {
		if full := m.short_to_key[key] {
			key = full
		}
	}
	return m.get(key)
}

pub fn (m &OptionNameMap) get_spelling_suggestion(name string) ?OptionDeclaration {
	lower_name := name.to_lower()
	max_dist := if lower_name.len <= 4 {
		1
	} else if lower_name.len <= 9 {
		2
	} else {
		3
	}
	mut best_dist := max_dist + 1
	mut best_idx := -1
	for i, d in m.decls {
		if d.name.len == 0 {
			continue
		}
		dist := levenshtein_distance(lower_name, d.name.to_lower(), best_dist)
		if dist < best_dist {
			best_dist = dist
			best_idx = i
		} else if dist == best_dist && best_idx >= 0 && d.name < m.decls[best_idx].name {
			best_idx = i
		}
	}
	if best_idx >= 0 {
		return m.decls[best_idx]
	}
	return none
}

fn levenshtein_distance(a string, b string, limit int) int {
	if a == b {
		return 0
	}
	la := a.len
	lb := b.len
	if la == 0 {
		return lb
	}
	if lb == 0 {
		return la
	}
	diff := if la > lb { la - lb } else { lb - la }
	if diff > limit {
		return limit + 1
	}
	mut prev := []int{len: lb + 1}
	mut curr := []int{len: lb + 1}
	for j in 0 .. lb + 1 {
		prev[j] = j
	}
	for i in 1 .. la + 1 {
		curr[0] = i
		mut row_min := curr[0]
		for j in 1 .. lb + 1 {
			cost := if a[i - 1] == b[j - 1] { 0 } else { 1 }
			del := prev[j] + 1
			ins := curr[j - 1] + 1
			sub := prev[j - 1] + cost
			mut m := if del < ins { del } else { ins }
			if sub < m {
				m = sub
			}
			curr[j] = m
			if m < row_min {
				row_min = m
			}
		}
		if row_min > limit {
			return limit + 1
		}
		for j in 0 .. lb + 1 {
			prev[j] = curr[j]
		}
	}
	return prev[lb]
}

// ============================================================================
// Option Application & Merging Helpers
// ============================================================================

pub fn apply_compiler_option_value(mut opts CompilerOptions, key string, val JsonValue) {
	match key {
		'allowJs' { opts.allow_js = json_to_tristate(val) }
		'allowArbitraryExtensions' { opts.allow_arbitrary_extensions = json_to_tristate(val) }
		'allowImportingTsExtensions' { opts.allow_importing_ts_extensions = json_to_tristate(val) }
		'allowNonTsExtensions' { opts.allow_non_ts_extensions = json_to_tristate(val) }
		'allowSyntheticDefaultImports' {
			opts.allow_synthetic_default_imports = json_to_tristate(val)
		}
		'allowUmdGlobalAccess' { opts.allow_umd_global_access = json_to_tristate(val) }
		'allowUnreachableCode' { opts.allow_unreachable_code = json_to_tristate(val) }
		'allowUnusedLabels' { opts.allow_unused_labels = json_to_tristate(val) }
		'alwaysStrict' { opts.always_strict = json_to_tristate(val) }
		'assumeChangesOnlyAffectDirectDependencies' {
			opts.assume_changes_only_affect_direct_dependencies = json_to_tristate(val)
		}
		'baseUrl' { opts.base_url = val.as_string() }
		'build' { opts.build = json_to_tristate(val) }
		'checkJs' { opts.check_js = json_to_tristate(val) }
		'customConditions' { opts.custom_conditions = json_to_string_array(val) }
		'composite' { opts.composite = json_to_tristate(val) }
		'declaration' { opts.declaration = json_to_tristate(val) }
		'declarationDir' { opts.declaration_dir = val.as_string() }
		'declarationMap' { opts.declaration_map = json_to_tristate(val) }
		'deduplicatePackages' { opts.deduplicate_packages = json_to_tristate(val) }
		'diagnostics' { opts.diagnostics = json_to_tristate(val) }
		'disableDynamicImportExtensionRewriting' {
			opts.disable_dynamic_import_extension_rewriting = json_to_tristate(val)
		}
		'disableReferencedProjectLoad' {
			opts.disable_referenced_project_load = json_to_tristate(val)
		}
		'disableSizeLimit' { opts.disable_size_limit = json_to_tristate(val) }
		'disableSolutionSearching' { opts.disable_solution_searching = json_to_tristate(val) }
		'disableSourceOfProjectReferenceRedirect' {
			opts.disable_source_of_project_reference_redirect = json_to_tristate(val)
		}
		'downlevelIteration' { opts.downlevel_iteration = json_to_tristate(val) }
		'emitBOM' { opts.emit_bom = json_to_tristate(val) }
		'emitDeclarationOnly' { opts.emit_declaration_only = json_to_tristate(val) }
		'emitDecoratorMetadata' { opts.emit_decorator_metadata = json_to_tristate(val) }
		'erasableSyntaxOnly' { opts.erasable_syntax_only = json_to_tristate(val) }
		'esModuleInterop' { opts.es_module_interop = json_to_tristate(val) }
		'exactOptionalPropertyTypes' { opts.exact_optional_property_types = json_to_tristate(val) }
		'experimentalDecorators' { opts.experimental_decorators = json_to_tristate(val) }
		'explainFiles' { opts.explain_files = json_to_tristate(val) }
		'extendedDiagnostics' { opts.extended_diagnostics = json_to_tristate(val) }
		'fast' { opts.fast = json_to_tristate(val) }
		'forceConsistentCasingInFileNames' {
			opts.force_consistent_casing_in_file_names = json_to_tristate(val)
		}
		'generateCpuProfile' { opts.generate_cpu_profile = val.as_string() }
		'generateTrace' { opts.generate_trace = val.as_string() }
		'help' { opts.help = json_to_tristate(val) }
		'all' { opts.all = json_to_tristate(val) }
		'ignoreConfig' { opts.ignore_config = json_to_tristate(val) }
		'ignoreDeprecations' { opts.ignore_deprecations = val.as_string() }
		'importHelpers' { opts.import_helpers = json_to_tristate(val) }
		'incremental' { opts.incremental = json_to_tristate(val) }
		'init' { opts.init = json_to_tristate(val) }
		'inlineSourceMap' { opts.inline_source_map = json_to_tristate(val) }
		'inlineSources' { opts.inline_sources = json_to_tristate(val) }
		'isolatedDeclarations' { opts.isolated_declarations = json_to_tristate(val) }
		'isolatedModules' { opts.isolated_modules = json_to_tristate(val) }
		'jsx' {
			if val.kind == .number_kind {
				opts.jsx = unsafe { JsxEmit(int(val.num_val)) }
			} else if val.kind == .string_kind {
				if v := lookup_enum_value('jsx', val.str_val) {
					opts.jsx = unsafe { JsxEmit(v) }
				}
			}
		}
		'jsxFactory' { opts.jsx_factory = val.as_string() }
		'jsxFragmentFactory' { opts.jsx_fragment_factory = val.as_string() }
		'jsxImportSource' { opts.jsx_import_source = val.as_string() }
		'lib' { opts.lib = json_to_string_array(val) }
		'libReplacement' { opts.lib_replacement = json_to_tristate(val) }
		'listEmittedFiles' { opts.list_emitted_files = json_to_tristate(val) }
		'listFiles' { opts.list_files = json_to_tristate(val) }
		'listFilesOnly' { opts.list_files_only = json_to_tristate(val) }
		'locale' { opts.locale = val.as_string() }
		'mapRoot' { opts.map_root = val.as_string() }
		'maxNodeModuleJsDepth' {
			if val.kind == .number_kind {
				opts.max_node_module_js_depth = int(val.num_val)
			}
		}
		'module' {
			if val.kind == .number_kind {
				opts.module = unsafe { ModuleKind(int(val.num_val)) }
			} else if val.kind == .string_kind {
				if v := lookup_enum_value('module', val.str_val) {
					opts.module = unsafe { ModuleKind(v) }
				}
			}
		}
		'moduleDetection' {
			if val.kind == .number_kind {
				opts.module_detection = unsafe { ModuleDetectionKind(int(val.num_val)) }
			} else if val.kind == .string_kind {
				if v := lookup_enum_value('moduleDetection', val.str_val) {
					opts.module_detection = unsafe { ModuleDetectionKind(v) }
				}
			}
		}
		'moduleResolution' {
			if val.kind == .number_kind {
				opts.module_resolution = unsafe { ModuleResolutionKind(int(val.num_val)) }
			} else if val.kind == .string_kind {
				if v := lookup_enum_value('moduleResolution', val.str_val) {
					opts.module_resolution = unsafe { ModuleResolutionKind(v) }
				}
			}
		}
		'moduleSuffixes' { opts.module_suffixes = json_to_string_array(val) }
		'newLine' {
			if val.kind == .number_kind {
				opts.new_line = unsafe { NewLineKind(int(val.num_val)) }
			} else if val.kind == .string_kind {
				if v := lookup_enum_value('newLine', val.str_val) {
					opts.new_line = unsafe { NewLineKind(v) }
				}
			}
		}
		'noCheck' { opts.no_check = json_to_tristate(val) }
		'noDtsResolution' { opts.no_dts_resolution = json_to_tristate(val) }
		'noEmit' { opts.no_emit = json_to_tristate(val) }
		'noEmitForJsFiles' { opts.no_emit_for_js_files = json_to_tristate(val) }
		'noEmitHelpers' { opts.no_emit_helpers = json_to_tristate(val) }
		'noEmitOnError' { opts.no_emit_on_error = json_to_tristate(val) }
		'noErrorTruncation' { opts.no_error_truncation = json_to_tristate(val) }
		'noFallthroughCasesInSwitch' { opts.no_fallthrough_cases_in_switch = json_to_tristate(val) }
		'noImplicitAny' { opts.no_implicit_any = json_to_tristate(val) }
		'noImplicitOverride' { opts.no_implicit_override = json_to_tristate(val) }
		'noImplicitReturns' { opts.no_implicit_returns = json_to_tristate(val) }
		'noImplicitThis' { opts.no_implicit_this = json_to_tristate(val) }
		'noLib' { opts.no_lib = json_to_tristate(val) }
		'noPropertyAccessFromIndexSignature' {
			opts.no_property_access_from_index_signature = json_to_tristate(val)
		}
		'noResolve' { opts.no_resolve = json_to_tristate(val) }
		'noUncheckedIndexedAccess' { opts.no_unchecked_indexed_access = json_to_tristate(val) }
		'noUncheckedSideEffectImports' {
			opts.no_unchecked_side_effect_imports = json_to_tristate(val)
		}
		'noUnusedLocals' { opts.no_unused_locals = json_to_tristate(val) }
		'noUnusedParameters' { opts.no_unused_parameters = json_to_tristate(val) }
		'outDir' { opts.out_dir = val.as_string() }
		'outFile' { opts.out_file = val.as_string() }
		'paths' {
			if val.kind == .object_kind {
				mut op := OrderedPaths{}
				for prop in val.properties {
					op.set(prop.key, json_to_string_array(prop.value))
				}
				opts.paths = op
			}
		}
		'plugins' {
			if val.kind == .array_kind {
				mut plugins := []PluginImport{}
				for elem in val.elements {
					if elem.kind == .object_kind {
						if name_val := elem.get('name') {
							if name_val.kind == .string_kind {
								plugins << PluginImport{
									name: name_val.str_val
								}
							}
						}
					}
				}
				opts.plugins = plugins
			}
		}
		'pprofDir' { opts.pprof_dir = val.as_string() }
		'preserveConstEnums' { opts.preserve_const_enums = json_to_tristate(val) }
		'preserveSymlinks' { opts.preserve_symlinks = json_to_tristate(val) }
		'preserveWatchOutput' { opts.preserve_watch_output = json_to_tristate(val) }
		'pretty' { opts.pretty = json_to_tristate(val) }
		'project' { opts.project = val.as_string() }
		'quiet' { opts.quiet = json_to_tristate(val) }
		'reactNamespace' { opts.react_namespace = val.as_string() }
		'removeComments' { opts.remove_comments = json_to_tristate(val) }
		'resolveJsonModule' { opts.resolve_json_module = json_to_tristate(val) }
		'resolvePackageJsonExports' { opts.resolve_package_json_exports = json_to_tristate(val) }
		'resolvePackageJsonImports' { opts.resolve_package_json_imports = json_to_tristate(val) }
		'rewriteRelativeImportExtensions' {
			opts.rewrite_relative_import_extensions = json_to_tristate(val)
		}
		'rootDir' { opts.root_dir = val.as_string() }
		'rootDirs' { opts.root_dirs = json_to_string_array(val) }
		'runExternalCode' { opts.run_external_code = json_to_tristate(val) }
		'showConfig' { opts.show_config = json_to_tristate(val) }
		'singleThreaded' { opts.single_threaded = json_to_tristate(val) }
		'skipDefaultLibCheck' { opts.skip_default_lib_check = json_to_tristate(val) }
		'skipLibCheck' { opts.skip_lib_check = json_to_tristate(val) }
		'sourceMap' { opts.source_map = json_to_tristate(val) }
		'sourceRoot' { opts.source_root = val.as_string() }
		'stableTypeOrdering' { opts.stable_type_ordering = json_to_tristate(val) }
		'strict' { opts.strict = json_to_tristate(val) }
		'strictBindCallApply' { opts.strict_bind_call_apply = json_to_tristate(val) }
		'strictBuiltinIteratorReturn' {
			opts.strict_builtin_iterator_return = json_to_tristate(val)
		}
		'strictFunctionTypes' { opts.strict_function_types = json_to_tristate(val) }
		'strictNullChecks' { opts.strict_null_checks = json_to_tristate(val) }
		'strictPropertyInitialization' {
			opts.strict_property_initialization = json_to_tristate(val)
		}
		'stripInternal' { opts.strip_internal = json_to_tristate(val) }
		'suppressOutputPathCheck' { opts.suppress_output_path_check = json_to_tristate(val) }
		'target' {
			if val.kind == .number_kind {
				opts.target = unsafe { ScriptTarget(int(val.num_val)) }
			} else if val.kind == .string_kind {
				if v := lookup_enum_value('target', val.str_val) {
					opts.target = unsafe { ScriptTarget(v) }
				}
			}
		}
		'traceResolution' { opts.trace_resolution = json_to_tristate(val) }
		'tsBuildInfoFile' { opts.ts_build_info_file = val.as_string() }
		'typeRoots' { opts.type_roots = json_to_string_array(val) }
		'types' { opts.types = json_to_string_array(val) }
		'useDefineForClassFields' { opts.use_define_for_class_fields = json_to_tristate(val) }
		'useUnknownInCatchVariables' { opts.use_unknown_in_catch_variables = json_to_tristate(val) }
		'verbatimModuleSyntax' { opts.verbatim_module_syntax = json_to_tristate(val) }
		'version' { opts.version = json_to_tristate(val) }
		'watch' { opts.watch = json_to_tristate(val) }
		'checkers' {
			if val.kind == .number_kind {
				opts.checkers = int(val.num_val)
			}
		}
		else {}
	}
}

fn json_to_tristate(val JsonValue) Tristate {
	return match val.kind {
		.bool_kind {
			if val.bool_val { Tristate.ts_true } else { Tristate.ts_false }
		}
		else { Tristate.unknown }
	}
}

fn json_to_string_array(val JsonValue) ?[]string {
	if val.kind != .array_kind {
		return none
	}
	mut arr := []string{cap: val.elements.len}
	for elem in val.elements {
		if elem.kind == .string_kind {
			arr << elem.str_val
		}
	}
	return arr
}

// merge_compiler_options merges source into target, respecting explicit nulls in raw_compiler_options.
pub fn merge_compiler_options(mut target CompilerOptions, source &CompilerOptions, raw_compiler_options JsonValue) {
	mut has_nulls := false
	mut explicit_nulls := &cached_option_tables.empty_nulls
	if raw_compiler_options.kind == .object_kind {
		for prop in raw_compiler_options.properties {
			if prop.value.kind == .null_kind {
				has_nulls = true
				break
			}
		}
		if has_nulls {
			mut local_nulls := map[string]bool{}
			for prop in raw_compiler_options.properties {
				if prop.value.kind == .null_kind {
					local_nulls[prop.key] = true
				}
			}
			explicit_nulls = &ExplicitNullSet{
				items: local_nulls
			}
		}
	}

	if has_nulls && explicit_nulls.items['allowJs'] {
		target.allow_js = .unknown
	} else if source.allow_js != .unknown {
		target.allow_js = source.allow_js
	}
	if has_nulls && explicit_nulls.items['allowArbitraryExtensions'] {
		target.allow_arbitrary_extensions = .unknown
	} else if source.allow_arbitrary_extensions != .unknown {
		target.allow_arbitrary_extensions = source.allow_arbitrary_extensions
	}
	if has_nulls && explicit_nulls.items['allowImportingTsExtensions'] {
		target.allow_importing_ts_extensions = .unknown
	} else if source.allow_importing_ts_extensions != .unknown {
		target.allow_importing_ts_extensions = source.allow_importing_ts_extensions
	}
	if has_nulls && explicit_nulls.items['allowNonTsExtensions'] {
		target.allow_non_ts_extensions = .unknown
	} else if source.allow_non_ts_extensions != .unknown {
		target.allow_non_ts_extensions = source.allow_non_ts_extensions
	}
	if has_nulls && explicit_nulls.items['allowSyntheticDefaultImports'] {
		target.allow_synthetic_default_imports = .unknown
	} else if source.allow_synthetic_default_imports != .unknown {
		target.allow_synthetic_default_imports = source.allow_synthetic_default_imports
	}
	if has_nulls && explicit_nulls.items['allowUmdGlobalAccess'] {
		target.allow_umd_global_access = .unknown
	} else if source.allow_umd_global_access != .unknown {
		target.allow_umd_global_access = source.allow_umd_global_access
	}
	if has_nulls && explicit_nulls.items['allowUnreachableCode'] {
		target.allow_unreachable_code = .unknown
	} else if source.allow_unreachable_code != .unknown {
		target.allow_unreachable_code = source.allow_unreachable_code
	}
	if has_nulls && explicit_nulls.items['allowUnusedLabels'] {
		target.allow_unused_labels = .unknown
	} else if source.allow_unused_labels != .unknown {
		target.allow_unused_labels = source.allow_unused_labels
	}
	if has_nulls && explicit_nulls.items['alwaysStrict'] {
		target.always_strict = .unknown
	} else if source.always_strict != .unknown {
		target.always_strict = source.always_strict
	}
	if has_nulls && explicit_nulls.items['assumeChangesOnlyAffectDirectDependencies'] {
		target.assume_changes_only_affect_direct_dependencies = .unknown
	} else if source.assume_changes_only_affect_direct_dependencies != .unknown {
		target.assume_changes_only_affect_direct_dependencies = source.assume_changes_only_affect_direct_dependencies
	}
	if has_nulls && explicit_nulls.items['baseUrl'] {
		target.base_url = ''
	} else if source.base_url != '' {
		target.base_url = source.base_url
	}
	if has_nulls && explicit_nulls.items['build'] {
		target.build = .unknown
	} else if source.build != .unknown {
		target.build = source.build
	}
	if has_nulls && explicit_nulls.items['checkJs'] {
		target.check_js = .unknown
	} else if source.check_js != .unknown {
		target.check_js = source.check_js
	}
	if has_nulls && explicit_nulls.items['customConditions'] {
		target.custom_conditions = none
	} else if cc := source.custom_conditions {
		target.custom_conditions = cc.clone()
	}
	if has_nulls && explicit_nulls.items['composite'] {
		target.composite = .unknown
	} else if source.composite != .unknown {
		target.composite = source.composite
	}
	if has_nulls && explicit_nulls.items['declaration'] {
		target.declaration = .unknown
	} else if source.declaration != .unknown {
		target.declaration = source.declaration
	}
	if has_nulls && explicit_nulls.items['declarationDir'] {
		target.declaration_dir = ''
	} else if source.declaration_dir != '' {
		target.declaration_dir = source.declaration_dir
	}
	if has_nulls && explicit_nulls.items['declarationMap'] {
		target.declaration_map = .unknown
	} else if source.declaration_map != .unknown {
		target.declaration_map = source.declaration_map
	}
	if has_nulls && explicit_nulls.items['deduplicatePackages'] {
		target.deduplicate_packages = .unknown
	} else if source.deduplicate_packages != .unknown {
		target.deduplicate_packages = source.deduplicate_packages
	}
	if has_nulls && explicit_nulls.items['diagnostics'] {
		target.diagnostics = .unknown
	} else if source.diagnostics != .unknown {
		target.diagnostics = source.diagnostics
	}
	if has_nulls && explicit_nulls.items['disableDynamicImportExtensionRewriting'] {
		target.disable_dynamic_import_extension_rewriting = .unknown
	} else if source.disable_dynamic_import_extension_rewriting != .unknown {
		target.disable_dynamic_import_extension_rewriting = source.disable_dynamic_import_extension_rewriting
	}
	if has_nulls && explicit_nulls.items['disableReferencedProjectLoad'] {
		target.disable_referenced_project_load = .unknown
	} else if source.disable_referenced_project_load != .unknown {
		target.disable_referenced_project_load = source.disable_referenced_project_load
	}
	if has_nulls && explicit_nulls.items['disableSizeLimit'] {
		target.disable_size_limit = .unknown
	} else if source.disable_size_limit != .unknown {
		target.disable_size_limit = source.disable_size_limit
	}
	if has_nulls && explicit_nulls.items['disableSolutionSearching'] {
		target.disable_solution_searching = .unknown
	} else if source.disable_solution_searching != .unknown {
		target.disable_solution_searching = source.disable_solution_searching
	}
	if has_nulls && explicit_nulls.items['disableSourceOfProjectReferenceRedirect'] {
		target.disable_source_of_project_reference_redirect = .unknown
	} else if source.disable_source_of_project_reference_redirect != .unknown {
		target.disable_source_of_project_reference_redirect = source.disable_source_of_project_reference_redirect
	}
	if has_nulls && explicit_nulls.items['downlevelIteration'] {
		target.downlevel_iteration = .unknown
	} else if source.downlevel_iteration != .unknown {
		target.downlevel_iteration = source.downlevel_iteration
	}
	if has_nulls && explicit_nulls.items['emitBOM'] {
		target.emit_bom = .unknown
	} else if source.emit_bom != .unknown {
		target.emit_bom = source.emit_bom
	}
	if has_nulls && explicit_nulls.items['emitDeclarationOnly'] {
		target.emit_declaration_only = .unknown
	} else if source.emit_declaration_only != .unknown {
		target.emit_declaration_only = source.emit_declaration_only
	}
	if has_nulls && explicit_nulls.items['emitDecoratorMetadata'] {
		target.emit_decorator_metadata = .unknown
	} else if source.emit_decorator_metadata != .unknown {
		target.emit_decorator_metadata = source.emit_decorator_metadata
	}
	if has_nulls && explicit_nulls.items['erasableSyntaxOnly'] {
		target.erasable_syntax_only = .unknown
	} else if source.erasable_syntax_only != .unknown {
		target.erasable_syntax_only = source.erasable_syntax_only
	}
	if has_nulls && explicit_nulls.items['esModuleInterop'] {
		target.es_module_interop = .unknown
	} else if source.es_module_interop != .unknown {
		target.es_module_interop = source.es_module_interop
	}
	if has_nulls && explicit_nulls.items['exactOptionalPropertyTypes'] {
		target.exact_optional_property_types = .unknown
	} else if source.exact_optional_property_types != .unknown {
		target.exact_optional_property_types = source.exact_optional_property_types
	}
	if has_nulls && explicit_nulls.items['experimentalDecorators'] {
		target.experimental_decorators = .unknown
	} else if source.experimental_decorators != .unknown {
		target.experimental_decorators = source.experimental_decorators
	}
	if has_nulls && explicit_nulls.items['explainFiles'] {
		target.explain_files = .unknown
	} else if source.explain_files != .unknown {
		target.explain_files = source.explain_files
	}
	if has_nulls && explicit_nulls.items['extendedDiagnostics'] {
		target.extended_diagnostics = .unknown
	} else if source.extended_diagnostics != .unknown {
		target.extended_diagnostics = source.extended_diagnostics
	}
	if has_nulls && explicit_nulls.items['fast'] {
		target.fast = .unknown
	} else if source.fast != .unknown {
		target.fast = source.fast
	}
	if has_nulls && explicit_nulls.items['forceConsistentCasingInFileNames'] {
		target.force_consistent_casing_in_file_names = .unknown
	} else if source.force_consistent_casing_in_file_names != .unknown {
		target.force_consistent_casing_in_file_names = source.force_consistent_casing_in_file_names
	}
	if has_nulls && explicit_nulls.items['generateCpuProfile'] {
		target.generate_cpu_profile = ''
	} else if source.generate_cpu_profile != '' {
		target.generate_cpu_profile = source.generate_cpu_profile
	}
	if has_nulls && explicit_nulls.items['generateTrace'] {
		target.generate_trace = ''
	} else if source.generate_trace != '' {
		target.generate_trace = source.generate_trace
	}
	if has_nulls && explicit_nulls.items['ignoreDeprecations'] {
		target.ignore_deprecations = ''
	} else if source.ignore_deprecations != '' {
		target.ignore_deprecations = source.ignore_deprecations
	}
	if has_nulls && explicit_nulls.items['importHelpers'] {
		target.import_helpers = .unknown
	} else if source.import_helpers != .unknown {
		target.import_helpers = source.import_helpers
	}
	if has_nulls && explicit_nulls.items['incremental'] {
		target.incremental = .unknown
	} else if source.incremental != .unknown {
		target.incremental = source.incremental
	}
	if has_nulls && explicit_nulls.items['inlineSourceMap'] {
		target.inline_source_map = .unknown
	} else if source.inline_source_map != .unknown {
		target.inline_source_map = source.inline_source_map
	}
	if has_nulls && explicit_nulls.items['inlineSources'] {
		target.inline_sources = .unknown
	} else if source.inline_sources != .unknown {
		target.inline_sources = source.inline_sources
	}
	if has_nulls && explicit_nulls.items['isolatedDeclarations'] {
		target.isolated_declarations = .unknown
	} else if source.isolated_declarations != .unknown {
		target.isolated_declarations = source.isolated_declarations
	}
	if has_nulls && explicit_nulls.items['isolatedModules'] {
		target.isolated_modules = .unknown
	} else if source.isolated_modules != .unknown {
		target.isolated_modules = source.isolated_modules
	}
	if has_nulls && explicit_nulls.items['jsx'] {
		target.jsx = .none_
	} else if source.jsx != .none_ {
		target.jsx = source.jsx
	}
	if has_nulls && explicit_nulls.items['jsxFactory'] {
		target.jsx_factory = ''
	} else if source.jsx_factory != '' {
		target.jsx_factory = source.jsx_factory
	}
	if has_nulls && explicit_nulls.items['jsxFragmentFactory'] {
		target.jsx_fragment_factory = ''
	} else if source.jsx_fragment_factory != '' {
		target.jsx_fragment_factory = source.jsx_fragment_factory
	}
	if has_nulls && explicit_nulls.items['jsxImportSource'] {
		target.jsx_import_source = ''
	} else if source.jsx_import_source != '' {
		target.jsx_import_source = source.jsx_import_source
	}
	if has_nulls && explicit_nulls.items['lib'] {
		target.lib = none
	} else if lib := source.lib {
		target.lib = lib.clone()
	}
	if has_nulls && explicit_nulls.items['libReplacement'] {
		target.lib_replacement = .unknown
	} else if source.lib_replacement != .unknown {
		target.lib_replacement = source.lib_replacement
	}
	if has_nulls && explicit_nulls.items['listEmittedFiles'] {
		target.list_emitted_files = .unknown
	} else if source.list_emitted_files != .unknown {
		target.list_emitted_files = source.list_emitted_files
	}
	if has_nulls && explicit_nulls.items['listFiles'] {
		target.list_files = .unknown
	} else if source.list_files != .unknown {
		target.list_files = source.list_files
	}
	if has_nulls && explicit_nulls.items['locale'] {
		target.locale = ''
	} else if source.locale != '' {
		target.locale = source.locale
	}
	if has_nulls && explicit_nulls.items['mapRoot'] {
		target.map_root = ''
	} else if source.map_root != '' {
		target.map_root = source.map_root
	}
	if has_nulls && explicit_nulls.items['maxNodeModuleJsDepth'] {
		target.max_node_module_js_depth = none
	} else if d := source.max_node_module_js_depth {
		target.max_node_module_js_depth = d
	}
	if has_nulls && explicit_nulls.items['module'] {
		target.module = .none_
	} else if source.module != .none_ {
		target.module = source.module
	}
	if has_nulls && explicit_nulls.items['moduleDetection'] {
		target.module_detection = .none_
	} else if source.module_detection != .none_ {
		target.module_detection = source.module_detection
	}
	if has_nulls && explicit_nulls.items['moduleResolution'] {
		target.module_resolution = .unknown
	} else if source.module_resolution != .unknown {
		target.module_resolution = source.module_resolution
	}
	if has_nulls && explicit_nulls.items['moduleSuffixes'] {
		target.module_suffixes = none
	} else if ms := source.module_suffixes {
		target.module_suffixes = ms.clone()
	}
	if has_nulls && explicit_nulls.items['newLine'] {
		target.new_line = .none_
	} else if source.new_line != .none_ {
		target.new_line = source.new_line
	}
	if has_nulls && explicit_nulls.items['noCheck'] {
		target.no_check = .unknown
	} else if source.no_check != .unknown {
		target.no_check = source.no_check
	}
	if has_nulls && explicit_nulls.items['noDtsResolution'] {
		target.no_dts_resolution = .unknown
	} else if source.no_dts_resolution != .unknown {
		target.no_dts_resolution = source.no_dts_resolution
	}
	if has_nulls && explicit_nulls.items['noEmit'] {
		target.no_emit = .unknown
	} else if source.no_emit != .unknown {
		target.no_emit = source.no_emit
	}
	if has_nulls && explicit_nulls.items['noEmitForJsFiles'] {
		target.no_emit_for_js_files = .unknown
	} else if source.no_emit_for_js_files != .unknown {
		target.no_emit_for_js_files = source.no_emit_for_js_files
	}
	if has_nulls && explicit_nulls.items['noEmitHelpers'] {
		target.no_emit_helpers = .unknown
	} else if source.no_emit_helpers != .unknown {
		target.no_emit_helpers = source.no_emit_helpers
	}
	if has_nulls && explicit_nulls.items['noEmitOnError'] {
		target.no_emit_on_error = .unknown
	} else if source.no_emit_on_error != .unknown {
		target.no_emit_on_error = source.no_emit_on_error
	}
	if has_nulls && explicit_nulls.items['noErrorTruncation'] {
		target.no_error_truncation = .unknown
	} else if source.no_error_truncation != .unknown {
		target.no_error_truncation = source.no_error_truncation
	}
	if has_nulls && explicit_nulls.items['noFallthroughCasesInSwitch'] {
		target.no_fallthrough_cases_in_switch = .unknown
	} else if source.no_fallthrough_cases_in_switch != .unknown {
		target.no_fallthrough_cases_in_switch = source.no_fallthrough_cases_in_switch
	}
	if has_nulls && explicit_nulls.items['noImplicitAny'] {
		target.no_implicit_any = .unknown
	} else if source.no_implicit_any != .unknown {
		target.no_implicit_any = source.no_implicit_any
	}
	if has_nulls && explicit_nulls.items['noImplicitOverride'] {
		target.no_implicit_override = .unknown
	} else if source.no_implicit_override != .unknown {
		target.no_implicit_override = source.no_implicit_override
	}
	if has_nulls && explicit_nulls.items['noImplicitReturns'] {
		target.no_implicit_returns = .unknown
	} else if source.no_implicit_returns != .unknown {
		target.no_implicit_returns = source.no_implicit_returns
	}
	if has_nulls && explicit_nulls.items['noImplicitThis'] {
		target.no_implicit_this = .unknown
	} else if source.no_implicit_this != .unknown {
		target.no_implicit_this = source.no_implicit_this
	}
	if has_nulls && explicit_nulls.items['noLib'] {
		target.no_lib = .unknown
	} else if source.no_lib != .unknown {
		target.no_lib = source.no_lib
	}
	if has_nulls && explicit_nulls.items['noPropertyAccessFromIndexSignature'] {
		target.no_property_access_from_index_signature = .unknown
	} else if source.no_property_access_from_index_signature != .unknown {
		target.no_property_access_from_index_signature = source.no_property_access_from_index_signature
	}
	if has_nulls && explicit_nulls.items['noResolve'] {
		target.no_resolve = .unknown
	} else if source.no_resolve != .unknown {
		target.no_resolve = source.no_resolve
	}
	if has_nulls && explicit_nulls.items['noUncheckedIndexedAccess'] {
		target.no_unchecked_indexed_access = .unknown
	} else if source.no_unchecked_indexed_access != .unknown {
		target.no_unchecked_indexed_access = source.no_unchecked_indexed_access
	}
	if has_nulls && explicit_nulls.items['noUncheckedSideEffectImports'] {
		target.no_unchecked_side_effect_imports = .unknown
	} else if source.no_unchecked_side_effect_imports != .unknown {
		target.no_unchecked_side_effect_imports = source.no_unchecked_side_effect_imports
	}
	if has_nulls && explicit_nulls.items['noUnusedLocals'] {
		target.no_unused_locals = .unknown
	} else if source.no_unused_locals != .unknown {
		target.no_unused_locals = source.no_unused_locals
	}
	if has_nulls && explicit_nulls.items['noUnusedParameters'] {
		target.no_unused_parameters = .unknown
	} else if source.no_unused_parameters != .unknown {
		target.no_unused_parameters = source.no_unused_parameters
	}
	if has_nulls && explicit_nulls.items['outDir'] {
		target.out_dir = ''
	} else if source.out_dir != '' {
		target.out_dir = source.out_dir
	}
	if has_nulls && explicit_nulls.items['outFile'] {
		target.out_file = ''
	} else if source.out_file != '' {
		target.out_file = source.out_file
	}
	if has_nulls && explicit_nulls.items['paths'] {
		target.paths = none
		target.paths_base_path = ''
	} else if p := source.paths {
		target.paths = p.clone()
		if source.paths_base_path != '' {
			target.paths_base_path = source.paths_base_path
		}
	}
	if has_nulls && explicit_nulls.items['plugins'] {
		target.plugins = none
	} else if pl := source.plugins {
		target.plugins = pl.clone()
	}
	if has_nulls && explicit_nulls.items['pprofDir'] {
		target.pprof_dir = ''
	} else if source.pprof_dir != '' {
		target.pprof_dir = source.pprof_dir
	}
	if has_nulls && explicit_nulls.items['preserveConstEnums'] {
		target.preserve_const_enums = .unknown
	} else if source.preserve_const_enums != .unknown {
		target.preserve_const_enums = source.preserve_const_enums
	}
	if has_nulls && explicit_nulls.items['preserveSymlinks'] {
		target.preserve_symlinks = .unknown
	} else if source.preserve_symlinks != .unknown {
		target.preserve_symlinks = source.preserve_symlinks
	}
	if has_nulls && explicit_nulls.items['preserveWatchOutput'] {
		target.preserve_watch_output = .unknown
	} else if source.preserve_watch_output != .unknown {
		target.preserve_watch_output = source.preserve_watch_output
	}
	if has_nulls && explicit_nulls.items['pretty'] {
		target.pretty = .unknown
	} else if source.pretty != .unknown {
		target.pretty = source.pretty
	}
	if has_nulls && explicit_nulls.items['project'] {
		target.project = ''
	} else if source.project != '' {
		target.project = source.project
	}
	if has_nulls && explicit_nulls.items['quiet'] {
		target.quiet = .unknown
	} else if source.quiet != .unknown {
		target.quiet = source.quiet
	}
	if has_nulls && explicit_nulls.items['reactNamespace'] {
		target.react_namespace = ''
	} else if source.react_namespace != '' {
		target.react_namespace = source.react_namespace
	}
	if has_nulls && explicit_nulls.items['removeComments'] {
		target.remove_comments = .unknown
	} else if source.remove_comments != .unknown {
		target.remove_comments = source.remove_comments
	}
	if has_nulls && explicit_nulls.items['resolveJsonModule'] {
		target.resolve_json_module = .unknown
	} else if source.resolve_json_module != .unknown {
		target.resolve_json_module = source.resolve_json_module
	}
	if has_nulls && explicit_nulls.items['resolvePackageJsonExports'] {
		target.resolve_package_json_exports = .unknown
	} else if source.resolve_package_json_exports != .unknown {
		target.resolve_package_json_exports = source.resolve_package_json_exports
	}
	if has_nulls && explicit_nulls.items['resolvePackageJsonImports'] {
		target.resolve_package_json_imports = .unknown
	} else if source.resolve_package_json_imports != .unknown {
		target.resolve_package_json_imports = source.resolve_package_json_imports
	}
	if has_nulls && explicit_nulls.items['rewriteRelativeImportExtensions'] {
		target.rewrite_relative_import_extensions = .unknown
	} else if source.rewrite_relative_import_extensions != .unknown {
		target.rewrite_relative_import_extensions = source.rewrite_relative_import_extensions
	}
	if has_nulls && explicit_nulls.items['rootDir'] {
		target.root_dir = ''
	} else if source.root_dir != '' {
		target.root_dir = source.root_dir
	}
	if has_nulls && explicit_nulls.items['rootDirs'] {
		target.root_dirs = none
	} else if rd := source.root_dirs {
		target.root_dirs = rd.clone()
	}
	if has_nulls && explicit_nulls.items['singleThreaded'] {
		target.single_threaded = .unknown
	} else if source.single_threaded != .unknown {
		target.single_threaded = source.single_threaded
	}
	if has_nulls && explicit_nulls.items['skipDefaultLibCheck'] {
		target.skip_default_lib_check = .unknown
	} else if source.skip_default_lib_check != .unknown {
		target.skip_default_lib_check = source.skip_default_lib_check
	}
	if has_nulls && explicit_nulls.items['skipLibCheck'] {
		target.skip_lib_check = .unknown
	} else if source.skip_lib_check != .unknown {
		target.skip_lib_check = source.skip_lib_check
	}
	if has_nulls && explicit_nulls.items['sourceMap'] {
		target.source_map = .unknown
	} else if source.source_map != .unknown {
		target.source_map = source.source_map
	}
	if has_nulls && explicit_nulls.items['sourceRoot'] {
		target.source_root = ''
	} else if source.source_root != '' {
		target.source_root = source.source_root
	}
	if has_nulls && explicit_nulls.items['stableTypeOrdering'] {
		target.stable_type_ordering = .unknown
	} else if source.stable_type_ordering != .unknown {
		target.stable_type_ordering = source.stable_type_ordering
	}
	if has_nulls && explicit_nulls.items['strict'] {
		target.strict = .unknown
	} else if source.strict != .unknown {
		target.strict = source.strict
	}
	if has_nulls && explicit_nulls.items['strictBindCallApply'] {
		target.strict_bind_call_apply = .unknown
	} else if source.strict_bind_call_apply != .unknown {
		target.strict_bind_call_apply = source.strict_bind_call_apply
	}
	if has_nulls && explicit_nulls.items['strictBuiltinIteratorReturn'] {
		target.strict_builtin_iterator_return = .unknown
	} else if source.strict_builtin_iterator_return != .unknown {
		target.strict_builtin_iterator_return = source.strict_builtin_iterator_return
	}
	if has_nulls && explicit_nulls.items['strictFunctionTypes'] {
		target.strict_function_types = .unknown
	} else if source.strict_function_types != .unknown {
		target.strict_function_types = source.strict_function_types
	}
	if has_nulls && explicit_nulls.items['strictNullChecks'] {
		target.strict_null_checks = .unknown
	} else if source.strict_null_checks != .unknown {
		target.strict_null_checks = source.strict_null_checks
	}
	if has_nulls && explicit_nulls.items['strictPropertyInitialization'] {
		target.strict_property_initialization = .unknown
	} else if source.strict_property_initialization != .unknown {
		target.strict_property_initialization = source.strict_property_initialization
	}
	if has_nulls && explicit_nulls.items['stripInternal'] {
		target.strip_internal = .unknown
	} else if source.strip_internal != .unknown {
		target.strip_internal = source.strip_internal
	}
	if has_nulls && explicit_nulls.items['suppressOutputPathCheck'] {
		target.suppress_output_path_check = .unknown
	} else if source.suppress_output_path_check != .unknown {
		target.suppress_output_path_check = source.suppress_output_path_check
	}
	if has_nulls && explicit_nulls.items['target'] {
		target.target = .none_
	} else if source.target != .none_ {
		target.target = source.target
	}
	if has_nulls && explicit_nulls.items['traceResolution'] {
		target.trace_resolution = .unknown
	} else if source.trace_resolution != .unknown {
		target.trace_resolution = source.trace_resolution
	}
	if has_nulls && explicit_nulls.items['tsBuildInfoFile'] {
		target.ts_build_info_file = ''
	} else if source.ts_build_info_file != '' {
		target.ts_build_info_file = source.ts_build_info_file
	}
	if has_nulls && explicit_nulls.items['typeRoots'] {
		target.type_roots = none
	} else if tr := source.type_roots {
		target.type_roots = tr.clone()
	}
	if has_nulls && explicit_nulls.items['types'] {
		target.types = none
	} else if ty := source.types {
		target.types = ty.clone()
	}
	if has_nulls && explicit_nulls.items['useDefineForClassFields'] {
		target.use_define_for_class_fields = .unknown
	} else if source.use_define_for_class_fields != .unknown {
		target.use_define_for_class_fields = source.use_define_for_class_fields
	}
	if has_nulls && explicit_nulls.items['useUnknownInCatchVariables'] {
		target.use_unknown_in_catch_variables = .unknown
	} else if source.use_unknown_in_catch_variables != .unknown {
		target.use_unknown_in_catch_variables = source.use_unknown_in_catch_variables
	}
	if has_nulls && explicit_nulls.items['verbatimModuleSyntax'] {
		target.verbatim_module_syntax = .unknown
	} else if source.verbatim_module_syntax != .unknown {
		target.verbatim_module_syntax = source.verbatim_module_syntax
	}
	if has_nulls && explicit_nulls.items['checkers'] {
		target.checkers = none
	} else if ch := source.checkers {
		target.checkers = ch
	}
	if source.config_file_path != '' {
		target.config_file_path = source.config_file_path
	}
}

// ============================================================================
// CLI Command-Line Parsing (Compiler & Build)
// ============================================================================

pub struct ParsedBuildCommandLine {
pub mut:
	build_options    BuildOptions
	compiler_options CompilerOptions
	watch_options    WatchOptions
	projects         []string
	errors           []diag.Diagnostic
}

pub struct ParsedCliResult {
pub mut:
	compiler_options CompilerOptions
	watch_options    WatchOptions
	file_names       []string
	errors           []diag.Diagnostic
}

pub fn parse_command_line(args []string, host fs.VFS, current_dir string) ParsedCliResult {
	mut state := CliParseState{
		compiler_map:  cached_option_tables.compiler_map
		watch_map:     cached_option_tables.watch_map
		build_map:     cached_option_tables.options_for_build_map
		is_build_mode: false
		host:          host
		current_dir:   current_dir
	}
	state.parse_strings(args)
	return ParsedCliResult{
		compiler_options: state.compiler_options
		watch_options:    state.watch_options
		file_names:       state.file_names
		errors:           state.errors
	}
}

pub fn parse_build_command_line(args []string, host fs.VFS, current_dir string) ParsedBuildCommandLine {
	mut state := CliParseState{
		compiler_map:  cached_option_tables.build_map
		watch_map:     cached_option_tables.watch_map
		build_map:     cached_option_tables.compiler_map
		is_build_mode: true
		host:          host
		current_dir:   current_dir
	}
	state.parse_strings(args)
	mut projects := state.file_names.clone()
	if projects.len == 0 {
		projects << '.'
	}
	if state.build_options.clean.is_true() && state.build_options.force.is_true() {
		state.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 5053, 'clean', 'force')
	}
	if state.build_options.clean.is_true() && state.build_options.verbose.is_true() {
		state.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 5053, 'clean', 'verbose')
	}
	if state.build_options.clean.is_true() && state.compiler_options.watch.is_true() {
		state.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 5053, 'clean', 'watch')
	}
	if state.compiler_options.watch.is_true() && state.build_options.dry.is_true() {
		state.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 5053, 'watch', 'dry')
	}
	return ParsedBuildCommandLine{
		build_options:    state.build_options
		compiler_options: state.compiler_options
		watch_options:    state.watch_options
		projects:         projects
		errors:           state.errors
	}
}

struct CliParseState {
	compiler_map  OptionNameMap
	watch_map     OptionNameMap
	build_map     OptionNameMap
	is_build_mode bool
	host          fs.VFS
	current_dir   string
mut:
	compiler_options    CompilerOptions
	watch_options       WatchOptions
	build_options       BuildOptions
	file_names          []string
	errors              []diag.Diagnostic
	response_file_stack map[string]bool
}

fn (mut s CliParseState) parse_strings(args []string) {
	mut i := 0
	for i < args.len {
		arg := args[i]
		i++
		if arg == '' {
			continue
		}
		if arg[0] == `@` {
			s.parse_response_file(arg[1..])
			continue
		}
		if arg[0] == `-` {
			opt_name := strip_leading_dashes(arg)
			if decl := s.compiler_map.get_option_declaration_from_name(opt_name, true) {
				i = s.parse_option_value(args, i, decl, false)
			} else if wdecl := s.watch_map.get_option_declaration_from_name(opt_name, true) {
				i = s.parse_option_value(args, i, wdecl, true)
			} else {
				s.report_unknown_cli_option(opt_name, arg)
			}
		} else {
			s.file_names << arg
		}
	}
}

fn strip_leading_dashes(s string) string {
	if s.starts_with('--') {
		return s[2..]
	}
	if s.starts_with('-') {
		return s[1..]
	}
	return s
}

fn (mut s CliParseState) report_unknown_cli_option(opt_name string, raw_flag string) {
	if other := s.build_map.get_option_declaration_from_name(opt_name, true) {
		if !s.is_build_mode {
			if other.name == 'build' {
				s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 6369)
			} else {
				s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 5093, opt_name)
			}
			return
		} else {
			s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 5094, opt_name)
			return
		}
	}
	unknown_code := if s.is_build_mode { u32(5072) } else { u32(5023) }
	did_you_mean_code := if s.is_build_mode { u32(5077) } else { u32(5025) }
	if suggestion := s.compiler_map.get_spelling_suggestion(opt_name) {
		s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, did_you_mean_code, raw_flag,
			suggestion.name)
		return
	}
	s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, unknown_code, raw_flag)
}

fn (mut s CliParseState) parse_response_file(file_name string) {
	abs := fs.get_normalized_absolute_path(file_name, s.current_dir)
	canon := fs.to_path(abs, s.current_dir, s.host.use_case_sensitive_file_names())
	if s.response_file_stack[canon] {
		return
	}
	s.response_file_stack[canon] = true
	defer {
		s.response_file_stack.delete(canon)
	}
	content := s.host.read_file(abs) or {
		s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 5083, abs)
		return
	}
	mut args := []string{}
	mut pos := 0
	n := content.len
	for pos < n {
		for pos < n && content[pos] <= ` ` {
			pos++
		}
		if pos >= n {
			break
		}
		if content[pos] == `"` {
			pos++
			start := pos
			for pos < n && content[pos] != `"` {
				pos++
			}
			if pos < n {
				args << content[start..pos]
				pos++
			} else {
				s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 6045, abs)
			}
		} else {
			start := pos
			for pos < n && content[pos] > ` ` {
				pos++
			}
			args << content[start..pos]
		}
	}
	s.parse_strings(args)
}

fn (mut s CliParseState) parse_option_value(args []string, idx int, decl OptionDeclaration, is_watch bool) int {
	mut i := idx
	if decl.is_tsconfig_only {
		opt_val := if i < args.len { args[i] } else { '' }
		if opt_val == 'null' {
			i++
		} else if decl.kind == .boolean_kind {
			if opt_val == 'false' {
				s.apply_cli_json_val(decl.name, JsonValue{
					kind:     .bool_kind
					bool_val: false
				}, is_watch)
				i++
			} else {
				if opt_val == 'true' {
					i++
				}
				s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 6232, decl.name)
			}
		} else {
			s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 6231, decl.name)
			if opt_val.len > 0 && !opt_val.starts_with('-') {
				i++
			}
		}
		return i
	}

	mismatch_code := if is_watch {
		u32(5080)
	} else if s.is_build_mode {
		u32(5073)
	} else {
		u32(5024)
	}

	if i >= args.len {
		if decl.kind != .boolean_kind {
			s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, mismatch_code, decl.name,
				decl.kind.str())
		} else {
			s.apply_cli_json_val(decl.name, JsonValue{
				kind:     .bool_kind
				bool_val: true
			}, is_watch)
		}
		return i
	}

	arg := args[i]
	if arg == 'null' {
		i++
		return i
	}

	match decl.kind {
		.boolean_kind {
			if arg == 'false' {
				s.apply_cli_json_val(decl.name, JsonValue{
					kind:     .bool_kind
					bool_val: false
				}, is_watch)
				i++
			} else if arg == 'true' {
				s.apply_cli_json_val(decl.name, JsonValue{
					kind:     .bool_kind
					bool_val: true
				}, is_watch)
				i++
			} else {
				s.apply_cli_json_val(decl.name, JsonValue{
					kind:     .bool_kind
					bool_val: true
				}, is_watch)
			}
		}
		.number_kind {
			if num := strconv.atoi(arg) {
				if num >= decl.min_value {
					s.apply_cli_json_val(decl.name, JsonValue{
						kind:    .number_kind
						num_val: f64(num)
					}, is_watch)
				} else {
					s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 6235, decl.name,
						'${decl.min_value}')
				}
			} else {
				s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, mismatch_code, decl.name,
					'number')
			}
			i++
		}
		.string_kind {
			val := if decl.is_file_path {
				fs.get_normalized_absolute_path(arg, s.current_dir)
			} else {
				arg
			}
			s.apply_cli_json_val(decl.name, JsonValue{
				kind:    .string_kind
				str_val: val
			}, is_watch)
			i++
		}
		.enum_kind {
			trimmed := arg.trim_space()
			if enum_val := lookup_enum_value(decl.name, trimmed) {
				s.apply_cli_json_val(decl.name, JsonValue{
					kind:    .number_kind
					num_val: f64(enum_val)
				}, is_watch)
			} else {
				s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 6046, '--${decl.name}',
					format_enum_valid_keys(decl.name))
			}
			i++
		}
		.list_kind {
			trimmed := arg.trim_space()
			if trimmed.starts_with('-') {
				s.apply_cli_json_val(decl.name, JsonValue{
					kind:     .array_kind
					elements: []JsonValue{}
				}, is_watch)
				return i
			}
			i++
			mut elems := []JsonValue{}
			if trimmed != '' {
				parts := trimmed.split(',')
				for p in parts {
					item := p.trim_space()
					if item == '' && !decl.list_preserve_falsy_values {
						continue
					}
					if decl.element_kind == .enum_kind && decl.name == 'lib' {
						if lib_file := get_lib_file_name(item) {
							elems << JsonValue{
								kind:    .string_kind
								str_val: lib_file
							}
						} else {
							s.errors << diag.new_diagnostic_by_code(0, '', 0, 0, 6046, '--lib',
								format_enum_valid_keys('lib'))
						}
					} else {
						resolved_item := if decl.element_is_file_path {
							fs.get_normalized_absolute_path(item, s.current_dir)
						} else {
							item
						}
						elems << JsonValue{
							kind:    .string_kind
							str_val: resolved_item
						}
					}
				}
			}
			s.apply_cli_json_val(decl.name, JsonValue{
				kind:     .array_kind
				elements: elems
			}, is_watch)
		}
		else {
			i++
		}
	}
	return i
}

fn (mut s CliParseState) apply_cli_json_val(name string, val JsonValue, is_watch bool) {
	if is_watch {
		match name {
			'watchInterval' {
				if val.kind == .number_kind {
					s.watch_options.interval = int(val.num_val)
				}
			}
			'watchFile' {
				if val.kind == .number_kind {
					s.watch_options.file_kind = unsafe { WatchFileKind(int(val.num_val)) }
				}
			}
			'watchDirectory' {
				if val.kind == .number_kind {
					s.watch_options.directory_kind = unsafe { WatchDirectoryKind(int(val.num_val)) }
				}
			}
			'fallbackPolling' {
				if val.kind == .number_kind {
					s.watch_options.fallback_polling = unsafe { PollingKind(int(val.num_val)) }
				}
			}
			'synchronousWatchDirectory' {
				s.watch_options.sync_watch_dir = json_to_tristate(val)
			}
			'excludeDirectories' {
				s.watch_options.exclude_dir = json_to_string_array(val)
			}
			'excludeFiles' {
				s.watch_options.exclude_files = json_to_string_array(val)
			}
			else {}
		}
		return
	}
	if s.is_build_mode {
		match name {
			'dry' {
				s.build_options.dry = json_to_tristate(val)
				return
			}
			'force' {
				s.build_options.force = json_to_tristate(val)
				return
			}
			'verbose' {
				s.build_options.verbose = json_to_tristate(val)
				return
			}
			'clean' {
				s.build_options.clean = json_to_tristate(val)
				return
			}
			'stopBuildOnErrors' {
				s.build_options.stop_build_on_errors = json_to_tristate(val)
				return
			}
			'builders' {
				if val.kind == .number_kind {
					s.build_options.builders = int(val.num_val)
				}
				return
			}
			else {}
		}
	}
	apply_compiler_option_value(mut s.compiler_options, name, val)
}
