module main

import os
import src.ast
import src.binder
import src.mem
import src.module as tsmod
import src.parser
import src.program

fn parse_and_bind_pr0(file_name string, src string, sk ast.ScriptKind) (ast.SourceFileData, binder.BoundFile, &mem.AtomTable) {
	mut atoms := mem.new_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: file_name
		path:      '/proj/${file_name}'
	}, src, sk, atoms, unsafe { nil })
	bf := binder.bind_source_file(&sf, tsmod.CompilerOptions{})
	return sf, bf, atoms
}

fn find_ident_rec(sf &ast.SourceFileData, node mem.NodeId, name string, target_line int) mem.NodeId {
	if node == mem.nil_node_id {
		return mem.nil_node_id
	}
	if sf.kind(node) == .identifier && sf.tree.identifier_text(node) == name {
		pos := int(sf.pos(node))
		mut line := 1
		for p := 0; p < pos && p < sf.text.len; p++ {
			if sf.text[p] == `\n` {
				line++
			}
		}
		if line == target_line {
			return node
		}
	}
	mut found := mem.nil_node_id
	mut found_ptr := &found
	ast.for_each_child(&sf.tree, node, fn [sf, name, target_line, found_ptr] (child mem.NodeId) bool {
		res := find_ident_rec(sf, child, name, target_line)
		if res != mem.nil_node_id {
			unsafe {
				*found_ptr = res
			}
			return true
		}
		return false
	})
	return found
}

fn find_first_ident_at_line(sf &ast.SourceFileData, name string, target_line int) mem.NodeId {
	return find_ident_rec(sf, sf.root, name, target_line)
}

fn test_pr0_nameresolver_commonjs_locals_and_export_alias_non_leak() {
	// 1. CommonJS file (require without ES import/export) resolves top-level locals
	cjs_src := '
const dep = require("./dep");
type LocalAlias = number;
const localVal: LocalAlias = 42;
'
	mut sf1, mut bf1, mut atoms1 := parse_and_bind_pr0('cjs.ts', cjs_src, .ts)
	defer {
		bf1.free()
		sf1.free()
		atoms1.free()
	}
	assert bf1.is_external_or_commonjs_module()
	assert !bf1.is_external_module()
	nr1 := binder.new_name_resolver(&bf1, tsmod.CompilerOptions{}, binder.nil_symbol_table_id)
	type_ref_loc := find_first_ident_at_line(&sf1, 'LocalAlias', 4)
	assert type_ref_loc != mem.nil_node_id
	resolved_type := nr1.resolve(type_ref_loc, 'LocalAlias', binder.sym_type | binder.sym_alias)
	assert resolved_type != mem.nil_symbol_id
	assert (bf1.get_symbol(resolved_type).flags & binder.sym_type_alias) != 0

	// 2. Re-export aliases (export { X } from / export * as NS from) must NOT leak into local file scope
	reexp_src := '
export { HiddenVal } from "./other";
export * as HiddenNS from "./other";
export { Route as MergedFactory } from "./b";
export declare namespace MergedFactory {
	export type Options = { enabled: boolean };
}
const probe1 = HiddenVal;
const probe2 = HiddenNS;
const probe3: MergedFactory.Options = { enabled: true };
'
	mut sf2, mut bf2, mut atoms2 := parse_and_bind_pr0('reexp.ts', reexp_src, .ts)
	defer {
		bf2.free()
		sf2.free()
		atoms2.free()
	}
	nr2 := binder.new_name_resolver(&bf2, tsmod.CompilerOptions{}, binder.nil_symbol_table_id)
	p1 := find_first_ident_at_line(&sf2, 'HiddenVal', 8)
	p2 := find_first_ident_at_line(&sf2, 'HiddenNS', 9)
	p3 := find_first_ident_at_line(&sf2, 'MergedFactory', 10)
	assert p1 != mem.nil_node_id && p2 != mem.nil_node_id && p3 != mem.nil_node_id
	assert nr2.resolve(p1, 'HiddenVal', binder.sym_value | binder.sym_alias) == mem.nil_symbol_id
	assert nr2.resolve(p2, 'HiddenNS', binder.sym_value | binder.sym_alias) == mem.nil_symbol_id
	merged_sym := nr2.resolve(p3, 'MergedFactory', binder.sym_namespace | binder.sym_alias)
	assert merged_sym != mem.nil_symbol_id
	assert (bf2.get_symbol(merged_sym).flags & binder.sym_namespace_module) != 0
}

