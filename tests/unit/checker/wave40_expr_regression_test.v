module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w40_check_mode(src string, mode checker.CheckExecutionMode) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w40_test.ts'
		path:      'w40_test.ts'
	}, src, .ts, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: 1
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

fn test_w40_optional_contextual_param_with_default_strips_undefined() {
	src := '
type ExecLike = (cmd: string) => string;
type Reader = (shell: string, execFile?: ExecLike) => string;
declare const defaultExec: ExecLike;

// Block-body arrow with default strips | undefined inside body
export const readBlock: Reader = (shell, execFile = defaultExec) => {
	return execFile(shell);
};

// Concise arrow with default strips | undefined inside body
export const readConcise: Reader = (shell, execFile = defaultExec) => execFile(shell);

// Object literal method/arrow property with optional contextual param + default
type ObjReader = {
	run: (shell: string, execFile?: ExecLike) => string;
};
export const objReader: ObjReader = {
	run: (shell, execFile = defaultExec) => execFile(shell),
};

// Binding pattern with default under optional contextual object param
type OptsReader = (opts?: { count: number }) => number;
export const readOpts: OptsReader = ({ count } = { count: 1 }) => count + 1;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w40_check_mode(src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diags in ${mode}, got ${res.diagnostics.map(it.message)}'
	}
}

fn test_w40_optional_contextual_param_without_default_retains_undefined() {
	src := '
type ExecLike = (cmd: string) => string;
type Reader = (shell: string, execFile?: ExecLike) => string;

// Without default, execFile remains ExecLike | undefined -> TS2722 / TS18048
export const readNoDefault: Reader = (shell, execFile) => {
	return execFile(shell);
};

// Initializer = undefined must still be accepted against ExecLike | undefined
export const readExplicitUndefDefault: Reader = (shell, execFile = undefined) => {
	return execFile ? execFile(shell) : shell;
};
'
	res := w40_check_mode(src, .single_threaded)
	assert res.diagnostics.len == 1, 'expected 1 diag, got ${res.diagnostics.map(it.message)}'
	assert res.diagnostics[0].code in [u32(2722), u32(2349), u32(18048)]
}
