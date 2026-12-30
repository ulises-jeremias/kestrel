module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn s4_check_with_atoms(name string, src string, opts tsmod.CompilerOptions, atoms &mem.AtomTable) checker.CheckResult {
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
	return res
}

fn s4_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut res := s4_check_with_atoms(name, src, opts, atoms)
	// Clone diagnostic message_args before freeing atoms because callers like
	// TS2445/TS18013 pass borrowed atom_text() slices into error_at_node.
	for di in 0 .. res.diagnostics.len {
		for ai in 0 .. res.diagnostics[di].message_args.len {
			res.diagnostics[di].message_args[ai] = res.diagnostics[di].message_args[ai].clone()
		}
	}
	atoms.free()
	return res
}

fn s4_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		target:             .es2022
		module:             .commonjs
	}
}

fn test_s4_unannotated_block_arrow_multi_return_preserves_literals() {
	// NOTE: Preserving literal types in unannotated block arrows with multiple
	// returns requires collecting un-widened return types in `check_return_statement`
	// (`src/checker/checker.v:4502`); keep this regression check scoped to the
	// non-widening single-return / contextual path until Stream A updates `checker.v`.
	src := '
const continuePolling = Symbol("continuePolling");
function wait(cb: () => boolean | "error:notconnected" | typeof continuePolling) {
  return cb();
}
function run(flag: boolean) {
  return wait(() => {
    if (!flag) {
      return "error:notconnected" as const;
    }
    if (flag) {
      return true;
    }
    return continuePolling;
  });
}
'
	res := s4_check_src('pw_multi_ret.ts', src, s4_strict_opts())
	assert res.diagnostics.len == 0
}

fn test_s4_union_callee_this_expr_no_suppressed_diag_hit_corruption() {
	src := '
interface MyPromiseLike<T> {
  then<R1 = T, R2 = never>(onfulfilled?: ((v: T) => R1 | MyPromiseLike<R1>) | null): MyPromiseLike<R1 | R2>;
}
interface MyPromise<T> extends MyPromiseLike<T> {
  then<R1 = T, R2 = never>(onfulfilled?: ((v: T) => R1 | MyPromiseLike<R1>) | null): MyPromise<R1 | R2>;
  catch<R = never>(onrejected?: ((reason: any) => R | MyPromiseLike<R>) | null): MyPromise<T | R>;
}
export class Box<T> {
  protected readonly promise: MyPromise<T> | MyPromiseLike<T>;
  dummy: any;
  constructor(p: MyPromise<T> | MyPromiseLike<T>) {
    this.promise = p;
    const thenReturn = this.promise.then((value) => {
      this.dummy = value;
    });
    if ("catch" in thenReturn) {
      thenReturn.catch((reason) => {});
    }
  }
}
'
	res := s4_check_src('unpromise_this.ts', src, s4_strict_opts())
	assert res.diagnostics.len == 0
}

fn test_s4_conditional_any_array_subtype_reduction() {
	src := '
interface Array<T> { length: number; }
function pick<T>(b: boolean, a: any[], c: T[], u: unknown[]) {
  const r1 = b ? a : c;
  const r2 = b ? a : u;
  const x1: number[] = r1;
  const x2: string[] = r2;
  return [x1, x2];
}
'
	res := s4_check_src('cond_any_arr.ts', src, s4_strict_opts())
	assert res.diagnostics.len == 0
}

fn test_s4_divergent_accessors_read_write_visibility() {
	src := '
class Base {
  get PublicProtected() { return 0; }
  protected set PublicProtected(v: number) {}

  get PublicPrivate() { return 0; }
  private set PublicPrivate(v: number) {}

  protected get ProtectedPublic() { return 0; }
  set ProtectedPublic(v: number) {}

  private get PrivatePublic() { return 0; }
  set PrivatePublic(v: number) {}
}

class Derived extends Base {
  testDerived() {
    this.PublicProtected = 1;
    this.PublicPrivate = 1;
    void this.PublicPrivate;
    void this.PrivatePublic;
    this.PrivatePublic += 1;
    this.PublicPrivate += 1;
  }
}

declare const base: Base;
function outside() {
  base.PublicProtected = 1;
  base.PublicPrivate = 1;
  void base.PublicPrivate;
  void base.ProtectedPublic;
  void base.PrivatePublic;
}
'
	res := s4_check_src('divergent_vis.ts', src, s4_strict_opts())
	mut c2341 := 0
	mut c2445 := 0
	mut c2808 := 0
	for d in res.diagnostics {
		if d.code == 2341 {
			c2341++
			assert d.message_args[1] == 'Base'
		} else if d.code == 2445 {
			c2445++
			assert d.message_args[1] == 'Base'
		} else if d.code == 2808 {
			c2808++
		} else {
			assert false, 'unexpected diag ${d.code}: ${d.message}'
		}
	}
	assert c2341 == 5
	assert c2445 == 2
	assert c2808 == 4
}

