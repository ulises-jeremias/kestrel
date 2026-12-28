module m4_checker_flow_w63_test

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
		file_name: '/w63/flow.ts'
		path:      '/w63/flow.ts'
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

fn test_w63_flow_caches_active_after_recursive_type_cycle() {
	src := '
type LoopA = LoopB[];
type LoopB = LoopA | number;
type RecAlias = { tag: "rec"; child?: RecAlias };

function touchCycle(x: LoopA): LoopB {
  return x[0];
}

type Left = { kind: "a"; aVal: number } & { tag: "x" };
type Right = { kind: "b"; bVal: string } & { tag: "x" };
type Both = Left | Right;

function narrowAfterCycle(u: Both, r: RecAlias): number {
  const dummy: number = touchCycle([1]).toFixed ? 1 : 2;
  if (u.kind === "a") {
    const n: number = u.aVal + dummy;
    if (r.child) {
      return n + (r.child.tag === "rec" ? 1 : 0);
    }
    return n;
  }
  const s: string = u.bVal;
  return s.length;
}

function checkBadAssignAfterCycle(u: Both): string {
  if (u.kind === "a") {
    return u.bVal;
  }
  return u.aVal;
}
'
	diags := check_single(src)
	assert diags.len >= 2
	assert diags.any(it.starts_with('TS2339:'))
}

fn test_w63_assignability_and_discriminant_narrowing_with_cycle_no_poison() {
	src := '
type Box<T> = T | Box<T>[];
interface EvA { type: "click"; x: number; }
interface EvB { type: "key"; code: string; }
type Ev = (EvA & { meta: number }) | (EvB & { meta: number });

function handle(e: Ev, b: Box<string>, isClick: (v: Ev) => v is EvA & { meta: number }): number {
  const ok = b;
  if (typeof ok === "string") {
    ok.trim();
  }
  if (isClick(e)) {
    return e.x + e.meta;
  }
  const c: string = e.code;
  return c.length + e.meta;
}
'
	diags := check_single(src)
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}

fn test_w63_multi_file_parallel_symbol_merge_with_many_edges() {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()

	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	// Create >128 small files with exported namespaces & multi-member interfaces
	// to exercise build_program_env merge + member/export edge linking cleanly.
	mut parts := []string{}
	for idx in 0 .. 140 {
		mut src := 'export interface Mod${idx} {\n'
		for m in 0 .. 8 {
			src += '  m${m}: number;\n'
		}
		src += '}\nexport const val${idx}: Mod${idx} = { m0: 1, m1: 2, m2: 3, m3: 4, m4: 5, m5: 6, m6: 7, m7: 8 };\n'
		if idx == 139 {
			src += 'export const bad: number = val${idx}.m7;\n'
		}
		parts << src
		name := '/w63/mod_${idx}.ts'
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: name
			path:      name
		}, src, .ts, atoms, unsafe { nil })
		mut sf := &ast.SourceFileData{}
		unsafe {
			*sf = sf_val
		}
		sf.file_id = mem.FileId(u32(idx + 1))
		mut bf := &binder.BoundFile{}
		binder.bind_source_file_with_atoms_into(mut bf, sf, opts, atoms, batoms)
		bf.freeze()
		sfs << sf
		bfs << bf
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	assert res.diagnostics.len == 0, 'unexpected diagnostics: ${res.diagnostics}'
}
