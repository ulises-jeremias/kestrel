module module

import fs
import mem

pub enum SpecifierResultKind as u8 {
	none_
	node_modules
	paths
	redirect
	relative
	ambient
}

pub enum ImportModuleSpecifierPreference as u8 {
	none_
	shortest
	project_relative
	relative
	non_relative
}

pub enum ImportModuleSpecifierEndingPreference as u8 {
	none_
	auto
	minimal
	index
	js
}

pub enum ModuleSpecifierEnding as u8 {
	minimal
	index
	js_extension
	ts_extension
}

pub enum SpecifierRelativePreference as u8 {
	relative
	non_relative
	shortest
	external_non_relative
}

pub enum SpecifierMatchingMode as u8 {
	exact
	directory
	pattern
}

pub struct UserPreferences {
pub mut:
	import_module_specifier_preference  ImportModuleSpecifierPreference
	import_module_specifier_ending      ImportModuleSpecifierEndingPreference
	auto_import_specifier_exclude_globs []string
}

pub struct ModuleSpecifierOptions {
pub mut:
	override_import_mode ResolutionMode = .none_
}

pub struct ModulePath {
pub mut:
	file_name          string
	is_in_node_modules bool
	is_redirect        bool
}

pub struct SourceFileSpecifierInfo {
pub mut:
	file_name string
	imports   []string
	is_js     bool
}

pub struct SpecifierHost {
pub mut:
	vfs                           fs.VFS
	current_directory             string
	use_case_sensitive_file_names bool
	package_json_cache            &PackageJsonCache
	global_typings_cache_location string
	compiler_options              CompilerOptions
	symlink_dirs_by_realpath      map[string][]string // realpath -> []symlink_dir
	project_reference_redirects   map[string]string   // canonical source -> output .d.ts
}

pub fn new_specifier_host(vfs_in fs.VFS, current_dir string, options CompilerOptions) &SpecifierHost {
	return &SpecifierHost{
		vfs:                           vfs_in
		current_directory:             fs.normalize_path(current_dir)
		use_case_sensitive_file_names: vfs_in.use_case_sensitive_file_names()
		package_json_cache:            new_package_json_cache(current_dir, vfs_in.use_case_sensitive_file_names())
		compiler_options:              options
	}
}

pub fn (mut h SpecifierHost) get_package_json_info(pkg_json_path string) ?&InfoCacheEntry {
	if existing := h.package_json_cache.get(pkg_json_path) {
		if existing.exists() {
			return existing
		}
		return none
	}
	pkg_dir := fs.get_directory_path(pkg_json_path)
	dir_exists := h.vfs.directory_exists(pkg_dir)
	if dir_exists && h.vfs.file_exists(pkg_json_path) {
		contents := h.vfs.read_file(pkg_json_path) or { '' }
		fields, parseable := parse_package_json(contents)
		entry := &InfoCacheEntry{
			package_directory: pkg_dir
			directory_exists:  true
			contents:          &PackageJson{
				fields:    fields
				parseable: parseable
			}
		}
		return h.package_json_cache.set(pkg_json_path, entry)
	}
	h.package_json_cache.set(pkg_json_path, &InfoCacheEntry{
		package_directory: pkg_dir
		directory_exists:  dir_exists
	})
	return none
}

