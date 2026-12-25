module cli_integration_test

import os
import src.cli
import src.fs

struct OutCap {
mut:
	out string
	err string
}

fn run_cli_mem(args []string, cwd string) (int, string, string) {
	mut cap := &OutCap{}
	fsys := fs.new_os_fs()
	io := cli.CliIo{
		out_fn: fn [mut cap] (s string) {
			cap.out += s
		}
		err_fn: fn [mut cap] (s string) {
			cap.err += s
		}
		is_tty: false
	}
	code := cli.run_with_io(args, cwd, fsys, io)
	return code, cap.out, cap.err
}

fn make_tmp_dir(tag string) string {
	dir := os.join_path(os.temp_dir(), 'kestrel_cli_int_${tag}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	return fs.normalize_path(dir)
}

fn test_cli_version_help_init_and_show_config() {
	tmp := make_tmp_dir('basic_flags')
	defer {
		os.rmdir_all(tmp) or {}
	}

	// --version
	c_ver, out_ver, _ := run_cli_mem(['kestrel', '--version'], tmp)
	assert c_ver == 0
	assert out_ver.trim_space() == 'Version 7.2.0-kestrel'

	// --help & --help --all
	c_help, out_help, _ := run_cli_mem(['kestrel', '--help'], tmp)
	assert c_help == 0
	assert out_help.contains('COMMON COMMANDS')
	c_all, out_all, _ := run_cli_mem(['kestrel', '--help', '--all'], tmp)
	assert c_all == 0
	assert out_all.contains('ALL COMPILER OPTIONS')
	assert out_all.contains('BUILD OPTIONS')

	// --init
	c_init, out_init, _ := run_cli_mem(['kestrel', '--init', '--strict', 'true', '--outDir', './dist'], tmp)
	assert c_init == 0
	assert out_init.contains('Created a new tsconfig.json')
	cfg_path := fs.combine_paths(tmp, 'tsconfig.json')
	assert os.exists(cfg_path)
	cfg_txt := os.read_file(cfg_path) or { panic(err) }
	assert cfg_txt.contains('"outDir": "./dist"')
	assert cfg_txt.contains('// Style Options')
	assert out_init == '\nCreated a new tsconfig.json\n\nYou can learn more at https://aka.ms/tsconfig\n'

	// --init again prints TS5054 and exits 0 (matching tsc 7.1.2)
	c_init2, out_init2, _ := run_cli_mem(['kestrel', '--init'], tmp)
	assert c_init2 == 0
	assert out_init2.contains('TS5054')

	// --showConfig
	os.write_file(cfg_path, '{
  "compilerOptions": {
    "target": "es2022",
    "module": "esnext",
    "strict": true,
    "skipLibCheck": true,
    "outDir": "./dist"
  },
  "include": ["src/**/*.ts"]
}') or { panic(err) }
	os.mkdir_all(fs.combine_paths(tmp, 'src')) or { panic(err) }
	os.write_file(fs.combine_paths(tmp, 'src/a.ts'), 'export const a: number = 1;\n') or {
		panic(err)
	}

	c_show, out_show, _ := run_cli_mem(['kestrel', '--showConfig'], tmp)
	assert c_show == 0
	assert out_show.contains('"compilerOptions"')
	assert out_show.contains('"target": "es2022"')
	assert out_show.contains('"module": "esnext"')
	assert out_show.contains('"files"')

	// --lsp & --api CLI validation (exit 3 on invalid combinations/unknown callbacks)
	c_lsp, _, err_lsp := run_cli_mem(['kestrel', '--lsp'], tmp)
	assert c_lsp == 3
	assert err_lsp.contains('--stdio')
	c_both, _, err_both := run_cli_mem(['kestrel', '--lsp', '--api'], tmp)
	assert c_both == 3
	assert err_both.contains('cannot be used together')
	c_api, _, err_api := run_cli_mem(['kestrel', '--api', '--callbacks', 'bogus'], tmp)
	assert c_api == 3
	assert err_api.contains('unknown callback')

	// -b not first -> TS6369
	c_bad_b, out_bad_b, _ := run_cli_mem(['kestrel', '--noEmit', '-b'], tmp)
	assert c_bad_b == 1
	assert out_bad_b.contains('TS6369')
}

fn test_cli_multifile_ts_jsx_js_emit_and_extended_diagnostics() {
	tmp := make_tmp_dir('ts_jsx_js')
	defer {
		os.rmdir_all(tmp) or {}
	}
	src := fs.combine_paths(tmp, 'src')
	dist := fs.combine_paths(tmp, 'dist')
	os.mkdir_all(src) or { panic(err) }

	os.write_file(fs.combine_paths(src, 'helper.js'), '
export function greet(name) {
	return "hi " + name;
}
') or { panic(err) }

	os.write_file(fs.combine_paths(src, 'jsx.d.ts'), '
declare namespace JSX {
	interface Element {}
	interface IntrinsicElements {
		span: { children?: any };
	}
}
') or { panic(err) }

	os.write_file(fs.combine_paths(src, 'comp.tsx'), '
export interface Props { label: string; }
export function Badge(p: Props) {
	return <span>{p.label}</span>;
}
') or { panic(err) }

	os.write_file(fs.combine_paths(src, 'main.ts'), '
import { greet } from "./helper";
import { Badge } from "./comp";
export const msg: string = greet("kestrel");
export const el = Badge({ label: msg });
') or { panic(err) }

	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2022",
    "module": "esnext",
    "jsx": "react-jsx",
    "allowJs": true,
    "strict": true,
    "skipLibCheck": true,
    "declaration": true,
    "sourceMap": true,
    "incremental": true,
    "rootDir": "./src",
    "outDir": "./dist"
  },
  "include": ["src/**/*"]
}') or { panic(err) }

	// Run with emit + --extendedDiagnostics + --listEmittedFiles
	c1, out1, _ := run_cli_mem(['kestrel', '-p', tmp, '--extendedDiagnostics', '--listEmittedFiles',
		'--pretty', 'false'], tmp)
	if c1 != 0 {
		eprintln('CLI out1:\n${out1}')
	}
	assert c1 == 0
	assert out1.contains('TSFILE:')
	assert os.exists(fs.combine_paths(dist, 'main.js'))
	assert os.exists(fs.combine_paths(dist, 'main.js.map'))
	assert os.exists(fs.combine_paths(dist, 'main.d.ts'))
	assert os.exists(fs.combine_paths(dist, 'comp.js'))
	assert os.exists(fs.combine_paths(dist, 'comp.d.ts'))
	assert os.exists(fs.combine_paths(dist, 'tsconfig.tsbuildinfo'))

	// Verify exact bench/suite/run.py --extendedDiagnostics line format
	required_int_labels := ['Files:', 'Lines:', 'Identifiers:', 'Symbols:', 'Types:', 'Instantiations:',
		'Memory allocs:']
	mut matched_count := 0
	for line in out1.split_into_lines() {
		for lbl in required_int_labels {
			if line.starts_with(lbl) {
				val := line[lbl.len..].trim_space()
				assert val.len > 0
				for ch in val {
					assert ch >= `0` && ch <= `9`
				}
				matched_count++
			}
		}
	}
	assert matched_count == required_int_labels.len
	assert out1.contains('Memory used:')
	assert out1.contains('K\n')
	assert out1.contains('Parse time:')
	assert out1.contains('Total time:')

	// --listFilesOnly & --explainFiles
	c_lf, out_lf, _ := run_cli_mem(['kestrel', '-p', tmp, '--listFilesOnly'], tmp)
	assert c_lf == 0
	assert out_lf.contains('main.ts')
	c_ef, out_ef, _ := run_cli_mem(['kestrel', '-p', tmp, '--noEmit', '--explainFiles'], tmp)
	assert c_ef == 0
	assert out_ef.contains('Root file') || out_ef.contains('Imported via')
}

fn test_cli_single_vs_4c_vs_fast_determinism() {
	tmp := make_tmp_dir('modes_det')
	defer {
		os.rmdir_all(tmp) or {}
	}
	os.write_file(fs.combine_paths(tmp, 'a.ts'), '
export const x: number = "bad";
export function f(v: number): number { return v + 1; }
') or { panic(err) }
	os.write_file(fs.combine_paths(tmp, 'b.ts'), '
import { f } from "./a";
export const y: string = f(10);
') or { panic(err) }
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2022",
    "module": "esnext",
    "strict": true,
    "skipLibCheck": true,
    "noEmit": true
  },
  "include": ["*.ts"]
}') or { panic(err) }

	c1, out1, _ := run_cli_mem(['kestrel', '-p', tmp, '--pretty', 'false', '--singleThreaded'],
		tmp)
	c2, out2, _ := run_cli_mem(['kestrel', '-p', tmp, '--pretty', 'false'], tmp)
	c3, out3, _ := run_cli_mem(['kestrel', '-p', tmp, '--pretty', 'false', '--fast'], tmp)

	assert c1 == 2
	assert c2 == 2
	assert c3 == 2
	assert out1 == out2
	assert out2 == out3
	assert out1.contains('error TS2322:')
}

fn test_cli_build_project_references_and_clean() {
	tmp := make_tmp_dir('build_cli')
	defer {
		os.rmdir_all(tmp) or {}
	}
	core_dir := fs.combine_paths(tmp, 'core')
	app_dir := fs.combine_paths(tmp, 'app')
	os.mkdir_all(core_dir) or { panic(err) }
	os.mkdir_all(app_dir) or { panic(err) }

	os.write_file(fs.combine_paths(core_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "composite": true,
    "skipLibCheck": true,
    "rootDir": ".",
    "outDir": "./dist"
  },
  "include": ["index.ts"]
}') or { panic(err) }
	os.write_file(fs.combine_paths(core_dir, 'index.ts'), 'export function id(x: number): number { return x; }\n') or {
		panic(err)
	}

	os.write_file(fs.combine_paths(app_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "composite": true,
    "skipLibCheck": true,
    "rootDir": ".",
    "outDir": "./dist"
  },
  "references": [{ "path": "../core" }],
  "include": ["main.ts"]
}') or { panic(err) }
	os.write_file(fs.combine_paths(app_dir, 'main.ts'), 'import { id } from "../core/index";\nexport const v: number = id(42);\n') or {
		panic(err)
	}

	// Build with --verbose and --extendedDiagnostics
	c_b, out_b, _ := run_cli_mem(['kestrel', '-b', app_dir, '--verbose', '--extendedDiagnostics',
		'--pretty', 'false'], tmp)
	assert c_b == 0
	assert out_b.contains('Projects in scope:')
	assert out_b.contains('Projects built:')
	assert out_b.contains('Aggregate Files:')
	assert os.exists(fs.combine_paths(core_dir, 'dist/index.js'))
	assert os.exists(fs.combine_paths(app_dir, 'dist/main.js'))

	// Clean via CLI
	c_cl, _, _ := run_cli_mem(['kestrel', '-b', app_dir, '--clean'], tmp)
	assert c_cl == 0
	assert !os.exists(fs.combine_paths(core_dir, 'dist/index.js'))
	assert !os.exists(fs.combine_paths(app_dir, 'dist/main.js'))
}

fn test_cli_binary_subprocess_execution() {
	// If build/kestrel exists, verify real process exit code and stdout
	repo_root := fs.normalize_path(os.getwd())
	bin_path := fs.combine_paths(repo_root, 'build/kestrel')
	if !os.is_executable(bin_path) {
		return
	}
	res := os.exec([bin_path, '--version'])
	assert res.exit_code == 0
	assert res.output.trim_space() == 'Version 7.2.0-kestrel'

	res_lsp_bad := os.exec([bin_path, '--lsp'])
	assert res_lsp_bad.exit_code == 3

	res_lsp_eof := os.exec(['sh', '-c', 'exec "$1" --lsp --stdio </dev/null', '_', bin_path])
	assert res_lsp_eof.exit_code == 0

	res_api_eof := os.exec(['sh', '-c', 'exec "$1" --api --async </dev/null', '_', bin_path])
	assert res_api_eof.exit_code == 0
}

fn test_cli_ts5108_ts5102_rootdir_ts5011_exit_codes_and_skip_lib_check() {
	tmp := make_tmp_dir('repair_prog_p1')
	defer {
		os.rmdir_all(tmp) or {}
	}
	src := fs.combine_paths(tmp, 'src')
	dist := fs.combine_paths(tmp, 'dist')
	os.mkdir_all(src) or { panic(err) }

	// 1. noEmitOnError exits 1 vs --noEmit exits 2
	err_ts := fs.combine_paths(tmp, 'err.ts')
	os.write_file(err_ts, 'export const bad: number = "wrong";\n') or { panic(err) }
	c_ne, out_ne, _ := run_cli_mem(['kestrel', err_ts, '--noEmit', '--pretty', 'false'],
		tmp)
	assert c_ne == 2
	assert out_ne.contains('error TS2322:')

	c_neoe, out_neoe, _ := run_cli_mem(['kestrel', err_ts, '--noEmitOnError', '--outDir', dist,
		'--pretty', 'false'], tmp)
	assert c_neoe == 1
	assert out_neoe.contains('error TS2322:')

	// 2. Removed TS7 options (TS5108 / TS5102) stop before semantic checking and exit 2
	c_es5, out_es5, _ := run_cli_mem(['kestrel', err_ts, '--target', 'es5', '--noEmit', '--pretty',
		'false'], tmp)
	assert c_es5 == 2
	assert out_es5.contains("error TS5108: Option 'target=ES5' has been removed.")
	assert !out_es5.contains('TS2322')

	c_strict, out_strict, _ := run_cli_mem(['kestrel', err_ts, '--alwaysStrict', 'false', '--noEmit',
		'--pretty', 'false'], tmp)
	assert c_strict == 2
	assert out_strict.contains("error TS5108: Option 'alwaysStrict=false' has been removed.")

	c_dl, out_dl, _ := run_cli_mem(['kestrel', err_ts, '--downlevelIteration', '--noEmit', '--pretty',
		'false'], tmp)
	assert c_dl == 2
	assert out_dl.contains("error TS5102: Option 'downlevelIteration' has been removed.")

	c_mod_none, out_mod_none, _ := run_cli_mem(['kestrel', err_ts, '--module', 'none', '--noEmit',
		'--pretty', 'false'], tmp)
	assert c_mod_none == 1
	assert out_mod_none.contains('error TS6046:')

	// 3. rootDir default = tsconfig dir (emits dist/src/a.*) + TS5011 warning/error
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2022",
    "module": "esnext",
    "strict": true,
    "skipLibCheck": true,
    "declaration": true,
    "sourceMap": true,
    "outDir": "./dist"
  },
  "include": ["src/**/*.ts"]
}') or { panic(err) }
	os.write_file(fs.combine_paths(src, 'a.ts'), 'export const a: number = 1;\n') or {
		panic(err)
	}
	c_rd, out_rd, _ := run_cli_mem(['kestrel', '-p', tmp, '--pretty', 'false'], tmp)
	assert c_rd == 2
	assert out_rd.contains("error TS5011: The common source directory of 'tsconfig.json' is './src'.")
	assert out_rd.contains('Visit https://aka.ms/ts6 for migration information.')
	assert os.exists(fs.combine_paths(dist, 'src/a.js'))
	assert os.exists(fs.combine_paths(dist, 'src/a.d.ts'))
	assert os.exists(fs.combine_paths(dist, 'src/a.js.map'))

	// 4. skipDefaultLibCheck suppresses default lib diagnostics while keeping user errors
	c_sdlc, out_sdlc, _ := run_cli_mem(['kestrel', err_ts, '--ignoreConfig', '--skipDefaultLibCheck',
		'--noEmit', '--pretty', 'false'], tmp)
	assert c_sdlc == 2
	assert out_sdlc.contains('TS2322')
	assert !out_sdlc.contains('lib.es')
}

fn test_cli_wave2_locale_config_spans_parse_check_and_io_errors() {
	tmp := make_tmp_dir('wave2_cli_prog')
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. --locale xx -> TS6048 + exit 1 (does not fall through to --version or help)
	c_loc, out_loc, _ := run_cli_mem(['kestrel', '--locale', 'xx', '--version'], tmp)
	assert c_loc == 1
	assert out_loc.contains('TS6048')
	assert !out_loc.contains('Version 7.2.0-kestrel')

	c_loc_ok, out_loc_ok, _ := run_cli_mem(['kestrel', '--locale', 'es', '--version'], tmp)
	assert c_loc_ok == 0
	assert out_loc_ok.contains('7.2.0-kestrel')

	// 2. -p empty directory -> TS5081
	empty_dir := fs.combine_paths(tmp, 'empty_proj')
	os.mkdir_all(empty_dir) or { panic(err) }
	c_ed, out_ed, _ := run_cli_mem(['kestrel', '-p', empty_dir, '--pretty', 'false'], tmp)
	assert c_ed == 1
	assert out_ed.contains('TS5081')

	// 3. Recoverable config error (TS5052) has exact (line, col) span, emits .js, exits 2
	cfg_dir := fs.combine_paths(tmp, 'cfg_warn')
	os.mkdir_all(cfg_dir) or { panic(err) }
	os.write_file(fs.combine_paths(cfg_dir, 'index.ts'), 'export const a: number = 1;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(cfg_dir, 'tsconfig.json'), '{\n  "compilerOptions": {\n    "exactOptionalPropertyTypes": true,\n    "strict": false,\n    "skipLibCheck": true\n  }\n}\n') or {
		panic(err)
	}
	c_5052, out_5052, _ := run_cli_mem(['kestrel', '-p', cfg_dir, '--pretty', 'false'], tmp)
	assert c_5052 == 2
	assert out_5052.contains('tsconfig.json(3,5): error TS5052:')
	assert os.exists(fs.combine_paths(cfg_dir, 'index.js'))

	// 4. Syntactic parse error suppresses semantic & option diagnostics (matching TS7 GetDiagnosticsOfAnyProgram)
	syn_dir := fs.combine_paths(tmp, 'syn_sem')
	os.mkdir_all(syn_dir) or { panic(err) }
	f_bad_syn := fs.combine_paths(syn_dir, 'a.ts')
	f_bad_sem := fs.combine_paths(syn_dir, 'b.ts')
	os.write_file(f_bad_syn, 'export const broken = ;\n') or { panic(err) }
	os.write_file(f_bad_sem, 'export const num: number = "not_a_number";\n') or { panic(err) }
	c_ss, out_ss, _ := run_cli_mem(['kestrel', f_bad_syn, f_bad_sem, '--noEmit', '--skipLibCheck',
		'--extendedDiagnostics', '--pretty', 'false'], syn_dir)
	assert c_ss == 2
	assert out_ss.contains('error TS1109:')
	assert !out_ss.contains('error TS2322:')
	assert !out_ss.contains('Check time:')

	// 4b. NUL-byte lexical error (TS1127) suppresses subsequent TS2322
	f_nul := fs.combine_paths(syn_dir, 'nul.ts')
	os.write_file(f_nul, 'export const a = 1;\x00export const b: number = "x";\n') or { panic(err) }
	c_nul, out_nul, _ := run_cli_mem(['kestrel', f_nul, '--noEmit', '--skipLibCheck', '--pretty',
		'false'], syn_dir)
	assert c_nul == 2
	assert out_nul.contains('error TS1127:')
	assert !out_nul.contains('error TS2322:')

	// 5. Missing root file -> TS6053 + elaboration; extensionless -> TS6231 + elaboration
	noext := fs.combine_paths(syn_dir, 'noext')
	os.write_file(noext, 'export const z = 1;\n') or { panic(err) }
	c_miss, out_miss, _ := run_cli_mem(['kestrel', fs.combine_paths(syn_dir, 'nope.ts'), noext,
		'--noEmit', '--pretty', 'false'], syn_dir)
	assert c_miss == 2
	assert out_miss.contains('TS6053')
	assert out_miss.contains('TS6231')
	assert out_miss.contains('The file is in the program because:')
	assert out_miss.contains('Root file specified for compilation')

	// 6. Readonly output dir -> TS5033 instead of crashing
	ro_dir := fs.combine_paths(tmp, 'ro_out')
	os.mkdir_all(ro_dir) or { panic(err) }
	f_ok := fs.combine_paths(syn_dir, 'ok.ts')
	os.write_file(f_ok, 'export const ok = 1;\n') or { panic(err) }
	os.chmod(ro_dir, 0o555) or { panic(err) }
	c_ro, out_ro, _ := run_cli_mem(['kestrel', f_ok, '--outDir', ro_dir, '--skipLibCheck', '--pretty',
		'false'], syn_dir)
	os.chmod(ro_dir, 0o755) or {}
	assert c_ro == 2
	assert out_ro.contains('TS5033')

	// 7. Unreadable source file skips cleanly and still checks readable sibling files
	f_unreadable := fs.combine_paths(syn_dir, 'secret.ts')
	os.write_file(f_unreadable, 'export const hidden = 1;\n') or { panic(err) }
	os.chmod(f_unreadable, 0o000) or { panic(err) }
	c_ur, out_ur, _ := run_cli_mem(['kestrel', f_unreadable, f_bad_sem, '--noEmit', '--skipLibCheck',
		'--pretty', 'false'], syn_dir)
	os.chmod(f_unreadable, 0o644) or {}
	assert c_ur == 2
	assert !out_ur.contains('TS6053')
	assert out_ur.contains('TS2322')
}

fn test_cli_wave3_nm_js_elision_pkg_dedup_jsx_runtime_and_tsbuildinfo() {
	tmp := make_tmp_dir('wave3_cli_prog')
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. node_modules .js elision when maxNodeModuleJsDepth == 0 (even with allowJs: true)
	nm_dir := fs.combine_paths(tmp, 'nm_proj')
	nm_js_pkg := fs.combine_paths(nm_dir, 'node_modules/js-only-pkg')
	nm_dts_pkg := fs.combine_paths(nm_dir, 'node_modules/dts-pkg')
	os.mkdir_all(nm_js_pkg) or { panic(err) }
	os.mkdir_all(nm_dts_pkg) or { panic(err) }
	os.write_file(fs.combine_paths(nm_js_pkg, 'package.json'), '{"name":"js-only-pkg","main":"index.js"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(nm_js_pkg, 'index.js'), 'export const x = (;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(nm_dts_pkg, 'package.json'), '{"name":"dts-pkg","version":"1.0.0","types":"index.d.ts"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(nm_dts_pkg, 'index.d.ts'), 'export declare const dtsVal: number;\n') or {
		panic(err)
	}
	// Duplicate copy with same PackageId (name+version) under nested node_modules
	nested_dts := fs.combine_paths(nm_dir, 'node_modules/other/node_modules/dts-pkg')
	os.mkdir_all(nested_dts) or { panic(err) }
	os.write_file(fs.combine_paths(nested_dts, 'package.json'), '{"name":"dts-pkg","version":"1.0.0","types":"index.d.ts"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(nested_dts, 'index.d.ts'), 'export declare const dtsVal: number;\n') or {
		panic(err)
	}
	os.mkdir_all(fs.combine_paths(nm_dir, 'node_modules/other')) or { panic(err) }
	os.write_file(fs.combine_paths(nm_dir, 'node_modules/other/package.json'), '{"name":"other","types":"index.d.ts"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(nm_dir, 'node_modules/other/index.d.ts'), 'export { dtsVal } from "dts-pkg";\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(nm_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2022",
    "module": "nodenext",
    "moduleResolution": "nodenext",
    "allowJs": true,
    "allowImportingTsExtensions": true,
    "skipLibCheck": true
  },
  "include": ["main.ts"]
}') or { panic(err) }
	os.write_file(fs.combine_paths(nm_dir, 'main.ts'), 'import { x } from "js-only-pkg";\nimport { dtsVal } from "dts-pkg";\nimport { dtsVal as d2 } from "other";\nexport const ok: number = dtsVal + d2;\nvoid x;\n') or {
		panic(err)
	}

	// Passing --noEmit on CLI overrides allowImportingTsExtensions check (no TS5096!) and elides js-only-pkg/index.js
	c_nm, out_nm, _ := run_cli_mem(['kestrel', '-p', nm_dir, '--noEmit', '--listFilesOnly', '--pretty',
		'false'], nm_dir)
	assert c_nm == 0
	assert !out_nm.contains('TS5096')
	assert !out_nm.contains('js-only-pkg/index.js')
	// Deduplicated PackageId: dts-pkg/index.d.ts should appear once, not twice
	assert out_nm.contains('dts-pkg/index.d.ts')
	assert !out_nm.contains('other/node_modules/dts-pkg/index.d.ts')

	// 2. jsxImportSource synthetic runtime import (@jsxImportSource pragma + jsx: react-jsx)
	jsx_dir := fs.combine_paths(tmp, 'jsx_proj')
	emo_dir := fs.combine_paths(jsx_dir, 'node_modules/@emotion/react')
	os.mkdir_all(emo_dir) or { panic(err) }
	os.write_file(fs.combine_paths(emo_dir, 'package.json'), '{"name":"@emotion/react","exports":{"./jsx-runtime":{"types":"./jsx-runtime.d.ts"}}}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(emo_dir, 'jsx-runtime.d.ts'), 'export declare function jsx(type: any, props: any): any;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(jsx_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2022",
    "module": "nodenext",
    "moduleResolution": "nodenext",
    "jsx": "react-jsx",
    "skipLibCheck": true,
    "noEmit": true
  },
  "include": ["app.tsx"]
}') or { panic(err) }
	os.write_file(fs.combine_paths(jsx_dir, 'app.tsx'), '/** @jsxImportSource @emotion/react */\nexport const el = 1;\n') or {
		panic(err)
	}
	c_jsx, out_jsx, _ := run_cli_mem(['kestrel', '-p', jsx_dir, '--listFilesOnly'], jsx_dir)
	assert c_jsx == 0
	assert out_jsx.contains('@emotion/react/jsx-runtime.d.ts')

	// 3. .tsbuildinfo includes root, fileIdsList, and referencedMap
	bi_dir := fs.combine_paths(tmp, 'bi_proj')
	os.mkdir_all(bi_dir) or { panic(err) }
	os.write_file(fs.combine_paths(bi_dir, 'a.ts'), 'export const x: number = 1;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(bi_dir, 'b.ts'), 'import { x } from "./a";\nexport const y: number = x + 1;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(bi_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "incremental": true,
    "skipLibCheck": true,
    "outDir": "./dist"
  },
  "include": ["a.ts", "b.ts"]
}') or { panic(err) }
	c_bi, _, _ := run_cli_mem(['kestrel', '-p', bi_dir, '--pretty', 'false'], bi_dir)
	assert c_bi == 0
	bi_txt := os.read_file(fs.combine_paths(bi_dir, 'dist/tsconfig.tsbuildinfo')) or {
		panic(err)
	}
	assert bi_txt.contains('"root":[')
	assert bi_txt.contains('"fileIdsList":[')
	assert bi_txt.contains('"referencedMap":[')
	assert !bi_txt.contains('"semanticDiagnosticsPerFile"')
	assert bi_txt.contains('"../a.ts"')
}

fn test_cli_wave4_limits_fuzz_scenario_and_init_parity() {
	tmp := make_tmp_dir('wave4_cli_prog')
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. Unreadable tsconfig.json -> unspanned TS5083 (no tsconfig.json(1,1): prefix)
	ur_cfg_dir := fs.combine_paths(tmp, 'ur_cfg')
	os.mkdir_all(ur_cfg_dir) or { panic(err) }
	ur_cfg_path := fs.combine_paths(ur_cfg_dir, 'tsconfig.json')
	os.write_file(ur_cfg_path, '{}') or { panic(err) }
	os.chmod(ur_cfg_path, 0o000) or { panic(err) }
	c_ur_cfg, out_ur_cfg, _ := run_cli_mem(['kestrel', '-p', '.', '--noEmit', '--pretty', 'false'],
		ur_cfg_dir)
	os.chmod(ur_cfg_path, 0o644) or {}
	assert c_ur_cfg == 2
	assert out_ur_cfg.starts_with('error TS5083:')
	assert !out_ur_cfg.contains('tsconfig.json(1,1):')

	// 2. Folder named a.ts passed as source -> TS6053 (not TS6231)
	dir_src := fs.combine_paths(tmp, 'dir_src')
	os.mkdir_all(fs.combine_paths(dir_src, 'a.ts')) or { panic(err) }
	c_ds, out_ds, _ := run_cli_mem(['kestrel', 'a.ts', '--noEmit', '--pretty', 'false'],
		dir_src)
	assert c_ds == 2
	assert out_ds.contains("error TS6053: File 'a.ts' not found.")
	assert out_ds.contains('Root file specified for compilation')

	// 3. Fuzz TS5011 when --outDir is passed on CLI -> span on "compilerOptions" (2,3)
	fuzz_dir := fs.combine_paths(tmp, 'fuzz_5011')
	os.mkdir_all(fs.combine_paths(fuzz_dir, 'src')) or { panic(err) }
	os.write_file(fs.combine_paths(fuzz_dir, 'tsconfig.json'), '{\n  "compilerOptions": {\n    "target": "es2022"\n  }\n}\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(fuzz_dir, 'src/a.ts'), 'export const a = 1;\n') or {
		panic(err)
	}
	c_5011, out_5011, _ := run_cli_mem(['kestrel', '-p', 'tsconfig.json', '--outDir', 'dist',
		'--skipLibCheck', '--pretty', 'false'], fuzz_dir)
	assert c_5011 == 2
	assert out_5011.contains('tsconfig.json(2,3): error TS5011:')

	// 4. Inherited baseUrl -> unspanned TS5102 (no tsconfig.json(1,1): prefix)
	inh_dir := fs.combine_paths(tmp, 'inh_baseurl')
	os.mkdir_all(inh_dir) or { panic(err) }
	os.write_file(fs.combine_paths(inh_dir, 'base.json'), '{"compilerOptions":{"baseUrl":"."}}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(inh_dir, 'tsconfig.json'), '{"extends":"./base.json"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(inh_dir, 'a.ts'), 'export const a = 1;\n') or { panic(err) }
	c_inh, out_inh, _ := run_cli_mem(['kestrel', '--noEmit', '--skipLibCheck', '--pretty', 'false'],
		inh_dir)
	assert c_inh == 2
	assert out_inh.starts_with("error TS5102: Option 'baseUrl' has been removed.")

	// 5. "files" list missing file -> Part of 'files' list in tsconfig.json
	files_dir := fs.combine_paths(tmp, 'files_list')
	os.mkdir_all(files_dir) or { panic(err) }
	os.write_file(fs.combine_paths(files_dir, 'tsconfig.json'), '{"files":["./missing.ts"]}') or {
		panic(err)
	}
	c_fl, out_fl, _ := run_cli_mem(['kestrel', '-p', 'tsconfig.json', '--pretty', 'false'],
		files_dir)
	assert c_fl == 2
	assert out_fl.contains('error TS6053:')
	assert out_fl.contains("Part of 'files' list in tsconfig.json")

	// 6. Top-level compiler option -> emits JS with exit=2
	tl_dir := fs.combine_paths(tmp, 'top_level_opt')
	os.mkdir_all(tl_dir) or { panic(err) }
	os.write_file(fs.combine_paths(tl_dir, 'tsconfig.json'), '{ "target": "es2022" }') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tl_dir, 'index.ts'), 'export const a = 1;\n') or {
		panic(err)
	}
	c_tl, out_tl, _ := run_cli_mem(['kestrel', '--skipLibCheck', '--pretty', 'false'],
		tl_dir)
	assert c_tl == 2
	assert out_tl.contains('error TS6258:')
	assert os.exists(fs.combine_paths(tl_dir, 'index.js'))

	// 7. --init with --lib and --pretty false matches tsc layout
	init_dir := fs.combine_paths(tmp, 'init_flags')
	os.mkdir_all(init_dir) or { panic(err) }
	c_init, _, _ := run_cli_mem(['kestrel', '--init', '--lib', 'es5,es2015.core', '--pretty', 'false'],
		init_dir)
	assert c_init == 0
	init_txt := os.read_file(fs.combine_paths(init_dir, 'tsconfig.json')) or { panic(err) }
	idx_types := init_txt.index('"types": [],') or { -1 }
	idx_lib := init_txt.index('"lib": ["es5", "es2015.core"],') or { -1 }
	assert idx_types > 0
	assert idx_lib > idx_types
	assert init_txt.contains('\n    "pretty": false,\n')
}

fn test_cli_wave5_dfs_package_order_and_tsbuildinfo_list_emitted() {
	tmp := make_tmp_dir('wave5_cli_prog')
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. Deterministic post-order DFS PackageId deduplication:
	// a.ts (first root) -> pkg-a (hop 1) -> shared@1.0.0 (hop 2) must win over
	// b.ts (second root) -> shared@1.0.0 (hop 1)
	proj := fs.combine_paths(tmp, 'dfs_pkg')
	shared_a := fs.combine_paths(proj, 'node_modules/pkg-a/node_modules/shared')
	pkg_a := fs.combine_paths(proj, 'node_modules/pkg-a')
	shared_b := fs.combine_paths(proj, 'node_modules/shared')
	os.mkdir_all(shared_a) or { panic(err) }
	os.mkdir_all(pkg_a) or { panic(err) }
	os.mkdir_all(shared_b) or { panic(err) }
	os.write_file(fs.combine_paths(shared_a, 'package.json'), '{"name":"shared","version":"1.0.0","types":"index.d.ts"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(shared_a, 'index.d.ts'), 'export declare const s: number;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(pkg_a, 'package.json'), '{"name":"pkg-a","version":"1.0.0","types":"index.d.ts"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(pkg_a, 'index.d.ts'), 'export { s } from "shared";\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(shared_b, 'package.json'), '{"name":"shared","version":"1.0.0","types":"index.d.ts"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(shared_b, 'index.d.ts'), 'export declare const s: number;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(proj, 'a.ts'), 'import { s } from "pkg-a";\nexport const x: number = s;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(proj, 'b.ts'), 'import { s } from "shared";\nexport const y: number = s;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(proj, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2022",
    "module": "nodenext",
    "moduleResolution": "nodenext",
    "skipLibCheck": true,
    "noEmit": true
  },
  "files": ["a.ts", "b.ts"]
}') or { panic(err) }

	c_dfs, out_dfs, _ := run_cli_mem(['kestrel', '-p', proj, '--listFilesOnly', '--pretty', 'false'],
		proj)
	assert c_dfs == 0
	assert out_dfs.contains('pkg-a/node_modules/shared/index.d.ts')
	assert !out_dfs.contains('dfs_pkg/node_modules/shared/index.d.ts')

	// 2. --listEmittedFiles reports TSFILE for .tsbuildinfo
	bi_dir := fs.combine_paths(tmp, 'bi_list')
	os.mkdir_all(bi_dir) or { panic(err) }
	os.write_file(fs.combine_paths(bi_dir, 'a.ts'), 'export const a = 1;\n') or { panic(err) }
	os.write_file(fs.combine_paths(bi_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "incremental": true,
    "skipLibCheck": true,
    "outDir": "dist"
  },
  "include": ["a.ts"]
}') or { panic(err) }
	c_bi, out_bi, _ := run_cli_mem(['kestrel', '-p', bi_dir, '--listEmittedFiles', '--pretty',
		'false'],
		bi_dir)
	assert c_bi == 0
	assert out_bi.contains('TSFILE: ')
	assert out_bi.contains('dist/tsconfig.tsbuildinfo')
}

fn test_cli_ts2688_and_incremental_tsbuildinfo_parity() {
	tmp := make_tmp_dir('wave5b_parity')
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. Unresolved /// <reference types="pkg" /> emits TS2688 at exact column 23
	ref_dir := fs.combine_paths(tmp, 'ref2688')
	os.mkdir_all(ref_dir) or { panic(err) }
	os.write_file(fs.combine_paths(ref_dir, 'usage.ts'), '/// <reference types="pkg" />\nexport const x = 1;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(ref_dir, 'lib.d.ts'), '/// <reference types="missing_in_dts" />\nexport declare const y: number;\n') or {
		panic(err)
	}
	c_ref, out_ref, _ := run_cli_mem(['kestrel', '--noEmit', '--pretty', 'false', 'usage.ts'],
		ref_dir)
	assert c_ref == 2
	assert out_ref.contains("usage.ts(1,23): error TS2688: Cannot find type definition file for 'pkg'.")

	// --skipLibCheck skips TS2688 inside .d.ts
	c_dts_noskip, out_dts_noskip, _ := run_cli_mem([
		'kestrel',
		'--noEmit',
		'--pretty',
		'false',
		'lib.d.ts',
	], ref_dir)
	assert c_dts_noskip == 2
	assert out_dts_noskip.contains('lib.d.ts(1,23): error TS2688:')
	c_dts_skip, out_dts_skip, _ := run_cli_mem([
		'kestrel',
		'--noEmit',
		'--skipLibCheck',
		'--pretty',
		'false',
		'lib.d.ts',
	], ref_dir)
	assert c_dts_skip == 0
	assert !out_dts_skip.contains('TS2688')

	// 2. --declaration --declarationMap --incremental .tsbuildinfo parity & step-1 skip
	inc_dir := fs.combine_paths(tmp, 'inc_decl')
	os.mkdir_all(inc_dir) or { panic(err) }
	os.write_file(fs.combine_paths(inc_dir, 'a.ts'), 'export interface Box<T> { value: T }\nexport const bad: number = "err";\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(inc_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2020",
    "module": "commonjs",
    "outDir": "out",
    "strict": true,
    "declaration": true,
    "declarationMap": true,
    "incremental": true,
    "skipLibCheck": true,
    "tsBuildInfoFile": "out/b.tsbuildinfo"
  },
  "files": ["a.ts"]
}') or { panic(err) }

	c_s0, out_s0, _ := run_cli_mem(['kestrel', '-p', inc_dir, '--listEmittedFiles', '--pretty',
		'false'],
		inc_dir)
	assert c_s0 == 2
	assert out_s0.contains('TSFILE:')
	assert out_s0.contains('out/a.d.ts')
	assert out_s0.contains('out/b.tsbuildinfo')
	bi_raw := os.read_file(fs.combine_paths(inc_dir, 'out/b.tsbuildinfo')) or { panic(err) }
	assert bi_raw.contains('"signature":"')
	assert !bi_raw.contains('"latestChangedDtsFile"')
	assert !bi_raw.contains('"errors":true')
	assert !bi_raw.contains('{"file":')

	// Step 1 with no edits: incremental build skips re-emit and emits no TSFILE lines
	c_s1, out_s1, _ := run_cli_mem(['kestrel', '-p', inc_dir, '--listEmittedFiles', '--pretty',
		'false'],
		inc_dir)
	assert c_s1 == 2
	assert out_s1.contains('error TS2322:')
	assert !out_s1.contains('TSFILE:')
}

