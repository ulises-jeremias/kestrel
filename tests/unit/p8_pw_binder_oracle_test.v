module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P8PwDiagSig {
	line int
	col  int
	code u32
	msg  string
}

fn p8pw_line_col(src string, offset i32) (int, int) {
	mut line := 1
	mut col := 1
	lim := if int(offset) < src.len { int(offset) } else { src.len }
	for i in 0 .. lim {
		if src[i] == `\n` {
			line++
			col = 1
		} else {
			col++
		}
	}
	return line, col
}

fn p8pw_check_src(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) []P8PwDiagSig {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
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
	mut bf := binder.bind_source_file(sf_ptr, opts)
	mut bf_ptr := &binder.BoundFile{}
	unsafe {
		*bf_ptr = bf
	}
	mut env := checker.build_program_env([sf_ptr], [bf_ptr], opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  mode
		checker_count:         if mode == .fast { 2 } else { 1 }
		has_explicit_checkers: true
	})
	mut out := []P8PwDiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		ln, col := p8pw_line_col(src, d.start)
		out << P8PwDiagSig{
			line: ln
			col:  col
			code: d.code
			msg:  d.message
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
	return out
}

fn p8pw_bind_src(name string, src string, opts tsmod.CompilerOptions) (bool, [4]u64) {
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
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
	mut bf := binder.bind_source_file(sf_ptr, opts)
	has_bloom := bf.has_flow_alias_bloom
	bloom := bf.flow_alias_bloom
	bf.free()
	sf_ptr.free()
	unsafe {
		free(sf_ptr)
	}
	return has_bloom, bloom
}

fn p8pw_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		strict_function_types: .ts_true
		no_implicit_any:       .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn test_empty_array_fallback_or_nullish_and_default_destructure() {
	src := '
interface ReadonlyArray<T> {
  readonly length: number;
  includes(searchElement: T): boolean;
  indexOf(searchElement: T): number;
  flatMap<U>(callback: (value: T) => U | readonly U[]): U[];
  filter(predicate: (value: T) => unknown): T[];
}
interface Array<T> {
  length: number;
  includes(searchElement: T): boolean;
  indexOf(searchElement: T): number;
  flatMap<U>(callback: (value: T) => U | readonly U[]): U[];
  filter(predicate: (value: T) => unknown): T[];
  sort(compareFn?: (a: T, b: T) => number): this;
}
interface Element { tagName: string; }
interface TestItem { id: string; duration: number; }
interface TestFile { tests: TestItem[]; }
interface LoadedReport { json(): { files?: TestFile[] }; }
interface Filter { matches(t: TestItem): boolean; }
function createSpeedboardFilesModel(report: LoadedReport | undefined, filter: Filter): TestItem[] {
  const files = report?.json().files || [];
  const tests = files.flatMap(file => file.tests).filter(t => filter.matches(t));
  tests.sort((a, b) => b.duration - a.duration);
  return tests;
}
function checkNullish(report: LoadedReport | undefined, filter: Filter): TestItem[] {
  const files = report?.json().files ?? [];
  return files.flatMap(file => file.tests).filter(t => filter.matches(t));
}
function checkRoleIncludes(labelledBy: Element[] | null | undefined, element: Element): boolean {
  return (labelledBy || []).includes(element);
}
function checkUnionArrayFallback(xs: string[] | number[] | undefined): (string | number)[] {
  const ys = xs || [];
  return ys;
}
function checkUnionArrayNullish(xs: string[] | number[] | undefined): (string | number)[] {
  const ys = xs ?? [];
  return ys;
}
function checkListView<T>({ items = [] }: { items?: T[] }, selected: T): number {
  return items.length > 0 ? items.indexOf(selected) : -1;
}
function checkConditional(flag: boolean, files: TestFile[]): TestItem[] {
  return (flag ? files : []).flatMap(file => file.tests);
}
function checkReadonlyFallback(xs: readonly string[] | undefined): readonly string[] {
  const ys = xs || [];
  return ys;
}
function checkExplicitNeverArrayFallback(xs: TestFile[] | undefined): TestFile[] {
  const ys = xs || ([] as never[]);
  return ys;
}
void createSpeedboardFilesModel;
void checkNullish;
void checkRoleIncludes;
void checkUnionArrayFallback;
void checkUnionArrayNullish;
void checkListView;
void checkConditional;
void checkReadonlyFallback;
void checkExplicitNeverArrayFallback;
'
	diags_st := p8pw_check_src('pw_empty_arr.ts', src, p8pw_strict_opts(), .single_threaded)
	diags_fast := p8pw_check_src('pw_empty_arr.ts', src, p8pw_strict_opts(), .fast)
	assert diags_st.len == 0, 'expected 0 diagnostics (st), got ${diags_st}'
	assert diags_fast == diags_st, 'st vs fast mismatch: st=${diags_st} fast=${diags_fast}'

	cast_src := '
interface Array<T> { length: number; }
interface IFoo { a: string[]; b: number; }
const bad1 = <IFoo>({ a: [] });
void bad1;
'
	cast_strict := p8pw_check_src('cast_strict.ts', cast_src, p8pw_strict_opts(), .single_threaded)
	assert cast_strict.len == 1 && cast_strict[0].code == 2352, 'expected TS2352 in strict mode, got ${cast_strict}'
	cast_nonstrict := p8pw_check_src('cast_nonstrict.ts', cast_src, tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
		no_lib:             .ts_true
		target:             .es2015
		module:             .esnext
	}, .single_threaded)
	assert cast_nonstrict.len == 0, 'expected 0 diagnostics in non-strict mode, got ${cast_nonstrict}'
}

