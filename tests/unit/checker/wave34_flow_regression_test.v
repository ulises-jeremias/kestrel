module checker_unit_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn w34_check_opts(name string, src string, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode) checker.CheckResult {
	atoms := mem.new_atom_table()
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

fn w34_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn test_w34_flow_skip_index_non_poisoning_and_destructuring() {
	// Include enough branches (> 48 flow nodes) to engage ensure_flow_skip_index,
	// exercising destructuring bindings, ++/--, non-null (!), `as`, ternary,
	// await, and dynamic element access inside conditions.
	mut filler := ''
	for i in 0 .. 18 {
		filler += '
	if ((arr[idx + ${i}] as number | undefined)! > 0) {
		cnt++;
		const [p_${i}, q_${i}] = pair;
		const { left: l_${i}, right: r_${i} } = obj;
		acc += p_${i} + q_${i} + l_${i} + r_${i};
	} else {
		cnt--;
	}
	if ((idx > 0 ? flagA : flagB)!) {
		acc += 1;
	}
'
	}
	src := '
export async function process(
	x: string | number,
	arr: number[],
	idx: number,
	pair: [number, number],
	obj: { left: number; right: number },
	flagA: boolean | undefined,
	flagB: boolean | undefined,
	pflag: Promise<boolean | undefined>,
): Promise<number> {
	let cnt = 0;
	let acc = 0;
	let mutated: string | number = "init";
	if (typeof x !== "string") {
		return 0;
	}
	if (await pflag) {
		acc += 2;
	}
	' + filler + '
	mutated = 42;
	const okStr: string = x;
	const okNum: number = mutated;
	const badStr: string = mutated;
	return okStr.length + okNum + acc + cnt + badStr.length;
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w34_check_opts('w34_flow_skip.ts', src, w34_strict_opts(), mode)
		assert res.diagnostics.len == 1, 'expected 1 TS2322 on badStr in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2322, 'expected TS2322, got ${res.diagnostics[0].code}'
	}
}

fn test_w34_closure_multi_branch_bloom_skip_and_decl_container_cache() {
	mut branch_blocks := ''
	for i in 0 .. 16 {
		branch_blocks += '
		if (other > ${i}) {
			total += ${i};
		} else {
			total -= ${i};
		}
'
	}
	src := '
export function drive(
	fixed: string | number,
	reassigned: string | number,
	other: number,
): number {
	if (typeof fixed !== "string" || typeof reassigned !== "string") {
		return 0;
	}
	const innerOk = () => {
		let total = 0;
		' + branch_blocks + '
		return total + fixed.length;
	};
	const innerWide = () => {
		let total = 0;
		' + branch_blocks + '
		const check: string = reassigned;
		return total + check.length;
	};
	reassigned = 123;
	return innerOk() + innerWide();
}
'
	for mode in [checker.CheckExecutionMode.single_threaded, .fast] {
		res := w34_check_opts('w34_closure_bloom.ts', src, w34_strict_opts(), mode)
		assert res.diagnostics.len == 1, 'expected 1 TS2322 on reassigned in closure in ${mode}, got ${res.diagnostics}'
		assert res.diagnostics[0].code == 2322, 'expected TS2322, got ${res.diagnostics[0].code}'
	}
}

fn test_w34_parallel_merge_edge_counts_one_six_seven() {
	mut files := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	atoms := mem.new_atom_table()
	opts := w34_strict_opts()
	// Create 260 tiny files totaling > 24K symbols to trigger parallel merge_symbols_worker
	// across tables of size 1, 4, 6, and 8 members/exports + multi-decl overloads.
	shared_src := '
export interface M1 { a1: number; }
export interface M4 { a1: number; a2: number; a3: number; a4: number; }
export interface M6 { a1: number; a2: number; a3: number; a4: number; a5: number; a6: number; }
export interface M8 { a1: number; a2: number; a3: number; a4: number; a5: number; a6: number; a7: number; a8: number; }
export function ov(x: string): string;
export function ov(x: number): number;
export function ov(x: string | number): string | number { return x; }
'
	mut filler_decls := ''
	for k in 0 .. 95 {
		filler_decls += 'export const v${k}: number = ${k};\n'
	}
	for fi in 0 .. 260 {
		fname := 'f_${fi}.ts'
		src := if fi == 0 {
			shared_src + filler_decls + '
export function useIt(m1: M1, m4: M4, m6: M6, m8: M8): number {
	const s: string = ov("hi");
	const n: number = ov(1);
	return m1.a1 + m4.a4 + m6.a6 + m8.a8 + s.length + n;
}
export const bad: number = (({ a1: 1 } as M1).a1 as any as string);
'
		} else {
			'export interface Local_${fi} { p1: number; p2: number; p3: number; p4: number; p5: number; p6: number; p7: number; }\n' +
				filler_decls
		}
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: fname
			path:      fname
		}, src, .ts, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(fi + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		files << sf_ptr
		bfs << bf_ptr
	}
	mut env := checker.build_program_env(files, bfs, opts, map[u64]mem.FileId{})
	res := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:          .fast
		checker_count: 2
	})
	assert res.diagnostics.len == 1, 'expected 1 TS2322 across 260-file parallel merge, got ${res.diagnostics}'
	assert res.diagnostics[0].code == 2322, 'expected TS2322, got ${res.diagnostics[0].code}'
	env.free()
	for i in 0 .. bfs.len {
		bfs[i].free()
		unsafe {
			free(bfs[i])
		}
		files[i].free()
		unsafe {
			free(files[i])
		}
	}
	atoms.free()
}
