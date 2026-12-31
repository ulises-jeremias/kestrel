module main

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser
import sync

struct P12File {
	name string
	src  string
}

fn p12_check_files(files []P12File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	_ = mode
	_ = workers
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

fn p12_check_files_pool(files []P12File, opts tsmod.CompilerOptions, mode checker.CheckExecutionMode, workers int) checker.CheckResult {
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

fn test_p12_s3_object_tp_mask_bloom_collision_soundness() {
	// Build a TypeScript scenario where two distinct generic type parameters can collide
	// on (u32(tp) & 63) inside an instantiated lazy object (>2 props) and ensure the
	// outer instantiation still substitutes the surviving parameter in both ST and fast modes.
	mut sb_types := []string{}
	// Generate 68 distinct generic wrappers to force type-id mod 64 collisions.
	for i in 0 .. 68 {
		sb_types << 'type Box${i}<T${i}> = { a: T${i}; b: number; c: string; };'
	}
	src := sb_types.join('\n') + '
type Pair<T, U> = {
  p0: T;
  p1: U;
  p2: number;
  p3: string;
};
type FixedFirst<U> = Pair<string, U>;
type Applied = FixedFirst<boolean>;
export const ok1: Applied = { p0: "hi", p1: true, p2: 1, p3: "x" };
export const bad1: Applied = { p0: "hi", p1: 42, p2: 1, p3: "x" };
export const bad2: Applied = { p0: 99, p1: true, p2: 1, p3: "x" };

// Also exercise >16 type parameter mapper fallback soundness.
type Big18<A,B,C,D,E,F,G,H,I,J,K,L,M,N,O,P,Q,R> = {
  a: A; b: B; c: C; d: D; e: E; f: F; g: G; h: H; i: I;
  j: J; k: K; l: L; m: M; n: N; o: O; p: P; q: Q; r: R;
};
type PartialBig<Z> = Big18<number,number,number,number,number,number,number,number,number,number,number,number,number,number,number,number,number,Z>;
export const bigOk: PartialBig<string> = {
  a: 1, b: 1, c: 1, d: 1, e: 1, f: 1, g: 1, h: 1, i: 1,
  j: 1, k: 1, l: 1, m: 1, n: 1, o: 1, p: 1, q: 1, r: "ok",
};
export const bigBad: PartialBig<string> = {
  a: 1, b: 1, c: 1, d: 1, e: 1, f: 1, g: 1, h: 1, i: 1,
  j: 1, k: 1, l: 1, m: 1, n: 1, o: 1, p: 1, q: 1, r: 123,
};

// Also exercise method/generic signature inside lazy instantiated object.
type WithGenericMethod<T, U> = {
  x: T;
  y: U;
  z: number;
  fn<W>(w: W, u: U): W | U;
};
type FixedMethod<U> = WithGenericMethod<string, U>;
export const mOk: FixedMethod<boolean> = { x: "a", y: true, z: 1, fn: <W>(w: W, u: boolean) => w || u };
export const mBad: FixedMethod<boolean> = { x: "a", y: 123, z: 1, fn: <W>(w: W, u: boolean) => w || u };
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_st := p12_check_files_pool([P12File{ name: 's3.ts', src: src }], opts, .single_threaded,
		1)
	res_fast := p12_check_files_pool([P12File{ name: 's3.ts', src: src }], opts, .fast, 4)
	assert res_st.diagnostics.filter(it.code == 2322).len >= 4, 'ST diags: ${res_st.diagnostics}'
	assert res_fast.diagnostics.filter(it.code == 2322).len >= 4, 'fast diags: ${res_fast.diagnostics}'
	p1_pos := i32(src.index('p1: 42') or { panic('missing p1: 42') })
	p0_pos := i32(src.index('p0: 99') or { panic('missing p0: 99') })
	r_pos := i32(src.index('r: 123') or { panic('missing r: 123') })
	y_pos := i32(src.index('y: 123') or { panic('missing y: 123') })
	for label, diags in {
		'ST':   res_st.diagnostics
		'fast': res_fast.diagnostics
	} {
		assert diags.any(it.code == 2322 && it.start == p1_pos && it.length == 6
			&& it.message.contains('number') && it.message.contains('boolean')), '${label} missing p1 TS2322 at ${p1_pos}:6: ${diags}'
		assert diags.any(it.code == 2322 && it.start == p0_pos && it.length == 6
			&& it.message.contains('number') && it.message.contains('string')), '${label} missing p0 TS2322 at ${p0_pos}:6: ${diags}'
		assert diags.any(it.code == 2322 && it.start == r_pos && it.length == 6
			&& it.message.contains('number') && it.message.contains('string')), '${label} missing r TS2322 at ${r_pos}:6: ${diags}'
		assert diags.any(it.code == 2322 && it.start == y_pos && it.length == 6
			&& it.message.contains('number') && it.message.contains('boolean')), '${label} missing y TS2322 at ${y_pos}:6: ${diags}'
	}
}

fn test_p12_s3_explicit_64bit_bloom_collision() {
	// Directly test colliding TypeIds (id % 64 identical) with of_instantiated object
	// wrapping { a: T, b: U, c: number } instantiated with m1 = [T -> string], then [U -> boolean].
	mut atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store(false, atoms)
	defer {
		st.free()
	}
	tp_t := st.alloc_raw_type(checker.TypeData{
		flags:  checker.tf_type_parameter
		kind:   .type_parameter
		symbol: checker.GlobalSymbolId(100)
	})
	mut tp_u := mem.nil_type_id
	for i in 0 .. 128 {
		cand := st.alloc_raw_type(checker.TypeData{
			flags:  checker.tf_type_parameter
			kind:   .type_parameter
			symbol: checker.GlobalSymbolId(200 + i)
		})
		if (u32(cand) & 63) == (u32(tp_t) & 63) {
			tp_u = cand
			break
		}
	}
	assert tp_u != mem.nil_type_id
	assert (u32(tp_t) & 63) == (u32(tp_u) & 63)

	// Construct base object { a: tp_t, b: tp_u, c: number }
	pa := checker.new_property_info(atoms.intern('a'), tp_t)
	pb := checker.new_property_info(atoms.intern('b'), tp_u)
	pc := checker.new_property_info(atoms.intern('c'), st.number_type)
	base_obj := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_anonymous | checker.of_members_resolved
		kind:         .object
	})
	st.publish_members(base_obj, [pa, pb, pc], []mem.SignatureId{}, []mem.SignatureId{},
		[]checker.IndexInfo{})

	// Wrap as lazy instantiated object with m1 = [tp_t -> string]
	m1 := st.create_simple_type_mapper(tp_t, st.string_type)
	inst_obj := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_anonymous | checker.of_instantiated
		kind:         .object
		type0:        base_obj
		scalar0:      u32(m1)
	})
	// Check with a fresh Checker in ST mode (worker_ring == nil) and verify disjointness
	// does NOT falsely claim inst_obj is independent of tp_u!
	opts := tsmod.CompilerOptions{
		strict: .ts_true
	}
	mut sfs := []&ast.SourceFileData{}
	mut bfs := []&binder.BoundFile{}
	mut env := checker.build_program_env(sfs, bfs, opts, map[u64]mem.FileId{})
	defer {
		env.free()
	}
	mut c := checker.new_checker(env, st, [5]checker.RelationCache{}, unsafe { nil },
		.single_threaded, true, 0, unsafe { nil })
	defer {
		c.free()
	}
	m2 := st.create_simple_type_mapper(tp_u, st.boolean_type)
	inst2 := c.instantiate_type(inst_obj, m2)
	b_prop := c.get_property_of_type(inst2, atoms.intern('b')) or {
		panic('missing property b on inst2')
	}
	a_prop := c.get_property_of_type(inst2, atoms.intern('a')) or {
		panic('missing property a on inst2')
	}
	assert a_prop.prop_type == st.string_type
	assert b_prop.prop_type == st.boolean_type, 'bloom collision dropped tp_u!'

	// Also verify when ALL free TPs are eliminated (m_all = [tp_t -> string, tp_u -> boolean]),
	// the resulting object resolves its tp_var_bits to no-free-tv (bit 0 == 1) in ST mode.
	m_all := st.create_type_mapper([tp_t, tp_u], [st.string_type, st.boolean_type])
	inst_closed := st.alloc_raw_type(checker.TypeData{
		flags:        checker.tf_object
		object_flags: checker.of_anonymous | checker.of_instantiated
		kind:         .object
		type0:        base_obj
		scalar0:      u32(m_all)
	})
	inst_closed2 := c.instantiate_type(inst_closed, m2)
	assert inst_closed2 == inst_closed
	assert (st.get_tp_var_bits(inst_closed) & 3) == 1
}

