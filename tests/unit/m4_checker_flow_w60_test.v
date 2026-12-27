module m4_checker_flow_w60_test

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
		file_name: '/w60/flow.ts'
		path:      '/w60/flow.ts'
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

fn test_w60_branch_label_short_circuit_and_uninit_def_assign() {
	src := '
export function shortCircuitOk(x: string | number, k: number): string | number {
  let y: string | number = x;
  if (k === 1) {
    if (typeof y === "string") {
      return y;
    }
  } else if (k === 2) {
    y = "ok";
  } else if (k === 3) {
    y = 42;
  } else {
    y = x;
  }
  return y;
}

export function uninitMustReportTS2454(k: number): number {
  let u: number;
  if (k === 1) {
    u = 1;
  } else if (k === 2) {
    u = 2;
  }
  return u;
}

export function evolvingArrayAndNullJoin(k: number): (string | number)[] {
  const arr = [];
  if (k === 1) {
    arr.push("a");
  } else if (k === 2) {
    arr.push(1);
  }
  let v = null;
  if (k === 3) {
    v = "hello";
  } else if (k === 4) {
    v = 123;
  }
  if (typeof v === "string") {
    arr.push(v.length);
  }
  return arr;
}
'
	diags := check_single(src)
	assert diags.len == 1 && diags[0].starts_with('TS2454:'), 'expected single TS2454 for uninit u, got: ${diags}'
}

fn test_w60_shared_flow_chain_and_const_alias_bloom_and_large_discriminant() {
	mut sb := []string{}
	sb << 'interface BigBase {'
	for i in 0 .. 32 {
		sb << '  p${i}: number;'
	}
	sb << '}'
	sb << 'interface ElemA extends BigBase { type: "rect"; w: number; }'
	sb << 'interface ElemB extends BigBase { type: "text"; text: string; }'
	sb << 'type Elem = ElemA | ElemB;'
	sb << 'export function render(el: Elem, x: string | null, a: boolean, b: boolean, c: boolean): number {'
	sb << '  const isNonNull = x !== null;'
	sb << '  if (!isNonNull) return 0;'
	sb << '  if (a) {'
	sb << '    if (b) { el.type; } else { el.type; }'
	sb << '  } else if (c) {'
	sb << '    el.type;'
	sb << '  }'
	sb << '  const len = x.length;'
	sb << '  if (el.type === "rect") {'
	sb << '    return len + el.w;'
	sb << '  }'
	sb << '  return len + el.text.length;'
	sb << '}'
	diags := check_single(sb.join('\n'))
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}
