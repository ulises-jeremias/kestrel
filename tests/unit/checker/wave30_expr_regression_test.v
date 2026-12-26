module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w30_check_mode(src string, mode checker.CheckExecutionMode) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf_ptr := &ast.SourceFileData{}
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'w30_test.ts'
		path:      'w30_test.ts'
	}, src, .ts, atoms, unsafe { nil })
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

fn test_wave30_deferred_alias_union_cycle_does_not_stack_overflow() {
	src := '
type SelfUnion<T> = SelfUnion<T> | { kind: string; val: T };
type CondCycle<T> = T extends number ? { n: T } : CondCycle<T> | { s: string };
type ExpandingLoop<T> = ExpandingLoop<{ wrapped: T }>;

declare const u: SelfUnion<number>;
declare const c: CondCycle<string>;
declare const e: ExpandingLoop<boolean>;

const a = u.kind;
const b = u.nonExistent;
const d = c.s;
const f = e.wrapped;
'
	r_fast := w30_check_mode(src, .fast)
	r_def := w30_check_mode(src, .parallel)
	assert r_fast.diagnostics.len >= 1
	assert r_def.diagnostics.len == r_fast.diagnostics.len
}

fn test_wave30_lazy_interface_heritage_cycle_and_intersection_props() {
	src := '
interface LoopA<T> extends LoopB<T> {}
interface LoopB<T> extends LoopA<T> {}

interface P1 { a: number; shared: string | number; }
interface P2 { b: string; shared: string; }
interface P3 { c: boolean; }
interface P4 { d: number; }
interface P5 { e: string; }
interface P6 { f: boolean; }
interface P7 { g: number; }
interface P8 { h: string; }
interface P9 { i: boolean; }
interface P10 { j: number; }

declare const cyc: LoopA<number>;
const x = cyc.missingProp;

declare const interSmall: P1 & P2 & P3;
const s1: number = interSmall.a;
const s2: string = interSmall.shared;

declare const interLarge: P1 & P2 & P3 & P4 & P5 & P6 & P7 & P8 & P9 & P10;
const l1: number = interLarge.a;
const l2: string = interLarge.h;
const l3: number = interLarge.j;
'
	r_fast := w30_check_mode(src, .fast)
	assert r_fast.diagnostics.len == 3
	mut codes := r_fast.diagnostics.map(it.code)
	codes.sort()
	assert codes == [u32(2310), u32(2310), u32(2339)]
}

fn test_wave30_recursive_interface_and_in_progress_props() {
	src := '
interface TreeNode {
	value: number;
	next?: TreeNode;
	label(): string;
}

function walk(n: TreeNode): string {
	const v: number = n.value;
	const lbl: string = n.label();
	if (n.next) {
		return n.next.label();
	}
	return lbl + v;
}
'
	r_fast := w30_check_mode(src, .fast)
	r_def := w30_check_mode(src, .parallel)
	assert r_fast.diagnostics.len == 0
	assert r_def.diagnostics.len == 0
}
