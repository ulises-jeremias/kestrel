module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P19cFileSpec {
	name string
	src  string
}

struct P19cDiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn p19c_check_files(files []P19cFileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(idx + 1)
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
		mode:                  mode
		checker_count:         workers
		has_explicit_checkers: true
	})
	env.free()
	for bf_ptr in bfs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sfs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn p19c_diag_sigs(res checker.CheckResult) []P19cDiagSig {
	mut out := []P19cDiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P19cDiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn p19c_assert_parity(files []P19cFileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := p19c_check_files(files, opts, .single_threaded, 1)
	res_fast := p19c_check_files(files, opts, .fast, 4)
	st_sigs := p19c_diag_sigs(res_st)
	fast_sigs := p19c_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn p19c_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		no_lib:                .ts_true
		target:                .es2022
		module:                .esnext
	}
}

fn p19c_prelude() string {
	return '
interface String { length: number; toUpperCase(): string; }
interface Number { toFixed(d?: number): string; }
interface Boolean {}
interface Object {}
interface Error {}
declare const Error: { new(msg?: string): Error };
interface Array<T> { length: number; push(v: T): number; [n: number]: T; }
interface RegExp {}
interface Function {}
interface IArguments {}
'
}

fn test_p19c_alias_filtering_and_duplicate_aliases_and_overflow() {
	mut b := []string{}
	b << p19c_prelude()
	b << 'interface Foo { tag: "foo"; f: number; }'
	b << 'interface Bar { tag: "bar"; b: string; }'
	b << 'function isFoo(v: Foo | Bar): v is Foo { return v.tag === "foo"; }'
	b << 'function helper(v: number): number { return v + 1; }'
	// Emit > 40 narrowable const aliases so FlowAliasTable overflows inline [32] into heap
	b << 'export function manyAliases(x: string | number | null, y: Foo | Bar, k: number): number {'
	b << '  const sum0 = k + 1;'
	b << '  const neg0 = -k;'
	b << '  const lt0 = k < 10;'
	b << '  const bit0 = k | 3;'
	b << '  const fb0 = x ?? "fallback";'
	mut acc_terms := []string{}
	for i in 0 .. 40 {
		b << '  const a${i} = k === ${i};'
		b << '  const c${i} = helper(k + ${i});'
		acc_terms << '(a${i} ? c${i} : 0)'
	}
	b << '  const isStr = typeof x === "string";'
	b << '  const isNotNull = !(x === null);'
	b << '  const chained = isStr && isNotNull;'
	b << '  const fooGuard = isFoo(y);'
	b << '  if (chained) {'
	b << '    const s: string = x;'
	b << '    if (fooGuard) {'
	b << '      return s.length + y.f + sum0 + neg0 + (lt0 ? 1 : 0) + bit0 + (fb0 ? 1 : 0);'
	b << '    }'
	b << '    return s.length + y.b.length;'
	b << '  }'
	b << '  return ${acc_terms[0]} + ${acc_terms[1]};'
	b << '}'
	// Duplicate alias name across 5 functions (tests > 3 duplicate fallback)
	for fi in 0 .. 5 {
		b << 'export function dupFn${fi}(x: string | number | null): number {'
		b << '  const ok = typeof x === "string";'
		b << '  if (ok) { return x.length + ${fi}; }'
		b << '  return x === null ? 0 : x;'
		b << '}'
	}
	// Non-narrowable const alias must NOT narrow x
	b << 'export function nonNarrowableAlias(x: string | null, k: number): number {'
	b << '  const sumAlias = k + 1;'
	b << '  const negAlias = -k;'
	b << '  if (sumAlias && negAlias) {'
	b << '    const bad: string = x;'
	b << '    return bad.length;'
	b << '  }'
	b << '  return 0;'
	b << '}'
	res := p19c_assert_parity([P19cFileSpec{
		name: 'p19c_aliases.ts'
		src:  b.join('\n')
	}], p19c_strict_opts())
	assert res.diagnostics.len == 1, 'expected exactly 1 TS2322 on nonNarrowableAlias, got: ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322, 'expected TS2322, got: ${res.diagnostics}'
}

