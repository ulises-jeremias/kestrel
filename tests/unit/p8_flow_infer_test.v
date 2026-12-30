module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P8FileSpec {
	name string
	src  string
}

struct P8DiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

fn p8_check_files(files []P8FileSpec, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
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

fn p8_diag_sigs(res checker.CheckResult) []P8DiagSig {
	mut out := []P8DiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P8DiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	return out
}

fn p8_assert_parity(files []P8FileSpec, opts tsmod.CompilerOptions) checker.CheckResult {
	res_st := p8_check_files(files, opts, .single_threaded, 1)
	res_fast := p8_check_files(files, opts, .fast, 4)
	st_sigs := p8_diag_sigs(res_st)
	fast_sigs := p8_diag_sigs(res_fast)
	assert st_sigs == fast_sigs, 'single_threaded vs fast mismatch:\nst=${st_sigs}\nfast=${fast_sigs}'
	return res_st
}

fn p8_strict_opts() tsmod.CompilerOptions {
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

fn test_tight_cond_alias_bloom_and_flow_skip_soundness() {
	mut b := []string{}
	b << 'interface String { length: number; }'
	b << 'interface Foo { tag: "foo"; fooVal: number; }'
	b << 'interface Bar { tag: "bar"; barVal: string; }'
	b << 'interface Props {'
	for i in 0 .. 32 {
		b << '  p${i}: number;'
	}
	b << '}'
	b << 'function isFoo(v: Foo | Bar): v is Foo { return v.tag === "foo"; }'
	b << 'export function checkAliases(props: Props, x: string | number | null, y: Foo | Bar, z: string | null, k: number): number {'
	// Saturate binder flow_alias_bloom with destructured binding elements and non-alias consts
	b << '  const { p0, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, p13, p14, p15 } = props;'
	for i in 0 .. 20 {
		b << '  const c${i} = ${i};'
		b << '  const fn${i} = (n: number) => n + c${i};'
		b << '  const obj${i} = { v: c${i} };'
	}
	b << '  let acc = p0 + p1 + p2 + p3 + p4 + p5 + p6 + p7 + p8 + p9 + p10 + p11 + p12 + p13 + p14 + p15;'
	b << '  acc += fn0(1) + obj0.v;'
	// Real const condition aliases (binary, prefix, call, parenthesized)
	b << '  const isStr = typeof x === "string";'
	b << '  const isNotNull = x !== null;'
	b << '  const isFooVal = isFoo(y);'
	b << '  const zOk = (z !== null);'
	b << '  const notStr = !isStr;'
	// Type-annotated const must NOT narrow as an alias
	b << '  const typedFlag: boolean = typeof z === "string";'
	b << '  if (isStr) { acc += x.length; }'
	b << '  if (isNotNull && notStr) { acc += x + 1; }'
	b << '  if (isFooVal) { acc += y.fooVal; }'
	b << '  if (zOk) { acc += z.length; }'
	b << '  if (typedFlag) { acc += z.length; }'
	// Trigger ensure_flow_skip_index (>= 32 flow nodes and enough lookups)
	b << '  switch (k) {'
	for i in 0 .. 24 {
		b << '    case ${i}: acc += p${i % 16} + c${i % 20}; break;'
	}
	b << '  }'
	b << '  return acc;'
	b << '}'
	res := p8_assert_parity([P8FileSpec{ name: 'flow_alias.ts', src: b.join('\n') }], p8_strict_opts())
	codes := res.diagnostics.map(it.code)
	assert codes == [u32(18047)], 'expected single TS18047 on typedFlag z.length, got ${res.diagnostics}'
}

fn test_flow_target_symbol_value_vs_type_shadow_and_closure() {
	files := [
		P8FileSpec{
			name: 'a.ts'
			src:  '
export interface Box { val: string; }
export function makeVal(b: Box | null): string {
  if (b === null) return "";
  return b.val;
}
'
		},
		P8FileSpec{
			name: 'b.ts'
			src:  '
import { Box, makeVal } from "./a";
interface String { length: number; toUpperCase(): string; }
export function run(x: string | null, b: Box | null): string {
  type x = number;
  const local: x = 42;
  if (x === null) return "";
  void local;
  const read = () => x.toUpperCase();
  return read() + makeVal(b) + x.length;
}
'
		},
		P8FileSpec{
			name: 'c.ts'
			src:  '
interface String { length: number; }
export function multiBranch(v: string | number | null, flag: boolean): number {
  let out = 0;
  if (v === null) return 0;
  const isS = typeof v === "string";
  if (flag && isS) {
    out += v.length;
  } else if (flag && !isS) {
    out += v + 1;
  }
  return out;
}
'
		},
	]
	res := p8_assert_parity(files, p8_strict_opts())
	assert res.diagnostics.len == 0, 'expected 0 diagnostics, got ${res.diagnostics}'
}

fn test_infer_from_signature_tp_var_bits_and_outer_generics() {
	src := '
interface String { length: number; }
interface Box<T> { value: T; }
declare function accept<T>(fn: <U>(x: U) => U, v: T): T;
declare function concreteTarget<T>(fn: (a: string, b: number) => boolean, v: T): T;
declare function outerCtx<U>(u: U): <T>(fn: (x: U) => T, a: U) => T;
declare function idPoly<A>(a: A): A;
declare function pairConcrete(a: string, b: number): boolean;

const r1: number = accept(idPoly, 42);
const r2: string = accept(idPoly, "ok");
const r3: number = concreteTarget(pairConcrete, 7);
const r4: string = concreteTarget(pairConcrete, "hi");
const r5: number = outerCtx("hello")((s) => s.length, "world");
const r6: string = outerCtx("hello")((s) => s.length, "world");

// Generic signature with own type param constrained by outer T must still infer T
declare function withConstrainedSig<T>(fn: <U extends T>(x: U) => U): T;
declare function strIdentity<V extends string>(x: V): V;
const r7: string = withConstrainedSig(strIdentity);

// Negative: concrete signature with wrong return should still report TS2322 on r6
void r1; void r2; void r3; void r4; void r5; void r6; void r7;
'
	res := p8_assert_parity([P8FileSpec{ name: 'infer_sig.ts', src: src }], p8_strict_opts())
	assert res.diagnostics.len == 2, 'expected TS2322 on r6 and s.length, got ${res.diagnostics}'
	assert res.diagnostics.all(it.code == u32(2322) && it.message == "Type 'number' is not assignable to type 'string'."), 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_infer_from_signature_concrete_cache_does_not_poison_outer_tp() {
	src := '
interface String { length: number; }
function makeOuter<U>(u: U) {
  function apply<T>(fn: (x: U) => T): T {
    return fn(u);
  }
  const n: number = apply((x) => {
    const check: U = x;
    void check;
    return 1;
  });
  const bad: string = apply((x) => {
    const check: U = x;
    void check;
    return 1;
  });
  void n;
  void bad;
}
declare function runConcrete<T>(fn: (a: string) => boolean, t: T): T;
const c1: string = runConcrete((a) => a.length > 0, "x");
const c2: number = runConcrete((a) => a.length > 0, 1);
void c1; void c2;
'
	res := p8_assert_parity([P8FileSpec{ name: 'infer_outer_tp.ts', src: src }], p8_strict_opts())
	assert res.diagnostics.len == 2, 'expected TS2322 on bad and return 1, got ${res.diagnostics}'
	assert res.diagnostics.all(it.code == u32(2322) && it.message.contains("is not assignable to type 'string'")), 'unexpected diagnostics: ${res.diagnostics}'
}
