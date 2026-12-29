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

// FlowNode stores compact 40-byte CFA graph node fields indexed by mem.FlowId (0 = nil).
// Antecedent lists for BranchLabel/LoopLabel and ReduceLabel are stored out-of-line in
// FlowPool.list_buf via (list_start, list_len, list_cap).
pub struct FlowNode {
pub mut:
	flags            FlowFlags  // 4 B
	node             mem.NodeId // 4 B: Associated AST node (or flow container for Start)
	flow_container   mem.NodeId // 4 B: Enclosing CFA container node for M4 narrowing
	antecedent       mem.FlowId // 4 B: Antecedent for non-label nodes
	switch_statement mem.NodeId // 4 B: SwitchStatement for FlowFlags.SwitchClause
	clause_start     i32        // 4 B: Start clause index (inclusive)
	clause_end       i32        // 4 B: End clause index (exclusive)
	reduce_target    mem.FlowId // 4 B: Target label for FlowFlags.ReduceLabel
	list_start       u32        // 4 B: Start offset in FlowPool.list_buf
	list_len         u16        // 2 B: Antecedent/reduce_antecedent count
	list_cap         u16        // 2 B: Allocated slice capacity in FlowPool.list_buf
}

@[inline; noalloc]
pub fn (f &FlowNode) is_empty_switch_clause() bool {
	return f.clause_start == f.clause_end
}

const empty_flow_ids = []mem.FlowId{}
const empty_flow_nodes = []FlowNode{}
const nil_flow_node = FlowNode{}

pub struct FlowPool {
pub mut:
	nodes     []FlowNode
	list_buf  []mem.FlowId
	dense_ptr &mem.FlowId = unsafe { nil }
	dense_cap int
	unmanaged bool
}

pub fn init_flow_pool_into(mut p FlowPool, cap int) {
	if cap <= 0 {
		p.nodes = unsafe { empty_flow_nodes }
		p.list_buf = unsafe { empty_flow_ids }
		p.dense_ptr = unsafe { nil }
		p.dense_cap = 0
		p.unmanaged = true
		return
	}
	eff_cap := if cap < 2 { 2 } else { cap }
	ptr := mem.alloc_noscan_raw(uint(eff_cap) * uint(sizeof(FlowNode)))
	unsafe {
		C.memset(ptr, 0, sizeof(FlowNode))
	}
	nodes := unsafe {
		array{
			data:         ptr
			len:          1
			cap:          eff_cap
			element_size: int(sizeof(FlowNode))
		}
	}
	p.nodes = nodes
	p.list_buf = unsafe { empty_flow_ids }
	p.dense_ptr = unsafe { nil }
	p.dense_cap = 0
	p.unmanaged = true
}

pub fn init_flow_dense_by_node(mut p FlowPool, max_uid int) {
	if max_uid <= 0 {
		return
	}
	cap := max_uid + 1
	p.dense_ptr = mem.alloc_noscan_array[mem.FlowId](cap)
	p.dense_cap = cap
}

pub fn new_flow_pool(cap int) FlowPool {
	mut p := FlowPool{}
	init_flow_pool_into(mut p, cap)
	return p
}

@[noinline]
fn (mut p FlowPool) ensure_nodes_init() {
	if p.nodes.len > 0 {
		return
	}
	if p.unmanaged {
		p.nodes = make_unmanaged_array_raw[FlowNode](8, 1)
		unsafe {
			C.memset(p.nodes.data, 0, sizeof(FlowNode))
		}
	} else {
		p.nodes = []FlowNode{len: 1, cap: 8}
	}
}