fn test_cli_wave7_parity_extensions_config_refs_and_build_verbose() {
	tmp := make_tmp_dir('wave7_parity')
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. allowArbitraryExtensions: false -> TS6263 at exact specifier span, no duplicate TS2307
	arb_dir := fs.combine_paths(tmp, 'arb')
	os.mkdir_all(arb_dir) or { panic(err) }
	os.write_file(fs.combine_paths(arb_dir, 'styles.d.css.ts'), 'export declare const cls: string;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(arb_dir, 'index.ts'), 'import { cls } from "./styles.css";\nexport { cls };\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(arb_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2022",
    "module": "nodenext",
    "moduleResolution": "nodenext",
    "skipLibCheck": true,
    "noEmit": true
  },
  "include": ["index.ts"]
}') or { panic(err) }
	c_arb, out_arb, _ := run_cli_mem(['kestrel', '-p', arb_dir, '--pretty', 'false'],
		arb_dir)
	assert c_arb == 2
	assert out_arb.contains('index.ts(1,21): error TS6263:')
	assert !out_arb.contains('TS2307')

	// 2. Non-object tsconfig root -> TS18003 ordered before TS5092
	bad_cfg := fs.combine_paths(tmp, 'bad_root')
	os.mkdir_all(bad_cfg) or { panic(err) }
	os.write_file(fs.combine_paths(bad_cfg, 'tsconfig.json'), '["not-an-object"]') or {
		panic(err)
	}
	c_bad, out_bad, _ := run_cli_mem(['kestrel', '-p', bad_cfg, '--pretty', 'false'],
		bad_cfg)
	assert c_bad != 0
	idx_18003 := out_bad.index('TS18003') or { -1 }
	idx_5092 := out_bad.index('TS5092') or { -1 }
	assert idx_18003 >= 0 && idx_5092 > idx_18003

	// 3. /// <reference path="..." /> TS6053 exact column (1,22)
	refp := fs.combine_paths(tmp, 'refpath')
	os.mkdir_all(refp) or { panic(err) }
	os.write_file(fs.combine_paths(refp, 'a.ts'), '/// <reference path="./missing.d.ts" />\nexport const v = 1;\n') or {
		panic(err)
	}
	c_refp, out_refp, _ := run_cli_mem(['kestrel', '--noEmit', '--pretty', 'false', 'a.ts'],
		refp)
	assert c_refp == 2
	assert out_refp.contains('a.ts(1,22): error TS6053:')

	// 4. -b --verbose prints TS7 header & force rebuild status
	bdir := fs.combine_paths(tmp, 'bverb')
	os.mkdir_all(bdir) or { panic(err) }
	os.write_file(fs.combine_paths(bdir, 'index.ts'), 'export const x = 42;\n') or { panic(err) }
	os.write_file(fs.combine_paths(bdir, 'tsconfig.json'), '{
  "compilerOptions": {
    "composite": true,
    "skipLibCheck": true,
    "outDir": "dist"
  },
  "include": ["index.ts"]
}') or { panic(err) }
	c_bv, out_bv, _ := run_cli_mem(['kestrel', '-b', '.', '--verbose', '--force', '--pretty', 'false'],
		bdir)
	assert c_bv == 0
	assert out_bv.contains('Projects in this build:')
	assert out_bv.contains('is being forcibly rebuilt')
	assert out_bv.contains('Building project')
}

