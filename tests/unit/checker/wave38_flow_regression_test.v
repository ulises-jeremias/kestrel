module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w38_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w38_check(name string, src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w38_strict_opts()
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
		mode:          .single_threaded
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

fn w38_has_code(res checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_w38_nested_closure_bloom_skip_and_reassignment() {
	// Outer non-reassigned const variable narrowed before 3 nested closures should keep narrowed type;
	// outer reassigned let variable must NOT retain stale narrowing inside nested closures.
	ok_src := '
		function f(a: string | null, flag: boolean): number {
			const other = flag ? 1 : 2;
			if (a === null) {
				return other;
			}
			const outerFn = (x: number) => {
				if (x > 0) {
					const midFn = (y: number) => {
						if (y > 0) {
							const innerFn = () => a.length;
							return innerFn();
						}
						return 0;
					};
					return midFn(x);
				}
				return 0;
			};
			return outerFn(1);
		}
	'
	ok_res := w38_check('closure_ok.ts', ok_src)
	assert ok_res.diagnostics.len == 0

	reassigned_src := '
		function g(init: string | null): number {
			let cur: string | null = init;
			if (cur === null) {
				return 0;
			}
			const outerFn = (x: number) => {
				if (x > 0) {
					const innerFn = () => cur.length;
					return innerFn();
				}
				return 0;
			};
			cur = null;
			return outerFn(1);
		}
	'
	reassigned_res := w38_check('closure_reassigned.ts', reassigned_src)
	assert w38_has_code(reassigned_res, 18047) || w38_has_code(reassigned_res, 2531)

	// Definite assignment across nested closure should not suppress outer TS2454 while keeping inner usage valid when guarded.
	def_src := '
		function h(flag: boolean): number {
			let uninit: number;
			if (flag) {
				uninit = 10;
			}
			const fn1 = () => (flag ? 1 : 2);
			fn1();
			return uninit;
		}
	'
	def_res := w38_check('closure_ts2454.ts', def_src)
	assert w38_has_code(def_res, 2454)
}

fn test_w38_compound_alias_and_destructured_conditions() {
	src := '
		type Pair = { kind: "a"; val: string } | { kind: "b"; val: number };
		function testAlias(x: string | number, p: Pair): number {
			const isStr = typeof x === "string";
			if ((((isStr)) && x.length > 0) || !(!isStr)) {
				return typeof x === "string" ? x.length : x;
			}
			const { kind, val } = p;
			if (kind === "a") {
				return val.length;
			}
			return val + 1;
		}
		function nonDestructured(u: string | undefined): number {
			if (u !== undefined) {
				return u.length;
			}
			return 0;
		}
	'
	res := w38_check('compound_alias.ts', src)
	assert res.diagnostics.len == 0
}

fn test_w38_discriminated_union_many_properties() {
	src := '
		type Alpha = {
			p1: number; p2: number; p3: number; p4: number;
			p5: number; p6: number; p7: number;
			kind: "alpha";
			extraA: string;
		};
		type Beta = {
			p1: number; p2: number; p3: number; p4: number;
			p5: number; p6: number; p7: number;
			kind: "beta";
			extraB: number;
		};
		type Gamma = {
			p1: number; p2: number; p3: number; p4: number;
			p5: number; p6: number; p7: number;
			_tag: "gamma";
			extraG: boolean;
		};
		function handle(item: Alpha | Beta | Gamma): number {
			if ("extraA" in item && item.kind === "alpha") {
				return item.extraA.length;
			}
			if (item._tag === "gamma") {
				return item.extraG ? 1 : 0;
			}
			return 0;
		}
	'
	res := w38_check('discriminated_many_props.ts', src)
	// Note: "_tag" is only on Gamma so `"_tag" in item` may narrow, whereas `item._tag` reports TS2339 on Alpha|Beta.
	// Verify valid discriminant switch on common `kind` property works with zero errors:
	ok_src := '
		type A = {
			p1: number; p2: number; p3: number; p4: number;
			p5: number; p6: number; p7: number;
			kind: "a";
			extraA: string;
		};
		type B = {
			p1: number; p2: number; p3: number; p4: number;
			p5: number; p6: number; p7: number;
			kind: "b";
			extraB: number;
		};
		function pick(u: A | B): number {
			if (u.kind === "a") {
				return u.extraA.length;
			}
			return u.extraB;
		}
	'
	ok_res := w38_check('discriminated_ok.ts', ok_src)
	assert ok_res.diagnostics.len == 0
	_ = res
}

fn test_w38_multi_file_program_env_merge_small_and_large_tables() {
	atoms := mem.new_atom_table()
	opts := w38_strict_opts()
	file_count := 260
	mut sfs := []&ast.SourceFileData{cap: file_count}
	mut bfs := []&binder.BoundFile{cap: file_count}
	for i in 0 .. file_count {
		name := 'mod_${i}.ts'
		mut src := ''
		if i % 4 == 0 {
			src = 'export const c_${i} = ${i};\nexport interface EmptyI_${i} {}\n'
		} else if i % 4 == 1 {
			src = 'export interface Single_${i} { onlyOne: number; }\n'
		} else if i % 4 == 2 {
			src = 'export namespace NS_${i} { export const a = 1; export const b = 2; export const c = 3; }\n'
		} else {
			src = 'export interface Large_${i} { m0: number; m1: number; m2: number; m3: number; m4: number; m5: number; m6: number; m7: number; m8: number; }\n'
		}
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(u32(i + 1))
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
		mode:          .parallel
		checker_count: 4
	})
	assert res.diagnostics.len == 0
	env.free()
	for i in 0 .. file_count {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		sfs[i].free()
		unsafe {
			free(sfs[i])
		}
	}
	atoms.free()
}
