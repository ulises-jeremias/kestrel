module main

import src.fs
import src.module as tsmod

fn test_p21c_wildcard_stem_table_growth_and_case_insensitive() {
	for case_sensitive in [true, false] {
		disk := fs.new_os_fs_with_case(case_sensitive)
		cached := fs.new_dir_cache(disk)
		mut ov := fs.new_overlay_fs(cached, '/p21c')
		// Populate 120 distinct stems (> initial WildcardStemTable cap of 64)
		// plus stem collisions (.ts vs .d.ts vs .js) so both rehash and collision arms run.
		for i in 0 .. 120 {
			ov.set_overlay('/p21c/src/mod_${i}.ts', 'export const v${i} = ${i};', 1)
			if i % 5 == 0 {
				ov.set_overlay('/p21c/src/mod_${i}.d.ts', 'export declare const v${i}: number;',
					1)
			}
			if i % 7 == 0 {
				ov.set_overlay('/p21c/src/mod_${i}.js', 'export const v${i} = ${i};', 1)
			}
		}
		cfg := '{"compilerOptions":{"allowJs":true},"include":["src/**/*"]}'
		parsed := tsmod.parse_tsconfig_from_text('/p21c/tsconfig.json', cfg, ov, '/p21c',
			none, none)
		assert parsed.errors.len == 0, 'unexpected errors: ${parsed.errors}'
		// Group 0 (.ts/.tsx/.d.ts) deduplicates 24 .d.ts collisions down to 120 .ts files;
		// group 3 (.js/.jsx) retains all 18 .js files (i % 7 == 0) when allowJs is true.
		assert parsed.file_names.len == 138, 'case_sensitive=${case_sensitive} got ${parsed.file_names.len}'
		assert !parsed.file_names.any(it.ends_with('.d.ts'))
		assert parsed.file_names.filter(it.ends_with('.ts')).len == 120
		assert parsed.file_names.filter(it.ends_with('.js')).len == 18
	}
}

fn test_p21c_resolver_dir_listing_reload_under_gc_or_manual() {
	disk := fs.new_os_fs_with_case(true)
	cached := fs.new_dir_cache(disk)
	mut ov := fs.new_overlay_fs(cached, '/p21c_res')
	ov.set_overlay('/p21c_res/src/index.ts', 'import "./a";', 1)
	ov.set_overlay('/p21c_res/src/a.ts', 'export const a = 1;', 1)
	mut resolver := tsmod.new_module_resolver(ov, '/p21c_res', tsmod.CompilerOptions{
		module:            .esnext
		module_resolution: .bundler
	})
	for _ in 0 .. 8 {
		r1, _ := resolver.resolve_module_name('./a', '/p21c_res/src/index.ts', .esnext,
			none)
		assert r1.resolved_file_name == '/p21c_res/src/a.ts'
		r_miss, _ := resolver.resolve_module_name('./missing_dir/x', '/p21c_res/src/index.ts',
			.esnext, none)
		assert !r_miss.is_resolved()
		resolver.bump_fs_generation()
	}
	resolver.clear_caches()
}
