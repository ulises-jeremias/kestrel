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
	c_init, out_init, _ := run_cli_mem(['kestrel', '--init', '--strict', 'true', '--outDir',
		'./dist'], tmp)
	assert c_init == 0
	assert out_init.contains('Created a new tsconfig.json')
	cfg_path := fs.combine_paths(tmp, 'tsconfig.json')
	assert os.exists(cfg_path)
	cfg_txt := os.read_file(cfg_path) or { panic(err) }
	assert cfg_txt.contains('"outDir": "./dist"')

	// --init again fails with TS5054
	c_init2, out_init2, _ := run_cli_mem(['kestrel', '--init'], tmp)
	assert c_init2 == 1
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
	required_int_labels := ['Files:', 'Lines:', 'Identifiers:', 'Symbols:', 'Types:',
		'Instantiations:', 'Memory allocs:']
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

	c_neoe, out_neoe, _ := run_cli_mem(['kestrel', err_ts, '--noEmitOnError', '--outDir',
		dist, '--pretty', 'false'], tmp)
	assert c_neoe == 1
	assert out_neoe.contains('error TS2322:')

	// 2. Removed TS7 options (TS5108 / TS5102) stop before semantic checking and exit 2
	c_es5, out_es5, _ := run_cli_mem(['kestrel', err_ts, '--target', 'es5', '--noEmit',
		'--pretty', 'false'], tmp)
	assert c_es5 == 2
	assert out_es5.contains("error TS5108: Option 'target=ES5' has been removed.")
	assert !out_es5.contains('TS2322')

	c_strict, out_strict, _ := run_cli_mem(['kestrel', err_ts, '--alwaysStrict', 'false',
		'--noEmit', '--pretty', 'false'], tmp)
	assert c_strict == 2
	assert out_strict.contains("error TS5108: Option 'alwaysStrict=false' has been removed.")

	c_dl, out_dl, _ := run_cli_mem(['kestrel', err_ts, '--downlevelIteration', '--noEmit',
		'--pretty', 'false'], tmp)
	assert c_dl == 2
	assert out_dl.contains("error TS5102: Option 'downlevelIteration' has been removed.")

	c_mod_none, out_mod_none, _ := run_cli_mem(['kestrel', err_ts, '--module', 'none',
		'--noEmit', '--pretty', 'false'], tmp)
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
