module binder

import mem

// ============================================================================
// FlowFlags & FlowNode / FlowPool (exact TS7 Control-Flow Graph)
// ============================================================================

pub type FlowFlags = u32

pub const flow_none = FlowFlags(0)
pub const flow_unreachable = FlowFlags(1) << 0 // Unreachable code
pub const flow_start = FlowFlags(1) << 1 // Start of flow graph
pub const flow_branch_label = FlowFlags(1) << 2 // Non-looping junction
pub const flow_loop_label = FlowFlags(1) << 3 // Looping junction
pub const flow_assignment = FlowFlags(1) << 4 // Assignment
pub const flow_true_condition = FlowFlags(1) << 5 // Condition known to be true
pub const flow_false_condition = FlowFlags(1) << 6 // Condition known to be false
pub const flow_switch_clause = FlowFlags(1) << 7 // Switch statement clause
pub const flow_array_mutation = FlowFlags(1) << 8 // Potential array mutation
pub const flow_call = FlowFlags(1) << 9 // Potential assertion call
pub const flow_reduce_label = FlowFlags(1) << 10 // Temporarily reduce antecedents of label
pub const flow_referenced = FlowFlags(1) << 11 // Referenced as antecedent once
pub const flow_shared = FlowFlags(1) << 12 // Referenced as antecedent more than once
pub const flow_non_nullish = FlowFlags(1) << 13 // Falsy but non-nullish left operand of ??/??=

pub const flow_label = flow_branch_label | flow_loop_label
pub const flow_condition = flow_true_condition | flow_false_condition

// FlowNode stores compact CFA graph node fields indexed by mem.FlowId (0 = nil).
pub struct FlowNode {
pub mut:
	flags              FlowFlags
	node               mem.NodeId   // Associated AST node (or flow container for Start)
	flow_container     mem.NodeId   // Enclosing CFA container node for M4 narrowing
	antecedent         mem.FlowId   // Antecedent for non-label nodes
	antecedents        []mem.FlowId // Antecedent list for BranchLabel / LoopLabel
	switch_statement   mem.NodeId   // SwitchStatement for FlowFlags.SwitchClause
	clause_start       i32          // Start clause index (inclusive)
	clause_end         i32          // End clause index (exclusive)
	reduce_target      mem.FlowId   // Target label for FlowFlags.ReduceLabel
	reduce_antecedents []mem.FlowId // Temporary antecedent list for ReduceLabel
}

@[inline; noalloc]
pub fn (f &FlowNode) is_empty_switch_clause() bool {
	return f.clause_start == f.clause_end
}

const empty_flow_ids = []mem.FlowId{}

pub struct FlowPool {
pub mut:
	nodes     []FlowNode
	unmanaged bool
}

