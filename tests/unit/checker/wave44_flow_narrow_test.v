module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w44_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn w44_check(name string, src string) checker.CheckResult {
	atoms := mem.new_atom_table()
	opts := w44_strict_opts()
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

fn w44_has_code(res checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn test_w44_iterative_closure_capture_narrowing_and_reassignment() {
	src := '
declare function takeNum(n: number): number;
function ok(x: number | null): number {
	if (x === null) return 0;
	const a = 1;
	const b = 2;
	const c = 3;
	const f = () => {
		const d = a + b + c;
		return d + takeNum(x);
	};
	return f();
}
function bad(y: number | null): () => number {
	if (y !== null) {
		const f = () => takeNum(y);
		y = null;
		return f;
	}
	return () => 0;
}
'
	res := w44_check('w44_closure.ts', src)
	// `ok` must have 0 errors; `bad` must report TS2345 on `y` inside closure because y is reassigned later
	assert w44_has_code(res, 2345)
	bad_off := src.index('function bad') or { 0 }
	for d in res.diagnostics {
		// Ensure `ok` did not falsely error on `x` or `d`
		assert int(d.start) > bad_off
	}
}

fn test_w44_flow_call_skip_vs_assert_and_never_and_post_if_memo() {
	src := '
declare function noop(v: unknown): void;
declare function failNever(): never;
declare function assertNum(v: unknown): asserts v is number;

function f(x: string | number | null, cond: boolean): number {
	if (cond) {
		noop(1);
	} else {
		noop(2);
	}
	if (typeof x !== "number") {
		failNever();
	}
	noop(x);
	const a = x + 1;
	const b = x + 2;
	return a + b;
}

function g(y: unknown): number {
	noop("warm");
	assertNum(y);
	noop(y);
	return y + 1;
}
'
	res := w44_check('w44_calls.ts', src)
	assert res.diagnostics.len == 0
}

fn test_w44_discriminant_nodisc_intersection_narrowing() {
	src := '
interface Base {
	id: string;
	label: string;
	selected: boolean;
	version: number;
}
type Rect = Base & { kind: "rect"; width: number };
type TextEl = Base & { kind: "text"; text: string };
type El = Rect | TextEl;

function handle(el: El, other: Base & { kind: "rect"; width: number }, useOther: boolean): number {
	const r: El = useOther ? other : el;
	if (r.kind === "rect") {
		return r.width + el.version;
	}
	return r.text.length;
}
'
	res := w44_check('w44_disc.ts', src)
	assert res.diagnostics.len == 0
}

fn test_w44_destructured_sibling_and_unrelated_assign_skip() {
	src := '
type Pair = ["a", number] | ["b", string];
function testPair(p: Pair): number {
	const [tag, val] = p;
	const u1 = 1;
	const u2 = 2;
	if (tag === "a") {
		return val + u1 + u2;
	}
	return val.length;
}
'
	res := w44_check('w44_destr.ts', src)
	assert res.diagnostics.len == 0
}
