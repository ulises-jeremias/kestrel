module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn p12ei_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      '/proj/${name}'
	}, src, sk, atoms, unsafe { nil })
	unsafe {
		*sf_ptr = sf
	}
	sf_ptr.file_id = mem.FileId(1)
	bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, resolved_imports)
	mut res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	for di in 0 .. res.diagnostics.len {
		for ai in 0 .. res.diagnostics[di].message_args.len {
			res.diagnostics[di].message_args[ai] = res.diagnostics[di].message_args[ai].clone()
		}
		for ci in 0 .. res.diagnostics[di].message_chain.len {
			for ai in 0 .. res.diagnostics[di].message_chain[ci].message_args.len {
				res.diagnostics[di].message_chain[ci].message_args[ai] = res.diagnostics[di].message_chain[ci].message_args[ai].clone()
			}
		}
	}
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

fn p12ei_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2015
		module:                .commonjs
	}
}

fn test_p12ei_generic_mapped_as_clause_ts2312() {
	src := '
type RemapRecord<K extends keyof any, V> = { [_ in never as K]: V };
interface RecordInterface2<K extends keyof any, V> extends RemapRecord<K, V> {}
type Box<T> = { value: T };
interface PickOk extends Pick<Box<string>, "value"> {}
'
	res := p12ei_check_src('mapped_base.ts', src, p12ei_strict_opts())
	mut c2312 := 0
	for d in res.diagnostics {
		if d.code == 2312 {
			c2312++
		}
	}
	assert c2312 == 1
}

fn test_p12ei_non_promise_thenable_zero_arg_onfulfilled() {
	src := '
interface Promise<T> { then<TResult1 = T>(onfulfilled?: ((value: T) => TResult1) | null): Promise<TResult1>; }
declare let zeroArg: { then(fulfilled: () => void, rejected: (err: unknown) => void): void; };
declare let badThen: { then(): void; };
declare let badArg: { then(cb: number): void; };
async function ok(): Promise<void> { return zeroArg; }
async function bad1(): Promise<void> { return badThen; }
async function bad2(): Promise<void> { return badArg; }
'
	res := p12ei_check_src('thenable_ret.ts', src, p12ei_strict_opts())
	mut c1058 := 0
	for d in res.diagnostics {
		if d.code == 1058 {
			c1058++
		}
	}
	assert c1058 == 2
}

fn test_p12ei_array_literal_var_elaboration_and_widening() {
	src := '
var arr: string[] = [3, null];
var [b0, b1, b2]: [number, boolean, string] = [1, 2, "string"];
'
	non_strict := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
		no_lib:             .ts_true
		target:             .es2015
		module:             .commonjs
	}
	res := p12ei_check_src('arr_elab.ts', src, non_strict)
	assert res.diagnostics.len == 2
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[0].message_args[0] == 'number'
	assert res.diagnostics[0].message_args[1] == 'string'
	assert res.diagnostics[1].code == 2322
	assert res.diagnostics[1].message_args[0] == 'number'
	assert res.diagnostics[1].message_args[1] == 'boolean'
}

fn test_p12ei_for_in_numeric_property_names() {
	src := '
interface Array<T> { length: number; [n: number]: T; }
type Rec = { [k: string]: any };
function f(obj: any[] | Rec[]) {
	for (let key in obj) {
		if (obj[key] !== undefined) {
			const x = obj[key];
			void x;
		}
	}
}
function g(obj: any[] | Rec) {
	for (let key in obj) {
		if (obj[key] !== undefined) {
			const x = obj[key];
			void x;
		}
	}
}
'
	res := p12ei_check_src('for_in_num.ts', src, p12ei_strict_opts())
	mut c7053 := 0
	for d in res.diagnostics {
		if d.code == 7053 {
			c7053++
		}
	}
	assert c7053 == 2
}

fn test_p12ei_tuple_inherits_this_return_type() {
	src := '
interface Array<T> { length: number; fill(value: T): this; [n: number]: T; }
interface J extends Array<number> { 2: number; }
function bar(): J {
	return <[number, number, number]>[1, 2, 3];
}
'
	res := p12ei_check_src('tuple_this.ts', src, p12ei_strict_opts())
	assert res.diagnostics.len == 0
}

fn test_p12ei_indexed_access_property_lookup() {
	src := '
type LetterMap = { A: string; B: number };
type LetterCaller<K extends keyof LetterMap> = { [P in K]: { letter: Record<P, LetterMap[P]>; caller: (x: Record<P, LetterMap[P]>) => void } }[K];
type Record<K extends keyof any, T> = { [P in K]: T };
function call<K extends keyof LetterMap>({ letter, caller }: LetterCaller<K>): void {
	caller(letter);
}
'
	res := p12ei_check_src('idx_prop.ts', src, p12ei_strict_opts())
	mut c2339 := 0
	for d in res.diagnostics {
		if d.code == 2339 {
			c2339++
		}
	}
	assert c2339 == 0
}
