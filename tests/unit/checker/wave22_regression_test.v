module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w22_check_strict(name string, src string) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		jsx:                   .react_jsx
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
		mode:          .fast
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

fn w22_error_codes(res checker.CheckResult) []u32 {
	mut codes := []u32{}
	for d in res.diagnostics {
		codes << d.code
	}
	return codes
}

fn test_wave22_generic_curried_constraint_signature_inference() {
	src := '
interface Opt<A> { readonly value: A; }
interface Predicate<A> { (a: A): boolean; }
interface Refinement<A, B extends A> { (a: A): a is B; }
declare function filter<A, B extends A>(refinement: Refinement<NoInfer<A>, B>): (self: Opt<A>) => Opt<B>;
declare function filter<A>(predicate: Predicate<NoInfer<A>>): <B extends A>(self: Opt<B>) => Opt<B>;
declare function pipe<A, B>(a: A, ab: (a: A) => B): B;
declare const o: Opt<string | undefined>;
export const res = pipe(o, filter((v) => v !== undefined));
const check: Opt<string | undefined> = res;
'
	res := w22_check_strict('w22_curried_sig.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}

fn test_wave22_object_constraint_literal_preservation() {
	src := '
interface Opts { readonly concurrency?: number | "unbounded"; }
declare function runAll<Arg, O extends Opts | undefined>(arg: Arg, opts?: O): O;
export const out = runAll([1, 2], { concurrency: "unbounded" });
const ok: { concurrency: "unbounded" } = out;
'
	res := w22_check_strict('w22_obj_lit.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}

fn test_wave22_brand_unbranded_intersection_subtraction() {
	src := '
declare const BrandTypeId: unique symbol;
interface Brand<in out ID extends string | symbol> {
  readonly [BrandTypeId]: { readonly [id in ID]: ID };
}
type Unbranded<P> = P extends infer Q & Brand<"ProcessId"> ? Q : P;
type ProcessId = string & Brand<"ProcessId">;
export const u: Unbranded<ProcessId> = "abc";
'
	res := w22_check_strict('w22_unbranded.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}

fn test_wave22_mapped_record_index_value_inference() {
	src := '
declare function entries<T>(o: { [s: string]: T }): [string, T][];
interface Val { x: number; }
declare const m: Readonly<Record<string, Val>>;
export const list = entries(m);
const check: [string, Val][] = list;
'
	res := w22_check_strict('w22_mapped_idx.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}

fn test_wave22_exhaustive_switch_definite_assignment() {
	src := '
export function pick(kind: "a" | "b"): string {
  let out: string;
  switch (kind) {
    case "a":
      out = "one";
      break;
    default:
      out = "two";
      break;
  }
  return out;
}
'
	res := w22_check_strict('w22_switch_da.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}

fn test_wave22_binding_pattern_param_default_types() {
	src := '
export function handleEvent({ checkForDefaultPrevented = true } = {}) {
  const b: boolean = checkForDefaultPrevented;
  return b;
}
'
	res := w22_check_strict('w22_binding_defaults.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}

fn test_wave22_jsx_index_signature_callback_contextual_type() {
	src := '
declare namespace JSX {
  interface IntrinsicElements { div: {}; }
  interface Element {}
}
declare function Trans(props: { [key: string]: (el: string) => any }): JSX.Element;
export const el = <Trans bold={(part) => part.toUpperCase()} />;
'
	res := w22_check_strict('w22_jsx_ctx.tsx', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}

fn test_wave22_generic_contextual_method_and_arrow_tp_mapping() {
	src := '
interface Box<T> { value: T; }
declare function unwrap<T>(b: Box<T>): Box<T>;
interface Runner {
  race<T>(b: Box<T>): Box<T>;
}
export const r1: Runner = {
  race: <T>(b: Box<T>) => {
    return unwrap(b);
  },
};
export const r2: Runner = {
  race<T>(b: Box<T>) {
    return unwrap(b);
  },
};
'
	res := w22_check_strict('w22_generic_ctx_fn.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}

fn test_wave22_open_template_literal_contextual_type() {
	src := r'
export function fmt(n: number) {
  const d: `${number} millis` = `${n} millis`;
  return d;
}
'
	res := w22_check_strict('w22_tmpl_ctx.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w22_error_codes(res)}'
}
