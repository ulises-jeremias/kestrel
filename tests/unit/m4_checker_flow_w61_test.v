module m4_checker_flow_w61_test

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
		file_name: '/w61/flow.ts'
		path:      '/w61/flow.ts'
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

fn test_w61_nested_acyclic_branch_label_memo_and_loop_isolation() {
	src := '
export function nestedBranches(
  x: string | number | null,
  a: boolean,
  b: boolean,
  c: boolean,
  n: number,
): number {
  if (x === null) return 0;
  let y: string | number = 1;
  if (a) {
    if (b) {
      y = "a";
    } else if (c) {
      y = "b";
    } else {
      y = "c";
    }
  } else {
    y = "d";
  }
  const s1: string = y;
  const s2: number = y.length + (typeof x === "string" ? x.length : x);

  let cur: string | undefined = undefined;
  for (let i = 0; i < n; i++) {
    if (b) {
      cur = "ok";
    } else if (c) {
      cur = "also";
    }
    if (cur !== undefined) {
      cur.length;
    }
  }
  // Post-loop cur may still be undefined
  const bad: number = cur.length;
  return s1.length + s2 + bad;
}
'
	diags := check_single(src)
	assert diags.len == 1 && diags[0].starts_with('TS18048:'), 'expected single TS18048 on post-loop cur.length, got: ${diags}'
}

fn test_w61_intersection_shared_base_discriminant_cache() {
	mut sb := []string{}
	sb << 'interface SharedBase {'
	for i in 0 .. 28 {
		sb << '  prop${i}: number;'
	}
	sb << '}'
	sb << 'type ShapeA = SharedBase & { type: "circle"; r: number; };'
	sb << 'type ShapeB = SharedBase & { type: "square"; side: number; };'
	sb << 'type ShapeC = SharedBase & { type: "rect"; w: number; h: number; };'
	sb << 'type Shape = ShapeA | ShapeB | ShapeC;'
	sb << 'export function area(s: Shape): number {'
	sb << '  if (s.type === "circle") return s.r * s.r;'
	sb << '  if (s.type === "square") return s.side * s.side;'
	sb << '  return s.w * s.h;'
	sb << '}'
	diags := check_single(sb.join('\n'))
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}
