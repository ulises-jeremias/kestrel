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
	jsdoc_cache                map[u32][]mem.NodeId
	tree                       AstTree
	frozen                     bool
}

pub fn (mut sf SourceFileData) freeze() {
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

pub fn (mut sf SourceFileData) free() {
	sf.tree.free()
}
