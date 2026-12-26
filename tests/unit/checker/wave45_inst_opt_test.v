module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W45TestFile {
	name string
	src  string
}

fn w45_check_files(files []W45TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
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
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				''
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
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
	atoms.free()
	return res
}

fn test_wave45_lazy_shell_tp_bits_and_union_disjoint_inst_parity() {
	files := [
		W45TestFile{
			name: 'schema.ts'
			src:  '
export type Wrap<T> = T extends string ? { tag: T } : { val: T };
export type Maybe<T> = T | undefined;
export interface Builder<Ctx, Out> {
	run(x: Ctx): Out;
	map<Next>(fn: (o: Out) => Next): Builder<Ctx, Next>;
	wrap(v: Maybe<Ctx>): Wrap<Out>;
}
export function makeBuilder<Ctx>(init: Ctx): Builder<Ctx, Ctx> {
	return null as unknown as Builder<Ctx, Ctx>;
}
'
		},
		W45TestFile{
			name: 'use1.ts'
			src:  '
import { makeBuilder, type Maybe, type Wrap } from "./schema";
export function buildUser<K extends string>(key: K): Maybe<number> {
	const b = makeBuilder({ id: 1 }).map((ctx) => ctx.id + 1);
	const r: number = b.run({ id: 2 });
	const w: Wrap<number> = b.wrap(undefined);
	return r + w.val;
}
export const badNum: Wrap<string> = { tag: 123 };
'
		},
		W45TestFile{
			name: 'use2.ts'
			src:  '
import { buildUser } from "./use1";
export const x: number | undefined = buildUser("ok");
export const y: string = buildUser("bad");
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:                 .ts_true
		strict_null_checks:     .ts_true
		no_implicit_any:        .ts_true
		skip_lib_check:         .ts_true
		skip_default_lib_check: .ts_true
	}
	r_single := w45_check_files(files, opts, .single_threaded, 1)
	r_par := w45_check_files(files, opts, .parallel, 4)
	r_fast := w45_check_files(files, opts, .fast, 4)
	assert r_single.diagnostics.len == 2
	assert r_single.diagnostics[0].code == 2322
	assert r_single.diagnostics[1].code == 2322
	assert r_par.diagnostics.len == r_single.diagnostics.len
	assert r_fast.diagnostics.len == r_single.diagnostics.len
	for i in 0 .. r_single.diagnostics.len {
		assert r_par.diagnostics[i].code == r_single.diagnostics[i].code
		assert r_fast.diagnostics[i].code == r_single.diagnostics[i].code
	}
}

fn test_wave45_resolve_member_symbol_cached_ns_qualified_parity() {
	files := [
		W45TestFile{
			name: 'ns.ts'
			src:  '
export namespace Outer {
	export namespace Inner {
		export interface Item<T> {
			value: T;
		}
		export function create<T>(v: T): Item<T> {
			return { value: v };
		}
	}
}
'
		},
		W45TestFile{
			name: 'c1.ts'
			src:  '
import { Outer } from "./ns";
export const a: Outer.Inner.Item<number> = Outer.Inner.create(10);
export const b: Outer.Inner.Item<string> = Outer.Inner.create("hi");
'
		},
		W45TestFile{
			name: 'c2.ts'
			src:  '
import { Outer } from "./ns";
export const c: Outer.Inner.Item<number> = Outer.Inner.create("bad");
export const d: Outer.Inner.Item<boolean> = Outer.Inner.create(true);
'
		},
	]
	opts := tsmod.CompilerOptions{
		strict:                 .ts_true
		strict_null_checks:     .ts_true
		no_implicit_any:        .ts_true
		skip_lib_check:         .ts_true
		skip_default_lib_check: .ts_true
	}
	r_single := w45_check_files(files, opts, .single_threaded, 1)
	r_fast := w45_check_files(files, opts, .fast, 4)
	assert r_single.diagnostics.len == 1
	assert r_single.diagnostics[0].code == 2345 || r_single.diagnostics[0].code == 2322
	assert r_fast.diagnostics.len == r_single.diagnostics.len
	assert r_fast.diagnostics[0].code == r_single.diagnostics[0].code
}
