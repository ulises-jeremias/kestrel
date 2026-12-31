module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn p16c_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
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

fn p16c_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		target:             .es2022
		module:             .commonjs
	}
}

fn test_p16c_flattened_dispatch_edge_cases() {
	src := '
function assertStr(v: unknown): asserts v is string {
	if (typeof v !== "string") {
		throw new Error("not string");
	}
}
function fail(): never {
	throw new Error("boom");
}
type Event =
	| { kind: "a"; a: string }
	| { kind: "b"; b: number }
	| { kind: "c"; c: boolean };

export function condAndShared(x: string | number | null | undefined, flag: boolean): string {
	// flow_non_nullish (??)
	const nn: string | number = x ?? "fallback";
	let y: string | number | null = x ?? null;
	// flow_assignment (??= and ||=)
	y ??= 0;
	y ||= "empty";
	// Shared flow_condition referenced on nested branches
	if (typeof nn === "string") {
		if (flag) {
			return nn.toUpperCase();
		} else {
			return nn.toLowerCase();
		}
	}
	// Closure capture across flow_start (non-reassigned vs reassigned)
	const fixed = () => nn.toFixed(2);
	let mutVar: string | number = "hi";
	const readMut = () => mutVar;
	mutVar = 42;
	const _u: string | number = readMut();
	if (flag) {
		return fixed();
	}
	// flow_call assertion + never call
	const u: unknown = y;
	assertStr(u);
	if (u === "bad") {
		fail();
	}
	return u.trim();
}

export function switchAndFallthrough(ev: Event, flag: boolean): string {
	switch (ev.kind) {
		case "a":
			if (flag) {
				return ev.a;
			}
			return ev.a + "!";
		case "b":
		case "c":
			if ("b" in ev) {
				return ev.b.toFixed(0);
			}
			return ev.c ? "yes" : "no";
	}
}

export function switchTrueAndLoops(x: string | number | null, items: number[]): number {
	let acc = 0;
	if (typeof x === "string") {
		for (const item of items) {
			acc += item + x.length;
		}
		return acc;
	}
	let v: string | number | null = x;
	switch (true) {
		case v === null:
			return 0;
		case typeof v === "number":
			return v;
		default:
			return v.length;
	}
}

export function deepLinearChain(x: string | number | boolean | null): string {
	let s = "";
	if (x === null) return "null";
	if (typeof x === "boolean") return x ? "t" : "f";
	if (typeof x === "number") return x.toFixed(0);
	const arr: number[] = [];
	arr.push(1);
	if (x === "a") s = "A";
	else if (x === "b") s = "B";
	else if (x === "c") s = "C";
	else if (x === "d") s = "D";
	else s = x;
	return s;
}
'
	res := p16c_check_src('p16c_flatten.ts', src, p16c_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_p16c_long_array_mutation_and_condition_chain() {
	mut b := []string{}
	b << 'export function longChain(x: string | number, arr: number[]): number {'
	b << '  if (typeof x === "string") {'
	for i in 0 .. 270 {
		if i % 3 == 0 {
			b << '    arr.push(${i});'
		} else {
			b << '    if (x === "k${i}") return ${i};'
		}
	}
	b << '    return x.length;'
	b << '  }'
	b << '  return x;'
	b << '}'
	res := p16c_check_src('p16c_long_chain.ts', b.join('\n'), p16c_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