fn test_pr0_nameresolver_decorator_and_export_specifier_scope() {
	src := '
export {};
type T = number;
declare function dec(x: any): any;
const outerY = 1;
@dec(1 as T)
class C<T> {
	method(@dec(outerY) x: any, outerY: any) {}
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_pr0('dec.ts', src, .ts)
	defer {
		bf.free()
		sf.free()
		atoms.free()
	}
	nr := binder.new_name_resolver(&bf, tsmod.CompilerOptions{}, binder.nil_symbol_table_id)

	// Inside @dec(1 as T), T must resolve to top-level `type T = number` (not class C's type parameter T)
	t_in_dec := find_first_ident_at_line(&sf, 'T', 6)
	assert t_in_dec != mem.nil_node_id
	t_sym := nr.resolve(t_in_dec, 'T', binder.sym_type | binder.sym_alias)
	assert t_sym != mem.nil_symbol_id
	assert (bf.get_symbol(t_sym).flags & binder.sym_type_alias) != 0
	assert (bf.get_symbol(t_sym).flags & binder.sym_type_parameter) == 0

	// Inside method(@dec(outerY) x, outerY), outerY in @dec must resolve to top-level const, not parameter
	y_in_dec := find_first_ident_at_line(&sf, 'outerY', 8)
	assert y_in_dec != mem.nil_node_id
	y_sym := nr.resolve(y_in_dec, 'outerY', binder.sym_value | binder.sym_alias)
	assert y_sym != mem.nil_symbol_id
	assert (bf.get_symbol(y_sym).flags & binder.sym_block_scoped_variable) != 0
}

fn test_pr0_program_option_vs_syntactic_and_bind_diagnostic_gating() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_pr0_diag_gate_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	os.mkdir_all(tmp) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}

	// Case 1: removed option (target=es5 -> TS5108) + syntactic error -> only syntactic error emitted
	f_syn := os.join_path(tmp, 'syn.ts')
	os.write_file(f_syn, 'const x = ;\n') or { panic(err) }
	mut p1 := program.create_program(program.ProgramOptions{
		root_names:  [f_syn]
		options:     tsmod.CompilerOptions{
			target:         .es5
			no_emit:        .ts_true
			no_lib:         .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	d1 := p1.check_and_emit(false)
	assert d1.len >= 1
	assert d1.all(it.code != 5108)
	assert d1.any(it.code == 1109)
	p1.free()

	// Case 2: removed option (target=es5 -> TS5108) + bind error (for var let of -> TS1212) -> only TS5108
	f_bind := os.join_path(tmp, 'bind_err.ts')
	os.write_file(f_bind, 'for (var let of [1, 2, 3]) {}\n') or { panic(err) }
	mut p2 := program.create_program(program.ProgramOptions{
		root_names:  [f_bind]
		options:     tsmod.CompilerOptions{
			target:         .es5
			no_emit:        .ts_true
			no_lib:         .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	d2 := p2.check_and_emit(false)
	assert d2.len == 1
	assert d2[0].code == 5108
	p2.free()

	// Case 3: --noCheck suppresses bind_diagnostics even without drop_slabs_on_no_check
	f_nc := os.join_path(tmp, 'nc_bind.ts')
	os.write_file(f_nc, 'for (var let of [1, 2, 3]) {}\n') or { panic(err) }
	mut p3 := program.create_program(program.ProgramOptions{
		root_names:  [f_nc]
		options:     tsmod.CompilerOptions{
			target:         .es2015
			no_check:       .ts_true
			no_emit:        .ts_true
			no_lib:         .ts_true
			skip_lib_check: .ts_true
		}
		current_dir: tmp
	})
	d3 := p3.check_and_emit(false)
	assert d3.len == 0
	p3.free()
}

fn test_pr0_trace_resolution_deterministic_order() {
	tmp := os.join_path(os.temp_dir(), 'kestrel_pr0_trace_${os.getpid()}')
	os.rmdir_all(tmp) or {}
	at_react := os.join_path(tmp, 'node_modules', '@types', 'react')
	os.mkdir_all(at_react) or { panic(err) }
	defer {
		os.rmdir_all(tmp) or {}
	}
	idx_dts := os.join_path(at_react, 'index.d.ts')
	jsx_rt := os.join_path(at_react, 'jsx-runtime.d.ts')
	os.write_file(os.join_path(at_react, 'package.json'), '{"name":"@types/react","version":"0.0.1","main":"","types":"index.d.ts"}\n') or {
		panic(err)
	}
	os.write_file(idx_dts, 'declare namespace JSX { interface IntrinsicElements { [x: string]: any; } }\n') or {
		panic(err)
	}
	os.write_file(jsx_rt, "import './';\n") or { panic(err) }
	entry := os.join_path(tmp, 'file.tsx')
	os.write_file(entry, 'export const a = <div></div>;\n') or { panic(err) }

	for _ in 0 .. 3 {
		mut p := program.create_program(program.ProgramOptions{
			root_names:  [entry, idx_dts, jsx_rt]
			options:     tsmod.CompilerOptions{
				target:            .es2015
				jsx:               .react_jsx
				module:            .nodenext
				module_resolution: .nodenext
				trace_resolution:  .ts_true
				no_emit:           .ts_true
				no_lib:            .ts_true
				skip_lib_check:    .ts_true
			}
			current_dir: tmp
		})
		joined := p.trace_lines.join('\n')
		assert joined.contains('exists according to earlier cached lookups')
		p.free()
	}
}
