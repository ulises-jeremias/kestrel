module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w47_check_files(files map[string]string, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
	atoms := mem.new_atom_table()
	mut sf_ptrs := []&ast.SourceFileData{}
	mut bf_ptrs := []&binder.BoundFile{}
	mut fid_idx := u32(1)
	for name, src in files {
		kind := if name.ends_with('.tsx') { ast.ScriptKind.tsx } else { ast.ScriptKind.ts }
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, kind, atoms, unsafe { nil })
		mut sf_ptr := &ast.SourceFileData{}
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fid_idx)
		fid_idx++
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sf_ptrs << sf_ptr
		bf_ptrs << bf_ptr
	}
	mut env := checker.build_program_env(sf_ptrs, bf_ptrs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          mode
		checker_count: workers
	})
	env.free()
	for bf_ptr in bf_ptrs {
		bf_ptr.free()
		unsafe {
			free(bf_ptr)
		}
	}
	for sf_ptr in sf_ptrs {
		sf_ptr.free()
		unsafe {
			free(sf_ptr)
		}
	}
	atoms.free()
	return res
}

fn test_w47_structured_members_all_kinds_and_lazy_props() {
	src := '
interface FluentBase<T> {
	val: T;
	clone(): this;
}
interface FluentSub<T> extends FluentBase<T> {
	tag: string;
}
type Pair<A, B> = [A, B];
type ReadonlyPair = Readonly<Pair<number, string>>;
type Combined = { a: number } & { b: string };
type CommonUnion = { shared: boolean; x: number } | { shared: boolean; y: string };
type LazyBox<T> = { item: T; label: string };
type CondObj<T> = T extends number ? { n: T } : { s: T };

declare const sub: FluentSub<number>;
const c1: FluentSub<number> = sub.clone();
const v1: number = sub.val;
const t1: string = sub.tag;
declare const rp: ReadonlyPair;
const rlen: 2 = rp.length;
declare const comb: Combined;
const ca: number = comb.a;
const cb: string = comb.b;
declare const cu: CommonUnion;
const cs: boolean = cu.shared;
const lb: LazyBox<boolean> = { item: true, label: "ok" };
const li: boolean = lb.item;
declare const co: CondObj<number>;
const cn: number = co.n;
const badProp: number = sub.tag;
'
	res_s := w47_check_files({
		'members.ts': src
	}, .single_threaded, 1)
	res_f := w47_check_files({
		'members.ts': src
	}, .fast, 2)
	assert res_s.diagnostics.len == 1, 'expected 1 error, got ${res_s.diagnostics.map(it.message)}'
	assert res_f.diagnostics.len == 1, 'expected 1 error in fast mode, got ${res_f.diagnostics.map(it.message)}'
}

fn test_w47_relate_signatures_and_target_union_inference() {
	src := '
interface Animal { name: string }
interface Dog extends Animal { bark(): void }

function pick<T, U>(val: string | number | { box: T }, dflt: U): T | U {
	return dflt;
}
const p1 = pick({ box: true }, 123);
const okP1: boolean | number = p1;

type GenFn = <T extends Animal>(x: T) => T;
const fOk: GenFn = <U extends Animal>(y: U): U => y;
const fBad: GenFn = <U extends Dog>(y: U): U => y;

function overloaded(x: number): string;
function overloaded(x: string): number;
function overloaded(x: number | string): string | number {
	return x;
}
const ov1: string = overloaded(1);
const ov2: number = overloaded("a");
const ovBad: boolean = overloaded(1);
'
	res_s := w47_check_files({
		'sigs_infer.ts': src
	}, .single_threaded, 1)
	res_f := w47_check_files({
		'sigs_infer.ts': src
	}, .fast, 2)
	assert res_s.diagnostics.len == 2, 'expected 2 errors, got ${res_s.diagnostics.map(it.message)}'
	assert res_f.diagnostics.len == 2, 'expected 2 errors in fast mode, got ${res_f.diagnostics.map(it.message)}'
}
