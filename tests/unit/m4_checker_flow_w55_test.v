module m4_checker_flow_w55_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn check_single(src string) []string {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w55/flow.ts'
		path:      '/w55/flow.ts'
	}, src, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	sf.file_id = mem.FileId(1)
	mut bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
	bf.freeze()
	res := checker.check_program([sf], [bf], opts, map[u64]mem.FileId{}, unsafe { nil })
	mut out := []string{}
	for d in res.diagnostics {
		out << 'TS${d.code}:${d.message}'
	}
	return out
}

fn test_w55_acyclic_diamond_prop2_and_loop_soundness() {
	src := '
interface PairProps {
	kind: "a" | "b";
	val: string | number | undefined;
}

class Holder {
	state: string | null = null;
	read(): number {
		if (this.state !== null) {
			return this.state.length;
		}
		return 0;
	}
}

export function propDiamond(props: PairProps, flag: boolean, xs: number[]): number {
	if (typeof props.val === "undefined") {
		return 0;
	}
	let total = 0;
	if (flag) {
		if (typeof props.val === "string") {
			total += props.val.length;
		} else {
			total += props.val;
		}
	} else {
		if (typeof props.val === "number") {
			total += props.val * 2;
		} else {
			total += props.val.length;
		}
	}
	const afterJoin: string | number = props.val;
	let narrowed: string | number = "ok";
	for (const x of xs) {
		if (typeof narrowed === "string") {
			total += narrowed.length + x;
		}
	}
	if (typeof narrowed === "string") {
		total += narrowed.length;
	}
	return total + (typeof afterJoin === "number" ? afterJoin : afterJoin.length);
}
'
	diags := check_single(src)
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}

fn test_w55_overload_probe_does_not_suppress_ts2454_or_corrupt_cycles() {
	src := '
declare function pick(x: string): number;
declare function pick(x: number): string;

export function testDefAssignAfterOverload(flag: boolean): number {
	let uninit: string;
	if (flag) {
		uninit = "yes";
	}
	const n: number = pick(uninit);
	return n;
}
'
	diags := check_single(src)
	assert diags.any(it.starts_with('TS2454:')), 'expected TS2454, got ${diags}'
}

fn test_w55_discriminated_large_union_disjointness() {
	mut lines := []string{}
	lines << 'interface BigA { kind: "a";'
	for i in 0 .. 32 {
		lines << 'a${i}: number;'
	}
	lines << '}'
	lines << 'interface BigB { kind: "b";'
	for i in 0 .. 32 {
		lines << 'b${i}: string;'
	}
	lines << '}'
	lines << 'export function handle(x: BigA | BigB): number {'
	lines << '  if (x.kind === "a") { return x.a0 + x.a31; }'
	lines << '  return x.b0.length + x.b31.length;'
	lines << '}'
	diags := check_single(lines.join('\n'))
	assert diags.len == 0, 'unexpected large discriminated union diagnostics: ${diags}'
}
