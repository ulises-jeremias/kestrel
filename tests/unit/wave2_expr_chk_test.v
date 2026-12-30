module main

import src.ast
import src.binder
import src.checker
import src.diag
import src.mem
import src.module as tsmod
import src.parser
import sync.stdatomic

struct W2File {
	name string
	src  string
}

fn w2_diag_sigs(diags []diag.Diagnostic) []string {
	mut out := []string{cap: diags.len}
	for d in diags {
		out << '${d.file_name}:${d.start}:${d.length}:${d.code}:${d.message}'
	}
	return out
}

fn w2_build_env(files []W2File, opts tsmod.CompilerOptions) (&mem.AtomTable, []&ast.SourceFileData, []&binder.BoundFile, &checker.ProgramEnv) {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: files.len}
	mut bfs := []&binder.BoundFile{cap: files.len}
	mut name_to_fid := map[string]mem.FileId{}
	for idx, f in files {
		sk := ast.script_kind_from_file_name(f.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: f.name
			path:      f.name
		}, f.src, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		fid := mem.FileId(idx + 1)
		sf_ptr.file_id = fid
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
		name_to_fid[f.name] = fid
	}
	mut resolved_imports := map[u64]mem.FileId{}
	for sf in sfs {
		for imp in sf.imports {
			spec := if sf.kind(imp) == .string_literal {
				sf.tree.literal_text(imp)
			} else {
				ms := sf.tree.get_node_field_row(imp, &ast.slot_module_specifier)
				if ms != mem.nil_node_id { sf.tree.literal_text(ms) } else { '' }
			}
			if spec.starts_with('./') {
				base := spec[2..]
				mut tfid := mem.nil_file_id
				if fid_ts := name_to_fid[base + '.ts'] {
					tfid = fid_ts
				} else if fid_tsx := name_to_fid[base + '.tsx'] {
					tfid = fid_tsx
				} else if fid_dts := name_to_fid[base + '.d.ts'] {
					tfid = fid_dts
				}
				if tfid != mem.nil_file_id {
					resolved_imports[(u64(sf.file_id) << 32) | u64(imp)] = tfid
				}
			}
		}
	}
	env := checker.build_program_env(sfs, bfs, opts, resolved_imports)
	return atoms, sfs, bfs, env
}

fn w2_free_env(atoms &mem.AtomTable, sfs []&ast.SourceFileData, bfs []&binder.BoundFile, env &checker.ProgramEnv) {
	mut menv := unsafe { env }
	menv.free()
	for i in 0 .. bfs.len {
		mut mbf := unsafe { bfs[i] }
		mbf.free()
		unsafe {
			free(mbf)
		}
	}
	for i in 0 .. sfs.len {
		mut msf := unsafe { sfs[i] }
		msf.free()
		unsafe {
			free(msf)
		}
	}
	unsafe {
		atoms.free()
	}
}

fn w2_strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
		no_lib:             .ts_true
		target:             .es2022
		module:             .commonjs
	}
}

fn test_w2_dts_sig_coalesce_and_contextual_bodyless_parity() {
	dts_src := '
export interface EffectBox<A, E, R> {
  readonly _A: () => A;
  readonly _E: () => E;
  readonly _R: () => R;
}
export interface BigService {
  computeValue<A extends string, B extends number, C extends boolean, D extends { tag: A; count: B; active: C }>(
    firstInputArg: A,
    secondInputArg: B,
    thirdInputArg: C,
    payloadObject: D,
    optionalLabel?: string
  ): EffectBox<D, A, B>;
}
export declare function pipeBigEffect<
  A extends string,
  B extends number,
  C extends boolean,
  E extends { kind: A; code: B; ok: C },
  R extends { service: BigService; flag: C }
>(
  initialValue: A,
  secondNumericArg: B,
  thirdBooleanArg: C,
  fourthStructuredPayload: E,
  fifthEnvironmentConfig: R,
  sixthOptionalDescription?: string,
  seventhOptionalTag?: A
): EffectBox<E, A, R>;
'
	iface_src := '
export interface BodylessApi {
  transform(input: number, label: string): { result: number; text: string };
  create<T extends string>(tag: T, value: number): { tag: T; value: number };
}
export function overloadedOp(x: number): string;
export function overloadedOp(x: string): number;
export function overloadedOp(x: number | string): string | number {
  return typeof x === "number" ? "ok" : 1;
}
'
	mut files := []W2File{cap: 14}
	files << W2File{
		name: 'effect_big.d.ts'
		src:  dts_src
	}
	files << W2File{
		name: 'bodyless_api.ts'
		src:  iface_src
	}
	for i in 0 .. 12 {
		files << W2File{
			name: 'consumer_${i}.ts'
			src:  '
import { BigService, pipeBigEffect } from "./effect_big";
import { BodylessApi, overloadedOp } from "./bodyless_api";

type Runner = (api: BodylessApi, svc: BigService) => { ok: boolean; text: string; num: number };
export const run_${i}: Runner = (api, svc) => {
  const out = pipeBigEffect(
    "alpha",
    ${i},
    true,
    { kind: "alpha", code: ${i}, ok: true },
    { service: svc, flag: true }
  );
  const tr = api.transform(${i}, "item_${i}");
  const cr = api.create("tag", ${i});
  const s = overloadedOp(tr.result);
  const n = overloadedOp(cr.tag);
  const _checkOk: { readonly _A: () => { kind: "alpha"; code: ${i}; ok: true } } = out;
  return { ok: true, text: s, num: n };
};
export const bad_${i}: number = run_${i}({} as BodylessApi, {} as BigService).text;
'
		}
	}
	atoms, sfs, bfs, env := w2_build_env(files, w2_strict_opts())
	defer {
		w2_free_env(atoms, sfs, bfs, env)
	}
	single := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	single_sigs := w2_diag_sigs(single.diagnostics)
	assert single_sigs.len >= 12
	for _ in 0 .. 3 {
		fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
			mode:                  .fast
			checker_count:         4
			has_explicit_checkers: true
		})
		assert w2_diag_sigs(fast.diagnostics) == single_sigs
	}
}

