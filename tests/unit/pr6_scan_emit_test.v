module main

import src.ast
import src.emit
import src.mem
import src.module as tsmod
import src.parser
import src.scanner

fn test_pr6_scanner_long_ascii_identifier_boundaries() {
	mut atoms := mem.new_preseeded_atom_table()
	defer {
		atoms.free()
	}
	lengths := [1, 7, 8, 9, 15, 16, 17, 18, 24, 31, 32, 33, 47, 48, 49, 64, 65, 96]
	for len in lengths {
		mut ident := []u8{cap: len}
		for i in 0 .. len {
			ident << match i % 4 {
				0 { u8(`a` + (i % 26)) }
				1 { u8(`A` + (i % 26)) }
				2 { u8(`0` + (i % 10)) }
				else {
					if i % 8 == 3 { `_` } else { `$` }
				}
			}
		}
		if ident[0] >= `0` && ident[0] <= `9` {
			ident[0] = `z`
		}
		name := ident.bytestr()

		// 1) Followed by `;` (mid-buffer)
		src1 := 'const ${name} = 1;'
		mut sc1 := scanner.new_scanner(src1, .standard, .es_next, atoms)
		assert sc1.scan() == .const_keyword
		assert sc1.scan() == .identifier
		assert sc1.token_value() == name
		assert sc1.scan() == .equals_token

		// 2) At exact EOF (tail < 16 / >= 8 bytes)
		mut sc2 := scanner.new_scanner(name, .standard, .es_next, atoms)
		assert sc2.scan() == .identifier
		assert sc2.token_value() == name
		assert sc2.scan() == .end_of_file

		// 3) Trailing unicode escape inside long identifier
		src3 := '${name}\\u0058 + 1'
		mut sc3 := scanner.new_scanner(src3, .standard, .es_next, atoms)
		assert sc3.scan() == .identifier
		assert sc3.token_value() == '${name}X'
		assert sc3.scan() == .plus_token
	}
}

fn test_pr6_emit_commonjs_class_jsx_printer_parity() {
	src := '
import defMod, { a as b } from "./dep-1.file";
import defOnly from "./only-def";
import * as ns from "./ns-mod";
export const x: number = 1, y: string = "hello\\nworld\\"test";
export const tplFn = (a: string, b: number) => `hi \${a} mid \${b}!`;
export function fnA() { return b + defMod + defOnly + ns.val; }
export default class MyCls {
	static count = 2;
	label = "abc";
	render() { return x; }
}
const jsxCode = "<div a=1><span>hi</span></div>";
'
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: '/proj/src/mod.ts'
		path:      '/proj/src/mod.ts'
	}, src, .ts)
	defer {
		sf.free()
	}
	opts := tsmod.CompilerOptions{
		target:            .es2015
		module:            .commonjs
		es_module_interop: .ts_true
		strict:            .ts_true
		declaration:       .ts_true
	}
	res := emit.emit_file(&sf, &opts, none, .all, '/proj/src')
	assert res.emitted_files.len == 2
	js_out := res.emitted_files[0].text
	dts_out := res.emitted_files[1].text
	assert js_out.contains('"use strict";')
	assert js_out.contains('Object.defineProperty(exports, "__esModule", { value: true });')
	assert js_out.contains('exports.x = exports.y = exports.tplFn = void 0;')
	assert js_out.contains('exports.fnA = fnA;')
	assert js_out.contains('exports.default = MyCls;')
	assert js_out.contains('hello\\nworld\\"test')
	assert js_out.contains('dep_1_1 = __importStar(require("./dep-1.file"))')
	assert js_out.contains('__importDefault(require("./only-def"))')
	assert js_out.contains('const tplFn = (a, b) => `hi \${a} mid \${b}!`;')
	assert js_out.contains('exports.tplFn = tplFn;')
	assert dts_out.contains('export declare const x: number, y: string;')
	assert dts_out.contains('export default declare class MyCls')

	// Printer.print_file path (text_and_free) + JSX preserve
	jsx_src := 'export const App = <View x="1"><span>ok</span></View>;'
	mut jsf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: '/proj/src/app.tsx'
		path:      '/proj/src/app.tsx'
	}, jsx_src, .tsx)
	defer {
		jsf.free()
	}
	jsx_opts := tsmod.CompilerOptions{
		target: .esnext
		module: .esnext
		jsx:    .preserve
	}
	jres := emit.emit_file(&jsf, &jsx_opts, none, .js, '/proj/src')
	assert jres.emitted_files.len == 1
	assert jres.emitted_files[0].text.contains('<View x="1"><span>ok</span></View>')

	mut ctx := emit.new_emit_context(&jsf)
	defer {
		ctx.free()
	}
	mut p := emit.new_printer(ctx, emit.PrinterOptions{}, '', '', false)
	printed := p.print_file(jsf.root)
	assert printed.contains('<View x="1"><span>ok</span></View>')
}
