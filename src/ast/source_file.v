module ast

import diag
import mem

#include "@VMODROOT/src/ast/ast_atomics.h"

fn C.kestrel_ast_claim_tree_freed(p &bool) bool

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
pub mut:
	target_line int = -1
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
pub fn (sf &SourceFileData) source_len() int {
	if sf.text_len_cached > 0 {
		return int(sf.text_len_cached)
	}
	return sf.text.len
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

@[inline]
fn (mut sf SourceFileData) claim_and_free_tree() bool {
	if unsafe { C.kestrel_ast_claim_tree_freed(&sf.tree_freed) } {
		sf.tree.free()
		return true
	}
	return false
}

// free_tree_only releases the AstTree slabs while leaving SourceFileData metadata intact.
pub fn (mut sf SourceFileData) free_tree_only() {
	sf.claim_and_free_tree()
}

// free_post_check_leaf releases the AstTree slabs, optional heap source text, and parse/directive arrays
// for a checked leaf external module, while preserving line_starts/line_map/file_name for diagnostics.
// Safe to call prior to SourceFileData.free().
pub fn (mut sf SourceFileData) free_post_check_leaf(clear_text bool) {
	if !sf.claim_and_free_tree() {
		return
	}
	unsafe {
		if sf.identifiers.cap > 0 {
			sf.identifiers.free()
			sf.identifiers = []mem.AtomId{}
		}
		if sf.imports.cap > 0 {
			sf.imports.free()
			sf.imports = []mem.NodeId{}
		}
		if sf.module_augmentations.cap > 0 {
			sf.module_augmentations.free()
			sf.module_augmentations = []mem.NodeId{}
		}
		if sf.parse_diagnostics.cap > 0 {
			sf.parse_diagnostics.free()
			sf.parse_diagnostics = []diag.Diagnostic{}
		}
		if sf.js_diagnostics.cap > 0 {
			sf.js_diagnostics.free()
			sf.js_diagnostics = []diag.Diagnostic{}
		}
		if sf.jsdoc_diagnostics.cap > 0 {
			sf.jsdoc_diagnostics.free()
			sf.jsdoc_diagnostics = []diag.Diagnostic{}
		}
		if sf.referenced_files.cap > 0 {
			sf.referenced_files.free()
			sf.referenced_files = []FileReference{}
		}
		if sf.type_reference_directives.cap > 0 {
			sf.type_reference_directives.free()
			sf.type_reference_directives = []FileReference{}
		}
		if sf.lib_directives.cap > 0 {
			sf.lib_directives.free()
			sf.lib_directives = []FileReference{}
		}
		if sf.amd_dependencies.cap > 0 {
			sf.amd_dependencies.free()
			sf.amd_dependencies = []string{}
		}
		if sf.ambient_module_names.cap > 0 {
			sf.ambient_module_names.free()
			sf.ambient_module_names = []string{}
		}
		if sf.comment_directives.cap > 0 {
			sf.comment_directives.free()
			sf.comment_directives = []CommentDirective{}
		}
		if sf.pragmas.cap > 0 {
			sf.pragmas.free()
			sf.pragmas = []Pragma{}
		}
		if sf.jsdoc_cache.len > 0 {
			for _, v in sf.jsdoc_cache {
				if v.cap > 0 && !isnil(v.data) {
					v.free()
				}
			}
			sf.jsdoc_cache.free()
			sf.jsdoc_cache = empty_jsdoc_cache
		}
		if sf.text_len_cached == 0 && sf.text.len > 0 {
			sf.text_len_cached = u32(sf.text.len)
		}
		if clear_text && sf.text.len > 0 && !sf.file_name.contains('__kestrel_builtin_lib__') {
			sf.text.free()
			sf.text = ''
		}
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
		sf.line_starts = []
		if sf.line_map.line_starts.cap > 0 && !isnil(lm_ptr) && lm_ptr != ls_ptr {
			sf.line_map.line_starts.free()
		}
		sf.line_map.line_starts = []
		if sf.identifiers.cap > 0 {
			sf.identifiers.free()
			sf.identifiers = []mem.AtomId{}
		}
		if sf.imports.cap > 0 {
			sf.imports.free()
			sf.imports = []mem.NodeId{}
		}
		if sf.module_augmentations.cap > 0 {
			sf.module_augmentations.free()
			sf.module_augmentations = []mem.NodeId{}
		}
		if sf.parse_diagnostics.cap > 0 {
			sf.parse_diagnostics.free()
			sf.parse_diagnostics = []diag.Diagnostic{}
		}
		if sf.js_diagnostics.cap > 0 {
			sf.js_diagnostics.free()
			sf.js_diagnostics = []diag.Diagnostic{}
		}
		if sf.jsdoc_diagnostics.cap > 0 {
			sf.jsdoc_diagnostics.free()
			sf.jsdoc_diagnostics = []diag.Diagnostic{}
		}
		if sf.referenced_files.cap > 0 {
			sf.referenced_files.free()
			sf.referenced_files = []FileReference{}
		}
		if sf.type_reference_directives.cap > 0 {
			sf.type_reference_directives.free()
			sf.type_reference_directives = []FileReference{}
		}
		if sf.lib_directives.cap > 0 {
			sf.lib_directives.free()
			sf.lib_directives = []FileReference{}
		}
		if sf.amd_dependencies.cap > 0 {
			sf.amd_dependencies.free()
			sf.amd_dependencies = []string{}
		}
		if sf.ambient_module_names.cap > 0 {
			sf.ambient_module_names.free()
			sf.ambient_module_names = []string{}
		}
		if sf.comment_directives.cap > 0 {
			sf.comment_directives.free()
			sf.comment_directives = []CommentDirective{}
		}
		if sf.pragmas.cap > 0 {
			sf.pragmas.free()
			sf.pragmas = []Pragma{}
		}
		if sf.jsdoc_cache.len > 0 {
			for _, v in sf.jsdoc_cache {
				if v.cap > 0 && !isnil(v.data) {
					v.free()
				}
			}
			sf.jsdoc_cache.free()
			sf.jsdoc_cache = empty_jsdoc_cache
		}
	}
}