pub fn new_flow_pool(cap int) FlowPool {
	eff_cap := if cap < 16 { 16 } else { cap }
	return FlowPool{
		nodes: make_unmanaged_array[FlowNode](eff_cap, 1)
		unmanaged: true
	}
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) alloc(flags FlowFlags, flow_container mem.NodeId) mem.FlowId {
	id := mem.FlowId(p.nodes.len)
	if p.unmanaged {
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			slot.flags = flags
			slot.flow_container = flow_container
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags: flags
		flow_container: flow_container
		antecedents: unsafe { empty_flow_ids }
		reduce_antecedents: unsafe { empty_flow_ids }
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) alloc_ex(flags FlowFlags, node mem.NodeId, antecedent mem.FlowId, flow_container mem.NodeId) mem.FlowId {
	id := mem.FlowId(p.nodes.len)
	if p.unmanaged {
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			slot.flags = flags
			slot.node = node
			slot.flow_container = flow_container
			slot.antecedent = antecedent
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags: flags
		node: node
		flow_container: flow_container
		antecedent: antecedent
		antecedents: unsafe { empty_flow_ids }
		reduce_antecedents: unsafe { empty_flow_ids }
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) alloc_switch_clause(antecedent mem.FlowId, switch_stmt mem.NodeId, clause_start i32, clause_end i32, flow_container mem.NodeId) mem.FlowId {
	id := mem.FlowId(p.nodes.len)
	if p.unmanaged {
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			slot.flags = flow_switch_clause
			slot.node = switch_stmt
			slot.flow_container = flow_container
			slot.antecedent = antecedent
			slot.switch_statement = switch_stmt
			slot.clause_start = clause_start
			slot.clause_end = clause_end
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags: flow_switch_clause
		node: switch_stmt
		flow_container: flow_container
		antecedent: antecedent
		antecedents: unsafe { empty_flow_ids }
		switch_statement: switch_stmt
		clause_start: clause_start
		clause_end: clause_end
		reduce_antecedents: unsafe { empty_flow_ids }
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) alloc_reduce_label(target mem.FlowId, reduce_antecedents []mem.FlowId, antecedent mem.FlowId, flow_container mem.NodeId) mem.FlowId {
	id := mem.FlowId(p.nodes.len)
	if p.unmanaged {
		cloned := if reduce_antecedents.len > 0 {
			mut c := make_unmanaged_array[mem.FlowId](reduce_antecedents.len, reduce_antecedents.len)
			unsafe {
				C.memcpy(c.data, reduce_antecedents.data, uint(reduce_antecedents.len) * uint(sizeof(mem.FlowId)))
			}
			c
		} else {
			unsafe { empty_flow_ids }
		}
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			slot.flags = flow_reduce_label
			slot.flow_container = flow_container
			slot.antecedent = antecedent
			slot.reduce_target = target
			slot.reduce_antecedents = cloned
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags: flow_reduce_label
		flow_container: flow_container
		antecedent: antecedent
		antecedents: unsafe { empty_flow_ids }
		reduce_target: target
		reduce_antecedents: reduce_antecedents
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) push_antecedent(label mem.FlowId, antecedent mem.FlowId) {
	mut lbl := p.get_mut(label)
	if !p.unmanaged {
		lbl.antecedents << antecedent
		return
	}
	n := lbl.antecedents.len
	if lbl.antecedents.cap == 0 {
		mut a := make_unmanaged_array[mem.FlowId](4, 1)
		unsafe {
			(&mem.FlowId(a.data))[0] = antecedent
		}
		lbl.antecedents = a
		return
	}
	if n >= lbl.antecedents.cap {
		grow_unmanaged_array(mut lbl.antecedents, n + 1)
	}
	unsafe {
		(&mem.FlowId(lbl.antecedents.data))[n] = antecedent
		lbl.antecedents.len++
	}
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) set_antecedents_copy(label mem.FlowId, src []mem.FlowId) {
	mut lbl := p.get_mut(label)
	if !p.unmanaged {
		lbl.antecedents = src.clone()
		return
	}
	if src.len == 0 {
		lbl.antecedents = unsafe { empty_flow_ids }
		return
	}
	mut a := make_unmanaged_array[mem.FlowId](src.len, src.len)
	unsafe {
		C.memcpy(a.data, src.data, uint(src.len) * uint(sizeof(mem.FlowId)))
	}
	lbl.antecedents = a
}

@[direct_array_access; inline]
pub fn (p &FlowPool) get(id mem.FlowId) &FlowNode {
	if _unlikely_(id == mem.nil_flow_id || int(id) >= p.nodes.len) {
		return &p.nodes[0]
	}
	return &p.nodes[id]
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) get_mut(id mem.FlowId) &FlowNode {
	if _unlikely_(id == mem.nil_flow_id || int(id) >= p.nodes.len) {
		return &p.nodes[0]
	}
	return &p.nodes[id]
}

@[inline; noalloc]
pub fn (p &FlowPool) count() int {
	return if p.nodes.len > 0 { p.nodes.len - 1 } else { 0 }
}

pub fn (mut p FlowPool) free_unmanaged() {
	if !p.unmanaged || p.nodes.data == unsafe { nil } {
		return
	}
	for i in 0 .. p.nodes.len {
		if p.nodes[i].antecedents.cap > 0 {
			mem.free_noscan(p.nodes[i].antecedents.data)
			unsafe {
				p.nodes[i].antecedents = empty_flow_ids
			}
		}
		if p.nodes[i].reduce_antecedents.cap > 0 {
			mem.free_noscan(p.nodes[i].reduce_antecedents.data)
			unsafe {
				p.nodes[i].reduce_antecedents = empty_flow_ids
			}
		}
	}
	mem.free_noscan(p.nodes.data)
	unsafe {
		p.nodes = []FlowNode{}
	}
	p.unmanaged = false
}

pub fn (mut p FlowPool) free() {
	if p.unmanaged {
		p.free_unmanaged()
		return
	}
	for i in 0 .. p.nodes.len {
		if p.nodes[i].antecedents.cap > 0 {
			unsafe {
				p.nodes[i].antecedents.free()
			}
		}
		if p.nodes[i].reduce_antecedents.cap > 0 {
			unsafe {
				p.nodes[i].reduce_antecedents.free()
			}
		}
	}
	if p.nodes.cap > 0 {
		unsafe {
			p.nodes.free()
		}
	}
	unsafe {
		p.nodes = []FlowNode{}
	}
}
