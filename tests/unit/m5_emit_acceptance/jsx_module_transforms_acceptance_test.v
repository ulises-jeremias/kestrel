module m5_emit_acceptance

import src.ast
import src.emit
import src.module as tsmod
import src.parser

fn parse_frozen_jsx_mod(file_name string, src string, sk ast.ScriptKind) ast.SourceFileData {
	mut sf := parser.parse_source_file(ast.SourceFileParseOptions{
		file_name: file_name
		path: file_name
	}, src, sk)
	sf.freeze()
	return sf
}

fn test_jsx_react_react_jsx_react_jsxdev_preserve_and_custom_factories() {
	src := '
interface CardProps { title: string; open?: boolean; }
export function Card(props: CardProps) {
	return (
		<section id="main" open {...props}>
			<h1>{props.title}</h1>
			<>Body</>
		</section>
	);
}
'
	mut sf := parse_frozen_jsx_mod('Card.tsx', src, .tsx)
	defer {
		sf.free()
	}

	// 1. react with custom jsxFactory and jsxFragmentFactory
	opts_custom := tsmod.CompilerOptions{
		jsx: .react
		jsx_factory: 'h'
		jsx_fragment_factory: 'Frag'
		target: .es2022
		module: .esnext
	}
	js_custom := emit.emit_source_file_syntax_only(&sf, &opts_custom).emitted_files[0].text
	assert js_custom.contains('h("section"')
	assert js_custom.contains('h("h1"')
	assert js_custom.contains('h(Frag, null, "Body")')
	assert js_custom.contains('id: "main"')
	assert js_custom.contains('open: true')

	// 2. react-jsx with custom jsxImportSource
	opts_auto := tsmod.CompilerOptions{
		jsx: .react_jsx
		jsx_import_source: 'solid-js'
		target: .es2022
		module: .esnext
	}
	js_auto := emit.emit_source_file_syntax_only(&sf, &opts_auto).emitted_files[0].text
	assert js_auto.contains('from "solid-js/jsx-runtime";')
	assert js_auto.contains('_jsxs("section"')
	assert js_auto.contains('_jsx("h1"')
	assert js_auto.contains('_jsx(_Fragment')

	// 3. react-jsxdev -> jsxDEV + jsx-dev-runtime
	opts_dev := tsmod.CompilerOptions{
		jsx: .react_jsxdev
		jsx_import_source: 'react'
		target: .es2022
		module: .esnext
	}
	js_dev := emit.emit_source_file_syntax_only(&sf, &opts_dev).emitted_files[0].text
	assert js_dev.contains('from "react/jsx-dev-runtime";')
	assert js_dev.contains('_jsxDEV("section"')
	assert js_dev.contains('_jsxDEV("h1"')
	assert js_dev.contains('_jsxDEV(_Fragment')

	// 4. preserve -> .jsx extension, keeps JSX tags, erases TS interface/types
	pres_src := 'interface P {}\nconst el = <Box<string> ok>{x}</Box>;'
	mut sf_pres := parse_frozen_jsx_mod('Box.tsx', pres_src, .tsx)
	defer {
		sf_pres.free()
	}
	opts_pres := tsmod.CompilerOptions{
		jsx: .preserve
		target: .esnext
		module: .esnext
	}
	res_pres := emit.emit_source_file_syntax_only(&sf_pres, &opts_pres)
	assert res_pres.paths.js_file_path == 'Box.jsx'
	assert !res_pres.emitted_files[0].text.contains('interface P')
	assert res_pres.emitted_files[0].text.contains('<Box ok>{x}</Box>')
}

fn test_module_transforms_cjs_esm_nodenext_mts_cts_and_rewrite_extensions() {
	src := '
import def, { a as aliasA } from "./a.ts";
import * as sub from "./sub.mts";
import cjsMod = require("./legacy.cts");
export { def as reExported };
export * as nsOut from "./ns.ts";
export const total = def + aliasA + sub.v + cjsMod.k;
export default function main() { return total; }
'
	mut sf := parse_frozen_jsx_mod('entry.ts', src, .ts)
	defer {
		sf.free()
	}

	// 1. CommonJS
	opts_cjs := tsmod.CompilerOptions{
		module: .commonjs
		target: .es2022
		es_module_interop: .ts_true
		rewrite_relative_import_extensions: .ts_true
	}
	cjs := emit.emit_source_file_syntax_only(&sf, &opts_cjs).emitted_files[0].text
	assert cjs.contains('"use strict";')
	assert cjs.contains('Object.defineProperty(exports, "__esModule", { value: true });')
	assert cjs.contains('require("./a.js")')
	assert cjs.contains('require("./sub.mjs")')
	assert cjs.contains('var cjsMod = require("./legacy.cjs");')
	assert cjs.contains('exports.total = void 0;')
	assert cjs.contains('exports.total = ')
	assert cjs.contains('exports.default = main;')

	// 2. esnext with rewriteRelativeImportExtensions
	opts_esm := tsmod.CompilerOptions{
		module: .esnext
		target: .es2022
		rewrite_relative_import_extensions: .ts_true
	}
	esm := emit.emit_source_file_syntax_only(&sf, &opts_esm).emitted_files[0].text
	assert esm.contains('from "./a.js";')
	assert esm.contains('from "./sub.mjs";')
	assert esm.contains('createRequire')
	assert esm.contains('export * as nsOut from "./ns.js";')
	assert esm.contains('export const total =')

	// 3. nodenext with .mts and .cts files
	mts_src := 'import { x } from "./dep.ts";\nexport const m = x;\n'
	mut sf_mts := parse_frozen_jsx_mod('/p/src/index.mts', mts_src, .ts)
	defer {
		sf_mts.free()
	}
	opts_nn := tsmod.CompilerOptions{
		module: .nodenext
		target: .es2022
		rewrite_relative_import_extensions: .ts_true
		out_dir: '/p/dist'
		root_dir: '/p/src'
	}
	res_mts := emit.emit_file(&sf_mts, &opts_nn, none, .all, '/p/src')
	assert res_mts.paths.js_file_path == '/p/dist/index.mjs'
	assert res_mts.emitted_files[0].text.contains('from "./dep.js";')

	cts_src := 'import { y } from "./dep.cts";\nconst z = y;\nexport = z;\n'
	mut sf_cts := parse_frozen_jsx_mod('/p/src/cfg.cts', cts_src, .ts)
	defer {
		sf_cts.free()
	}
	res_cts := emit.emit_file(&sf_cts, &opts_nn, none, .all, '/p/src')
	assert res_cts.paths.js_file_path == '/p/dist/cfg.cjs'
	assert res_cts.emitted_files[0].text.contains('require("./dep.cjs")')
	assert res_cts.emitted_files[0].text.contains('module.exports = z;')
}
