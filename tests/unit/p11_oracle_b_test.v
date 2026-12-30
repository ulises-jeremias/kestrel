module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn p11ob_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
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

fn p11ob_strict_opts() tsmod.CompilerOptions {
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

fn test_p11ob_27_await_non_promise_thenable_ts1320() {
	src := '
declare class Thenable { then(): void; }
declare let obj: { then: string; };
declare let valid: { then(resolve: (v: number) => void): void; };
declare let fastifyLike: { then(fulfilled: () => void, rejected: (err: unknown) => void): void; };
declare let badArg: { then(cb: number): void; };
declare let thenable: Thenable;
async function ok1() { await 1; }
async function ok2() { await obj; }
async function ok3() { await valid; }
async function ok4() { await fastifyLike; }
async function bad1() { await thenable; }
async function bad2() { await badArg; }
'
	res := p11ob_check_src('await_thenable.ts', src, p11ob_strict_opts())
	mut c1320 := 0
	for d in res.diagnostics {
		if d.code == 1320 {
			c1320++
		}
	}
	assert c1320 == 2
}

fn test_p11ob_26a_instanceof_nullish_under_non_strict_null_checks() {
	src := '
null instanceof (() => {});
({}) instanceof null;
({}) instanceof undefined;
'
	non_strict := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
		no_lib:             .ts_true
		target:             .es2015
		module:             .commonjs
	}
	res_ns := p11ob_check_src('inst_ns.ts', src, non_strict)
	assert res_ns.diagnostics.len == 1
	assert res_ns.diagnostics[0].code == 2358

	res_st := p11ob_check_src('inst_st.ts', src, p11ob_strict_opts())
	assert res_st.diagnostics.len == 3
	assert res_st.diagnostics[0].code == 2358
	assert res_st.diagnostics[1].code == 2359
	assert res_st.diagnostics[2].code == 2359
}

fn test_p11ob_20_recursive_reverse_mapped_type_union_spread() {
	src := "
type Recur<T> = (
    T extends (unknown[]) ? {} : { [K in keyof T]?: Recur<T[K]> }
) | ['marker', ...Recur<T>[]];

function join<T>(l: Recur<T>[]): Recur<T> {
    return ['marker', ...l];
}

function a<T>(l: Recur<T>[]): void {
    const x: Recur<T> | undefined = join(l);
}
"
	res := p11ob_check_src('recur.ts', src, p11ob_strict_opts())
	assert res.diagnostics.len == 0
}

fn test_p11ob_31c_spread_array_in_tuple_context_normalizes_to_array() {
	src := '
var temp = [1, 2, 3];
var [c0, c1]: [number, number] = [...temp];
var [c2, c3]: [string, string] = [...temp];
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
		no_lib:             .ts_true
		target:             .es2015
		module:             .commonjs
	}
	res := p11ob_check_src('spread_tuple.ts', src, opts)
	mut seen_arr_errs := 0
	for d in res.diagnostics {
		if d.code == 2322 && d.message_args.len >= 2 && d.message_args[0] == 'number[]' {
			seen_arr_errs++
		} else if d.code == 2741 && d.message_args.len >= 3 && d.message_args[1] == 'number[]' {
			seen_arr_errs++
		}
	}
	assert seen_arr_errs == 2
}

fn test_p11ob_23a_synthetic_protected_and_conflicting_private_intersections() {
	src := '
declare class C2 {
    get foo(): number;
    protected set foo(value: number);
}
declare class C3 {
    protected get foo(): number;
    protected set foo(value: number);
}
declare class P1 {
    get foo(): number;
    set foo(value: number);
}
declare class P2 {
    get foo(): number;
    private set foo(value: number);
}
declare class P3 {
    private get foo(): number;
    private set foo(value: number);
}
declare class Base {
    private secret: number;
}
declare class Sub extends Base {}

declare const ci23: C2 & C3;
ci23.foo;
ci23.foo = 123;

declare const pi12: P1 & P2;
pi12.foo;
pi12.foo = 123;

declare const pi13: P1 & P3;
pi13.foo;
pi13.foo = 123;

declare const pi23: P2 & P3;
pi23.foo;
pi23.foo = 123;

declare const bs: Base & Sub;
bs.secret;
'
	res := p11ob_check_src('synth_priv.ts', src, p11ob_strict_opts())
	mut c2445 := 0
	mut c2341 := 0
	mut c2339_never := 0
	mut c18032 := 0
	for d in res.diagnostics {
		if d.code == 2445 {
			c2445++
		} else if d.code == 2341 {
			c2341++
		} else if d.code == 2339 && d.message_args.len >= 2 && d.message_args[1] == 'never' {
			c2339_never++
			if d.message_chain.len > 0 && d.message_chain[0].code == 18032 {
				c18032++
			}
		}
	}
	assert c2445 == 1
	assert c2341 == 1
	assert c2339_never == 4
	assert c18032 == 4
}
