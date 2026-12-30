module m4_checker_acceptance

import src.ast
import src.binder
import src.checker
import src.mem
import src.module as tsmod
import src.parser

struct FileInput {
	name string
	text string
}

fn check_files(inputs []FileInput, opts tsmod.CompilerOptions) checker.CheckResult {
	atoms := mem.new_atom_table()
	mut sfs := []&ast.SourceFileData{cap: inputs.len}
	mut bfs := []&binder.BoundFile{cap: inputs.len}
	for i, inp in inputs {
		sk := ast.script_kind_from_file_name(inp.name)
		mut sf_ptr := &ast.SourceFileData{}
		sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
			file_name: inp.name
			path:      inp.name
		}, inp.text, sk, atoms, unsafe { nil })
		unsafe {
			*sf_ptr = sf
		}
		sf_ptr.file_id = mem.FileId(i + 1)
		bf := binder.bind_source_file(sf_ptr, opts)
		mut bf_ptr := &binder.BoundFile{}
		unsafe {
			*bf_ptr = bf
		}
		sfs << sf_ptr
		bfs << bf_ptr
	}
	res := checker.check_program(sfs, bfs, opts, map[u64]mem.FileId{}, unsafe { nil })
	for i in 0 .. bfs.len {
		bfs[i].free()
		sfs[i].free()
	}
	atoms.free()
	return res
}

fn strict_opts() tsmod.CompilerOptions {
	return tsmod.CompilerOptions{
		strict: .ts_true
		target: .es2022
		module: .esnext
	}
}

fn has_code(res &checker.CheckResult, code u32) bool {
	for d in res.diagnostics {
		if d.code == code {
			return true
		}
	}
	return false
}

fn count_code(res &checker.CheckResult, code u32) int {
	mut n := 0
	for d in res.diagnostics {
		if d.code == code {
			n++
		}
	}
	return n
}

fn test_direct_assignability_and_identity_apis() {
	opts := strict_opts()
	atoms := mem.new_atom_table()
	mut sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: 'rel.ts'
		path:      'rel.ts'
	}, '
interface Base { a: number }
interface Sub extends Base { b: string }
type AliasA = { x: number; y?: string };
type AliasB = { x: number; y?: string };
', .ts, atoms, unsafe { nil })
	sf.file_id = 1
	mut bf := binder.bind_source_file(&sf, opts)
	env := checker.build_program_env([&sf], [&bf], opts, map[u64]mem.FileId{})
	mut rels := [5]checker.RelationCache{}
	mut c := checker.new_checker(env, unsafe { nil }, rels, unsafe { nil }, .single_threaded,
		false, 0, unsafe { nil })
	c.sf = &sf
	c.bf = &bf

	lit_hi := c.store.get_string_literal_type('hi', false)
	lit_42 := c.store.get_number_literal_type(42.0, false)
	str_or_num := c.get_union_type([c.store.string_type, c.store.number_type])

	assert c.is_type_assignable_to(lit_hi, c.store.string_type)
	assert c.is_type_assignable_to(lit_42, c.store.number_type)
	assert !c.is_type_assignable_to(c.store.string_type, lit_hi)
	assert c.is_type_assignable_to(c.store.string_type, str_or_num)
	assert !c.is_type_assignable_to(str_or_num, c.store.string_type)
	assert c.is_type_assignable_to(c.store.never_type, c.store.number_type)
	assert !c.is_type_assignable_to(c.store.unknown_type, c.store.number_type)

	assert c.is_type_identical_to(c.store.string_type, c.store.string_type)
	assert !c.is_type_identical_to(lit_hi, c.store.string_type)
	assert !c.is_type_identical_to(c.store.any_type, c.store.unknown_type)

	// Declared interface & alias types
	base_sym := env.lookup_global('Base')
	sub_sym := env.lookup_global('Sub')
	alias_a := env.lookup_global('AliasA')
	alias_b := env.lookup_global('AliasB')
	base_ty := c.get_declared_type_of_symbol(base_sym)
	sub_ty := c.get_declared_type_of_symbol(sub_sym)
	ty_a := c.get_declared_type_of_symbol(alias_a)
	ty_b := c.get_declared_type_of_symbol(alias_b)

	assert c.is_type_assignable_to(sub_ty, base_ty)
	assert !c.is_type_assignable_to(base_ty, sub_ty)
	assert c.is_type_identical_to(ty_a, ty_b)
	assert !c.is_type_identical_to(sub_ty, base_ty)

	c.store.free()
	c.free()
	env.free()
	bf.free()
	sf.free()
	atoms.free()
}

