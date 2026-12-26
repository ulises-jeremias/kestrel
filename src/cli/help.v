module cli

import diag
import module as tsmod
import strings

pub const kestrel_version = '7.2.0-kestrel'

// format_version_string renders the localized `Version ...` CLI line.
pub fn format_version_string(cat ?&diag.LocaleCatalog) string {
	if tmpl := diag.diagnostic_by_code(6029) {
		return diag.localize_template(tmpl, cat, kestrel_version) + '\n'
	}
	return 'Version ${kestrel_version}\n'
}

// format_help_string renders the standard or `--build` CLI help text.
pub fn format_help_string(all bool, is_build bool, cat ?&diag.LocaleCatalog) string {
	mut sb := strings.new_builder(2048)
	sb.write_string('tsc: The TypeScript Compiler - ${format_version_string(cat)}\n')
	if is_build {
		sb.write_string('BUILD OPTIONS\n\n')
		sb.write_string('Using --build (-b) will make tsc behave more like a build orchestrator than a compiler.\n\n')
		for decl in tsmod.options_for_build() {
			if decl.name == 'build' {
				continue
			}
			flag := if decl.short_name != '' {
				'-${decl.short_name}, --${decl.name}'
			} else {
				'--${decl.name}'
			}
			sb.write_string('  ${flag:-26} ${decl.description}\n')
		}
		sb.write_string('\n')
		return unsafe { sb.str_and_free() }
	}

	sb.write_string('COMMON COMMANDS\n\n')
	sb.write_string('  tsc\n')
	sb.write_string('  Compiles the current project (tsconfig.json in the working directory).\n\n')
	sb.write_string('  tsc app.ts util.ts\n')
	sb.write_string('  Ignoring tsconfig.json, compiles the specified files with default compiler options.\n\n')
	sb.write_string('  tsc -b\n')
	sb.write_string('  Build a composite project in the working directory.\n\n')
	sb.write_string('  tsc --init\n')
	sb.write_string('  Creates a tsconfig.json with the recommended settings in the working directory.\n\n')
	sb.write_string('  tsc -p ./path/to/tsconfig.json\n')
	sb.write_string('  Compiles the TypeScript project located at the specified path.\n\n')
	sb.write_string('  tsc --help --all\n')
	sb.write_string('  An expanded version of this information, showing all possible compiler options.\n\n')
	sb.write_string('  tsc --noEmit\n')
	sb.write_string('  Compiles the current project without emitting output files.\n\n')

	mut decls := tsmod.options_declarations()
	if !all {
		sb.write_string('COMMAND LINE FLAGS & COMMON COMPILER OPTIONS\n\n')
		for d in decls {
			if d.show_in_simplified_help {
				flag := if d.short_name != '' {
					'-${d.short_name}, --${d.name}'
				} else {
					'--${d.name}'
				}
				sb.write_string('  ${flag:-26} ${d.description}\n')
			}
		}
		sb.write_string('  --singleThreaded           Run type checking on a single thread.\n')
		sb.write_string('  --checkers <N>             Number of parallel type checker threads.\n')
		sb.write_string('  --fast                     Shared type store with work-stealing checker.\n')
		sb.write_string('  --lsp --stdio              Run Kestrel Language Server over stdio.\n')
		sb.write_string('  --api                      Run Kestrel programmatic compiler API.\n')
	} else {
		sb.write_string('ALL COMPILER OPTIONS\n\n')
		decls.sort(a.name.to_lower() < b.name.to_lower())
		for d in decls {
			flag := if d.short_name != '' { '-${d.short_name}, --${d.name}' } else { '--${d.name}' }
			sb.write_string('  ${flag:-36} ${d.description}\n')
		}
		sb.write_string('\nBUILD OPTIONS\n\n')
		for d in tsmod.options_for_build() {
			flag := if d.short_name != '' { '-${d.short_name}, --${d.name}' } else { '--${d.name}' }
			sb.write_string('  ${flag:-36} ${d.description}\n')
		}
	}
	sb.write_string('\nYou can learn about all of the compiler options at https://aka.ms/tsc\n')
	return unsafe { sb.str_and_free() }
}
