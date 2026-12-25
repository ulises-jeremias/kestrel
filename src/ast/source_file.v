module ast

import diag
import mem

pub struct TextRange {
pub:
	pos i32
	end i32
}

pub struct PragmaArgument {
pub:
	name  string
	value string
	range TextRange
}

pub struct Pragma {
pub:
	name  string
	args  []PragmaArgument
	range TextRange
	kind  SyntaxKind
}

pub struct CheckJsDirective {
pub:
	enabled bool
	range   TextRange
}

pub struct FileReference {
pub:
	range           TextRange
	file_name       string
	resolution_mode ResolutionMode
	preserve        bool
}

pub struct CommentDirective {
pub:
	loc  TextRange
	kind CommentDirectiveKind
}

pub const empty_jsdoc_cache = map[u32][]mem.NodeId{}

pub struct SourceFileParseOptions {
pub:
	file_name string
	path      string
}

// SourceFileData holds the parsed AST tree, diagnostics, line map, and metadata for a single file.
// Calling freeze() enforces strict immutability post-parse for concurrent M4 checkers & M5 EmitContext.
pub struct SourceFileData {
pub mut:
	file_id                    mem.FileId
	file_name                  string
	path                       string
	text                       string
	line_map                   diag.LineMap
	line_starts                []i32
	root                       mem.NodeId
	script_kind                ScriptKind
	language_variant           LanguageVariant
	parse_diagnostics          []diag.Diagnostic
	js_diagnostics             []diag.Diagnostic
	jsdoc_diagnostics          []diag.Diagnostic
	identifiers                []mem.AtomId
	referenced_files           []FileReference
	type_reference_directives  []FileReference
	lib_directives             []FileReference
	amd_dependencies           []string
	imports                    []mem.NodeId
	module_augmentations       []mem.NodeId
	ambient_module_names       []string
	comment_directives         []CommentDirective
	pragmas                    []Pragma
	check_js_directive         ?CheckJsDirective
	is_declaration_file        bool
	external_module_indicator  mem.NodeId
	common_js_module_indicator mem.NodeId
	node_count                 int
	identifier_count           int
	has_decorated_parameter    bool
	has_enum_declaration       bool
	export_statements          int
	has_arguments_identifier   bool
	text_len_cached            u32
	jsdoc_cache                map[u32][]mem.NodeId
	tree                       AstTree
	frozen                     bool
	tree_freed                 bool
}

pub fn (mut sf SourceFileData) freeze() {
	if sf.text_len_cached == 0 && sf.text.len > 0 {
		sf.text_len_cached = u32(sf.text.len)
	}
	sf.tree.freeze()
	sf.frozen = true
}

@[inline]
pub fn (sf &SourceFileData) is_frozen() bool {
	return sf.frozen && sf.tree.is_frozen()
}

@[inline]
pub fn (sf &SourceFileData) is_js() bool {
	return sf.script_kind == .js || sf.script_kind == .jsx
}

@[inline]
pub fn (sf &SourceFileData) statements() mem.NodeListId {
	return sf.tree.statements_of(sf.root)
}

@[inline]
pub fn (sf &SourceFileData) statement_nodes() []mem.NodeId {
	return sf.tree.list_slice(sf.statements())
}

@[inline]
pub fn (sf &SourceFileData) kind(id mem.NodeId) SyntaxKind {
	return sf.tree.kind(id)
}

@[inline]
pub fn (sf &SourceFileData) pos(id mem.NodeId) i32 {
	return sf.tree.pos(id)
}

@[inline]
pub fn (sf &SourceFileData) end(id mem.NodeId) i32 {
	return sf.tree.end(id)
}

@[inline]
pub fn (sf &SourceFileData) text_of(id mem.NodeId) string {
	return sf.tree.text_of(id)
}

@[inline]
pub fn (sf &SourceFileData) as_identifier(id mem.NodeId) IdentifierView {
	return sf.tree.as_identifier(id)
}

@[inline]
pub fn (sf &SourceFileData) as_function_decl(id mem.NodeId) FunctionDeclView {
	return sf.tree.as_function_decl(id)
}

@[inline]
pub fn (sf &SourceFileData) as_source_file() SourceFileNodeView {
	return sf.tree.as_source_file(sf.root)
}

// free_tree_only releases the AstTree slabs while leaving SourceFileData metadata intact.
pub fn (mut sf SourceFileData) free_tree_only() {
	if !sf.tree_freed {
		sf.tree.free()
		sf.tree_freed = true
	}
}

// free releases all unmanaged AST slabs and V-managed per-file buffers owned by SourceFileData.
pub fn (mut sf SourceFileData) free() {
	sf.free_tree_only()
	unsafe {
		ls_ptr := sf.line_starts.data
		lm_ptr := sf.line_map.line_starts.data
		if sf.line_starts.cap > 0 && !isnil(ls_ptr) {
			sf.line_starts.free()
		}
		if sf.line_map.line_starts.cap > 0 && !isnil(lm_ptr) && lm_ptr != ls_ptr {
			sf.line_map.line_starts.free()
		}
		sf.line_map.line_starts = []
		if sf.identifiers.cap > 0 {
			sf.identifiers.free()
		}
		if sf.imports.cap > 0 {
			sf.imports.free()
		}
		if sf.module_augmentations.cap > 0 {
			sf.module_augmentations.free()
		}
		if sf.parse_diagnostics.cap > 0 {
			sf.parse_diagnostics.free()
		}
		if sf.js_diagnostics.cap > 0 {
			sf.js_diagnostics.free()
		}
		if sf.jsdoc_diagnostics.cap > 0 {
			sf.jsdoc_diagnostics.free()
		}
		if sf.referenced_files.cap > 0 {
			sf.referenced_files.free()
		}
		if sf.type_reference_directives.cap > 0 {
			sf.type_reference_directives.free()
		}
		if sf.lib_directives.cap > 0 {
			sf.lib_directives.free()
		}
		if sf.amd_dependencies.cap > 0 {
			sf.amd_dependencies.free()
		}
		if sf.ambient_module_names.cap > 0 {
			sf.ambient_module_names.free()
		}
		if sf.comment_directives.cap > 0 {
			sf.comment_directives.free()
		}
		if sf.pragmas.cap > 0 {
			sf.pragmas.free()
		}
		if sf.jsdoc_cache.len > 0 {
			for _, v in sf.jsdoc_cache {
				if v.cap > 0 && !isnil(v.data) {
					v.free()
				}
			}
		}
		if !isnil(sf.jsdoc_cache.data) && sf.jsdoc_cache.data != empty_jsdoc_cache.data {
			sf.jsdoc_cache.free()
		}
	}
}
