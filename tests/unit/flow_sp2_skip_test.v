module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn flow_sp2_check_src(name string, src string, opts tsmod.CompilerOptions) checker.CheckResult {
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

fn flow_sp2_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		target:             .es2022
		module:             .commonjs
	}
}

fn test_sp2_generic_union_type_predicate_no_spurious_intersection() {
	src := '
interface AnyRouter {
	_def: { router: true };
}
function isRouter(v: unknown): v is AnyRouter {
	return true;
}
export function resolveRouter<TRouter extends AnyRouter>(
	mod: TRouter | { [key: string]: TRouter }
): TRouter {
	if (isRouter(mod)) {
		return mod;
	}
	const rec: { [key: string]: TRouter } = mod;
	return rec["a"];
}

type MyRecord<K extends string, V> = { [P in K]: V };
interface Tagged {
	tag: string;
}
function isTagged(v: unknown): v is Tagged {
	return true;
}
export function pickGeneric<T extends Tagged>(x: T | MyRecord<string, T>): T {
	if (isTagged(x)) {
		const out: T = x;
		return out;
	}
	return x["k"];
}
type AnyRoot = { ctx: any };
type AnyFn = ((...args: any[]) => unknown) & { [k: string]: unknown };
function isFunction(fn: unknown): fn is AnyFn {
	return typeof fn === "function";
}
export function callIfFn<TRoot extends AnyRoot>(
	ctxOrCallback: TRoot["ctx"] | (() => TRoot["ctx"])
): TRoot["ctx"] {
	return isFunction(ctxOrCallback) ? ctxOrCallback() : ctxOrCallback;
}
'
	res := flow_sp2_check_src('sp2_generic_union.ts', src, flow_sp2_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_sp2_directly_related_wins_over_instantiable_fallback() {
	src := '
declare function String(v: unknown): string;
interface Tag {
	tag: string;
}
interface WithTag extends Tag {
	value: number;
}
function isTag(v: unknown): v is Tag {
	return true;
}
function isWithTag(v: unknown): v is WithTag {
	return true;
}
export function preferConcrete<T extends object>(x: T | WithTag): Tag {
	if (isTag(x)) {
		const w: WithTag = x;
		return w;
	}
	const t: T = x;
	return { tag: String(t) };
}
export function intersectInstantiableWhenNoDirectMatch<T extends object>(x: T | number): WithTag {
	if (isWithTag(x)) {
		const t: T = x;
		const v: number = x.value;
		return { tag: String(t), value: v };
	}
	return { tag: "", value: 0 };
}
export function subtractStringLiteral(r: "done" | { hitTargetDescription: string }): string {
	if (r !== "done") {
		return r.hitTargetDescription;
	}
	return r;
}
'
	res := flow_sp2_check_src('sp2_instantiable_and_eq.ts', src, flow_sp2_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}

fn test_sp2_long_antecedent_skip_mid_and_huge_labels_sound() {
	mut b := []string{}
	b << 'export function longSwitch(kind: number, x: string | number, flag: boolean): number {'
	b << '  let other = 0;'
	b << '  let out = 0;'
	b << '  switch (kind) {'
	for i in 0 .. 70 {
		b << '    case ${i}:'
		// >12 unrelated statements so skip_flow_antecedent walks deeper than the old cap of 12
		for j in 0 .. 14 {
			b << '      other += ${j};'
		}
		if i == 55 {
			b << '      x = "assigned";'
		}
		b << '      break;'
	}
	b << '    default:'
	b << '      break;'
	b << '  }'
	b << '  const inner = (): number => {'
	b << '    if (flag) {'
	b << '      return other;'
	b << '    }'
	b << '    return 1;'
	b << '  };'
	b << '  out += inner();'
	b << '  const bad: number = x;'
	b << '  return out + bad;'
	b << '}'
	b << 'export function defAssignLong(kind: number): number {'
	b << '  let late: string;'
	b << '  let pad = 0;'
	b << '  switch (kind) {'
	for i in 0 .. 14 {
		b << '    case ${i}:'
		for j in 0 .. 14 {
			b << '      pad += ${j};'
		}
		if i != 13 {
			b << '      late = "ok";'
		}
		b << '      break;'
	}
	b << '    default:'
	b << '      late = "def";'
	b << '      break;'
	b << '  }'
	b << '  return late.length + pad;'
	b << '}'
	src := b.join('\n')
	res := flow_sp2_check_src('sp2_long_skip.ts', src, flow_sp2_strict_opts())
	// case 55 assigns string to x (TS2322 on `bad: number = x`), and case 13 leaves `late` unassigned (TS2454)
	assert res.diagnostics.len == 2, 'expected exactly 2 diagnostics (TS2322 + TS2454), got: ${res.diagnostics}'
	mut has_2322 := false
	mut has_2454 := false
	for d in res.diagnostics {
		if d.code == 2322 {
			has_2322 = true
		} else if d.code == 2454 {
			has_2454 = true
		}
	}
	assert has_2322, 'expected TS2322 from case 55 assignment across >12 skipped nodes, got: ${res.diagnostics}'
	assert has_2454, 'expected TS2454 from case 13 missing assignment across >12 skipped nodes, got: ${res.diagnostics}'
}

fn test_sp2_array_is_array_mutual_record_union() {
	src := '
interface RecordObj {
	[k: string]: any;
}
interface Array<T> {
	length: number;
	[n: number]: T;
}
declare const Array: { isArray(arg: any): arg is any[] };
export function checksArrayOrObject(obj: RecordObj | RecordObj[]): number {
	if (Array.isArray(obj)) {
		const arr: RecordObj[] = obj;
		return arr.length;
	}
	const rec: RecordObj = obj;
	return rec["x"] ? 1 : 0;
}
'
	res := flow_sp2_check_src('sp2_array_obj.ts', src, flow_sp2_strict_opts())
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
