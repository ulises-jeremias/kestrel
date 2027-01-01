module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct P23bAlignProbe {
	tag u8
	e   checker.FlowSkipEntry
}

struct P23bDiagSig {
	file string
	pos  i32
	len  i32
	code u32
	msg  string
}

struct P23bFileSpec {
	name string
	src  string
}

fn p23b_check_files(files []P23bFileSpec, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	opts := tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
		no_emit:               .ts_true
		skip_lib_check:        .ts_true
		target:                .es2022
	}
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      '/proj/${f.name}'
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
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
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

fn p23b_sigs(res checker.CheckResult) []P23bDiagSig {
	mut out := []P23bDiagSig{cap: res.diagnostics.len}
	for d in res.diagnostics {
		out << P23bDiagSig{
			file: d.file_name
			pos:  d.start
			len:  d.length
			code: d.code
			msg:  d.message
		}
	}
	out.sort_with_compare(fn (a &P23bDiagSig, b &P23bDiagSig) int {
		if a.file != b.file {
			return if a.file < b.file { -1 } else { 1 }
		}
		if a.pos != b.pos {
			return if a.pos < b.pos { -1 } else { 1 }
		}
		if a.code != b.code {
			return if a.code < b.code { -1 } else { 1 }
		}
		if a.msg != b.msg {
			return if a.msg < b.msg { -1 } else { 1 }
		}
		return 0
	})
	return out
}

fn test_p23b_flow_skip_entry_layout() {
	assert sizeof(checker.FlowSkipEntry) == 24
	// sizeof(u8 + FlowSkipEntry) == 32 confirms alignof(FlowSkipEntry) == 8 and zero internal padding.
	assert sizeof(P23bAlignProbe) == 32
	assert __offsetof(P23bAlignProbe, e) == 8
	assert __offsetof(checker.FlowSkipEntry, reach_bloom) == 0
	assert __offsetof(checker.FlowSkipEntry, node_bloom) == 8
	assert __offsetof(checker.FlowSkipEntry, start_jump) == 16
	assert __offsetof(checker.FlowSkipEntry, reach_opaque) == 20
	assert __offsetof(checker.FlowSkipEntry, node_opaque) == 21
	assert __offsetof(checker.FlowSkipEntry, pad) == 22
}

fn test_p23b_flow_skip_loops_closures_calls_and_labels_parity() {
	// Generate a file with >1024 flow nodes (triggers ensure_flow_skip_index and shrink_scratch_pools),
	// nested loops with back-edges, outer closure captures, assert/never/normal calls, switch joins,
	// and a 72-branch label join (exercises small_tail, mid, and huge paths + skip_flow_antecedent).
	mut big := []u8{}
	big << 'declare function noop(x: unknown): void;\n'.bytes()
	big << 'declare function fail(msg: string): never;\n'.bytes()
	big << 'declare function assertNum(v: unknown): asserts v is number;\n'.bytes()
	big << 'export function bigFlow(seed: number | string | null, tag: number): number {\n'.bytes()
	big << '  let acc = 0;\n'.bytes()
	big << '  let cur: number | string | null = seed;\n'.bytes()
	big << '  let untouched: number = 7;\n'.bytes()
	big << '  const readUntouched = () => untouched + 1;\n'.bytes()
	big << '  for (let i = 0; i < 40; i++) {\n'.bytes()
	big << '    noop(i);\n'.bytes()
	big << '    if (typeof cur === "string") { acc += cur.length; cur = i; continue; }\n'.bytes()
	big << '    if (cur === null) { cur = 0; }\n'.bytes()
	big << '    acc += cur + readUntouched();\n'.bytes()
	big << '    if (i === 999) { fail("boom"); return acc; }\n'.bytes()
	big << '  }\n'.bytes()
	big << '  switch (tag) {\n'.bytes()
	for i in 0 .. 72 {
		big << '    case ${i}: { let tmp: number | string = ${i}; if (tag === ${i}) { noop(tmp); acc += ${i}; } break; }\n'.bytes()
	}
	big << '    default: break;\n'.bytes()
	big << '  }\n'.bytes()
	// Deep chain of unrelated checks/calls to hit fast_ant/start_jump and bloom-skip paths.
	for i in 0 .. 120 {
		big << '  const c_${i} = ${i}; noop(c_${i}); if (c_${i} > 50) { acc += untouched; }\n'.bytes()
	}
	big << '  let late: unknown = seed;\n'.bytes()
	big << '  assertNum(late);\n'.bytes()
	big << '  acc += late;\n'.bytes()
	// Intentional errors to verify flow diagnostics stay exact across ST and fast.
	big << '  const badAssign: string = untouched;\n'.bytes()
	big << '  let maybe: number | null = seed === 1 ? 1 : null;\n'.bytes()
	big << '  const badMaybe: number = maybe;\n'.bytes()
	big << '  return acc + badAssign.length + badMaybe;\n'.bytes()
	big << '}\n'.bytes()
	// Second file forces shrink_scratch_pools() between files and re-runs closure back-edge checks.
	small := '
export function closureReassign(flag: boolean): number {
  let x: number | string = 1;
  const f = () => {
    if (typeof x === "number") return x + 1;
    return x.length;
  };
  let y = 0;
  if (flag) {
    x = "hello";
    y = f();
  }
  const bad: number = x;
  return y + bad;
}
'
	// Third file re-grows flow_skip > 1024 after shrink.
	mut big2 := []u8{}
	big2 << 'declare function tick(n: number): void;\n'.bytes()
	big2 << 'export function regrow(v: number | undefined): number {\n'.bytes()
	big2 << '  let total = 0;\n'.bytes()
	big2 << '  let keep = v ?? 0;\n'.bytes()
	for i in 0 .. 90 {
		big2 << '  { const b_${i}: number | string = ${i}; tick(${i}); if (typeof b_${i} === "number") { total += b_${i} + keep; } }\n'.bytes()
	}
	big2 << '  const err: string = keep;\n'.bytes()
	big2 << '  return total + err.length;\n'.bytes()
	big2 << '}\n'.bytes()
	files := [
		P23bFileSpec{
			name: 'big.ts'
			src:  big.bytestr()
		},
		P23bFileSpec{
			name: 'small.ts'
			src:  small
		},
		P23bFileSpec{
			name: 'big2.ts'
			src:  big2.bytestr()
		},
	]
	res_st := p23b_check_files(files, .single_threaded, 1)
	res_fast := p23b_check_files(files, .fast, 4)
	sigs_st := p23b_sigs(res_st)
	sigs_fast := p23b_sigs(res_fast)
	assert sigs_st.len == 4, 'expected 4 diagnostics, got ${sigs_st.len}: ${sigs_st}'
	assert sigs_fast == sigs_st, 'ST vs fast mismatch:\nst=${sigs_st}\nfast=${sigs_fast}'
	for s in sigs_st {
		assert s.code == 2322, 'expected TS2322, got ${s}'
	}
}
