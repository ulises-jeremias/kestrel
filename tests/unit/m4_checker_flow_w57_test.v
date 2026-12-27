module m4_checker_flow_w57_test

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
		file_name: '/w57/flow.ts'
		path:      '/w57/flow.ts'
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

fn test_w57_dag_32_overflow_and_deep_prop_chains() {
	mut lines := []string{}
	lines << 'interface Deep { inner: { leaf: string | number }; }'
	lines << 'export function multiChain(d: Deep, x: string | number, flags: boolean[]): number {'
	lines << '  let total = 0;'
	for i in 0 .. 34 {
		lines << '  if (flags[${i}]) { total += typeof (x) === "string" ? x.length : x; } else { total += typeof d.inner.leaf === "number" ? d.inner.leaf : d.inner.leaf.length; }'
	}
	lines << '  if (typeof d.inner.leaf === "string") { total += d.inner.leaf.length; }'
	lines << '  return total;'
	lines << '}'
	diags := check_single(lines.join('\n'))
	assert diags.len == 0, 'unexpected diagnostics on 32-slot DAG overflow & deep prop chains: ${diags}'
}

fn test_w57_tiny_prog_lazy_rel_caches_and_discriminants_gt48() {
	mut lines := []string{}
	lines << 'interface WideA { kind: "a";'
	for i in 0 .. 52 {
		lines << 'a${i}: number;'
	}
	lines << '}'
	lines << 'interface WideB { kind: "b";'
	for i in 0 .. 52 {
		lines << 'b${i}: string;'
	}
	lines << '}'
	lines << 'export function narrowWide(w: WideA | WideB): number {'
	lines << '  return w.kind === "a" ? w.a0 + w.a51 : w.b0.length + w.b51.length;'
	lines << '}'
	diags := check_single(lines.join('\n'))
	assert diags.len == 0, 'unexpected wide discriminated union diagnostics: ${diags}'
}
