module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn sb_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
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
	atoms.free()
	return res
}

fn sb_opts(strict bool) tsmod.CompilerOptions {
	flag := if strict { tsmod.Tristate.ts_true } else { tsmod.Tristate.ts_false }
	return tsmod.CompilerOptions{
		strict:             flag
		strict_null_checks: flag
		no_implicit_any:    flag
		target:             .es2022
		module:             .commonjs
	}
}

fn test_sb_spelling_suggestion_ts2552_in_computed_name() {
	src := '
function foo<T>(a: T): string {
  return "";
}
class A {
  [foo<T>(a)]<T>(a: T) {}
}
'
	res := sb_check_src('computed_name.ts', src, sb_opts(false))
	mut has_2552_a := false
	mut has_2304_a := false
	for d in res.diagnostics {
		if d.code == 2552 && d.message.contains("'a'") && d.message.contains("'A'") {
			has_2552_a = true
		}
		if d.code == 2304 && d.message.contains("'a'") {
			has_2304_a = true
		}
	}
	assert has_2552_a
	assert !has_2304_a
}

fn test_sb_inferred_generator_defaults_tnext_to_unknown() {
	src := '
interface Generator<T = unknown, TReturn = any, TNext = any> {
  next(...[value]: [] | [TNext]): { done: boolean; value: T | TReturn };
}
function* gen() {
  yield 0;
}
const g: Generator<string, void, number> = gen();
'
	res := sb_check_src('gen_tnext.ts', src, sb_opts(true))
	mut has_unknown := false
	mut has_any_next := false
	for d in res.diagnostics {
		if d.message.contains('Generator<number, void, unknown>') {
			has_unknown = true
		}
		if d.message.contains('Generator<number, void, any>') {
			has_any_next = true
		}
	}
	assert has_unknown
	assert !has_any_next
}

fn test_sb_plus_operator_uses_base_literal_type_and_error_key_emits_ts2538() {
	src := '
let bar4 = "";
[{[(1 + {})]: bar4}] = [{ bar: "bar" }];
'
	res := sb_check_src('plus_destr.ts', src, sb_opts(false))
	mut has_2365_num := false
	mut has_2538 := false
	for d in res.diagnostics {
		if d.code == 2365 && d.message.contains("'number'") && d.message.contains("'{}'") {
			has_2365_num = true
		}
		if d.code == 2538 {
			has_2538 = true
		}
	}
	assert has_2365_num
	assert has_2538
}

fn test_sb_contextual_typing_non_strict_overloads_and_class_prototype() {
	src := '
var c3t7: {
  (n: number): number;
  (s1: string): number;
} = function(n) { return n; };

declare class Point {
  constructor(x: number, y: number);
  x: number;
  y: number;
  add(dx: number, dy: number): Point;
}
Point.prototype = {
  x: 0,
  y: 0,
  add: function(dx, dy) {
    return new Point(this.x + dx, this.y + dy);
  }
};
'
	res := sb_check_src('ctx_non_strict.ts', src, sb_opts(false))
	assert res.diagnostics.len == 0
}

fn test_sb_explicit_readonly_prototype_still_reports_ts2540() {
	src := '
interface RO {
  readonly prototype: number;
}
declare const r: RO;
r.prototype = 1;
'
	res := sb_check_src('ro_proto.ts', src, sb_opts(true))
	mut has_2540 := false
	for d in res.diagnostics {
		if d.code == 2540 {
			has_2540 = true
		}
	}
	assert has_2540
}

fn test_sb_static_private_field_not_inherited_on_subclass() {
	src := '
class A {
  static #foo: number;
  static #bar: number;
  constructor() {
    A.#foo = 3;
    B.#foo;
    B.#bar;
  }
}
class B extends A {
  static #foo: string;
}
'
	res := sb_check_src('priv_static.ts', src, sb_opts(true))
	mut has_18013 := false
	mut has_2339_bar := false
	for d in res.diagnostics {
		if d.code == 18013 && d.message.contains("'#foo'") {
			has_18013 = true
		}
		if d.code == 2339 && d.message.contains("'#bar'") {
			has_2339_bar = true
		}
	}
	assert has_18013
	assert has_2339_bar
}
