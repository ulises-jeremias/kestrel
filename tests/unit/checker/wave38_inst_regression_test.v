module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W38TestFile {
	name string
	src  string
}

fn w38_check_files(files []W38TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
		mode:          mode
		checker_count: workers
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
	unsafe {
		bfs.free()
		sfs.free()
	}
	atoms.free()
	return res
}

fn test_w38_diamond_base_interfaces_and_ts2310_cycles() {
	mut lines := []string{}
	lines << 'interface I0 { i0: string }'
	for k in 1 .. 41 {
		prev := k - 1
		lines << 'interface A${k} extends I${prev} { a${k}: string }'
		lines << 'interface B${k} extends I${prev} { b${k}: string }'
		lines << 'interface I${k} extends A${k}, B${k} {}'
	}
	lines << 'declare const viaInterfaces: I40;'
	lines << 'const okI0: string = viaInterfaces.i0;'
	lines << 'interface J0 { j0: string }'
	for k in 1 .. 41 {
		prev := k - 1
		lines << 'interface C${k} extends J${prev} { c${k}: string }'
		lines << 'interface D${k} extends J${prev} { d${k}: string }'
		lines << 'interface J${k} extends Both${k} {}'
		lines << 'type Both${k} = C${k} & D${k};'
	}
	lines << 'declare const viaIntersections: J40;'
	lines << 'const okJ0: string = viaIntersections.j0;'
	lines << 'interface Leaf { leaf: string }'
	lines << 'interface Left extends Leaf {}'
	lines << 'interface Right extends Leaf {}'
	lines << 'interface Shared extends Left, Right {}'
	lines << 'interface Cycle1 extends Shared, Cycle2 {}'
	lines << 'interface Cycle2 extends Left, Cycle1 {}'
	lines << 'interface Self extends Shared, Self {}'
	lines << 'interface DefaultBase<T = DefaultDerived> extends Shared { next?: T }'
	lines << 'interface DefaultDerived extends DefaultBase {}'
	src := lines.join('\n')
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		target:             .es2022
		strict_null_checks: .ts_true
	}
	res_def := w38_check_files([W38TestFile{ name: 'diamond.ts', src: src }], opts, .parallel,
		2)
	mut ts2310_msgs := []string{}
	for d in res_def.diagnostics {
		assert d.code == 2310, 'unexpected diagnostic TS${d.code}: ${d.message}'
		ts2310_msgs << d.message
	}
	assert ts2310_msgs.len == 3
	assert "Type 'Cycle1' recursively references itself as a base type." in ts2310_msgs
	assert "Type 'Cycle2' recursively references itself as a base type." in ts2310_msgs
	assert "Type 'Self' recursively references itself as a base type." in ts2310_msgs

	res_fast := w38_check_files([W38TestFile{ name: 'diamond.ts', src: src }], opts, .fast,
		2)
	assert res_fast.diagnostics.len == 3
}

fn test_w38_fast_path_union_and_generic_ref_instantiation() {
	src := '
type MyPick<T, K extends keyof T> = { [P in K]: T[P] };
interface Box<T> { value: T | undefined }
interface Pair<A, B> { first: A; second: B | null }
interface Builder<C> {
	ctx: C;
	step<T extends keyof C>(k: T): Builder<MyPick<C, T>>;
	get(): Box<C>;
}
declare function makeBuilder<C>(c: C): Builder<C>;
const b = makeBuilder({ a: 1, b: "ok" }).step("b").get();
const s: string | undefined = b.value ? b.value.b : undefined;
declare const p: Pair<number, string>;
const n: number = p.first;
const m: string | null = p.second;
const bad: number = p.second;
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		target:             .es2022
		strict_null_checks: .ts_true
	}
	res_def := w38_check_files([W38TestFile{ name: 'inst.ts', src: src }], opts, .parallel,
		2)
	assert res_def.diagnostics.len == 1
	assert res_def.diagnostics[0].code == 2322

	res_fast := w38_check_files([W38TestFile{ name: 'inst.ts', src: src }], opts, .fast,
		2)
	assert res_fast.diagnostics.len == 1
	assert res_fast.diagnostics[0].code == 2322
}
