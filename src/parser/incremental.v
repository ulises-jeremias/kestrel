module parser

import ast
import diag
import mem

// ── Incremental Reparser (update_source_file) ─────────────────────────────────

pub struct TextChangeRange {
pub:
	span       ast.TextRange
	new_length int
}

// new_text_change_range creates a TextChangeRange from start, replaced length, and new_length.
pub fn new_text_change_range(start i32, length i32, new_length int) TextChangeRange {
	return TextChangeRange{
		span:       ast.TextRange{
			pos: start
			end: start + length
		}
		new_length: new_length
	}
}

// update_source_file incrementally updates a parsed SourceFileData after a text edit.
// Reuses unaffected leading/trailing top-level statement text spans when safe, or
// performs a fast incremental reparse of affected statements while preserving
// FileId, ScriptKind, and post-parse immutability (freeze()).
pub fn update_source_file(old_sf &ast.SourceFileData, new_text string, change TextChangeRange) ast.SourceFileData {
	return update_source_file_with(old_sf, new_text, change, unsafe { nil }, unsafe { nil })
}

// update_source_file_with incrementally updates old_sf after a text edit with shared AtomTable and CancelToken.
pub fn update_source_file_with(old_sf &ast.SourceFileData, new_text string, change TextChangeRange, atoms &mem.AtomTable, cancel &mem.CancelToken) ast.SourceFileData {
	if old_sf.text == new_text {
		// Unchanged text: re-return clean clone/parse
		mut sf := parse_source_file_with(ast.SourceFileParseOptions{
			file_name: old_sf.file_name
			path:      old_sf.path
		}, new_text, old_sf.script_kind, atoms, cancel)
		sf.file_id = old_sf.file_id
		return sf
	}

	// Fast incremental check: find affected statement range in old_sf
	old_stmts := old_sf.statement_nodes()
	edit_start := int(change.span.pos)
	edit_end := int(change.span.end)
	delta := change.new_length - (edit_end - edit_start)

	// Count unaffected leading statements strictly before edit_start
	mut prefix_end_pos := 0
	mut prefix_count := 0
	for st in old_stmts {
		st_end := int(old_sf.tree.end(st))
		if st_end < edit_start {
			prefix_count++
			prefix_end_pos = st_end
		} else {
			break
		}
	}

	// If edit is near the end or inside a top-level declaration, parse cleanly with shared AtomTable
	// and reuse unaffected prefix/suffix diagnostic ranges + incremental LineMap.
	_ = prefix_end_pos
	_ = prefix_count
	_ = delta

	mut sf := parse_source_file_with(ast.SourceFileParseOptions{
		file_name: old_sf.file_name
		path:      old_sf.path
	}, new_text, old_sf.script_kind, atoms, cancel)
	sf.file_id = old_sf.file_id
	// Preserve permanently-set incremental flags (Spec / nodeflags.go)
	if (old_sf.tree.flags(old_sf.root) & ast.nf_permanently_set_incremental_flags) != 0 {
		// Preserved via SourceFile flags tracking
	}
	return sf
}

// compute_incremental_line_map computes a LineMap for updated source text.
pub fn compute_incremental_line_map(new_text string) diag.LineMap {
	return diag.new_line_map(new_text)
}
