module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W43TestFile {
	name string
	src  string
}

fn w43_check_files(files []W43TestFile, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_wave43_res_sym_l2_overflow_and_qualified_names() {
	mut opts := tsmod.CompilerOptions{}
	opts.strict = .ts_true
	opts.no_emit = .ts_true
	opts.skip_lib_check = .ts_true

	dts_src := '
export declare namespace NS {
	export interface Item<T> {
		value: T;
		tag: string;
	}
	export type Wrap<T> = { nested: Item<T> };
}
export declare const nsHelper: <T>(x: T) => NS.Wrap<T>;
'
	// Generate >2200 local identifier references so res_sym_l1 (2048 slots) overflows into ResSymL2.
	mut big_lines := []string{cap: 500}
	big_lines << 'import { NS, nsHelper } from "./lib_ns";'
	for i in 0 .. 240 {
		big_lines << 'const l${i} = ${i};'
	}
	for i in 0 .. 240 {
		big_lines << 'const r${i} = l${i} + l${(i + 1) % 240} + l${(i + 2) % 240};'
	}
	big_lines << 'export const wOk: NS.Wrap<number> = nsHelper(r0);'
	big_lines << 'export const wErr: NS.Wrap<string> = nsHelper(r0);'

	files := [
		W43TestFile{
			name: 'lib_ns.d.ts'
			src:  dts_src
		},
		W43TestFile{
			name: 'main.ts'
			src:  big_lines.join('\n')
		},
	]

	r1 := w43_check_files(files, opts, .single_threaded, 1)
	r4 := w43_check_files(files, opts, .fast, 4)
	assert r1.diagnostics.len == 1
	assert r4.diagnostics.len == 1
	assert r1.diagnostics[0].code == 2322
	assert r4.diagnostics[0].code == 2322
}

fn test_wave43_outlined_instantiation_workers_and_props_only() {
	mut opts := tsmod.CompilerOptions{}
	opts.strict = .ts_true
	opts.no_emit = .ts_true

	shared_src := '
export interface PropBox<A, B, C> {
	a: A;
	b: B;
	c: C;
	pair: `\${string & A}:\${number & B}`;
	call(x: A): C;
}
export interface SmallProps<T> {
	x: T;
	y: T;
}
export interface ManyProps<T> {
	p0: T; p1: T; p2: T; p3: T; p4: T; p5: T;
	p6: T; p7: T; p8: T; p9: T; p10: T; p11: T;
	p12: T; p13: T; p14: T; p15: T; p16: T; p17: T;
}
export type BigUnion<T> = T | "u0" | "u1" | "u2" | "u3" | "u4" | "u5" | "u6" | "u7" | "u8" | "u9"
	| "u10" | "u11" | "u12" | "u13" | "u14" | "u15" | "u16" | "u17" | "u18" | "u19"
	| "u20" | "u21" | "u22" | "u23" | "u24" | "u25" | "u26" | "u27" | "u28" | "u29"
	| "u30" | "u31" | "u32" | "u33";
export type AliasBox<T> = { wrapped: SmallProps<T> };
export function liftChain<A, B>(fn: (a: A) => B) {
	return <C>(box: SmallProps<A>, extra: C): AliasBox<B | C> => ({
		wrapped: { x: fn(box.x), y: extra },
	});
}
'
	mut files := [
		W43TestFile{
			name: 'shared.ts'
			src:  shared_src
		},
	]
	for idx in 0 .. 4 {
		files << W43TestFile{
			name: 'use_${idx}.ts'
			src:  '
import { PropBox, SmallProps, ManyProps, BigUnion, liftChain } from "./shared";
declare const pb: PropBox<"hi", 1, boolean>;
export const checkPair: "hi:1" = pb.pair;
export const checkCall: boolean = pb.call("hi");
declare const sp: SmallProps<number>;
export const checkSp: number = sp.x;
declare const mp: ManyProps<string>;
export const checkMp: string = mp.p17;
export const buOk: BigUnion<number> = 42;
export const buBad: BigUnion<number> = true;
const step = liftChain((n: number): string => "");
export const chained = step({ x: 1, y: 2 }, false);
export const chOk: string | boolean = chained.wrapped.x;
export const chBad: number = chained.wrapped.y;
'
		}
	}

	r1 := w43_check_files(files, opts, .single_threaded, 1)
	rd := w43_check_files(files, opts, .parallel, 4)
	rf := w43_check_files(files, opts, .fast, 4)

	assert r1.diagnostics.len == 8
	assert rd.diagnostics.len == r1.diagnostics.len
	assert rf.diagnostics.len == r1.diagnostics.len
	for i in 0 .. r1.diagnostics.len {
		assert r1.diagnostics[i].code == 2322
		assert rd.diagnostics[i].code == 2322
		assert rf.diagnostics[i].code == 2322
		assert rd.diagnostics[i].file_id == r1.diagnostics[i].file_id
		assert rf.diagnostics[i].file_id == r1.diagnostics[i].file_id
	}
}