fn test_excess_properties_in_overloads_points_to_excess_prop() {
	src := '
declare function fn(a: { x: string }): void;
declare function fn(a: { y: string }): void;
fn({ z: 3, a: 3 });
'
	diags := p8pw_check_src('excessPropertiesInOverloads.ts', src, p8pw_strict_opts(),
		.single_threaded)
	assert diags.len == 1, 'expected 1 diagnostic, got ${diags}'
	assert diags[0].code == 2769, 'expected TS2769, got ${diags}'
	assert diags[0].line == 4 && diags[0].col == 6, 'expected (4,6), got ${diags}'
}

fn test_type_arg_inference_direct_vs_nested_ts2741() {
	src := '
interface Animal { x: number; }
interface Giraffe extends Animal { y: number; }
interface Elephant extends Animal { z: number; }
interface Box<T> { a: T; }
declare function f<T extends Animal>(x: T, y: T): T;
declare function pickBox<T extends Box<Animal>>(x: T, y: T): T;
declare const g: Giraffe;
declare const e: Elephant;
declare const bg: Box<Giraffe>;
declare const be: Box<Elephant>;
f(g, e);
pickBox(bg, be);
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
		no_lib:             .ts_true
		target:             .es2015
		module:             .esnext
	}
	diags := p8pw_check_src('common_root.ts', src, opts, .single_threaded)
	assert diags.len == 2, 'expected 2 diagnostics, got ${diags}'
	assert diags[0].code == 2741, 'expected direct TS2741 on f(g, e), got ${diags}'
	assert diags[1].code == 2345, 'expected wrapped TS2345 on pickBox(bg, be), got ${diags}'
}

fn test_binder_flow_alias_bloom_only_tracks_unannotated_cond_alias_consts() {
	opts := p8pw_strict_opts()
	no_alias_src := '
export function none(props: { a: number; b: string }, x: number) {
  const { a, b } = props;
  const num = 42;
  const str = "hi";
  const fnVal = (n: number) => n + 1;
  const obj = { a, b };
  const arr = [1, 2];
  const typedBool: boolean = x === 1;
  let mutableCond = x === 2;
  var varCond = x === 3;
  void num; void str; void fnVal; void obj; void arr; void typedBool; void mutableCond; void varCond;
}
'
	has_none, bloom_none := p8pw_bind_src('no_alias.ts', no_alias_src, opts)
	assert !has_none, 'expected has_flow_alias_bloom == false, got true with ${bloom_none}'

	for decl in [
		'const isNum = typeof x === "number";',
		'const notFlag = !flag;',
		'const called = check(x);',
		'const paren = ((typeof x === "number"));',
	] {
		has_yes, bloom_yes := p8pw_bind_src('yes_alias.ts', '
declare function check(v: unknown): v is number;
export function f(x: unknown, flag: boolean) {
  ${decl}
}
',
			opts)
		assert has_yes, 'expected has_flow_alias_bloom == true for `${decl}`'
		assert (bloom_yes[0] | bloom_yes[1] | bloom_yes[2] | bloom_yes[3]) != 0, 'expected non-zero bloom for `${decl}`'
	}
}