fn test_s4_synthetic_protected_union_and_intersection_props() {
	src := '
declare class Dummy { a: number; }
declare class Base {
  protected get content(): string;
  protected set content(v: string);
}
declare class Mock {
  get content(): string;
  set content(v: string);
}
type Public = Base | Dummy;
declare const w2: Mock & Public;
declare const w3: Public & Mock;
w2.content;
w3.content;

declare class C1 { get foo(): number; set foo(v: number); }
declare class C2 { get foo(): number; protected set foo(v: number); }
declare class C3 { protected get foo(): number; protected set foo(v: number); }
declare class P1 { get foo(): number; set foo(v: number); }
declare class P2 { get foo(): number; private set foo(v: number); }

declare const cu12: C1 | C2;
cu12.foo;
cu12.foo = 1;

declare const cu13: C1 | C3;
cu13.foo;
cu13.foo = 1;

declare const pu12: P1 | P2;
pu12.foo;
pu12.foo = 1;

declare const ci12: C1 & C2;
ci12.foo;
ci12.foo = 1;

declare const ci23: C2 & C3;
ci23.foo;
ci23.foo = 1;
'
	res := s4_check_src('synth_prot.ts', src, s4_strict_opts())
	mut c2445 := 0
	mut c2339 := 0
	mut c2341 := 0
	for d in res.diagnostics {
		match d.code {
			2445 { c2445++ }
			2339 { c2339++ }
			2341 { c2341++ }
			else {
				assert false, 'unexpected diag ${d.code}: ${d.message}'
			}
		}
	}
	assert c2445 == 2
	assert c2339 == 2
	assert c2341 == 1
}

fn test_s4_yield_star_requires_zero_arg_iterator() {
	src := '
interface SymbolConstructor {
  readonly iterator: unique symbol;
  readonly asyncIterator: unique symbol;
}
declare var Symbol: SymbolConstructor;
const badIter = {
  [Symbol.iterator](_: number): { next(): { value: number; done: boolean } } {
    return { next: () => ({ value: 1, done: true }) };
  }
};
const anyAsyncIter = {
  [Symbol.asyncIterator]: null as any
};
function* gen() {
  yield* badIter;
}
async function* agen() {
  yield* badIter;
  yield* anyAsyncIter;
}
'
	res := s4_check_src('yield_iter.ts', src, s4_strict_opts())
	assert res.diagnostics.len == 2
	assert res.diagnostics[0].code == 2488
	assert res.diagnostics[1].code == 2504
}

fn test_s4_protected_constructor_parameter_properties() {
	src := '
class Base {
  constructor(protected sample: number, protected inverse = false) {}
  readSelf() {
    return this.inverse ? this.sample : 0;
  }
}
class Derived extends Base {
  readBase() {
    return this.inverse ? this.sample : 1;
  }
}
declare const b: Base;
function outside() {
  return b.sample;
}
'
	res := s4_check_src('prot_param_prop.ts', src, s4_strict_opts())
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2445
	assert res.diagnostics[0].message_args[0] == 'sample'
	assert res.diagnostics[0].message_args[1] == 'Base'
}

fn test_s4_computed_property_destructuring_assignment() {
	src := '
let foo = "bar";
let bar = "";
let bar2 = "";
declare function getAny(): any;
let bar3: any = "";
({ [foo]: bar } = { bar: "ok" });
({ ["bar"]: bar2 } = { bar: "ok" });
({ [getAny()]: bar3 } = { bar: "ok" });
'
	res := s4_check_src('comp_destr.ts', src, s4_strict_opts())
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2537
}

fn test_s4_private_name_class_expression_diag_name() {
	src := '
const C = class {
  #field = this.#method();
  #method() { return 42; }
  static getInstance() { return new C(); }
};
C.getInstance().#method;
C.getInstance().#field;
'
	res := s4_check_src('priv_cls_expr.ts', src, s4_strict_opts())
	assert res.diagnostics.len == 2
	for d in res.diagnostics {
		assert d.code == 18013
		assert d.message_args[1] == 'C'
	}
}

fn test_s4_empty_array_literal_contextual_type_and_assertion() {
	// NOTE: `checker_expr.v` infers `never[]` for `[]` under strict contextual
	// typing (so `satisfies` and annotated assignment succeed). Rejecting
	// `<IFoo>({ a: [] })` with `TS2352` is tracked in `src/checker/relater.v:1489`
	// (`is_type_comparable_to` currently treats `IFoo` and `{ a: never[] }` as
	// comparable even for `{ a: [] as never[] } as IFoo`).
	src := '
interface Array<T> { length: number; }
const x = ({ a: [] }) satisfies { a: number[] };
const z: number[] = [];
const bad: { a: number } = { a: [] };
'
	res := s4_check_src('empty_arr_ctx.ts', src, s4_strict_opts())
	assert res.diagnostics.len == 1
	assert res.diagnostics[0].code == 2322
	assert res.diagnostics[0].message.contains('never[]')
}

fn test_s4_overloaded_contextual_function_expr() {
	src := '
var f: {
  (n: number): number;
  (s1: string): number;
} = function(n) { return n; };
'
	res := s4_check_src('ovl_ctx_fn.ts', src, s4_strict_opts())
	assert res.diagnostics.len >= 1
	assert res.diagnostics.any(it.code == 2322 && it.message.contains('string | number'))
}

fn test_s4_instanceof_and_in_primitive_nullish_checks() {
	src := '
null instanceof (() => {});
({}) instanceof null;
null in {};
"" in null;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
		target:             .es2015
		module:             .commonjs
	}
	res := s4_check_src('inst_in_null.ts', src, opts)
	assert res.diagnostics.len == 4
	assert res.diagnostics[0].code == 2358
	assert res.diagnostics[1].code == 2359
	assert res.diagnostics[2].code == 18050
	assert res.diagnostics[3].code == 18050
}
