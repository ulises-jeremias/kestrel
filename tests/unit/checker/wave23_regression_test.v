module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w23_check_strict(name string, src string) checker.CheckResult {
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

fn w23_error_codes(res checker.CheckResult) []u32 {
	mut codes := []u32{}
	for d in res.diagnostics {
		codes << d.code
	}
	return codes
}

fn test_wave23_multi_overload_conditional_inference_and_empty_variadic_tuple_rest() {
	src := '
interface StoreApi<T> {
  getState: () => T;
  setState: {
    (partial: T | ((state: T) => T), replace?: false): void;
    (state: T | ((state: T) => T), replace: true): void;
  };
}
type StorePersist<S> = S extends {
  getState: () => infer T;
  setState: {
    (...args: infer Sa1): infer Sr1;
    (...args: infer Sa2): infer Sr2;
  };
} ? {
  setState(...args: Sa1): Sr1;
  setState(...args: Sa2): Sr2;
  getState: () => T;
  persistName: string;
} : never;
type Mutate<S, Ms extends [string, unknown][]> =
  Ms extends [] ? S
  : Ms extends [[infer _Mi, infer _Ma], ...infer Mrs]
    ? Mrs extends [string, unknown][] ? Mutate<StorePersist<S>, Mrs> : never
    : never;
interface Counter { count: number; }
type Persisted = Mutate<StoreApi<Counter>, [["persist", unknown]]>;
declare const api: Persisted;
export const pName: string = api.persistName;
api.setState((s) => ({ count: s.count + 1 }));
api.setState((s) => ({ count: s.count + 2 }), true);
'
	res := w23_check_strict('w23_store_persist.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w23_error_codes(res)}'
}

fn test_wave23_contextual_return_type_with_defaulted_tuple_param() {
	src := '
interface Api<T> {
  getState: () => T;
  setState: (fn: (state: T) => Partial<T>) => void;
}
type Mut<S, Ms extends any[]> = Ms extends [] ? S : never;
type Creator<T, Mis extends any[] = [], Mos extends any[] = [], U = T> =
  ((set: Mut<Api<T>, Mis>["setState"], get: Mut<Api<T>, Mis>["getState"]) => U) & {
    mutators?: Mos;
  };
declare function wrap<T, Mps extends any[] = [], Mcs extends any[] = [], U = T>(
  init: Creator<T, [...Mps], Mcs>,
  opts: { name: string }
): Creator<T, Mps, [["wrap", U], ...Mcs]>;
interface State { count: number; }
export const c: Creator<State, [], [["wrap", State]]> = wrap(
  (set, get) => {
    set((s) => ({ count: s.count + 1 }));
    return get();
  },
  { name: "counter" }
);
'
	res := w23_check_strict('w23_ctx_ret_default.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w23_error_codes(res)}'
}

fn test_wave23_merged_assert_predicate_overload_priority() {
	src := '
interface AssertFn {
  (expr: any, msg?: string): void;
}
interface AssertFn {
  (expr: any, msg?: string): asserts expr;
}
declare const assert: AssertFn;
interface Arrow { kind: "arrow"; points: number[]; }
interface Rect { kind: "rect"; }
function isArrow<T extends Arrow | Rect>(el?: T | null): el is T & Arrow {
  return !!el && el.kind === "arrow";
}
export function check(arrow: Arrow | Rect | undefined) {
  assert(isArrow(arrow));
  return arrow.points;
}
'
	res := w23_check_strict('w23_merged_assert.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w23_error_codes(res)}'
}

fn test_wave23_flow_discriminant_disjoint_narrowing() {
	src := '
type Shape =
  | { type: "circle"; r: number }
  | { type: "rect"; w: number; h: number }
  | { type: "line"; len: number };
export function area(s: Shape): number {
  if (s.type === "circle") {
    return s.r * s.r;
  }
  if (s.type === "rect") {
    return s.w * s.h;
  }
  return s.len;
}
'
	res := w23_check_strict('w23_discriminant.ts', src)
	assert res.diagnostics.len == 0, 'unexpected errors: ${w23_error_codes(res)}'
}