fn test_p19c_opaque_cond_assign_call_and_closure_skips() {
	mut b := []string{}
	b << p19c_prelude()
	b << 'function assertStr(v: unknown): asserts v is string {'
	b << '  if (typeof v !== "string") { throw new Error("not str"); }'
	b << '}'
	b << 'function fail(): never { throw new Error("fail"); }'
	b << 'function touch(n: number): number { return n + 1; }'
	b << 'declare function getOpt(): string | null;'
	b << 'export function opaqueAndClosures(x: string | number | null, flag: boolean, arr: number[]): number {'
	b << '  let other = 0;'
	b << '  let s: string | null = null;'
	b << '  if ((s = getOpt()) && s.length > 0) {'
	b << '    const okS: string = s;'
	b << '    other += okS.length;'
	b << '  }'
	b << '  if ((touch(1), typeof x === "string")) {'
	b << '    const readX = () => {'
	b << '      let pad = 0;'
	// Opaque ternary + safe call + array mutations inside closure before reading outer narrowed x
	b << '      if (flag ? (other > 0) : (arr.length > 0)) { pad += touch(2); }'
	b << '      arr.push(1);'
	b << '      arr.push(2);'
	b << '      if (other > 5) { pad += 3; }'
	b << '      return x.length + pad;'
	b << '    };'
	b << '    return readX();'
	b << '  }'
	b << '  const u: unknown = x;'
	b << '  assertStr(u);'
	b << '  if (flag && u === "stop") { fail(); }'
	b << '  const checkObj = { k: 1 };'
	b << '  checkObj.k = 2;'
	b << '  return u.length + checkObj.k;'
	b << '}'
	// Large switch (> 64 antecedents) triggering resolve_flow_label_huge + skip_flow_antecedent
	b << 'export function hugeSwitchWithAssignAndNever(kind: number, x: string | number, arr: number[]): number {'
	b << '  let pad = 0;'
	b << '  if (typeof x === "string") {'
	b << '    switch (kind) {'
	for i in 0 .. 70 {
		b << '      case ${i}:'
		b << '        arr.push(${i});'
		b << '        pad += touch(${i});'
		if i == 33 {
			b << '        fail();'
		} else if i == 60 {
			b << '        x = 99;'
		}
		b << '        break;'
	}
	b << '      default:'
	b << '        break;'
	b << '    }'
	b << '    const bad: string = x;'
	b << '    return bad.length + pad;'
	b << '  }'
	b << '  return x;'
	b << '}'
	res := p19c_assert_parity([P19cFileSpec{
		name: 'p19c_walk.ts'
		src:  b.join('\n')
	}], p19c_strict_opts())
	assert res.diagnostics.len == 1, 'expected exactly 1 TS2322 from case 60 assignment, got: ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322, 'expected TS2322, got: ${res.diagnostics}'
}

fn test_p19c_alias_exact_overflow_above_256() {
	mut b := []string{}
	b << p19c_prelude()
	b << 'function check(n: number): boolean { return n > 0; }'
	b << 'export function over256Aliases(x: string | number | null, k: number): number {'
	for i in 0 .. 265 {
		b << '  const al${i} = check(k + ${i});'
	}
	b << '  const isStr = typeof x === "string";'
	b << '  if (isStr && al0 && al264) {'
	b << '    return x.length;'
	b << '  }'
	b << '  return x === null ? 0 : (typeof x === "string" ? x.length : x);'
	b << '}'
	res := p19c_assert_parity([P19cFileSpec{
		name: 'p19c_over256.ts'
		src:  b.join('\n')
	}], p19c_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_p19c_over_4096_symbols_const_alias_fallback() {
	mut b := []string{}
	b << p19c_prelude()
	b << 'interface Node { id: string; }'
	// Emit > 4100 symbols so build_tight_cond_alias_bloom takes the n_syms > 4096 fallback
	b << 'interface Big {'
	for i in 0 .. 4120 {
		b << '  f${i}: number;'
	}
	b << '}'
	b << 'export function hugeFileAlias(x: Node | null, big: Big): string {'
	b << '  const ok = x && x.id.length > 0;'
	b << '  if (!ok) { return ""; }'
	b << '  return x.id + (big.f0 ? "" : "");'
	b << '}'
	res := p19c_assert_parity([P19cFileSpec{
		name: 'p19c_over4096.ts'
		src:  b.join('\n')
	}], p19c_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