fn test_w2_nested_merged_interface_members_and_cycles_parity() {
	mut base_props := []string{cap: 24}
	mut ext_props := []string{cap: 24}
	for i in 0 .. 20 {
		base_props << '  route_${i}: { path: "/r${i}"; idx: ${i} };'
		ext_props << '  extra_${i}: { path: "/e${i}"; idx: ${i} };'
	}
	routes_a := '
export interface RouteRegistry {
${base_props.join('\n')}
}
export interface CycleA {
  registry: RouteRegistry;
  peer: CycleB;
}
export interface CycleB {
  registry: RouteRegistry;
  peer: CycleA;
}
'
	routes_b := '
export interface RouteRegistry {
${ext_props.join('\n')}
}
export interface OuterHolder extends RouteRegistry {
  owner: string;
  loop: CycleHolder;
}
export interface CycleHolder {
  holder: OuterHolder;
  count: number;
}
'
	mut files := []W2File{cap: 12}
	files << W2File{
		name: 'routes_a.ts'
		src:  routes_a
	}
	files << W2File{
		name: 'routes_b.ts'
		src:  routes_b
	}
	for i in 0 .. 10 {
		files << W2File{
			name: 'route_use_${i}.ts'
			src:  '
import { RouteRegistry, CycleA } from "./routes_a";
import { OuterHolder } from "./routes_b";

export interface Derived_${i} extends RouteRegistry {
  marker_${i}: number;
}
export function readRoute_${i}(r: Derived_${i}, o: OuterHolder, c: CycleA): number {
  const a: number = r.route_${i % 20}.idx + o.extra_${(i + 3) % 20}.idx + c.registry.route_0.idx;
  const bad: string = o.loop.count;
  return a;
}
'
		}
	}
	atoms, sfs, bfs, env := w2_build_env(files, w2_strict_opts())
	defer {
		w2_free_env(atoms, sfs, bfs, env)
	}
	single := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	single_sigs := w2_diag_sigs(single.diagnostics)
	assert single_sigs.len >= 10
	for _ in 0 .. 3 {
		fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
			mode:                  .fast
			checker_count:         4
			has_explicit_checkers: true
		})
		assert w2_diag_sigs(fast.diagnostics) == single_sigs
	}
}

fn test_w2_var_decl_variance_probe_and_sig_cleanliness_parity() {
	mut files := []W2File{cap: 10}
	files << W2File{
		name: 'variance_defs.ts'
		src:  '
export interface Box<T> {
  value: T;
  map<U>(fn: (x: T) => U): Box<U>;
}
export type SelfNode<T> = {
  item: T;
  next: SelfNode<T> | null;
  get(): T;
};
export function makeClean(n: number) {
  return { count: n, ok: true };
}
export const cleanVal = makeClean(1);
export const cyclicNode: SelfNode<number> = {
  item: 1,
  next: null,
  get() { return 1; }
};
export const cyclicBad: SelfNode<number> = {
  item: "wrong",
  next: null,
  get() { return 1; }
};
'
	}
	for i in 0 .. 8 {
		files << W2File{
			name: 'var_use_${i}.ts'
			src:  '
import { Box, SelfNode, makeClean, cleanVal, cyclicNode } from "./variance_defs";

export function checkBox_${i}(b: Box<number>): Box<number | string> {
  return b;
}
export const local_${i} = makeClean(${i});
export const localBad_${i}: string = cleanVal.count;
export const nodeOk_${i}: number = cyclicNode.item;
export const selfUse_${i}: SelfNode<string> = { item: "x", next: null, get() { return "x"; } };
export let arr_${i} = [];
arr_${i}.push(${i});
'
		}
	}
	atoms, sfs, bfs, env := w2_build_env(files, w2_strict_opts())
	defer {
		w2_free_env(atoms, sfs, bfs, env)
	}
	single := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	single_sigs := w2_diag_sigs(single.diagnostics)
	assert single_sigs.len >= 9
	for _ in 0 .. 3 {
		fast := checker.check_program_with_env(env, checker.CheckerPoolOptions{
			mode:                  .fast
			checker_count:         4
			has_explicit_checkers: true
		})
		assert w2_diag_sigs(fast.diagnostics) == single_sigs
	}
}