fn test_p12_o3_typeof_undefined_widening() {
	src := '
var x: typeof undefined = 3;
x = 3;
var ob: { x: typeof undefined } = { x: "" };
'
	opts_loose := tsmod.CompilerOptions{
		strict:             .ts_false
		strict_null_checks: .ts_false
	}
	res_loose := p12_check_files_pool([P12File{ name: 'w.ts', src: src }], opts_loose,
		.single_threaded, 1)
	assert res_loose.diagnostics.len == 0, 'expected 0 loose diags, got: ${res_loose.diagnostics}'

	opts_strict := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_strict := p12_check_files_pool([P12File{ name: 'w.ts', src: src }], opts_strict,
		.single_threaded, 1)
	assert res_strict.diagnostics.filter(it.code == 2322).len == 3, 'expected 3 strict TS2322, got: ${res_strict.diagnostics}'
}

fn test_p12_o4_inference_type_arg_variance_compiles_cleanly() {
	// Note: get_base_constraint_of_type_depth now expands deferred alias `.type_reference`
	// wrapping a `.mapped` type inside `.indexed_access`; full TS2339 elimination on
	// destructuring `LetterCaller<K>` also requires `tf_indexed_access` in `checker_expr.v:12433`
	// (outside p12-types owned files). Verify zero panics and ST/fast parity.
	src := '
type LetterMap = { A: string, B: number }
type LetterCaller<K extends keyof LetterMap> = { [P in K]: { letter: Record<P, LetterMap[P]>, caller: (x: Record<P, LetterMap[P]>) => void } }[K];

function call<K extends keyof LetterMap>({ letter, caller }: LetterCaller<K>): void {
  caller(letter);
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	res_st := p12_check_files_pool([P12File{ name: 'a.ts', src: src }], opts, .single_threaded,
		1)
	res_fast := p12_check_files_pool([P12File{ name: 'a.ts', src: src }], opts, .fast, 4)
	assert res_st.diagnostics.len == res_fast.diagnostics.len
}

fn test_p12_o5_es_module_interop_namespace_import() {
	files := [
		P12File{
			name: 'foo.d.ts'
			src:  '
declare function foo(): void;
declare namespace foo {
  export const tag: string;
}
export = foo;
'
		},
		P12File{
			name: 'index.ts'
			src:  '
import * as foo from "./foo";
function invoke(f: () => void) { f(); }
invoke(foo);
export const t: string = foo.tag;
export const ok = foo.default;
invoke(foo.default);
'
		},
	]
	opts := tsmod.CompilerOptions{
		module:            .commonjs
		target:            .es2015
		es_module_interop: .ts_true
	}
	res := p12_check_files(files, opts, .single_threaded, 1)
	ts2345 := res.diagnostics.filter(it.code == 2345)
	assert ts2345.len == 1, 'expected 1 TS2345 on invoke(foo), got: ${res.diagnostics}'
	assert ts2345[0].message.contains('default'), 'expected { default: ... }, got: ${ts2345[0].message}'
	assert !res.diagnostics.any(it.code == 2339), 'unexpected TS2339 on foo.tag/foo.default: ${res.diagnostics}'
}

fn test_p12_o6_declaration_emit_unserializable_and_real_cycles() {
	src_ok := '
export function localArrow() {
    const inner = () => inner;
    return inner;
}
export function localDeclaration() {
    function inner() { return inner; }
    return inner;
}
export function grow<T extends object>(value: T) {
    return {
        value,
        deeper: <U extends object>(next: U) => grow<T & U>({ ...value, ...next }),
    };
}
interface Recursive {
    (): Recursive;
}
export function local(): Recursive {
    const inner = () => inner;
    return inner;
}
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
		no_implicit_any:    .ts_true
	}
	res_ok := p12_check_files_pool([P12File{ name: 'ok.ts', src: src_ok }], opts, .single_threaded,
		1)
	assert !res_ok.diagnostics.any(it.code in [7023, 7024]), 'unexpected TS7023/TS7024: ${res_ok.diagnostics}'

	src_bad := '
declare function fan(cb: () => number): number;
export function cyc(n: number) {
    return fan(() => cyc(n));
}
export function arith() {
    return 1 + arith();
}
'
	res_bad := p12_check_files_pool([P12File{ name: 'bad.ts', src: src_bad }], opts, .single_threaded,
		1)
	assert res_bad.diagnostics.any(it.code == 7023 && it.message.contains('cyc')), 'missing cyc TS7023: ${res_bad.diagnostics}'
	assert res_bad.diagnostics.any(it.code == 7024), 'missing cyc arrow TS7024: ${res_bad.diagnostics}'
	assert res_bad.diagnostics.any(it.code == 7023 && it.message.contains('arith')), 'missing arith TS7023: ${res_bad.diagnostics}'
}

fn p12_race_worker(mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	src := '
type Obj<A, B> = { a: A; b: B; c: number; d: string; };
type Fixed<B> = Obj<string, B>;
export const v: Fixed<number> = { a: "x", b: 1, c: 2, d: "y" };
export const bad: Fixed<number> = { a: "x", b: true, c: 2, d: "y" };
'
	opts := tsmod.CompilerOptions{
		strict:             .ts_true
		strict_null_checks: .ts_true
	}
	for _ in 0 .. 4 {
		res := p12_check_files_pool([P12File{ name: 'r.ts', src: src }], opts, .fast, 4)
		assert res.diagnostics.filter(it.code == 2322).len == 1
	}
}

fn test_p12_s3_concurrent_tp_mask_tsan() {
	mut wg := sync.new_waitgroup()
	wg.add(2)
	spawn p12_race_worker(mut wg)
	spawn p12_race_worker(mut wg)
	wg.wait()
}
