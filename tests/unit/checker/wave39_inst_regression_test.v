module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W39TestFile {
	name string
	src  string
}

fn w39_check_files(files []W39TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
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
		sf_ptr.file_id = mem.FileId(idx + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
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
	unsafe {
		bfs.free()
		sfs.free()
	}
	atoms.free()
	return res
}

fn test_w39_optional_callback_param_and_excess_prop_on_optional_obj() {
	src := '
interface Err { message: string; }
interface Srv {
	close(cb?: (err?: Err) => void): this;
}
declare const s: Srv;
s.close((err) => {
	if (err) {
		const m: string = err.message;
		void m;
	}
});

interface Opts { a: number; }
declare function f(o?: Opts): void;
f({ a: 1 });
f({ a: 1, bad: 2 });
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		target:             .es2022
		strict_null_checks: .ts_true
	}
	res_par := w39_check_files([W39TestFile{ name: 'opt_cb.ts', src: src }], opts, .parallel,
		2)
	assert res_par.diagnostics.len == 1
	assert res_par.diagnostics[0].code == 2353

	res_fast := w39_check_files([W39TestFile{ name: 'opt_cb.ts', src: src }], opts, .fast,
		2)
	assert res_fast.diagnostics.len == 1
	assert res_fast.diagnostics[0].code == 2353
}

fn test_w39_shorthand_l1_tag_isolation_and_tri_arg_shell() {
	src := '
interface Tri<A, B, C> {
	a: A;
	b: B;
	c: C;
	tag(): (x: A) => (y: B) => C;
}
interface Foo { x: number; }
function makeObj(Foo: number) {
	const t: Foo = { x: Foo };
	const o = { Foo, t };
	return o.Foo + o.t.x;
}
declare function makeTri<A, B, C>(a: A, b: B, c: C): Tri<A, B, C>;
const t1 = makeTri(1, "hi", true);
const r1: boolean = t1.tag()(1)("hi");
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		target:             .es2022
		strict_null_checks: .ts_true
	}
	res_par := w39_check_files([W39TestFile{ name: 'l1_tri.ts', src: src }], opts, .parallel,
		2)
	assert res_par.diagnostics.len == 0

	res_fast := w39_check_files([W39TestFile{ name: 'l1_tri.ts', src: src }], opts, .fast,
		2)
	assert res_fast.diagnostics.len == 0
}
