module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w26_check_strict(name string, src string, jsx tsmod.JsxEmit, mode checker.CheckExecutionMode) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		jsx:                   jsx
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

fn test_wave26_optional_generic_object_prop_literal_inference() {
	src := '
type FailureMode = "error" | "return";
declare const make: <
  const Name extends string,
  Mode extends FailureMode | undefined = undefined,
>(name: Name, options?: {
  readonly description?: string | undefined;
  readonly failureMode?: Mode;
}) => Mode;
export const m1: "return" | undefined = make("cap", { description: "hi", failureMode: "return" });
export const m2: "error" | undefined = make("cap2", { failureMode: "error" });
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w26_check_strict('w26_tool_make.ts', src, .none_, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave26_failed_overload_suppresses_spurious_ts7006() {
	src := '
interface Theme { primary: boolean }
declare const styled: {
  (strs: TemplateStringsArray, ...args: ((p: Theme) => string)[]): string;
  <Extra>(...args: ((p: Theme & Extra) => number)[]): string;
};
export const out = styled<{ x: boolean }>((p) => (p.x ? "bad" : "also_bad"));
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w26_check_strict('w26_ovl_7006.ts', src, .none_, mode)
		assert res.diagnostics.len == 1, 'expected 1 diagnostic (TS2769 only) in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2769, 'expected TS2769, got TS${res.diagnostics[0].code}'
	}
}

fn test_wave26_jsx_generic_class_and_children_two_pass() {
	src := '
declare global {
  namespace JSX {
    interface Element {}
    interface IntrinsicElements { div: { children?: any } }
    interface ElementAttributesProperty { props: {} }
    interface ElementChildrenAttribute { children: {} }
  }
}
declare class Component<P> {
  constructor(props: P);
  props: P;
}
interface Row { section: string; id: number }
interface FlatListProps<ItemT> {
  data: ReadonlyArray<ItemT>;
  renderItem: (info: { item: ItemT; index: number }) => JSX.Element | null;
}
declare class FlatList<ItemT = any> extends Component<FlatListProps<ItemT>> {}

declare function FormField<TName extends string>(props: {
  name: TName;
  children: (field: { key: TName; value: number }) => JSX.Element;
}): JSX.Element;

const rows: Row[] = [{ section: "a", id: 1 }];
export const a = <FlatList data={rows} renderItem={({ item }) => <div>{item.section.toUpperCase()}</div>} />;
export const b = <FormField name="hello">{(field) => { const k: "hello" = field.key; return <div>{field.value + 1}{k}</div>; }}</FormField>;
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w26_check_strict('w26_jsx_gen.tsx', src, .preserve, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}

fn test_wave26_assert_type_predicate_mutually_assignable_optional_props() {
	src := '
interface El { type: string; }
interface ArrowEl extends El { startBinding?: { elementId: string }; }
declare function isArrowElement(el: El | undefined): el is ArrowEl;
declare namespace Chai {
  export interface Assert {
    (expression: any, message?: string): void;
  }
}
declare namespace Chai {
  export interface Assert {
    (expression: any, message?: string): asserts expression;
  }
}
declare const assert: Chai.Assert;
export function check(arrow: El | undefined) {
  assert(isArrowElement(arrow));
  return arrow.startBinding;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w26_check_strict('w26_chai_assert.ts', src, .none_, mode)
		assert res.diagnostics.len == 0, 'expected 0 diagnostics in ${mode}, got ${res.diagnostics}'
	}
}
