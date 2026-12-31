module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import strings

struct P13File {
	name string
	src  string
}

fn p13_check_files(files []P13File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src.clone(), sk, atoms, unsafe { nil })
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
	resolved_imports := map[u64]mem.FileId{}
	mut env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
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

struct SlabAllocRec {
	start u32
	len   u32
	seed  u32
}

struct SlabWorkerCtx {
	tid  u32
	slab &checker.FlatSlab[checker.PropertyInfo] = unsafe { nil }
	recs []SlabAllocRec
}

fn slab_worker_run(ctx &SlabWorkerCtx) []SlabAllocRec {
	mut slab := unsafe { ctx.slab }
	lens := [1, 2, 3, 4, 5, 8, 16, 31, 32, 33, 48, 64, 65, 96, 1, 7, 2, 20, 3, 12]
	mut out := []SlabAllocRec{cap: 200}
	mut buf := [100]checker.PropertyInfo{}
	for iter in 0 .. 200 {
		n := lens[iter % lens.len]
		seed := (ctx.tid * u32(1000)) + u32(iter) + u32(1)
		if n == 1 {
			id := slab.alloc_slot_id()
			unsafe {
				slab.base[id] = checker.PropertyInfo{
					name_atom:           mem.AtomId(seed)
					symbol:              checker.GlobalSymbolId(ctx.tid + 1)
					prop_type:           mem.TypeId(seed + 7)
					decl_file_and_flags: u32(iter)
					aux_id:              seed ^ u32(0x5a5a_1234)
				}
			}
			out << SlabAllocRec{
				start: id
				len:   1
				seed:  seed
			}
		} else {
			for i in 0 .. n {
				buf[i] = checker.PropertyInfo{
					name_atom:           mem.AtomId(seed + u32(i))
					symbol:              checker.GlobalSymbolId(ctx.tid + 1)
					prop_type:           mem.TypeId(seed + u32(i) + 7)
					decl_file_and_flags: u32(i)
					aux_id:              (seed + u32(i)) ^ u32(0x5a5a_1234)
				}
			}
			st, ln := unsafe { slab.alloc_slice_raw(&buf[0], n) }
			assert ln == u32(n)
			out << SlabAllocRec{
				start: st
				len:   ln
				seed:  seed
			}
		}
	}
	return out
}

fn test_p13_props_slab_batched_alloc_slice_raw_disjoint() {
	// Small init_bytes (4096) intentionally forces concurrent page-growth under load.
	mut slab := checker.new_flat_slab_batched[checker.PropertyInfo](true, 64, false,
		8 * 1024 * 1024, 4096, 65536)
	defer {
		slab.free()
	}
	n_workers := 8
	mut threads := []thread []SlabAllocRec{cap: n_workers}
	mut ctxs := []&SlabWorkerCtx{cap: n_workers}
	for wi in 0 .. n_workers {
		ctx := &SlabWorkerCtx{
			tid:  u32(wi)
			slab: &slab
		}
		ctxs << ctx
		threads << spawn slab_worker_run(ctx)
	}
	mut all_recs := []SlabAllocRec{cap: n_workers * 200}
	for t in threads {
		all_recs << t.wait()
	}
	assert all_recs.len == n_workers * 200
	all_recs.sort(a.start < b.start)
	mut prev_end := u32(1)
	for rec in all_recs {
		assert rec.start >= prev_end
		prev_end = rec.start + rec.len
		for i in 0 .. int(rec.len) {
			p := slab.get(rec.start + u32(i))
			want := rec.seed + u32(i)
			assert u32(p.name_atom) == want
			assert u32(p.prop_type) == want + 7
			assert p.aux_id == want ^ u32(0x5a5a_1234)
		}
	}
}

fn test_p13_long_cmp_16384_and_ring_constants() {
	assert checker.worker_long_cmp_slots == 16384
	assert checker.promoted_rsym_words == 1024
	assert checker.promoted_rsym_mask == u64((1024 * 64) - 1)
	mut ring := checker.UnionCallRing{}
	assert ring.promoted_rsym_bits.len == 1024
	assert ring.xbf_atom_bloom.len == 8
	assert !ring.xbf_atom_bloom_ok
	assert ring.xbf_bloom_lookups == 0
}

