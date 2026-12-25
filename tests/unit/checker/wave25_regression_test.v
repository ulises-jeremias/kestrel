module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w25_check_strict(name string, src string, mode checker.CheckExecutionMode) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	sk := ast.script_kind_from_file_name(name)
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: name
		path:      name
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

fn test_wave25_block_arrow_and_obj_method_ret_type_instantiation() {
	src := '
interface Box<T> {
  readonly Type: T;
}
declare function makeSchema<A>(fn: () => Box<A>): Box<A>;
const res = makeSchema(() => {
  const inner: Box<{ readonly id: string }> = { Type: { id: "x" } };
  return inner;
});
const obj = {
  build() {
    const inner: Box<{ readonly count: number }> = { Type: { count: 1 } };
    return inner;
  }
};
const id: string = res.Type.id;
const n: number = obj.build().Type.count;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w25_check_strict('w25_block_ret.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave25_option_match_deferred_generic_object_prop() {
	src := '
interface Eff<A, E = never, R = never> {
  readonly _A: A;
  readonly _E: E;
  readonly _R: R;
}
type Option<T> = { readonly _tag: "None" } | { readonly _tag: "Some"; readonly value: T };
declare function succeed<A>(a: A): Eff<A>;
declare const match: {
  <A, B, C = B>(options: {
    readonly onNone: () => B;
    readonly onSome: (a: A) => C;
  }): (self: Option<A>) => B | C;
};
interface Session {
  readonly client: string;
}
declare const opt: Option<Session>;
const out: Eff<Session> = match({
  onNone: () => succeed({ client: "default" }),
  onSome: succeed,
})(opt);
const c: string = out._A.client;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w25_check_strict('w25_opt_match.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave25_await_contextual_tuple() {
	src := '
interface PromiseLike<T> {
  then<TResult1 = T>(onfulfilled?: ((value: T) => TResult1 | PromiseLike<TResult1>) | null): PromiseLike<TResult1>;
}
interface Promise<T> extends PromiseLike<T> {}
declare function run<T>(fn: () => Promise<T>): Promise<T>;
async function f(): Promise<void> {
  const [a, b]: [string, number] = await run(async () => ["ok", 42]);
  const s: string = a;
  const n: number = b;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w25_check_strict('w25_await_ctx.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave25_object_literal_method_closure_narrowing() {
	src := '
interface User { readonly id: string; }
function makeHandler(user: User | undefined) {
  if (!user) return undefined;
  return {
    getId(): string {
      return user.id;
    },
    get prop(): string {
      return user.id;
    }
  };
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w25_check_strict('w25_obj_method_narrow.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave25_conditional_alias_inference_and_overloaded_callee() {
	src := '
interface TypeLambda {
  readonly In: unknown;
  readonly Target: unknown;
}
type Kind<F extends TypeLambda, In, Target> = F extends { readonly type: unknown }
  ? (F & { readonly In: In; readonly Target: Target })["type"]
  : { readonly F: F; readonly In: (_: In) => void; readonly Target: (_: Target) => Target };

const SK = <A, B>(_: A, b: B): B => b;

declare const zipWith: <F extends TypeLambda>(F: { readonly _F?: F }) => {
  <R2, B, A, C>(that: Kind<F, R2, B>, f: (a: A, b: B) => C): <R1>(self: Kind<F, R1, A>) => Kind<F, R1 & R2, C>;
  <R1, A, R2, B, C>(self: Kind<F, R1, A>, that: Kind<F, R2, B>, f: (a: A, b: B) => C): Kind<F, R1 & R2, C>;
};

function zipRight<F extends TypeLambda>(F: { readonly _F?: F }) {
  return <R1, _, R2, B>(self: Kind<F, R1, _>, that: Kind<F, R2, B>): Kind<F, R1 & R2, B> =>
    zipWith(F)(self, that, SK);
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w25_check_strict('w25_kind_overloaded.ts', src, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave25_destructuring_default_assignability() {
	bad := '
function foo() {
  let { length = { a: 1 } }: [number] = [1];
  return length;
}
'
	res_bad := w25_check_strict('w25_destr_bad.ts', bad, .single_threaded)
	assert res_bad.diagnostics.any(it.code == 2322), 'expected TS2322 for incompatible destructuring default, got ${res_bad.diagnostics}'

	good := '
function bar({ a = "ok" }: { a?: string } = {}) {
  return a;
}
function baz({ flag = true } = {}) {
  return flag;
}
'
	res_good := w25_check_strict('w25_destr_good.ts', good, .single_threaded)
	assert res_good.diagnostics.len == 0, 'expected 0 diagnostics for valid destructuring defaults, got ${res_good.diagnostics}'
}

fn test_wave25_excess_arg_2554_span() {
	src := '
function makeArray<T>(items: T[]): T[] { return items; }
const b1 = makeArray(1, "extra");
'
	res := w25_check_strict('w25_2554_span.ts', src, .single_threaded)
	assert res.diagnostics.any(it.code == 2554), 'expected TS2554, got ${res.diagnostics}'
	d2554 := res.diagnostics.filter(it.code == 2554)[0]
	assert d2554.start >= src.index('"extra"') or { -1 }, 'expected TS2554 span on excess arg, got ${d2554}'
}