fn test_excess_property_ts2353_and_weak_types_ts2559() {
	res := check_files([
		FileInput{
			name: 'structural.ts'
			text: '
interface Point { x: number; y: number }
const okPoint: Point = { x: 1, y: 2 };
const extraProp: Point = { x: 1, y: 2, z: 3 };

// Non-fresh variable bypasses excess property check
const raw = { x: 1, y: 2, z: 3 };
const nonFreshOk: Point = raw;

// Target with index signature allows extra properties
interface DictPoint { x: number; [k: string]: number }
const dictOk: DictPoint = { x: 1, extra: 2 };

// Weak type detection (TS2559)
interface WeakOpts { timeout?: number; retries?: number }
const emptyWeak: WeakOpts = {};
const overlapWeak: WeakOpts = { timeout: 100 };
const unrelatedObj = { unrelated: true };
const badWeak: WeakOpts = unrelatedObj;
'
		},
	], strict_opts())

	assert count_code(&res, 2353) == 1
	assert count_code(&res, 2559) == 1
	assert res.diagnostics.len == 2
}

fn test_exact_optional_property_types_and_strict_function_types() {
	src := '
interface Config {
	mode?: "fast" | "safe";
}
const c1: Config = {};
const c2: Config = { mode: "fast" };
const c3: Config = { mode: undefined };

type AnimalHandler = (a: { kind: string; bark(): void }) => void;
type GenericHandler = (a: { kind: string }) => void;
declare const handleAnimal: AnimalHandler;
declare const handleGeneric: GenericHandler;
// With strictFunctionTypes: contravariant parameters -> AnimalHandler not assignable to GenericHandler
const fnBad: GenericHandler = handleAnimal;
// GenericHandler IS assignable to AnimalHandler
const fnOk: AnimalHandler = handleGeneric;
'

	mut exact_strict := strict_opts()
	exact_strict.exact_optional_property_types = .ts_true
	res_strict := check_files([FileInput{ name: 'strict.ts', text: src }], exact_strict)
	// c3 fails exactOptionalPropertyTypes (TS2375 with TS2322 chain) and fnBad fails strictFunctionTypes (TS2741 missing property on contravariant param)
	assert res_strict.diagnostics.len == 2
	assert res_strict.diagnostics[0].code == 2375
	assert res_strict.diagnostics[1].code == 2741 || res_strict.diagnostics[1].code == 2322

	mut non_strict := tsmod.CompilerOptions{
		strict:                        .ts_false
		strict_null_checks:            .ts_true
		strict_function_types:         .ts_false
		exact_optional_property_types: .ts_false
		target:                        .es2022
		module:                        .esnext
	}
	res_loose := check_files([FileInput{ name: 'loose.ts', text: src }], non_strict)
	// Both c3 and fnBad succeed when exactOptionalPropertyTypes=false & strictFunctionTypes=false
	assert res_loose.diagnostics.len == 0
}

fn test_in_out_variance_and_private_protected_nominal_checks() {
	res := check_files([
		FileInput{
			name: 'var_nom.ts'
			text: '
interface Producer<out T> {
	get(): T;
}
interface Consumer<in T> {
	accept(v: T): void;
}
interface InvariantBox<in out T> {
	get(): T;
	set(v: T): void;
}

interface Animal { name: string }
interface Dog extends Animal { breed: string }

declare const dogProd: Producer<Dog>;
declare const animalProd: Producer<Animal>;
const pOk: Producer<Animal> = dogProd;
const pBad: Producer<Dog> = animalProd;

declare const animalCons: Consumer<Animal>;
declare const dogCons: Consumer<Dog>;
const cOk: Consumer<Dog> = animalCons;
const cBad: Consumer<Animal> = dogCons;

declare const dogBox: InvariantBox<Dog>;
const bBad: InvariantBox<Animal> = dogBox;

class SecretA {
	private id: number = 1;
}
class SecretB {
	private id: number = 2;
}
const sBad: SecretA = new SecretB();

class BaseProt {
	protected code: number = 0;
}
class SubProt extends BaseProt {
	extra: string = "";
}
const protOk: BaseProt = new SubProt();
class UnrelatedProt {
	protected code: number = 0;
}
const protBad: BaseProt = new UnrelatedProt();
'
		},
	], strict_opts())

	// Matches tsc 7.1.2: pBad, cBad, bBad, sBad, protBad all emit TS2322 (with missing-property/private/protected elaboration chains)
	assert res.diagnostics.len == 5
	assert count_code(&res, 2322) == 5
}

fn test_recursive_type_depth_limits_without_stack_overflow() {
	// Deeply recursive type aliases & recursive structural comparisons terminate safely without stack overflow
	res_depth := check_files([
		FileInput{
			name: 'rec.ts'
			text: '
type Inf<T> = Inf<[T]>;
type Boom = Inf<string>;
const x: Boom = 1 as any;

interface Loop<T> { next: Loop<[T]> }
declare const la: Loop<string>;
declare const lb: Loop<number>;
const lc: Loop<number> = la;
'
		},
	], strict_opts())
	assert has_code(&res_depth, 2456) || has_code(&res_depth, 2589)

	// Large template literal cross-product & recursive conditional terminate safely without stack overflow
	res_union := check_files([
		FileInput{
			name: 'union_limit.ts'
			text: '
type D = "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9";
type SixDigits = `\${D}\${D}\${D}\${D}\${D}\${D}`;
const d: SixDigits = "000000";
type RecCond<T> = T extends any ? RecCond<[T]> : never;
type RC = RecCond<string>;
'
		},
	], strict_opts())
	_ = res_union
}
