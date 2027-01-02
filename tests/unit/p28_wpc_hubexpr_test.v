module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P28File {
	name string
	src  string
}

fn p28_check_files(files []P28File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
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

fn p28_diag_codes(res checker.CheckResult) []int {
	mut out := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << int(d.code)
	}
	out.sort()
	return out
}

fn test_p28_wpc_indexed_in_progress_props_large_class() {
	mut members := []string{}
	members << '\tbaseNum = 1;'
	members << '\tbaseStr = "ok";'
	// 24 non-arrow deferred props (previously missed Pass 1 stubs and triggered double O(N) scan)
	for i in 0 .. 24 {
		if i == 0 {
			members << '\tdp${i} = this.baseNum + this.dp23;'
		} else {
			members << '\tdp${i} = this.baseNum + ${i};'
		}
	}
	// 24 arrow deferred props referencing forward methods
	for i in 0 .. 24 {
		target := (i + 1) % 24
		members << '\tap${i} = () => this.m${target}(${i});'
	}
	// 24 inferred methods
	for i in 0 .. 24 {
		members << '\tm${i}(x: number) { return x + this.dp${i}; }'
	}
	members << '\tprivate _val = 0;'
	members << '\tget val() { return this._val; }'
	members << '\tset val(v: number) { this._val = v; }'
	class_src := '
export class BigCollab {
${members.join('\n')}
}
export function useBig(c: BigCollab) {
	const a: number = c.dp0 + c.m5(1) + c.val;
	const b: string = c.m1(0);
	return a + b.length;
}
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [P28File{'big.ts', class_src}]
	st := p28_check_files(files, opts, .single_threaded, 1)
	pf := p28_check_files(files, opts, .fast, 4)
	st_codes := p28_diag_codes(st)
	pf_codes := p28_diag_codes(pf)
	assert st_codes == [2322, 2729]
	assert pf_codes == st_codes
}

fn test_p28_wpc_merged_iface_rev_sigs_guard_and_order() {
	src := '
interface RoutesOnlyProps {
	a: { id: string };
	b: { id: string };
}
interface RoutesOnlyProps {
	c: { id: string };
	d: { id: string };
}

interface MergedMethods {
	pick(x: string): number;
}
interface MergedMethods {
	pick(x: number): string;
}

interface MergedCall {
	(x: string): boolean;
}
interface MergedCall {
	(x: number): bigint;
}

export function run(r: RoutesOnlyProps, m: MergedMethods, c: MergedCall) {
	const ok1: string = r.a.id + r.d.id;
	const ok2: string = m.pick(123);
	const ok3: number = m.pick("hi");
	const ok4: bigint = c(1);
	const ok5: boolean = c("x");
	const bad1: number = r.c.id;
	const bad2: boolean = m.pick(123);
	return [ok1, ok2, ok3, ok4, ok5, bad1, bad2];
}
'
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	files := [P28File{'merged.ts', src}]
	st := p28_check_files(files, opts, .single_threaded, 1)
	pf := p28_check_files(files, opts, .fast, 4)
	st_codes := p28_diag_codes(st)
	pf_codes := p28_diag_codes(pf)
	assert st_codes == [2322, 2322]
	assert pf_codes == st_codes
}

fn test_p28_wpc_large_tr_instantiation_and_dts_sig_sharing() {
	mut dts_fields := []string{}
	for i in 0 .. 32 {
		dts_fields << '\tf${i}: T;'
	}
	dts := '
export interface BigGeneric<T, U = T> {
${dts_fields.join('\n')}
	extra: U;
}
export interface RecursiveBox<Out, In = Out> {
	out: Out;
	inVal: In;
	chain: RecursiveBox<Out, In>;
}
export declare function wideSig<A, B, C, D, E, F>(
	a: BigGeneric<A, B>,
	b: BigGeneric<C, D>,
	c: BigGeneric<E, F>,
	opts: { readonly alpha: A; readonly beta: B; readonly gamma: C; readonly delta: D; readonly epsilon: E; readonly zeta: F },
): RecursiveBox<A | C | E, B | D | F>;
'
	mut files := [P28File{'hub.d.ts', dts}]
	for w in 0 .. 4 {
		files << P28File{'u${w}.ts', '
import { BigGeneric, RecursiveBox, wideSig } from "./hub";
export interface Holder${w} {
	bg: BigGeneric<number, string>;
	rb: RecursiveBox<string, number>;
	fn: typeof wideSig;
}
export function check${w}(h: Holder${w}) {
	const ok: number = h.bg.f0 + h.bg.f31;
	const ok2: string = h.bg.extra;
	const ok3: string = h.rb.chain.out;
	const bad: string = h.bg.f15;
	return [ok, ok2, ok3, bad];
}
'}
	}
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	st := p28_check_files(files, opts, .single_threaded, 1)
	pf := p28_check_files(files, opts, .fast, 4)
	st_codes := p28_diag_codes(st)
	pf_codes := p28_diag_codes(pf)
	assert st_codes == [2322, 2322, 2322, 2322]
	assert pf_codes == st_codes
	for d in pf.diagnostics {
		assert d.code != 2859
	}
}
