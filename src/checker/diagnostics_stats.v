module checker

import diag
import mem

pub struct CheckResult {
pub mut:
	diagnostics []diag.Diagnostic
	stats       CheckerStats
	cancelled   bool
}

pub fn sort_diagnostics_deterministically(mut diags []diag.Diagnostic, env &ProgramEnv) {
	if diags.len <= 1 {
		return
	}
	diags.sort_with_compare(fn [env] (a &diag.Diagnostic, b &diag.Diagnostic) int {
		if a.file_id != b.file_id {
			ia := env.file_index(a.file_id)
			ib := env.file_index(b.file_id)
			if ia != ib {
				return if ia < ib { -1 } else { 1 }
			}
			return if a.file_name < b.file_name { -1 } else { 1 }
		}
		if a.start != b.start {
			return if a.start < b.start { -1 } else { 1 }
		}
		if a.length != b.length {
			return if a.length < b.length { -1 } else { 1 }
		}
		if a.code != b.code {
			return if a.code < b.code { -1 } else { 1 }
		}
		if a.message != b.message {
			return if a.message < b.message { -1 } else { 1 }
		}
		return 0
	})
}

pub fn deduplicate_sorted_diagnostics(diags []diag.Diagnostic) []diag.Diagnostic {
	if diags.len <= 1 {
		return diags
	}
	mut out := []diag.Diagnostic{cap: diags.len}
	out << diags[0]
	for i in 1 .. diags.len {
		prev := out[out.len - 1]
		cur := diags[i]
		if prev.file_id == cur.file_id && prev.start == cur.start && prev.length == cur.length
			&& prev.code == cur.code && prev.message == cur.message {
			continue
		}
		out << cur
	}
	return out
}

pub fn collect_checker_stats(env &ProgramEnv, store &TypeStore, rels [5]RelationCache, check_ns u64, files_checked u64, rechecked u64, parts_helped u64) CheckerStats {
	mut total_syms := u64(0)
	for bf in env.bound_files {
		total_syms += u64(bf.symbol_count)
	}
	return CheckerStats{
		identifiers:               env.total_identifiers
		symbols:                   total_syms
		types:                     u64(store.types.count())
		instantiations:            store.instantiation_count
		assignability_cache_size:  rels[int(RelationKind.assignable)].count()
		identity_cache_size:       rels[int(RelationKind.identical)].count()
		subtype_cache_size:        rels[int(RelationKind.subtype)].count()
		strict_subtype_cache_size: rels[int(RelationKind.strict_subtype)].count()
		comparable_cache_size:     rels[int(RelationKind.comparable)].count()
		files_checked:             files_checked
		rechecked_alone_files:     rechecked
		parts_helped:              parts_helped
		check_time_ns:             check_ns
	}
}

pub fn format_checker_stats_summary(s &CheckerStats) string {
	return 'Types: ${s.types}, Symbols: ${s.symbols}, Instantiations: ${s.instantiations}, AssignCache: ${s.assignability_cache_size}'
}

@[inline]
pub fn empty_file_id() mem.FileId {
	return mem.nil_file_id
}
