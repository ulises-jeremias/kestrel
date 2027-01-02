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

fn p28_check(files []P28File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
	resolved_imports := map[u64]mem.FileId{}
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

fn p28_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
}

fn p28_diag_codes(res checker.CheckResult) []int {
	mut codes := []int{cap: res.diagnostics.len}
	for d in res.diagnostics {
		codes << d.code
	}
	codes.sort()
	return codes
}

fn test_p28_pick_omit_large_flat_map() {
	src := '
interface Big {
	p00: string; p01: number; p02: boolean; p03: string; p04: number; p05: boolean;
	p06: string; p07: number; p08: boolean; p09: string; p10: number; p11: boolean;
	p12: string; p13: number; p14: boolean; p15: string; p16: number; p17: boolean;
	p18: string; p19: number; p20: boolean; p21: string; p22: number; p23: boolean;
}
type Keep = "p00" | "p02" | "p04" | "p06" | "p08" | "p10" | "p12" | "p14" | "p16" | "p18" | "p20" | "p22";
type Picked = Pick<Big, Keep>;
type Omitted = Omit<Big, Keep>;
declare const pk: Picked;
declare const om: Omitted;
export const ok1: string = pk.p00;
export const ok2: boolean = pk.p02;
export const ok3: number = om.p01;
export const ok4: string = om.p03;
export const bad1 = pk.p01;
export const bad2 = om.p00;
'
	st := p28_check([P28File{ name: '/big_pick_omit.ts', src: src }], p28_strict_opts(),
		.single_threaded, 1)
	mt := p28_check([P28File{ name: '/big_pick_omit.ts', src: src }], p28_strict_opts(),
		.fast, 2)
	st_codes := p28_diag_codes(st)
	mt_codes := p28_diag_codes(mt)
	assert st_codes == [2339, 2339]
	assert mt_codes == st_codes
}

fn test_p28_keyof_large_interface_memo_parity() {
	src := '
interface FileRoutesByPath {
	"/r00": { id: 0 }; "/r01": { id: 1 }; "/r02": { id: 2 }; "/r03": { id: 3 };
	"/r04": { id: 4 }; "/r05": { id: 5 }; "/r06": { id: 6 }; "/r07": { id: 7 };
	"/r08": { id: 8 }; "/r09": { id: 9 }; "/r10": { id: 10 }; "/r11": { id: 11 };
	"/r12": { id: 12 }; "/r13": { id: 13 }; "/r14": { id: 14 }; "/r15": { id: 15 };
	"/r16": { id: 16 }; "/r17": { id: 17 }; "/r18": { id: 18 }; "/r19": { id: 19 };
	"/r20": { id: 20 }; "/r21": { id: 21 }; "/r22": { id: 22 }; "/r23": { id: 23 };
	"/r24": { id: 24 }; "/r25": { id: 25 }; "/r26": { id: 26 };
}
type RouteKey = keyof FileRoutesByPath;
export function take(k: RouteKey): keyof FileRoutesByPath {
	return k;
}
export const a = take("/r00");
export const b = take("/r14");
export const c = take("/r26");
export const d = take("/missing");
'
	st := p28_check([P28File{ name: '/routes.ts', src: src }], p28_strict_opts(), .single_threaded,
		1)
	mt := p28_check([P28File{ name: '/routes.ts', src: src }], p28_strict_opts(), .fast, 2)
	st_codes := p28_diag_codes(st)
	mt_codes := p28_diag_codes(mt)
	assert st_codes == [2345]
	assert mt_codes == st_codes
}

fn test_p28_inner_cyclic_alias_outer_cache_parity() {
	src := '
type BoundElement = Readonly<{ id: LinearElement["id"]; type: "arrow" | "text" }>;
type BaseElement = Readonly<{ id: string; x: number; boundElements: readonly BoundElement[] | null }>;
type LinearElement = BaseElement & Readonly<{ type: "line" | "arrow" }>;
export type RectElement = BaseElement & { type: "rectangle" };
export type EllipseElement = BaseElement & { type: "ellipse" };
export function useRect(r: RectElement, e: EllipseElement): string {
	const b = r.boundElements;
	if (b && b.length > 0) {
		return b[0].id;
	}
	return e.id;
}
export const bad: number = useRect(
	{ id: "1", x: 0, boundElements: null, type: "rectangle" },
	{ id: "2", x: 1, boundElements: null, type: "ellipse" },
);
'
	st := p28_check([P28File{ name: '/cyclic_hub.ts', src: src }], p28_strict_opts(),
		.single_threaded, 1)
	mt := p28_check([P28File{ name: '/cyclic_hub.ts', src: src }], p28_strict_opts(),
		.fast, 4)
	st_codes := p28_diag_codes(st)
	mt_codes := p28_diag_codes(mt)
	assert st_codes == [2322]
	assert mt_codes == st_codes
}

fn test_p28_shared_dts_budget_1024_and_cur_sym_parity() {
	mut dts_fields := []string{}
	for i in 0 .. 180 {
		dts_fields << 'f${i}: { a: string; b: number };'
	}
	dts := 'export interface BigDts {\n${dts_fields.join('\n')}\n}\nexport declare function makeBig(x: BigDts): BigDts;\n'
	consumer := '
import { BigDts, makeBig } from "./big";
export function run(v: BigDts): string {
	const res = makeBig(v);
	return res.f0.a + res.f179.a;
}
export function bad(v: BigDts): number {
	const res = makeBig(v);
	return res.f10.a;
}
'
	files := [
		P28File{ name: '/big.d.ts', src: dts },
		P28File{ name: '/use_a.ts', src: consumer },
		P28File{ name: '/use_b.ts', src: consumer.replace('run(', 'runB(').replace('bad(', 'badB(') },
	]
	st := p28_check(files, p28_strict_opts(), .single_threaded, 1)
	mt := p28_check(files, p28_strict_opts(), .fast, 4)
	st_codes := p28_diag_codes(st)
	mt_codes := p28_diag_codes(mt)
	assert st_codes.len == 2
	assert st_codes[0] == 2322
	assert st_codes[1] == 2322
	assert mt_codes == st_codes
}