pub fn (mut h SpecifierHost) get_nearest_ancestor_dir_with_package_json(dirname string) string {
	mut dir := fs.normalize_path(dirname)
	for {
		pkg_json := fs.combine_paths(dir, 'package.json')
		if h.get_package_json_info(pkg_json) != none {
			return dir
		}
		parent := fs.get_directory_path(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	return ''
}

pub fn (mut h SpecifierHost) get_default_resolution_mode_for_file(file_name string) ResolutionMode {
	if fs.file_extension_is_one_of(file_name, [fs.ext_mjs, fs.ext_mts, fs.ext_dmts]) {
		return .esnext
	}
	if fs.file_extension_is_one_of(file_name, [fs.ext_cjs, fs.ext_cts, fs.ext_dcts]) {
		return .commonjs
	}
	mk := h.compiler_options.get_emit_module_kind()
	if mk == .node16 || mk == .node18 || mk == .node20 || mk == .nodenext {
		pkg_dir := h.get_nearest_ancestor_dir_with_package_json(fs.get_directory_path(file_name))
		if pkg_dir != '' {
			if info := h.get_package_json_info(fs.combine_paths(pkg_dir, 'package.json')) {
				if pkg := info.contents {
					if pkg.fields.pkg_type.value == 'module' {
						return .esnext
					}
					return .commonjs
				}
			}
		}
		return .commonjs
	}
	if mk.is_non_node_esm() || mk == .preserve {
		return .esnext
	}
	return .commonjs
}

// ============================================================================
// Public Specifier APIs
// ============================================================================

pub fn get_module_specifier(options &CompilerOptions, mut host SpecifierHost, importing_file SourceFileSpecifierInfo, importing_file_name string, old_import_specifier string, to_file_name string, spec_opts ModuleSpecifierOptions) string {
	return get_module_specifier_with_preferences(options, mut host, importing_file, importing_file_name,
		old_import_specifier, to_file_name, UserPreferences{}, spec_opts)
}

pub fn get_module_specifier_with_preferences(options &CompilerOptions, mut host SpecifierHost, importing_file SourceFileSpecifierInfo, importing_file_name string, old_import_specifier string, to_file_name string, user_prefs UserPreferences, spec_opts ModuleSpecifierOptions) string {
	src_dir := fs.get_directory_path(importing_file_name)
	module_paths := get_all_module_paths_for_specifiers(importing_file_name, src_dir,
		to_file_name, mut host)
	rel_pref, allowed_endings := resolve_specifier_preferences(user_prefs, mut host,
		options, importing_file, old_import_specifier, spec_opts.override_import_mode)

	mut mode := spec_opts.override_import_mode
	if mode == .none_ {
		mode = host.get_default_resolution_mode_for_file(importing_file.file_name)
	}

	for mp in module_paths {
		if nm := try_get_module_name_as_node_module(mp, src_dir, importing_file, mut host,
			options, allowed_endings, false, spec_opts.override_import_mode) {
			if nm != '' {
				return nm
			}
		}
	}
	return get_local_module_specifier(to_file_name, src_dir, options, mut host, mode,
		rel_pref, allowed_endings, user_prefs.auto_import_specifier_exclude_globs, false)
}

pub fn get_module_specifiers_for_file(importing_file SourceFileSpecifierInfo, module_file_name string, options &CompilerOptions, mut host SpecifierHost, user_prefs UserPreferences, spec_opts ModuleSpecifierOptions) ([]string, SpecifierResultKind) {
	src_dir := fs.get_directory_path(importing_file.file_name)
	module_paths := get_all_module_paths_for_specifiers(importing_file.file_name, src_dir,
		module_file_name, mut host)
	rel_pref, allowed_endings := resolve_specifier_preferences(user_prefs, mut host,
		options, importing_file, '', spec_opts.override_import_mode)

	mut imported_in_nm := false
	for mp in module_paths {
		if mp.is_in_node_modules {
			imported_in_nm = true
			break
		}
	}

	mut paths_specs := []string{}
	mut redirect_specs := []string{}
	mut nm_specs := []string{}
	mut rel_specs := []string{}

	mut mode := spec_opts.override_import_mode
	if mode == .none_ {
		mode = host.get_default_resolution_mode_for_file(importing_file.file_name)
	}

	for mp in module_paths {
		mut nm_spec := ''
		if mp.is_in_node_modules {
			if s := try_get_module_name_as_node_module(mp, src_dir, importing_file, mut host,
				options, allowed_endings, false, spec_opts.override_import_mode) {
				nm_spec = s
			}
		}
		if nm_spec != '' && !is_excluded_by_specifier_list(nm_spec, user_prefs.auto_import_specifier_exclude_globs) {
			nm_specs << nm_spec
			if mp.is_redirect {
				return nm_specs, .node_modules
			}
		}

		local := get_local_module_specifier(mp.file_name, src_dir, options, mut host,
			mode, rel_pref, allowed_endings, user_prefs.auto_import_specifier_exclude_globs,
			mp.is_redirect || nm_spec != '')
		if local == '' || is_excluded_by_specifier_list(local, user_prefs.auto_import_specifier_exclude_globs) {
			continue
		}
		if mp.is_redirect {
			redirect_specs << local
		} else if path_is_bare_specifier(local) {
			if local.contains('/node_modules/') {
				rel_specs << local
			} else {
				paths_specs << local
			}
		} else if !imported_in_nm || mp.is_in_node_modules {
			rel_specs << local
		}
	}

	if paths_specs.len > 0 {
		return paths_specs, .paths
	}
	if redirect_specs.len > 0 {
		return redirect_specs, .redirect
	}
	if nm_specs.len > 0 {
		return nm_specs, .node_modules
	}
	return rel_specs, .relative
}

// ============================================================================
// Internal Helpers
// ============================================================================

@[direct_array_access; inline]
fn find_byte_fast(s string, start int, target u8) int {
	if start < 0 || start >= s.len {
		return -1
	}
	if s.len - start >= 16 {
		return mem.find_byte_str_simd(s, start, target)
	}
	for i in start .. s.len {
		if s[i] == target {
			return i
		}
	}
	return -1
}

@[direct_array_access; inline]
fn count_byte_fast(s string, target u8) int {
	if s.len >= 16 {
		view := unsafe {
			array{
				data:         s.str
				len:          s.len
				cap:          s.len
				element_size: 1
				flags:        .is_slice | .noscan_data
			}
		}
		return mem.count_byte_simd(view, target)
	}
	mut count := 0
	for i in 0 .. s.len {
		if s[i] == target {
			count++
		}
	}
	return count
}

fn path_is_bare_specifier(p string) bool {
	return !fs.path_is_absolute(p) && !fs.path_is_relative(p)
}

fn is_excluded_by_specifier_list(spec string, excludes []string) bool {
	for ex in excludes {
		if ex != '' && spec.contains(ex) {
			return true
		}
	}
	return false
}

fn get_all_module_paths_for_specifiers(importing_file_name string, source_dir string, imported_file_name string, mut host SpecifierHost) []ModulePath {
	cwd := host.current_directory
	canon_imported := fs.to_path(imported_file_name, cwd, host.use_case_sensitive_file_names)
	redirect := host.project_reference_redirects[canon_imported] or { '' }

	mut targets := []string{}
	if redirect != '' {
		targets << fs.get_normalized_absolute_path(redirect, cwd)
	}
	targets << fs.get_normalized_absolute_path(imported_file_name, cwd)

	mut results := []ModulePath{}
	if host.symlink_dirs_by_realpath.len > 0 {
		cmp_opts := fs.ComparePathsOptions{
			use_case_sensitive_file_names: host.use_case_sensitive_file_names
			current_directory:             cwd
		}
		mut dir := fs.get_directory_path(fs.get_normalized_absolute_path(imported_file_name,
			cwd))
		for {
			canon_dir := fs.ensure_trailing_directory_separator(fs.to_path(dir, cwd,
				host.use_case_sensitive_file_names))
			if sym_dirs := host.symlink_dirs_by_realpath[canon_dir] {
				if !fs.starts_with_directory(importing_file_name, dir, host.use_case_sensitive_file_names) {
					for target in targets {
						if fs.starts_with_directory(target, dir, host.use_case_sensitive_file_names) {
							rel := fs.get_relative_path_from_directory(dir, target, cmp_opts)
							for sdir in sym_dirs {
								opt := fs.resolve_path(sdir, rel)
								results << ModulePath{
									file_name:          opt
									is_in_node_modules: opt.contains('/node_modules/')
									is_redirect:        target == redirect
								}
							}
						}
					}
				}
			}
			parent := fs.get_directory_path(dir)
			if parent == dir {
				break
			}
			dir = parent
		}
	}
	for t in targets {
		results << ModulePath{
			file_name:          t
			is_in_node_modules: t.contains('/node_modules/')
			is_redirect:        t == redirect
		}
	}

	// Sort closest to source_dir first
	mut sorted := []ModulePath{cap: results.len}
	mut remaining := results.clone()
	mut dir := source_dir
	for remaining.len > 0 {
		dir_start := fs.ensure_trailing_directory_separator(dir)
		mut in_dir := []ModulePath{}
		mut next_rem := []ModulePath{}
		for mp in remaining {
			if mp.file_name.starts_with(dir_start) {
				in_dir << mp
			} else {
				next_rem << mp
			}
		}
		if in_dir.len > 0 {
			sort_module_paths(mut in_dir, host.use_case_sensitive_file_names)
			sorted << in_dir
		}
		remaining = next_rem.clone()
		parent := fs.get_directory_path(dir)
		if parent == dir {
			break
		}
		dir = parent
	}
	if remaining.len > 0 {
		sort_module_paths(mut remaining, host.use_case_sensitive_file_names)
		sorted << remaining
	}
	return sorted
}

fn sort_module_paths(mut paths []ModulePath, case_sensitive bool) {
	paths.sort_with_compare(fn [case_sensitive] (a &ModulePath, b &ModulePath) int {
		if a.is_redirect != b.is_redirect {
			return if a.is_redirect { -1 } else { 1 }
		}
		ac := count_byte_fast(a.file_name, `/`)
		bc := count_byte_fast(b.file_name, `/`)
		if ac != bc {
			return if ac < bc { -1 } else { 1 }
		}
		return fs.compare_paths(a.file_name, b.file_name, fs.ComparePathsOptions{
			use_case_sensitive_file_names: case_sensitive
		})
	})
}

fn resolve_specifier_preferences(prefs UserPreferences, mut host SpecifierHost, options &CompilerOptions, importing_file SourceFileSpecifierInfo, old_spec string, override_mode ResolutionMode) (SpecifierRelativePreference, []ModuleSpecifierEnding) {
	mut rel_pref := SpecifierRelativePreference.shortest
	if old_spec != '' {
		rel_pref = if fs.is_external_module_name_relative(old_spec) {
			SpecifierRelativePreference.relative
		} else {
			SpecifierRelativePreference.non_relative
		}
	} else {
		match prefs.import_module_specifier_preference {
			.relative { rel_pref = .relative }
			.non_relative { rel_pref = .non_relative }
			.project_relative { rel_pref = .external_non_relative }
			else {}
		}
	}

	mr := options.get_module_resolution_kind()
	is_nodenext := mr == .node16 || mr == .nodenext
	allow_ts_ext := options.allow_importing_ts_extensions_from(importing_file.file_name)
	file_mode := host.get_default_resolution_mode_for_file(importing_file.file_name)
	eff_mode := if override_mode != .none_ { override_mode } else { file_mode }

	if eff_mode == .esnext && is_nodenext {
		endings := if allow_ts_ext {
			[ModuleSpecifierEnding.ts_extension, .js_extension]
		} else {
			[ModuleSpecifierEnding.js_extension]
		}
		return rel_pref, endings
	}

	mut preferred := ModuleSpecifierEnding.minimal
	if old_spec != '' {
		if fs.has_js_file_extension(old_spec) {
			preferred = .js_extension
		} else if old_spec.ends_with('/index') {
			preferred = .index
		}
	} else {
		match prefs.import_module_specifier_ending {
			.js {
				if !options.get_allow_importing_ts_extensions() {
					preferred = .js_extension
				} else {
					preferred = infer_ending_from_imports(importing_file)
					if preferred != .js_extension {
						preferred = .ts_extension
					}
				}
			}
			.minimal {
				preferred = .minimal
			}
			.index {
				preferred = .index
			}
			else {
				preferred = infer_ending_from_imports(importing_file)
				if !options.get_allow_importing_ts_extensions() && preferred == .ts_extension {
					preferred = .minimal
				}
			}
		}
	}

	endings := match preferred {
		.js_extension {
			if allow_ts_ext {
				[ModuleSpecifierEnding.js_extension, .ts_extension, .minimal, .index]
			} else {
				[ModuleSpecifierEnding.js_extension, .minimal, .index]
			}
		}
		.ts_extension {
			[ModuleSpecifierEnding.ts_extension, .minimal, .js_extension, .index]
		}
		.index {
			if allow_ts_ext {
				[ModuleSpecifierEnding.index, .minimal, .ts_extension, .js_extension]
			} else {
				[ModuleSpecifierEnding.index, .minimal, .js_extension]
			}
		}
		.minimal {
			if allow_ts_ext {
				[ModuleSpecifierEnding.minimal, .index, .ts_extension, .js_extension]
			} else {
				[ModuleSpecifierEnding.minimal, .index, .js_extension]
			}
		}
	}
	return rel_pref, endings
}

fn infer_ending_from_imports(file SourceFileSpecifierInfo) ModuleSpecifierEnding {
	mut uses_js := false
	for imp in file.imports {
		if fs.path_is_relative(imp) {
			if fs.has_ts_file_extension(imp) {
				return .ts_extension
			}
			if fs.has_js_file_extension(imp) {
				uses_js = true
			}
		}
	}
	return if uses_js { .js_extension } else { .minimal }
}

fn get_local_module_specifier(module_file_name string, source_dir string, options &CompilerOptions, mut host SpecifierHost, import_mode ResolutionMode, rel_pref SpecifierRelativePreference, allowed_endings []ModuleSpecifierEnding, exclude_globs []string, paths_only bool) string {
	has_paths := if p := options.paths { p.len() > 0 } else { false }
	if paths_only && !has_paths {
		return ''
	}

	mut rel_path := ''
	if rd := options.root_dirs {
		if rd.len > 0 {
			rel_path = try_get_module_name_from_root_dirs(rd, module_file_name, source_dir,
				allowed_endings, options, mut host)
		}
	}
	if rel_path == '' {
		cmp_opts := fs.ComparePathsOptions{
			use_case_sensitive_file_names: host.use_case_sensitive_file_names
			current_directory:             host.current_directory
		}
		raw_rel := fs.ensure_path_is_non_module_name(fs.get_relative_path_from_directory(source_dir,
			module_file_name, cmp_opts))
		rel_path = process_ending(raw_rel, allowed_endings, options, mut host)
	}

	if (!has_paths && options.base_url == '' && !options.get_resolve_package_json_imports())
		|| rel_pref == .relative {
		return if paths_only { '' } else { rel_path }
	}

	base_dir := if options.get_paths_base_path(host.current_directory) != '' {
		fs.get_normalized_absolute_path(options.get_paths_base_path(host.current_directory),
			host.current_directory)
	} else if options.base_url != '' {
		fs.get_normalized_absolute_path(options.base_url, host.current_directory)
	} else {
		host.current_directory
	}

	rel_to_base := get_relative_path_if_same_volume(module_file_name, base_dir, host.use_case_sensitive_file_names)
	if rel_to_base == '' {
		return if paths_only { '' } else { rel_path }
	}

	mut from_imports := ''
	if !paths_only {
		prefer_ts := ModuleSpecifierEnding.ts_extension in allowed_endings
			&& (allowed_endings.index(.ts_extension) < allowed_endings.index(.js_extension))
		from_imports = try_get_module_name_from_pkg_imports(module_file_name, source_dir,
			options, mut host, import_mode, prefer_ts)
	}

	mut from_paths := ''
	if (paths_only || from_imports == '') && has_paths {
		if p := options.paths {
			from_paths = try_get_module_name_from_paths(rel_to_base, &p, allowed_endings,
				base_dir, mut host, options)
		}
	}
	if from_paths == '' && !paths_only && options.base_url != ''
		&& !rel_to_base.starts_with('..') {
		from_paths = process_ending(rel_to_base, allowed_endings, options, mut host)
	}

	if paths_only {
		return from_paths
	}

	maybe_non_rel := if from_imports != '' { from_imports } else { from_paths }
	if maybe_non_rel == '' {
		return rel_path
	}

	rel_excl := is_excluded_by_specifier_list(rel_path, exclude_globs)
	non_rel_excl := is_excluded_by_specifier_list(maybe_non_rel, exclude_globs)
	if !rel_excl && non_rel_excl {
		return rel_path
	}
	if rel_excl && !non_rel_excl {
		return maybe_non_rel
	}

	if rel_pref == .non_relative && !fs.path_is_relative(maybe_non_rel) {
		return maybe_non_rel
	}

	if rel_pref == .external_non_relative && !fs.path_is_relative(maybe_non_rel) {
		proj_dir := if options.config_file_path != '' {
			fs.to_path(fs.get_directory_path(options.config_file_path), host.current_directory,
				host.use_case_sensitive_file_names)
		} else {
			fs.to_path(host.current_directory, host.current_directory, host.use_case_sensitive_file_names)
		}
		canon_src := fs.to_path(source_dir, host.current_directory, host.use_case_sensitive_file_names)
		mod_path := fs.to_path(module_file_name, proj_dir, host.use_case_sensitive_file_names)
		cmp_opts := fs.ComparePathsOptions{
			use_case_sensitive_file_names: host.use_case_sensitive_file_names
			current_directory:             host.current_directory
		}
		src_internal := fs.contains_path(proj_dir, canon_src, cmp_opts)
		tgt_internal := fs.contains_path(proj_dir, mod_path, cmp_opts)
		if src_internal != tgt_internal {
			return maybe_non_rel
		}
		nearest_tgt := host.get_nearest_ancestor_dir_with_package_json(fs.get_directory_path(mod_path))
		nearest_src := host.get_nearest_ancestor_dir_with_package_json(source_dir)
		if nearest_tgt != nearest_src && (nearest_tgt == '' || nearest_src == ''
			|| fs.compare_paths(nearest_tgt, nearest_src, cmp_opts) != 0) {
			return maybe_non_rel
		}
		return rel_path
	}

	if maybe_non_rel.starts_with('..') || count_path_components(rel_path) < count_path_components(maybe_non_rel) {
		return rel_path
	}
	return maybe_non_rel
}

fn count_path_components(p string) int {
	return count_byte_fast(p, `/`) + 1
}

fn get_relative_path_if_same_volume(path string, dir_path string, case_sensitive bool) string {
	rel := fs.get_relative_path_from_directory(dir_path, path, fs.ComparePathsOptions{
		use_case_sensitive_file_names: case_sensitive
		current_directory:             dir_path
	})
	if fs.is_rooted_disk_path(rel) {
		return ''
	}
	return rel
}

fn process_ending(file_name string, allowed_endings []ModuleSpecifierEnding, options &CompilerOptions, mut host SpecifierHost) string {
	if fs.file_extension_is_one_of(file_name, [fs.ext_json, fs.ext_mjs, fs.ext_cjs]) {
		return file_name
	}
	no_ext := fs.remove_file_extension(file_name)
	if file_name == no_ext {
		return file_name
	}
	js_prio := allowed_endings.index(.js_extension)
	ts_prio := allowed_endings.index(.ts_extension)
	if fs.file_extension_is_one_of(file_name, [fs.ext_mts, fs.ext_cts]) && ts_prio >= 0
		&& (js_prio < 0 || ts_prio < js_prio) {
		return file_name
	}
	if fs.file_extension_is_one_of(file_name, [fs.ext_dmts, fs.ext_dcts]) {
		decl_ext := fs.get_declaration_file_extension(file_name)
		js_ext := if decl_ext == fs.ext_dmts { fs.ext_mjs } else { fs.ext_cjs }
		return file_name[..file_name.len - decl_ext.len] + js_ext
	}
	if fs.file_extension_is_one_of(file_name, [fs.ext_mts, fs.ext_cts]) {
		return no_ext + try_get_js_extension_for_file(file_name, options)
	}

	first := if allowed_endings.len > 0 {
		allowed_endings[0]
	} else {
		ModuleSpecifierEnding.minimal
	}
	match first {
		.minimal {
			if no_ext.ends_with('/index') {
				without_idx := no_ext[..no_ext.len - '/index'.len]
				if !try_any_file_exists(mut host, without_idx) {
					return without_idx
				}
			}
			return no_ext
		}
		.index {
			return no_ext
		}
		.js_extension {
			js_ext := try_get_js_extension_for_file(file_name, options)
			return if js_ext != '' { no_ext + js_ext } else { file_name }
		}
		.ts_extension {
			if fs.is_declaration_file_name(file_name) {
				ext_less_prio := allowed_endings.index(.minimal)
				if ext_less_prio >= 0 && (js_prio < 0 || ext_less_prio < js_prio) {
					return no_ext
				}
				js_ext := try_get_js_extension_for_file(file_name, options)
				return if js_ext != '' { no_ext + js_ext } else { no_ext }
			}
			return file_name
		}
	}
}

fn try_any_file_exists(mut host SpecifierHost, base string) bool {
	exts := [fs.ext_ts, fs.ext_tsx, fs.ext_dts, fs.ext_mts, fs.ext_dmts, fs.ext_cts, fs.ext_dcts,
		fs.ext_js, fs.ext_jsx, fs.ext_mjs, fs.ext_cjs, fs.ext_json, '.node']
	for ext in exts {
		full := fs.get_normalized_absolute_path(base + ext, host.current_directory)
		if host.vfs.file_exists(full) {
			return true
		}
	}
	return false
}

fn try_get_module_name_from_root_dirs(root_dirs []string, module_file_name string, source_dir string, allowed_endings []ModuleSpecifierEnding, options &CompilerOptions, mut host SpecifierHost) string {
	mut norm_targets := []string{}
	for rd in root_dirs {
		rel := get_relative_path_if_same_volume(module_file_name, rd, host.use_case_sensitive_file_names)
		if !rel.starts_with('..') {
			norm_targets << rel
		}
	}
	if norm_targets.len == 0 {
		return ''
	}
	mut norm_sources := []string{}
	for rd in root_dirs {
		rel := get_relative_path_if_same_volume(source_dir, rd, host.use_case_sensitive_file_names)
		if !rel.starts_with('..') {
			norm_sources << rel
		}
	}
	cmp_opts := fs.ComparePathsOptions{
		use_case_sensitive_file_names: host.use_case_sensitive_file_names
		current_directory:             host.current_directory
	}
	mut shortest := ''
	mut shortest_seps := 0
	for sp in norm_sources {
		for tp in norm_targets {
			cand := fs.ensure_path_is_non_module_name(fs.get_relative_path_from_directory(sp,
				tp, cmp_opts))
			seps := count_byte_fast(cand, `/`)
			if shortest == '' || seps < shortest_seps {
				shortest = cand
				shortest_seps = seps
			}
		}
	}
	if shortest == '' {
		return ''
	}
	return process_ending(shortest, allowed_endings, options, mut host)
}

fn try_get_module_name_from_paths(rel_to_base string, paths &OrderedPaths, allowed_endings []ModuleSpecifierEnding, base_dir string, mut host SpecifierHost, options &CompilerOptions) string {
	case_sensitive := host.use_case_sensitive_file_names
	for entry in paths.entries {
		subs := entry.substitutions or { continue }
		for pat_text in subs {
			norm := fs.normalize_path(pat_text)
			mut pattern := get_relative_path_if_same_volume(norm, base_dir, case_sensitive)
			if pattern == '' {
				pattern = norm
			}
			star_idx := find_byte_fast(pattern, 0, `*`)
			mut candidates := []string{cap: allowed_endings.len + 1}
			for ending in allowed_endings {
				candidates << process_ending(rel_to_base, [ending], options, mut host)
			}
			if fs.try_get_extension_from_path(pattern) != '' {
				candidates << rel_to_base
			}
			if star_idx >= 0 {
				prefix := pattern[..star_idx]
				suffix := pattern[star_idx + 1..]
				for c in candidates {
					if c.len >= prefix.len + suffix.len
						&& starts_with_case(c, prefix, case_sensitive)
						&& ends_with_case(c, suffix, case_sensitive) {
						matched_star := c[prefix.len..c.len - suffix.len]
						if !fs.path_is_relative(matched_star) {
							return entry.pattern.replace_once('*', matched_star)
						}
					}
				}
			} else {
				for c in candidates {
					if c == pattern {
						return entry.pattern
					}
				}
			}
		}
	}
	return ''
}

fn starts_with_case(s string, prefix string, case_sensitive bool) bool {
	if case_sensitive {
		return s.starts_with(prefix)
	}
	return s.to_lower().starts_with(prefix.to_lower())
}

fn ends_with_case(s string, suffix string, case_sensitive bool) bool {
	if case_sensitive {
		return s.ends_with(suffix)
	}
	return s.to_lower().ends_with(suffix.to_lower())
}

fn try_get_module_name_from_pkg_imports(module_file_name string, source_dir string, options &CompilerOptions, mut host SpecifierHost, import_mode ResolutionMode, prefer_ts bool) string {
	if !options.get_resolve_package_json_imports() {
		return ''
	}
	anc := host.get_nearest_ancestor_dir_with_package_json(source_dir)
	if anc == '' {
		return ''
	}
	info := host.get_package_json_info(fs.combine_paths(anc, 'package.json')) or { return '' }
	pkg := info.contents or { return '' }
	if pkg.fields.imports.kind != .object_kind {
		return ''
	}
	conditions := get_conditions(options, import_mode)
	mr := options.get_module_resolution_kind()
	for prop in pkg.fields.imports.properties {
		k := prop.key
		if k == '#' || k == '#/' || !k.starts_with('#') {
			continue
		}
		if k.starts_with('#/') && mr != .nodenext && mr != .bundler {
			continue
		}
		mode := if k.ends_with('/') {
			SpecifierMatchingMode.directory
		} else if find_byte_fast(k, 0, `*`) >= 0 {
			SpecifierMatchingMode.pattern
		} else {
			SpecifierMatchingMode.exact
		}
		res := try_get_module_name_from_exports_or_imports(options, mut host, module_file_name,
			anc, k, prop.value, conditions, mode, true, prefer_ts)
		if res != '' {
			return res
		}
	}
	return ''
}

struct NodeModulePathParts {
	top_level_node_modules_idx int
	top_level_package_name_idx int
	package_root_idx           int
}

fn get_node_module_path_parts(full_path string) ?NodeModulePathParts {
	mut top_nm := 0
	mut top_pkg := 0
	mut pkg_root := 0
	mut state := 0 // 0=before, 1=nm, 2=scope, 3=content
	mut part_start := 0
	mut part_end := 0
	for part_end >= 0 {
		part_start = part_end
		part_end = find_byte_fast(full_path, part_start + 1, `/`)
		if state == 0 {
			if full_path[part_start..].starts_with('/node_modules/') {
				top_nm = part_start
				top_pkg = part_end
				state = 1
			}
		} else if state == 1 || state == 2 {
			if state == 1 && part_start + 1 < full_path.len && full_path[part_start + 1] == `@` {
				state = 2
			} else {
				pkg_root = part_end
				state = 3
			}
		} else {
			if full_path[part_start..].starts_with('/node_modules/') {
				state = 1
			}
		}
	}
	if state > 1 {
		return NodeModulePathParts{
			top_level_node_modules_idx: top_nm
			top_level_package_name_idx: top_pkg
			package_root_idx:           pkg_root
		}
	}
	return none
}

fn try_get_module_name_as_node_module(path_obj ModulePath, source_dir string, importing_file SourceFileSpecifierInfo, mut host SpecifierHost, options &CompilerOptions, allowed_endings []ModuleSpecifierEnding, pkg_name_only bool, override_mode ResolutionMode) ?string {
	parts := get_node_module_path_parts(path_obj.file_name) or { return none }
	mut module_spec := path_obj.file_name
	mut is_pkg_root := false

	if !pkg_name_only {
		mut pkg_root_idx := parts.package_root_idx
		mut mod_file_name := ''
		for {
			root_idx := if pkg_root_idx < 0 { path_obj.file_name.len } else { pkg_root_idx }
			pkg_root_path := path_obj.file_name[..root_idx]
			pkg_json_path := fs.combine_paths(pkg_root_path, 'package.json')
			mut mod_to_try := path_obj.file_name
			mut found_root := ''
			mut blocked := false
			mut verbatim := false

			pkg_info := host.get_package_json_info(pkg_json_path)
			if pkg_info == none {
				rel_file := if pkg_root_idx + 1 <= mod_to_try.len {
					mod_to_try[pkg_root_idx + 1..]
				} else {
					''
				}
				if rel_file == 'index.d.ts' || rel_file == 'index.js' || rel_file == 'index.ts'
					|| rel_file == 'index.tsx' {
					found_root = pkg_root_path
				}
			} else if pi := pkg_info {
				mut import_mode := override_mode
				if import_mode == .none_ {
					import_mode = host.get_default_resolution_mode_for_file(importing_file.file_name)
				}
				if fs.file_extension_is_one_of(path_obj.file_name, [fs.ext_cjs, fs.ext_cts,
					fs.ext_dcts]) {
					import_mode = .commonjs
				} else if fs.file_extension_is_one_of(path_obj.file_name, [fs.ext_mjs, fs.ext_mts,
					fs.ext_dmts]) {
					import_mode = .esnext
				}
				if pkg := pi.contents {
					if options.get_resolve_package_json_exports()
						&& pkg.fields.exports.kind != .not_present {
						nm_dir_name := pkg_root_path[parts.top_level_package_name_idx + 1..]
						pkg_name := get_package_name_from_types_package_name(nm_dir_name)
						conds := get_conditions(options, import_mode)
						from_exp := try_get_module_name_from_exports(options, mut host,
							path_obj.file_name, pkg_root_path, pkg_name, pkg.fields.exports,
							conds)
						if from_exp != '' {
							mod_to_try = from_exp
							verbatim = true
						} else {
							blocked = true
						}
					}
					if !blocked && !verbatim {
						mut mut_pkg := unsafe { pkg }
						mut dummy_tr := []TraceEntry{}
						vp := mut_pkg.get_version_paths(mut dummy_tr, false)
						if vp.exists {
							sub := mod_to_try[pkg_root_path.len + 1..]
							from_p := try_get_module_name_from_paths(sub, &vp.paths,
								allowed_endings, pkg_root_path, mut host, options)
							if from_p != '' {
								mod_to_try = fs.combine_paths(pkg_root_path, from_p)
							}
						}
						mut main_rel := 'index.js'
						if pkg.fields.typings.valid {
							main_rel = pkg.fields.typings.value
						} else if pkg.fields.types.valid {
							main_rel = pkg.fields.types.value
						} else if pkg.fields.main.valid {
							main_rel = pkg.fields.main.value
						}
						if main_rel != '' {
							main_export := fs.to_path(main_rel, pkg_root_path, host.use_case_sensitive_file_names)
							cmp_opts := fs.ComparePathsOptions{
								use_case_sensitive_file_names: host.use_case_sensitive_file_names
								current_directory:             host.current_directory
							}
							if fs.compare_paths(fs.remove_file_extension(main_export),
								fs.remove_file_extension(mod_to_try), cmp_opts) == 0 {
								found_root = pkg_root_path
							}
						}
					}
				}
			}

			if blocked {
				return none
			}
			if verbatim {
				return mod_to_try
			}
			if found_root != '' {
				module_spec = found_root
				is_pkg_root = true
				break
			}
			if mod_file_name == '' {
				mod_file_name = mod_to_try
			}
			if pkg_root_idx < 0 {
				module_spec = process_ending(mod_file_name, allowed_endings, options,
					mut host)
				break
			}
			next_idx := find_byte_fast(path_obj.file_name, pkg_root_idx + 1, `/`)
			if next_idx < 0 {
				module_spec = process_ending(mod_file_name, allowed_endings, options,
					mut host)
				break
			}
			pkg_root_idx = next_idx
		}
	}

	if path_obj.is_redirect && !is_pkg_root {
		return none
	}
	path_to_top := module_spec[..parts.top_level_node_modules_idx]
	if !starts_with_case(source_dir, path_to_top, host.use_case_sensitive_file_names) {
		return none
	}
	if host.global_typings_cache_location != '' && starts_with_case(host.global_typings_cache_location,
		path_to_top, host.use_case_sensitive_file_names) {
		return none
	}
	nm_name := module_spec[parts.top_level_package_name_idx + 1..]
	return get_package_name_from_types_package_name(nm_name)
}

fn try_get_module_name_from_exports(options &CompilerOptions, mut host SpecifierHost, target_file_path string, pkg_dir string, pkg_name string, exports JsonValue, conditions []string) string {
	if exports.kind == .object_kind && classify_exports_or_imports(&exports) == .subpaths {
		for prop in exports.properties {
			sub_pkg := fs.get_normalized_absolute_path(fs.combine_paths(pkg_name, prop.key),
				'')
			mode := if prop.key.ends_with('/') {
				SpecifierMatchingMode.directory
			} else if find_byte_fast(prop.key, 0, `*`) >= 0 {
				SpecifierMatchingMode.pattern
			} else {
				SpecifierMatchingMode.exact
			}
			res := try_get_module_name_from_exports_or_imports(options, mut host, target_file_path,
				pkg_dir, sub_pkg, prop.value, conditions, mode, false, false)
			if res != '' {
				return res
			}
		}
	}
	return try_get_module_name_from_exports_or_imports(options, mut host, target_file_path,
		pkg_dir, pkg_name, exports, conditions, .exact, false, false)
}

fn try_get_module_name_from_exports_or_imports(options &CompilerOptions, mut host SpecifierHost, target_file_path string, pkg_dir string, pkg_name string, exports JsonValue, conditions []string, mode SpecifierMatchingMode, is_imports bool, prefer_ts bool) string {
	match exports.kind {
		.string_kind {
			str_val := exports.str_val
			path_or_pat := fs.get_normalized_absolute_path(fs.combine_paths(pkg_dir, str_val),
				'')
			mut ext_swapped := ''
			if fs.has_ts_file_extension(target_file_path) {
				ext_swapped = fs.remove_file_extension(target_file_path) +
					try_get_js_extension_for_file(target_file_path, options)
			}
			can_try_ts := prefer_ts && fs.has_implementation_ts_file_extension(target_file_path)
			cmp_opts := fs.ComparePathsOptions{
				use_case_sensitive_file_names: host.use_case_sensitive_file_names
				current_directory:             host.current_directory
			}
			match mode {
				.exact {
					if (ext_swapped != '' && fs.compare_paths(ext_swapped, path_or_pat, cmp_opts) == 0)
						|| fs.compare_paths(target_file_path, path_or_pat, cmp_opts) == 0 {
						return pkg_name
					}
				}
				.directory {
					if can_try_ts && fs.contains_path(path_or_pat, target_file_path, cmp_opts) {
						frag := fs.get_relative_path_from_directory(path_or_pat, target_file_path,
							cmp_opts)
						return fs.get_normalized_absolute_path(fs.combine_paths(fs.combine_paths(pkg_name,
							str_val), frag), '')
					}
					if ext_swapped != '' && fs.contains_path(path_or_pat, ext_swapped, cmp_opts) {
						frag := fs.get_relative_path_from_directory(path_or_pat, ext_swapped,
							cmp_opts)
						return fs.get_normalized_absolute_path(fs.combine_paths(fs.combine_paths(pkg_name,
							str_val), frag), '')
					}
					if !can_try_ts && fs.contains_path(path_or_pat, target_file_path, cmp_opts) {
						frag := fs.get_relative_path_from_directory(path_or_pat, target_file_path,
							cmp_opts)
						return fs.get_normalized_absolute_path(fs.combine_paths(fs.combine_paths(pkg_name,
							str_val), frag), '')
					}
				}
				.pattern {
					star_idx := find_byte_fast(path_or_pat, 0, `*`)
					if star_idx < 0 {
						return ''
					}
					leading := path_or_pat[..star_idx]
					trailing := path_or_pat[star_idx + 1..]
					cs := host.use_case_sensitive_file_names
					if can_try_ts && target_file_path.len >= leading.len + trailing.len
						&& starts_with_case(target_file_path, leading, cs)
						&& ends_with_case(target_file_path, trailing, cs) {
						rep := target_file_path[leading.len..target_file_path.len - trailing.len]
						return pkg_name.replace_once('*', rep)
					}
					if ext_swapped != '' && ext_swapped.len >= leading.len + trailing.len
						&& starts_with_case(ext_swapped, leading, cs)
						&& ends_with_case(ext_swapped, trailing, cs) {
						rep := ext_swapped[leading.len..ext_swapped.len - trailing.len]
						return pkg_name.replace_once('*', rep)
					}
					if !can_try_ts && target_file_path.len >= leading.len + trailing.len
						&& starts_with_case(target_file_path, leading, cs)
						&& ends_with_case(target_file_path, trailing, cs) {
						rep := target_file_path[leading.len..target_file_path.len - trailing.len]
						return pkg_name.replace_once('*', rep)
					}
				}
			}
			return ''
		}
		.array_kind {
			for e in exports.elements {
				res := try_get_module_name_from_exports_or_imports(options, mut host, target_file_path,
					pkg_dir, pkg_name, e, conditions, mode, is_imports, prefer_ts)
				if res != '' {
					return res
				}
			}
			return ''
		}
		.object_kind {
			for prop in exports.properties {
				if prop.key == 'default' || prop.key in conditions
					|| ('types' in conditions && is_applicable_versioned_types_key(prop.key)) {
					res := try_get_module_name_from_exports_or_imports(options, mut host,
						target_file_path, pkg_dir, pkg_name, prop.value, conditions,
						mode, is_imports, prefer_ts)
					if res != '' {
						return res
					}
				}
			}
			return ''
		}
		else {
			return ''
		}
	}
}
