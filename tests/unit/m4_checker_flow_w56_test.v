module m4_checker_flow_w56_test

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
		file_name: '/w56/flow.ts'
		path:      '/w56/flow.ts'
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

fn test_w56_dag_inline_and_overflow_over_48_labels() {
	mut lines := []string{}
	lines << 'export function manyBranches(x: string | number | null, flags: boolean[]): number {'
	lines << '  let acc = 0;'
	lines << '  if (x === null) { return 0; }'
	// > 56 sequential branch diamonds so flow walk overflows 48 inline DAG slots cleanly into flow_visited_pool
	for i in 0 .. 58 {
		lines << '  if (flags[${i}]) { acc += typeof x === "string" ? x.length : x; } else { acc += typeof x === "number" ? x : x.length; }'
	}
	lines << '  return acc + (typeof x === "string" ? x.length : x);'
	lines << '}'
	diags := check_single(lines.join('\n'))
	assert diags.len == 0, 'unexpected diagnostics on >48-label flow DAG overflow: ${diags}'
}

fn test_w56_outlined_instanceof_in_and_prop_truthiness() {
	src := '
class Box { size: number = 1; }
interface WithTag { tag: string; extra?: number; }
interface Plain { label: string; }

export function narrowAll(
	v: Box | WithTag | Plain | null | undefined,
	obj?: WithTag
): number {
	let n = 0;
	if (v instanceof Box) {
		n += v.size;
	} else if (v && "tag" in v) {
		n += v.tag.length;
		if (v.extra) {
			n += v.extra;
		}
	} else if (v) {
		n += v.label.length;
	}
	if (obj?.tag) {
		n += obj.tag.length;
	}
	return n;
}
'
	diags := check_single(src)
	assert diags.len == 0, 'unexpected narrowing diagnostics: ${diags}'
}
