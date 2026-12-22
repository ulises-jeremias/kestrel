module m3_binder_acceptance

import src.ast
import src.binder
import src.mem
import src.module as mod
import src.parser

fn parse_and_bind_cfa(file_name string, src string, sk ast.ScriptKind) (ast.SourceFileData, binder.BoundFile, &mem.AtomTable) {
	mut atoms := mem.new_atom_table()
	sf := parser.parse_source_file_with(ast.SourceFileParseOptions{
		file_name: file_name
		path:      '/proj/${file_name}'
	}, src, sk, atoms, unsafe { nil })
	bf := binder.bind_source_file(&sf, mod.CompilerOptions{})
	return sf, bf, atoms
}

fn collect_flows_for_container(bf &binder.BoundFile, container mem.NodeId) []binder.FlowNode {
	mut out := []binder.FlowNode{}
	for i in 1 .. bf.flows.nodes.len {
		f := bf.flows.nodes[i]
		if f.flow_container == container {
			out << f
		}
	}
	return out
}

fn has_flow_flag(flows []binder.FlowNode, flag binder.FlowFlags) bool {
	for f in flows {
		if (f.flags & flag) != 0 {
			return true
		}
	}
	return false
}

fn count_flow_flag(flows []binder.FlowNode, flag binder.FlowFlags) int {
	mut n := 0
	for f in flows {
		if (f.flags & flag) != 0 {
			n++
		}
	}
	return n
}

fn test_cfa_loops_conditions_assignments_and_unreachable() {
	src := '
function loopAndBranch(flag: boolean, items: string[], rec: Record<string, number>, v: string | number | null) {
	let acc = 0;
	for (let i = 0; i < 3; i++) {
		if (i === 1) continue;
		acc += i;
	}
	while (flag) {
		acc++;
		if (acc > 10) break;
	}
	do {
		acc--;
	} while (acc > 0);

	for (const it of items) {
		if (it === "stop") break;
	}
	for (const k in rec) {
		acc += rec[k];
	}

	if (typeof v === "string") {
		return v.length;
	} else {
		v = 42;
	}
	return acc + v;
	const neverRuns = 1;
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_cfa('loops.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0

	stmts := sf.statement_nodes()
	fn_node := stmts[0]
	fn_flows := collect_flows_for_container(&bf, fn_node)

	// Start, BranchLabel, Assignment, True/False Condition, and 5 LoopLabels (for, while, do, for-of, for-in)
	assert count_flow_flag(fn_flows, binder.flow_start) == 1
	assert has_flow_flag(fn_flows, binder.flow_branch_label)
	assert count_flow_flag(fn_flows, binder.flow_loop_label) == 5
	assert has_flow_flag(fn_flows, binder.flow_true_condition)
	assert has_flow_flag(fn_flows, binder.flow_false_condition)
	assert has_flow_flag(fn_flows, binder.flow_assignment)

	// Verify `const neverRuns = 1;` has unreachable flag and no non-unreachable flow
	fn_body := sf.tree.body_of(fn_node)
	body_stmts := sf.tree.list_slice(sf.tree.statements_of(fn_body))
	dead_stmt := body_stmts[body_stmts.len - 1]
	assert (bf.node_flags_of(dead_stmt) & ast.nf_unreachable) != 0
	assert bf.flow_of(dead_stmt) == mem.nil_flow_id

	// Function returns on all paths (return before dead_stmt) -> end_flow_of is nil
	assert bf.end_flow_of(fn_node) == mem.nil_flow_id
	assert (bf.node_flags_of(fn_node) & ast.nf_has_implicit_return) == 0

	bf.free()
	sf.free()
	atoms.free()
}

fn test_cfa_switch_clauses_fallthrough_and_try_catch_finally_reduce_label() {
	src := '
function sw(kind: "a" | "b" | "c") {
	let out = 0;
	switch (kind) {
		case "a":
		case "b":
			out = 1;
		case "c":
			out += 2;
			break;
	}
	return out;
}

function tryCatchFinally(cond: boolean): number {
	let x = 0;
	(() => {
		try {
			x = 1;
			if (cond) {
				return x;
			}
		} catch (err) {
			x = 2;
		} finally {
			x = 3;
		}
		return x;
	})();
	return x;
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_cfa('switch_try.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0

	stmts := sf.statement_nodes()
	sw_fn := stmts[0]
	tcf_fn := stmts[1]

	sw_flows := collect_flows_for_container(&bf, sw_fn)
	assert has_flow_flag(sw_flows, binder.flow_switch_clause)

	// Missing default clause adds an empty switch clause (clause_start == clause_end)
	mut has_empty_switch := false
	mut has_multi_clause := false
	for f in sw_flows {
		if (f.flags & binder.flow_switch_clause) != 0 {
			if f.is_empty_switch_clause() {
				has_empty_switch = true
			}
			if f.clause_end - f.clause_start >= 2 {
				has_multi_clause = true
			}
		}
	}
	assert has_empty_switch
	assert has_multi_clause

	// Verify fallthrough flow recorded on `case "b":` (index 1 in case_block)
	sw_body := sf.tree.body_of(sw_fn)
	sw_stmt := sf.tree.list_at(sf.tree.statements_of(sw_body), 1)
	case_block := sf.tree.get_node_field(sw_stmt, ast.slot_case_block[..])
	clauses := sf.tree.list_slice(sf.tree.get_list_field(case_block, ast.slot_clauses[..]))
	assert bf.fallthrough_flow_of(clauses[1]) != mem.nil_flow_id

	// Verify try/catch/finally creates ReduceLabel nodes with reduce_target & reduce_antecedents
	tcf_flows := collect_flows_for_container(&bf, tcf_fn)
	mut reduce_count := 0
	for f in tcf_flows {
		if (f.flags & binder.flow_reduce_label) != 0 {
			reduce_count++
			assert f.reduce_target != mem.nil_flow_id
			assert f.reduce_antecedents.len > 0
		}
	}
	// Normal path + return path inside try -> at least 2 ReduceLabel nodes
	assert reduce_count >= 2

	bf.free()
	sf.free()
	atoms.free()
}

fn test_cfa_iife_inlining_vs_async_non_inlined_iife() {
	src := '
function outerIife() {
	let x: number | string = "init";
	(() => {
		x = 123;
	})();
	(function () {
		x = 456;
	})();
	(async () => {
		x = "async";
	})();
	return x;
}
'
	mut sf, mut bf, mut atoms := parse_and_bind_cfa('iife.ts', src, .ts)
	assert sf.parse_diagnostics.len == 0
	assert bf.bind_diagnostics.len == 0

	stmts := sf.statement_nodes()
	outer_fn := stmts[0]
	outer_flows := collect_flows_for_container(&bf, outer_fn)

	// Synchronous arrow IIFE and function expression IIFE are inlined into outer_fn's flow container
	// -> outer_fn gets exactly 1 flow_start, and receives the assignments from both sync IIFEs!
	assert count_flow_flag(outer_flows, binder.flow_start) == 1
	// 1 init + 2 inlined IIFE assignments = 3 assignments in outer_fn's flow container
	assert count_flow_flag(outer_flows, binder.flow_assignment) == 3

	// The async IIFE is NOT inlined: it gets its own flow_start in a separate container
	mut total_starts := 0
	for i in 1 .. bf.flows.nodes.len {
		if (bf.flows.nodes[i].flags & binder.flow_start) != 0 {
			total_starts++
		}
	}
	// source_file + outerIife + async IIFE = 3 starts (not 5)
	assert total_starts == 3

	bf.free()
	sf.free()
	atoms.free()
}