fn test_cli_wave8_incremental_invalid_and_composite_unlisted() {
	tmp := make_tmp_dir('wave8_parity')
	defer {
		os.rmdir_all(tmp) or {}
	}

	// 1. --incremental without tsconfig.json or --tsBuildInfoFile -> TS5074 (exit 2)
	inc_dir := fs.combine_paths(tmp, 'inc_invalid')
	os.mkdir_all(inc_dir) or { panic(err) }
	f_inc := fs.combine_paths(inc_dir, 'a.ts')
	os.write_file(f_inc, 'export const a = 1;\n') or { panic(err) }
	c_5074, out_5074, _ := run_cli_mem(['kestrel', '--incremental', '--noEmit', '--pretty', 'false',
		f_inc], inc_dir)
	assert c_5074 == 2
	assert out_5074.contains('error TS5074:')
	assert !os.exists(fs.combine_paths(inc_dir, 'tsconfig.tsbuildinfo'))

	// 2. composite: true with imported source file not in files/include -> TS6307 at import specifier
	comp_dir := fs.combine_paths(tmp, 'comp_unlisted')
	os.mkdir_all(comp_dir) or { panic(err) }
	os.write_file(fs.combine_paths(comp_dir, 'thing.ts'), 'export const t = 1;\n') or { panic(err) }
	os.write_file(fs.combine_paths(comp_dir, 'index.ts'), 'import { t } from "./thing";\nexport const x = t;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(comp_dir, 'tsconfig.json'), '{
  "compilerOptions": {
    "composite": true,
    "outDir": "dist",
    "skipLibCheck": true
  },
  "files": ["index.ts"]
}') or { panic(err) }
	c_6307, out_6307, _ := run_cli_mem(['kestrel', '-p', comp_dir, '--pretty', 'false'],
		comp_dir)
	assert c_6307 == 2
	assert out_6307.contains('index.ts(1,19): error TS6307:')
}

fn test_cli_wave18_sharded_vfs_paths_and_noemit_dts_cleanup() {
	tmp := make_tmp_dir('wave18_vfs')
	defer {
		os.rmdir_all(tmp) or {}
	}

	sub_dir := fs.combine_paths(tmp, 'pkg.v1/src/nested/deeply/directory/segment')
	nm_dir := fs.combine_paths(tmp, 'node_modules/.pnpm/dep@1.0.0/node_modules/dep')
	os.mkdir_all(sub_dir) or { panic(err) }
	os.mkdir_all(nm_dir) or { panic(err) }
	os.symlink('.pnpm/dep@1.0.0/node_modules/dep', fs.combine_paths(tmp, 'node_modules/dep')) or {
		panic(err)
	}
	os.write_file(fs.combine_paths(nm_dir, 'package.json'), '{"name":"dep","types":"index.d.ts"}') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(nm_dir, 'index.d.ts'), 'export interface Foo { a: string; }\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'pkg.v1/src/env.d.ts'), 'declare module "virtual-mod" { export const z: number; }\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(sub_dir, 'mod.ts'), 'import { Foo } from "dep";\nimport { z } from "virtual-mod";\nexport const v: Foo = { a: String(z) };\nexport const bad: number = v.a;\n') or {
		panic(err)
	}
	os.write_file(fs.combine_paths(tmp, 'tsconfig.json'), '{
  "compilerOptions": {
    "target": "es2022",
    "module": "nodenext",
    "moduleResolution": "nodenext",
    "skipLibCheck": true,
    "noEmit": true
  },
  "include": ["pkg.v1/**/*"]
}') or { panic(err) }

	// Clean path + .pnpm dot-segment parent + ambient module .d.ts + --noEmit --skipLibCheck
	c_def, out_def, _ := run_cli_mem(['kestrel', '-p', tmp, '--pretty', 'false'], tmp)
	assert c_def == 2, 'unexpected code=${c_def} out=${out_def}'
	assert out_def.contains('error TS2322:'), 'out=${out_def}'
	assert out_def.contains('mod.ts(4,14): error TS2322:'), 'out=${out_def}'
	assert !out_def.contains('TS2307'), 'out=${out_def}'

	// Unclean path resolution (`./sub/../`) + --singleThreaded parity
	unclean_file := '${tmp}/pkg.v1/src/nested/./deeply/../deeply/directory/segment/mod.ts'
	c_sin, out_sin, _ := run_cli_mem(['kestrel', '--ignoreConfig', '--singleThreaded', '--noEmit',
		'--skipLibCheck', '--pretty', 'false', fs.combine_paths(nm_dir, 'index.d.ts'),
		fs.combine_paths(tmp, 'pkg.v1/src/env.d.ts'), unclean_file], tmp)
	assert c_sin == 2, 'code=${c_sin} out=${out_sin}'
	assert out_sin.contains('error TS2322:'), 'out=${out_sin}'
}
