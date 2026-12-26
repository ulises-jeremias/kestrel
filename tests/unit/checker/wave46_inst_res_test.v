module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W46TestFile {
	name string
	src  string
}

fn w46_check_files(files []W46TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				''
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_wave46_lazy_shell_excl_mapper_and_alias_sig_parity() {
	files := [
		W46TestFile{
			name: 'fixtures.ts'
			src:  '
export type Boxed<T> = { boxed: T };
export interface TestType<TestArgs, WorkerArgs> {
	use(fn: (args: TestArgs) => void): void;
	useWorker(fn: (args: WorkerArgs) => void): void;
	useBoxed(fn: (args: Boxed<TestArgs>) => void): void;
	extend<T, W = {}>(fixtures: { [K in keyof T]: T[K] }): TestType<TestArgs & T, WorkerArgs & W>;
}
export function makeTest<A, W>(): TestType<A, W> {
	return null as unknown as TestType<A, W>;
}
'
		},
		W46TestFile{
			name: 'a.ts'
			src:  '
import { makeTest } from "./fixtures";
const t1 = makeTest<{ page: string }, { workerId: number }>();
const t2 = t1.extend<{ extra: boolean }, {}>({ extra: true });
t2.use((args) => {
	const p: string = args.page;
	const e: boolean = args.extra;
	const bad: number = args.page;
});
t2.useBoxed((b) => {
	const p: string = b.boxed.page;
});
'
		},
		W46TestFile{
			name: 'b.ts'
			src:  '
import { makeTest } from "./fixtures";
const t1 = makeTest<{ page: string }, { workerId: number }>();
const t2 = t1.extend<{ extra: number }, {}>({ extra: 42 });
t2.useWorker((w) => {
	const id: number = w.workerId;
});
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:                 .ts_true
		strict_null_checks:     .ts_true
		no_implicit_any:        .ts_true
		skip_lib_check:         .ts_true
		skip_default_lib_check: .ts_true
	}
	r_single := w46_check_files(files, opts, .single_threaded, 1)
	r_par := w46_check_files(files, opts, .parallel, 4)
	r_fast := w46_check_files(files, opts, .fast, 4)
	assert r_single.diagnostics.len == 1
	assert r_single.diagnostics[0].code == 2322
	assert r_par.diagnostics.len == r_single.diagnostics.len
	assert r_fast.diagnostics.len == r_single.diagnostics.len
	assert r_par.diagnostics[0].code == r_single.diagnostics[0].code
	assert r_fast.diagnostics[0].code == r_single.diagnostics[0].code
}

fn test_wave46_resolve_enclosing_module_and_prop_access_parity() {
	files := [
		W46TestFile{
			name: 'mod.ts'
			src:  '
export namespace App {
	export interface Config {
		port: number;
	}
	export function getConfig(c: Config): number {
		return c.port;
	}
	export namespace Sub {
		export const cfg: Config = { port: 8080 };
		export const p: number = getConfig(cfg);
		export const bad: string = getConfig(cfg);
	}
}
'
		},
		W46TestFile{
			name: 'use.ts'
			src:  '
import { App } from "./mod";
export const ok: number = App.getConfig(App.Sub.cfg);
export const bad2: string = App.Sub.p;
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:                 .ts_true
		strict_null_checks:     .ts_true
		no_implicit_any:        .ts_true
		skip_lib_check:         .ts_true
		skip_default_lib_check: .ts_true
	}
	r_single := w46_check_files(files, opts, .single_threaded, 1)
	r_fast := w46_check_files(files, opts, .fast, 4)
	assert r_single.diagnostics.len == 2
	assert r_single.diagnostics[0].code == 2322
	assert r_single.diagnostics[1].code == 2322
	assert r_fast.diagnostics.len == r_single.diagnostics.len
	assert r_fast.diagnostics[0].code == r_single.diagnostics[0].code
	assert r_fast.diagnostics[1].code == r_single.diagnostics[1].code
}
