module m4_checker_flow_w58_test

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
		file_name: '/w58/flow.ts'
		path:      '/w58/flow.ts'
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

fn test_w58_early_return_dead_branch_bloom_skip() {
	src := '
function hasAny<T>(arr: T[], pred: (item: T) => boolean): boolean {
  return arr.length > 0 && pred(arr[0]);
}
function sink(v: { tag: string }): void {}
export function handler(
  guard: string | null,
  x: string | number,
  y: string | undefined,
  z: boolean,
  items: { ok: boolean }[],
): number {
  if (!guard) {
    return 0;
  }
  if (hasAny(items, (item) => item.ok) && z) {
    sink({ tag: guard });
  }
  let acc = guard.length;
  if (typeof x === "string") {
    acc += x.length;
  } else {
    acc += x;
  }
  if (y !== undefined) {
    acc += y.length;
  }
  return acc;
}
'
	diags := check_single(src)
	assert diags.len == 0, 'unexpected diagnostics with early return + non-narrowable leaves: ${diags}'
}

fn test_w58_many_switch_branches_and_48_dag_labels() {
	mut lines := []string{}
	lines << 'export function largeFlow(tag: number, a: string | number, flags: boolean[]): number {'
	lines << '  let sum = 0;'
	lines << '  switch (tag) {'
	for i in 0 .. 28 {
		lines << '    case ${i}: sum += ${i}; break;'
	}
	lines << '    default: sum += 99; break;'
	lines << '  }'
	for i in 0 .. 44 {
		lines << '  if (flags[${i}]) { sum += typeof a === "string" ? a.length : a; } else { sum += 1; }'
	}
	lines << '  return typeof a === "string" ? sum + a.length : sum + a;'
	lines << '}'
	diags := check_single(lines.join('\n'))
	assert diags.len == 0, 'unexpected diagnostics on 28-branch switch + 44-label DAG: ${diags}'
}

fn test_w58_call_flow_never_and_non_assert_skip() {
	src := '
function fail(): never {
  return fail();
}
function logInfo(obj: { a: number }, fn: () => void): number {
  fn();
  return obj.a;
}
export function run(x: string | null, cond: boolean): number {
  if (x === null) {
    fail();
  }
  const n = logInfo({ a: x.length }, () => {});
  return cond ? n + x.length : n;
}
'
	diags := check_single(src)
	assert diags.len == 0, 'unexpected diagnostics on never + non-assert call flow skip: ${diags}'
}
