module main

import src.ast
import src.binder
import src.checker
import src.fs
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn stream_d_check_tsx(src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'a.tsx'
		path:      '/proj/a.tsx'
	}, src, .tsx, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	sfs := [sf_ptr]
	bfs := [bf_ptr]
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	env.free()
	bf_ptr.free()
	unsafe {
		free(bf_ptr)
	}
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	atoms.free()
	return res
}

fn test_jsx_spread_ts2698_type_param_and_falsy_unions() {
	mut opts := tsmod.CompilerOptions{}
	opts.strict = .ts_true
	opts.jsx = .react
	src := "
declare namespace JSX {
	interface IntrinsicElements { [k: string]: any; }
}
declare var React: any;
const C: any = null;
const f1 = <P,>(p: P) => <C {...p} />;
const f2 = <P extends any,>(p: P) => <C {...p} />;
const f3 = <P extends unknown,>(p: P) => <C {...p} />;
const f4 = <P extends object,>(p: P) => <C {...p} />;
const f5 = <P extends { a: number },>(p: P) => <C {...p} />;
const f6 = <P extends string,>(p: P) => <C {...p} />;
const f7 = (p: any) => <C {...p} />;
const f8 = (p: unknown) => <C {...p} />;
const f9 = (p: { a: number } | undefined | null | false | '' | 0) => <C {...p} />;
const f10 = (p: string) => <C {...p} />;
const f11 = (p: undefined) => <C {...p} />;
"
	res := stream_d_check_tsx(src, opts)
	mut ts2698_lines := []int{}
	for d in res.diagnostics {
		if d.code == 2698 {
			// Count 1-based line number from start offset
			mut line := 1
			for i := 0; i < int(d.start) && i < src.len; i++ {
				if src[i] == `\n` {
					line++
				}
			}
			ts2698_lines << line
		}
	}
	// f2 (line 8), f3 (line 9), f6 (line 12), f8 (line 14), f10 (line 16), f11 (line 17)
	assert ts2698_lines == [8, 9, 12, 14, 16, 17]
}

fn test_nodenext_trace_prewarms_root_package_json() {
	root := '/proj_react_trace'
	disk := fs.new_os_fs_with_case(true)
	mut ov := fs.new_overlay_fs(disk, root)
	ov.set_overlay('${root}/file.tsx', 'export const a = <div></div>;', 1)
	ov.set_overlay('${root}/node_modules/@types/react/package.json', '{\n  "name": "@types/react",\n  "version": "0.0.1",\n  "main": "",\n  "types": "index.d.ts"\n}',
		1)
	ov.set_overlay('${root}/node_modules/@types/react/index.d.ts', 'declare namespace JSX { interface IntrinsicElements { [x: string]: any; } }',
		1)
	ov.set_overlay('${root}/node_modules/@types/react/jsx-runtime.d.ts', "import './';",
		1)
	ov.set_overlay('${root}/node_modules/@types/react/jsx-dev-runtime.d.ts', "import './';",
		1)
	mut opts := tsmod.CompilerOptions{}
	opts.target = .es2015
	opts.jsx = .react_jsx
	opts.module = .nodenext
	opts.trace_resolution = .ts_true
	opts.skip_default_lib_check = .ts_true
	opts.no_lib = .ts_true
	opts.no_emit = .ts_true
	prog := program.create_program(program.ProgramOptions{
		root_names:  [
			'${root}/file.tsx',
			'${root}/node_modules/@types/react/index.d.ts',
			'${root}/node_modules/@types/react/jsx-runtime.d.ts',
			'${root}/node_modules/@types/react/jsx-dev-runtime.d.ts',
		]
		options:     opts
		fsys:        ov
		current_dir: root
	})
	traces := prog.trace_lines.join('\n')
	assert traces.contains("File '${root}/node_modules/@types/react/package.json' exists according to earlier cached lookups.")
	assert !traces.contains("Found 'package.json' at '${root}/node_modules/@types/react/package.json'.")
}

fn test_import_helpers_missing_tslib_emits_ts2354() {
	root := '/proj_tslib_missing'
	disk := fs.new_os_fs_with_case(true)
	mut ov := fs.new_overlay_fs(disk, root)
	ov.set_overlay('${root}/a.ts', 'declare var dec: any;\n@dec export class A {\n  #x: number = 1;\n}\n',
		1)
	ov.set_overlay('${root}/tslib.d.ts', 'export declare function __decorate(d: any[], t: any): any;\n',
		1)
	mut opts := tsmod.CompilerOptions{}
	opts.import_helpers = .ts_true
	opts.target = .es2015
	opts.experimental_decorators = .ts_true
	opts.skip_default_lib_check = .ts_true
	opts.no_lib = .ts_true
	opts.no_emit = .ts_true
	prog := program.create_program(program.ProgramOptions{
		root_names:  ['${root}/a.ts', '${root}/tslib.d.ts']
		options:     opts
		fsys:        ov
		current_dir: root
	})
	mut d2354 := prog.program_diagnostics.filter(it.code == 2354)
	assert d2354.len == 1
	assert d2354[0].file_name.ends_with('/a.ts')
	assert d2354[0].start == i32('declare var dec: any;\n'.len)
}

fn test_import_helpers_no_ts2354_when_tslib_present_or_no_helper_needed() {
	root := '/proj_tslib_ok'
	disk := fs.new_os_fs_with_case(true)
	mut ov := fs.new_overlay_fs(disk, root)
	ov.set_overlay('${root}/plain.ts', 'export interface I { x: number }\nexport class C implements I { x = 1; }\n',
		1)
	ov.set_overlay('${root}/ambient.ts', 'export declare const x: number;\nexport declare class D { #p: number; }\n',
		1)
	mut opts := tsmod.CompilerOptions{}
	opts.import_helpers = .ts_true
	opts.target = .es5
	opts.skip_default_lib_check = .ts_true
	opts.no_lib = .ts_true
	opts.no_emit = .ts_true
	prog_plain := program.create_program(program.ProgramOptions{
		root_names:  ['${root}/plain.ts', '${root}/ambient.ts']
		options:     opts
		fsys:        ov
		current_dir: root
	})
	assert prog_plain.program_diagnostics.filter(it.code == 2354).len == 0

	// When node_modules/tslib resolves, TS2354 must not be emitted.
	ov.set_overlay('${root}/dec.ts', 'declare var dec: any;\n@dec export class A {}\n', 1)
	ov.set_overlay('${root}/node_modules/tslib/package.json', '{"name":"tslib","version":"2.6.0","types":"tslib.d.ts"}',
		1)
	ov.set_overlay('${root}/node_modules/tslib/tslib.d.ts', 'export declare function __decorate(d: any[], t: any): any;\n',
		1)
	prog_ok := program.create_program(program.ProgramOptions{
		root_names:  ['${root}/dec.ts']
		options:     opts
		fsys:        ov
		current_dir: root
	})
	assert prog_ok.program_diagnostics.filter(it.code == 2354).len == 0
}
