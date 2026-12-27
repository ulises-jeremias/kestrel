module m4_checker_flow_w59_test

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
		file_name: '/w59/flow.ts'
		path:      '/w59/flow.ts'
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

fn test_w59_destructured_condition_and_sibling_discriminant() {
	src := '
type Res = { kind: "a"; val: number } | { kind: "b"; val: string };
export function f(r: Res, box: { ok: boolean }, x: string | null): number {
  const { ok } = box;
  const { kind, val } = r;
  if (!x) {
    return 0;
  }
  let n = 0;
  if (ok) {
    n += x.length;
  }
  if (kind === "a") {
    n += val + 1;
  } else {
    n += val.length;
  }
  return n;
}
'
	diags := check_single(src)
	assert diags.len == 0, 'unexpected diagnostics on destructured condition + sibling discriminant: ${diags}'
}

fn test_w59_switch_multi_hop_label_and_this_flow() {
	mut lines := []string{}
	lines << 'export class Box {'
	lines << '  prop: string | number = "x";'
	lines << '  run(tag: number, z: string | null): number {'
	lines << '    if (z === null) return 0;'
	lines << '    let acc = 0;'
	lines << '    switch (tag) {'
	for i in 0 .. 20 {
		lines << '      case ${i}: acc += ${i}; acc += 1; break;'
	}
	lines << '      default: acc += 99; break;'
	lines << '    }'
	lines << '    if (typeof this.prop === "string") {'
	lines << '      acc += this.prop.length;'
	lines << '    }'
	lines << '    return acc + z.length;'
	lines << '  }'
	lines << '}'
	diags := check_single(lines.join('\n'))
	assert diags.len == 0, 'unexpected diagnostics on switch multi-hop + this.prop flow: ${diags}'
}

fn test_w59_merged_decls_and_symbol_edges_in_program_env() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	src1 := '
export interface Foo { a: number; }
export interface Foo { b: string; }
export namespace Ns {
  export const k: number = 1;
}
export function useFoo(f: Foo): number {
  return f.a + f.b.length + Ns.k;
}
'
	sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: '/w59/merged.ts'
		path:      '/w59/merged.ts'
	}, src1, .ts, atoms, unsafe { nil })
	mut sf := &ast.SourceFileData{}
	unsafe {
		*sf = sf_val
	}
	sf.file_id = mem.FileId(1)
	mut bf := &binder.BoundFile{}
	binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
	bf.freeze()
	res := checker.check_program([sf], [bf], opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected diagnostics on merged decls + edges: ${res.diagnostics}'
}