fn test_p13_xbf_bloom_and_rsym_defer_parity() {
	mut dts_sb := strings.new_builder(2048)
	dts_sb.writeln('declare module "p13lib" {')
	for i in 0 .. 40 {
		dts_sb.writeln('  export interface LibItem${i} { id: number; tag: "t${i}"; v${i}: string; }')
	}
	dts_sb.writeln('  export type MyExtract<T, U> = T extends U ? T : never;')
	dts_sb.writeln('  export type LibUnion = ' +
		([]string{len: 20, init: 'LibItem${index}'}).join(' | ') + ';')
	dts_sb.writeln('}')
	dts_src := dts_sb.str()

	mut files := [
		P13File{
			name: '/proj/types/p13lib.d.ts'
			src:  dts_src
		},
	]
	for f in 0 .. 8 {
		mut sb := strings.new_builder(2048)
		sb.writeln('import { LibItem0, LibItem1, LibItem2, LibItem3, LibItem4, LibUnion, MyExtract } from "p13lib";')
		for i in 0 .. 32 {
			sb.writeln('export const local_${f}_${i}: number = ${i};')
		}
		sb.writeln('export type Pick0_${f} = MyExtract<LibUnion, { tag: "t0" }>;')
		sb.writeln('export type Pick4_${f} = MyExtract<LibUnion, { tag: "t4" }>;')
		sb.writeln('export const ok_${f}: Pick0_${f} = { id: 1, tag: "t0", v0: "x" };')
		sb.writeln('export const bad_${f}: Pick4_${f} = { id: 1, tag: "t0", v0: "x" };')
		sb.writeln('export const u_${f}: LibItem0 | LibItem1 | LibItem2 | LibItem3 | LibItem4 = ok_${f};')
		sb.writeln('export const miss_${f}: NoSuchGlobal_${f} = 1;')
		files << P13File{
			name: '/proj/src/f${f}.ts'
			src:  sb.str()
		}
	}
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
	res_st := p13_check_files(files, opts, .single_threaded, 1)
	res_fast := p13_check_files(files, opts, .fast, 4)
	assert res_st.diagnostics.len == 16
	assert res_fast.diagnostics.len == res_st.diagnostics.len
}

fn test_p13_tag_memo_4to7_and_union_cmp_parity() {
	src := '
type MyExtract<T, U> = T extends U ? T : never;
type Action =
	| { kind: "a"; a: number; extra1: string }
	| { kind: "b"; b: string; extra2: number }
	| { kind: "c"; c: boolean; extra3: string }
	| { kind: "d"; d: number[]; extra4: boolean }
	| { kind: "e"; e: { x: number; y: string; z: boolean } };

type ExtractA = MyExtract<Action, { kind: "a" }>;
type ExtractC = MyExtract<Action, { kind: "c" }>;
type ExtractE = MyExtract<Action, { kind: "e" }>;

export const okA: ExtractA = { kind: "a", a: 1, extra1: "hi" };
export const okC: ExtractC = { kind: "c", c: true, extra3: "yo" };
export const okE: ExtractE = { kind: "e", e: { x: 1, y: "2", z: true } };
export const badA: ExtractA = { kind: "b", b: "no", extra2: 1 };
export const badC: ExtractC = { kind: "a", a: 1, extra1: "no" };

type Struct0 = { f0: number; f1: string; f2: boolean; f3: { k: number } };
type Struct1 = { f0: number; f1: string; f2: boolean; f3: { k: string } };
type Struct2 = { f0: number; f1: string; f2: boolean; f3: { k: boolean } };
type Struct3 = { f0: number; f1: string; f2: number; f3: { k: number } };
type Struct4 = { f0: number; f1: number; f2: boolean; f3: { k: number } };
type Struct5 = { f0: string; f1: string; f2: boolean; f3: { k: number } };
export type BigStructUnion = Struct0 | Struct1 | Struct2 | Struct3 | Struct4 | Struct5;
export const s_ok: BigStructUnion = { f0: 1, f1: "a", f2: true, f3: { k: 2 } };
'
	files := [P13File{
		name: '/proj/src/tag_memo.ts'
		src:  src
	}]
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_lib:             .ts_true
		skip_lib_check:     .ts_true
	}
	res_st := p13_check_files(files, opts, .single_threaded, 1)
	res_fast := p13_check_files(files, opts, .fast, 4)
	assert res_st.diagnostics.len == 2
	assert res_fast.diagnostics.len == res_st.diagnostics.len
}
