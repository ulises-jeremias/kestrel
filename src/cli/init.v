module cli

import diag
import fs
import module as tsmod
import strings

pub fn write_init_tsconfig(opts &tsmod.CompilerOptions, fsys fs.VFS, current_dir string) (string, ?diag.Diagnostic) {
	target_path := fs.normalize_path(fs.combine_paths(current_dir, 'tsconfig.json'))
	if fsys.file_exists(target_path) {
		return '', diag.new_diagnostic_by_code(0, '', 0, 0, 5054, target_path)
	}

	content := generate_tsconfig_text(opts, current_dir)
	mut mut_fs := unsafe { fsys }
	mut_fs.write_file(target_path, content) or {
		return '', diag.new_diagnostic_by_code(0, '', 0, 0, 5083, target_path)
	}

	mut out := strings.new_builder(256)
	out.write_string('\nCreated a new tsconfig.json\n\n')
	out.write_string('You can learn more at https://aka.ms/tsconfig\n\n')
	return out.str(), none
}

fn rel_or_keep(p string, current_dir string) string {
	norm := fs.normalize_path(p)
	base := fs.ensure_trailing_directory_separator(fs.normalize_path(current_dir))
	if norm.starts_with(base) {
		return './' + norm[base.len..]
	}
	return p
}

fn generate_tsconfig_text(opts &tsmod.CompilerOptions, current_dir string) string {
	target_str := if opts.target != .none_ { opts.target.str().to_lower() } else { 'esnext' }
	module_str := if opts.module != .none_ { opts.module.str().to_lower() } else { 'nodenext' }
	strict_val := if !opts.strict.is_unknown() { opts.strict.is_true() } else { true }

	mut sb := strings.new_builder(1024)
	sb.write_string('{\n')
	sb.write_string('  // Visit https://aka.ms/tsconfig to read more about this file\n')
	sb.write_string('  "compilerOptions": {\n')
	sb.write_string('    // File Layout\n')
	if opts.root_dir != '' {
		sb.write_string('    "rootDir": "${rel_or_keep(opts.root_dir, current_dir)}",\n')
	} else {
		sb.write_string('    // "rootDir": "./src",\n')
	}
	if opts.out_dir != '' {
		sb.write_string('    "outDir": "${rel_or_keep(opts.out_dir, current_dir)}",\n')
	} else {
		sb.write_string('    // "outDir": "./dist",\n')
	}
	sb.write_string('\n')
	sb.write_string('    // Environment Settings\n')
	sb.write_string('    // See also https://aka.ms/tsconfig/module\n')
	sb.write_string('    "module": "${module_str}",\n')
	sb.write_string('    "target": "${target_str}",\n')
	if libs := opts.lib {
		quoted := libs.map('"${it}"').join(', ')
		sb.write_string('    "lib": [${quoted}],\n')
	}
	sb.write_string('    "types": [],\n')
	sb.write_string('\n')
	sb.write_string('    // Other Outputs\n')
	sb.write_string('    "sourceMap": ${opts.source_map.is_true()},\n')
	sb.write_string('    "declaration": ${opts.declaration.is_true()},\n')
	sb.write_string('    "declarationMap": ${opts.declaration_map.is_true()},\n')
	sb.write_string('\n')
	sb.write_string('    // Stricter Typechecking Options\n')
	sb.write_string('    "noUncheckedIndexedAccess": true,\n')
	sb.write_string('    "exactOptionalPropertyTypes": true,\n')
	sb.write_string('\n')
	sb.write_string('    // Recommended Options\n')
	sb.write_string('    "strict": ${strict_val},\n')
	if opts.jsx != .none_ {
		sb.write_string('    "jsx": "${opts.jsx.str()}",\n')
	} else {
		sb.write_string('    "jsx": "react-jsx",\n')
	}
	sb.write_string('    "verbatimModuleSyntax": true,\n')
	sb.write_string('    "isolatedModules": true,\n')
	sb.write_string('    "noUncheckedSideEffectImports": true,\n')
	sb.write_string('    "moduleDetection": "force",\n')
	sb.write_string('    "skipLibCheck": true\n')
	sb.write_string('  }\n')
	sb.write_string('}\n')
	return sb.str()
}