@[direct_array_access]
fn (mut p FlowPool) ensure_list_buf(need int) {
	if p.unmanaged {
		if p.list_buf.data == unsafe { nil } || p.list_buf.cap == 0 {
			c := if need < 16 { 16 } else { need }
			p.list_buf = make_unmanaged_array_raw[mem.FlowId](c, 0)
		} else if need > p.list_buf.cap {
			grow_unmanaged_array_raw(mut p.list_buf, need)
		}
		return
	}
	if need > p.list_buf.cap {
		mut new_cap := if p.list_buf.cap < 16 { 16 } else { p.list_buf.cap * 2 }
		for new_cap < need {
			new_cap *= 2
		}
		mut next := []mem.FlowId{len: p.list_buf.len, cap: new_cap}
		if p.list_buf.len > 0 {
			unsafe {
				C.memcpy(next.data, p.list_buf.data, uint(p.list_buf.len) * uint(sizeof(mem.FlowId)))
			}
		}
		if p.list_buf.cap > 0 {
			unsafe {
				p.list_buf.free()
			}
		}
		p.list_buf = next
	}
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) alloc(flags FlowFlags, flow_container mem.NodeId) mem.FlowId {
	if _unlikely_(p.nodes.len == 0) {
		p.ensure_nodes_init()
	}
	id := mem.FlowId(p.nodes.len)
	if p.unmanaged {
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array_raw(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			*slot = FlowNode{
				flags:          flags
				flow_container: flow_container
			}
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags:          flags
		flow_container: flow_container
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) alloc_ex(flags FlowFlags, node mem.NodeId, antecedent mem.FlowId, flow_container mem.NodeId) mem.FlowId {
	if _unlikely_(p.nodes.len == 0) {
		p.ensure_nodes_init()
	}
	id := mem.FlowId(p.nodes.len)
	if p.unmanaged {
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array_raw(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			*slot = FlowNode{
				flags:          flags
				node:           node
				flow_container: flow_container
				antecedent:     antecedent
			}
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags:          flags
		node:           node
		flow_container: flow_container
		antecedent:     antecedent
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) alloc_switch_clause(antecedent mem.FlowId, switch_stmt mem.NodeId, clause_start i32, clause_end i32, flow_container mem.NodeId) mem.FlowId {
	if _unlikely_(p.nodes.len == 0) {
		p.ensure_nodes_init()
	}
	id := mem.FlowId(p.nodes.len)
	if p.unmanaged {
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array_raw(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			*slot = FlowNode{
				flags:            flow_switch_clause
				node:             switch_stmt
				flow_container:   flow_container
				antecedent:       antecedent
				switch_statement: switch_stmt
				clause_start:     clause_start
				clause_end:       clause_end
			}
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags:            flow_switch_clause
		node:             switch_stmt
		flow_container:   flow_container
		antecedent:       antecedent
		switch_statement: switch_stmt
		clause_start:     clause_start
		clause_end:       clause_end
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) alloc_reduce_label(target mem.FlowId, reduce_antecedents []mem.FlowId, antecedent mem.FlowId, flow_container mem.NodeId) mem.FlowId {
	if _unlikely_(p.nodes.len == 0) {
		p.ensure_nodes_init()
	}
	id := mem.FlowId(p.nodes.len)
	n := reduce_antecedents.len
	mut rstart := u32(0)
	if n > 0 {
		rstart = u32(p.list_buf.len)
		p.ensure_list_buf(int(rstart) + n)
		unsafe {
			C.memcpy(&mem.FlowId(p.list_buf.data) + rstart, reduce_antecedents.data,
				uint(n) * uint(sizeof(mem.FlowId)))
			p.list_buf.len = int(rstart) + n
		}
	}
	if p.unmanaged {
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array_raw(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			*slot = FlowNode{
				flags:          flow_reduce_label
				flow_container: flow_container
				antecedent:     antecedent
				reduce_target:  target
				list_start:     rstart
				list_len:       u16(n)
				list_cap:       u16(n)
			}
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags:          flow_reduce_label
		flow_container: flow_container
		antecedent:     antecedent
		reduce_target:  target
		list_start:     rstart
		list_len:       u16(n)
		list_cap:       u16(n)
	}
	return id
}

@[direct_array_access]
pub fn (mut p FlowPool) alloc_reduce_label_from(target mem.FlowId, src_label mem.FlowId, antecedent mem.FlowId, flow_container mem.NodeId) mem.FlowId {
	if _unlikely_(p.nodes.len == 0) {
		p.ensure_nodes_init()
	}
	id := mem.FlowId(p.nodes.len)
	src := p.get(src_label)
	n := int(src.list_len)
	src_start := int(src.list_start)
	mut rstart := u32(0)
	if n > 0 {
		rstart = u32(p.list_buf.len)
		p.ensure_list_buf(int(rstart) + n)
		unsafe {
			C.memcpy(&mem.FlowId(p.list_buf.data) + rstart, &mem.FlowId(p.list_buf.data) + src_start,
				uint(n) * uint(sizeof(mem.FlowId)))
			p.list_buf.len = int(rstart) + n
		}
	}
	if p.unmanaged {
		if p.nodes.len >= p.nodes.cap {
			grow_unmanaged_array_raw(mut p.nodes, p.nodes.len + 1)
		}
		unsafe {
			mut slot := &(&FlowNode(p.nodes.data))[id]
			*slot = FlowNode{
				flags:          flow_reduce_label
				flow_container: flow_container
				antecedent:     antecedent
				reduce_target:  target
				list_start:     rstart
				list_len:       u16(n)
				list_cap:       u16(n)
			}
			p.nodes.len++
		}
		return id
	}
	p.nodes << FlowNode{
		flags:          flow_reduce_label
		flow_container: flow_container
		antecedent:     antecedent
		reduce_target:  target
		list_start:     rstart
		list_len:       u16(n)
		list_cap:       u16(n)
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) append_antecedent(label mem.FlowId, antecedent mem.FlowId) {
	p.push_antecedent(label, antecedent)
}

@[direct_array_access]
pub fn (mut p FlowPool) push_antecedent(label mem.FlowId, antecedent mem.FlowId) {
	if _unlikely_(label == mem.nil_flow_id || int(label) >= p.nodes.len) {
		return
	}
	mut lbl := &p.nodes[label]
	if int(lbl.list_len) < int(lbl.list_cap) {
		unsafe {
			(&mem.FlowId(p.list_buf.data))[int(lbl.list_start) + int(lbl.list_len)] = antecedent
		}
		lbl.list_len++
		return
	}
	if lbl.list_cap > 0 && int(lbl.list_start) + int(lbl.list_cap) == p.list_buf.len {
		extra := if lbl.list_cap < 4 { 4 } else { int(lbl.list_cap) }
		p.ensure_list_buf(p.list_buf.len + extra)
		unsafe {
			(&mem.FlowId(p.list_buf.data))[int(lbl.list_start) + int(lbl.list_len)] = antecedent
			p.list_buf.len += extra
		}
		lbl.list_cap += u16(extra)
		lbl.list_len++
		return
	}
	n := int(lbl.list_len)
	old_start := int(lbl.list_start)
	new_cap := if lbl.list_cap == 0 { 4 } else { n * 2 }
	new_start := p.list_buf.len
	p.ensure_list_buf(new_start + new_cap)
	unsafe {
		if n > 0 {
			C.memcpy(&mem.FlowId(p.list_buf.data) + new_start, &mem.FlowId(p.list_buf.data) + old_start,
				uint(n) * uint(sizeof(mem.FlowId)))
		}
		(&mem.FlowId(p.list_buf.data))[new_start + n] = antecedent
		p.list_buf.len = new_start + new_cap
	}
	lbl.list_start = u32(new_start)
	lbl.list_cap = u16(new_cap)
	lbl.list_len = u16(n + 1)
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) append_antecedent_unique(label mem.FlowId, antecedent mem.FlowId) bool {
	if _unlikely_(label == mem.nil_flow_id || int(label) >= p.nodes.len) {
		return false
	}
	lbl := &p.nodes[label]
	start := int(lbl.list_start)
	end := start + int(lbl.list_len)
	for i := start; i < end; i++ {
		if p.list_buf[i] == antecedent {
			return false
		}
	}
	p.push_antecedent(label, antecedent)
	return true
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) clear_antecedents(label mem.FlowId) {
	if _unlikely_(label == mem.nil_flow_id || int(label) >= p.nodes.len) {
		return
	}
	p.nodes[label].list_len = 0
}

@[direct_array_access]
pub fn (mut p FlowPool) combine_antecedents_into(dst mem.FlowId, a mem.FlowId, b mem.FlowId, c mem.FlowId) {
	if _unlikely_(dst == mem.nil_flow_id || int(dst) >= p.nodes.len) {
		return
	}
	na := p.antecedent_len(a)
	nb := p.antecedent_len(b)
	nc := p.antecedent_len(c)
	total := na + nb + nc
	if total == 0 {
		p.nodes[dst].list_len = 0
		return
	}
	sa := int(p.get(a).list_start)
	sb := int(p.get(b).list_start)
	sc := int(p.get(c).list_start)
	new_start := p.list_buf.len
	p.ensure_list_buf(new_start + total)
	unsafe {
		mut out := &mem.FlowId(p.list_buf.data) + new_start
		if na > 0 {
			C.memcpy(out, &mem.FlowId(p.list_buf.data) + sa, uint(na) * uint(sizeof(mem.FlowId)))
			out += na
		}
		if nb > 0 {
			C.memcpy(out, &mem.FlowId(p.list_buf.data) + sb, uint(nb) * uint(sizeof(mem.FlowId)))
			out += nb
		}
		if nc > 0 {
			C.memcpy(out, &mem.FlowId(p.list_buf.data) + sc, uint(nc) * uint(sizeof(mem.FlowId)))
		}
		p.list_buf.len = new_start + total
	}
	p.nodes[dst].list_start = u32(new_start)
	p.nodes[dst].list_len = u16(total)
	p.nodes[dst].list_cap = u16(total)
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) set_antecedents_copy(label mem.FlowId, src []mem.FlowId) {
	if _unlikely_(label == mem.nil_flow_id || int(label) >= p.nodes.len) {
		return
	}
	mut lbl := &p.nodes[label]
	if src.len == 0 {
		lbl.list_len = 0
		return
	}
	if src.len <= int(lbl.list_cap) {
		unsafe {
			C.memcpy(&mem.FlowId(p.list_buf.data) + int(lbl.list_start), src.data,
				uint(src.len) * uint(sizeof(mem.FlowId)))
		}
		lbl.list_len = u16(src.len)
		return
	}
	new_start := p.list_buf.len
	p.ensure_list_buf(new_start + src.len)
	unsafe {
		C.memcpy(&mem.FlowId(p.list_buf.data) + new_start, src.data,
			uint(src.len) * uint(sizeof(mem.FlowId)))
		p.list_buf.len = new_start + src.len
	}
	lbl.list_start = u32(new_start)
	lbl.list_len = u16(src.len)
	lbl.list_cap = u16(src.len)
}

@[direct_array_access; inline]
pub fn (p &FlowPool) antecedent_len(id mem.FlowId) int {
	if _unlikely_(id == mem.nil_flow_id || int(id) >= p.nodes.len) {
		return 0
	}
	f := &p.nodes[id]
	if (f.flags & flow_reduce_label) != 0 {
		return 0
	}
	return int(f.list_len)
}

@[direct_array_access; inline]
pub fn (p &FlowPool) antecedent_at(id mem.FlowId, idx int) mem.FlowId {
	f := p.get(id)
	return p.list_buf[int(f.list_start) + idx]
}

@[direct_array_access; inline]
pub fn (p &FlowPool) antecedents_slice(id mem.FlowId) []mem.FlowId {
	if _unlikely_(id == mem.nil_flow_id || int(id) >= p.nodes.len) {
		return unsafe { empty_flow_ids }
	}
	f := &p.nodes[id]
	if (f.flags & flow_reduce_label) != 0 || f.list_len == 0 {
		return unsafe { empty_flow_ids }
	}
	return unsafe { p.list_buf[int(f.list_start)..int(f.list_start) + int(f.list_len)] }
}

@[direct_array_access; inline]
pub fn (p &FlowPool) reduce_antecedent_len(id mem.FlowId) int {
	if _unlikely_(id == mem.nil_flow_id || int(id) >= p.nodes.len) {
		return 0
	}
	f := &p.nodes[id]
	if (f.flags & flow_reduce_label) == 0 {
		return 0
	}
	return int(f.list_len)
}

@[direct_array_access; inline]
pub fn (p &FlowPool) reduce_antecedent_at(id mem.FlowId, idx int) mem.FlowId {
	f := p.get(id)
	return p.list_buf[int(f.list_start) + idx]
}

@[direct_array_access; inline]
pub fn (p &FlowPool) reduce_antecedents_slice(id mem.FlowId) []mem.FlowId {
	if _unlikely_(id == mem.nil_flow_id || int(id) >= p.nodes.len) {
		return unsafe { empty_flow_ids }
	}
	f := &p.nodes[id]
	if (f.flags & flow_reduce_label) == 0 || f.list_len == 0 {
		return unsafe { empty_flow_ids }
	}
	return unsafe { p.list_buf[int(f.list_start)..int(f.list_start) + int(f.list_len)] }
}

@[direct_array_access; inline]
pub fn (p &FlowPool) get(id mem.FlowId) &FlowNode {
	if _unlikely_(id == mem.nil_flow_id || int(id) >= p.nodes.len) {
		return &nil_flow_node
	}
	return &p.nodes[id]
}

@[direct_array_access; inline]
pub fn (mut p FlowPool) get_mut(id mem.FlowId) &FlowNode {
	if _unlikely_(p.nodes.len == 0) {
		p.ensure_nodes_init()
	}
	if _unlikely_(id == mem.nil_flow_id || int(id) >= p.nodes.len) {
		return &p.nodes[0]
	}
	return &p.nodes[id]
}

@[inline; noalloc]
pub fn (p &FlowPool) count() int {
	return if p.nodes.len > 0 { p.nodes.len - 1 } else { 0 }
}

pub fn (mut p FlowPool) freeze() {
	if !p.unmanaged {
		return
	}
	shrink_unmanaged_array_slack(mut p.nodes, 128)
	shrink_unmanaged_array_slack(mut p.list_buf, 128)
}

pub fn (mut p FlowPool) free_unmanaged() {
	if !isnil(p.dense_ptr) {
		mem.free_noscan(p.dense_ptr)
		p.dense_ptr = unsafe { nil }
		p.dense_cap = 0
	}
	if !p.unmanaged {
		return
	}
	if p.list_buf.data != unsafe { nil } {
		mem.free_noscan(p.list_buf.data)
		unsafe {
			p.list_buf = empty_flow_ids
		}
	}
	if p.nodes.data != unsafe { nil } {
		mem.free_noscan(p.nodes.data)
		unsafe {
			p.nodes = []FlowNode{}
		}
	}
	p.unmanaged = false
}

pub fn (mut p FlowPool) free() {
	if !isnil(p.dense_ptr) {
		mem.free_noscan(p.dense_ptr)
		p.dense_ptr = unsafe { nil }
		p.dense_cap = 0
	}
	if p.unmanaged {
		p.free_unmanaged()
		return
	}
	if p.list_buf.cap > 0 {
		unsafe {
			p.list_buf.free()
			p.list_buf = empty_flow_ids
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
