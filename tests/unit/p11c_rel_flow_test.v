module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser

struct P11CFile {
	name string
	src  string
}

fn p11c_opts(strict bool) tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                if strict { .ts_true } else { .ts_false }
		strict_null_checks:    if strict { .ts_true } else { .ts_false }
		strict_function_types: if strict { .ts_true } else { .ts_false }
		no_implicit_any:       if strict { .ts_true } else { .ts_false }
		no_lib:                .ts_true
		target:                .es2015
		module:                .commonjs
	}
}

fn p11c_check(files []P11CFile, opts tsmod.CompilerOptions) []diag.Diagnostic {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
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
	}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	env.free()
	for i in 0 .. bfs.len {
		mut mbf := unsafe { bfs[i] }
		mbf.free()
		unsafe {
			free(bfs[i])
		}
		mut msf := unsafe { sfs[i] }
		msf.free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
	return res.diagnostics
}

fn p11c_count_code(diags []diag.Diagnostic, code u32) int {
	mut n := 0
	for d in diags {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_p11c_relation_cache_local_parity() {
	mut rc := checker.new_relation_cache(false)
	assert rc.get(mem.TypeId(1), mem.TypeId(2)) == .unknown
	for i in u32(1) .. u32(700) {
		rc.set(mem.TypeId(i), mem.TypeId(i + 1000), if i % 2 == 0 { .true_ } else { .false_ })
	}
	for i in u32(1) .. u32(700) {
		exp := if i % 2 == 0 { checker.Ternary.true_ } else { checker.Ternary.false_ }
		assert rc.get_with_shared(mem.TypeId(i), mem.TypeId(i + 1000), false) == exp
		assert rc.get(mem.TypeId(i), mem.TypeId(i + 1000)) == exp
	}
	rc.set(mem.TypeId(2), mem.TypeId(1002), .false_)
	assert rc.get(mem.TypeId(2), mem.TypeId(1002)) == .false_
	rc.free()
}

fn test_p11c_promise_identity_coinductive() {
	src := '
interface IPromise<T> {
    then<U>(callback: (x: T) => IPromise<U>): IPromise<U>;
}
interface MyPromise<T> {
    then<U>(callback: (x: T) => MyPromise<U>): MyPromise<U>;
}
var x: IPromise<string>;
var x: MyPromise<string>;

interface IPromise2<T, V> {
    then<U, W>(callback: (x: T) => IPromise2<U, W>): IPromise2<W, U>;
}
interface MyPromise2<T, V> {
    then<U, W>(callback: (x: V) => MyPromise2<U, T>): MyPromise2<T, W>;
}
var y: IPromise2<string, number>;
var y: MyPromise2<any, string>;
'
	diags := p11c_check([P11CFile{'a.ts', src}], p11c_opts(true))
	assert p11c_count_code(diags, 2403) == 1
}

fn test_p11c_generic_mapped_as_clause_and_template_param() {
	src := r'
type Model = { a: string; b: number; };
type MappedModel<Suffix extends string> = {
    [K in keyof Model as `${K}${Suffix}`]: Model[K];
};
function f1<T extends string>() {
    const x1: MappedModel<T> = 42;
    const x2: MappedModel<T> = "test";
    const x3: MappedModel<T> = [1, 2, 3];
    const x4: MappedModel<T> = false;
    const x5: MappedModel<T> = { a: "bar", b: 42 };
    const x6: MappedModel<T> = undefined;
    const t1: `a${T}` = "a";
}
'
	diags := p11c_check([P11CFile{'a.ts', src}], p11c_opts(true))
	assert p11c_count_code(diags, 2322) == 6
	assert p11c_count_code(diags, 2353) == 1
}

fn test_p11c_record_string_any_not_assignable_to_required_props() {
	src := '
type Rec = { [x: string]: any };
type Req = { a: string; b: number };
declare const r: Rec;
const bad: Req = r;
'
	diags := p11c_check([P11CFile{'a.ts', src}], p11c_opts(true))
	assert p11c_count_code(diags, 2739) == 1
}

fn test_p11c_deep_recursive_generic_terminates() {
	src := '
interface Box<T> {
    value: T;
    next?: Box<Box<T>>;
    map<U>(f: (v: T) => Box<U>): Box<U>;
}
interface Box2<T> {
    value: T;
    next?: Box2<Box2<T>>;
    map<U>(f: (v: T) => Box2<U>): Box2<U>;
}
declare const a: Box<string>;
const b: Box2<string> = a;
const c: Box<number> = a;
'
	diags := p11c_check([P11CFile{'a.ts', src}], p11c_opts(true))
	assert p11c_count_code(diags, 2322) == 1
}
