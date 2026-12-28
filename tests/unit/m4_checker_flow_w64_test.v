module m4_checker_flow_w64_test

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct W64TestFile {
	path string
	src  string
}

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:                .ts_true
		strict_null_checks:    .ts_true
		no_implicit_any:       .ts_true
		strict_function_types: .ts_true
	}
}

fn check_files(entries []W64TestFile) []string {
	atoms := mem.new_atom_table()
	batoms := binder.init_binder_atoms(atoms)
	opts := strict_opts()
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	for idx, entry in entries {
		sf_val := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: entry.path
			path:      entry.path
		}, entry.src, .ts, atoms, unsafe { nil })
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
	mut out := []string{}
	for d in res.diagnostics {
		out << 'TS${d.code}:${d.message}'
	}
	return out
}

fn test_w64_flow_state_2way_cache_many_labels_and_files() {
	// Build a file with many distinct branching flow labels (>2048 slots / wrap-around)
	// across multiple files to verify the 2-way set-associative flow_state_entries cache
	// preserves exact file_idx, flow_id, target_sym, declared_type, initial_type, and prop keys.
	mut src0 := 'type Item = { kind: "a"; v: number } | { kind: "b"; s: string } | null;\n'
	for i in 0 .. 180 {
		src0 += '
function fn_${i}(x: Item, flag: boolean): number {
  if (x === null) { return 0; }
  if (x.kind === "a") {
    const a: number = x.v;
    return flag ? a + 1 : a + 2;
  }
  const b: string = x.s;
  return flag ? b.length : b.length + 1;
}
'
	}
	src1 := '
type Item2 = { kind: "a"; v: number } | { kind: "b"; s: string } | null;
function badCheck(x: Item2): number {
  if (x !== null && x.kind === "b") {
    return x.v;
  }
  return 0;
}
'
	diags := check_files([
		W64TestFile{
			path: '/w64/many_flows.ts'
			src:  src0
		},
		W64TestFile{
			path: '/w64/bad_flow.ts'
			src:  src1
		},
	])
	assert diags.len == 1, 'expected 1 TS2339 diagnostic, got: ${diags}'
	assert diags[0].starts_with('TS2339:')
}

fn test_w64_ambient_module_with_and_without_nested_declare_global() {
	amb_no_global := '
declare module "w64-plain-pkg" {
  export interface PlainOnly {
    flag: boolean;
  }
}
'
	amb_with_global := '
declare module "w64-node-pkg" {
  export interface ModType {
    ok: number;
  }
  global {
    interface W64GlobalCfg {
      retries: number;
    }
    var w64GlobalPort: number;
  }
  global {
    interface W64GlobalCfg {
      timeoutMs: number;
    }
  }
}
'
	consumer := '
const cfg: W64GlobalCfg = { retries: 3, timeoutMs: 500 };
const port: number = w64GlobalPort + cfg.retries + cfg.timeoutMs;
const leak: PlainOnly = { flag: true };
'
	diags := check_files([
		W64TestFile{
			path: '/w64/plain_amb.d.ts'
			src:  amb_no_global
		},
		W64TestFile{
			path: '/w64/node_amb.d.ts'
			src:  amb_with_global
		},
		W64TestFile{
			path: '/w64/use.ts'
			src:  consumer
		},
	])
	assert diags.len == 1, 'expected only TS2304 for PlainOnly, got: ${diags}'
	assert diags[0].starts_with('TS2304:')
}

fn test_w64_parallel_worker_members_exports_single_branch_and_empty_tables() {
	mut entries := []W64TestFile{}
	for i in 0 .. 150 {
		mut src := 'export interface Empty${i} {}\n'
		src += 'export interface Box${i} { val: number }\n'
		src += 'export function make${i}(b: Box${i}, e: Empty${i}): number { void e; return b.val; }\n'
		entries << W64TestFile{
			path: '/w64/p_${i}.ts'
			src:  src
		}
	}
	diags := check_files(entries)
	assert diags.len == 0, 'unexpected diagnostics: ${diags}'
}
