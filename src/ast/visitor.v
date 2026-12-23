module ast

import mem

pub type NodeVisitFn = fn (mem.NodeId) bool

// for_each_child visits direct AST children of node in exact TS7 order using the class_walk table.
// Stops early and returns true if visit returns true.
@[direct_array_access]
pub fn for_each_child(tree &AstTree, node mem.NodeId, visit NodeVisitFn) bool {
	if node == mem.nil_node_id {
		return false
	}
	cls := tree.class(node)
	mut walk := class_walk[cls]
	mut slot_idx := 0
	for walk != 0 {
		code := u8(walk & 0xf)
		val := tree.slot(node, slot_idx)
		if val != 0 {
			if code == walk_node_list || code == walk_modifier_list || code == walk_parameters
				|| code == walk_top_level_statements {
				list_id := mem.NodeListId(val)
				if list_id > mem.empty_node_list_id {
					meta := tree.list_meta(list_id)
					start := int(meta.start)
					end := start + int(meta.len)
					for i in start .. end {
						child := tree.list_nodes[i]
						if child != mem.nil_node_id && visit(child) {
							return true
						}
					}
				}
			} else if code != walk_stop {
				child := mem.NodeId(val)
				if visit(child) {
					return true
				}
			}
		}
		walk >>= 4
		slot_idx++
	}
	return false
}

// for_each_child_list visits every non-nil node in a NodeListId.
@[direct_array_access]
pub fn for_each_child_list(tree &AstTree, list_id mem.NodeListId, visit NodeVisitFn) bool {
	if list_id <= mem.empty_node_list_id {
		return false
	}
	meta := tree.list_meta(list_id)
	start := int(meta.start)
	end := start + int(meta.len)
	for i in start .. end {
		child := tree.list_nodes[i]
		if child != mem.nil_node_id && visit(child) {
			return true
		}
	}
	return false
}

// collect_children returns all direct child NodeIds of node in TS7 walk order.
@[direct_array_access]
pub fn collect_children(tree &AstTree, node mem.NodeId) []mem.NodeId {
	if node == mem.nil_node_id {
		return []mem.NodeId{}
	}
	cls := tree.class(node)
	mut walk := class_walk[cls]
	mut slot_idx := 0
	mut out := []mem.NodeId{cap: 8}
	for walk != 0 {
		code := u8(walk & 0xf)
		val := tree.slot(node, slot_idx)
		if val != 0 {
			if code == walk_node_list || code == walk_modifier_list || code == walk_parameters
				|| code == walk_top_level_statements {
				list_id := mem.NodeListId(val)
				if list_id > mem.empty_node_list_id {
					meta := tree.list_meta(list_id)
					start := int(meta.start)
					end := start + int(meta.len)
					for i in start .. end {
						child := tree.list_nodes[i]
						if child != mem.nil_node_id {
							out << child
						}
					}
				}
			} else if code != walk_stop {
				out << mem.NodeId(val)
			}
		}
		walk >>= 4
		slot_idx++
	}
	return out
}

// count_subtree_nodes counts all nodes in the subtree rooted at node (inclusive).
@[direct_array_access]
pub fn count_subtree_nodes(tree &AstTree, node mem.NodeId) int {
	if node == mem.nil_node_id {
		return 0
	}
	mut total := 1
	cls := tree.class(node)
	mut walk := class_walk[cls]
	mut slot_idx := 0
	for walk != 0 {
		code := u8(walk & 0xf)
		val := tree.slot(node, slot_idx)
		if val != 0 {
			if code == walk_node_list || code == walk_modifier_list || code == walk_parameters
				|| code == walk_top_level_statements {
				list_id := mem.NodeListId(val)
				if list_id > mem.empty_node_list_id {
					meta := tree.list_meta(list_id)
					start := int(meta.start)
					end := start + int(meta.len)
					for i in start .. end {
						child := tree.list_nodes[i]
						if child != mem.nil_node_id {
							total += count_subtree_nodes(tree, child)
						}
					}
				}
			} else if code != walk_stop {
				total += count_subtree_nodes(tree, mem.NodeId(val))
			}
		}
		walk >>= 4
		slot_idx++
	}
	return total
}

// walk_preorder traverses the subtree rooted at node in pre-order.
@[direct_array_access]
pub fn walk_preorder(tree &AstTree, node mem.NodeId, visit NodeVisitFn) bool {
	if node == mem.nil_node_id {
		return false
	}
	if visit(node) {
		return true
	}
	cls := tree.class(node)
	mut walk := class_walk[cls]
	mut slot_idx := 0
	for walk != 0 {
		code := u8(walk & 0xf)
		val := tree.slot(node, slot_idx)
		if val != 0 {
			if code == walk_node_list || code == walk_modifier_list || code == walk_parameters
				|| code == walk_top_level_statements {
				list_id := mem.NodeListId(val)
				if list_id > mem.empty_node_list_id {
					meta := tree.list_meta(list_id)
					start := int(meta.start)
					end := start + int(meta.len)
					for i in start .. end {
						child := tree.list_nodes[i]
						if child != mem.nil_node_id && walk_preorder(tree, child, visit) {
							return true
						}
					}
				}
			} else if code != walk_stop {
				if walk_preorder(tree, mem.NodeId(val), visit) {
					return true
				}
			}
		}
		walk >>= 4
		slot_idx++
	}
	return false
}