struct W2StealState {
mut:
	done   u64
	steals u64
}

fn w2_steal_worker(worker_id int, env &checker.ProgramEnv, store &checker.TypeStore, rels [5]checker.RelationCache, sym_cache &checker.SharedSymbolCache, mut tracker checker.FilePartTracker, st &W2StealState) {
	mut c := checker.new_checker(env, store, rels, sym_cache, .fast, false, worker_id, unsafe { nil })
	defer {
		c.free()
		$if !gcboehm ? {
			unsafe {
				free(c)
			}
		}
	}
	mut mst := unsafe { st }
	for {
		if part := tracker.steal_part(256) {
			stdatomic.add_u64(&mst.steals, 1)
			mem.ebr_enter_scope()
			c.check_source_file_stolen_part(part, tracker)
			mem.ebr_exit_scope()
			continue
		}
		if stdatomic.load_u64(&mst.done) != 0 {
			break
		}
	}
}

fn test_w2_stolen_part_state_restore_matches_single_threaded() {
	mut lines := []string{cap: 64}
	lines << 'interface RecA { x: number; b: RecB; }'
	lines << 'interface RecB { y: string; a: RecA; }'
	for i in 0 .. 45 {
		if i % 9 == 0 {
			lines << 'export const st_bad_${i}: number = "s_${i}";'
		} else if i % 13 == 0 {
			lines << '// @ts-expect-error mismatch ${i}'
			lines << 'export const st_exp_${i}: string = ${i};'
		} else {
			lines << 'export function st_fn_${i}(n: number): number { return n + ${i}; }'
		}
	}
	src := lines.join('\n') + '\n'
	assert src.len >= 1024 && src.len < 4096
	atoms, sfs, bfs, env := w2_build_env([W2File{
		name: 'stolen_state.ts'
		src:  src
	}], w2_strict_opts())
	defer {
		w2_free_env(atoms, sfs, bfs, env)
	}
	single := checker.check_program_with_env(env, checker.CheckerPoolOptions{
		mode:                  .single_threaded
		checker_count:         1
		has_explicit_checkers: true
	})
	single_sigs := w2_diag_sigs(single.diagnostics)
	assert single_sigs.len > 0

	mut store := checker.new_type_store_sized(true, env.atoms, env.symbols.len + 64)
	mut rels := [5]checker.RelationCache{}
	for i in 0 .. 5 {
		rels[i] = checker.new_relation_cache_sized(true, 512)
	}
	mut sym_cache := checker.new_shared_symbol_cache(env.symbols.len)
	mut tracker := checker.new_file_part_tracker(4)
	tracker.set_env(env)
	mut st := &W2StealState{}
	mut threads := []thread{cap: 3}
	for w in 1 .. 4 {
		threads << spawn w2_steal_worker(w, env, store, rels, sym_cache, mut tracker, st)
	}
	mut owner := checker.new_checker(env, store, rels, sym_cache, .fast, false, 0, unsafe { nil })
	mem.ebr_enter_scope()
	mut got_sigs := []string{}
	for _ in 0 .. 8 {
		stdatomic.store_u64(&st.done, 0)
		d := owner.check_source_file_with_tracker(0, 0, tracker)
		got_sigs = w2_diag_sigs(d)
		unsafe {
			d.free()
		}
		if stdatomic.load_u64(&st.steals) > 0 {
			break
		}
	}
	mem.ebr_exit_scope()
	stdatomic.store_u64(&st.done, 1)
	for th in threads {
		th.wait()
	}
	assert stdatomic.load_u64(&st.steals) > 0
	assert got_sigs == single_sigs

	owner.free()
	for i in 0 .. 5 {
		rels[i].free()
	}
	store.free()
	sym_cache.free()
	tracker.free_extra_part_slots()
	tracker.free()
	$if !gcboehm ? {
		unsafe {
			free(owner)
			free(store)
			free(sym_cache)
			free(tracker)
		}
	}
}
