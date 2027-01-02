module checker

import ast
import binder
import mem
import scanner
import strings

@[direct_array_access; inline]
fn slice_has_type_id(arr []mem.TypeId, target mem.TypeId) bool {
	if arr.len == 0 {
		return false
	}
	ptr := unsafe { &mem.TypeId(arr.data) }
	for i in 0 .. arr.len {
		if unsafe { ptr[i] == target } {
			return true
		}
	}
	return false
}

@[direct_array_access; inline]
fn slice_has_atom_id(arr []mem.AtomId, target mem.AtomId) bool {
	if arr.len == 0 {
		return false
	}
	ptr := unsafe { &mem.AtomId(arr.data) }
	for i in 0 .. arr.len {
		if unsafe { ptr[i] == target } {
			return true
		}
	}
	return false
}

// ============================================================================
// Symbol Resolution Across Lexical Scopes & ProgramEnv
// ============================================================================

pub fn (mut c Checker) get_resolved_symbol(node mem.NodeId) GlobalSymbolId {
	return c.get_resolved_symbol_with_meaning(node, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias,
		binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
}

pub fn (mut c Checker) get_resolved_type_symbol(node mem.NodeId, leaf_meaning binder.SymbolFlags) GlobalSymbolId {
	return c.get_resolved_symbol_with_meaning(node, leaf_meaning,
		binder.sym_namespace | binder.sym_alias)
}

@[inline]
fn (c &Checker) current_global_id(local_sym mem.SymbolId) GlobalSymbolId {
	if c.file_idx >= 0 && c.file_idx < c.env.files.len
		&& voidptr(c.env.files[c.file_idx]) == voidptr(c.sf) {
		return c.env.get_global_by_idx(c.file_idx, local_sym)
	}
	return c.env.get_global_id(c.sf.file_id, local_sym)
}

@[inline]
fn meaning_cache_tag(leaf_meaning binder.SymbolFlags, ns_meaning binder.SymbolFlags) u64 {
	if leaf_meaning == (binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
		&& ns_meaning == leaf_meaning {
		return 1
	}
	if ns_meaning == (binder.sym_namespace | binder.sym_alias) {
		if leaf_meaning == (binder.sym_type | binder.sym_alias) {
			return 2
		}
		if leaf_meaning == (binder.sym_value | binder.sym_alias) {
			return 3
		}
		if leaf_meaning == (binder.sym_namespace | binder.sym_alias) {
			return 4
		}
		if leaf_meaning == (binder.sym_type | binder.sym_namespace | binder.sym_alias) {
			return 15
		}
		if leaf_meaning == binder.sym_type {
			return 5
		}
		if leaf_meaning == binder.sym_value {
			return 6
		}
		if leaf_meaning == binder.sym_namespace {
			return 7
		}
		return 0
	}
	if ns_meaning == binder.sym_namespace {
		if leaf_meaning == (binder.sym_type | binder.sym_alias) {
			return 8
		}
		if leaf_meaning == (binder.sym_value | binder.sym_alias) {
			return 9
		}
		if leaf_meaning == (binder.sym_namespace | binder.sym_alias) {
			return 10
		}
		if leaf_meaning == binder.sym_type {
			return 11
		}
		if leaf_meaning == binder.sym_value {
			return 12
		}
		return 0
	}
	if ns_meaning == leaf_meaning {
		if leaf_meaning == (binder.sym_type | binder.sym_alias) {
			return 13
		}
		if leaf_meaning == (binder.sym_value | binder.sym_alias) {
			return 14
		}
	}
	return 0
}

@[direct_array_access]
fn (mut c Checker) get_resolved_symbol_with_meaning(node mem.NodeId, leaf_meaning binder.SymbolFlags, ns_meaning binder.SymbolFlags) GlobalSymbolId {
	if node == mem.nil_node_id || isnil(c.bf) {
		return nil_global_symbol_id
	}
	lsym := c.bf.symbol_of(node)
	if lsym != mem.nil_symbol_id {
		gid := c.current_global_id(lsym)
		if gid != nil_global_symbol_id {
			gflags := c.env.symbol_flags(gid)
			if (gflags & leaf_meaning) != 0 {
				if (gflags & binder.sym_alias) == 0 || (leaf_meaning & ~binder.sym_alias) == 0 {
					return gid
				}
				target := c.resolve_alias(gid)
				if target != nil_global_symbol_id && target != gid {
					tflags := c.env.symbol_flags(target)
					if !((tflags & binder.sym_alias) == 0
						&& (tflags & (leaf_meaning & ~binder.sym_alias)) == 0) {
						return gid
					}
				} else {
					return gid
				}
			}
		}
	}
	mtag := meaning_cache_tag(leaf_meaning, ns_meaning)
	if mtag == 1 && c.file_idx == c.checking_file_idx && c.st_cur_sym_file == c.checking_file_idx
		&& voidptr(c.st_cur_sym_sf) == voidptr(c.sf) {
		dnid := st_node_dense_idx(c.sf, node)
		if dnid > 0 && dnid < c.st_cur_sym_len {
			cached := unsafe { c.st_cur_sym[dnid] }
			if _unlikely_(!c.store.shared) {
				if cached != 0 {
					return GlobalSymbolId(cached - 1)
				}
			} else if (cached >> 24) == unsafe { c.st_cur_sym[0] } {
				return GlobalSymbolId((cached & shared_cur_sym_val_mask) - 1)
			}
		}
	}
	rkey := if mtag != 0 && u32(c.sf.file_id) < 65536 && u32(node) < 0x1000_0000 {
		(u64(u32(c.sf.file_id)) << 32) | (u64(u32(node)) << 4) | mtag
	} else {
		u64(0)
	}
	if _unlikely_(!c.store.shared) {
		return c.resolve_symbol_with_meaning_nonshared(node, leaf_meaning, ns_meaning,
			rkey, mtag)
	}
	if mtag == 1 && c.file_idx == c.checking_file_idx && c.checking_file_idx >= 0
		&& !c.sf.is_declaration_file {
		return c.resolve_symbol_cur_shared(node, leaf_meaning, ns_meaning, rkey)
	}
	if rkey != 0 {
		if cached := c.res_sym_l1_get(rkey) {
			return GlobalSymbolId(cached - 1)
		}
	}
	return c.resolve_symbol_with_meaning_miss(node, leaf_meaning, ns_meaning, rkey)
}

const shared_cur_sym_sym_limit = 0x00ff_fffe
const shared_cur_sym_val_mask = u32(0x00ff_ffff)

@[noinline]
fn (mut c Checker) prepare_shared_cur_sym() u32 {
	if isnil(c.sf) || c.sf.is_declaration_file || c.checking_file_idx < 0
		|| c.file_idx != c.checking_file_idx || c.env.symbols.len >= shared_cur_sym_sym_limit {
		return 0
	}
	need := c.sf.tree.next_id
	if need <= 1 || need > st_cur_sym_max_nodes {
		c.reset_st_cur_sym()
		return 0
	}
	mut gen := u32(0)
	if isnil(c.st_cur_sym) || c.st_cur_sym_cap < need
		|| (c.st_cur_sym_cap > st_cur_sym_shrink_cap && need <= (st_cur_sym_shrink_cap >> 1)) {
		mut new_cap := u32(1024)
		for new_cap < need {
			new_cap <<= 1
		}
		if new_cap > st_cur_sym_max_nodes {
			new_cap = st_cur_sym_max_nodes
		}
		if !isnil(c.st_cur_sym) {
			mem.free_noscan(c.st_cur_sym)
		}
		c.st_cur_sym = mem.alloc_noscan_array[u32](int(new_cap))
		c.st_cur_sym_cap = new_cap
		gen = 1
	} else {
		prev_gen := unsafe { c.st_cur_sym[0] }
		if prev_gen == 0 || prev_gen >= 255 {
			unsafe {
				C.memset(c.st_cur_sym, 0, uint(c.st_cur_sym_cap) * sizeof(u32))
			}
			gen = 1
		} else {
			gen = prev_gen + 1
		}
	}
	unsafe {
		c.st_cur_sym[0] = gen
	}
	c.st_cur_sym_len = need
	c.st_cur_sym_sf = c.sf
	c.st_cur_sym_file = c.checking_file_idx
	return gen
}

@[direct_array_access; inline]
fn (mut c Checker) resolve_symbol_body(node mem.NodeId, k ast.SyntaxKind, leaf_meaning binder.SymbolFlags, ns_meaning binder.SymbolFlags, no_local_syms bool, id_atom mem.AtomId, is_global_only_id bool, bf_bloom_checked bool) GlobalSymbolId {
	mut res_gid := nil_global_symbol_id
	if k == .identifier {
		if id_atom != mem.empty_atom_id {
			if is_global_only_id || bf_bloom_checked {
				if !is_global_only_id {
					// bf_bloom_checked implies !no_local_syms and c.cur_nr already synced to c.bf.
					mut local_sym := c.cur_nr.resolve_atom(node, id_atom, leaf_meaning)
					if local_sym == mem.nil_symbol_id
						&& _unlikely_(c.sf.is_js() && node != mem.nil_node_id
							&& c.is_inside_jsdoc_node(node)) {
						local_sym = c.cur_nr.resolve_atom(c.sf.root, id_atom, leaf_meaning)
					}
					if local_sym != mem.nil_symbol_id {
						gid := c.current_global_id(local_sym)
						if gid != nil_global_symbol_id {
							if (c.env.symbol_flags(gid) & binder.sym_alias) != 0
								&& (leaf_meaning & ~binder.sym_alias) != 0 {
								target := c.resolve_alias(gid)
								if target != nil_global_symbol_id && target != gid
									&& (c.env.symbol_flags(target) & binder.sym_alias) == 0
									&& (c.env.symbol_flags(target) & (leaf_meaning & ~binder.sym_alias)) == 0 {
									// Value-only / non-type alias does not shadow outer/global type meaning.
								} else {
									res_gid = gid
								}
							} else {
								res_gid = gid
							}
						}
					}
				}
				if res_gid == nil_global_symbol_id {
					if !no_local_syms && c.bf_has_mod_decls_fast(unsafe { c.worker_ring() }) {
						res_gid = c.resolve_in_enclosing_modules(node, id_atom, leaf_meaning)
					}
					if res_gid == nil_global_symbol_id {
						res_gid = c.resolve_global_name_atom(id_atom, leaf_meaning)
					}
				}
			} else {
				res_gid = c.resolve_name_atom(node, id_atom, leaf_meaning)
			}
			if res_gid == nil_global_symbol_id && id_atom == c.jsx_atom {
				res_gid = c.get_jsx_namespace_symbol()
			}
		}
	} else {
		res_gid = c.resolve_qualified_or_prop_symbol(node, k, leaf_meaning, ns_meaning)
	}
	return res_gid
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_symbol_cur_shared(node mem.NodeId, leaf_meaning binder.SymbolFlags, ns_meaning binder.SymbolFlags, rkey u64) GlobalSymbolId {
	dnid := st_node_dense_idx(c.sf, node)
	if dnid == 0 || dnid >= st_cur_sym_max_nodes || c.env.symbols.len >= shared_cur_sym_sym_limit {
		return c.resolve_symbol_with_meaning_miss(node, leaf_meaning, ns_meaning, rkey)
	}
	mut gen := u32(0)
	if voidptr(c.st_cur_sym_sf) == voidptr(c.sf) && c.st_cur_sym_file == c.checking_file_idx {
		if dnid >= c.st_cur_sym_len {
			return c.resolve_symbol_with_meaning_miss(node, leaf_meaning, ns_meaning, rkey)
		}
		gen = unsafe { c.st_cur_sym[0] }
		cached := unsafe { c.st_cur_sym[dnid] }
		if (cached >> 24) == gen {
			return GlobalSymbolId((cached & shared_cur_sym_val_mask) - 1)
		}
	} else {
		gen = c.prepare_shared_cur_sym()
		if gen == 0 || dnid >= c.st_cur_sym_len {
			return c.resolve_symbol_with_meaning_miss(node, leaf_meaning, ns_meaning, rkey)
		}
	}
	k := c.sf.kind(node)
	no_local_syms := c.bf.symbols.items.len <= 1
	id_atom := if k == .identifier { c.sf.tree.identifier_atom(node) } else { mem.empty_atom_id }
	mut is_global_only_id := false
	mut bf_bloom_checked := false
	if k == .identifier && id_atom != mem.empty_atom_id {
		if no_local_syms {
			is_global_only_id = true
		} else if !isnil(c.bf.atom_bloom_ptr) {
			bf_bloom_checked = true
			if voidptr(c.cur_nr.bound) != voidptr(c.bf) {
				c.sync_cur_nr_fast()
			}
			if id_atom != c.cur_nr.const_atom && id_atom != c.cur_nr.default_atom
				&& !c.bf.may_contain_atom(id_atom) {
				is_global_only_id = true
			}
		}
	}
	res_gid := c.resolve_symbol_body(node, k, leaf_meaning, ns_meaning, no_local_syms, id_atom,
		is_global_only_id, bf_bloom_checked)
	val := u32(res_gid) + 1
	if voidptr(c.st_cur_sym_sf) == voidptr(c.sf) && c.st_cur_sym_file == c.checking_file_idx
		&& dnid > 0 && dnid < c.st_cur_sym_len && val <= shared_cur_sym_val_mask {
		gen_now := unsafe { c.st_cur_sym[0] }
		if gen_now == gen {
			unsafe {
				c.st_cur_sym[dnid] = (gen_now << 24) | val
			}
		}
	}
	return res_gid
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_symbol_with_meaning_nonshared(node mem.NodeId, leaf_meaning binder.SymbolFlags, ns_meaning binder.SymbolFlags, rkey u64, mtag u64) GlobalSymbolId {
	mut dnid := u32(0)
	mut use_cur_sym := mtag == 1 && !c.sf.is_declaration_file
		&& c.checking_file_idx >= 0 && c.file_idx == c.checking_file_idx
	if use_cur_sym {
		dnid = st_node_dense_idx(c.sf, node)
		if dnid == 0 || dnid >= st_cur_sym_max_nodes {
			use_cur_sym = false
		} else if voidptr(c.st_cur_sym_sf) == voidptr(c.sf)
			&& c.st_cur_sym_file == c.checking_file_idx {
			if dnid < c.st_cur_sym_len {
				cached := unsafe { c.st_cur_sym[dnid] }
				if cached != 0 {
					return GlobalSymbolId(cached - 1)
				}
			} else {
				use_cur_sym = false
			}
		} else {
			use_cur_sym = c.prepare_st_cur_sym() && dnid < c.st_cur_sym_len
		}
	}
	if !use_cur_sym && rkey != 0 {
		if cached := c.store.resolved_sym_cache.get(rkey) {
			return GlobalSymbolId(cached - 1)
		}
	}
	k := c.sf.kind(node)
	res_gid := if k == .identifier {
		atom := c.sf.tree.identifier_atom(node)
		r := c.resolve_name_atom(node, atom, leaf_meaning)
		if r == nil_global_symbol_id && atom != mem.empty_atom_id && atom == c.jsx_atom {
			c.get_jsx_namespace_symbol()
		} else {
			r
		}
	} else {
		c.resolve_qualified_or_prop_symbol(node, k, leaf_meaning, ns_meaning)
	}
	if use_cur_sym {
		if voidptr(c.st_cur_sym_sf) == voidptr(c.sf) && c.st_cur_sym_file == c.checking_file_idx
			&& dnid > 0 && dnid < c.st_cur_sym_len {
			unsafe {
				c.st_cur_sym[dnid] = u32(res_gid) + 1
			}
		}
	} else if rkey != 0 {
		c.store.resolved_sym_cache.set(rkey, u32(res_gid) + 1)
	}
	return res_gid
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_symbol_with_meaning_miss(node mem.NodeId, leaf_meaning binder.SymbolFlags, ns_meaning binder.SymbolFlags, rkey u64) GlobalSymbolId {
	mut l2_base := unsafe { &ResSymL2Slot(nil) }
	mut l2_idx := u64(0)
	if rkey != 0 && !isnil(c.shared_sym_types) && c.shared_sym_types.tags[3] != 0
		&& c.worker_id >= 0 && u64(c.worker_id) < c.shared_sym_types.tags[2] {
		l2_slots := if c.shared_sym_types.tags[4] != 0 {
			int(c.shared_sym_types.tags[4])
		} else {
			res_sym_l2_slots
		}
		l2_base = unsafe { &ResSymL2Slot(voidptr(c.shared_sym_types.tags[3])) + (c.worker_id * l2_slots) }
		l2_idx = (((rkey ^ (rkey >> 29)) * u64(0x9e37_79b9_7f4a_7c15)) >> 32) & u64(l2_slots - 2)
		l2_s0 := unsafe { &l2_base[l2_idx] }
		if l2_s0.key == rkey {
			cached := l2_s0.val
			c.res_sym_l1_put(rkey, cached)
			return GlobalSymbolId(cached - 1)
		}
		l2_s1 := unsafe { &l2_base[l2_idx + 1] }
		if l2_s1.key == rkey {
			cached := l2_s1.val
			c.res_sym_l1_put(rkey, cached)
			return GlobalSymbolId(cached - 1)
		}
	}
	k := c.sf.kind(node)
	no_local_syms := c.bf.symbols.items.len <= 1
	id_atom := if k == .identifier { c.sf.tree.identifier_atom(node) } else { mem.empty_atom_id }
	mut is_global_only_id := false
	mut bf_bloom_checked := false
	if k == .identifier && id_atom != mem.empty_atom_id {
		if no_local_syms {
			is_global_only_id = true
		} else if !isnil(c.bf.atom_bloom_ptr) {
			bf_bloom_checked = true
			if voidptr(c.cur_nr.bound) != voidptr(c.bf) {
				c.sync_cur_nr_fast()
			}
			if id_atom != c.cur_nr.const_atom && id_atom != c.cur_nr.default_atom
				&& !c.bf.may_contain_atom(id_atom) {
				is_global_only_id = true
			}
		}
	}
	share_cross_file := rkey != 0
		&& (c.file_idx != c.checking_file_idx || c.sf.is_declaration_file)
		&& !is_global_only_id
	rsym_h := if share_cross_file { fast_pair_hash(rkey) } else { u64(0) }
	if share_cross_file {
		if sc := c.store.shared_resolved_sym_cache.get_with_hash(rkey, rsym_h) {
			ring := unsafe { c.worker_ring() }
			if !isnil(ring) {
				_ = test_and_set_ring_bit(unsafe { &ring.promoted_rsym_bits[0] },
					promoted_rsym_mask, rkey)
			}
			c.res_sym_l1_put(rkey, sc)
			if !isnil(l2_base) {
				mut l2_s0 := unsafe { &l2_base[l2_idx] }
				mut l2_s1 := unsafe { &l2_base[l2_idx + 1] }
				mut l2_dst := if l2_s0.key == 0 {
					l2_s0
				} else if l2_s1.key == 0 {
					l2_s1
				} else if ((rkey >> 4) & 1) == 0 {
					l2_s0
				} else {
					l2_s1
				}
				l2_dst.key = rkey
				l2_dst.val = sc
			}
			return GlobalSymbolId(sc - 1)
		}
	}
	res_gid := c.resolve_symbol_body(node, k, leaf_meaning, ns_meaning, no_local_syms, id_atom,
		is_global_only_id, bf_bloom_checked)
	if rkey != 0 {
		mut val := u32(res_gid) + 1
		if share_cross_file && (res_gid != nil_global_symbol_id || k != .identifier)
			&& !(k == .identifier && res_gid != nil_global_symbol_id
				&& (c.env.symbol_flags(res_gid) & binder.sym_type_parameter) != 0) {
			ring := unsafe { c.worker_ring() }
			if isnil(ring)
				|| test_and_set_ring_bit(unsafe { &ring.promoted_rsym_bits[0] },
					promoted_rsym_mask, rkey) {
				val = c.store.shared_resolved_sym_cache.insert_or_get_hashed(rkey, rsym_h,
					val)
			}
		}
		c.res_sym_l1_put(rkey, val)
		if !isnil(l2_base) {
			mut l2_s0 := unsafe { &l2_base[l2_idx] }
			mut l2_s1 := unsafe { &l2_base[l2_idx + 1] }
			mut l2_dst := if l2_s0.key == 0 {
				l2_s0
			} else if l2_s1.key == 0 {
				l2_s1
			} else if ((rkey >> 4) & 1) == 0 {
				l2_s0
			} else {
				l2_s1
			}
			l2_dst.key = rkey
			l2_dst.val = val
		}
		return GlobalSymbolId(val - 1)
	}
	return res_gid
}

@[direct_array_access]
fn (mut c Checker) resolve_member_symbol_cached(resolved_l GlobalSymbolId, atom mem.AtomId, rname string) GlobalSymbolId {
	if resolved_l == nil_global_symbol_id || atom == mem.empty_atom_id {
		return nil_global_symbol_id
	}
	mkey := if c.store.shared && u32(resolved_l) < 0x8000_0000 && u32(atom) < 0x8000_0000 {
		(u64(1) << 63) | (u64(u32(resolved_l)) << 31) | u64(u32(atom))
	} else {
		u64(0)
	}
	mut l2_base := unsafe { &ResSymL2Slot(nil) }
	mut l2_idx := u64(0)
	if mkey != 0 {
		if cached := c.res_sym_l1_get(mkey) {
			return GlobalSymbolId(cached - 1)
		}
		if !isnil(c.shared_sym_types) && c.shared_sym_types.tags[3] != 0
			&& c.worker_id >= 0 && u64(c.worker_id) < c.shared_sym_types.tags[2] {
			l2_slots := if c.shared_sym_types.tags[4] != 0 {
				int(c.shared_sym_types.tags[4])
			} else {
				res_sym_l2_slots
			}
			l2_base = unsafe { &ResSymL2Slot(voidptr(c.shared_sym_types.tags[3])) + (c.worker_id * l2_slots) }
			l2_idx = (((mkey ^ (mkey >> 29)) * u64(0x9e37_79b9_7f4a_7c15)) >> 32) & u64(l2_slots - 2)
			l2_s0 := unsafe { &l2_base[l2_idx] }
			if l2_s0.key == mkey {
				cached := l2_s0.val
				c.res_sym_l1_put(mkey, cached)
				return GlobalSymbolId(cached - 1)
			}
			l2_s1 := unsafe { &l2_base[l2_idx + 1] }
			if l2_s1.key == mkey {
				cached := l2_s1.val
				c.res_sym_l1_put(mkey, cached)
				return GlobalSymbolId(cached - 1)
			}
		}
	}
	res := c.resolve_member_symbol(resolved_l, atom, rname)
	if mkey != 0 {
		val := u32(res) + 1
		c.res_sym_l1_put(mkey, val)
		if !isnil(l2_base) {
			mut l2_s0 := unsafe { &l2_base[l2_idx] }
			mut l2_s1 := unsafe { &l2_base[l2_idx + 1] }
			mut l2_dst := if l2_s0.key == 0 {
				l2_s0
			} else if l2_s1.key == 0 {
				l2_s1
			} else if ((mkey >> 4) & 1) == 0 {
				l2_s0
			} else {
				l2_s1
			}
			l2_dst.key = mkey
			l2_dst.val = val
		}
	}
	return res
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_member_symbol(resolved_l GlobalSymbolId, atom mem.AtomId, _ string) GlobalSymbolId {
	rl_sym := c.env.get_symbol_compact(resolved_l)
	if rl_sym.first_export != 0 {
		if exp := c.env.get_export(resolved_l, atom) {
			return exp
		}
	}
	if rl_sym.first_member != 0 {
		if mem_s := c.env.get_member(resolved_l, atom) {
			return mem_s
		}
	}
	if rl_sym.first_export != 0 {
		if exp_eq := c.env.get_export(resolved_l, c.export_eq_atom) {
			eq_resolved := c.resolve_alias(exp_eq)
			if exp := c.env.get_export(eq_resolved, atom) {
				return exp
			}
			if mem_s := c.env.get_member(eq_resolved, atom) {
				return mem_s
			}
		}
	}
	if (rl_sym.flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
		re_exp := c.lookup_symbol_module_export_atom(resolved_l, atom, 0)
		if re_exp != nil_global_symbol_id {
			return re_exp
		}
	}
	if rl_sym.is_builtin && rl_sym.name_atom == c.global_this_atom {
		g := c.env.lookup_global_atom(atom)
		if g != nil_global_symbol_id {
			return g
		}
	}
	return nil_global_symbol_id
}

@[direct_array_access; noinline]
fn (mut c Checker) resolve_qualified_or_prop_symbol(node mem.NodeId, k ast.SyntaxKind, leaf_meaning binder.SymbolFlags, ns_meaning binder.SymbolFlags) GlobalSymbolId {
	if k == .qualified_name {
		left := c.sf.tree.get_node_field_row(node, &ast.slot_left)
		right := c.sf.tree.get_node_field_row(node, &ast.slot_right)
		lsym_g := c.get_resolved_symbol_with_meaning(left, ns_meaning, ns_meaning)
		if lsym_g != nil_global_symbol_id {
			resolved_l := c.resolve_alias(lsym_g)
			mut atom := c.sf.tree.identifier_atom(right)
			if atom == mem.empty_atom_id {
				atom = c.intern_atom(c.sf.tree.identifier_text(right))
			}
			return c.resolve_member_symbol_cached(resolved_l, atom, '')
		} else if c.sf.kind(left) == .identifier
			&& c.sf.tree.identifier_atom(left) == c.global_this_atom {
			mut atom := c.sf.tree.identifier_atom(right)
			if atom == mem.empty_atom_id {
				atom = c.intern_atom(c.sf.tree.identifier_text(right))
			}
			g := c.env.lookup_global_atom(atom)
			if g != nil_global_symbol_id {
				if (c.env.symbol_flags(g) & leaf_meaning) != 0 {
					return g
				}
			}
		}
	}
	if k == .property_access_expression {
		left := c.sf.tree.expression_of(node)
		right := c.sf.tree.name_of(node)
		lsym_g := c.get_resolved_symbol_with_meaning(left, ns_meaning, ns_meaning)
		if lsym_g != nil_global_symbol_id {
			resolved_l := c.resolve_alias(lsym_g)
			mut atom := if c.sf.kind(right) == .identifier {
				c.sf.tree.identifier_atom(right)
			} else {
				mem.empty_atom_id
			}
			mut rname := ''
			if atom == mem.empty_atom_id {
				rname = c.sf.tree.text_of(right)
				if rname != '' {
					atom = c.intern_atom(rname)
				}
			}
			if atom != mem.empty_atom_id {
				return c.resolve_member_symbol_cached(resolved_l, atom, rname)
			}
		}
	}
	return nil_global_symbol_id
}

@[noinline]
fn (mut c Checker) compute_bf_has_mod_decls() bool {
	if isnil(c.bf) {
		return false
	}
	for s_i in 1 .. c.bf.symbols.items.len {
		if (c.bf.symbols.items[s_i].flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) resolve_in_enclosing_modules(location mem.NodeId, atom mem.AtomId, meaning binder.SymbolFlags) GlobalSymbolId {
	mut cur := location
	for cur != mem.nil_node_id {
		if c.sf.kind(cur) == .module_declaration {
			mod_gid := c.get_resolved_module_symbol(cur)
			if mod_gid != nil_global_symbol_id {
				if exp_gid := c.env.get_export(mod_gid, atom) {
					if (c.env.symbol_flags(exp_gid) & meaning) != 0 {
						return exp_gid
					}
				}
				if mem_gid := c.env.get_member(mod_gid, atom) {
					if (c.env.symbol_flags(mem_gid) & meaning) != 0 {
						return mem_gid
					}
				}
			}
		}
		cur = c.sf.tree.parent(cur)
	}
	return nil_global_symbol_id
}

@[inline]
fn bf_atom_bloom_test(bloom &u64, atom mem.AtomId) bool {
	h := u64(u32(atom)) * u64(0x9e37_79b9_7f4a_7c15)
	b1 := (h >> 55) & 511
	b2 := (h >> 46) & 511
	unsafe {
		return ((bloom[b1 >> 6] >> (b1 & 63)) & 1) != 0
			&& ((bloom[b2 >> 6] >> (b2 & 63)) & 1) != 0
	}
}

@[direct_array_access; noinline]
fn fill_bf_atom_bloom(bf &binder.BoundFile, bloom &u64) bool {
	if isnil(bf) || bf.has_expando_assignments || bf.symbols.items.len < 24
		|| bf.symbols.items.len > 384 {
		return false
	}
	unsafe {
		C.memset(bloom, 0, 64)
	}
	for si in 1 .. bf.symbols.items.len {
		a := bf.symbols.items[si].name_atom
		if a == mem.empty_atom_id {
			continue
		}
		h := u64(u32(a)) * u64(0x9e37_79b9_7f4a_7c15)
		b1 := (h >> 55) & 511
		b2 := (h >> 46) & 511
		unsafe {
			mut p1 := bloom + (b1 >> 6)
			*p1 |= u64(1) << (b1 & 63)
			mut p2 := bloom + (b2 >> 6)
			*p2 |= u64(1) << (b2 & 63)
		}
	}
	return true
}

@[direct_array_access; noinline]
fn (mut c Checker) init_cur_bf_bloom(mut ring UnionCallRing) {
	ring.cur_bf_atom_bloom_ptr = voidptr(c.bf)
	if !fill_bf_atom_bloom(c.bf, unsafe { &ring.cur_bf_atom_bloom[0] }) {
		ring.cur_bf_atom_bloom_ok = false
		ring.cur_bf_bloom_lookups = 0
		return
	}
	ring.cur_bf_atom_bloom_ok = true
	ring.cur_bf_bloom_lookups = 2
}

@[direct_array_access; noinline]
fn (mut c Checker) init_xbf_bloom(mut ring UnionCallRing) {
	ring.xbf_atom_bloom_ptr = voidptr(c.bf)
	if !fill_bf_atom_bloom(c.bf, unsafe { &ring.xbf_atom_bloom[0] }) {
		ring.xbf_atom_bloom_ok = false
		ring.xbf_bloom_lookups = 0
		return
	}
	ring.xbf_atom_bloom_ok = true
	ring.xbf_bloom_lookups = 2
}

@[noinline]
fn (mut c Checker) sync_cur_nr_fallback() {
	c.cur_nr = binder.new_name_resolver(c.bf, c.env.options, binder.nil_symbol_table_id)
}

@[inline]
fn (mut c Checker) sync_cur_nr_fast() {
	if !isnil(c.bf) && (c.bf.lazy_init_mask & binder.bf_atoms_cached) != 0 {
		c.cur_nr = binder.NameResolver{
			bound:        unsafe { c.bf }
			globals:      binder.nil_symbol_table_id
			default_atom: c.bf.cached_default_atom
			global_atom:  c.bf.cached_global_atom
			const_atom:   c.bf.cached_const_atom
		}
		return
	}
	c.sync_cur_nr_fallback()
}

@[inline]
fn (mut c Checker) bf_has_mod_decls_fast(ring &UnionCallRing) bool {
	if isnil(c.bf) || c.bf.symbols.items.len <= 1 {
		return false
	}
	hm_cached := c.bf.has_mod_decls_cached()
	if hm_cached != 0 {
		return hm_cached == 2
	}
	return c.bf_has_mod_decls_cached(ring)
}

@[noinline]
fn (mut c Checker) bf_has_mod_decls_cached(ring &UnionCallRing) bool {
	if isnil(c.bf) || c.bf.symbols.items.len <= 1 {
		return false
	}
	hm_cached := c.bf.has_mod_decls_cached()
	if hm_cached != 0 {
		return hm_cached == 2
	}
	fid_u := if !isnil(c.sf) { u32(c.sf.file_id) } else { u32(0) }
	if !isnil(ring) && fid_u > 0 && fid_u < 16384 {
		widx := fid_u >> 5
		sh := (fid_u & 31) << 1
		unsafe {
			bits := (ring.bf_has_mod_bits[widx] >> sh) & 3
			if bits != 0 {
				return bits == 2
			}
			shared_b := c.store.get_bf_has_mod_decls_cached(fid_u)
			if shared_b != 0 {
				mut pw := &ring.bf_has_mod_bits[0] + widx
				*pw |= (u64(shared_b) << sh)
				return shared_b == 2
			}
			hm := c.compute_bf_has_mod_decls()
			c.store.set_bf_has_mod_decls_cached(fid_u, hm)
			mut pw := &ring.bf_has_mod_bits[0] + widx
			*pw |= (u64(if hm { 2 } else { 1 }) << sh)
			return hm
		}
	}
	if fid_u > 0 {
		shared_b := c.store.get_bf_has_mod_decls_cached(fid_u)
		if shared_b != 0 {
			return shared_b == 2
		}
		hm := c.compute_bf_has_mod_decls()
		c.store.set_bf_has_mod_decls_cached(fid_u, hm)
		return hm
	}
	return c.compute_bf_has_mod_decls()
}

@[inline]
fn (c &Checker) resolve_global_name_atom(atom mem.AtomId, meaning binder.SymbolFlags) GlobalSymbolId {
	if atom == mem.empty_atom_id {
		return nil_global_symbol_id
	}
	ggid := c.env.lookup_global_atom(atom)
	if ggid != nil_global_symbol_id && (c.env.symbol_flags(ggid) & meaning) != 0 {
		return ggid
	}
	return nil_global_symbol_id
}

@[direct_array_access]
pub fn (mut c Checker) resolve_name_atom_checked(location mem.NodeId, atom mem.AtomId, meaning binder.SymbolFlags, skip_local bool) GlobalSymbolId {
	if atom == mem.empty_atom_id || isnil(c.bf) {
		return nil_global_symbol_id
	}
	if !skip_local {
		if c.bf.symbols.items.len <= 1 {
			return c.resolve_global_name_atom(atom, meaning)
		}
		if voidptr(c.cur_nr.bound) != voidptr(c.bf) {
			c.sync_cur_nr_fast()
		}
		mut local_sym := c.cur_nr.resolve_atom(location, atom, meaning)
		if local_sym == mem.nil_symbol_id
			&& _unlikely_(c.sf.is_js() && location != mem.nil_node_id
				&& c.is_inside_jsdoc_node(location)) {
			local_sym = c.cur_nr.resolve_atom(c.sf.root, atom, meaning)
		}
		if local_sym != mem.nil_symbol_id {
			gid := c.current_global_id(local_sym)
			if gid != nil_global_symbol_id {
				if (c.env.symbol_flags(gid) & binder.sym_alias) != 0
					&& (meaning & ~binder.sym_alias) != 0 {
					target := c.resolve_alias(gid)
					if target != nil_global_symbol_id && target != gid
						&& (c.env.symbol_flags(target) & binder.sym_alias) == 0
						&& (c.env.symbol_flags(target) & (meaning & ~binder.sym_alias)) == 0 {
						// Value-only / non-type alias does not shadow outer/global type meaning.
					} else {
						return gid
					}
				} else {
					return gid
				}
			}
		}
	}
	if location != mem.nil_node_id && c.bf.symbols.items.len > 1 {
		ring := unsafe { c.worker_ring() }
		if c.bf_has_mod_decls_fast(ring) {
			mod_res := c.resolve_in_enclosing_modules(location, atom, meaning)
			if mod_res != nil_global_symbol_id {
				return mod_res
			}
		}
	}
	ggid := c.env.lookup_global_atom(atom)
	if ggid != nil_global_symbol_id {
		if (c.env.symbol_flags(ggid) & meaning) != 0 {
			return ggid
		}
	}
	return nil_global_symbol_id
}

@[noinline]
pub fn (mut c Checker) resolve_name_atom(location mem.NodeId, atom mem.AtomId, meaning binder.SymbolFlags) GlobalSymbolId {
	if atom == mem.empty_atom_id || isnil(c.bf) {
		return nil_global_symbol_id
	}
	if c.bf.symbols.items.len <= 1 {
		return c.resolve_global_name_atom(atom, meaning)
	}
	if voidptr(c.cur_nr.bound) != voidptr(c.bf) {
		c.sync_cur_nr_fast()
	}
	mut skip_local := false
	mut ring := unsafe { &UnionCallRing(nil) }
	if !isnil(c.bf.atom_bloom_ptr) {
		if atom != c.cur_nr.const_atom && atom != c.cur_nr.default_atom
			&& !c.bf.may_contain_atom(atom) {
			skip_local = true
		}
	} else {
		ring = unsafe { c.worker_ring() }
		if !isnil(ring) {
			if c.file_idx == c.checking_file_idx || c.checking_file_idx < 0 {
				if ring.cur_bf_atom_bloom_ptr != voidptr(c.bf) {
					ring.cur_bf_atom_bloom_ptr = voidptr(c.bf)
					ring.cur_bf_atom_bloom_ok = false
					ring.cur_bf_bloom_lookups = 1
				} else if ring.cur_bf_atom_bloom_ok {
					if atom != c.cur_nr.const_atom && atom != c.cur_nr.default_atom
						&& !bf_atom_bloom_test(unsafe { &ring.cur_bf_atom_bloom[0] }, atom) {
						skip_local = true
					}
				} else if ring.cur_bf_bloom_lookups == 1 {
					c.init_cur_bf_bloom(mut ring)
				}
			} else if ring.cur_bf_atom_bloom_ptr == voidptr(c.bf) {
				if ring.cur_bf_atom_bloom_ok {
					if atom != c.cur_nr.const_atom && atom != c.cur_nr.default_atom
						&& !bf_atom_bloom_test(unsafe { &ring.cur_bf_atom_bloom[0] }, atom) {
						skip_local = true
					}
				}
			} else if ring.xbf_atom_bloom_ptr != voidptr(c.bf) {
				ring.xbf_atom_bloom_ptr = voidptr(c.bf)
				ring.xbf_atom_bloom_ok = false
				ring.xbf_bloom_lookups = 1
			} else if ring.xbf_atom_bloom_ok {
				if atom != c.cur_nr.const_atom && atom != c.cur_nr.default_atom
					&& !bf_atom_bloom_test(unsafe { &ring.xbf_atom_bloom[0] }, atom) {
					skip_local = true
				}
			} else if ring.xbf_bloom_lookups == 1 {
				c.init_xbf_bloom(mut ring)
			}
		}
	}
	if !skip_local {
		mut local_sym := c.cur_nr.resolve_atom(location, atom, meaning)
		if local_sym == mem.nil_symbol_id
			&& _unlikely_(c.sf.is_js() && location != mem.nil_node_id
				&& c.is_inside_jsdoc_node(location)) {
			local_sym = c.cur_nr.resolve_atom(c.sf.root, atom, meaning)
		}
		if local_sym != mem.nil_symbol_id {
			gid := c.current_global_id(local_sym)
			if gid != nil_global_symbol_id {
				if (c.env.symbol_flags(gid) & binder.sym_alias) != 0
					&& (meaning & ~binder.sym_alias) != 0 {
					target := c.resolve_alias(gid)
					if target != nil_global_symbol_id && target != gid
						&& (c.env.symbol_flags(target) & binder.sym_alias) == 0
						&& (c.env.symbol_flags(target) & (meaning & ~binder.sym_alias)) == 0 {
						// Value-only / non-type alias does not shadow outer/global type meaning.
					} else {
						return gid
					}
				} else {
					return gid
				}
			}
		}
	}
	if location != mem.nil_node_id && c.bf.symbols.items.len > 1 {
		if isnil(ring) {
			ring = unsafe { c.worker_ring() }
		}
		if c.bf_has_mod_decls_fast(ring) {
			mod_res := c.resolve_in_enclosing_modules(location, atom, meaning)
			if mod_res != nil_global_symbol_id {
				return mod_res
			}
		}
	}
	ggid := c.env.lookup_global_atom(atom)
	if ggid != nil_global_symbol_id {
		if (c.env.symbol_flags(ggid) & meaning) != 0 {
			return ggid
		}
	}
	return nil_global_symbol_id
}

pub fn (mut c Checker) resolve_name(location mem.NodeId, name string, meaning binder.SymbolFlags) GlobalSymbolId {
	if name == '' || isnil(c.bf) {
		return nil_global_symbol_id
	}
	return c.resolve_name_atom(location, c.intern_atom(name), meaning)
}

@[noinline]
fn (mut c Checker) get_resolved_module_symbol(mod_node mem.NodeId) GlobalSymbolId {
	if mod_node == mem.nil_node_id {
		return nil_global_symbol_id
	}
	direct := c.get_resolved_symbol(mod_node)
	parent := c.sf.tree.parent(mod_node)
	if parent != mem.nil_node_id {
		mut p := parent
		for p != mem.nil_node_id {
			if c.sf.kind(p) == .module_declaration {
				m_name := c.sf.tree.text_of(c.sf.tree.name_of(mod_node))
				if is_global_aug_node(c.sf, p) {
					if m_name != '' {
						gg := c.env.lookup_global(m_name)
						if gg != nil_global_symbol_id {
							return gg
						}
					}
					break
				}
				outer := c.get_resolved_module_symbol(p)
				if outer != nil_global_symbol_id {
					if m_name != '' {
						if exp := c.env.get_export(outer, c.intern_atom(m_name)) {
							return exp
						}
					}
				}
				break
			}
			p = c.sf.tree.parent(p)
		}
	}
	return direct
}

pub fn (mut c Checker) resolve_alias(sym_id GlobalSymbolId) GlobalSymbolId {
	if sym_id == nil_global_symbol_id {
		return nil_global_symbol_id
	}
	if (c.env.symbol_flags(sym_id) & binder.sym_alias) == 0 {
		return sym_id
	}
	if links := c.symbol_links.get(u64(sym_id)) {
		if links.resolved_alias != nil_global_symbol_id {
			return links.resolved_alias
		}
	}
	if !isnil(c.shared_sym_types) {
		cached := c.shared_sym_types.load_slot(c.shared_sym_types.resolved_aliases, sym_id)
		if cached != 0 {
			res := GlobalSymbolId(cached)
			mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
			links.resolved_alias = res
			c.symbol_links.set(u64(sym_id), links)
			return res
		}
	}
	if c.active_alias_resolving.contains(u64(sym_id)) {
		return sym_id
	}
	c.active_alias_resolving.set(u64(sym_id), 1)
	res := c.resolve_alias_worker(sym_id)
	c.active_alias_resolving.delete(u64(sym_id))
	if res != nil_global_symbol_id && c.active_alias_resolving.count() == 0 {
		mut final_res := res
		if !isnil(c.shared_sym_types) {
			final_res = GlobalSymbolId(c.shared_sym_types.cas_slot(c.shared_sym_types.resolved_aliases,
				sym_id, u64(res)))
		}
		mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
		links.resolved_alias = final_res
		c.symbol_links.set(u64(sym_id), links)
		return final_res
	}
	return res
}

fn (mut c Checker) resolve_node_esm_cjs_default(from_fid mem.FileId, target_fid mem.FileId, spec_txt string) GlobalSymbolId {
	mk := c.env.options.get_emit_module_kind()
	if mk !in [.node16, .node18, .node20, .nodenext] {
		return nil_global_symbol_id
	}
	from_sf := c.env.source_file(from_fid)
	if isnil(from_sf) {
		return nil_global_symbol_id
	}
	from_is_esm := from_sf.file_name.ends_with('.mts') || from_sf.file_name.ends_with('.mjs')
		|| from_sf.file_name.ends_with('.d.mts')
	if !from_is_esm {
		return nil_global_symbol_id
	}
	mut tgt_is_cjs := spec_txt.ends_with('.cjs') || spec_txt.ends_with('.cts')
	if !tgt_is_cjs && target_fid != mem.nil_file_id {
		tgt_sf := c.env.source_file(target_fid)
		if !isnil(tgt_sf) {
			tgt_is_cjs = tgt_sf.file_name.ends_with('.cts') || tgt_sf.file_name.ends_with('.cjs')
				|| tgt_sf.file_name.ends_with('.d.cts')
				|| tgt_sf.common_js_module_indicator != mem.nil_node_id
		}
	}
	if !tgt_is_cjs {
		return nil_global_symbol_id
	}
	mut mod_gid := nil_global_symbol_id
	if target_fid != mem.nil_file_id {
		t_idx := c.env.file_index(target_fid)
		if t_idx >= 0 {
			mod_gid = c.env.module_symbols[t_idx]
		}
	}
	if mod_gid == nil_global_symbol_id && spec_txt != '' {
		mod_gid = c.env.lookup_ambient_module(spec_txt)
	}
	if mod_gid == nil_global_symbol_id {
		return nil_global_symbol_id
	}
	if exp_eq := c.env.get_export(mod_gid, c.export_eq_atom) {
		return exp_eq
	}
	return mod_gid
}

fn (mut c Checker) resolve_alias_worker(sym_id GlobalSymbolId) GlobalSymbolId {
	mut cur := sym_id
	for depth := 0; depth < 32 && cur != nil_global_symbol_id; depth++ {
		sym := c.env.get_symbol_compact(cur)
		if (sym.flags & binder.sym_alias) == 0 {
			return cur
		}
		decl := c.env.symbol_decl_first(cur) or { return cur }
		sf := c.env.source_file(decl.file_id)
		if isnil(sf) {
			return cur
		}
		dk := sf.kind(decl.node)
		match dk {
			.import_specifier {
				named_imports := sf.tree.parent(decl.node)
				ic := sf.tree.parent(named_imports)
				imp_decl := sf.tree.parent(ic)
				mod_spec := sf.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
				if mod_spec == mem.nil_node_id {
					return cur
				}
				spec_txt := sf.tree.literal_text(mod_spec)
				target_fid := c.env.resolve_import_node(decl.file_id, mod_spec, spec_txt)
				prop_name := sf.tree.get_node_field_row(decl.node, &ast.slot_property_name)
				exp_name := sf.tree.text_of(if prop_name != mem.nil_node_id {
					prop_name
				} else {
					sf.tree.name_of(decl.node)
				})
				if exp_name == 'default' {
					cjs_def := c.resolve_node_esm_cjs_default(decl.file_id, target_fid,
						spec_txt)
					if cjs_def != nil_global_symbol_id {
						return cjs_def
					}
				}
				next := c.lookup_module_export(target_fid, spec_txt, exp_name)
				if next == nil_global_symbol_id || next == cur {
					return cur
				}
				cur = next
			}
			.import_clause {
				imp_decl := sf.tree.parent(decl.node)
				mod_spec := sf.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
				if mod_spec == mem.nil_node_id {
					return cur
				}
				spec_txt := sf.tree.literal_text(mod_spec)
				target_fid := c.env.resolve_import_node(decl.file_id, mod_spec, spec_txt)
				cjs_def := c.resolve_node_esm_cjs_default(decl.file_id, target_fid, spec_txt)
				if cjs_def != nil_global_symbol_id {
					return cjs_def
				}
				mut next := c.lookup_module_export(target_fid, spec_txt, 'default')
				if next == nil_global_symbol_id {
					next = c.lookup_module_export(target_fid, spec_txt, 'export=')
				}
				if next == nil_global_symbol_id
					&& (c.env.options.es_module_interop == .ts_true
						|| c.env.options.allow_synthetic_default_imports == .ts_true) {
					if target_fid != mem.nil_file_id {
						t_idx := c.env.file_index(target_fid)
						if t_idx >= 0 && c.env.module_symbols[t_idx] != nil_global_symbol_id {
							return c.env.module_symbols[t_idx]
						}
					}
					amb := c.env.lookup_ambient_module(spec_txt)
					if amb != nil_global_symbol_id {
						return amb
					}
				}
				if next == nil_global_symbol_id || next == cur {
					return cur
				}
				cur = next
			}
			.namespace_import {
				ic := sf.tree.parent(decl.node)
				imp_decl := sf.tree.parent(ic)
				mod_spec := sf.tree.get_node_field_row(imp_decl, &ast.slot_module_specifier)
				if mod_spec == mem.nil_node_id {
					return cur
				}
				spec_txt := sf.tree.literal_text(mod_spec)
				target_fid := c.env.resolve_import_node(decl.file_id, mod_spec, spec_txt)
				if target_fid != mem.nil_file_id {
					t_idx := c.env.file_index(target_fid)
					if t_idx >= 0 && c.env.module_symbols[t_idx] != nil_global_symbol_id {
						return c.env.module_symbols[t_idx]
					}
				}
				amb := c.env.lookup_ambient_module(spec_txt)
				if amb != nil_global_symbol_id {
					return amb
				}
				return cur
			}
			.import_equals_declaration {
				mref := sf.tree.get_node_field_row(decl.node, &ast.slot_module_reference)
				if sf.kind(mref) == .external_module_reference {
					expr := sf.tree.expression_of(mref)
					spec_txt := sf.tree.literal_text(expr)
					mut mod_gid := nil_global_symbol_id
					if sf.kind(decl.node) != .source_file && spec_txt != ''
						&& !spec_txt.starts_with('.') && !spec_txt.starts_with('/') {
						mod_gid = c.env.lookup_ambient_module(spec_txt)
					}
					if mod_gid == nil_global_symbol_id {
						target_fid := c.env.resolve_import_node(decl.file_id, expr, spec_txt)
						if target_fid != mem.nil_file_id {
							t_idx := c.env.file_index(target_fid)
							if t_idx >= 0 {
								mod_gid = c.env.module_symbols[t_idx]
							}
						}
						if mod_gid == nil_global_symbol_id && spec_txt != '' {
							mod_gid = c.env.lookup_ambient_module(spec_txt)
						}
					}
					if mod_gid != nil_global_symbol_id {
						exp_eq := c.lookup_symbol_module_export_atom(mod_gid, c.export_eq_atom, 0)
						if exp_eq != nil_global_symbol_id && exp_eq != cur {
							cur = exp_eq
							continue
						}
						if mod_gid != cur {
							cur = mod_gid
							continue
						}
					}
					return cur
				}
				prev_sf, prev_bf, prev_idx := c.enter_file(decl.file_id)
				target := c.get_resolved_symbol(mref)
				c.restore_file(prev_sf, prev_bf, prev_idx)
				if target == nil_global_symbol_id || target == cur {
					return cur
				}
				cur = target
			}
			.export_specifier {
				named_exps := sf.tree.parent(decl.node)
				exp_decl := sf.tree.parent(named_exps)
				mod_spec := sf.tree.get_node_field_row(exp_decl, &ast.slot_module_specifier)
				prop_name := sf.tree.get_node_field_row(decl.node, &ast.slot_property_name)
				exp_name := sf.tree.text_of(if prop_name != mem.nil_node_id {
					prop_name
				} else {
					sf.tree.name_of(decl.node)
				})
				if mod_spec != mem.nil_node_id {
					spec_txt := sf.tree.literal_text(mod_spec)
					target_fid := c.env.resolve_import_node(decl.file_id, mod_spec, spec_txt)
					if exp_name == 'default' {
						cjs_def := c.resolve_node_esm_cjs_default(decl.file_id, target_fid,
							spec_txt)
						if cjs_def != nil_global_symbol_id {
							return cjs_def
						}
					}
					next := c.lookup_module_export(target_fid, spec_txt, exp_name)
					if next == nil_global_symbol_id || next == cur {
						return cur
					}
					cur = next
				} else {
					prev_sf, prev_bf, prev_idx := c.enter_file(decl.file_id)
					mut next := c.resolve_name(decl.node, exp_name, binder.sym_value | binder.sym_type | binder.sym_namespace)
					if next == nil_global_symbol_id || next == cur {
						mut loc := exp_decl
						mut alt := c.resolve_name(loc, exp_name, binder.sym_alias)
						if alt == cur && loc != mem.nil_node_id {
							p_loc := c.sf.tree.parent(loc)
							if p_loc != mem.nil_node_id {
								gp_loc := c.sf.tree.parent(p_loc)
								if gp_loc != mem.nil_node_id {
									alt = c.resolve_name(gp_loc, exp_name, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
								}
							}
						}
						if alt != nil_global_symbol_id && alt != cur {
							next = alt
						}
					}
					c.restore_file(prev_sf, prev_bf, prev_idx)
					if next == nil_global_symbol_id || next == cur {
						return cur
					}
					cur = next
				}
			}
			.export_assignment {
				expr := sf.tree.expression_of(decl.node)
				prev_sf, prev_bf, prev_idx := c.enter_file(decl.file_id)
				target := c.get_resolved_symbol(expr)
				c.restore_file(prev_sf, prev_bf, prev_idx)
				if target == nil_global_symbol_id || target == cur {
					return cur
				}
				cur = target
			}
			.namespace_export_declaration {
				f_idx := c.env.file_index(decl.file_id)
				if f_idx >= 0 && c.env.module_symbols[f_idx] != nil_global_symbol_id {
					mod_gid := c.env.module_symbols[f_idx]
					exp_eq_atom := c.intern_atom('export=')
					if exp_eq := c.env.get_export(mod_gid, exp_eq_atom) {
						if exp_eq != cur {
							cur = exp_eq
							continue
						}
					}
					return mod_gid
				}
				return cur
			}
			.namespace_export {
				exp_decl := sf.tree.parent(decl.node)
				mod_spec := sf.tree.get_node_field_row(exp_decl, &ast.slot_module_specifier)
				if mod_spec != mem.nil_node_id {
					spec_txt := sf.tree.literal_text(mod_spec)
					target_fid := c.env.resolve_import_node(decl.file_id, mod_spec, spec_txt)
					if target_fid != mem.nil_file_id {
						t_idx := c.env.file_index(target_fid)
						if t_idx >= 0 && c.env.module_symbols[t_idx] != nil_global_symbol_id {
							return c.env.module_symbols[t_idx]
						}
					}
					amb := c.env.lookup_ambient_module(spec_txt)
					if amb != nil_global_symbol_id {
						return amb
					}
				}
				return cur
			}
			else {
				return cur
			}
		}
	}
	return cur
}

fn (mut c Checker) lookup_module_export(target_fid mem.FileId, spec_txt string, export_name string) GlobalSymbolId {
	mut mod_gid := nil_global_symbol_id
	if target_fid != mem.nil_file_id {
		t_idx := c.env.file_index(target_fid)
		if t_idx >= 0 {
			mod_gid = c.env.module_symbols[t_idx]
		}
	}
	if mod_gid == nil_global_symbol_id && spec_txt != '' {
		mod_gid = c.env.lookup_ambient_module(spec_txt)
	}
	if mod_gid == nil_global_symbol_id {
		return nil_global_symbol_id
	}
	return c.lookup_symbol_module_export_atom(mod_gid, c.intern_atom(export_name), 0)
}

const exp_alias_key_star_bit = u64(1) << 62
const exp_alias_key_nn_gid = u64(0xffff_ffff_0000_0001)
const exp_alias_key_nn_is_lib = u64(0xffff_ffff_0000_0002)
const exp_alias_key_ro_arr_gid = u64(0xffff_ffff_0000_0003)
const exp_alias_key_arr_gid = u64(0xffff_ffff_0000_0004)
const exp_star_cache_max = 64

@[inline]
fn (mut c Checker) cached_global_sym(cache_key u64, name string) GlobalSymbolId {
	if cached := c.expanded_alias_cache.get(cache_key) {
		return if cached == mem.TypeId(1) {
			nil_global_symbol_id
		} else {
			GlobalSymbolId(u32(cached) - 1)
		}
	}
	gid := c.env.lookup_global(name)
	if u32(gid) < 0xffff_fffe {
		c.expanded_alias_cache.set(cache_key, mem.TypeId(u32(gid) + 1))
	}
	return gid
}

@[inline]
fn (mut c Checker) cached_non_nullable_info() (GlobalSymbolId, bool) {
	nn_gid := c.cached_global_sym(exp_alias_key_nn_gid, 'NonNullable')
	if cached_lib := c.expanded_alias_cache.get(exp_alias_key_nn_is_lib) {
		return nn_gid, cached_lib == mem.TypeId(2)
	}
	nn_is_lib := c.is_global_lib_alias_sym(nn_gid)
	c.expanded_alias_cache.set(exp_alias_key_nn_is_lib, if nn_is_lib {
		mem.TypeId(2)
	} else {
		mem.TypeId(1)
	})
	return nn_gid, nn_is_lib
}

@[noinline]
fn (mut c Checker) collect_module_export_star_targets(mod_gid GlobalSymbolId, mut out_buf []GlobalSymbolId) {
	decl_cnt := c.env.symbol_decl_count(mod_gid)
	for di in 0 .. decl_cnt {
		d := c.env.symbol_decl_at(mod_gid, di) or { continue }
		sf := c.env.source_file(d.file_id)
		if isnil(sf) {
			continue
		}
		dk := sf.kind(d.node)
		stmts := if dk == .source_file {
			sf.statement_nodes()
		} else if dk == .module_declaration {
			body := sf.tree.body_of(d.node)
			if body != mem.nil_node_id {
				sf.tree.list_slice(sf.tree.statements_of(body))
			} else {
				empty_view[mem.NodeId]()
			}
		} else {
			empty_view[mem.NodeId]()
		}
		for st in stmts {
			if sf.kind(st) != .export_declaration {
				continue
			}
			ev := sf.tree.as_export_decl(st)
			if ev.export_clause != mem.nil_node_id || ev.module_specifier == mem.nil_node_id {
				continue
			}
			re_spec := sf.tree.literal_text(ev.module_specifier)
			mut re_mod := nil_global_symbol_id
			if dk == .module_declaration && re_spec != ''
				&& !re_spec.starts_with('.') && !re_spec.starts_with('/') {
				re_mod = c.env.lookup_ambient_module(re_spec)
			}
			if re_mod == nil_global_symbol_id {
				re_fid := c.env.resolve_import_node(d.file_id, ev.module_specifier, re_spec)
				if re_fid != mem.nil_file_id {
					t_idx := c.env.file_index(re_fid)
					if t_idx >= 0 {
						re_mod = c.env.module_symbols[t_idx]
					}
				} else if re_spec != '' {
					re_mod = c.env.lookup_ambient_module(re_spec)
				}
			}
			if re_mod != nil_global_symbol_id && re_mod != mod_gid {
				mut dup := false
				for existing in out_buf {
					if existing == re_mod {
						dup = true
						break
					}
				}
				if !dup {
					out_buf << re_mod
				}
			}
		}
	}
}

fn (mut c Checker) lookup_symbol_module_export(mod_gid GlobalSymbolId, export_name string, depth int) GlobalSymbolId {
	if mod_gid == nil_global_symbol_id || export_name == '' || depth > 8 {
		return nil_global_symbol_id
	}
	return c.lookup_symbol_module_export_atom(mod_gid, c.intern_atom(export_name), depth)
}

@[inline]
fn (mut c Checker) lookup_symbol_module_export_atom(mod_gid GlobalSymbolId, atom mem.AtomId, depth int) GlobalSymbolId {
	found, _ := c.lookup_symbol_module_export_atom_ex(mod_gid, atom, depth)
	return found
}

@[noinline]
fn (mut c Checker) lookup_export_star_miss_slow(mod_gid GlobalSymbolId, atom mem.AtomId, depth int, can_key bool, cache_key u64, has_export_eq bool, all_cacheable_in bool) (GlobalSymbolId, bool) {
	mut all_cacheable := all_cacheable_in
	count_key := exp_alias_key_star_bit | u64(u32(mod_gid))
	if star_cnt_raw := c.expanded_alias_cache.get(count_key) {
		if star_cnt_raw == mem.TypeId(1) {
			if can_key && has_export_eq && all_cacheable {
				c.expanded_alias_cache.set(cache_key, mem.TypeId(1))
			}
			return nil_global_symbol_id, all_cacheable
		}
		star_cnt := int(u32(star_cnt_raw) - 1)
		if star_cnt > 0 && star_cnt <= exp_star_cache_max {
			mut valid_cache := true
			mut targets := [exp_star_cache_max]GlobalSymbolId{}
			for i in 0 .. star_cnt {
				elem_key := exp_alias_key_star_bit | (u64(u32(i + 1)) << 32) | u64(u32(mod_gid))
				if tv := c.expanded_alias_cache.get(elem_key) {
					targets[i] = GlobalSymbolId(u32(tv))
				} else {
					valid_cache = false
					break
				}
			}
			if valid_cache {
				for i in 0 .. star_cnt {
					found, f_ok := c.lookup_symbol_module_export_atom_ex(targets[i], atom,
						depth + 1)
					if found != nil_global_symbol_id {
						if can_key && u32(found) < 0xffff_fffe {
							c.expanded_alias_cache.set(cache_key, mem.TypeId(u32(found) + 1))
						}
						return found, true
					}
					if !f_ok {
						all_cacheable = false
					}
				}
				if can_key && all_cacheable {
					c.expanded_alias_cache.set(cache_key, mem.TypeId(1))
				}
				return nil_global_symbol_id, all_cacheable
			}
		}
	}
	mut re_mods := []GlobalSymbolId{}
	c.collect_module_export_star_targets(mod_gid, mut re_mods)
	if re_mods.len <= exp_star_cache_max {
		for i, rm in re_mods {
			elem_key := exp_alias_key_star_bit | (u64(u32(i + 1)) << 32) | u64(u32(mod_gid))
			c.expanded_alias_cache.set(elem_key, mem.TypeId(u32(rm)))
		}
		c.expanded_alias_cache.set(count_key, mem.TypeId(u32(re_mods.len) + 1))
	}
	has_star := re_mods.len > 0
	for rm in re_mods {
		found, f_ok := c.lookup_symbol_module_export_atom_ex(rm, atom, depth + 1)
		if found != nil_global_symbol_id {
			unsafe {
				re_mods.free()
			}
			if can_key && u32(found) < 0xffff_fffe {
				c.expanded_alias_cache.set(cache_key, mem.TypeId(u32(found) + 1))
			}
			return found, true
		}
		if !f_ok {
			all_cacheable = false
		}
	}
	unsafe {
		re_mods.free()
	}
	if can_key && (has_star || has_export_eq) && all_cacheable {
		c.expanded_alias_cache.set(cache_key, mem.TypeId(1))
	}
	return nil_global_symbol_id, all_cacheable
}

fn (mut c Checker) lookup_symbol_module_export_atom_ex(mod_gid GlobalSymbolId, atom mem.AtomId, depth int) (GlobalSymbolId, bool) {
	if mod_gid == nil_global_symbol_id || atom == mem.empty_atom_id {
		return nil_global_symbol_id, true
	}
	if depth > 8 {
		return nil_global_symbol_id, false
	}
	if exp := c.env.get_export(mod_gid, atom) {
		return exp, true
	}
	if mem_s := c.env.get_member(mod_gid, atom) {
		return mem_s, true
	}
	can_key := u32(mod_gid) < 0x4000_0000
	cache_key := (u64(u32(mod_gid)) << 32) | u64(u32(atom))
	if can_key {
		if cached := c.expanded_alias_cache.get(cache_key) {
			return if cached == mem.TypeId(1) {
				nil_global_symbol_id, true
			} else {
				GlobalSymbolId(u32(cached) - 1), true
			}
		}
	}
	mut all_cacheable := true
	mut has_export_eq := false
	if atom != c.export_eq_atom {
		if exp_eq := c.env.get_export(mod_gid, c.export_eq_atom) {
			has_export_eq = true
			eq_target := c.resolve_alias(exp_eq)
			if eq_target != nil_global_symbol_id && eq_target != mod_gid {
				found_eq, eq_ok := c.lookup_symbol_module_export_atom_ex(eq_target, atom, depth + 1)
				if found_eq != nil_global_symbol_id {
					if can_key && u32(found_eq) < 0xffff_fffe {
						c.expanded_alias_cache.set(cache_key, mem.TypeId(u32(found_eq) + 1))
					}
					return found_eq, true
				}
				if !eq_ok {
					all_cacheable = false
				}
				if depth <= 4 {
					if c.resolving_symbols.contains(u64(eq_target)) {
						all_cacheable = false
					} else {
						eq_sym := c.env.get_symbol_compact(eq_target)
						if (eq_sym.flags & binder.sym_value) != 0 {
							eq_ty := c.get_type_of_symbol(eq_target)
							if prop := c.get_property_of_type(eq_ty, atom) {
								mut hit_sym := prop.symbol
								if hit_sym == nil_global_symbol_id {
									eq_ty_sym := c.store.get(eq_ty).symbol
									if eq_ty_sym != nil_global_symbol_id {
										if m := c.env.get_member(eq_ty_sym, atom) {
											hit_sym = m
										}
									}
								}
								if hit_sym != nil_global_symbol_id {
									if can_key && u32(hit_sym) < 0xffff_fffe {
										c.expanded_alias_cache.set(cache_key,
											mem.TypeId(u32(hit_sym) + 1))
									}
									return hit_sym, true
								}
							}
						}
					}
				} else {
					all_cacheable = false
				}
			}
		}
	}
	return c.lookup_export_star_miss_slow(mod_gid, atom, depth, can_key, cache_key,
		has_export_eq, all_cacheable)
}

// ============================================================================
// Symbol Types (Declared Type & Value Type)
// ============================================================================

@[direct_array_access; noinline]
fn (c &Checker) is_expensive_exported_value_symbol(sym_id GlobalSymbolId, in_rm bool) bool {
	sym_c := c.env.get_symbol_compact(sym_id)
	if sym_c.is_builtin {
		return false
	}
	if (sym_c.flags & (binder.sym_enum_member | binder.sym_type_parameter)) != 0 {
		return false
	}
	if (sym_c.flags & (binder.sym_variable | binder.sym_function | binder.sym_class)) == 0 {
		return false
	}
	is_mod_export := sym_c.first_export != 0 || (sym_c.flags & binder.sym_export_value) != 0
		|| (sym_c.parent != nil_global_symbol_id
			&& (c.env.symbol_flags(sym_c.parent) & (binder.sym_value_module | binder.sym_namespace_module)) != 0)
	if !is_mod_export || sym_c.value_file == mem.nil_file_id || sym_c.value_decl == mem.nil_node_id {
		return false
	}
	dsf := c.env.source_file(sym_c.value_file)
	if isnil(dsf) {
		return false
	}
	if dsf.is_declaration_file {
		return false
	}
	if dsf.node_count < 48 {
		return false
	}
	if in_rm && (sym_c.flags & binder.sym_class) == 0 && dsf.node_count < 2500 {
		return false
	}
	vdk := dsf.kind(sym_c.value_decl)
	if vdk == .variable_declaration {
		t_node := dsf.tree.type_of(sym_c.value_decl)
		if t_node != mem.nil_node_id {
			return dsf.kind(t_node) in [.type_reference, .type_literal, .intersection_type,
				.union_type, .mapped_type, .conditional_type, .type_query, .indexed_access_type,
				.import_type, .function_type, .tuple_type, .array_type]
		}
		init_n := dsf.tree.initializer_of(sym_c.value_decl)
		if init_n == mem.nil_node_id {
			return false
		}
		unw := binder.skip_parentheses(dsf, init_n)
		if unw == mem.nil_node_id {
			return false
		}
		return dsf.kind(unw) in [.call_expression, .new_expression, .arrow_function,
			.function_expression, .object_literal_expression, .array_literal_expression,
			.as_expression, .satisfies_expression]
	}
	if vdk == .function_declaration {
		if dsf.tree.body_of(sym_c.value_decl) == mem.nil_node_id {
			return false
		}
		t_node := dsf.tree.type_of(sym_c.value_decl)
		if t_node == mem.nil_node_id {
			return true
		}
		return dsf.kind(t_node) in [.type_reference, .type_literal, .intersection_type, .union_type,
			.mapped_type, .conditional_type, .type_query, .indexed_access_type, .import_type,
			.tuple_type, .array_type]
	}
	if vdk == .class_declaration {
		return dsf.node_count >= 96
	}
	return false
}

@[direct_array_access; noinline]
fn (c &Checker) is_expensive_exported_type_alias(sym_id GlobalSymbolId, sym &CompactGlobalSymbol) bool {
	if sym.decl_len == 0 {
		return false
	}
	is_mod_export := sym.first_export != 0
		|| (sym.parent != nil_global_symbol_id
			&& (c.env.symbol_flags(sym.parent) & (binder.sym_value_module | binder.sym_namespace_module)) != 0)
	if !is_mod_export {
		return false
	}
	d0 := c.env.symbol_decl_first(sym_id) or { return false }
	dsf := c.env.source_file(d0.file_id)
	return !isnil(dsf) && !dsf.is_declaration_file && dsf.node_count >= 200
}

@[noinline]
fn (mut c Checker) check_cached_sym_expando(sym_id GlobalSymbolId, links SymbolLinks, rty_in mem.TypeId) mem.TypeId {
	mut rty := rty_in
	sym := c.env.get_symbol_compact(sym_id)
	if (sym.flags & binder.sym_variable) != 0 && sym.value_file == c.sf.file_id
		&& sym.value_decl != mem.nil_node_id && (c.store.get(rty).object_flags & of_anonymous) != 0
		&& c.store.get(rty).symbol == nil_global_symbol_id {
		if c.sf.kind(sym.value_decl) == .variable_declaration
			&& c.sf.tree.type_of(sym.value_decl) == mem.nil_node_id {
			init_n := c.sf.tree.initializer_of(sym.value_decl)
			unw_init := if init_n != mem.nil_node_id {
				binder.skip_parentheses(c.sf, init_n)
			} else {
				mem.nil_node_id
			}
			mut init_sym_id := nil_global_symbol_id
			if unw_init != mem.nil_node_id
				&& c.sf.kind(unw_init) in [.arrow_function, .function_expression,
					.object_literal_expression] {
				init_sym_id = c.get_resolved_symbol(unw_init)
			}
			if sym.first_export != 0
				|| (init_sym_id != nil_global_symbol_id && init_sym_id != sym_id
					&& c.env.get_symbol_compact(init_sym_id).first_export != 0) {
				c.resolving_symbols.set(u64(sym_id), u8(if c.active_fn_expr_nodes.len > 255 {
					255
				} else {
					c.active_fn_expr_nodes.len
				}))
				exp_pushed := c.rules.push_cycle_frame(cycle_tag_sym, u64(sym_id), 0)
				merged := c.merge_expando_props_into_type(rty, sym_id, init_sym_id)
				c.rules.pop_cycle_frame(exp_pushed, cycle_tag_sym, u64(sym_id))
				c.resolving_symbols.delete(u64(sym_id))
				if merged != rty {
					mut ulinks := links
					ulinks.resolved_type = merged
					c.symbol_links.set(u64(sym_id), ulinks)
					rty = merged
				}
			}
		}
	}
	return rty
}

@[noinline]
fn (mut c Checker) is_namespace_import_symbol(sym_id GlobalSymbolId) bool {
	if (c.env.symbol_flags(sym_id) & binder.sym_alias) == 0 {
		return false
	}
	d0 := c.env.symbol_decl_first(sym_id) or { return false }
	sf := c.env.source_file(d0.file_id)
	if isnil(sf) {
		return false
	}
	return sf.kind(d0.node) == .namespace_import
}

@[noinline]
fn (mut c Checker) try_wrap_es_module_namespace_type(sym_id_in GlobalSymbolId, mod_sym GlobalSymbolId) mem.TypeId {
	if c.env.options.es_module_interop != .ts_true || mod_sym == sym_id_in
		|| !c.is_namespace_import_symbol(sym_id_in) {
		return mem.nil_type_id
	}
	if links := c.symbol_links.get(u64(sym_id_in)) {
		if links.resolved_type != mem.nil_type_id {
			return links.resolved_type
		}
	}
	eq_gid := c.env.get_export(mod_sym, c.export_eq_atom) or { return mem.nil_type_id }
	eq_resolved := c.resolve_alias(eq_gid)
	if eq_resolved == nil_global_symbol_id || eq_resolved == mod_sym {
		return mem.nil_type_id
	}
	eq_ty := c.get_type_of_symbol(eq_resolved)
	if eq_ty == mem.nil_type_id || eq_ty == c.store.error_type || eq_ty == c.store.resolving_type
		|| (c.store.flags(eq_ty) & tf_any) != 0 {
		return mem.nil_type_id
	}
	call_sigs := c.get_call_signatures_of_type(eq_ty)
	ctor_sigs := c.get_construct_signatures_of_type(eq_ty)
	if call_sigs.len == 0 && ctor_sigs.len == 0 {
		return mem.nil_type_id
	}
	mut seen := mem.new_flat_map_u32(16)
	defer {
		seen.free()
	}
	mut props := []PropertyInfo{}
	defer {
		unsafe {
			props.free()
		}
	}
	c.collect_module_export_props(mod_sym, mut props, mut seen, 0)
	if (c.store.flags(eq_ty) & tf_intersection) != 0 {
		ed := c.store.get(eq_ty)
		for i in 0 .. ed.scalar1 {
			m := c.store.type_list_at(ed.scalar0 + i)
			if (c.store.flags(m) & tf_object) != 0 {
				rm := c.resolve_structured_type_members(m)
				for pi in 0 .. rm.props_len {
					c.upsert_property_info(mut props, c.store.prop_at(rm.props_start + pi))
				}
			}
		}
	} else if (c.store.flags(eq_ty) & tf_object) != 0 {
		rm := c.resolve_structured_type_members(eq_ty)
		for pi in 0 .. rm.props_len {
			c.upsert_property_info(mut props, c.store.prop_at(rm.props_start + pi))
		}
	}
	def_atom := c.intern_atom('default')
	mut has_def := false
	for p in props {
		if p.name_atom == def_atom {
			has_def = true
			break
		}
	}
	if !has_def {
		props << new_property_info(def_atom, eq_ty)
	}
	wrapped := c.create_anonymous_object_type(props, []mem.SignatureId{}, []mem.SignatureId{},
		[]IndexInfo{}, of_anonymous | of_members_resolved)
	if !c.resolving_symbols.contains(u64(eq_resolved)) {
		mut sl := c.symbol_links.get_or_default(u64(sym_id_in), SymbolLinks{})
		sl.resolved_type = wrapped
		c.symbol_links.set(u64(sym_id_in), sl)
	}
	return wrapped
}

fn (mut c Checker) is_cyclic_self_value_ref(sym_id GlobalSymbolId) bool {
	sym := c.env.get_symbol_compact(sym_id)
	name_atom := sym.name_atom
	if name_atom == mem.empty_atom_id {
		return false
	}
	d0 := c.env.symbol_decl_first(sym_id) or { return false }
	prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
	defer {
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	dk := c.sf.kind(d0.node)
	mut body := mem.nil_node_id
	if dk == .function_declaration {
		body = c.sf.tree.body_of(d0.node)
	} else if dk == .variable_declaration && c.sf.tree.type_of(d0.node) == mem.nil_node_id {
		init_n := c.sf.tree.initializer_of(d0.node)
		if init_n != mem.nil_node_id {
			unw := binder.skip_parentheses(c.sf, init_n)
			uk := c.sf.kind(unw)
			if uk == .arrow_function || uk == .function_expression {
				body = c.sf.tree.body_of(unw)
			}
		}
	}
	if body == mem.nil_node_id {
		return false
	}
	mut expr := mem.nil_node_id
	if c.sf.kind(body) == .block {
		stmts := c.sf.tree.list_slice(c.sf.tree.statements_of(body))
		if stmts.len == 1 && c.sf.kind(stmts[0]) == .return_statement {
			expr = c.sf.tree.expression_of(stmts[0])
		}
	} else {
		expr = body
	}
	if expr == mem.nil_node_id {
		return false
	}
	unw_e := binder.skip_parentheses(c.sf, expr)
	return c.sf.kind(unw_e) == .identifier && c.sf.tree.identifier_text(unw_e) == c.atom_text(name_atom)
}

fn (mut c Checker) has_deferred_return_fn_expr(start_fn_len int) bool {
	for fn_idx in start_fn_len .. c.active_fn_expr_nodes.len {
		fn_entry := c.active_fn_expr_nodes[fn_idx]
		fn_fid := mem.FileId(fn_entry >> 32)
		fn_node := mem.NodeId(u32(fn_entry))
		prev_sf, prev_bf, prev_idx := c.enter_file(fn_fid)
		par := c.sf.tree.parent(fn_node)
		is_def := par != mem.nil_node_id
			&& c.sf.kind(par) in [.property_assignment, .return_statement]
		c.restore_file(prev_sf, prev_bf, prev_idx)
		if is_def {
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) handle_cyclic_symbol_resolution(sym_id GlobalSymbolId) mem.TypeId {
	if ctid := c.active_class_ctors.get(u64(sym_id)) {
		return ctid
	}
	c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_sym, u64(sym_id)))
	c.note_non_rel_cycle()
	if c.no_implicit_any() && c.in_return_expr {
		if c.is_cyclic_self_value_ref(sym_id) {
			return c.store.any_type
		}
		start_fn_len := int(c.resolving_symbols.get_or_default(u64(sym_id), u8(if c.active_fn_expr_nodes.len > 255 {
			255
		} else {
			c.active_fn_expr_nodes.len
		})))
		if err_node := c.inferring_return_syms.get(u64(sym_id)) {
			if start_fn_len < c.active_fn_expr_nodes.len
				&& c.has_deferred_return_fn_expr(start_fn_len) {
				return c.store.any_type
			}
			if !c.cyclic_return_hit.contains(u64(sym_id)) {
				c.cyclic_return_hit.set(u64(sym_id), 1)
				sym := c.env.get_symbol_compact(sym_id)
				if err_node != mem.nil_node_id {
					if d0 := c.env.symbol_decl_first(sym_id) {
						prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
						c.error_at_node(err_node, 7023, c.atom_text(sym.name_atom))
						c.restore_file(prev_sf, prev_bf, prev_idx)
					}
				}
			}
		}
		for fn_idx in start_fn_len .. c.active_fn_expr_nodes.len {
			fn_entry := c.active_fn_expr_nodes[fn_idx]
			if !c.cyclic_fn_expr_hit.contains(fn_entry) {
				c.cyclic_fn_expr_hit.set(fn_entry, 1)
				fn_fid := mem.FileId(fn_entry >> 32)
				fn_node := mem.NodeId(u32(fn_entry))
				prev_sf, prev_bf, prev_idx := c.enter_file(fn_fid)
				if c.sf.tree.type_of(fn_node) == mem.nil_node_id {
					c.error_at_node(fn_node, 7024)
				}
				c.restore_file(prev_sf, prev_bf, prev_idx)
			}
		}
	}
	return c.store.any_type
}

pub fn (mut c Checker) get_type_of_symbol(sym_id_in GlobalSymbolId) mem.TypeId {
	if sym_id_in == nil_global_symbol_id {
		return c.store.error_type
	}
	sym_id := c.resolve_alias(sym_id_in)
	if sym_id == nil_global_symbol_id {
		return c.store.error_type
	}
	if sym_id != sym_id_in && c.env.options.es_module_interop == .ts_true {
		wrapped_ns := c.try_wrap_es_module_namespace_type(sym_id_in, sym_id)
		if wrapped_ns != mem.nil_type_id {
			return wrapped_ns
		}
	}
	if links := c.symbol_links.get(u64(sym_id)) {
		if links.resolved_type != mem.nil_type_id {
			rty := links.resolved_type
			if !c.resolving_symbols.contains(u64(sym_id))
				&& (c.store.flags(rty) & (tf_object | tf_union)) == tf_object {
				return c.check_cached_sym_expando(sym_id, links, rty)
			}
			return rty
		}
	}
	if !isnil(c.shared_sym_types) {
		cached := c.shared_sym_types.load_slot(c.shared_sym_types.resolved_types, sym_id)
		if cached != 0 {
			return mem.TypeId(cached)
		}
	}
	if c.resolving_symbols.contains(u64(sym_id)) {
		return c.handle_cyclic_symbol_resolution(sym_id)
	}
	lim0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	rel_entry_clean := c.rel_scratch_used == 0
	mut fw_claimed := false
	mut fw_ptr := unsafe { &FactsInWork(nil) }
	allow_shared_val := !c.is_part_worker
		|| (c.file_idx >= 0 && c.file_idx < c.env.files.len
			&& c.env.get_symbol_compact(sym_id).value_file != c.env.files[c.file_idx].file_id)
	in_rm_unsafe := c.resolving_members.count() > 0
		&& (c.in_progress_props.len > 0 || c.resolving_tr_props_len > 0
			|| c.active_class_ctors.count() > 0)
	if !in_rm_unsafe && c.store.shared && !isnil(c.shared_sym_types)
		&& c.shared_sym_types.tags[0] != 0 && allow_shared_val && c.worker_id >= 0
		&& c.worker_id < 64 && sym_id != nil_global_symbol_id
		&& c.is_expensive_exported_value_symbol(sym_id, false) {
		fw_ptr = unsafe { &FactsInWork(voidptr(c.shared_sym_types.tags[0])) }
		fw_claimed = fw_ptr.begin(u64(sym_id), u64(c.worker_id + 1) << 40, c.cancel)
		cached2 := c.shared_sym_types.load_slot(c.shared_sym_types.resolved_types, sym_id)
		if cached2 != 0 {
			if fw_claimed {
				fw_ptr.end(u64(sym_id), false)
			}
			return mem.TypeId(cached2)
		}
	}
	prev_inst_cnt := c.current_inst_count
	prev_inst_depth := c.instantiation_depth
	prev_resets := c.inst_budget_resets
	sym_b := c.env.get_symbol_compact(sym_id)
	is_exported_val := sym_b.first_export != 0
		|| (sym_b.flags & binder.sym_export_value) != 0
		|| c.file_idx != c.checking_file_idx
	did_reset_budget := (c.instantiation_depth > 0 || c.current_inst_count > 50000)
		&& c.inst_budget_resets < 64
		&& (is_exported_val || (c.local_inst_count - c.top_inst_start) < 800000)
	if did_reset_budget {
		c.inst_budget_resets++
		c.current_inst_count = 0
		c.instantiation_depth = 0
	}
	c.resolving_symbols.set(u64(sym_id), u8(if c.active_fn_expr_nodes.len > 255 {
		255
	} else {
		c.active_fn_expr_nodes.len
	}))
	sym_scope := c.rules.enter_cycle_scope(cycle_tag_sym, u64(sym_id), dseq0)
	ty := c.compute_type_of_symbol(sym_id)
	outer_cyc_tainted, outer_def_tainted := c.rules.exit_cycle_scope(sym_scope, c.def_cycle_seq,
		rel_entry_clean)
	c.resolving_symbols.delete(u64(sym_id))
	outer_tainted := outer_cyc_tainted || outer_def_tainted
	hit_limit := c.current_inst_count > max_instantiation_count || c.rules.limit_seq != lim0
		|| ty == c.store.error_type
	if did_reset_budget {
		c.current_inst_count = prev_inst_cnt
		c.instantiation_depth = prev_inst_depth
		c.inst_budget_resets = prev_resets
	}

	mut final_ty := ty
	mut did_publish := false
	in_rm_end := c.resolving_members.count() > 0
		&& (c.in_progress_props.len > 0 || c.resolving_tr_props_len > 0
			|| c.active_class_ctors.count() > 0)
	mut can_publish_in_rm := !in_rm_unsafe && !in_rm_end
	if !can_publish_in_rm && !c.resolving_members.contains(u64(ty)) {
		if c.in_progress_props.len == 0
			|| (ty !in c.in_progress_props && c.store.get(ty).symbol != sym_id) {
			can_publish_in_rm = true
		}
	}
	if !isnil(c.shared_sym_types) && allow_shared_val && !outer_tainted
		&& c.rules.limit_seq == lim0 && !hit_limit
		&& !c.in_variance_probe
		&& ty != c.store.resolving_type && ty != c.store.any_type && can_publish_in_rm {
		final_ty = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.resolved_types,
			sym_id, u64(ty)))
		did_publish = true
	}
	if fw_claimed {
		if !did_publish && !isnil(c.shared_sym_types) {
			did_publish = c.shared_sym_types.load_slot(c.shared_sym_types.resolved_types,
				sym_id) != 0
		}
		if did_publish {
			fw_ptr.end(u64(sym_id), false)
		} else if !hit_limit && c.rules.limit_seq == lim0 && ty != c.store.error_type
			&& ty != c.store.resolving_type && ty != c.store.any_type
			&& (c.in_variance_probe || !can_publish_in_rm || outer_tainted) {
			fw_ptr.end_transient(u64(sym_id))
		} else {
			fw_ptr.end(u64(sym_id), true)
		}
	}
	poisoned_type_node_any := ty == c.store.any_type && c.def_cycle_seq != dseq0
		&& c.resolving_type_nodes.count() > 0
	if ty != c.store.error_type && ty != c.store.resolving_type && !poisoned_type_node_any
		&& c.rules.limit_seq == lim0 {
		mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
		links.resolved_type = final_ty
		c.symbol_links.set(u64(sym_id), links)
	}
	return final_ty
}

@[noinline]
fn (mut c Checker) compute_type_of_symbol(sym_id GlobalSymbolId) mem.TypeId {
	sym := c.env.get_symbol_compact(sym_id)
	if sym.is_builtin {
		if sym.name_atom == c.global_this_atom {
			return c.get_global_this_object_type(sym_id)
		}
		return c.get_builtin_value_type(c.atom_text(sym.name_atom))
	}
	flags := sym.flags
	if (flags & binder.sym_class) != 0 {
		return c.get_constructor_type_of_class(sym_id)
	}
	if (flags & (binder.sym_function | binder.sym_method)) != 0 {
		if (flags & binder.sym_function) != 0
			&& (flags & (binder.sym_value_module | binder.sym_namespace_module)) == 0
			&& sym.value_file != mem.nil_file_id && sym.value_decl != mem.nil_node_id
			&& c.store.shared && !c.store.disable_cond_work && !isnil(c.store.cond_work)
			&& !isnil(c.shared_sym_types) && c.rel_scratch_used == 0
			&& c.resolving_declared_symbols.count() == 0 && c.resolving_members.count() == 0 {
			dsf := c.env.source_file(sym.value_file)
			if !isnil(dsf) && dsf.node_count >= 24 && dsf.node_count < 200
				&& dsf.kind(sym.value_decl) == .function_declaration
				&& dsf.tree.type_of(sym.value_decl) == mem.nil_node_id {
				fw_key := (u64(0x534d_0001) << 32) | u64(sym_id)
				owns := c.store.cond_work.begin(fw_key, c.worker_id, c.cancel)
				cached_sym := c.shared_sym_types.load_slot(c.shared_sym_types.resolved_types,
					sym_id)
				if cached_sym != 0 {
					if owns {
						c.store.cond_work.end(fw_key, false)
					}
					return mem.TypeId(cached_sym)
				}
				wc_s := c.store.ensure_worker_shadow_cache(c.worker_id) or {
					unsafe { &WorkerShadowCache(nil) }
				}
				nrel0 := if !isnil(wc_s) { wc_s.non_rel_seq } else { u32(0) }
				dseq0 := c.def_cycle_seq
				lim0 := c.rules.limit_seq
				fn_ty := c.get_function_type_of_symbol(sym_id)
				if owns && fn_ty != mem.nil_type_id && fn_ty != c.store.error_type
					&& fn_ty != c.store.resolving_type
					&& (isnil(wc_s) || wc_s.non_rel_seq == nrel0)
					&& c.def_cycle_seq == dseq0 && c.rules.limit_seq == lim0
					&& c.rel_scratch_used == 0 {
					pub_ty := mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.resolved_types,
						sym_id, u32(fn_ty)))
					c.store.cond_work.end(fw_key, false)
					return pub_ty
				}
				if owns {
					c.store.cond_work.end(fw_key, true)
				}
				return fn_ty
			}
		}
		fn_ty := c.get_function_type_of_symbol(sym_id)
		if (flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0
			&& c.env.has_exports(sym_id) {
			return c.get_intersection_type_2(fn_ty, c.create_module_object_type(sym_id))
		}
		return fn_ty
	}
	if (flags & binder.sym_enum) != 0 {
		return c.get_enum_value_object_type(sym_id)
	}
	if (flags & binder.sym_enum_member) != 0 {
		return c.get_declared_type_of_enum_member(sym_id)
	}
	if (flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0 {
		if sym.value_file != mem.nil_file_id && sym.value_decl != mem.nil_node_id {
			prev_sf, prev_bf, prev_idx := c.enter_file(sym.value_file)
			vdk := c.sf.kind(sym.value_decl)
			mut val_ty := mem.nil_type_id
			if vdk != .module_declaration && vdk != .source_file {
				val_ty = c.compute_type_of_value_decl(sym.value_decl)
			}
			c.restore_file(prev_sf, prev_bf, prev_idx)
			if val_ty != mem.nil_type_id {
				if c.env.has_exports(sym_id) {
					return c.get_intersection_type_2(val_ty, c.create_module_object_type(sym_id))
				}
				return val_ty
			}
		}
		return c.create_module_object_type(sym_id)
	}
	if sym.value_file != mem.nil_file_id && sym.value_decl != mem.nil_node_id {
		prev_sf, prev_bf, prev_idx := c.enter_file(sym.value_file)
		mut computed := c.compute_type_of_value_decl(sym.value_decl)
		if computed != mem.nil_type_id && c.sf.kind(sym.value_decl) == .variable_declaration
			&& c.sf.tree.type_of(sym.value_decl) == mem.nil_node_id
			&& (c.store.flags(computed) & (tf_object | tf_union)) == tf_object {
			init_n := c.sf.tree.initializer_of(sym.value_decl)
			unw_init := if init_n != mem.nil_node_id {
				binder.skip_parentheses(c.sf, init_n)
			} else {
				mem.nil_node_id
			}
			mut init_sym_id := nil_global_symbol_id
			if unw_init != mem.nil_node_id
				&& c.sf.kind(unw_init) in [.arrow_function, .function_expression,
					.object_literal_expression] {
				init_sym_id = c.get_resolved_symbol(unw_init)
			}
			has_exp := sym.first_export != 0
				|| (init_sym_id != nil_global_symbol_id && init_sym_id != sym_id
					&& c.env.get_symbol_compact(init_sym_id).first_export != 0)
			if has_exp {
				computed = c.merge_expando_props_into_type(computed, sym_id, init_sym_id)
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
		if computed != mem.nil_type_id {
			return computed
		}
	}
	if d0 := c.env.symbol_decl_first(sym_id) {
		prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
		computed := c.compute_type_of_value_decl(d0.node)
		c.restore_file(prev_sf, prev_bf, prev_idx)
		if computed != mem.nil_type_id {
			return computed
		}
	}
	return c.store.any_type
}

fn (mut c Checker) collect_expando_exports(esym_id GlobalSymbolId, mut expando_props []PropertyInfo, mut seen mem.FlatMapU32) {
	if esym_id == nil_global_symbol_id {
		return
	}
	esym := c.env.get_symbol_compact(esym_id)
	if esym.first_export == 0 {
		return
	}
	exp_eq_atom := c.export_eq_atom
	mut eid := esym.first_export
	for eid != 0 {
		edge := c.env.child_edges.get(eid)
		atom := edge.name_atom
		exp_gid := edge.target
		eid = edge.next
		if atom == exp_eq_atom || seen.contains(u32(atom)) {
			continue
		}
		exp_sym := c.env.get_symbol_compact(exp_gid)
		if (exp_sym.flags & (binder.sym_value | binder.sym_alias | binder.sym_property | binder.sym_assignment)) != 0 {
			seen.set(u32(atom), 1)
			pty := c.get_type_of_symbol(exp_gid)
			expando_props << new_property_info(atom, pty)
		}
	}
}

@[noinline]
fn (mut c Checker) merge_expando_props_into_type(base_ty mem.TypeId, sym_id GlobalSymbolId, init_sym_id GlobalSymbolId) mem.TypeId {
	mut seen := mem.new_flat_map_u32(8)
	defer {
		seen.free()
	}
	rm := c.resolve_structured_type_members(base_ty)
	mut merged_props := []PropertyInfo{cap: int(rm.props_len) + 4}
	for i in 0 .. rm.props_len {
		pi := c.store.prop_at(rm.props_start + i)
		seen.set(u32(pi.name_atom), 1)
		merged_props << pi
	}
	base_prop_count := merged_props.len
	added_ct := !c.active_class_ctors.contains(u64(sym_id))
	if added_ct {
		c.active_class_ctors.set(u64(sym_id), base_ty)
	}
	c.collect_expando_exports(sym_id, mut merged_props, mut seen)
	if init_sym_id != nil_global_symbol_id && init_sym_id != sym_id {
		c.collect_expando_exports(init_sym_id, mut merged_props, mut seen)
	}
	if added_ct {
		c.active_class_ctors.delete(u64(sym_id))
	}
	if merged_props.len == base_prop_count {
		unsafe {
			merged_props.free()
		}
		return base_ty
	}
	calls := c.store.sig_list_slice(rm.call_sigs_start, rm.call_sigs_len)
	ctors := c.store.sig_list_slice(rm.ctor_sigs_start, rm.ctor_sigs_len)
	indices := c.store.index_slice(rm.indices_start, rm.indices_len)
	res := c.create_anonymous_object_type(merged_props, calls, ctors, indices, of_anonymous)
	unsafe {
		merged_props.free()
	}
	return res
}

@[noinline]
fn (mut c Checker) compute_type_of_value_decl(decl mem.NodeId) mem.TypeId {
	mut computed := mem.nil_type_id
	dk := c.sf.kind(decl)
	if dk == .variable_declaration || dk == .parameter || dk == .property_declaration
		|| dk == .property_signature {
		mut t_node := c.sf.tree.type_of(decl)
		mut jsdoc_is_opt := false
		if t_node == mem.nil_node_id && _unlikely_(c.sf.is_js()) {
			if dk == .variable_declaration {
				t_node = c.get_jsdoc_type_node_for_var(decl)
			} else if dk == .parameter {
				t_node, jsdoc_is_opt = c.get_jsdoc_param_type_info(c.sf.tree.parent(decl), decl)
			}
		}
		if t_node != mem.nil_node_id {
			computed = c.get_type_from_type_node(t_node)
		} else {
			init := c.sf.tree.initializer_of(decl)
			if init != mem.nil_node_id {
				unw_init := binder.skip_parentheses(c.sf, init)
				init_k := c.sf.kind(unw_init)
				if (init_k == .arrow_function || init_k == .function_expression)
					&& c.sf.tree.type_of(unw_init) != mem.nil_node_id {
					computed = c.create_function_type_from_sig(c.get_signature_from_declaration(unw_init))
				} else {
					init_ty := c.check_expression(init)
					is_const := (dk == .variable_declaration
						&& (binder.get_combined_node_flags(c.sf, decl) & ast.nf_const) != 0)
						|| (dk == .property_declaration
							&& binder.has_syntactic_modifier(c.sf, decl, ast.mf_readonly))
					computed = if is_const {
						c.get_regular_type_of_object_literal(c.get_regular_type_of_const_init(init_ty))
					} else {
						c.get_widened_mutable_type(init_ty)
					}
					if is_const && (c.store.flags(computed) & tf_es_symbol) != 0
						&& (c.store.flags(computed) & tf_unique_es_symbol) == 0
						&& c.is_symbol_factory_call(init) {
						vname := c.sf.tree.name_of(decl)
						if !binder.is_binding_pattern(c.sf, vname) {
							vsym := c.get_resolved_symbol(vname)
							if vsym != nil_global_symbol_id {
								computed = c.store.alloc_raw_type(TypeData{
									flags:   tf_unique_es_symbol
									kind:    .unique_es_symbol
									symbol:  vsym
									scalar0: u32(vname)
								})
							}
						}
					}
				}
			} else {
				computed = c.store.any_type
			}
		}
		if dk == .parameter && c.strict_null_checks() {
			pv := c.sf.tree.as_parameter_decl(decl)
			if pv.question_token != mem.nil_node_id || jsdoc_is_opt {
				computed = c.get_optional_type(computed, true)
			}
		}
	} else if dk == .binding_element {
		mut steps := [16]mem.NodeId{}
		mut step_n := 0
		mut cur := decl
		mut enc := mem.nil_node_id
		for step_n < 16 && cur != mem.nil_node_id {
			ck := c.sf.kind(cur)
			if ck == .binding_element {
				steps[step_n] = cur
				step_n++
				pat := c.sf.tree.parent(cur)
				if pat == mem.nil_node_id {
					break
				}
				pk := c.sf.kind(pat)
				if pk != .object_binding_pattern && pk != .array_binding_pattern {
					break
				}
				cur = c.sf.tree.parent(pat)
			} else if (ck == .variable_declaration || ck == .parameter)
				&& (c.sf.tree.type_of(cur) != mem.nil_node_id
					|| c.sf.tree.initializer_of(cur) != mem.nil_node_id) {
				enc = cur
				break
			} else {
				break
			}
		}
		if enc != mem.nil_node_id && step_n > 0 {
			prev_sup := c.suppress_errors
			c.suppress_errors = true
			mut cur_ty := c.compute_type_of_value_decl(enc)
			for si := step_n - 1; si >= 0; si-- {
				be := steps[si]
				pat := c.sf.tree.parent(be)
				pk := c.sf.kind(pat)
				be_init := c.sf.tree.initializer_of(be)
				is_rest := c.sf.tree.get_node_field_row(be, &ast.slot_dot_dot_dot_token) != mem.nil_node_id
				mut next_ty := c.store.any_type
				if pk == .object_binding_pattern {
					if is_rest {
						next_ty = cur_ty
					} else {
						be_name := c.sf.tree.name_of(be)
						prop_name_node := c.sf.tree.get_node_field_row(be, &ast.slot_property_name)
						key_node := if prop_name_node != mem.nil_node_id {
							prop_name_node
						} else {
							be_name
						}
						key_txt := c.get_property_name_text(key_node)
						if key_txt != '' && (c.store.flags(cur_ty) & tf_any) == 0 {
							atom := c.intern_atom(key_txt)
							if prop := c.get_property_of_type(cur_ty, atom) {
								next_ty = prop.prop_type
								if prop.is_optional() && c.strict_null_checks() {
									next_ty = c.get_optional_type(next_ty, true)
								}
							} else if idx_ty := c.get_index_type_of_type_by_kind(cur_ty, .string) {
								next_ty = idx_ty
							} else if (c.store.flags(cur_ty) & tf_union) != 0 {
								members := c.get_union_members(cur_ty)
								mut u_parts := []mem.TypeId{cap: members.len + 1}
								for m in members {
									if mp := c.get_property_of_type(m, atom) {
										mut mt := mp.prop_type
										if mp.is_optional() && c.strict_null_checks() {
											mt = c.get_optional_type(mt, true)
										}
										u_parts << mt
									}
								}
								if u_parts.len > 0 {
									if u_parts.len < members.len && c.strict_null_checks() {
										u_parts << c.store.undefined_type
									}
									next_ty = c.get_union_type(u_parts)
								}
								unsafe {
									u_parts.free()
								}
							}
						}
					}
				} else if pk == .array_binding_pattern {
					elems := c.sf.tree.list_slice(c.sf.tree.elements_of(pat))
					mut elem_idx := -1
					for ei, el in elems {
						if el == be {
							elem_idx = ei
							break
						}
					}
					if elem_idx >= 0 && (c.store.flags(cur_ty) & tf_any) == 0 {
						if is_rest {
							next_ty = c.create_array_type(c.get_contextual_element_type(cur_ty,
								elem_idx), false)
						} else {
							et := c.get_contextual_element_type(cur_ty, elem_idx)
							if et != mem.nil_type_id {
								next_ty = et
							}
						}
					}
				}
				if be_init != mem.nil_node_id {
					init_ty := c.check_expression_with_contextual_type(be_init, next_ty)
					next_ty = c.get_union_type_2(c.get_non_nullable_type(next_ty), init_ty)
				}
				cur_ty = next_ty
			}
			c.suppress_errors = prev_sup
			computed = cur_ty
		}
	} else if dk == .get_accessor || dk == .set_accessor {
		t_node := c.sf.tree.type_of(decl)
		if t_node != mem.nil_node_id {
			computed = c.get_type_from_type_node(t_node)
		}
	} else if dk == .shorthand_property_assignment || dk == .property_assignment {
		init := c.sf.tree.initializer_of(decl)
		if init != mem.nil_node_id {
			computed = c.check_expression(init)
		}
	} else if dk == .binary_expression {
		right := c.sf.tree.get_node_field_row(decl, &ast.slot_right)
		if right != mem.nil_node_id {
			init_ty := c.check_expression(right)
			computed = c.get_regular_type_of_object_literal(c.store.get_regular_type_of_literal_type(init_ty))
		}
	}
	return computed
}

pub fn (mut c Checker) get_declared_type_of_symbol(sym_id_in GlobalSymbolId) mem.TypeId {
	if sym_id_in == nil_global_symbol_id {
		return c.store.error_type
	}
	sym_id := c.resolve_alias(sym_id_in)
	if links := c.symbol_links.get(u64(sym_id)) {
		if links.declared_type != mem.nil_type_id {
			if c.resolving_declared_symbols.contains(u64(sym_id)) {
				c.note_non_rel_cycle()
				if c.store.shared {
					c.rules.note_def_only_cycle_at(c.rules.cycle_scope_depth(cycle_tag_rds,
						u64(sym_id)))
					c.def_cycle_seq++
				}
			}
			return links.declared_type
		}
	}
	if !isnil(c.shared_sym_types) {
		cached := c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, sym_id)
		if cached != 0 {
			return mem.TypeId(cached)
		}
	}
	return c.get_declared_type_of_symbol_miss(sym_id)
}

@[noinline]
fn (mut c Checker) get_declared_type_of_symbol_miss(sym_id GlobalSymbolId) mem.TypeId {
	sym := c.env.get_symbol_compact(sym_id)
	if sym.is_builtin {
		dt := c.get_builtin_declared_type(c.atom_text(sym.name_atom))
		mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
		links.declared_type = dt
		c.symbol_links.set(u64(sym_id), links)
		return dt
	}

	flags := sym.flags
	if (flags & binder.sym_type_parameter) != 0 {
		return c.get_declared_type_of_type_parameter(sym_id)
	}
	if (flags & (binder.sym_class | binder.sym_interface)) != 0 {
		// Pre-allocate object type before resolving members so self-references work!
		obj_flags := if (flags & binder.sym_class) != 0 { of_class } else { of_interface }
		// Mark .interface bit 0 in extra_u8 when merged symbol also carries sym_type_alias.
		alias_bit := if (flags & binder.sym_type_alias) != 0 { u8(1) } else { u8(0) }
		tid := c.store.alloc_raw_type(TypeData{
			flags:        tf_object
			object_flags: obj_flags
			kind:         .interface
			symbol:       sym_id
			extra_u8:     alias_bit
		})
		mut final_tid := tid
		if !isnil(c.shared_sym_types) {
			final_tid = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.declared_types,
				sym_id, u64(tid)))
		}
		if c.interface_is_top_level(sym_id) {
			c.store.set_tp_var_bits(final_tid, 5)
		}
		mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
		links.declared_type = final_tid
		c.symbol_links.set(u64(sym_id), links)
		return final_tid
	}
	if (flags & binder.sym_type_alias) != 0 {
		if c.resolving_declared_symbols.contains(u64(sym_id)) {
			c.def_cycle_seq++
			c.rules.note_def_cycle_at(c.rules.cycle_scope_depth(cycle_tag_rds, u64(sym_id)))
			// Circular type alias: return resolving marker (or error on direct self-cycle)
			return c.store.resolving_type
		}
		dseq0 := c.def_cycle_seq
		lim0 := c.rules.limit_seq
		ta_rel_clean := c.rel_scratch_used == 0
		mut ta_fw_claimed := false
		mut ta_fw_ptr := unsafe { &FactsInWork(nil) }
		ta_fact := u64(sym_id) | (u64(1) << 39)
		if c.store.shared && !isnil(c.shared_sym_types) && c.shared_sym_types.tags[0] != 0
			&& c.worker_id >= 0 && c.worker_id < 64 && sym_id != nil_global_symbol_id
			&& c.is_expensive_exported_type_alias(sym_id, sym) {
			ta_fw_ptr = unsafe { &FactsInWork(voidptr(c.shared_sym_types.tags[0])) }
			ta_fw_claimed = ta_fw_ptr.begin(ta_fact, u64(c.worker_id + 1) << 40, c.cancel)
			cached2 := c.shared_sym_types.load_slot(c.shared_sym_types.declared_types,
				sym_id)
			if cached2 != 0 {
				if ta_fw_claimed {
					ta_fw_ptr.end(ta_fact, false)
				}
				return mem.TypeId(cached2)
			}
		}
		prev_inst_cnt := c.current_inst_count
		prev_inst_depth := c.instantiation_depth
		prev_resets := c.inst_budget_resets
		is_exp_alias := sym.first_export != 0 || c.file_idx != c.checking_file_idx
		did_reset_budget := (c.instantiation_depth > 0 || c.current_inst_count > 50000)
			&& c.inst_budget_resets < 64
			&& (is_exp_alias || (c.local_inst_count - c.top_inst_start) < 800000)
		if did_reset_budget {
			c.inst_budget_resets++
			c.current_inst_count = 0
			c.instantiation_depth = 0
		}
		c.resolving_declared_symbols.set(u64(sym_id), 1)
		ta_scope := c.rules.enter_cycle_scope(cycle_tag_rds, u64(sym_id), dseq0)
		ty := c.get_declared_type_of_type_alias(sym_id)
		ta_cyc_tainted, ta_def_tainted := c.rules.exit_cycle_scope(ta_scope, c.def_cycle_seq,
			ta_rel_clean)
		c.resolving_declared_symbols.delete(u64(sym_id))
		hit_limit := c.current_inst_count > max_instantiation_count
			|| c.rules.limit_seq != lim0 || ty == c.store.error_type
		if did_reset_budget {
			c.current_inst_count = prev_inst_cnt
			c.instantiation_depth = prev_inst_depth
			c.inst_budget_resets = prev_resets
		}
		mut final_ty := ty
		mut ta_did_publish := false
		cycle_tainted := ta_cyc_tainted || ta_def_tainted
		if !isnil(c.shared_sym_types) && !cycle_tainted
			&& c.rules.limit_seq == lim0 && !hit_limit && ty != c.store.resolving_type {
			// Verify all own type parameters of this type alias are published in shared_sym_types
			// with the exact same TypeId; otherwise another worker allocating fresh TypeParameter
			// TypeIds will fail to substitute them in instantiate_generic_type_alias.
			mut all_tps_shared := true
			ta_cnt := c.env.symbol_decl_count(sym_id)
			for di in 0 .. ta_cnt {
				dm := c.env.symbol_decl_at(sym_id, di) or { continue }
				dsf := c.env.source_file(dm.file_id)
				if !isnil(dsf)
					&& dsf.kind(dm.node) in [.type_alias_declaration, .js_type_alias_declaration] {
					tp_nodes := dsf.tree.list_slice(dsf.tree.type_parameters_of(dm.node))
					for tpn in tp_nodes {
						prev_sf_t, prev_bf_t, prev_idx_t := c.enter_file(dm.file_id)
						tp_sym := c.get_resolved_symbol(dsf.tree.name_of(tpn))
						c.restore_file(prev_sf_t, prev_bf_t, prev_idx_t)
						if tp_sym == nil_global_symbol_id {
							all_tps_shared = false
							break
						}
						tp_tid := c.get_declared_type_of_type_parameter(tp_sym)
						if c.shared_sym_types.load_slot(c.shared_sym_types.declared_types,
							tp_sym) != u64(tp_tid) {
							all_tps_shared = false
							break
						}
					}
					break
				}
			}
			if all_tps_shared {
				final_ty = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.declared_types,
					sym_id, u64(ty)))
				ta_did_publish = true
			}
		}
		if ta_fw_claimed {
			if !ta_did_publish && !isnil(c.shared_sym_types) {
				ta_did_publish = c.shared_sym_types.load_slot(c.shared_sym_types.declared_types,
					sym_id) != 0
			}
			ta_fw_ptr.end(ta_fact, !ta_did_publish)
		}
		if ty != c.store.error_type && ty != c.store.resolving_type && !cycle_tainted
			&& !hit_limit && c.rules.limit_seq == lim0 {
			mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
			links.declared_type = final_ty
			c.symbol_links.set(u64(sym_id), links)
		}
		return final_ty
	}
	if (flags & binder.sym_enum) != 0 {
		if c.resolving_declared_symbols.contains(u64(sym_id)) {
			c.note_non_rel_cycle()
			return c.store.resolving_type
		}
		seq0 := c.rules.cycle_seq
		c.resolving_declared_symbols.set(u64(sym_id), 1)
		enum_pushed := c.rules.push_cycle_frame(cycle_tag_rds, u64(sym_id), 0)
		et := c.get_declared_type_of_enum(sym_id)
		c.rules.pop_cycle_frame(enum_pushed, cycle_tag_rds, u64(sym_id))
		c.resolving_declared_symbols.delete(u64(sym_id))
		mut final_et := et
		if !isnil(c.shared_sym_types) && c.rules.cycle_seq == seq0 {
			final_et = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.declared_types,
				sym_id, u64(et)))
		}
		mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
		links.declared_type = final_et
		c.symbol_links.set(u64(sym_id), links)
		return final_et
	}
	if (flags & binder.sym_enum_member) != 0 {
		return c.get_declared_type_of_enum_member(sym_id)
	}
	return c.store.any_type
}

fn (mut c Checker) get_declared_type_of_type_parameter(sym_id GlobalSymbolId) mem.TypeId {
	if !isnil(c.shared_sym_types) && !c.resolving_declared_symbols.contains(u64(sym_id)) {
		cached := c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, sym_id)
		if cached != 0 {
			if links := c.symbol_links.get(u64(sym_id)) {
				if links.declared_type == mem.TypeId(cached) {
					return mem.TypeId(cached)
				}
			}
			mut clinks := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
			clinks.declared_type = mem.TypeId(cached)
			c.symbol_links.set(u64(sym_id), clinks)
			return mem.TypeId(cached)
		}
	}
	if links := c.symbol_links.get(u64(sym_id)) {
		if links.declared_type != mem.nil_type_id {
			if c.resolving_declared_symbols.contains(u64(sym_id)) {
				c.note_non_rel_cycle()
				if c.store.shared {
					cur_re := c.resolving_declared_symbols.get_or_default(u64(sym_id),
						1)
					if cur_re < 255 {
						c.resolving_declared_symbols.set(u64(sym_id), cur_re + 1)
					}
					c.rules.note_def_only_cycle_at(c.rules.cycle_scope_depth(cycle_tag_rds,
						u64(sym_id)))
					c.def_cycle_seq++
				}
			}
			return links.declared_type
		}
	}
	in_self_reentry := c.resolving_declared_symbols.contains(u64(sym_id))
	mut is_const := u8(0)
	if d0 := c.env.symbol_decl_first(sym_id) {
		prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
		if (c.sf.tree.modifier_flags_of(d0.node) & ast.mf_const) != 0 {
			is_const |= 2
		}
		p_node := c.sf.tree.parent(d0.node)
		if p_node != mem.nil_node_id && c.sf.kind(p_node) == .infer_type {
			is_const |= 1
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	// Allocate lazily on recursive F-bounded re-entry so non-F-bounded type parameters
	// are immutable prior to CAS publication and never leak split TypeIds.
	if in_self_reentry {
		cur_re := c.resolving_declared_symbols.get_or_default(u64(sym_id), 1)
		if cur_re < 255 {
			c.resolving_declared_symbols.set(u64(sym_id), cur_re + 1)
		}
		c.def_cycle_seq++
		c.rules.note_def_cycle_at(c.rules.cycle_scope_depth(cycle_tag_rds, u64(sym_id)))
		mut re_def := mem.nil_type_id
		tp_decl_cnt := c.env.symbol_decl_count(sym_id)
		for di in 0 .. tp_decl_cnt {
			dm := c.env.symbol_decl_at(sym_id, di) or { continue }
			prev_sf, prev_bf, prev_idx := c.enter_file(dm.file_id)
			def_node := c.sf.tree.get_node_field_row(dm.node, &ast.slot_default_type)
			if def_node != mem.nil_node_id && c.sf.kind(def_node) == .type_reference {
				tr_d := c.sf.tree.as_type_reference(def_node)
				if tr_d.type_arguments == mem.empty_node_list_id
					|| c.sf.tree.list_len(tr_d.type_arguments) == 0 {
					dsym := c.get_resolved_type_symbol(tr_d.type_name, binder.sym_type | binder.sym_alias)
					if dsym != nil_global_symbol_id {
						rdsym := c.resolve_alias(dsym)
						if c.resolving_declared_symbols.contains(u64(rdsym))
							&& (c.env.symbol_flags(rdsym) & binder.sym_type_alias) != 0 {
							re_def = c.get_or_alloc_alias_target(rdsym)
						}
					}
				}
			}
			c.restore_file(prev_sf, prev_bf, prev_idx)
			if re_def != mem.nil_type_id {
				break
			}
		}
		tid := c.store.alloc_raw_type(TypeData{
			flags:    tf_type_parameter
			kind:     .type_parameter
			symbol:   sym_id
			type1:    re_def
			extra_u8: is_const
		})
		mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
		links.declared_type = tid
		c.symbol_links.set(u64(sym_id), links)
		return tid
	}
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	c.resolving_declared_symbols.set(u64(sym_id), 1)
	tp_pushed := c.rules.push_cycle_frame(cycle_tag_rds, u64(sym_id), 0)
	mut con := mem.nil_type_id
	mut def := mem.nil_type_id
	tp_decl_cnt2 := c.env.symbol_decl_count(sym_id)
	for di in 0 .. tp_decl_cnt2 {
		dm := c.env.symbol_decl_at(sym_id, di) or { continue }
		prev_sf, prev_bf, prev_idx := c.enter_file(dm.file_id)
		if con == mem.nil_type_id {
			con_node := c.sf.tree.get_node_field_row(dm.node, &ast.slot_constraint)
			if con_node != mem.nil_node_id {
				con = c.get_type_from_type_node(con_node)
			}
		}
		if def == mem.nil_type_id {
			def_node := c.sf.tree.get_node_field_row(dm.node, &ast.slot_default_type)
			if def_node != mem.nil_node_id {
				def = c.get_type_from_type_node(def_node)
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
		if con != mem.nil_type_id && def != mem.nil_type_id {
			break
		}
	}
	self_reentries := int(c.resolving_declared_symbols.get_or_default(u64(sym_id), 1)) - 1
	c.rules.pop_cycle_frame(tp_pushed, cycle_tag_rds, u64(sym_id))
	c.resolving_declared_symbols.delete(u64(sym_id))
	only_self_reentry := self_reentries >= 0 && self_reentries < 254
		&& (c.def_cycle_seq - dseq0) == u32(self_reentries)
	cycle_tainted := con == c.store.resolving_type || def == c.store.resolving_type
		|| (c.def_cycle_seq != dseq0 && c.resolving_declared_symbols.count() > 0
		&& !only_self_reentry)
	mut tid := mem.nil_type_id
	if existing := c.symbol_links.get(u64(sym_id)) {
		if existing.declared_type != mem.nil_type_id {
			tid = existing.declared_type
			already_shared := !isnil(c.shared_sym_types)
				&& c.shared_sym_types.load_slot(c.shared_sym_types.declared_types,
					sym_id) == u64(tid)
			if !already_shared {
				cur_td := c.store.get(tid)
				if cur_td.type0 != con || cur_td.type1 != def {
					c.store.set_type_parameter_bounds(tid, con, def)
				}
			}
		}
	}
	if tid == mem.nil_type_id {
		tid = c.store.alloc_raw_type(TypeData{
			flags:    tf_type_parameter
			kind:     .type_parameter
			symbol:   sym_id
			type0:    con
			type1:    def
			extra_u8: is_const
		})
	}
	mut final_tid := tid
	if !isnil(c.shared_sym_types) {
		if !cycle_tainted && c.rules.limit_seq == lim0 {
			final_tid = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.declared_types,
				sym_id, u64(tid)))
		} else {
			winner := c.shared_sym_types.load_slot(c.shared_sym_types.declared_types,
				sym_id)
			if winner != 0 {
				final_tid = mem.TypeId(winner)
			}
		}
	}
	mut wlinks := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
	wlinks.declared_type = final_tid
	c.symbol_links.set(u64(sym_id), wlinks)
	return final_tid
}

@[inline]
fn (c &Checker) is_inside_jsdoc_node(node mem.NodeId) bool {
	if (c.sf.tree.flags(node) & ast.nf_jsdoc) != 0 {
		return true
	}
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		ck := c.sf.kind(cur)
		if ck == .jsdoc {
			return true
		}
		if ck == .source_file {
			return false
		}
		cur = c.sf.tree.parent(cur)
	}
	return false
}

@[inline]
fn is_type_alias_like_kind(k ast.SyntaxKind) bool {
	return k == .type_alias_declaration || k == .js_type_alias_declaration
		|| k == .jsdoc_typedef_tag
}

@[inline]
fn (c &Checker) type_alias_type_node(node mem.NodeId) mem.NodeId {
	if c.sf.kind(node) == .jsdoc_typedef_tag {
		te := c.sf.tree.get_node_field_row(node, &ast.slot_type_expression)
		return if te != mem.nil_node_id { c.sf.tree.type_of(te) } else { mem.nil_node_id }
	}
	return c.sf.tree.type_of(node)
}

fn (mut c Checker) ensure_js_jsdoc_spans() {
	if c.js_jsdoc_spans_file == int(c.sf.file_id) {
		return
	}
	c.js_jsdoc_spans_file = int(c.sf.file_id)
	c.js_jsdoc_spans.clear()
	total_words := u32(c.sf.tree.pool.words.len)
	mut nid := u32(mem.node_header_words)
	for nid < total_words {
		id := mem.NodeId(nid)
		if c.sf.kind(id) == .jsdoc {
			key := (u64(u32(c.sf.pos(id))) << 32) | u64(u32(c.sf.end(id)))
			c.js_jsdoc_spans.set(key, id)
		}
		cls := int(c.sf.tree.class(id))
		if cls >= ast.class_slots.len {
			break
		}
		nid += u32(mem.node_header_words + int(ast.class_slots[cls]))
	}
}

fn (c &Checker) host_has_jsdoc(node mem.NodeId) bool {
	if node == mem.nil_node_id {
		return false
	}
	if c.sf.jsdoc_cache.len > 0 && u32(node) in c.sf.jsdoc_cache {
		return true
	}
	return c.sf.text.len > 0 && (c.sf.tree.flags(node) & ast.nf_has_jsdoc) != 0
}

// fill_jsdoc_nodes_for_host reads attached `.jsdoc` nodes from `sf.jsdoc_cache` when available,
// or falls back to span-matching `.jsdoc` AST nodes in `sf.text` leading trivia when
// `program.v` has already released `sf.jsdoc_cache` before checking.
fn (mut c Checker) fill_jsdoc_nodes_for_host(host mem.NodeId, mut buf [8]mem.NodeId) int {
	if host == mem.nil_node_id || !c.sf.is_js() {
		return 0
	}
	if c.sf.jsdoc_cache.len > 0 {
		if jds := c.sf.jsdoc_cache[u32(host)] {
			mut n := 0
			for jd in jds {
				if n < buf.len {
					buf[n] = jd
					n++
				}
			}
			return n
		}
		return 0
	}
	if (c.sf.tree.flags(host) & ast.nf_has_jsdoc) == 0 || c.sf.text.len == 0 {
		return 0
	}
	c.ensure_js_jsdoc_spans()
	if c.js_jsdoc_spans.count() == 0 {
		return 0
	}
	text := c.sf.text
	mut s := int(c.sf.pos(host))
	mut nend := int(c.sf.end(host))
	if s < 0 {
		s = 0
	}
	if nend > text.len {
		nend = text.len
	}
	mut n := 0
	for s < nend {
		ch := text[s]
		if ch == ` ` || ch == `\t` || ch == `\n` || ch == `\r` {
			s++
			continue
		}
		if ch == `/` && s + 1 < nend && text[s + 1] == `/` {
			s += 2
			for s < nend && text[s] != `\n` {
				s++
			}
			continue
		}
		if ch == `/` && s + 1 < nend && text[s + 1] == `*` {
			is_jsdoc := s + 2 < nend && text[s + 2] == `*`
				&& (s + 3 >= nend || text[s + 3] != `/`)
			close_rel := text[s + 2..nend].index('*/') or { break }
			cend := s + 2 + close_rel + 2
			if is_jsdoc {
				key := (u64(u32(s)) << 32) | u64(u32(cend))
				if jd := c.js_jsdoc_spans.get(key) {
					if n < buf.len {
						buf[n] = jd
						n++
					}
				}
			}
			s = cend
			continue
		}
		break
	}
	return n
}

fn (mut c Checker) find_jsdoc_node_for_typedef(decl mem.NodeId) mem.NodeId {
	dk := c.sf.kind(decl)
	if dk == .jsdoc_typedef_tag {
		p := c.sf.tree.parent(decl)
		return if p != mem.nil_node_id && c.sf.kind(p) == .jsdoc { p } else { mem.nil_node_id }
	}
	if dk == .js_type_alias_declaration {
		mut buf := [8]mem.NodeId{}
		n := c.fill_jsdoc_nodes_for_host(decl, mut buf)
		dpos := c.sf.pos(decl)
		dend := c.sf.end(decl)
		for i in 0 .. n {
			jd := buf[i]
			tags := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(jd, &ast.slot_tags))
			for tag in tags {
				if c.sf.kind(tag) == .jsdoc_typedef_tag && c.sf.pos(tag) == dpos
					&& c.sf.end(tag) == dend {
					return jd
				}
			}
		}
	}
	return mem.nil_node_id
}

fn (c &Checker) is_jsdoc_object_type_node(node mem.NodeId) bool {
	if node == mem.nil_node_id {
		return false
	}
	nk := c.sf.kind(node)
	if nk == .object_keyword {
		return true
	}
	if nk == .type_reference {
		tr := c.sf.tree.as_type_reference(node)
		if (tr.type_arguments == mem.empty_node_list_id
			|| c.sf.tree.list_len(tr.type_arguments) == 0)
			&& tr.type_name != mem.nil_node_id
			&& c.sf.kind(tr.type_name) == .identifier
			&& c.sf.tree.identifier_text(tr.type_name) == 'Object' {
			return true
		}
	}
	return false
}

fn (c &Checker) is_jsdoc_typedef_object_or_array(t_node mem.NodeId) (bool, bool) {
	if t_node == mem.nil_node_id {
		return true, false
	}
	if c.is_jsdoc_object_type_node(t_node) {
		return true, false
	}
	if c.sf.kind(t_node) == .array_type {
		elem := c.sf.tree.get_node_field_row(t_node, &ast.slot_element_type)
		if c.is_jsdoc_object_type_node(elem) {
			return true, true
		}
	}
	return false, false
}

@[noinline]
fn (mut c Checker) try_get_jsdoc_typedef_object_type(decl mem.NodeId, t_node mem.NodeId, sym_id GlobalSymbolId) mem.TypeId {
	if !c.sf.is_js() {
		return mem.nil_type_id
	}
	is_obj, is_arr := c.is_jsdoc_typedef_object_or_array(t_node)
	if !is_obj {
		return mem.nil_type_id
	}
	jd_node := c.find_jsdoc_node_for_typedef(decl)
	if jd_node == mem.nil_node_id {
		return mem.nil_type_id
	}
	tags := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(jd_node, &ast.slot_tags))
	dk := c.sf.kind(decl)
	dpos := c.sf.pos(decl)
	dend := c.sf.end(decl)
	mut collecting := false
	mut props := []PropertyInfo{}
	mut prop_idx := mem.FlatMapU32{}
	mut prop_idx_active := false
	for tag in tags {
		tk := c.sf.kind(tag)
		if !collecting {
			if tk == .jsdoc_typedef_tag
				&& (tag == decl || (dk == .js_type_alias_declaration
					&& c.sf.pos(tag) == dpos && c.sf.end(tag) == dend)) {
				collecting = true
			}
			continue
		}
		if tk == .jsdoc_typedef_tag || tk == .jsdoc_callback_tag {
			break
		}
		if tk != .jsdoc_property_tag {
			continue
		}
		pname_node := c.sf.tree.name_of(tag)
		if pname_node == mem.nil_node_id || c.sf.kind(pname_node) == .qualified_name {
			continue
		}
		ptxt := c.sf.tree.text_of(pname_node)
		if ptxt == '' {
			continue
		}
		pte := c.sf.tree.get_node_field_row(tag, &ast.slot_type_expression)
		mut p_type_node := if pte != mem.nil_node_id {
			c.sf.tree.type_of(pte)
		} else {
			mem.nil_node_id
		}
		mut is_opt := (c.sf.tree.bits(tag) & ast.nb_is_bracketed) != 0
		if p_type_node != mem.nil_node_id && c.sf.kind(p_type_node) == .jsdoc_optional_type {
			is_opt = true
			p_type_node = c.sf.tree.type_of(p_type_node)
		}
		pty := if p_type_node != mem.nil_node_id {
			c.get_type_from_type_node(p_type_node)
		} else {
			c.store.any_type
		}
		prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
			prop_idx_active, make_simple_prop(c.intern_atom(ptxt), nil_global_symbol_id, pty,
				pack_prop_flags(is_opt, false, false, false, false, false, false),
				c.sf.file_id, tag), false)
	}
	if prop_idx_active {
		prop_idx.free()
	}
	if props.len == 0 {
		unsafe {
			props.free()
		}
		return mem.nil_type_id
	}
	obj_ty := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo](), of_anonymous)
	unsafe {
		props.free()
	}
	if is_arr {
		return c.create_array_type(obj_ty, false)
	}
	return c.wrap_object_type_with_alias(obj_ty, sym_id, empty_view[mem.TypeId](), true)
}

fn (c &Checker) jsdoc_host_for_var_decl(decl mem.NodeId) mem.NodeId {
	if decl == mem.nil_node_id {
		return mem.nil_node_id
	}
	if c.host_has_jsdoc(decl) {
		return decl
	}
	dl := c.sf.tree.parent(decl)
	if dl != mem.nil_node_id && c.sf.kind(dl) == .variable_declaration_list
		&& c.sf.tree.list_len(c.sf.tree.get_list_field_row(dl, &ast.slot_declarations)) == 1 {
		vs := c.sf.tree.parent(dl)
		if vs != mem.nil_node_id && c.sf.kind(vs) == .variable_statement
			&& c.host_has_jsdoc(vs) {
			return vs
		}
	}
	return mem.nil_node_id
}

fn (c &Checker) jsdoc_host_for_fn(fn_node mem.NodeId) mem.NodeId {
	if fn_node == mem.nil_node_id {
		return mem.nil_node_id
	}
	if c.host_has_jsdoc(fn_node) {
		return fn_node
	}
	fk := c.sf.kind(fn_node)
	if fk == .function_expression || fk == .arrow_function {
		p := c.sf.tree.parent(fn_node)
		if p != mem.nil_node_id && c.sf.kind(p) == .variable_declaration {
			return c.jsdoc_host_for_var_decl(p)
		}
	}
	return mem.nil_node_id
}

@[noinline]
fn (mut c Checker) get_jsdoc_type_node_for_var(decl mem.NodeId) mem.NodeId {
	if !c.sf.is_js() {
		return mem.nil_node_id
	}
	host := c.jsdoc_host_for_var_decl(decl)
	if host == mem.nil_node_id {
		return mem.nil_node_id
	}
	mut buf := [8]mem.NodeId{}
	n := c.fill_jsdoc_nodes_for_host(host, mut buf)
	mut res := mem.nil_node_id
	for i in 0 .. n {
		jd := buf[i]
		tags := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(jd, &ast.slot_tags))
		for tag in tags {
			if c.sf.kind(tag) == .jsdoc_type_tag {
				te := c.sf.tree.get_node_field_row(tag, &ast.slot_type_expression)
				if te != mem.nil_node_id {
					tn := c.sf.tree.type_of(te)
					if tn != mem.nil_node_id {
						res = tn
					}
				}
			}
		}
	}
	return res
}

@[noinline]
fn (mut c Checker) get_jsdoc_param_type_info(fn_node mem.NodeId, param_node mem.NodeId) (mem.NodeId, bool) {
	if !c.sf.is_js() || fn_node == mem.nil_node_id || param_node == mem.nil_node_id {
		return mem.nil_node_id, false
	}
	p_name := c.sf.tree.name_of(param_node)
	if p_name == mem.nil_node_id || c.sf.kind(p_name) != .identifier {
		return mem.nil_node_id, false
	}
	pname_txt := c.sf.tree.identifier_text(p_name)
	if pname_txt == '' {
		return mem.nil_node_id, false
	}
	host := c.jsdoc_host_for_fn(fn_node)
	if host == mem.nil_node_id {
		return mem.nil_node_id, false
	}
	mut buf := [8]mem.NodeId{}
	n := c.fill_jsdoc_nodes_for_host(host, mut buf)
	mut res_node := mem.nil_node_id
	mut res_opt := false
	for i in 0 .. n {
		jd := buf[i]
		tags := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(jd, &ast.slot_tags))
		for tag in tags {
			if c.sf.kind(tag) != .jsdoc_parameter_tag {
				continue
			}
			tname := c.sf.tree.name_of(tag)
			if tname == mem.nil_node_id || c.sf.kind(tname) == .qualified_name
				|| c.sf.tree.text_of(tname) != pname_txt {
				continue
			}
			te := c.sf.tree.get_node_field_row(tag, &ast.slot_type_expression)
			if te == mem.nil_node_id {
				continue
			}
			mut ty_n := c.sf.tree.type_of(te)
			if ty_n == mem.nil_node_id {
				continue
			}
			mut is_opt := (c.sf.tree.bits(tag) & ast.nb_is_bracketed) != 0
			if c.sf.kind(ty_n) == .jsdoc_optional_type {
				is_opt = true
				ty_n = c.sf.tree.type_of(ty_n)
			}
			if ty_n != mem.nil_node_id {
				res_node = ty_n
				res_opt = is_opt
			}
		}
	}
	return res_node, res_opt
}

@[noinline]
fn (mut c Checker) get_jsdoc_return_type_node(fn_node mem.NodeId) mem.NodeId {
	if !c.sf.is_js() || fn_node == mem.nil_node_id {
		return mem.nil_node_id
	}
	host := c.jsdoc_host_for_fn(fn_node)
	if host == mem.nil_node_id {
		return mem.nil_node_id
	}
	mut buf := [8]mem.NodeId{}
	n := c.fill_jsdoc_nodes_for_host(host, mut buf)
	mut res := mem.nil_node_id
	for i in 0 .. n {
		jd := buf[i]
		tags := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(jd, &ast.slot_tags))
		for tag in tags {
			if c.sf.kind(tag) == .jsdoc_return_tag {
				te := c.sf.tree.get_node_field_row(tag, &ast.slot_type_expression)
				if te != mem.nil_node_id {
					tn := c.sf.tree.type_of(te)
					if tn != mem.nil_node_id {
						res = tn
					}
				}
			}
		}
	}
	return res
}

fn (c &Checker) find_type_declaration(sym GlobalSymbolData, want_class bool) ?SymbolDecl {
	for dm in sym.declarations {
		dsf := c.env.source_file(dm.file_id)
		if isnil(dsf) {
			continue
		}
		dk := dsf.kind(dm.node)
		if want_class && dk == .class_declaration {
			return dm
		}
		if !want_class
			&& (dk == .interface_declaration || dk == .class_declaration
				|| is_type_alias_like_kind(dk)) {
			return dm
		}
	}
	for dm in sym.declarations {
		dsf := c.env.source_file(dm.file_id)
		if isnil(dsf) {
			continue
		}
		dk := dsf.kind(dm.node)
		if dk == .interface_declaration || dk == .class_declaration
			|| is_type_alias_like_kind(dk) {
			return dm
		}
	}
	if sym.declarations.len > 0 {
		return sym.declarations[0]
	}
	return none
}

fn (c &Checker) find_type_alias_declaration(sym GlobalSymbolData) ?SymbolDecl {
	for dm in sym.declarations {
		dsf := c.env.source_file(dm.file_id)
		if isnil(dsf) {
			continue
		}
		if is_type_alias_like_kind(dsf.kind(dm.node)) {
			return dm
		}
	}
	if sym.declarations.len > 0 {
		return sym.declarations[0]
	}
	return none
}

fn (c &Checker) find_type_alias_declaration_compact(sym_id GlobalSymbolId) ?SymbolDecl {
	decl_cnt := c.env.symbol_decl_count(sym_id)
	for di in 0 .. decl_cnt {
		dm := c.env.symbol_decl_at(sym_id, di) or { continue }
		dsf := c.env.source_file(dm.file_id)
		if isnil(dsf) {
			continue
		}
		if is_type_alias_like_kind(dsf.kind(dm.node)) {
			return dm
		}
	}
	return none
}

fn (mut c Checker) get_declared_type_of_type_alias(sym_id GlobalSymbolId) mem.TypeId {
	d0 := c.find_type_alias_declaration_compact(sym_id) or { return c.store.any_type }
	prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
	defer {
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	dk := c.sf.kind(d0.node)
	t_node := c.type_alias_type_node(d0.node)
	if _unlikely_(c.sf.is_js() && (dk == .jsdoc_typedef_tag || dk == .js_type_alias_declaration)) {
		jd_obj_ty := c.try_get_jsdoc_typedef_object_type(d0.node, t_node, sym_id)
		if jd_obj_ty != mem.nil_type_id {
			return jd_obj_ty
		}
	}
	if t_node == mem.nil_node_id {
		return c.store.any_type
	}
	if c.sf.kind(t_node) == .intrinsic_keyword
		&& c.atom_text(c.env.get_symbol_compact(sym_id).name_atom) == 'BuiltinIteratorReturn' {
		return if c.env.options.get_strict_option_value(c.env.options.strict_builtin_iterator_return) {
			c.store.undefined_type
		} else {
			c.store.any_type
		}
	}
	ty := c.get_type_from_type_node(t_node)
	if ty == c.store.resolving_type {
		c.error_at_node(d0.node, 2456, c.atom_text(c.env.get_symbol_compact(sym_id).name_atom))
		return c.store.error_type
	}
	if ty != c.store.error_type {
		has_tps := if dk == .jsdoc_typedef_tag {
			false
		} else {
			ta := c.sf.tree.as_type_alias_decl(d0.node)
			ta.type_parameters != mem.empty_node_list_id
				&& c.sf.tree.list_len(ta.type_parameters) > 0
		}
		if !has_tps {
			mut is_plain_alias_ref := false
			if c.sf.kind(t_node) == .type_reference {
				tr_d := c.sf.tree.as_type_reference(t_node)
				if tr_d.type_arguments == mem.empty_node_list_id
					|| c.sf.tree.list_len(tr_d.type_arguments) == 0 {
					is_plain_alias_ref = true
				}
			}
			return c.wrap_object_type_with_alias(ty, sym_id, empty_view[mem.TypeId](),
				!is_plain_alias_ref)
		}
	}
	return ty
}

const alias_wrap_key_tag = u64(0x8000_0000_0000_0000)

fn (c &Checker) alias_wrap_matches(cand mem.TypeId, base_d &TypeData, mid u32, is_single bool, alias_sym GlobalSymbolId, targs []mem.TypeId) bool {
	if cand == mem.nil_type_id {
		return false
	}
	cd := c.store.get(cand)
	if cd.kind != .object || GlobalSymbolId(cd.type1) != alias_sym || cd.flags != base_d.flags
		|| cd.object_flags != base_d.object_flags || cd.extra_u8 != base_d.extra_u8 {
		return false
	}
	if is_single {
		return cd.scalar0 == base_d.scalar0
	}
	if c.store.get_members_id(cand) != mid || int(cd.scalar1) != targs.len {
		return false
	}
	for i, ta in targs {
		if c.store.type_list_at(cd.scalar0 + u32(i)) != ta {
			return false
		}
	}
	return true
}

@[noinline]
fn (mut c Checker) wrap_object_type_with_alias(ty mem.TypeId, alias_sym GlobalSymbolId, targs []mem.TypeId, override_existing bool) mem.TypeId {
	if ty == mem.nil_type_id || alias_sym == nil_global_symbol_id {
		return ty
	}
	d := c.store.get(ty)
	if d.kind != .object || d.symbol != nil_global_symbol_id
		|| (d.object_flags & of_instantiated) != 0 {
		return ty
	}
	if !override_existing && d.type1 != mem.nil_type_id {
		return ty
	}
	is_single := (d.object_flags & of_single_signature_type) != 0
	if GlobalSymbolId(d.type1) == alias_sym {
		if is_single {
			return ty
		}
		if int(d.scalar1) == targs.len {
			mut same_args := true
			for i, ta in targs {
				if c.store.type_list_at(d.scalar0 + u32(i)) != ta {
					same_args = false
					break
				}
			}
			if same_args {
				return ty
			}
		}
	}
	mid := if is_single { u32(0) } else { c.store.get_members_id(ty) }
	if !is_single && mid == 0 {
		return ty
	}
	base_k := if is_single { u64(d.scalar0) } else { u64(mid) }
	mut h := (base_k ^ (u64(alias_sym) << 32) ^ (u64(d.object_flags) << 1) ^ u64(targs.len)) * u64(0x9e37_79b9_7f4a_7c15)
	h ^= h >> 30
	for ta in targs {
		h = (h ^ u64(ta)) * u64(0xbf58_476d_1ce4_e5b9)
		h ^= h >> 27
	}
	h *= u64(0x94d0_49bb_1331_11eb)
	h ^= h >> 31
	alias_key := alias_wrap_key_tag | (h & u64(0x7fff_ffff_ffff_ffff))
	if cached := c.evaluated_mapped_types.get(alias_key) {
		if c.alias_wrap_matches(cached, d, mid, is_single, alias_sym, targs) {
			return cached
		}
	}
	if c.store.shared && !isnil(c.store.shared_evaluated_mapped) {
		if sc := c.store.shared_evaluated_mapped.get(alias_key) {
			sc_ty := mem.TypeId(sc)
			if c.alias_wrap_matches(sc_ty, d, mid, is_single, alias_sym, targs) {
				c.evaluated_mapped_types.set(alias_key, sc_ty)
				return sc_ty
			}
		}
	}
	mut s0 := if is_single { d.scalar0 } else { u32(0) }
	mut s1 := u32(0)
	if !is_single && targs.len > 0 {
		ls, ln := c.store.alloc_type_list(targs)
		s0 = ls
		s1 = ln
	}
	aliased := c.store.alloc_raw_type(TypeData{
		flags:        d.flags
		object_flags: d.object_flags
		kind:         .object
		type1:        mem.TypeId(alias_sym)
		scalar0:      s0
		scalar1:      s1
		extra_u8:     d.extra_u8
	})
	if !is_single {
		c.store.alias_members(aliased, mid)
	}
	tv := c.store.get_tp_var_bits(ty)
	if tv != 0 {
		c.store.set_tp_var_bits(aliased, tv)
	}
	mut final_res := aliased
	if c.store.shared && !isnil(c.store.shared_evaluated_mapped) {
		winner := mem.TypeId(c.store.shared_evaluated_mapped.insert_or_get(alias_key,
			u32(aliased)))
		if winner != aliased && c.alias_wrap_matches(winner, d, mid, is_single, alias_sym, targs) {
			final_res = winner
		}
	}
	c.evaluated_mapped_types.set(alias_key, final_res)
	return final_res
}

fn (mut c Checker) get_declared_type_of_enum(sym_id GlobalSymbolId) mem.TypeId {
	enum_cnt := c.env.symbol_decl_count(sym_id)
	mut member_types := []mem.TypeId{}
	for di in 0 .. enum_cnt {
		d := c.env.symbol_decl_at(sym_id, di) or { continue }
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		if c.sf.kind(d.node) == .enum_declaration {
			ed := c.sf.tree.as_enum_decl(d.node)
			mut next_auto := f64(0)
			for m_node in c.sf.tree.list_slice(ed.members) {
				mut m_gid := c.get_resolved_symbol(m_node)
				if m_gid == nil_global_symbol_id {
					m_name := c.sf.tree.text_of(c.sf.tree.name_of(m_node))
					if m_name != '' {
						m_gid = c.env.get_export(sym_id, c.intern_atom(m_name)) or {
							nil_global_symbol_id
						}
					}
				}
				if m_gid == nil_global_symbol_id {
					continue
				}
				if existing := c.symbol_links.get(u64(m_gid)) {
					if existing.declared_type != mem.nil_type_id {
						dt_ex := existing.declared_type
						member_types << dt_ex
						ex_d := c.store.get(dt_ex)
						if ex_d.type0 != mem.nil_type_id
							&& (c.store.flags(ex_d.type0) & tf_number_literal) != 0 {
							next_auto = c.store.get(ex_d.type0).f64_val() + 1
						}
						continue
					}
				}
				init := c.sf.tree.initializer_of(m_node)
				mut base_ty := c.store.number_type
				if init != mem.nil_node_id {
					ek := c.sf.kind(init)
					if ek == .string_literal || ek == .no_substitution_template_literal {
						base_ty = c.store.get_string_literal_type(c.sf.tree.literal_text(init),
							false)
					} else if nv := c.eval_const_enum_number(init) {
						base_ty = c.store.get_number_literal_type(nv, false)
						next_auto = nv + 1
					} else {
						init_ty := c.check_expression(init)
						base_ty = c.store.get_regular_type_of_literal_type(init_ty)
						if (c.store.flags(base_ty) & tf_number_literal) != 0 {
							next_auto = c.store.get(base_ty).f64_val() + 1
						}
					}
				} else {
					base_ty = c.store.get_number_literal_type(next_auto, false)
					next_auto += 1
				}
				base_d := c.store.get(base_ty)
				raw_m_ty := c.store.alloc_raw_type(TypeData{
					flags:        tf_enum_literal | (base_d.flags & (tf_string_literal | tf_number_literal))
					kind:         .literal
					literal_kind: .enum_literal
					symbol:       m_gid
					type0:        base_ty
					type1:        mem.nil_type_id
					scalar0:      base_d.scalar0
					scalar1:      base_d.scalar1
				})
				mut m_ty := raw_m_ty
				if !isnil(c.shared_sym_types) {
					m_ty = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.declared_types,
						m_gid, u64(raw_m_ty)))
				}
				mut m_links := c.symbol_links.get_or_default(u64(m_gid), SymbolLinks{})
				m_links.declared_type = m_ty
				c.symbol_links.set(u64(m_gid), m_links)
				member_types << m_ty
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	if member_types.len == 0 {
		return c.store.alloc_raw_type(TypeData{
			flags:  tf_enum
			kind:   .intrinsic
			symbol: sym_id
		})
	}
	u := c.get_union_type(member_types)
	if (c.store.flags(u) & tf_union) != 0 {
		// Create enum union tagged with symbol
		return c.store.alloc_raw_type(TypeData{
			flags:   tf_union | tf_enum_literal
			kind:    .union
			symbol:  sym_id
			scalar0: c.store.get(u).scalar0
			scalar1: c.store.get(u).scalar1
		})
	}
	return u
}

@[noinline]
fn (mut c Checker) get_enum_value_object_type(sym_id GlobalSymbolId) mem.TypeId {
	// Ensure declared enum type and all member literal types are computed first.
	c.get_declared_type_of_symbol(sym_id)
	sym := c.env.get_symbol_compact(sym_id)
	mut member_atoms := []mem.AtomId{}
	mut eeid := sym.first_export
	for eeid != 0 {
		edge := c.env.child_edges.get(eeid)
		name_atom := edge.name_atom
		m_gid := edge.target
		eeid = edge.next
		m_sym := c.env.get_symbol_compact(m_gid)
		if (m_sym.flags & binder.sym_enum_member) != 0 {
			member_atoms << name_atom
		}
	}
	member_atoms.sort(a < b)
	mut props := []PropertyInfo{cap: member_atoms.len}
	mut has_numeric := false
	for name_atom in member_atoms {
		m_gid := c.env.get_export(sym_id, name_atom) or { continue }
		m_ty := c.get_declared_type_of_enum_member(m_gid)
		m_d := c.store.get(m_ty)
		if m_d.type0 != mem.nil_type_id && (c.store.flags(m_d.type0) & tf_number_like) != 0 {
			has_numeric = true
		}
		mut decl_file := u32(0)
		mut decl_node := mem.nil_node_id
		if md0 := c.env.symbol_decl_first(m_gid) {
			decl_file = md0.file_id
			decl_node = md0.node
		}
		props << make_simple_prop(name_atom, nil_global_symbol_id, m_ty, prop_flag_readonly,
			decl_file, decl_node)
	}
	mut is_const := false
	enum_cnt2 := c.env.symbol_decl_count(sym_id)
	for di in 0 .. enum_cnt2 {
		d := c.env.symbol_decl_at(sym_id, di) or { continue }
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		if (c.sf.tree.modifier_flags_of(d.node) & ast.mf_const) != 0 {
			is_const = true
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	mut indices := []IndexInfo{}
	if has_numeric && !is_const {
		indices << IndexInfo{
			key_type:    c.store.number_type
			value_type:  c.store.string_type
			is_readonly: true
		}
	}
	tid := c.store.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_anonymous | of_members_resolved
		kind:         .object
		symbol:       sym_id
	})
	c.store.publish_members(tid, props, []mem.SignatureId{}, []mem.SignatureId{}, indices)
	return tid
}

fn (c &Checker) eval_const_enum_number(node_in mem.NodeId) ?f64 {
	if node_in == mem.nil_node_id {
		return none
	}
	node := binder.skip_parentheses(c.sf, node_in)
	k := c.sf.kind(node)
	if k == .numeric_literal {
		return scanner.js_number_from_string(c.sf.tree.literal_text(node))
	}
	if k == .prefix_unary_expression {
		op := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(node, &ast.slot_operator))) }
		v := c.eval_const_enum_number(c.sf.tree.get_node_field_row(node, &ast.slot_operand)) or {
			return none
		}
		return match op {
			.minus_token { -v }
			.plus_token { v }
			.tilde_token { f64(~i32(v)) }
			else { none }
		}
	}
	if k == .binary_expression {
		bv := c.sf.tree.as_binary_expr(node)
		lv := c.eval_const_enum_number(bv.left) or { return none }
		rv := c.eval_const_enum_number(bv.right) or { return none }
		return match bv.operator_token {
			.less_than_less_than_token { f64(i32(lv) << (u32(i32(rv)) & 31)) }
			.greater_than_greater_than_token { f64(i32(lv) >> (u32(i32(rv)) & 31)) }
			.greater_than_greater_than_greater_than_token {
				f64(u32(i32(lv)) >> (u32(i32(rv)) & 31))
			}
			.bar_token { f64(i32(lv) | i32(rv)) }
			.ampersand_token { f64(i32(lv) & i32(rv)) }
			.caret_token { f64(i32(lv) ^ i32(rv)) }
			.plus_token { lv + rv }
			.minus_token { lv - rv }
			.asterisk_token { lv * rv }
			.slash_token {
				if rv != 0 { lv / rv } else { none }
			}
			.percent_token {
				if rv != 0 { f64(i64(lv) % i64(rv)) } else { none }
			}
			else { none }
		}
	}
	return none
}

fn (mut c Checker) get_declared_type_of_enum_member(sym_id GlobalSymbolId) mem.TypeId {
	if links := c.symbol_links.get(u64(sym_id)) {
		if links.declared_type != mem.nil_type_id {
			if c.resolving_declared_symbols.contains(u64(sym_id)) {
				c.note_non_rel_cycle()
				if c.store.shared {
					c.rules.note_def_only_cycle_at(c.rules.cycle_scope_depth(cycle_tag_rds,
						u64(sym_id)))
					c.def_cycle_seq++
				}
			}
			return links.declared_type
		}
	}
	if !isnil(c.shared_sym_types) {
		cached := c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, sym_id)
		if cached != 0 {
			return mem.TypeId(cached)
		}
	}
	sym := c.env.get_symbol_compact(sym_id)
	parent_sym := sym.parent
	if parent_sym != nil_global_symbol_id && !c.resolving_declared_symbols.contains(u64(parent_sym)) {
		c.get_declared_type_of_symbol(parent_sym)
		if links := c.symbol_links.get(u64(sym_id)) {
			if links.declared_type != mem.nil_type_id {
				return links.declared_type
			}
		}
		if !isnil(c.shared_sym_types) {
			cached := c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, sym_id)
			if cached != 0 {
				return mem.TypeId(cached)
			}
		}
	}
	d0 := c.env.symbol_decl_first(sym_id) or { return c.store.number_type }
	prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
	init := c.sf.tree.initializer_of(d0.node)
	mut base_ty := c.store.number_type
	if init != mem.nil_node_id {
		ek := c.sf.kind(init)
		if ek == .string_literal || ek == .no_substitution_template_literal {
			base_ty = c.store.get_string_literal_type(c.sf.tree.literal_text(init), false)
		} else if nv := c.eval_const_enum_number(init) {
			base_ty = c.store.get_number_literal_type(nv, false)
		} else {
			base_ty = c.check_expression(init)
		}
	}
	c.restore_file(prev_sf, prev_bf, prev_idx)
	parent_dt := if parent_sym != nil_global_symbol_id
		&& !c.resolving_declared_symbols.contains(u64(parent_sym)) {
		c.get_declared_type_of_symbol(parent_sym)
	} else {
		mem.nil_type_id
	}
	base_d := c.store.get(base_ty)
	raw_m_ty := c.store.alloc_raw_type(TypeData{
		flags:        tf_enum_literal | (base_d.flags & (tf_string_literal | tf_number_literal))
		kind:         .literal
		literal_kind: .enum_literal
		symbol:       sym_id
		type0:        base_ty
		type1:        parent_dt
		scalar0:      base_d.scalar0
		scalar1:      base_d.scalar1
	})
	mut m_ty := raw_m_ty
	if !isnil(c.shared_sym_types) {
		m_ty = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.declared_types,
			sym_id, u64(raw_m_ty)))
	}
	mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
	links.declared_type = m_ty
	c.symbol_links.set(u64(sym_id), links)
	return m_ty
}

@[noinline]
fn (mut c Checker) collect_class_ctor_sigs_and_bases(sym_id GlobalSymbolId, instance_ty mem.TypeId, mut ctor_sigs []mem.SignatureId, mut base_ctor_types []mem.TypeId) {
	sym := c.env.get_symbol(sym_id)
	for d in sym.declarations {
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		dk := c.sf.kind(d.node)
		if dk != .class_declaration && dk != .class_expression {
			base_ctor_types << mem.nil_type_id
			c.restore_file(prev_sf, prev_bf, prev_idx)
			continue
		}
		members := c.sf.tree.list_slice(c.sf.tree.members_of(d.node))
		tp_list := c.get_type_parameters_of_declaration(d.node)
		for m in members {
			if c.sf.kind(m) == .constructor {
				mut sig := *c.store.get_sig(c.get_signature_from_declaration(m))
				sig.kind = .construct
				if tp_list.len > 0 {
					ts, tl := c.store.alloc_type_list(tp_list)
					sig.type_params_start = ts
					sig.type_params_len = tl
				}
				sig.resolved_ret_type = if tp_list.len > 0 {
					c.store.create_type_reference(instance_ty, tp_list)
				} else {
					instance_ty
				}
				if binder.has_syntactic_modifier(c.sf, d.node, ast.mf_abstract) {
					sig.flags |= sig_abstract
				}
				ctor_sigs << c.store.alloc_signature(sig)
			}
		}
		mut base_ctor_ty := mem.nil_type_id
		mut base_ht := mem.nil_node_id
		for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)) {
			tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
			if tok == .extends_keyword {
				types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
				if types.len > 0 {
					uht, b_expr := c.unwrap_heritage_expr_node(types[0])
					base_ht = uht
					if b_expr != mem.nil_node_id {
						base_ctor_ty = c.check_expression(b_expr)
					}
				}
				break
			}
		}
		base_ctor_types << base_ctor_ty
		if base_ctor_ty != mem.nil_type_id && base_ctor_ty != c.store.any_type
			&& base_ctor_ty != c.store.error_type && ctor_sigs.len == 0 {
			bm := c.resolve_structured_type_members(base_ctor_ty)
			if bm.ctor_sigs_len > 0 {
				ret := if tp_list.len > 0 {
					c.store.create_type_reference(instance_ty, tp_list)
				} else {
					instance_ty
				}
				mut ht_mapper := nil_mapper_id
				first_sig := c.store.get_sig(c.store.sig_list_at(bm.ctor_sigs_start))
				if first_sig.type_params_len > 0 {
					ta_nodes := if base_ht != mem.nil_node_id {
						c.sf.tree.list_slice(c.sf.tree.type_arguments_of(base_ht))
					} else {
						[]mem.NodeId{}
					}
					mut targs := []mem.TypeId{cap: ta_nodes.len}
					for ta in ta_nodes {
						targs << c.get_type_from_type_node(ta)
					}
					sig_tps := c.store.type_list_slice(first_sig.type_params_start,
						first_sig.type_params_len)
					eff_targs := c.fill_default_type_arguments(sig_tps, targs)
					ht_mapper = c.store.create_type_mapper(sig_tps, eff_targs)
				}
				for ci in 0 .. bm.ctor_sigs_len {
					bsig_id := c.store.sig_list_at(bm.ctor_sigs_start + ci)
					eff_id := c.materialize_signature(if ht_mapper != nil_mapper_id {
						c.instantiate_signature(bsig_id, ht_mapper)
					} else {
						bsig_id
					})
					mut bsig := *c.store.get_sig(eff_id)
					ts, tl := c.store.alloc_type_list(tp_list)
					bsig.type_params_start = ts
					bsig.type_params_len = u16(tl)
					bsig.resolved_ret_type = ret
					if binder.has_syntactic_modifier(c.sf, d.node, ast.mf_abstract) {
						bsig.flags |= sig_abstract
					} else {
						bsig.flags &= ~sig_abstract
					}
					ctor_sigs << c.store.alloc_signature(bsig)
				}
			}
		}
		if ctor_sigs.len == 0 {
			ts, tl := c.store.alloc_type_list(tp_list)
			ret := if tp_list.len > 0 {
				c.store.create_type_reference(instance_ty, tp_list)
			} else {
				instance_ty
			}
			mut sflags := sig_none
			if binder.has_syntactic_modifier(c.sf, d.node, ast.mf_abstract) {
				sflags |= sig_abstract
			}
			ctor_sigs << c.store.alloc_signature(SignatureData{
				flags:             sflags
				kind:              .construct
				file_id:           d.file_id
				decl_node:         d.node
				type_params_start: ts
				type_params_len:   u16(tl)
				resolved_ret_type: ret
			})
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
}

@[noinline]
fn (mut c Checker) collect_base_static_props(base_ctor_types []mem.TypeId, proto_atom mem.AtomId) []PropertyInfo {
	mut base_static_props := []PropertyInfo{}
	for bct in base_ctor_types {
		if bct != mem.nil_type_id && bct != c.store.any_type && bct != c.store.error_type {
			bm := c.resolve_structured_type_members(bct)
			for pi in 0 .. bm.props_len {
				bp := c.store.prop_at(bm.props_start + pi)
				if bp.name_atom == proto_atom
					|| (bp.is_private() && c.atom_text(bp.name_atom).starts_with('#')) {
					continue
				}
				mut exists := false
				for bsp in base_static_props {
					if bsp.name_atom == bp.name_atom {
						exists = true
						break
					}
				}
				if !exists {
					base_static_props << bp
				}
			}
		}
	}
	return base_static_props
}

@[noinline]
fn (mut c Checker) get_constructor_type_of_class(sym_id GlobalSymbolId) mem.TypeId {
	prev_ctor_cnt := c.current_inst_count
	did_ctor_reset := c.current_inst_count > 25000
	if did_ctor_reset {
		c.current_inst_count = 0
	}
	sym := c.env.get_symbol(sym_id)
	ctor_tid := c.store.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_anonymous
		kind:         .object
		symbol:       sym_id
	})
	c.active_class_ctors.set(u64(sym_id), ctor_tid)
	instance_ty := c.get_declared_type_of_symbol(sym_id)
	mut ctor_sigs := []mem.SignatureId{}
	mut static_props := []PropertyInfo{}
	mut base_ctor_types := []mem.TypeId{cap: sym.declarations.len}

	// Pass 1: collect own, inherited, and default construct signatures before resolving static members,
	// so static methods referencing `typeof Class` or `new this()` see valid construct signatures.
	c.collect_class_ctor_sigs_and_bases(sym_id, instance_ty, mut ctor_sigs, mut base_ctor_types)

	proto_atom := c.intern_atom('prototype')
	proto_prop := make_simple_prop(proto_atom, nil_global_symbol_id, instance_ty,
		prop_flag_readonly | prop_flag_static, mem.nil_file_id, mem.nil_node_id)
	mut base_static_props := c.collect_base_static_props(base_ctor_types, proto_atom)
	mut init_ip := base_static_props.clone()
	init_ip << proto_prop
	c.in_progress_props[ctor_tid] = init_ip
	c.in_progress_ctors[ctor_tid] = ctor_sigs

	// Pass 2a: collect static non-function/typed properties and explicitly-typed methods first,
	// so static arrow initializers (`static logWrapper = () => { Debug.FRAME_COUNT }`) see them.
	mut deferred_static := [][]mem.NodeId{len: sym.declarations.len}
	for di, d in sym.declarations {
		prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
		dk := c.sf.kind(d.node)
		if dk != .class_declaration && dk != .class_expression {
			c.restore_file(prev_sf, prev_bf, prev_idx)
			continue
		}
		members := c.sf.tree.list_slice(c.sf.tree.members_of(d.node))
		mut bodyless_static_methods := []mem.AtomId{}
		if !c.sf.is_declaration_file {
			for m in members {
				if c.sf.kind(m) == .method_declaration && binder.is_static(c.sf, m)
					&& c.sf.tree.body_of(m) == mem.nil_node_id
					&& (c.sf.tree.modifier_flags_of(m) & (ast.mf_abstract | ast.mf_ambient)) == 0 {
					ptxt := c.get_property_name_text(c.sf.tree.name_of(m))
					if ptxt != '' {
						bodyless_static_methods << c.intern_atom(ptxt)
					}
				}
			}
		}
		// First pre-seed callable stubs for deferred static arrows/methods so non-deferred
		// static field initializers (`static logTimeWrap = Debug.logWrapper(...)`) see them.
		for m in members {
			mk := c.sf.kind(m)
			if mk != .constructor && binder.is_static(c.sf, m) {
				pname := c.sf.tree.name_of(m)
				ptxt := c.get_property_name_text(pname)
				if ptxt == '' {
					continue
				}
				if mk == .method_declaration && bodyless_static_methods.len > 0
					&& c.sf.tree.body_of(m) != mem.nil_node_id
					&& slice_has_atom_id(bodyless_static_methods, c.intern_atom(ptxt)) {
					continue
				}
				mut defer_init := false
				if mk == .method_declaration {
					if c.sf.tree.type_of(m) == mem.nil_node_id
						&& c.sf.tree.body_of(m) != mem.nil_node_id {
						defer_init = true
					}
				} else if mk == .property_declaration {
					if c.sf.tree.type_of(m) == mem.nil_node_id {
						pinit := binder.skip_parentheses(c.sf, c.sf.tree.initializer_of(m))
						if pinit != mem.nil_node_id
							&& c.sf.kind(pinit) in [.arrow_function, .function_expression] {
							defer_init = true
						}
					}
				}
				if defer_init {
					mods := c.sf.tree.modifier_flags_of(m)
					is_priv := (mods & ast.mf_private) != 0
						|| binder.is_private_identifier_class_element_declaration(c.sf, m)
					is_prot := (mods & ast.mf_protected) != 0
					is_ro := (mods & ast.mf_readonly) != 0
					is_opt := c.is_optional_member(m)
					atom := c.intern_atom(ptxt)
					deferred_static[di] << m
					stub_node := if mk == .method_declaration {
						m
					} else {
						binder.skip_parentheses(c.sf, c.sf.tree.initializer_of(m))
					}
					stub_ty := c.create_stub_fn_type(stub_node)
					static_props << make_simple_prop(atom, nil_global_symbol_id, stub_ty,
						pack_prop_flags(is_opt, is_ro, mk == .method_declaration, true,
							is_priv, is_prot, false), d.file_id, m)
				}
			}
		}
		if deferred_static[di].len > 0 {
			if old_ip_s := c.in_progress_props[ctor_tid] {
				unsafe {
					old_ip_s.free()
				}
			}
			mut cur_ip_s := static_props.clone()
			for bp in base_static_props {
				mut has_bp := false
				for sp in cur_ip_s {
					if sp.name_atom == bp.name_atom {
						has_bp = true
						break
					}
				}
				if !has_bp {
					cur_ip_s << bp
				}
			}
			cur_ip_s << proto_prop
			c.in_progress_props[ctor_tid] = cur_ip_s
		}
		for m in members {
			mk := c.sf.kind(m)
			if mk != .constructor && binder.is_static(c.sf, m) {
				pname := c.sf.tree.name_of(m)
				ptxt := c.get_property_name_text(pname)
				if ptxt != '' {
					mut defer_init := false
					if mk == .method_declaration {
						if c.sf.tree.type_of(m) == mem.nil_node_id
							&& c.sf.tree.body_of(m) != mem.nil_node_id {
							defer_init = true
						}
					} else if mk == .property_declaration {
						if c.sf.tree.type_of(m) == mem.nil_node_id {
							pinit := binder.skip_parentheses(c.sf, c.sf.tree.initializer_of(m))
							if pinit != mem.nil_node_id
								&& c.sf.kind(pinit) in [.arrow_function, .function_expression] {
								defer_init = true
							}
						}
					}
					if defer_init {
						continue
					}
					atom := c.intern_atom(ptxt)
					if mk == .method_declaration && bodyless_static_methods.len > 0
						&& c.sf.tree.body_of(m) != mem.nil_node_id
						&& slice_has_atom_id(bodyless_static_methods, atom) {
						continue
					}
					mods := c.sf.tree.modifier_flags_of(m)
					is_priv := (mods & ast.mf_private) != 0
						|| binder.is_private_identifier_class_element_declaration(c.sf, m)
					is_prot := (mods & ast.mf_protected) != 0
					is_ro := (mods & ast.mf_readonly) != 0
					is_opt := c.is_optional_member(m)
					pty := if mk == .method_declaration {
						c.create_function_type_from_sig(c.get_signature_from_declaration(m))
					} else {
						c.get_type_of_property_or_accessor_decl(m)
					}
					c.upsert_property_info_mode(mut static_props, make_simple_prop(atom,
						nil_global_symbol_id, pty, pack_prop_flags(is_opt, is_ro,
							mk == .method_declaration, true, is_priv, is_prot, false),
						d.file_id, m), true)
					if old_ip_m := c.in_progress_props[ctor_tid] {
						unsafe {
							old_ip_m.free()
						}
					}
					mut cur_ip_m := static_props.clone()
					for bp in base_static_props {
						mut has_bp := false
						for sp in cur_ip_m {
							if sp.name_atom == bp.name_atom {
								has_bp = true
								break
							}
						}
						if !has_bp {
							cur_ip_m << bp
						}
					}
					cur_ip_m << proto_prop
					c.in_progress_props[ctor_tid] = cur_ip_m
				}
			}
		}
		c.restore_file(prev_sf, prev_bf, prev_idx)
	}
	for bp in base_static_props {
		mut exists := false
		for sp in static_props {
			if sp.name_atom == bp.name_atom {
				exists = true
				break
			}
		}
		if !exists {
			static_props << bp
		}
	}

	mut has_deferred_static := false
	for dm in deferred_static {
		if dm.len > 0 {
			has_deferred_static = true
			break
		}
	}
	if has_deferred_static {
		if old_ip0 := c.in_progress_props[ctor_tid] {
			unsafe {
				old_ip0.free()
			}
		}
		mut p2_props := static_props.clone()
		p2_props << proto_prop
		c.in_progress_props[ctor_tid] = p2_props

		// Pass 2b: resolve deferred unannotated static arrows/methods
		for di, dm in deferred_static {
			if dm.len == 0 {
				continue
			}
			d := sym.declarations[di]
			prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
			for m in dm {
				mk := c.sf.kind(m)
				pname := c.sf.tree.name_of(m)
				ptxt := c.get_property_name_text(pname)
				if ptxt != '' {
					mods := c.sf.tree.modifier_flags_of(m)
					is_priv := (mods & ast.mf_private) != 0
						|| binder.is_private_identifier_class_element_declaration(c.sf, m)
					is_prot := (mods & ast.mf_protected) != 0
					is_ro := (mods & ast.mf_readonly) != 0
					is_opt := c.is_optional_member(m)
					atom := c.intern_atom(ptxt)
					pty := if mk == .method_declaration {
						c.create_function_type_from_sig(c.get_signature_from_declaration(m))
					} else {
						c.get_type_of_property_or_accessor_decl(m)
					}
					dp_pi := make_simple_prop(atom, nil_global_symbol_id, pty,
						pack_prop_flags(is_opt, is_ro, mk == .method_declaration, true,
							is_priv, is_prot, false), d.file_id, m)
					mut replaced := false
					for si in 0 .. static_props.len {
						if static_props[si].name_atom == atom && static_props[si].decl_file() == d.file_id
							&& c.store.prop_decl_node(static_props[si]) == m {
							static_props[si] = dp_pi
							replaced = true
							break
						}
					}
					if !replaced {
						static_props << dp_pi
					}
					if old_ip := c.in_progress_props[ctor_tid] {
						unsafe {
							old_ip.free()
						}
					}
					mut cur_ip := static_props.clone()
					cur_ip << proto_prop
					c.in_progress_props[ctor_tid] = cur_ip
				}
			}
			c.restore_file(prev_sf, prev_bf, prev_idx)
		}
	}

	mut has_proto := false
	for sp in static_props {
		if sp.name_atom == proto_atom {
			has_proto = true
			break
		}
	}
	if !has_proto {
		static_props << proto_prop
	}

	if old_ip_end := c.in_progress_props[ctor_tid] {
		unsafe {
			old_ip_end.free()
		}
	}
	c.in_progress_props.delete(ctor_tid)
	c.in_progress_ctors.delete(ctor_tid)
	c.active_class_ctors.delete(u64(sym_id))
	c.store.publish_members(ctor_tid, static_props, []mem.SignatureId{}, ctor_sigs, []IndexInfo{})
	unsafe {
		base_static_props.free()
		base_ctor_types.free()
		static_props.free()
		ctor_sigs.free()
	}
	c.store.set_tp_var_bits(ctor_tid, 1)
	if did_ctor_reset {
		c.current_inst_count = prev_ctor_cnt
	}
	return ctor_tid
}

fn is_default_lib_source_file(sf &ast.SourceFileData) bool {
	if !sf.is_declaration_file {
		return false
	}
	return sf.file_name.starts_with('lib.') || sf.file_name.contains('/lib.')
		|| sf.file_name.contains('\\lib.')
}

@[noinline]
fn (mut c Checker) get_function_type_of_symbol(sym_id GlobalSymbolId) mem.TypeId {
	sym := c.env.get_symbol_compact(sym_id)
	decl_cnt := c.env.symbol_decl_count(sym_id)
	mut sigs := []mem.SignatureId{}
	mut tracked_unannotated := false
	mut has_non_lib := false
	mut has_lib := false
	if decl_cnt > 1 {
		for di in 0 .. decl_cnt {
			d := c.env.symbol_decl_at(sym_id, di) or { continue }
			sf_d := c.env.source_file(d.file_id)
			if !isnil(sf_d) && is_default_lib_source_file(sf_d) {
				has_lib = true
			} else {
				has_non_lib = true
			}
		}
	}
	passes := if has_non_lib && has_lib { 2 } else { 1 }
	for pass in 0 .. passes {
		for di in 0 .. decl_cnt {
			d := c.env.symbol_decl_at(sym_id, di) or { continue }
			if passes == 2 {
				sf_d := c.env.source_file(d.file_id)
				is_lib := !isnil(sf_d) && is_default_lib_source_file(sf_d)
				if (pass == 0 && is_lib) || (pass == 1 && !is_lib) {
					continue
				}
			}
			prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
			dk := c.sf.kind(d.node)
			if dk == .function_declaration || dk == .method_declaration || dk == .method_signature {
				// Include overloads (body == nil) or implementation if no overloads
				if c.sf.tree.body_of(d.node) == mem.nil_node_id || decl_cnt == 1 {
					if c.sf.tree.type_of(d.node) == mem.nil_node_id
						&& c.sf.tree.body_of(d.node) != mem.nil_node_id {
						name_node := c.sf.tree.name_of(d.node)
						if name_node != mem.nil_node_id {
							c.inferring_return_syms.set(u64(sym_id), name_node)
							tracked_unannotated = true
						}
					}
					sigs << c.get_signature_from_declaration(d.node)
				}
			}
			c.restore_file(prev_sf, prev_bf, prev_idx)
		}
	}
	if tracked_unannotated {
		c.inferring_return_syms.delete(u64(sym_id))
	}
	if sigs.len == 0 && decl_cnt > 0 {
		if d0 := c.env.symbol_decl_first(sym_id) {
			prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
			sigs << c.get_signature_from_declaration(d0.node)
			c.restore_file(prev_sf, prev_bf, prev_idx)
		}
	}
	mut expando_props := []PropertyInfo{}
	if sym.first_export != 0 {
		exp_eq_atom := c.export_eq_atom
		mut eid := sym.first_export
		for eid != 0 {
			edge := c.env.child_edges.get(eid)
			atom := edge.name_atom
			exp_gid := edge.target
			eid = edge.next
			if atom == exp_eq_atom {
				continue
			}
			exp_sym := c.env.get_symbol_compact(exp_gid)
			if (exp_sym.flags & (binder.sym_value | binder.sym_alias)) != 0 {
				pty := c.get_type_of_symbol(exp_gid)
				expando_props << new_property_info(atom, pty)
			}
		}
	}
	res_ft := c.create_anonymous_object_type(expando_props, sigs, []mem.SignatureId{},
		[]IndexInfo{}, of_anonymous)
	unsafe {
		sigs.free()
		expando_props.free()
	}
	return res_ft
}

@[noinline]
fn (mut c Checker) create_module_object_type(sym_id GlobalSymbolId) mem.TypeId {
	mut seen := mem.new_flat_map_u32(16)
	defer {
		seen.free()
	}
	mut props := []PropertyInfo{}
	defer {
		unsafe {
			props.free()
		}
	}
	c.collect_module_export_props(sym_id, mut props, mut seen, 0)
	// Also surface `export=` target properties if module uses CJS `export = x`
	exp_eq_atom := c.export_eq_atom
	if eq_gid := c.env.get_export(sym_id, exp_eq_atom) {
		eq_resolved := c.resolve_alias(eq_gid)
		if eq_resolved != nil_global_symbol_id && eq_resolved != sym_id {
			eq_ty := c.get_type_of_symbol(eq_resolved)
			if props.len == 0 {
				return eq_ty
			}
			anon_ty := c.create_anonymous_object_type(props, []mem.SignatureId{},
				[]mem.SignatureId{}, []IndexInfo{}, of_anonymous)
			return c.get_intersection_type_2(eq_ty, anon_ty)
		}
	}
	tid := c.store.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_anonymous | of_members_resolved
		kind:         .object
		symbol:       sym_id
	})
	c.store.publish_members(tid, props, []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{})
	return tid
}

fn (mut c Checker) collect_module_export_props(sym_id GlobalSymbolId, mut props []PropertyInfo, mut seen mem.FlatMapU32, depth int) {
	if sym_id == nil_global_symbol_id || depth > 6 || seen.contains(u32(sym_id)) {
		return
	}
	seen.set(u32(sym_id), 1)
	sym := c.env.get_symbol_compact(sym_id)
	exp_eq_atom := c.export_eq_atom
	mut eeid := sym.first_export
	for eeid != 0 {
		edge := c.env.child_edges.get(eeid)
		atom := edge.name_atom
		exp_gid := edge.target
		eeid = edge.next
		if atom == exp_eq_atom {
			continue
		}
		exp_flags := c.env.symbol_flags(exp_gid)
		if exp_flags & binder.sym_value != 0 || (exp_flags & binder.sym_alias) != 0 {
			ty := c.get_type_of_symbol(exp_gid)
			c.upsert_property_info(mut props, new_property_info(atom, ty))
		}
	}
	ns_cnt := c.env.symbol_decl_count(sym_id)
	for di in 0 .. ns_cnt {
		d := c.env.symbol_decl_at(sym_id, di) or { continue }
		sf := c.env.source_file(d.file_id)
		if isnil(sf) {
			continue
		}
		stmts := if sf.kind(d.node) == .source_file {
			sf.statement_nodes()
		} else if sf.kind(d.node) == .module_declaration {
			body := sf.tree.body_of(d.node)
			if body != mem.nil_node_id {
				sf.tree.list_slice(sf.tree.statements_of(body))
			} else {
				[]mem.NodeId{}
			}
		} else {
			[]mem.NodeId{}
		}
		for st in stmts {
			if sf.kind(st) == .export_declaration {
				ev := sf.tree.as_export_decl(st)
				if ev.export_clause == mem.nil_node_id && ev.module_specifier != mem.nil_node_id {
					re_spec := sf.tree.literal_text(ev.module_specifier)
					mut re_mod := nil_global_symbol_id
					if sf.kind(d.node) == .module_declaration && re_spec != ''
						&& !re_spec.starts_with('.') && !re_spec.starts_with('/') {
						re_mod = c.env.lookup_ambient_module(re_spec)
					}
					if re_mod == nil_global_symbol_id {
						re_fid := c.env.resolve_import_node(d.file_id, ev.module_specifier,
							re_spec)
						if re_fid != mem.nil_file_id {
							t_idx := c.env.file_index(re_fid)
							if t_idx >= 0 {
								re_mod = c.env.module_symbols[t_idx]
							}
						} else if re_spec != '' {
							re_mod = c.env.lookup_ambient_module(re_spec)
						}
					}
					if re_mod != nil_global_symbol_id {
						c.collect_module_export_props(re_mod, mut props, mut seen, depth + 1)
					}
				}
			}
		}
	}
}

// ============================================================================
// Type Node -> TypeId Resolution
// ============================================================================

fn (mut c Checker) sig_safe_for_shared_dts_depth(sig_id mem.SignatureId, depth int) bool {
	mut budget := 1024
	return c.sig_safe_for_shared_dts_budget(sig_id, depth, mut &budget)
}

fn (mut c Checker) sig_safe_for_shared_dts_budget(sig_id mem.SignatureId, depth int, mut budget &int) bool {
	if sig_id == mem.nil_signature_id || depth > 32 {
		return false
	}
	if (c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 {
		return true
	}
	unsafe {
		if *budget <= 0 {
			return false
		}
		(*budget)--
	}
	sig := c.store.get_sig(sig_id)
	if (sig.sig_bits & sig_bit_lazy_shell) != 0 {
		return false
	}
	for i in 0 .. sig.type_params_len {
		if !c.type_safe_for_shared_dts_budget(c.store.type_list_at(sig.type_params_start + i),
			depth + 1, mut budget) {
			return false
		}
	}
	if sig.this_param_type != mem.nil_type_id
		&& !c.type_safe_for_shared_dts_budget(sig.this_param_type, depth + 1, mut budget) {
		return false
	}
	for i in 0 .. sig.params_len {
		if !c.type_safe_for_shared_dts_budget(c.store.sig_param_at(sig.params_start + i).param_type,
			depth + 1, mut budget) {
			return false
		}
	}
	if sig.resolved_ret_type != mem.nil_type_id
		&& !c.type_safe_for_shared_dts_budget(sig.resolved_ret_type, depth + 1, mut budget) {
		return false
	}
	if sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig_id)
		if spred.target_type != mem.nil_type_id
			&& !c.type_safe_for_shared_dts_budget(spred.target_type, depth + 1, mut budget) {
			return false
		}
	}
	return true
}

fn (mut c Checker) type_safe_for_shared_dts_depth(ty mem.TypeId, depth int) bool {
	mut budget := 1024
	return c.type_safe_for_shared_dts_budget(ty, depth, mut &budget)
}

fn (mut c Checker) type_safe_for_shared_dts_budget(ty mem.TypeId, depth int, mut budget &int) bool {
	if ty == mem.nil_type_id || ty == c.store.error_type || ty == c.store.resolving_type
		|| depth > 32 {
		return false
	}
	if (c.store.get_tp_var_bits(ty) & 3) == 1 {
		return true
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	unsafe {
		if *budget <= 0 {
			return false
		}
		(*budget)--
	}
	if d.kind == .type_parameter {
		if (d.extra_u8 & 4) != 0 {
			return d.symbol == nil_global_symbol_id || (!isnil(c.shared_sym_types)
				&& c.shared_sym_types.load_slot(c.shared_sym_types.this_types, d.symbol) == u64(ty))
		}
		return d.symbol != nil_global_symbol_id && !isnil(c.shared_sym_types)
			&& !c.resolving_declared_symbols.contains(u64(d.symbol))
			&& c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, d.symbol) == u64(ty)
	}
	if d.kind == .interface {
		if d.symbol == nil_global_symbol_id || (d.object_flags & (of_alias_target | of_noinfer)) != 0 {
			return true
		}
		return !isnil(c.shared_sym_types)
			&& c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, d.symbol) == u64(ty)
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference
		|| d.kind == .template_literal {
		if d.kind == .type_reference && d.type0 != mem.nil_type_id
			&& !c.type_safe_for_shared_dts_budget(d.type0, depth + 1, mut budget) {
			return false
		}
		for i in 0 .. d.scalar1 {
			if !c.type_safe_for_shared_dts_budget(c.store.type_list_at(d.scalar0 + i),
				depth + 1, mut budget) {
				return false
			}
		}
		return true
	}
	if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if !c.type_safe_for_shared_dts_budget(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				depth + 1, mut budget) {
				return false
			}
		}
		return true
	}
	if d.kind == .conditional {
		return c.cond_branch_safe_for_shared_dts_budget(d, true, depth + 1, mut budget)
			&& c.cond_branch_safe_for_shared_dts_budget(d, false, depth + 1, mut budget)
			&& c.type_safe_for_shared_dts_budget(d.type0, depth + 1, mut budget)
			&& c.type_safe_for_shared_dts_budget(d.type1, depth + 1, mut budget)
	}
	if d.kind == .indexed_access || d.kind == .substitution {
		return c.type_safe_for_shared_dts_budget(d.type0, depth + 1, mut budget)
			&& c.type_safe_for_shared_dts_budget(d.type1, depth + 1, mut budget)
	}
	if d.kind == .index || d.kind == .string_mapping {
		return c.type_safe_for_shared_dts_budget(d.type0, depth + 1, mut budget)
	}
	if d.kind == .mapped {
		ex := c.store.type_extra_of(d)
		return c.type_safe_for_shared_dts_budget(d.type0, depth + 1, mut budget)
			&& c.type_safe_for_shared_dts_budget(d.type1, depth + 1, mut budget)
			&& c.type_safe_for_shared_dts_budget(ex.type2, depth + 1, mut budget)
			&& (ex.type3 == mem.nil_type_id
				|| c.type_safe_for_shared_dts_budget(ex.type3, depth + 1, mut budget))
	}
	if d.kind == .object {
		if (d.object_flags & of_single_signature_type) != 0 {
			return c.sig_safe_for_shared_dts_budget(mem.SignatureId(d.scalar0), depth + 1, mut budget)
		}
		if d.type1 != mem.nil_type_id && (d.object_flags & of_instantiated) == 0
			&& d.scalar1 > 0 {
			if d.scalar1 > 32 {
				return false
			}
			for ti in 0 .. d.scalar1 {
				if !c.type_safe_for_shared_dts_budget(c.store.type_list_at(d.scalar0 + ti),
					depth + 1, mut budget) {
					return false
				}
			}
		}
		if rm := c.store.get_members(ty) {
			if rm.props_len > 256 || rm.call_sigs_len > 32 || rm.ctor_sigs_len > 32
				|| rm.indices_len > 16 {
				return false
			}
			for pi in 0 .. rm.props_len {
				if !c.type_safe_for_shared_dts_budget(c.store.prop_at(rm.props_start + pi).prop_type,
					depth + 1, mut budget) {
					return false
				}
			}
			for ci in 0 .. rm.call_sigs_len {
				if !c.sig_safe_for_shared_dts_budget(c.store.sig_list_at(rm.call_sigs_start + ci),
					depth + 1, mut budget) {
					return false
				}
			}
			for ci in 0 .. rm.ctor_sigs_len {
				if !c.sig_safe_for_shared_dts_budget(c.store.sig_list_at(rm.ctor_sigs_start + ci),
					depth + 1, mut budget) {
					return false
				}
			}
			for ii in 0 .. rm.indices_len {
				idx_info := c.store.index_at(rm.indices_start + ii)
				if !c.type_safe_for_shared_dts_budget(idx_info.key_type, depth + 1, mut budget)
					|| !c.type_safe_for_shared_dts_budget(idx_info.value_type, depth + 1, mut budget) {
					return false
				}
			}
			return true
		}
	}
	return false
}

fn (mut c Checker) sig_matches_worker_for_shared_dts_depth(sig_id mem.SignatureId, depth int) bool {
	mut budget := 1024
	return c.sig_matches_worker_for_shared_dts_budget(sig_id, depth, mut &budget)
}

fn (mut c Checker) sig_matches_worker_for_shared_dts_budget(sig_id mem.SignatureId, depth int, mut budget &int) bool {
	if sig_id == mem.nil_signature_id || depth > 32 {
		return false
	}
	if (c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 {
		return true
	}
	unsafe {
		if *budget <= 0 {
			return false
		}
		(*budget)--
	}
	sig := c.store.get_sig(sig_id)
	if (sig.sig_bits & sig_bit_lazy_shell) != 0 {
		return false
	}
	for i in 0 .. sig.type_params_len {
		if !c.type_matches_worker_for_shared_dts_budget(c.store.type_list_at(sig.type_params_start + i),
			depth + 1, mut budget) {
			return false
		}
	}
	if sig.this_param_type != mem.nil_type_id
		&& !c.type_matches_worker_for_shared_dts_budget(sig.this_param_type, depth + 1,
			mut budget) {
		return false
	}
	for i in 0 .. sig.params_len {
		if !c.type_matches_worker_for_shared_dts_budget(c.store.sig_param_at(sig.params_start + i).param_type,
			depth + 1, mut budget) {
			return false
		}
	}
	if sig.resolved_ret_type != mem.nil_type_id
		&& !c.type_matches_worker_for_shared_dts_budget(sig.resolved_ret_type, depth + 1,
			mut budget) {
		return false
	}
	if sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig_id)
		if spred.target_type != mem.nil_type_id
			&& !c.type_matches_worker_for_shared_dts_budget(spred.target_type, depth + 1,
				mut budget) {
			return false
		}
	}
	return true
}

fn (mut c Checker) type_matches_worker_for_shared_dts_depth(ty mem.TypeId, depth int) bool {
	mut budget := 1024
	return c.type_matches_worker_for_shared_dts_budget(ty, depth, mut &budget)
}

fn (mut c Checker) type_matches_worker_for_shared_dts_budget(ty mem.TypeId, depth int, mut budget &int) bool {
	if ty == mem.nil_type_id || depth > 32 {
		return false
	}
	if (c.store.get_tp_var_bits(ty) & 3) == 1 {
		return true
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	unsafe {
		if *budget <= 0 {
			return false
		}
		(*budget)--
	}
	if d.kind == .type_parameter {
		if (d.extra_u8 & 4) != 0 {
			return d.symbol == nil_global_symbol_id || (!isnil(c.shared_sym_types)
				&& c.shared_sym_types.load_slot(c.shared_sym_types.this_types, d.symbol) == u64(ty))
		}
		if d.symbol == nil_global_symbol_id || c.resolving_declared_symbols.contains(u64(d.symbol)) {
			return false
		}
		if links := c.symbol_links.get(u64(d.symbol)) {
			if links.declared_type != mem.nil_type_id && links.declared_type != ty {
				return false
			}
		}
		return !isnil(c.shared_sym_types)
			&& c.shared_sym_types.load_slot(c.shared_sym_types.declared_types, d.symbol) == u64(ty)
	}
	if d.kind == .interface {
		return true
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference
		|| d.kind == .template_literal {
		if d.kind == .type_reference && d.type0 != mem.nil_type_id
			&& !c.type_matches_worker_for_shared_dts_budget(d.type0, depth + 1, mut budget) {
			return false
		}
		for i in 0 .. d.scalar1 {
			if !c.type_matches_worker_for_shared_dts_budget(c.store.type_list_at(d.scalar0 + i),
				depth + 1, mut budget) {
				return false
			}
		}
		return true
	}
	if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if !c.type_matches_worker_for_shared_dts_budget(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				depth + 1, mut budget) {
				return false
			}
		}
		return true
	}
	if d.kind == .conditional {
		return c.cond_branch_matches_worker_for_shared_dts_budget(d, true, depth + 1, mut budget)
			&& c.cond_branch_matches_worker_for_shared_dts_budget(d, false, depth + 1, mut budget)
			&& c.type_matches_worker_for_shared_dts_budget(d.type0, depth + 1, mut budget)
			&& c.type_matches_worker_for_shared_dts_budget(d.type1, depth + 1, mut budget)
	}
	if d.kind == .indexed_access || d.kind == .substitution {
		return c.type_matches_worker_for_shared_dts_budget(d.type0, depth + 1, mut budget)
			&& c.type_matches_worker_for_shared_dts_budget(d.type1, depth + 1, mut budget)
	}
	if d.kind == .index || d.kind == .string_mapping {
		return c.type_matches_worker_for_shared_dts_budget(d.type0, depth + 1, mut budget)
	}
	if d.kind == .mapped {
		ex := c.store.type_extra_of(d)
		return c.type_matches_worker_for_shared_dts_budget(d.type0, depth + 1, mut budget)
			&& c.type_matches_worker_for_shared_dts_budget(d.type1, depth + 1, mut budget)
			&& c.type_matches_worker_for_shared_dts_budget(ex.type2, depth + 1, mut budget)
			&& (ex.type3 == mem.nil_type_id
				|| c.type_matches_worker_for_shared_dts_budget(ex.type3, depth + 1, mut budget))
	}
	if d.kind == .object {
		if (d.object_flags & of_single_signature_type) != 0 {
			return c.sig_matches_worker_for_shared_dts_budget(mem.SignatureId(d.scalar0),
				depth + 1, mut budget)
		}
		if rm := c.store.get_members(ty) {
			if rm.props_len > 256 || rm.call_sigs_len > 32 || rm.ctor_sigs_len > 32
				|| rm.indices_len > 16 {
				return false
			}
			for pi in 0 .. rm.props_len {
				if !c.type_matches_worker_for_shared_dts_budget(c.store.prop_at(rm.props_start + pi).prop_type,
					depth + 1, mut budget) {
					return false
				}
			}
			for ci in 0 .. rm.call_sigs_len {
				if !c.sig_matches_worker_for_shared_dts_budget(c.store.sig_list_at(rm.call_sigs_start + ci),
					depth + 1, mut budget) {
					return false
				}
			}
			for ci in 0 .. rm.ctor_sigs_len {
				if !c.sig_matches_worker_for_shared_dts_budget(c.store.sig_list_at(rm.ctor_sigs_start + ci),
					depth + 1, mut budget) {
					return false
				}
			}
			for ii in 0 .. rm.indices_len {
				idx_info := c.store.index_at(rm.indices_start + ii)
				if !c.type_matches_worker_for_shared_dts_budget(idx_info.key_type, depth + 1,
					mut budget)
					|| !c.type_matches_worker_for_shared_dts_budget(idx_info.value_type,
						depth + 1, mut budget) {
					return false
				}
			}
			return true
		}
	}
	return false
}

pub fn (mut c Checker) get_type_from_type_node(node mem.NodeId) mem.TypeId {
	if node == mem.nil_node_id {
		return c.store.any_type
	}
	k := c.sf.kind(node)
	match k {
		.any_keyword, .intrinsic_keyword, .const_keyword {
			return c.store.any_type
		}
		.unknown_keyword {
			return c.store.unknown_type
		}
		.string_keyword {
			return c.store.string_type
		}
		.number_keyword {
			return c.store.number_type
		}
		.boolean_keyword {
			return c.store.boolean_type
		}
		.big_int_keyword {
			return c.store.big_int_type
		}
		.symbol_keyword {
			return c.store.es_symbol_type
		}
		.void_keyword {
			return c.store.void_type
		}
		.undefined_keyword {
			return c.store.undefined_type
		}
		.null_keyword {
			return c.store.null_type
		}
		.never_keyword {
			return c.store.never_type
		}
		.object_keyword {
			return c.store.non_primitive_type
		}
		else {}
	}
	kkey := node_key(c.sf.file_id, node)
	if cached := c.fast_node_types.get(kkey) {
		return cached
	}
	can_share_dts := c.store.shared && c.sf.is_declaration_file
		&& !isnil(c.store.shared_dts_node_types)
		&& k !in [.literal_type, .infer_type, .this_type, .type_predicate]
	dts_key := if can_share_dts { (u64(c.sf.file_id) << 32) | u64(node) } else { u64(0) }
	dts_h := if can_share_dts { fast_pair_hash(dts_key) } else { u64(0) }
	mut dts_slot := 0
	mut had_dts_hit := false
	if can_share_dts {
		if dts_cached := c.store.shared_dts_node_types.get_with_hash_or_slot(dts_key,
			dts_h, mut &dts_slot) {
			had_dts_hit = true
			if (c.store.get_tp_var_bits(dts_cached) & 3) == 1
				|| c.type_matches_worker_for_shared_dts_depth(dts_cached, 0) {
				c.fast_node_types.set(kkey, dts_cached)
				return dts_cached
			}
		}
	}
	if c.resolving_type_nodes.contains(kkey) {
		c.def_cycle_seq++
		c.rules.note_def_cycle_at(c.rules.cycle_scope_depth(cycle_tag_rtn, kkey))
		c.note_non_rel_cycle()
		return c.store.any_type
	}
	n_dseq0 := c.def_cycle_seq
	n_cseq0 := c.rules.cycle_seq
	n_lim0 := c.rules.limit_seq
	c.resolving_type_nodes.set(kkey, 1)
	rtn_pushed := c.rules.push_cycle_frame(cycle_tag_rtn, kkey, 0)
	ty := c.get_type_from_type_node_worker(node)
	c.rules.pop_cycle_frame(rtn_pushed, cycle_tag_rtn, kkey)
	c.resolving_type_nodes.delete(kkey)
	n_cycle_tainted := c.def_cycle_seq != n_dseq0
		&& (c.resolving_declared_symbols.count() > 0 || c.resolving_members.count() > 0
			|| c.resolving_type_nodes.count() > 0 || ty == c.store.any_type)
	mut final_ty := ty
	if c.rules.limit_seq == n_lim0 && !n_cycle_tainted && ty != c.store.resolving_type
		&& ty != mem.nil_type_id {
		if can_share_dts && !had_dts_hit && c.def_cycle_seq == n_dseq0
			&& c.rules.cycle_seq == n_cseq0
			&& c.store.kind(ty) !in [.intrinsic, .literal, .unique_es_symbol, .type_parameter] {
			if c.type_safe_for_shared_dts_depth(ty, 0) {
				final_ty = mem.TypeId(c.store.shared_dts_node_types.insert_or_get_from_slot(dts_key,
					dts_h, u32(ty), dts_slot))
			}
		}
		c.fast_node_types.set(kkey, final_ty)
	}
	return final_ty
}

@[noinline]
fn (mut c Checker) get_type_from_type_node_worker(node mem.NodeId) mem.TypeId {
	k := c.sf.kind(node)
	match k {
		.any_keyword {
			return c.store.any_type
		}
		.unknown_keyword {
			return c.store.unknown_type
		}
		.string_keyword {
			return c.store.string_type
		}
		.number_keyword {
			return c.store.number_type
		}
		.boolean_keyword {
			return c.store.boolean_type
		}
		.big_int_keyword {
			return c.store.big_int_type
		}
		.symbol_keyword {
			return c.store.es_symbol_type
		}
		.void_keyword {
			return c.store.void_type
		}
		.undefined_keyword {
			return c.store.undefined_type
		}
		.null_keyword {
			return c.store.null_type
		}
		.never_keyword {
			return c.store.never_type
		}
		.object_keyword {
			return c.store.non_primitive_type
		}
		.intrinsic_keyword {
			return c.store.any_type
		}
		.parenthesized_type {
			return c.get_type_from_type_node(c.sf.tree.type_of(node))
		}
		.optional_type {
			inner := c.get_type_from_type_node(c.sf.tree.type_of(node))
			return c.get_optional_type(inner, true)
		}
		.rest_type {
			return c.get_type_from_type_node(c.sf.tree.type_of(node))
		}
		.literal_type {
			lit := c.sf.tree.get_node_field_row(node, &ast.slot_literal)
			if lit == mem.nil_node_id {
				return c.store.any_type
			}
			return c.get_type_from_literal_node(lit, false)
		}
		.array_type {
			elem := c.get_type_from_type_node(c.sf.tree.get_node_field_row(node, &ast.slot_element_type))
			return c.create_array_type(elem, false)
		}
		.tuple_type {
			return c.get_type_from_tuple_type_node(node)
		}
		.union_type {
			return c.get_type_from_union_or_isect_node(node, false)
		}
		.intersection_type {
			return c.get_type_from_union_or_isect_node(node, true)
		}
		.type_reference {
			return c.get_type_from_type_reference(node)
		}
		.type_literal {
			return c.get_type_from_type_literal(node)
		}
		.function_type, .constructor_type {
			sig := c.get_signature_from_declaration(node)
			return if k == .constructor_type {
				mut s_arr := [1]mem.SignatureId{}
				s_arr[0] = sig
				c.create_anonymous_object_type(empty_view[PropertyInfo](),
					empty_view[mem.SignatureId](), ptr_view(unsafe { &s_arr[0] }, 1),
					empty_view[IndexInfo](), of_anonymous)
			} else {
				c.create_function_type_from_sig(sig)
			}
		}
		.type_query {
			return c.get_type_from_type_query_node(node)
		}
		.type_operator {
			return c.get_type_from_type_operator_node(node)
		}
		.indexed_access_type {
			obj_ty := c.get_type_from_type_node(c.sf.tree.get_node_field_row(node, &ast.slot_object_type))
			idx_ty := c.get_type_from_type_node(c.sf.tree.get_node_field_row(node, &ast.slot_index_type))
			return c.get_indexed_access_type(obj_ty, idx_ty, acc_none)
		}
		.conditional_type {
			check_t := c.get_type_from_type_node(c.sf.tree.get_node_field_row(node, &ast.slot_check_type))
			extends_t := c.get_type_from_type_node(c.sf.tree.get_node_field_row(node, &ast.slot_extends_type))
			true_t := c.get_type_from_type_node(c.sf.tree.get_node_field_row(node, &ast.slot_true_type))
			false_t := c.get_type_from_type_node(c.sf.tree.get_node_field_row(node, &ast.slot_false_type))
			return c.get_conditional_type(check_t, extends_t, true_t, false_t)
		}
		.infer_type {
			tp := c.sf.tree.get_node_field_row(node, &ast.slot_type_parameter)
			sym_id := c.get_resolved_symbol(tp)
			if sym_id != nil_global_symbol_id {
				return c.get_declared_type_of_symbol(sym_id)
			}
			return c.store.unknown_type
		}
		.mapped_type {
			return c.get_type_from_mapped_type_node(node)
		}
		.template_literal_type {
			return c.get_type_from_template_literal_type_node(node)
		}
		.this_type {
			return c.get_type_from_this_type_node(node)
		}
		.type_predicate {
			if c.sf.tree.get_node_field_row(node, &ast.slot_asserts_modifier) != mem.nil_node_id {
				return c.store.void_type
			}
			return c.store.boolean_type
		}
		.import_type {
			return c.get_type_from_import_type_node(node)
		}
		.const_keyword, .jsdoc_all_type {
			return c.store.any_type
		}
		.jsdoc_optional_type {
			inner := c.get_type_from_type_node(c.sf.tree.type_of(node))
			return c.get_optional_type(inner, true)
		}
		.jsdoc_nullable_type {
			inner_node := c.sf.tree.type_of(node)
			if inner_node == mem.nil_node_id {
				return c.store.any_type
			}
			inner := c.get_type_from_type_node(inner_node)
			return if c.strict_null_checks() {
				c.get_union_type_2(inner, c.store.null_type)
			} else {
				inner
			}
		}
		.jsdoc_non_nullable_type {
			return c.get_type_from_type_node(c.sf.tree.type_of(node))
		}
		.jsdoc_variadic_type {
			return c.create_array_type(c.get_type_from_type_node(c.sf.tree.type_of(node)), false)
		}
		else {
			return c.store.any_type
		}
	}
}

@[noinline]
fn (mut c Checker) get_type_from_union_or_isect_node(node mem.NodeId, is_isect bool) mem.TypeId {
	tnodes := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_types))
	if tnodes.len <= 8 {
		mut s_types := [8]mem.TypeId{}
		for i, tn in tnodes {
			s_types[i] = c.get_type_from_type_node(tn)
		}
		sv := ptr_view(unsafe { &s_types[0] }, tnodes.len)
		return if is_isect { c.get_intersection_type(sv) } else { c.get_union_type(sv) }
	}
	mut types := []mem.TypeId{cap: tnodes.len}
	for tn in tnodes {
		types << c.get_type_from_type_node(tn)
	}
	res := if is_isect { c.get_intersection_type(types) } else { c.get_union_type(types) }
	unsafe {
		types.free()
	}
	return res
}

@[noinline]
fn (mut c Checker) check_type_query_uninstantiated_namespace(expr_name mem.NodeId) bool {
	if c.sf.kind(expr_name) == .qualified_name {
		left := c.sf.tree.get_node_field_row(expr_name, &ast.slot_left)
		if c.check_type_query_uninstantiated_namespace(left) {
			return true
		}
	}
	sym := c.get_resolved_symbol(expr_name)
	if sym == nil_global_symbol_id {
		return false
	}
	resolved := c.resolve_alias(sym)
	if resolved == nil_global_symbol_id {
		return false
	}
	rflags := c.env.symbol_flags(resolved)
	if (rflags & binder.sym_namespace_module) != 0 && (rflags & binder.sym_value) == 0 {
		err_node := if c.sf.kind(expr_name) == .qualified_name {
			c.sf.tree.get_node_field_row(expr_name, &ast.slot_right)
		} else {
			expr_name
		}
		name_txt := binder.declaration_name_to_string(c.sf, err_node)
		c.error_at_node(err_node, 2708, name_txt)
		return true
	}
	return false
}

@[noinline]
fn (mut c Checker) get_type_from_type_query_node(node mem.NodeId) mem.TypeId {
	expr_name := c.sf.tree.get_node_field_row(node, &ast.slot_expr_name)
	ta_nodes := c.sf.tree.list_slice(c.sf.tree.type_arguments_of(node))
	mut s_targs := [8]mem.TypeId{}
	mut h_targs := []mem.TypeId{}
	if ta_nodes.len <= 8 {
		for i, ta in ta_nodes {
			s_targs[i] = c.get_type_from_type_node(ta)
		}
	} else {
		h_targs = []mem.TypeId{cap: ta_nodes.len}
		for ta in ta_nodes {
			h_targs << c.get_type_from_type_node(ta)
		}
	}
	if c.check_type_query_uninstantiated_namespace(expr_name) {
		if ta_nodes.len > 8 {
			unsafe {
				h_targs.free()
			}
		}
		return c.store.error_type
	}
	sym_id := c.get_resolved_symbol(expr_name)
	mut base_ty := mem.nil_type_id
	if sym_id == nil_global_symbol_id {
		if c.sf.kind(expr_name) == .qualified_name {
			if pt := c.resolve_type_query_property(expr_name) {
				base_ty = pt
			}
		} else if c.sf.kind(expr_name) == .identifier
			&& c.sf.tree.identifier_text(expr_name) == 'undefined' {
			base_ty = if c.strict_null_checks() {
				c.store.undefined_type
			} else {
				c.store.any_type
			}
		}
		if base_ty == mem.nil_type_id {
			name_txt := binder.declaration_name_to_string(c.sf, expr_name)
			c.error_at_node(expr_name, 2304, name_txt)
			if ta_nodes.len > 8 {
				unsafe {
					h_targs.free()
				}
			}
			return c.store.error_type
		}
	} else {
		base_ty = c.get_type_of_symbol(sym_id)
	}
	if !c.strict_null_checks() && base_ty == c.store.undefined_type {
		base_ty = c.store.any_type
	}
	if ta_nodes.len > 0 {
		tv := if ta_nodes.len <= 8 {
			ptr_view(unsafe { &s_targs[0] }, ta_nodes.len)
		} else {
			h_targs
		}
		res_tq := c.instantiate_type_query(base_ty, tv)
		if ta_nodes.len > 8 {
			unsafe {
				h_targs.free()
			}
		}
		return res_tq
	}
	return base_ty
}

@[noinline]
fn (mut c Checker) get_type_from_type_operator_node(node mem.NodeId) mem.TypeId {
	op := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(node, &ast.slot_operator))) }
	inner := c.get_type_from_type_node(c.sf.tree.type_of(node))
	if op == .key_of_keyword {
		return c.get_index_type(inner, idx_none)
	}
	if op == .readonly_keyword {
		d := c.store.get(inner)
		if d.kind == .tuple {
			elems := c.store.tuple_elem_slice(d.scalar0, d.scalar1)
			return c.store.create_tuple_type(elems, true, mem.nil_type_id)
		}
		if c.is_array_type(inner) {
			return c.create_array_type(c.get_element_type_of_array_type(inner), true)
		}
		return inner
	}
	if op == .unique_keyword {
		mut usym := nil_global_symbol_id
		par := c.sf.tree.parent(node)
		if par != mem.nil_node_id
			&& c.sf.kind(par) in [.variable_declaration, .property_declaration, .property_signature] {
			vname := c.sf.tree.name_of(par)
			if vname != mem.nil_node_id && !binder.is_binding_pattern(c.sf, vname) {
				usym = c.get_resolved_symbol(vname)
			}
		}
		return c.store.alloc_raw_type(TypeData{
			flags:   tf_unique_es_symbol
			kind:    .unique_es_symbol
			symbol:  usym
			scalar0: u32(node)
		})
	}
	return inner
}

@[noinline]
fn (mut c Checker) get_type_from_this_type_node(node mem.NodeId) mem.TypeId {
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		ck := c.sf.kind(cur)
		if ck == .class_declaration || ck == .class_expression
			|| ck == .interface_declaration {
			csym := c.get_resolved_symbol(cur)
			if csym != nil_global_symbol_id {
				decl_ty := c.get_declared_type_of_symbol(csym)
				return c.get_or_alloc_this_type(decl_ty)
			}
			break
		}
		cur = c.sf.tree.parent(cur)
	}
	return c.store.any_type
}

@[noinline]
fn (mut c Checker) get_type_from_import_type_node(node mem.NodeId) mem.TypeId {
	arg := c.sf.tree.get_node_field_row(node, &ast.slot_argument)
	if arg != mem.nil_node_id && c.sf.kind(arg) == .literal_type {
		lit := c.sf.tree.get_node_field_row(arg, &ast.slot_literal)
		spec := strip_quotes(c.sf.tree.literal_text(lit))
		target_fid := c.env.resolve_import_node(c.sf.file_id, lit, spec)
		if target_fid != mem.nil_file_id {
			qual := c.sf.tree.get_node_field_row(node, &ast.slot_qualifier)
			if qual != mem.nil_node_id {
				qname := c.sf.tree.text_of(qual)
				exp := c.lookup_module_export(target_fid, spec, qname)
				if exp != nil_global_symbol_id {
					return c.get_declared_type_of_symbol(exp)
				}
			}
			t_idx := c.env.file_index(target_fid)
			if t_idx >= 0 && c.env.module_symbols[t_idx] != nil_global_symbol_id {
				return c.get_type_of_symbol(c.env.module_symbols[t_idx])
			}
		} else if spec != '' && c.env.lookup_ambient_module(spec) == nil_global_symbol_id {
			c.error_at_node(lit, 2307, spec)
		}
	}
	return c.store.any_type
}

fn (mut c Checker) get_type_from_literal_node(lit mem.NodeId, fresh bool) mem.TypeId {
	lk := c.sf.kind(lit)
	match lk {
		.string_literal, .no_substitution_template_literal {
			return c.store.get_string_literal_type(c.sf.tree.literal_text(lit), fresh)
		}
		.numeric_literal {
			return c.store.get_number_literal_type(scanner.js_number_from_string(c.sf.tree.literal_text(lit)),
				fresh)
		}
		.big_int_literal {
			return c.store.get_big_int_literal_type(scanner.parse_valid_big_int(c.sf.tree.literal_text(lit)),
				fresh)
		}
		.true_keyword {
			return if fresh { c.store.true_type } else { c.store.regular_true_type }
		}
		.false_keyword {
			return if fresh { c.store.false_type } else { c.store.regular_false_type }
		}
		.null_keyword {
			return c.store.null_type
		}
		.prefix_unary_expression {
			op := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(lit, &ast.slot_operator))) }
			operand := c.sf.tree.get_node_field_row(lit, &ast.slot_operand)
			if op == .minus_token && c.sf.kind(operand) == .numeric_literal {
				v := -scanner.js_number_from_string(c.sf.tree.literal_text(operand))
				return c.store.get_number_literal_type(v, fresh)
			}
			if op == .plus_token && c.sf.kind(operand) == .numeric_literal {
				v := scanner.js_number_from_string(c.sf.tree.literal_text(operand))
				return c.store.get_number_literal_type(v, fresh)
			}
			return c.store.number_type
		}
		.const_keyword {
			return c.store.any_type
		}
		else {
			return c.store.any_type
		}
	}
}

@[noinline]
fn (mut c Checker) get_type_from_tuple_type_node(node mem.NodeId) mem.TypeId {
	el_nodes := c.sf.tree.list_slice(c.sf.tree.elements_of(node))
	mut elems := []TupleElementInfo{cap: el_nodes.len}
	for el in el_nodes {
		ek := c.sf.kind(el)
		if ek == .named_tuple_member {
			name_id := c.sf.tree.name_of(el)
			atom := c.intern_atom(c.sf.tree.text_of(name_id))
			is_opt := c.sf.tree.get_node_field_row(el, &ast.slot_question_token) != mem.nil_node_id
			is_rest := c.sf.tree.get_node_field_row(el, &ast.slot_dot_dot_dot_token) != mem.nil_node_id
			ty := c.get_type_from_type_node(c.sf.tree.type_of(el))
			mut ef := if is_rest {
				elem_rest
			} else if is_opt {
				elem_optional
			} else {
				elem_required
			}
			if is_rest && c.is_array_type(ty) {
				ef = elem_rest
			} else if is_rest {
				ef = elem_variadic
			}
			elems << TupleElementInfo{
				flags:        ef
				element_type: ty
				labeled_name: atom
				is_optional:  is_opt
				is_rest:      is_rest
			}
		} else if ek == .optional_type {
			ty := c.get_type_from_type_node(c.sf.tree.type_of(el))
			elems << TupleElementInfo{
				flags:        elem_optional
				element_type: if c.strict_null_checks() {
					c.get_optional_type(ty, true)
				} else {
					ty
				}
				is_optional:  true
			}
		} else if ek == .rest_type {
			ty := c.get_type_from_type_node(c.sf.tree.type_of(el))
			if c.store.kind(ty) == .tuple {
				td_sub := c.store.get(ty)
				for si in 0 .. td_sub.scalar1 {
					elems << c.store.tuple_elem_at(td_sub.scalar0 + si)
				}
			} else {
				is_arr := c.is_array_type(ty)
				elem_t := if is_arr {
					c.get_element_type_of_array_type(ty)
				} else {
					ty
				}
				elems << TupleElementInfo{
					flags:        if is_arr { elem_rest } else { elem_variadic }
					element_type: elem_t
					is_rest:      true
				}
			}
		} else {
			ty := c.get_type_from_type_node(el)
			elems << TupleElementInfo{
				flags:        elem_required
				element_type: ty
			}
		}
	}
	res_tup := c.store.create_tuple_type(elems, false, mem.nil_type_id)
	unsafe {
		elems.free()
	}
	return res_tup
}

@[noinline]
fn (mut c Checker) get_type_from_type_reference(node mem.NodeId) mem.TypeId {
	tr := c.sf.tree.as_type_reference(node)
	tname := tr.type_name
	ta_nodes := c.sf.tree.list_slice(tr.type_arguments)
	if ta_nodes.len <= 8 {
		mut s_targs := [8]mem.TypeId{}
		for i, ta in ta_nodes {
			s_targs[i] = c.get_type_from_type_node(ta)
		}
		targs := if ta_nodes.len == 0 {
			empty_view[mem.TypeId]()
		} else {
			ptr_view(unsafe { &s_targs[0] }, ta_nodes.len)
		}
		return c.get_type_from_type_reference_with_args(node, tname, targs)
	}
	mut h_targs := []mem.TypeId{cap: ta_nodes.len}
	for ta in ta_nodes {
		h_targs << c.get_type_from_type_node(ta)
	}
	res := c.get_type_from_type_reference_with_args(node, tname, h_targs)
	unsafe {
		h_targs.free()
	}
	return res
}

@[noinline]
fn (mut c Checker) collect_merged_decl_tp_defaults(resolved_sym GlobalSymbolId, tp_list []mem.TypeId) []mem.TypeId {
	mut defs := []mem.TypeId{len: tp_list.len}
	mut missing := 0
	for ti, tp in tp_list {
		dt := c.store.get(tp).type1
		defs[ti] = dt
		if dt == mem.nil_type_id {
			missing++
		}
	}
	if missing == 0 {
		return defs
	}
	decl_cnt := c.env.symbol_decl_count(resolved_sym)
	for di in 0 .. decl_cnt {
		dm := c.env.symbol_decl_at(resolved_sym, di) or { continue }
		dsf := c.env.source_file(dm.file_id)
		if !isnil(dsf)
			&& dsf.kind(dm.node) !in [.interface_declaration, .class_declaration,
				.type_alias_declaration, .js_type_alias_declaration, .jsdoc_typedef_tag] {
			continue
		}
		d_tps := c.get_type_parameters_of_declaration_in_file(dm.file_id, dm.node)
		for ti := 0; ti < tp_list.len && ti < d_tps.len; ti++ {
			if defs[ti] == mem.nil_type_id {
				def_ty := c.store.get(d_tps[ti]).type1
				if def_ty != mem.nil_type_id {
					defs[ti] = def_ty
					missing--
				}
			}
		}
		if missing == 0 {
			break
		}
	}
	return defs
}

fn (mut c Checker) is_unresolved_external_module_alias(sym_id GlobalSymbolId) bool {
	if sym_id == nil_global_symbol_id {
		return false
	}
	if (c.env.symbol_flags(sym_id) & binder.sym_alias) == 0 {
		return false
	}
	if c.resolve_alias(sym_id) != sym_id {
		return false
	}
	decl := c.env.symbol_decl_first(sym_id) or { return false }
	dsf := c.env.source_file(decl.file_id)
	if isnil(dsf) {
		return false
	}
	dk := dsf.kind(decl.node)
	mut mod_spec := mem.nil_node_id
	if dk == .namespace_import || dk == .import_clause {
		parent := if dk == .namespace_import {
			dsf.tree.parent(dsf.tree.parent(decl.node))
		} else {
			dsf.tree.parent(decl.node)
		}
		mod_spec = dsf.tree.get_node_field_row(parent, &ast.slot_module_specifier)
	} else if dk == .import_specifier {
		parent := dsf.tree.parent(dsf.tree.parent(dsf.tree.parent(decl.node)))
		mod_spec = dsf.tree.get_node_field_row(parent, &ast.slot_module_specifier)
	} else if dk == .import_equals_declaration {
		mref := dsf.tree.get_node_field_row(decl.node, &ast.slot_module_reference)
		if dsf.kind(mref) == .external_module_reference {
			mod_spec = dsf.tree.expression_of(mref)
		}
	}
	if mod_spec == mem.nil_node_id {
		return false
	}
	spec_txt := dsf.tree.literal_text(mod_spec)
	if c.env.resolve_import_node(decl.file_id, mod_spec, spec_txt) != mem.nil_file_id {
		return false
	}
	if spec_txt != '' && c.env.lookup_ambient_module(spec_txt) != nil_global_symbol_id {
		return false
	}
	return true
}

fn (c &Checker) is_class_type_param_in_static_member(tname mem.NodeId, name string) bool {
	if name == '' {
		return false
	}
	mut prev := tname
	mut cur := c.sf.tree.parent(tname)
	for cur != mem.nil_node_id {
		ck := c.sf.kind(cur)
		if ck == .class_declaration || ck == .class_expression {
			if binder.is_static(c.sf, prev)
				|| c.sf.kind(prev) == .class_static_block_declaration {
				tp_nodes := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cur,
					&ast.slot_type_parameters))
				for tpn in tp_nodes {
					if c.sf.tree.text_of(c.sf.tree.name_of(tpn)) == name {
						return true
					}
				}
			}
		}
		prev = cur
		cur = c.sf.tree.parent(cur)
	}
	return false
}

fn (mut c Checker) report_unresolved_qualified_type_name_error(tname mem.NodeId) mem.TypeId {
	left := c.sf.tree.get_node_field_row(tname, &ast.slot_left)
	right := c.sf.tree.get_node_field_row(tname, &ast.slot_right)
	lsym := c.get_resolved_symbol_with_meaning(left, binder.sym_namespace | binder.sym_alias,
		binder.sym_namespace | binder.sym_alias)
	if lsym != nil_global_symbol_id {
		if c.is_unresolved_external_module_alias(lsym) {
			return c.store.error_type
		}
		ns_name := if (c.env.symbol_flags(lsym) & binder.sym_alias) != 0 {
			c.format_symbol_display_name(lsym)
		} else {
			binder.declaration_name_to_string(c.sf, left)
		}
		right_name := binder.declaration_name_to_string(c.sf, right)
		c.error_at_node(right, 2694, ns_name, right_name)
		return c.store.error_type
	}
	if c.sf.kind(left) == .qualified_name {
		return c.report_unresolved_qualified_type_name_error(left)
	}
	left_name := binder.declaration_name_to_string(c.sf, left)
	c.error_at_node(left, 2503, left_name)
	return c.store.error_type
}

@[noinline]
fn (mut c Checker) report_unresolved_type_name_error(tname mem.NodeId) mem.TypeId {
	if c.sf.kind(tname) == .qualified_name {
		return c.report_unresolved_qualified_type_name_error(tname)
	}
	name_txt := binder.declaration_name_to_string(c.sf, tname)
	if c.is_class_type_param_in_static_member(tname, name_txt) {
		c.error_at_node(tname, 2302)
		return c.store.error_type
	}
	if c.sf.kind(tname) == .identifier {
		atom := c.sf.tree.identifier_atom(tname)
		if atom != mem.empty_atom_id
			&& c.resolve_name_atom(tname, atom, binder.sym_module) != nil_global_symbol_id {
			c.error_at_node(tname, 2709, name_txt)
			return c.store.error_type
		}
	}
	req_lib := known_lib_for_global_identifier(name_txt)
	if req_lib != '' {
		c.error_at_node(tname, 2583, name_txt, req_lib)
	} else {
		c.error_at_node(tname, 2304, name_txt)
	}
	return c.store.error_type
}

@[noinline]
fn (mut c Checker) fill_type_ref_default_args_slow(resolved_sym GlobalSymbolId, sym &CompactGlobalSymbol, target mem.TypeId, tp_list []mem.TypeId, targs []mem.TypeId) mem.TypeId {
	// Resolve merged declaration defaults (e.g. lib.es5.d.ts Uint8Array<T = ArrayBufferLike>)
	// without mutating already-published type parameter bounds.
	if sym.decl_len > 1 && tp_list.any(c.store.get(it).type1 == mem.nil_type_id) {
		defs := c.collect_merged_decl_tp_defaults(resolved_sym, tp_list)
		has_all := defs.all(it != mem.nil_type_id)
		if targs.len > 0 || has_all {
			eff_args := c.fill_default_type_arguments_with_defs(tp_list, defs, targs)
			unsafe {
				defs.free()
			}
			res_tr := c.create_type_reference_fast(target, eff_args)
			if eff_args.data != targs.data {
				unsafe {
					eff_args.free()
				}
			}
			return res_tr
		}
		unsafe {
			defs.free()
		}
		return mem.nil_type_id
	}
	if targs.len > 0 || tp_list.all(c.store.get(it).type1 != mem.nil_type_id) {
		eff_args := c.fill_default_type_arguments(tp_list, targs)
		res_tr := c.create_type_reference_fast(target, eff_args)
		if eff_args.data != targs.data {
			unsafe {
				eff_args.free()
			}
		}
		return res_tr
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_type_from_type_reference_with_args(node mem.NodeId, tname mem.NodeId, targs []mem.TypeId) mem.TypeId {
	sym_id := c.get_resolved_type_symbol(tname, binder.sym_type | binder.sym_alias)
	if sym_id == nil_global_symbol_id {
		return c.report_unresolved_type_name_error(tname)
	}
	resolved_sym := c.resolve_alias(sym_id)
	sym := c.env.get_symbol_compact(resolved_sym)

	// Built-in utility type evaluation (either builtin symbol or matching lib utility type)
	if sym.name_atom == c.no_infer_atom && targs.len >= 1 && c.type_contains_type_parameter(targs[0]) {
		// Keep NoInfer<T> wrapper intact (preserving symbol on target) until inference resolves T
		target := c.get_or_alloc_noinfer_target(resolved_sym)
		mut one := [1]mem.TypeId{}
		one[0] = targs[0]
		return c.create_type_reference_fast(target, ptr_view(unsafe { &one[0] }, 1))
	}
	if (sym.is_builtin || (sym.flags & binder.sym_type_alias) != 0)
		&& c.store.may_be_builtin_utility(sym.name_atom) {
		uname := c.atom_text(sym.name_atom)
		if eval := c.try_evaluate_builtin_utility_type(uname, targs) {
			if uname in ['Record', 'Pick', 'Omit', 'Partial', 'Required', 'Readonly']
				&& targs.len > 0
				&& (c.env.symbol_flags(resolved_sym) & binder.sym_type_alias) != 0 {
				return c.wrap_object_type_with_alias(eval, resolved_sym, targs, false)
			}
			return eval
		}
	}

	// Generic type alias instantiation
	if !sym.is_builtin && (sym.flags & binder.sym_type_alias) != 0 {
		if targs.len == 0 && c.resolving_declared_symbols.contains(u64(resolved_sym)) {
			if c.is_nested_structural_type_ref(node) {
				c.note_non_rel_cycle()
				return c.get_or_alloc_alias_target(resolved_sym)
			}
		}
		return c.instantiate_generic_type_alias(resolved_sym, targs)
	}

	target := c.get_declared_type_of_symbol(resolved_sym)
	tp_list := c.get_type_parameters_of_type(target)
	if tp_list.len > 0 && targs.len < tp_list.len {
		filled := c.fill_type_ref_default_args_slow(resolved_sym, sym, target, tp_list,
			targs)
		if filled != mem.nil_type_id {
			return filled
		}
	}
	if targs.len == 0 {
		return target
	}
	return c.create_type_reference_fast(target, targs)
}

fn (c &Checker) is_nested_structural_type_ref(node mem.NodeId) bool {
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k in [.array_type, .tuple_type, .type_literal, .function_type, .constructor_type,
			.property_signature, .method_signature, .index_signature, .call_signature,
			.construct_signature, .mapped_type, .parameter, .interface_declaration, .class_declaration] {
			return true
		}
		if k == .type_reference {
			return true
		}
		if k == .type_alias_declaration || k == .js_type_alias_declaration
			|| k == .jsdoc_typedef_tag || k == .source_file {
			return false
		}
		cur = c.sf.tree.parent(cur)
	}
	return false
}

@[noinline]
fn (mut c Checker) instantiate_generic_type_alias(resolved_sym GlobalSymbolId, targs []mem.TypeId) mem.TypeId {
	decl_cnt := c.env.symbol_decl_count(resolved_sym)
	mut d0 := SymbolDecl{}
	mut has_d0 := false
	for di in 0 .. decl_cnt {
		dm := c.env.symbol_decl_at(resolved_sym, di) or { continue }
		dsf := c.env.source_file(dm.file_id)
		if !isnil(dsf) && is_type_alias_like_kind(dsf.kind(dm.node)) {
			d0 = dm
			has_d0 = true
			break
		}
	}
	if !has_d0 && decl_cnt > 0 {
		if first_d := c.env.symbol_decl_first(resolved_sym) {
			d0 = first_d
			has_d0 = true
		}
	}
	if has_d0 {
		tp_list := c.get_type_parameters_of_declaration_in_file(d0.file_id, d0.node)
		if tp_list.len > 0 {
			mut eff_buf := [16]mem.TypeId{}
			eff_args := c.fill_default_type_arguments_into(tp_list, targs, unsafe { &eff_buf[0] },
				16)
			eff_heap := eff_args.data != targs.data && eff_args.data != unsafe { &eff_buf[0] }
			if c.resolving_declared_symbols.contains(u64(resolved_sym)) {
				c.note_non_rel_cycle()
				// Recursive self-reference inside type alias definition: create deferred TypeReference
				alias_target := c.get_or_alloc_alias_target(resolved_sym)
				res_rec := c.store.create_type_reference(alias_target, eff_args)
				if eff_heap {
					unsafe {
						eff_args.free()
					}
				}
				return res_rec
			}
			can_cache := eff_args.len > 0 && !eff_args.any(c.type_contains_type_parameter(it))
				&& !eff_args.any(c.type_has_actual_type_parameter(it))
			akey := if can_cache { hash_alias_inst(resolved_sym, eff_args) } else { u64(0) }
			if can_cache {
				if cached := c.store.lookup_alias_inst_worker(c.worker_id, akey, resolved_sym,
					eff_args) {
					if eff_heap {
						unsafe {
							eff_args.free()
						}
					}
					return cached
				}
				if active := c.lookup_alias_frame(akey, resolved_sym, eff_args) {
					if eff_heap {
						unsafe {
							eff_args.free()
						}
					}
					return active
				}
			}
			gate := c.begin_rel_cycle_gate()
			body := c.get_declared_type_of_symbol(resolved_sym)
			if eff_args.len > 0 {
				if !can_cache && c.should_defer_alias_inst(body)
					&& !c.should_force_eval_conditional_alias(body, tp_list, eff_args) {
					res_def := c.store.create_type_reference(c.get_or_alloc_alias_target(resolved_sym),
						eff_args)
					if eff_heap {
						unsafe {
							eff_args.free()
						}
					}
					return res_def
				}
				mut owns_al_work := false
				mut al_fact := u64(0)
				if can_cache && c.store.shared && !c.store.disable_cond_work
					&& !isnil(c.store.cond_work) && c.instantiation_depth == 0
					&& c.active_alias_frames.len == 0 && gate.ok0
					&& c.store.kind(body) == .conditional {
					al_fact = akey & ((u64(1) << 40) - 1)
					if al_fact == 0 {
						al_fact = 1
					}
					owns_al_work = c.store.cond_work.begin(al_fact, c.worker_id, c.cancel)
					if cached_after := c.store.lookup_alias_inst_worker(c.worker_id, akey,
						resolved_sym, eff_args) {
						if owns_al_work {
							c.store.cond_work.end(al_fact, false)
						}
						if eff_heap {
							unsafe {
								eff_args.free()
							}
						}
						return cached_after
					}
				}
				if can_cache {
					c.push_alias_frame(akey, resolved_sym, eff_args, mem.nil_type_id)
				}
				mapper := c.store.create_type_mapper(tp_list, eff_args)
				res := c.instantiate_type(body, mapper)
				if can_cache {
					c.pop_alias_frame()
					if res != c.store.error_type {
						mut all_tps_shared := true
						if c.store.shared && !isnil(c.shared_sym_types) {
							for tp in tp_list {
								tp_sym := c.store.get(tp).symbol
								if tp_sym == nil_global_symbol_id
									|| c.shared_sym_types.load_slot(c.shared_sym_types.declared_types,
										tp_sym) != u64(tp) {
									all_tps_shared = false
									break
								}
							}
						}
						if res != c.store.error_type && res != c.store.resolving_type
							&& gate.is_cycle_ok(c)
							&& (!c.store.shared || all_tps_shared) {
							stored := c.store.store_alias_inst_worker(c.worker_id, akey,
								resolved_sym, eff_args, res)
							if owns_al_work {
								c.store.cond_work.end(al_fact, false)
							}
							if eff_heap {
								unsafe {
									eff_args.free()
								}
							}
							return stored
						}
					}
				}
				if owns_al_work {
					c.store.cond_work.end(al_fact, true)
				}
				if eff_heap {
					unsafe {
						eff_args.free()
					}
				}
				return res
			}
			if eff_heap {
				unsafe {
					eff_args.free()
				}
			}
			return body
		}
	}
	return c.get_declared_type_of_symbol(resolved_sym)
}

fn hash_alias_inst(sym_id GlobalSymbolId, args []mem.TypeId) u64 {
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(sym_id)
	for a in args {
		h ^= u64(a) + 0x9e37_79b9_7f4a_7c15 + (h << 6) + (h >> 2)
		h *= u64(0xbf58_476d_1ce4_e5b9)
	}
	return h
}

fn (mut c Checker) lookup_alias_frame(key u64, sym_id GlobalSymbolId, args []mem.TypeId) ?mem.TypeId {
	for i := c.active_alias_frames.len - 1; i >= 0; i-- {
		f := c.active_alias_frames[i]
		if f.key == key && f.sym_id == sym_id && int(f.arg_len) == args.len {
			mut eq := true
			start := int(f.arg_start)
			for j in 0 .. args.len {
				if c.active_alias_args[start + j] != args[j] {
					eq = false
					break
				}
			}
			if eq {
				c.note_non_rel_cycle()
				if f.result != mem.nil_type_id {
					return f.result
				}
				args_view := if f.arg_len > 0 {
					c.active_alias_args[start..start + int(f.arg_len)]
				} else {
					empty_view[mem.TypeId]()
				}
				return c.store.create_type_reference(c.get_or_alloc_alias_target(f.sym_id),
					args_view)
			}
		}
	}
	return none
}

fn (mut c Checker) push_alias_frame(key u64, sym_id GlobalSymbolId, args []mem.TypeId, res mem.TypeId) {
	arg_start := u32(c.active_alias_args.len)
	c.active_alias_args << args
	c.active_alias_frames << ActiveAliasFrame{
		key:       key
		sym_id:    sym_id
		arg_start: arg_start
		arg_len:   u16(args.len)
		result:    res
	}
	_ = c.rules.push_cycle_frame(cycle_tag_alias, u64(sym_id), 0)
}

fn (mut c Checker) pop_alias_frame() {
	if c.active_alias_frames.len == 0 {
		return
	}
	f := c.active_alias_frames[c.active_alias_frames.len - 1]
	c.rules.pop_cycle_frame(true, cycle_tag_alias, u64(f.sym_id))
	unsafe {
		c.active_alias_frames.len--
		c.active_alias_args.len = int(f.arg_start)
	}
}

fn (c &Checker) active_alias_sym_count(sym_id GlobalSymbolId) int {
	mut cnt := 0
	for f in c.active_alias_frames {
		if f.sym_id == sym_id {
			cnt++
		}
	}
	return cnt
}

fn (mut c Checker) get_or_alloc_noinfer_target(sym_id GlobalSymbolId) mem.TypeId {
	if tid := c.alias_targets.get(u64(sym_id)) {
		return tid
	}
	if !isnil(c.shared_sym_types) {
		existing := mem.TypeId(c.shared_sym_types.load_slot(c.shared_sym_types.alias_targets,
			sym_id))
		if existing != mem.nil_type_id {
			c.alias_targets.set(u64(sym_id), existing)
			return existing
		}
	}
	tid := c.store.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_interface | of_noinfer
		kind:         .interface
		symbol:       sym_id
	})
	mut final_tid := tid
	if !isnil(c.shared_sym_types) {
		final_tid = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.alias_targets,
			sym_id, u64(tid)))
	}
	if c.interface_is_top_level(sym_id) {
		c.store.set_tp_var_bits(final_tid, 5)
	}
	c.alias_targets.set(u64(sym_id), final_tid)
	return final_tid
}

@[inline]
fn (c &Checker) unwrap_noinfer_type(ty mem.TypeId) mem.TypeId {
	mut cur := ty
	for _ in 0 .. 4 {
		d := c.store.get(cur)
		if d.kind == .type_reference && d.type0 != mem.nil_type_id && d.scalar1 >= 1
			&& (c.store.get(d.type0).object_flags & of_noinfer) != 0 {
			cur = c.store.type_list_at(d.scalar0)
			continue
		}
		break
	}
	return cur
}

@[noinline]
fn (mut c Checker) get_or_alloc_alias_target(sym_id GlobalSymbolId) mem.TypeId {
	if tid := c.alias_targets.get(u64(sym_id)) {
		return tid
	}
	if !isnil(c.shared_sym_types) {
		existing := mem.TypeId(c.shared_sym_types.load_slot(c.shared_sym_types.alias_targets,
			sym_id))
		if existing != mem.nil_type_id {
			c.alias_targets.set(u64(sym_id), existing)
			return existing
		}
	}
	tid := c.store.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_interface | of_alias_target
		kind:         .interface
		symbol:       sym_id
	})
	mut final_tid := tid
	if !isnil(c.shared_sym_types) {
		final_tid = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.alias_targets,
			sym_id, u64(tid)))
	}
	if c.interface_is_top_level(sym_id) {
		c.store.set_tp_var_bits(final_tid, 5)
	}
	c.alias_targets.set(u64(sym_id), final_tid)
	return final_tid
}

fn (mut c Checker) instantiate_type_query(base_ty mem.TypeId, targs []mem.TypeId) mem.TypeId {
	calls := c.get_call_signatures_of_type(base_ty)
	ctors := c.get_construct_signatures_of_type(base_ty)
	mut new_calls := []mem.SignatureId{}
	for sid in calls {
		sd := c.store.get_sig(sid)
		tps := c.store.type_list_slice(sd.type_params_start, sd.type_params_len)
		if tps.len >= targs.len && tps.len > 0 {
			eff := c.fill_default_type_arguments(tps, targs)
			mapper := c.store.create_type_mapper(tps, eff)
			new_calls << c.instantiate_signature(sid, mapper)
		}
	}
	mut new_ctors := []mem.SignatureId{}
	for sid in ctors {
		sd := c.store.get_sig(sid)
		tps := c.store.type_list_slice(sd.type_params_start, sd.type_params_len)
		if tps.len >= targs.len && tps.len > 0 {
			eff := c.fill_default_type_arguments(tps, targs)
			mapper := c.store.create_type_mapper(tps, eff)
			new_ctors << c.instantiate_signature(sid, mapper)
		}
	}
	if new_calls.len == 0 && new_ctors.len == 0 {
		return base_ty
	}
	return c.create_anonymous_object_type([]PropertyInfo{}, new_calls, new_ctors,
		[]IndexInfo{}, of_anonymous)
}

fn (mut c Checker) expand_deferred_alias_type_ref(ty mem.TypeId) mem.TypeId {
	if cached_exp := c.expanded_alias_cache.get(u64(ty)) {
		return cached_exp
	}
	d := c.store.get(ty)
	mut asym := nil_global_symbol_id
	if d.kind == .interface && (d.object_flags & of_alias_target) != 0 {
		asym = d.symbol
	} else if d.kind == .type_reference {
		td := c.store.get(d.type0)
		if (td.object_flags & of_alias_target) != 0 {
			asym = td.symbol
		}
	}
	if asym == nil_global_symbol_id {
		return ty
	}
	if c.resolving_declared_symbols.contains(u64(asym)) {
		c.note_non_rel_cycle()
		return ty
	}
	if c.alias_expand_depth >= 16 {
		return ty
	}
	sym := c.env.get_symbol_compact(asym)
	if sym.decl_len == 0 {
		return ty
	}
	d0 := c.find_type_alias_declaration_compact(asym) or { return ty }
	tp_list := c.get_type_alias_type_parameters(asym, d0.file_id, d0.node)
	body := c.get_declared_type_of_symbol(asym)
	if body == mem.nil_type_id || body == c.store.resolving_type {
		return ty
	}
	if tp_list.len == 0 {
		return body
	}
	if d.kind != .type_reference {
		return ty
	}
	args := c.store.type_list_slice(d.scalar0, d.scalar1)
	mut eff_buf := [16]mem.TypeId{}
	eff_args := c.fill_default_type_arguments_into(tp_list, args, unsafe { &eff_buf[0] },
		16)
	eff_heap := eff_args.data != args.data && eff_args.data != unsafe { &eff_buf[0] }
	akey := hash_alias_inst(asym, eff_args)
	if cached_al := c.store.lookup_alias_inst_worker(c.worker_id, akey, asym, eff_args) {
		if eff_heap {
			unsafe {
				eff_args.free()
			}
		}
		c.expanded_alias_cache.set(u64(ty), cached_al)
		return cached_al
	}
	if _ := c.lookup_alias_frame(akey, asym, eff_args) {
		c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_alias, u64(asym)))
		if eff_heap {
			unsafe {
				eff_args.free()
			}
		}
		return ty
	}
	if c.active_alias_sym_count(asym) >= 4 {
		c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_alias, u64(asym)))
		c.note_non_rel_cycle()
		if eff_heap {
			unsafe {
				eff_args.free()
			}
		}
		return ty
	}
	mapper := c.store.create_type_mapper(tp_list, eff_args)
	c.push_alias_frame(akey, asym, eff_args, ty)
	c.alias_expand_depth++
	seq0 := c.rules.cycle_seq
	lim0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	res := c.instantiate_type(body, mapper)
	c.alias_expand_depth--
	c.pop_alias_frame()
	mut final_res := res
	if res != c.store.error_type && res != c.store.resolving_type
		&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
		if c.rules.cycle_seq == seq0 {
			final_res = c.store.store_alias_inst_worker(c.worker_id, akey, asym, eff_args, res)
		}
		c.expanded_alias_cache.set(u64(ty), final_res)
	} else if c.active_alias_frames.len == 0 && c.resolving_declared_symbols.count() == 0
		&& c.def_cycle_seq == dseq0 {
		cached_val := if res == c.store.error_type || res == c.store.resolving_type {
			ty
		} else {
			res
		}
		c.expanded_alias_cache.set(u64(ty), cached_val)
		final_res = cached_val
	} else if res == c.store.error_type {
		final_res = ty
	}
	if eff_heap {
		unsafe {
			eff_args.free()
		}
	}
	return final_res
}

fn (mut c Checker) expand_mapped_alias_type_ref(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind != .type_reference || d.type0 == mem.nil_type_id {
		return ty
	}
	td := c.store.get(d.type0)
	if (td.object_flags & of_alias_target) == 0 || td.symbol == nil_global_symbol_id {
		return ty
	}
	if c.resolving_declared_symbols.contains(u64(td.symbol)) {
		c.note_non_rel_cycle()
		return ty
	}
	if c.alias_expand_depth >= max_instantiation_depth {
		return ty
	}
	d0 := c.find_type_alias_declaration_compact(td.symbol) or { return ty }
	prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
	t_node := c.type_alias_type_node(d0.node)
	is_mapped := t_node != mem.nil_node_id && c.sf.kind(t_node) == .mapped_type
	c.restore_file(prev_sf, prev_bf, prev_idx)
	if !is_mapped {
		return ty
	}
	body := c.get_declared_type_of_type_alias(td.symbol)
	if body == mem.nil_type_id || c.store.kind(body) != .mapped {
		return ty
	}
	tp_list := c.get_type_parameters_of_type(d.type0)
	if tp_list.len == 0 {
		return body
	}
	raw_args := c.store.type_list_slice(d.scalar0, d.scalar1)
	eff_args := c.pad_type_arguments_with_defaults(tp_list, if raw_args.len > tp_list.len {
		raw_args[..tp_list.len]
	} else {
		raw_args
	})
	return c.instantiate_type_alias_body(td.symbol, tp_list, eff_args, body)
}

fn (mut c Checker) is_deferred_cond_or_indexed_alias(target_ty mem.TypeId) bool {
	if target_ty == mem.nil_type_id {
		return false
	}
	td := c.store.get(target_ty)
	if (td.object_flags & of_alias_target) == 0 || td.symbol == nil_global_symbol_id {
		return false
	}
	if c.resolving_declared_symbols.contains(u64(td.symbol)) {
		c.note_non_rel_cycle()
		return false
	}
	if d0 := c.find_type_alias_declaration_compact(td.symbol) {
		prev_sf, prev_bf, prev_idx := c.enter_file(d0.file_id)
		t_node := c.type_alias_type_node(d0.node)
		res := t_node != mem.nil_node_id
			&& c.sf.kind(t_node) in [.conditional_type, .indexed_access_type]
		c.restore_file(prev_sf, prev_bf, prev_idx)
		return res
	}
	return false
}

@[noinline]
fn (mut c Checker) should_force_eval_conditional_alias(body mem.TypeId, tp_list []mem.TypeId, eff_args []mem.TypeId) bool {
	if c.alias_expand_depth >= 16 || eff_args.len < tp_list.len || tp_list.len == 0 {
		return false
	}
	bd0 := c.store.get(body)
	if bd0.kind != .conditional {
		return false
	}
	if bd0.type0 == tp_list[0] && eff_args.len > 0 {
		a0d := c.store.get(eff_args[0])
		e0d := c.store.get(bd0.type1)
		if a0d.kind == .type_reference && e0d.kind == .type_reference
			&& a0d.type0 != mem.nil_type_id
			&& (a0d.type0 == e0d.type0 || c.same_target_symbol(a0d.type0, e0d.type0)) {
			return true
		}
	}
	if c.type_contains_type_parameter(bd0.type1) || c.type_has_actual_type_parameter(bd0.type1) {
		return false
	}
	ck_d := c.store.get(bd0.type0)
	for j in 0 .. tp_list.len {
		tp := tp_list[j]
		matches_ck := bd0.type0 == tp
			|| (ck_d.kind == .tuple && ck_d.scalar1 == 1
				&& c.store.tuple_elem_at(ck_d.scalar0).element_type == tp)
		if matches_ck {
			arg := eff_args[j]
			if !c.type_contains_type_parameter(arg) && !c.type_has_actual_type_parameter(arg) {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (c &Checker) should_defer_alias_inst(body mem.TypeId) bool {
	bd := c.store.get(body)
	if bd.kind == .conditional || bd.kind == .mapped || bd.kind == .indexed_access {
		return true
	}
	if bd.kind == .type_reference && (c.store.get(bd.type0).object_flags & of_alias_target) != 0 {
		return true
	}
	if (bd.flags & (tf_union | tf_intersection)) != 0 {
		for i in 0 .. bd.scalar1 {
			m := c.store.type_list_at(bd.scalar0 + i)
			md := c.store.get(m)
			if md.kind == .conditional || md.kind == .mapped || md.kind == .indexed_access
				|| (md.kind == .type_reference && (c.store.get(md.type0).object_flags & of_alias_target) != 0) {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) get_this_type_if_present(decl_ty mem.TypeId) ?mem.TypeId {
	if decl_ty == mem.nil_type_id {
		return none
	}
	if t := c.this_types.get(u64(decl_ty)) {
		return t
	}
	if !c.store.shared {
		return none
	}
	if c.store.has_this_type(decl_ty) {
		if !isnil(c.store.shared_this_types) {
			if existing := c.store.shared_this_types.get(u64(decl_ty)) {
				res := mem.TypeId(existing)
				c.this_types.set(u64(decl_ty), res)
				return res
			}
		}
	}
	sym := c.store.get(decl_ty).symbol
	if sym != nil_global_symbol_id && !isnil(c.shared_sym_types) {
		existing := mem.TypeId(c.shared_sym_types.load_slot(c.shared_sym_types.this_types,
			sym))
		if existing != mem.nil_type_id {
			c.this_types.set(u64(decl_ty), existing)
			return existing
		}
	}
	return none
}

fn (mut c Checker) get_or_alloc_this_type(decl_ty mem.TypeId) mem.TypeId {
	if existing := c.get_this_type_if_present(decl_ty) {
		return existing
	}
	tp_list := c.get_type_parameters_of_type(decl_ty)
	constraint := if tp_list.len > 0 {
		c.store.create_type_reference(decl_ty, tp_list)
	} else {
		decl_ty
	}
	sym := c.store.get(decl_ty).symbol
	tid := c.store.alloc_raw_type(TypeData{
		flags:    tf_type_parameter
		kind:     .type_parameter
		symbol:   sym
		type0:    constraint
		extra_u8: 4 // is_this_type
	})
	mut final_tid := tid
	if sym != nil_global_symbol_id && !isnil(c.shared_sym_types) {
		final_tid = mem.TypeId(c.shared_sym_types.cas_slot(c.shared_sym_types.this_types,
			sym, u64(tid)))
	}
	if c.store.shared && !isnil(c.store.shared_this_types) {
		final_tid = mem.TypeId(c.store.shared_this_types.insert_or_get(u64(decl_ty), u32(final_tid)))
	}
	c.store.set_has_this_type(decl_ty)
	c.this_types.set(u64(decl_ty), final_tid)
	return final_tid
}

fn (mut c Checker) get_global_this_object_type(sym_id GlobalSymbolId) mem.TypeId {
	if c.global_this_type != mem.nil_type_id {
		return c.global_this_type
	}
	if !isnil(c.shared_sym_types) {
		cached := c.shared_sym_types.load_slot(c.shared_sym_types.resolved_types, sym_id)
		if cached != 0 {
			c.global_this_type = mem.TypeId(cached)
			return c.global_this_type
		}
	}
	tid := c.store.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_anonymous
		kind:         .object
		symbol:       sym_id
	})
	c.global_this_type = tid
	return tid
}

@[noinline]
fn (mut c Checker) fill_default_type_arguments_into(tp_list []mem.TypeId, targs []mem.TypeId, buf &mem.TypeId, buf_cap int) []mem.TypeId {
	if targs.len >= tp_list.len {
		return targs
	}
	if tp_list.len <= buf_cap {
		mut p := unsafe { buf }
		for i in 0 .. targs.len {
			unsafe {
				p[i] = targs[i]
			}
		}
		for i in targs.len .. tp_list.len {
			tp := tp_list[i]
			def := c.store.get(tp).type1
			val := if def != mem.nil_type_id {
				if i > 0 {
					sub_mapper := c.store.create_type_mapper(ptr_view(tp_list.data, i),
						ptr_view(buf, i))
					c.instantiate_type(def, sub_mapper)
				} else {
					def
				}
			} else {
				c.store.any_type
			}
			unsafe {
				p[i] = val
			}
		}
		return ptr_view(buf, tp_list.len)
	}
	return c.fill_default_type_arguments(tp_list, targs)
}

fn (mut c Checker) fill_default_type_arguments_with_defs(tp_list []mem.TypeId, defs []mem.TypeId, targs []mem.TypeId) []mem.TypeId {
	if targs.len >= tp_list.len {
		return targs
	}
	mut eff := targs.clone()
	for eff.len < tp_list.len {
		def := defs[eff.len]
		if def != mem.nil_type_id {
			if eff.len > 0 {
				sub_mapper := c.store.create_type_mapper(tp_list[..eff.len], eff)
				eff << c.instantiate_type(def, sub_mapper)
			} else {
				eff << def
			}
		} else {
			eff << c.store.any_type
		}
	}
	return eff
}

fn (mut c Checker) fill_default_type_arguments(tp_list []mem.TypeId, targs []mem.TypeId) []mem.TypeId {
	if targs.len >= tp_list.len {
		return targs
	}
	mut eff := targs.clone()
	for eff.len < tp_list.len {
		tp := tp_list[eff.len]
		def := c.store.get(tp).type1
		if def != mem.nil_type_id {
			if eff.len > 0 {
				sub_mapper := c.store.create_type_mapper(tp_list[..eff.len], eff)
				eff << c.instantiate_type(def, sub_mapper)
			} else {
				eff << def
			}
		} else {
			eff << c.store.any_type
		}
	}
	return eff
}

@[noinline]
fn (mut c Checker) get_type_from_type_literal(node mem.NodeId) mem.TypeId {
	members := c.sf.tree.list_slice(c.sf.tree.members_of(node))
	mut props := []PropertyInfo{}
	mut prop_idx := mem.FlatMapU32{}
	mut prop_idx_active := false
	mut calls := []mem.SignatureId{}
	mut ctors := []mem.SignatureId{}
	mut indices := []IndexInfo{}

	for m in members {
		mk := c.sf.kind(m)
		match mk {
			.property_signature, .property_declaration {
				pname := c.sf.tree.name_of(m)
				ptxt := c.get_property_name_text(pname)
				if ptxt != '' {
					is_opt := c.is_optional_member(m)
					is_ro := binder.has_syntactic_modifier(c.sf, m, ast.mf_readonly)
					t_node := c.sf.tree.type_of(m)
					pty := if t_node != mem.nil_node_id {
						c.get_type_from_type_node(t_node)
					} else {
						if mk == .property_signature && c.no_implicit_any()
							&& !c.sf.is_declaration_file && c.can_emit_diag() {
							c.error_at_node(pname, 7008, ptxt, 'any')
						}
						c.store.any_type
					}
					prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx, prop_idx_active,
						make_simple_prop(c.intern_atom(ptxt), nil_global_symbol_id, pty,
							pack_prop_flags(is_opt, is_ro, false, false, false, false, false),
							c.sf.file_id, m), false)
				}
			}
			.method_signature, .method_declaration {
				pname := c.sf.tree.name_of(m)
				ptxt := c.get_property_name_text(pname)
				if ptxt != '' {
					is_opt := c.is_optional_member(m)
					sig := c.get_signature_from_declaration(m)
					mty := c.create_function_type_from_sig(sig)
					prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx, prop_idx_active,
						make_simple_prop(c.intern_atom(ptxt), nil_global_symbol_id, mty,
							pack_prop_flags(is_opt, false, true, false, false, false, false),
							c.sf.file_id, m), true)
				}
			}
			.get_accessor, .set_accessor {
				pname := c.sf.tree.name_of(m)
				ptxt := c.get_property_name_text(pname)
				if ptxt != '' {
					pty := c.get_type_of_property_or_accessor_decl(m)
					prop_idx_active = c.upsert_property_info_indexed(mut props, mut prop_idx,
						prop_idx_active, make_simple_prop(c.intern_atom(ptxt),
							nil_global_symbol_id, pty,
							pack_prop_flags(false, mk == .get_accessor, false, false, false,
								false, false), c.sf.file_id, m), false)
				}
			}
			.call_signature {
				calls << c.get_signature_from_declaration(m)
			}
			.construct_signature {
				mut sig := *c.store.get_sig(c.get_signature_from_declaration(m))
				sig.kind = .construct
				ctors << c.store.alloc_signature(sig)
			}
			.index_signature {
				indices << c.get_index_info_from_node(m)
			}
			else {}
		}
	}
	if prop_idx_active {
		prop_idx.free()
	}
	res_tl := c.create_anonymous_object_type(props, calls, ctors, indices, of_anonymous)
	unsafe {
		props.free()
		calls.free()
		ctors.free()
		indices.free()
	}
	return res_tl
}

@[noinline]
fn (mut c Checker) get_type_from_mapped_type_node(node mem.NodeId) mem.TypeId {
	tp_node := c.sf.tree.get_node_field_row(node, &ast.slot_type_parameter)
	if tp_node == mem.nil_node_id {
		return c.store.any_type
	}
	tp_sym := c.get_resolved_symbol(tp_node)
	tp_ty := if tp_sym != nil_global_symbol_id {
		c.get_declared_type_of_symbol(tp_sym)
	} else {
		c.store.any_type
	}
	con_node := c.sf.tree.get_node_field_row(tp_node, &ast.slot_constraint)
	mut hom_src := mem.nil_type_id
	if con_node != mem.nil_node_id && c.sf.kind(con_node) == .type_operator {
		op := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(con_node, &ast.slot_operator))) }
		if op == .key_of_keyword {
			hom_src = c.get_type_from_type_node(c.sf.tree.type_of(con_node))
		}
	}
	con_ty := if con_node != mem.nil_node_id {
		c.get_type_from_type_node(con_node)
	} else {
		c.store.string_type
	}
	name_node := c.sf.tree.get_node_field_row(node, &ast.slot_name_type)
	name_ty := if name_node != mem.nil_node_id {
		c.get_type_from_type_node(name_node)
	} else {
		mem.nil_type_id
	}
	tmpl_node := c.sf.tree.type_of(node)
	tmpl_ty := if tmpl_node != mem.nil_node_id {
		c.get_type_from_type_node(tmpl_node)
	} else {
		c.store.any_type
	}

	ro_tok := c.sf.tree.get_node_field_row(node, &ast.slot_readonly_token)
	q_tok := c.sf.tree.get_node_field_row(node, &ast.slot_question_token)
	mut mod_bits := u32(0)
	if ro_tok != mem.nil_node_id {
		rk := c.sf.kind(ro_tok)
		if rk == .minus_token {
			mod_bits |= 2 // -readonly
		} else {
			mod_bits |= 1 // +readonly
		}
	}
	if q_tok != mem.nil_node_id {
		qk := c.sf.kind(q_tok)
		if qk == .minus_token {
			mod_bits |= 8 // -?
		} else {
			mod_bits |= 4 // +?
		}
	}

	mapped := c.store.get_mapped_type_raw(of_mapped, GlobalSymbolId(hom_src), tp_ty, tmpl_ty,
		con_ty, name_ty, mod_bits, u32(node), u32(c.sf.file_id))

	// Eagerly evaluate if constraint and optional `as` name type are non-generic
	if !c.type_contains_type_parameter(con_ty) {
		if name_ty == mem.nil_type_id {
			return c.evaluate_mapped_type(mapped)
		}
		eff_keys := if c.store.kind(con_ty) == .index {
			c.get_index_type(c.store.get(con_ty).type0, idx_none)
		} else {
			con_ty
		}
		if !c.type_contains_type_parameter(eff_keys)
			&& !c.is_mapped_name_type_generic(tp_ty, eff_keys, name_ty) {
			return c.evaluate_mapped_type(mapped)
		}
	}
	return mapped
}

fn (mut c Checker) is_mapped_name_type_generic(tp_ty mem.TypeId, keys_ty mem.TypeId, name_ty mem.TypeId) bool {
	if name_ty == mem.nil_type_id {
		return false
	}
	m := c.store.create_simple_type_mapper(tp_ty, keys_ty)
	inst := c.instantiate_type(name_ty, m)
	return c.type_contains_type_parameter(inst)
}

fn (mut c Checker) evaluate_mapped_type(mapped_id mem.TypeId) mem.TypeId {
	if cached := c.evaluated_mapped_types.get(u64(mapped_id)) {
		if c.in_variance_probe && c.type_contains_variance_marker(mapped_id, 0)
			&& (cached == mapped_id || (c.store.get(mapped_id).scalar0 & 8) != 0) {
			c.variance_unmeasurable = true
		}
		return cached
	}
	if c.store.shared {
		if shared_cached := c.store.shared_evaluated_mapped.get(u64(mapped_id)) {
			res_s := mem.TypeId(shared_cached)
			c.evaluated_mapped_types.set(u64(mapped_id), res_s)
			if c.in_variance_probe && c.type_contains_variance_marker(mapped_id, 0)
				&& (res_s == mapped_id || (c.store.get(mapped_id).scalar0 & 8) != 0) {
				c.variance_unmeasurable = true
			}
			return res_s
		}
	}
	if c.mapped_eval_depth >= max_instantiation_depth || c.current_inst_count > max_instantiation_count {
		c.rules.note_limit()
		return c.store.error_type
	}
	if c.resolving_mapped_types.contains(u64(mapped_id)) {
		c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_rmt, u64(mapped_id)))
		c.note_non_rel_cycle()
		return mapped_id
	}
	seq0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	c.mapped_eval_depth++
	c.resolving_mapped_types.set(u64(mapped_id), 1)
	rmt_pushed := c.rules.push_cycle_frame(cycle_tag_rmt, u64(mapped_id), 0)
	res := c.evaluate_mapped_type_worker(mapped_id)
	c.rules.pop_cycle_frame(rmt_pushed, cycle_tag_rmt, u64(mapped_id))
	c.resolving_mapped_types.delete(u64(mapped_id))
	c.mapped_eval_depth--
	if c.in_variance_probe && c.type_contains_variance_marker(mapped_id, 0)
		&& (res == mapped_id || (c.store.get(mapped_id).scalar0 & 8) != 0) {
		c.variance_unmeasurable = true
	}
	mut final_res := res
	if res != mem.nil_type_id && res != c.store.error_type && res != c.store.resolving_type {
		if c.store.shared && c.rules.cycle_seq == seq0 && c.def_cycle_seq == dseq0
			&& c.rules.limit_seq == lim0 && !c.in_variance_probe && !c.suppress_errors
			&& c.resolving_members.count() == 0
			&& c.resolving_declared_symbols.count() == 0 {
			final_res = mem.TypeId(c.store.shared_evaluated_mapped.insert_or_get(u64(mapped_id),
				u32(res)))
		}
		if res != mapped_id || c.rules.cycle_seq == seq0 {
			c.evaluated_mapped_types.set(u64(mapped_id), final_res)
		}
	}
	return final_res
}

@[noinline]
fn (mut c Checker) collect_mapped_extra_keys(raw_key_members []mem.TypeId, h_rm &ResolvedMembers, keys_has_str bool, keys_has_num bool) []mem.TypeId {
	mut extra_key_members := []mem.TypeId{cap: raw_key_members.len + int(h_rm.props_len)}
	use_seen_map := h_rm.props_len > 8 && raw_key_members.len > 8
	mut seen_str_atoms := if use_seen_map {
		mem.new_flat_map_u64[u8](raw_key_members.len * 2)
	} else {
		mem.FlatMapU64[u8]{}
	}
	for rk in raw_key_members {
		extra_key_members << rk
		if use_seen_map && (c.store.flags(rk) & tf_string_literal) != 0 {
			seen_str_atoms.set(u64(c.store.get(rk).scalar0), 1)
		}
	}
	for pi in 0 .. h_rm.props_len {
		sp := c.store.prop_at(h_rm.props_start + pi)
		if sp.is_private() || sp.is_protected() {
			continue
		}
		aname := c.atom_text(sp.name_atom)
		if aname.len >= 3
			&& ((aname[0] == `_` && aname.starts_with('__@'))
				|| (aname[0] == `[` && aname.starts_with('[Symbol.'))) {
			continue
		}
		if !(keys_has_str && h_rm.has_string_index)
			&& !(keys_has_num && h_rm.has_number_index && is_numeric_prop_atom(aname)) {
			continue
		}
		mut dup := false
		if use_seen_map {
			dup = seen_str_atoms.contains(u64(sp.name_atom))
		} else {
			for rk in raw_key_members {
				if (c.store.flags(rk) & tf_string_literal) != 0
					&& mem.AtomId(c.store.get(rk).scalar0) == sp.name_atom {
					dup = true
					break
				}
			}
		}
		if !dup {
			extra_key_members << c.store.get_string_literal_type_atom(sp.name_atom, false)
		}
	}
	if use_seen_map {
		seen_str_atoms.free()
	}
	return extra_key_members
}

@[noinline]
fn (mut c Checker) build_mapped_excl_set(name_ty mem.TypeId, tp_ty mem.TypeId) (mem.FlatMapU64[u8], bool, bool) {
	mut excl_set := mem.FlatMapU64[u8]{}
	mut use_excl_set := false
	mut excl_always_keep := false
	nd := c.store.get(name_ty)
	if nd.kind == .conditional && nd.type0 == tp_ty {
		nd_type1 := nd.type1
		tt := c.cond_true_type(name_ty)
		if tt != mem.nil_type_id && (c.store.flags(tt) & tf_never) != 0
			&& c.cond_false_type(name_ty) == tp_ty
			&& !c.type_contains_type_parameter(nd_type1) {
			ext_members := c.get_union_members(nd.type1)
			mut all_str := ext_members.len > 0
			for em in ext_members {
				if (c.store.flags(em) & tf_string_literal) == 0 {
					all_str = false
					break
				}
			}
			if all_str {
				use_excl_set = true
				excl_set = mem.new_flat_map_u64[u8](ext_members.len * 2)
				for em in ext_members {
					excl_set.set(u64(c.store.get(em).scalar0), 1)
				}
			} else if (c.store.flags(nd.type1) & tf_never) != 0 {
				excl_always_keep = true
			}
		}
	}
	return excl_set, use_excl_set, excl_always_keep
}

@[inline]
fn non_nullable_cond_strip_mask(st &TypeStore, ext mem.TypeId) u32 {
	if ext == mem.nil_type_id {
		return 0
	}
	ef := st.flags(ext)
	if ef == tf_null {
		return u32(tf_null)
	}
	if ef == tf_undefined {
		return u32(tf_undefined)
	}
	if (ef & tf_union) != 0 {
		ed := st.get(ext)
		mut mask := u32(0)
		for i in 0 .. ed.scalar1 {
			mf := st.flags(st.type_list_at(ed.scalar0 + i))
			if (mf & tf_null) != 0 {
				mask |= u32(tf_null)
			} else if (mf & tf_undefined) != 0 {
				mask |= u32(tf_undefined)
			} else if (mf & tf_never) != 0 {
				continue
			} else {
				return 0
			}
		}
		return mask
	}
	return 0
}

fn (c &Checker) is_definitely_non_nullish_cond_member(ty mem.TypeId, strip_mask u32, depth int) bool {
	if depth > 4 || ty == mem.nil_type_id {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_never | tf_null | tf_undefined | tf_any | tf_unknown)) != 0 {
		return true
	}
	d := c.store.get(ty)
	if d.kind == .intersection {
		if d.scalar1 == 0 {
			return false
		}
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			mf := c.store.flags(m)
			if (mf & (tf_null | tf_undefined | tf_any | tf_never | tf_instantiable | tf_union)) != 0 {
				return false
			}
			if !c.is_definitely_non_nullish_cond_member(m, strip_mask, depth + 1) {
				return false
			}
		}
		return true
	}
	if d.kind in [.intrinsic, .literal, .unique_es_symbol, .object, .interface, .tuple] {
		return (f & tf_instantiable) == 0
	}
	return false
}

fn (mut c Checker) try_strip_nullish_union(ty mem.TypeId, strip_mask u32) ?mem.TypeId {
	if strip_mask == 0 || ty == mem.nil_type_id {
		return none
	}
	f := c.store.flags(ty)
	if (f & tf_union) == 0 {
		if (f & (tf_never | strip_mask)) != 0 {
			return c.store.never_type
		}
		if c.is_definitely_non_nullish_cond_member(ty, strip_mask, 0) {
			return ty
		}
		return none
	}
	d := c.store.get(ty)
	mut needs_strip := false
	for i in 0 .. d.scalar1 {
		m := c.store.type_list_at(d.scalar0 + i)
		mf := c.store.flags(m)
		if (mf & (strip_mask | tf_never)) != 0 {
			needs_strip = true
			continue
		}
		if !c.is_definitely_non_nullish_cond_member(m, strip_mask, 0) {
			return none
		}
	}
	if !needs_strip {
		return ty
	}
	mut s_kept := [16]mem.TypeId{}
	mut s_n := 0
	mut h_kept := if d.scalar1 > 16 {
		[]mem.TypeId{cap: int(d.scalar1)}
	} else {
		empty_view[mem.TypeId]()
	}
	for i in 0 .. d.scalar1 {
		m := c.store.type_list_at(d.scalar0 + i)
		if (c.store.flags(m) & (strip_mask | tf_never)) != 0 {
			continue
		}
		if d.scalar1 <= 16 {
			s_kept[s_n] = m
			s_n++
		} else {
			h_kept << m
		}
	}
	out_n := if d.scalar1 <= 16 { s_n } else { h_kept.len }
	if out_n == 0 {
		if d.scalar1 > 16 {
			unsafe {
				h_kept.free()
			}
		}
		return c.store.never_type
	}
	if out_n == 1 {
		res1 := if d.scalar1 <= 16 { s_kept[0] } else { h_kept[0] }
		if d.scalar1 > 16 {
			unsafe {
				h_kept.free()
			}
		}
		return res1
	}
	res_u := if d.scalar1 <= 16 {
		c.get_union_type(ptr_view(unsafe { &s_kept[0] }, s_n))
	} else {
		c.get_union_type(h_kept)
	}
	if d.scalar1 > 16 {
		unsafe {
			h_kept.free()
		}
	}
	return res_u
}

@[inline]
fn (c &Checker) is_indexed_of(ty mem.TypeId, src_ty mem.TypeId, tp_ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	return d.kind == .indexed_access && d.type0 == src_ty && d.type1 == tp_ty
}

fn (c &Checker) is_global_lib_alias_sym(sym_id GlobalSymbolId) bool {
	if sym_id == nil_global_symbol_id {
		return false
	}
	sym := c.env.get_symbol_compact(sym_id)
	if sym.decl_len == 0 {
		return false
	}
	dm := c.env.symbol_decl_first(sym_id) or { return false }
	dsf := c.env.source_file(dm.file_id)
	return !isnil(dsf) && is_default_lib_source_file(dsf)
}

fn (c &Checker) classify_non_nullable_of_indexed(ty mem.TypeId, src_ty mem.TypeId, tp_ty mem.TypeId, nn_gid GlobalSymbolId, nn_is_lib bool) u8 {
	if ty == mem.nil_type_id {
		return 0
	}
	d := c.store.get(ty)
	if d.kind == .type_reference && d.scalar1 == 1 && nn_is_lib && d.type0 != mem.nil_type_id
		&& c.store.get(d.type0).symbol == nn_gid
		&& c.is_indexed_of(c.store.type_list_at(d.scalar0), src_ty, tp_ty) {
		return 1
	}
	if d.kind == .intersection && d.scalar1 == 2 {
		m0 := c.store.type_list_at(d.scalar0)
		m1 := c.store.type_list_at(d.scalar0 + 1)
		if (c.is_indexed_of(m0, src_ty, tp_ty) && c.is_empty_object_type(m1))
			|| (c.is_indexed_of(m1, src_ty, tp_ty) && c.is_empty_object_type(m0)) {
			return 1
		}
	}
	if d.kind == .conditional && c.is_indexed_of(d.type0, src_ty, tp_ty) {
		tt := c.store.cond_branch_raw(d, true)
		ft := c.store.cond_branch_raw(d, false)
		if tt != mem.nil_type_id && ft != mem.nil_type_id
			&& c.is_indexed_of(ft, src_ty, tp_ty) && (c.store.flags(tt) & tf_never) != 0
			&& non_nullable_cond_strip_mask(c.store, d.type1) == u32(tf_null | tf_undefined) {
			return 2
		}
	}
	return 0
}

@[inline]
fn (c &Checker) has_nullish_for_non_nullable(ty mem.TypeId) bool {
	f := c.store.flags(ty)
	if (f & (tf_undefined | tf_null | tf_void | tf_intersection | tf_type_parameter)) != 0 {
		return true
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			mf := c.store.flags(c.store.type_list_at(d.scalar0 + i))
			if (mf & (tf_undefined | tf_null | tf_void)) != 0 {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) evaluate_mapped_type_worker(mapped_id mem.TypeId) mem.TypeId {
	md := c.store.get(mapped_id)
	m_ex := c.store.type_extra_of(md)
	tp_ty := md.type0
	tmpl_ty := md.type1
	con_ty := m_ex.type2
	name_ty := m_ex.type3
	mod_bits := md.scalar0

	// Resolve source object if constraint is `keyof Source` or tracked homomorphic source
	mut homomorphic_source := mem.nil_type_id
	con_d := c.store.get(con_ty)
	if con_d.kind == .index {
		homomorphic_source = con_d.type0
	} else if m_ex.alias_sym != 0 {
		homomorphic_source = mem.TypeId(m_ex.alias_sym)
	} else {
		tmpl_d := c.store.get(tmpl_ty)
		if tmpl_d.kind == .indexed_access && tmpl_d.type1 == tp_ty {
			homomorphic_source = tmpl_d.type0
		}
	}

	if name_ty == mem.nil_type_id && homomorphic_source != mem.nil_type_id {
		hf := c.store.flags(homomorphic_source)
		if (hf & tf_union) == 0 && (hf & tf_object) == 0
			&& (hf & (tf_primitive | tf_literal | tf_enum_literal | tf_unique_es_symbol | tf_es_symbol | tf_big_int | tf_void | tf_undefined | tf_null | tf_never | tf_any | tf_unknown | tf_non_primitive)) != 0 {
			return homomorphic_source
		}
		if !c.type_contains_type_parameter(homomorphic_source)
			|| c.store.kind(homomorphic_source) == .tuple {
			if hres := c.try_evaluate_homomorphic_array_or_tuple(tp_ty, tmpl_ty, mod_bits,
				homomorphic_source)
			{
				return hres
			}
		}
	}

	keys_ty := if con_d.kind == .index {
		c.get_index_type(con_d.type0, idx_none)
	} else {
		con_ty
	}
	if c.type_contains_type_parameter(keys_ty) {
		mut can_map_concrete_union := false
		if con_d.kind != .index && (c.store.flags(keys_ty) & tf_union) != 0 {
			can_map_concrete_union = true
			u_mems := c.get_union_members(keys_ty)
			for um in u_mems {
				if (c.store.flags(um) & tf_instantiable) != 0 {
					can_map_concrete_union = false
					break
				}
			}
		}
		if !can_map_concrete_union {
			if name_ty == mem.nil_type_id && homomorphic_source != mem.nil_type_id
				&& con_d.kind == .index && con_d.type0 == homomorphic_source {
				tmpl_d := c.store.get(tmpl_ty)
				if tmpl_d.kind == .indexed_access && tmpl_d.type0 == homomorphic_source
					&& tmpl_d.type1 == tp_ty {
					if mres := c.apply_mapped_transform_checked(homomorphic_source, (mod_bits & 4) != 0,
						(mod_bits & 8) != 0, (mod_bits & 1) != 0, (mod_bits & 2) != 0,
						0)
					{
						return mres
					}
				}
			}
			return mapped_id
		}
	}
	if name_ty != mem.nil_type_id && c.is_mapped_name_type_generic(tp_ty, keys_ty, name_ty) {
		return mapped_id
	}

	raw_key_members := c.get_union_members(keys_ty)
	mut has_h_rm := false
	mut h_rm := &ResolvedMembers(unsafe { nil })
	if homomorphic_source != mem.nil_type_id && !c.type_contains_type_parameter(homomorphic_source) {
		hk := c.store.kind(homomorphic_source)
		if hk in [.object, .interface, .type_reference, .intersection, .union] {
			h_rm = c.resolve_structured_type_members(homomorphic_source)
			has_h_rm = true
		}
	}
	mut extra_key_members := []mem.TypeId{}
	mut has_extra_keys := false
	mut keys_has_str := false
	mut keys_has_num := false
	if (con_d.kind == .index || m_ex.alias_sym != 0) && has_h_rm && h_rm.props_len > 0
		&& (h_rm.has_string_index || h_rm.has_number_index) {
		for rk in raw_key_members {
			rkf := c.store.flags(rk)
			if (rkf & tf_string) != 0 {
				keys_has_str = true
			}
			if (rkf & tf_number) != 0 {
				keys_has_num = true
			}
		}
	}
	if (keys_has_str && h_rm.has_string_index) || (keys_has_num && h_rm.has_number_index) {
		extra_key_members = c.collect_mapped_extra_keys(raw_key_members, h_rm, keys_has_str,
			keys_has_num)
		has_extra_keys = true
	}
	key_members := if has_extra_keys { extra_key_members } else { raw_key_members }
	tmpl_d := c.store.get(tmpl_ty)
	can_fast_prop_tmpl := !(c.in_variance_probe
		&& c.type_contains_variance_marker(homomorphic_source, 0)) && has_h_rm
		&& h_rm.indices_len == 0 && (mod_bits & 8) == 0 && homomorphic_source != mem.nil_type_id
	is_direct_indexed := can_fast_prop_tmpl && tmpl_d.kind == .indexed_access
		&& tmpl_d.type0 == homomorphic_source && tmpl_d.type1 == tp_ty
	// Fast-path templates like `NonNullable<T[P]>` and `T[P] | readonly NonNullable<T[P]>[]` (e.g. csstype Fallback<T>).
	// 0 = none, 1 = NonNullable<T[P]>, 2 = T[P] | NonNullable<T[P]>[], 3 = T[P] | readonly NonNullable<T[P]>[]
	mut fast_tmpl_kind := u8(0)
	mut fast_tmpl_cond_nn := false
	mut fast_arr_target := mem.nil_type_id
	if !is_direct_indexed && can_fast_prop_tmpl && c.strict_null_checks() {
		if tmpl_d.kind in [.type_reference, .intersection, .conditional] {
			nn_gid, nn_is_lib := c.cached_non_nullable_info()
			nn_cls := c.classify_non_nullable_of_indexed(tmpl_ty, homomorphic_source, tp_ty,
				nn_gid, nn_is_lib)
			if nn_cls != 0 {
				fast_tmpl_kind = 1
				fast_tmpl_cond_nn = nn_cls == 2
			}
		} else if tmpl_d.kind == .union && tmpl_d.scalar1 == 2 {
			um0 := c.store.type_list_at(tmpl_d.scalar0)
			um1 := c.store.type_list_at(tmpl_d.scalar0 + 1)
			mut cand_arr := mem.nil_type_id
			if c.is_indexed_of(um0, homomorphic_source, tp_ty) {
				cand_arr = um1
			} else if c.is_indexed_of(um1, homomorphic_source, tp_ty) {
				cand_arr = um0
			}
			if cand_arr != mem.nil_type_id {
				ad := c.store.get(cand_arr)
				if ad.kind == .type_reference && ad.scalar1 == 1 && ad.type0 != mem.nil_type_id {
					asym := c.store.get(ad.type0).symbol
					if asym != nil_global_symbol_id {
						anatom := c.env.get_symbol_compact(asym).name_atom
						is_ro_arr := anatom == c.readonly_array_atom
							&& asym == c.cached_global_sym(exp_alias_key_ro_arr_gid,
								'ReadonlyArray')
						is_mut_arr := !is_ro_arr && anatom == c.array_atom
							&& asym == c.cached_global_sym(exp_alias_key_arr_gid, 'Array')
						if is_ro_arr || is_mut_arr {
							nn_gid, nn_is_lib := c.cached_non_nullable_info()
							nn_cls := c.classify_non_nullable_of_indexed(c.store.type_list_at(ad.scalar0),
								homomorphic_source, tp_ty, nn_gid, nn_is_lib)
							if nn_cls != 0 {
								fast_tmpl_kind = if is_ro_arr { u8(3) } else { u8(2) }
								fast_tmpl_cond_nn = nn_cls == 2
								fast_arr_target = ad.type0
							}
						}
					}
				}
			}
		}
	}
	mut excl_set, use_excl_set, excl_always_keep := if name_ty != mem.nil_type_id {
		c.build_mapped_excl_set(name_ty, tp_ty)
	} else {
		mem.FlatMapU64[u8]{}, false, false
	}
	tmpl_needs_inst := (c.store.get_tp_var_bits(tmpl_ty) & 3) != 1
		&& c.type_could_reference_any_tp(tmpl_ty, unsafe { &tp_ty }, 1, 0)
	mut s_props := [16]PropertyInfo{}
	mut s_props_n := 0
	mut h_props := []PropertyInfo{}
	mut use_h_props := false
	mut s_indices := [2]IndexInfo{}
	mut s_indices_n := 0
	mut h_indices := []IndexInfo{}
	mut use_h_indices := false
	mut had_explicit_num_idx := false
	is_homomorphic := con_d.kind == .index || m_ex.alias_sym != 0

	for k_ty in key_members {
		kf := c.store.flags(k_ty)
		if (kf & (tf_never | tf_undefined | tf_null)) != 0 {
			continue
		}
		is_str_k := (kf & tf_string_literal) != 0
		k_atom := if is_str_k { mem.AtomId(c.store.get(k_ty).scalar0) } else { mem.empty_atom_id }
		mut mapper := nil_mapper_id
		mut out_key := k_ty
		if name_ty != mem.nil_type_id {
			if use_excl_set && is_str_k {
				if excl_set.contains(u64(k_atom)) {
					continue
				}
			} else if !excl_always_keep {
				mapper = c.store.create_simple_type_mapper(tp_ty, k_ty)
				out_key = c.instantiate_type(name_ty, mapper)
				if (c.store.flags(out_key) & tf_never) != 0 {
					continue
				}
			}
		}
		mut src_prop := PropertyInfo{}
		mut src_prop_found := false
		if has_h_rm && is_str_k {
			if sp := c.store.find_property_in_members(h_rm, k_atom) {
				src_prop = sp
				src_prop_found = true
			}
		} else if homomorphic_source != mem.nil_type_id && is_str_k {
			if sp := c.get_property_of_type(homomorphic_source, k_atom) {
				src_prop = sp
				src_prop_found = true
			}
		}
		mut val_ty := mem.nil_type_id
		if is_direct_indexed && is_str_k && src_prop_found {
			val_ty = if src_prop.is_optional() && !c.exact_optional_property_types() {
				c.get_optional_type(src_prop.prop_type, true)
			} else {
				src_prop.prop_type
			}
		} else if fast_tmpl_kind != 0 && is_str_k && src_prop_found {
			tp_val := if src_prop.is_optional() && !c.exact_optional_property_types() {
				c.get_optional_type(src_prop.prop_type, true)
			} else {
				src_prop.prop_type
			}
			mut nn_val := mem.nil_type_id
			mut fell_back := false
			if fast_tmpl_cond_nn {
				if stripped := c.try_strip_nullish_union(tp_val, u32(tf_null | tf_undefined)) {
					nn_val = stripped
				} else {
					fell_back = true
					if mapper == nil_mapper_id {
						mapper = c.store.create_simple_type_mapper(tp_ty, k_ty)
					}
					val_ty = c.instantiate_type(tmpl_ty, mapper)
				}
			} else if !c.has_nullish_for_non_nullable(src_prop.prop_type) {
				nn_val = src_prop.prop_type
			} else {
				nn_val = c.get_non_nullable_type(tp_val)
			}
			if !fell_back {
				if fast_tmpl_kind == 1 {
					val_ty = nn_val
				} else {
					mut abuf := [1]mem.TypeId{init: nn_val}
					arr_ty := c.store.create_type_reference(fast_arr_target, ptr_view(unsafe {
						&abuf[0]
					}, 1))
					val_ty = c.get_union_type_2(tp_val, arr_ty)
				}
			}
		} else if !tmpl_needs_inst {
			val_ty = tmpl_ty
		} else {
			if mapper == nil_mapper_id {
				mapper = c.store.create_simple_type_mapper(tp_ty, k_ty)
			}
			val_ty = c.instantiate_type(tmpl_ty, mapper)
		}
		// If template was `Source[K]` and homomorphic, inherit optional/readonly from source property
		mut is_opt := false
		mut is_ro := false
		if src_prop_found {
			is_opt = src_prop.is_optional()
			is_ro = src_prop.is_readonly()
		}
		if (mod_bits & 1) != 0 {
			is_ro = true
		} else if (mod_bits & 2) != 0 {
			is_ro = false
		}
		if (mod_bits & 4) != 0 {
			is_opt = true
		} else if (mod_bits & 8) != 0 {
			is_opt = false
		}

		if (c.store.flags(out_key) & tf_string_literal) != 0 {
			p_item := make_simple_prop(mem.AtomId(c.store.get(out_key).scalar0),
				nil_global_symbol_id, val_ty, pack_prop_flags(is_opt, is_ro, false,
					false, false, false, false), mem.nil_file_id, mem.nil_node_id)
			if !use_h_props {
				if s_props_n < 16 {
					s_props[s_props_n] = p_item
					s_props_n++
				} else {
					use_h_props = true
					h_props = []PropertyInfo{cap: if name_ty == mem.nil_type_id && key_members.len > 16 {
						key_members.len
					} else {
						32
					}}
					for pi in 0 .. 16 {
						h_props << s_props[pi]
					}
					h_props << p_item
				}
			} else {
				h_props << p_item
			}
		} else if (c.store.flags(out_key) & (tf_string | tf_number | tf_es_symbol)) != 0 {
			ok_f := c.store.flags(out_key)
			if (ok_f & tf_number) != 0 {
				if name_ty == mem.nil_type_id && is_homomorphic && has_h_rm
					&& !h_rm.has_number_index && h_rm.has_string_index {
					continue
				}
				had_explicit_num_idx = true
			}
			eff_val_ty := if is_opt && c.strict_null_checks() {
				c.get_optional_type(val_ty, true)
			} else {
				val_ty
			}
			idx_item := IndexInfo{
				key_type:    out_key
				value_type:  eff_val_ty
				is_readonly: is_ro
			}
			if !use_h_indices {
				if s_indices_n < 2 {
					s_indices[s_indices_n] = idx_item
					s_indices_n++
				} else {
					use_h_indices = true
					h_indices = []IndexInfo{cap: 4}
					h_indices << s_indices[0]
					h_indices << s_indices[1]
					h_indices << idx_item
				}
			} else {
				h_indices << idx_item
			}
		}
	}
	if use_excl_set {
		excl_set.free()
	}
	has_indices := use_h_indices || s_indices_n > 0
	out_obj_flags := if !is_homomorphic && has_indices && !had_explicit_num_idx {
		of_anonymous | of_from_type_node
	} else {
		of_anonymous
	}
	props_view := if use_h_props {
		h_props
	} else if s_props_n == 0 {
		empty_view[PropertyInfo]()
	} else {
		ptr_view(unsafe { &s_props[0] }, s_props_n)
	}
	indices_view := if use_h_indices {
		h_indices
	} else if s_indices_n == 0 {
		empty_view[IndexInfo]()
	} else {
		ptr_view(unsafe { &s_indices[0] }, s_indices_n)
	}
	res_m := c.create_anonymous_object_type(props_view, empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), indices_view, out_obj_flags)
	unsafe {
		if use_h_props {
			h_props.free()
		}
		if use_h_indices {
			h_indices.free()
		}
		if has_extra_keys {
			extra_key_members.free()
		}
	}
	return res_m
}

@[noinline]
fn (mut c Checker) get_type_from_template_literal_type_node(node mem.NodeId) mem.TypeId {
	head := c.sf.tree.get_node_field_row(node, &ast.slot_head)
	spans := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_template_spans))
	mut parts := []mem.TypeId{}
	head_txt := c.sf.tree.literal_text(head)
	if head_txt != '' {
		parts << c.store.get_string_literal_type(head_txt, false)
	}
	for sp in spans {
		sp_ty := c.get_type_from_type_node(c.sf.tree.type_of(sp))
		lit := c.sf.tree.get_node_field_row(sp, &ast.slot_literal)
		lit_txt := c.sf.tree.literal_text(lit)
		parts << sp_ty
		if lit_txt != '' {
			parts << c.store.get_string_literal_type(lit_txt, false)
		}
	}
	return c.get_template_literal_type(parts)
}

pub fn (mut c Checker) get_template_literal_type(parts []mem.TypeId) mem.TypeId {
	// Expand Cartesian product of literal unions up to limit
	mut strs := ['']
	mut has_open := false
	for p in parts {
		if c.type_contains_type_parameter(p) || (c.store.flags(p) & (tf_string | tf_number | tf_big_int | tf_template_literal | tf_string_mapping)) != 0 {
			has_open = true
			break
		}
		members := c.get_union_members(p)
		mut next := []string{}
		for s in strs {
			for m in members {
				m_str := c.literal_to_template_text(m) or {
					has_open = true
					break
				}
				next << s + m_str
				if next.len > 256 {
					has_open = true
					break
				}
			}
			if has_open {
				break
			}
		}
		if has_open {
			unsafe {
				next.free()
			}
			break
		}
		unsafe {
			strs.free()
			strs = next
		}
	}
	if !has_open {
		mut lit_types := []mem.TypeId{cap: strs.len}
		for s in strs {
			lit_types << c.store.get_string_literal_type(s, false)
		}
		res_tl := c.get_union_type(lit_types)
		unsafe {
			lit_types.free()
			strs.free()
		}
		return res_tl
	}
	unsafe {
		strs.free()
	}
	ls, ln := c.store.alloc_type_list(parts)
	mut tp_bits := u8(5)
	for p in parts {
		tp_bits &= c.store.known_tp_var_mask(p)
		if tp_bits == 0 {
			break
		}
	}
	tl_tid := c.store.alloc_raw_type(TypeData{
		flags:   tf_template_literal
		kind:    .template_literal
		scalar0: ls
		scalar1: ln
	})
	if tp_bits != 0 {
		c.store.set_tp_var_bits(tl_tid, tp_bits)
	}
	return tl_tid
}

fn (c &Checker) literal_to_template_text(ty mem.TypeId) ?string {
	d := c.store.get(ty)
	if (d.flags & tf_string_literal) != 0 {
		return c.atom_text(mem.AtomId(d.scalar0))
	}
	if (d.flags & tf_number_literal) != 0 {
		return scanner.js_number_to_string(d.f64_val())
	}
	if (d.flags & tf_boolean_literal) != 0 {
		return if d.scalar0 != 0 { 'true' } else { 'false' }
	}
	if (d.flags & tf_big_int_literal) != 0 {
		return c.atom_text(mem.AtomId(d.scalar0))
	}
	if (d.flags & tf_undefined) != 0 {
		return 'undefined'
	}
	if (d.flags & tf_null) != 0 {
		return 'null'
	}
	return none
}

// ============================================================================
// Type Algebra: Union, Intersection, Keyof, IndexedAccess, Conditional, Instantiate
// ============================================================================

struct UnionBuildState {
mut:
	use_seen    bool
	has_string  bool
	has_number  bool
	has_boolean bool
}

@[direct_array_access; inline]
fn union_ring_index(len u32, t0 mem.TypeId, t1 mem.TypeId, t2 mem.TypeId, t3 mem.TypeId) int {
	mut h := u64(len) * u64(0x9e3779b97f4a7c15)
	h ^= u64(u32(t0)) * u64(0xbf58476d1ce4e5b9)
	h ^= u64(u32(t1)) * u64(0x94d049bb133111eb)
	h ^= u64(u32(t2)) * u64(0x517cc1b727220a95)
	h ^= u64(u32(t3)) * u64(0x2545f4914f6cdd1d)
	return int((h ^ (h >> 27)) & u64(union_ring_mask))
}

pub fn (mut c Checker) get_union_type(types []mem.TypeId) mem.TypeId {
	if types.len == 0 {
		return c.store.never_type
	}
	if types.len == 1 {
		return types[0]
	}
	if types.len == 2 {
		return c.get_union_type_2(types[0], types[1])
	}
	return c.get_union_type_ring_slow(types)
}

@[noinline]
fn (mut c Checker) get_union_type_ring_slow(types []mem.TypeId) mem.TypeId {
	if types.len == 2 {
		t0 := types[0]
		t1 := types[1]
		if !isnil(c.shared_sym_types) && c.shared_sym_types.tags[1] != 0 && c.worker_id >= 0
			&& u64(c.worker_id) < c.shared_sym_types.tags[2] {
			ring := unsafe { &UnionCallRing(voidptr(c.shared_sym_types.tags[1])) + c.worker_id }
			idx := union_ring_index(2, t0, t1, mem.nil_type_id, mem.nil_type_id)
			mut slot := unsafe { &ring.slots[idx] }
			if slot.len == 2 && slot.t0 == t0 && slot.t1 == t1 && slot.result != mem.nil_type_id {
				return slot.result
			}
			res := c.get_union_type_uncached(types)
			if res != c.store.error_type && res != mem.nil_type_id {
				slot.t0 = t0
				slot.t1 = t1
				slot.t2 = mem.nil_type_id
				slot.t3 = mem.nil_type_id
				slot.len = 2
				slot.result = res
			}
			return res
		}
		return c.get_union_type_uncached(types)
	}
	if (types.len == 3 || types.len == 4) && !isnil(c.shared_sym_types)
		&& c.shared_sym_types.tags[1] != 0 && c.worker_id >= 0
		&& u64(c.worker_id) < c.shared_sym_types.tags[2] {
		t0 := types[0]
		t1 := types[1]
		t2 := types[2]
		t3 := if types.len == 4 { types[3] } else { mem.nil_type_id }
		n32 := u32(types.len)
		ring := unsafe { &UnionCallRing(voidptr(c.shared_sym_types.tags[1])) + c.worker_id }
		idx := union_ring_index(n32, t0, t1, t2, t3)
		mut slot := unsafe { &ring.slots[idx] }
		if slot.len == n32 && slot.t0 == t0 && slot.t1 == t1 && slot.t2 == t2 && slot.t3 == t3
			&& slot.result != mem.nil_type_id {
			return slot.result
		}
		res := c.get_union_type_uncached(types)
		if res != c.store.error_type && res != mem.nil_type_id {
			slot.t0 = t0
			slot.t1 = t1
			slot.t2 = t2
			slot.t3 = t3
			slot.len = n32
			slot.result = res
		}
		return res
	}
	return c.get_union_type_uncached(types)
}

fn (mut c Checker) get_union_type_uncached(types []mem.TypeId) mem.TypeId {
	if types.len <= 16 {
		mut fast_ok := true
		for t in types {
			if t == mem.nil_type_id {
				continue
			}
			tf := c.store.flags(t)
			if (tf & (tf_union | tf_any | tf_unknown | tf_never | tf_boolean | tf_string | tf_number | tf_big_int | tf_es_symbol)) != 0 {
				fast_ok = false
				break
			}
		}
		if fast_ok {
			mut buf := [16]mem.TypeId{}
			mut fn_len := 0
			for t in types {
				if t == mem.nil_type_id {
					continue
				}
				reg := c.store.get_regular_type_of_literal_type(t)
				mut dup := false
				for i in 0 .. fn_len {
					if buf[i] == t || buf[i] == reg {
						dup = true
						break
					}
				}
				if !dup {
					buf[fn_len] = t
					fn_len++
				}
			}
			if fn_len == 0 {
				return c.store.never_type
			}
			if fn_len == 1 {
				return buf[0]
			}
			mut sl := ptr_view(unsafe { &buf[0] }, fn_len)
			if fn_len == 2 {
				m0, m1 := if c.union_member_less(sl[0], sl[1]) {
					sl[0], sl[1]
				} else {
					sl[1], sl[0]
				}
				return c.store.get_union_type_pair(m0, m1)
			}
			mut sk := [16]u64{}
			for i in 0 .. fn_len {
				sk[i] = c.union_sort_key(sl[i])
			}
			for i := 1; i < fn_len; i++ {
				key_t := sl[i]
				key_k := sk[i]
				mut j := i - 1
				for j >= 0 && c.union_keyed_less(key_k, key_t, sk[j], sl[j]) {
					sl[j + 1] = sl[j]
					sk[j + 1] = sk[j]
					j--
				}
				sl[j + 1] = key_t
				sk[j + 1] = key_k
			}
			return c.store.get_union_type_raw(sl, mem.nil_type_id)
		}
	}
	return c.get_union_type_uncached_heap(types)
}

@[direct_array_access]
fn union_member_cmp_cb(a mem.TypeId, b mem.TypeId, ctx voidptr) int {
	c := unsafe { &Checker(ctx) }
	ka := c.union_sort_key(a)
	kb := c.union_sort_key(b)
	if ka < kb {
		return -1
	}
	if ka > kb {
		return 1
	}
	return c.union_member_cmp(a, b)
}

@[direct_array_access; noinline]
fn (mut c Checker) merge_two_sorted_unions(u0_id mem.TypeId, u1_id mem.TypeId, total_len int) mem.TypeId {
	mv0 := c.store.union_members_view(u0_id)
	mv1 := c.store.union_members_view(u1_id)
	mut mask := u32(0)
	for mv in [mv0, mv1] {
		for m in mv {
			mf := c.store.flags(m)
			if (mf & (tf_string | tf_string_literal | tf_template_literal | tf_string_mapping | tf_number | tf_number_literal | tf_boolean | tf_boolean_literal)) != 0 {
				if (mf & tf_string) != 0 {
					mask |= 1
				} else if (mf & (tf_string_literal | tf_template_literal | tf_string_mapping)) != 0 {
					mask |= 2
				} else if (mf & tf_number) != 0 {
					mask |= 4
				} else if (mf & tf_number_literal) != 0 {
					mask |= 8
				} else if (mf & tf_boolean) != 0 {
					mask |= 16
				} else {
					mask |= 32
				}
			}
		}
	}
	if (mask & 3) == 3 || (mask & 12) == 12 || (mask & 48) == 48 {
		return mem.nil_type_id
	}
	mut s_buf := [64]mem.TypeId{}
	mut h_buf := if total_len > 64 {
		[]mem.TypeId{len: total_len}
	} else {
		empty_view[mem.TypeId]()
	}
	mut out_ptr := unsafe {
		if total_len <= 64 { &s_buf[0] } else { &h_buf[0] }
	}
	mut out_len := 0
	mut i0 := 0
	mut i1 := 0
	mut prev := mem.nil_type_id
	mut has_prev := false
	p0 := unsafe { &mem.TypeId(mv0.data) }
	p1 := unsafe { &mem.TypeId(mv1.data) }
	mut has_ka := false
	mut has_kb := false
	mut ka := u64(0)
	mut kb := u64(0)
	for i0 < mv0.len && i1 < mv1.len {
		a := unsafe { p0[i0] }
		b := unsafe { p1[i1] }
		mut cmp_ab := 0
		if a != b {
			if !has_ka {
				ka = c.union_sort_key(a)
				has_ka = true
			}
			if !has_kb {
				kb = c.union_sort_key(b)
				has_kb = true
			}
			cmp_ab = if ka < kb {
				-1
			} else if ka > kb {
				1
			} else {
				c.union_member_cmp(a, b)
			}
		}
		mut pick := a
		if cmp_ab <= 0 {
			i0++
			has_ka = false
			if cmp_ab == 0 {
				i1++
				has_kb = false
			}
		} else {
			pick = b
			i1++
			has_kb = false
		}
		if !has_prev || pick != prev {
			unsafe {
				out_ptr[out_len] = pick
			}
			out_len++
			prev = pick
			has_prev = true
		}
	}
	for i0 < mv0.len {
		pick := unsafe { p0[i0] }
		i0++
		if !has_prev || pick != prev {
			unsafe {
				out_ptr[out_len] = pick
			}
			out_len++
			prev = pick
			has_prev = true
		}
	}
	for i1 < mv1.len {
		pick := unsafe { p1[i1] }
		i1++
		if !has_prev || pick != prev {
			unsafe {
				out_ptr[out_len] = pick
			}
			out_len++
			prev = pick
			has_prev = true
		}
	}
	res_m := if out_len == 0 {
		c.store.never_type
	} else if out_len == 1 {
		unsafe { out_ptr[0] }
	} else if out_len == 2 {
		c.store.get_union_type_pair(unsafe { out_ptr[0] }, unsafe { out_ptr[1] })
	} else {
		c.store.get_union_type_raw(ptr_view(out_ptr, out_len), mem.nil_type_id)
	}
	if total_len > 64 {
		unsafe {
			h_buf.free()
		}
	}
	return res_m
}

@[inline]
fn stack_type_id_buf(ptr &mem.TypeId) []mem.TypeId {
	return unsafe {
		array{
			data:         voidptr(ptr)
			len:          0
			cap:          64
			element_size: int(sizeof(mem.TypeId))
			flags:        .noscan_data | .nofree
		}
	}
}

@[inline]
fn free_union_buf(mut buf []mem.TypeId, stack_ptr voidptr) {
	if buf.data != stack_ptr && !isnil(buf.data) {
		unsafe {
			buf.flags.clear(.nofree)
			buf.free()
		}
	}
}

// Compact 64B recent-call slot overlaid in the upper half of c.union_l1 (slots 1024..2047).
// Lower half (slots 0..1023) holds 1024 x 16B UnionL1Slot entries; upper half holds 256 x 64B entries.
// Tail (slots 2048..7168) holds UnionLongCache (2-way 1024-slot exact cache + 16384-TypeId ring) for len 14..512.
const union_l1_pair_mask = u64(1023)
const union_l1_base_slots = 2048
const union_call_multi_slots = 256
const union_call_multi_max_len = 13
const union_long_slots = 1024
const union_long_arena_len = 16384
const union_long_min_len = 14
const union_long_max_len = 512
// UnionLongCache: 16B header + 1024*16B slots + 16384*4B arena = 81936B = 5121 * 16B UnionL1Slot.
const union_long_cache_l1_slots = 5121

struct UnionCallMultiSlot {
mut:
	len     u32
	hash    u32
	result  mem.TypeId
	members [union_call_multi_max_len]mem.TypeId
}

struct UnionLongSlot {
mut:
	hash   u32
	off    u32
	len    u32
	result mem.TypeId
}

struct UnionLongCache {
mut:
	arena_head u32
	pad0       u32
	pad1       u64
	slots      [union_long_slots]UnionLongSlot
	arena      [union_long_arena_len]mem.TypeId
}

@[inline]
fn (mut c Checker) ensure_union_l1_ex() &UnionL1Slot {
	if _unlikely_(isnil(c.union_l1)) {
		c.union_l1 = mem.alloc_noscan_array[UnionL1Slot](union_l1_base_slots +
			union_long_cache_l1_slots)
	}
	return c.union_l1
}

@[direct_array_access; inline]
fn union_seq_hash(types []mem.TypeId) u64 {
	mut mh := u64(types.len) * u64(0x9e37_79b9_7f4a_7c15)
	for t in types {
		mh = (mh ^ u64(u32(t))) * u64(0xbf58_476d_1ce4_e5b9)
		mh ^= mh >> 29
	}
	return mh
}

@[direct_array_access; noinline]
fn (mut c Checker) get_union_type_long_cached(types []mem.TypeId) mem.TypeId {
	mut ul1 := c.ensure_union_l1_ex()
	mut lc := unsafe { &UnionLongCache(voidptr(&ul1[union_l1_base_slots])) }
	mh := union_seq_hash(types)
	h32 := u32(mh ^ (mh >> 32))
	n := u32(types.len)
	idx := int(mh & u64(union_long_slots - 2))
	s0 := unsafe { &lc.slots[idx] }
	if s0.len == n && s0.hash == h32 && s0.result != mem.nil_type_id
		&& s0.off + n <= lc.arena_head && !isnil(types.data) {
		if unsafe { C.memcmp(&lc.arena[s0.off], types.data, uint(n) * sizeof(mem.TypeId)) } == 0 {
			return s0.result
		}
	}
	s1 := unsafe { &lc.slots[idx + 1] }
	if s1.len == n && s1.hash == h32 && s1.result != mem.nil_type_id
		&& s1.off + n <= lc.arena_head && !isnil(types.data) {
		if unsafe { C.memcmp(&lc.arena[s1.off], types.data, uint(n) * sizeof(mem.TypeId)) } == 0 {
			return s1.result
		}
	}
	res := c.get_union_type_uncached_heap_body(types)
	if res != mem.nil_type_id && res != c.store.error_type && res != c.store.resolving_type
		&& !isnil(types.data) {
		if lc.arena_head + n > u32(union_long_arena_len) {
			unsafe {
				C.memset(&lc.slots[0], 0, uint(union_long_slots) * sizeof(UnionLongSlot))
			}
			lc.arena_head = 0
		}
		off := lc.arena_head
		unsafe {
			C.memcpy(&lc.arena[off], types.data, uint(n) * sizeof(mem.TypeId))
		}
		lc.arena_head = off + n
		mut w0 := unsafe { &lc.slots[idx] }
		mut w1 := unsafe { &lc.slots[idx + 1] }
		mut dst := if w0.len == 0 {
			w0
		} else if w1.len == 0 {
			w1
		} else if ((mh >> 16) & 1) == 0 {
			w0
		} else {
			w1
		}
		dst.hash = h32
		dst.off = off
		dst.len = n
		dst.result = res
	}
	return res
}

@[direct_array_access; noinline]
fn (mut c Checker) get_union_type_uncached_heap(types []mem.TypeId) mem.TypeId {
	min_mc_len := if c.store.shared { 5 } else { 2 }
	if types.len >= min_mc_len && types.len <= union_call_multi_max_len {
		mut ul1 := c.ensure_union_l1_ex()
		mh := union_seq_hash(types)
		h32 := u32(mh ^ (mh >> 32))
		mut mslot := unsafe {
			&UnionCallMultiSlot(voidptr(&ul1[1024])) + int(mh & u64(union_call_multi_slots - 1))
		}
		if mslot.len == u32(types.len) && mslot.hash == h32 && mslot.result != mem.nil_type_id {
			mut matched := true
			for i in 0 .. types.len {
				if mslot.members[i] != types[i] {
					matched = false
					break
				}
			}
			if matched {
				return mslot.result
			}
		}
		res_mc := c.get_union_type_uncached_heap_body(types)
		if res_mc != mem.nil_type_id && res_mc != c.store.error_type
			&& res_mc != c.store.resolving_type {
			mslot.len = u32(types.len)
			mslot.hash = h32
			mslot.result = res_mc
			for i in 0 .. types.len {
				mslot.members[i] = types[i]
			}
		}
		return res_mc
	}
	if types.len >= union_long_min_len && types.len <= union_long_max_len {
		return c.get_union_type_long_cached(types)
	}
	return c.get_union_type_uncached_heap_body(types)
}

@[noinline]
fn (mut c Checker) get_union_type_uncached_heap_body(types []mem.TypeId) mem.TypeId {
	if types.len >= 2 && types.len <= 32 {
		mut all_unions_ok := true
		mut total_len := 0
		mut has_any_fast := false
		mut has_unknown_fast := false
		mut has_str_f := false
		mut has_num_f := false
		mut has_bool_f := false
		mut has_str_lit_f := false
		mut has_num_lit_f := false
		mut has_bool_lit_f := false
		mut runs_cnt := 0
		mut u0_id := mem.nil_type_id
		mut u1_id := mem.nil_type_id
		for t in types {
			if t == mem.nil_type_id {
				continue
			}
			f := c.store.flags(t)
			if (f & tf_never) != 0 {
				continue
			}
			if (f & tf_any) != 0 {
				if t == c.store.error_type {
					return c.store.error_type
				}
				has_any_fast = true
				continue
			}
			if (f & tf_unknown) != 0 {
				has_unknown_fast = true
				continue
			}
			if (f & tf_union) == 0 {
				all_unions_ok = false
				break
			}
			mv := c.store.union_members_view(t)
			if mv.len == 0 || isnil(mv.data) {
				if mv.len > 0 {
					all_unions_ok = false
					break
				}
				continue
			}
			total_len += mv.len
			if total_len > max_union_size {
				all_unions_ok = false
				break
			}
			if runs_cnt == 0 {
				u0_id = t
			} else if runs_cnt == 1 {
				u1_id = t
			}
			runs_cnt++
		}
		if has_any_fast {
			return c.store.any_type
		}
		if has_unknown_fast {
			return c.store.unknown_type
		}
		if all_unions_ok && runs_cnt == 2 && total_len >= 12 {
			res_m := c.merge_two_sorted_unions(u0_id, u1_id, total_len)
			if res_m != mem.nil_type_id {
				return res_m
			}
		}
		if all_unions_ok && runs_cnt >= 2 && total_len >= 12 {
			mut runs := [32]UnionRunSpan{}
			mut s_items := [64]mem.TypeId{}
			s_items_ptr := unsafe { voidptr(&s_items[0]) }
			mut items := if total_len <= 64 {
				stack_type_id_buf(unsafe { &s_items[0] })
			} else {
				[]mem.TypeId{cap: total_len}
			}
			mut r_i := 0
			for t in types {
				if t == mem.nil_type_id {
					continue
				}
				f := c.store.flags(t)
				if (f & (tf_never | tf_union)) != tf_union {
					continue
				}
				mv := c.store.union_members_view(t)
				if mv.len == 0 {
					continue
				}
				runs[r_i] = UnionRunSpan{
					start: u32(items.len)
					len:   u32(mv.len)
				}
				r_i++
				for m in mv {
					mf := c.store.flags(m)
					if (mf & (tf_string | tf_string_literal | tf_template_literal | tf_string_mapping | tf_number | tf_number_literal | tf_boolean | tf_boolean_literal)) != 0 {
						if (mf & tf_string) != 0 {
							has_str_f = true
						} else if (mf & (tf_string_literal | tf_template_literal | tf_string_mapping)) != 0 {
							has_str_lit_f = true
						} else if (mf & tf_number) != 0 {
							has_num_f = true
						} else if (mf & tf_number_literal) != 0 {
							has_num_lit_f = true
						} else if (mf & tf_boolean) != 0 {
							has_bool_f = true
						} else if (mf & tf_boolean_literal) != 0 {
							has_bool_lit_f = true
						}
					}
					items << m
				}
			}
			if !(has_str_f && has_str_lit_f) && !(has_num_f && has_num_lit_f)
				&& !(has_bool_f && has_bool_lit_f) {
				mut s_merged := [64]mem.TypeId{}
				s_merged_ptr := unsafe { voidptr(&s_merged[0]) }
				mut merged := if items.len <= 64 {
					stack_type_id_buf(unsafe { &s_merged[0] })
				} else {
					[]mem.TypeId{cap: items.len}
				}
				merge_sorted_union_runs(ptr_view(unsafe { &runs[0] }, runs_cnt), items,
					union_member_cmp_cb, voidptr(c), mut merged)
				free_union_buf(mut items, s_items_ptr)
				res_m := if merged.len == 0 {
					c.store.never_type
				} else if merged.len == 1 {
					merged[0]
				} else if merged.len == 2 {
					c.store.get_union_type_pair(merged[0], merged[1])
				} else {
					c.store.get_union_type_raw(merged, mem.nil_type_id)
				}
				free_union_buf(mut merged, s_merged_ptr)
				return res_m
			}
			free_union_buf(mut items, s_items_ptr)
		}
	}
	mut s_flat := [64]mem.TypeId{}
	s_flat_ptr := unsafe { voidptr(&s_flat[0]) }
	mut flat := if types.len <= 64 {
		stack_type_id_buf(unsafe { &s_flat[0] })
	} else {
		[]mem.TypeId{cap: types.len}
	}
	mut ubs := UnionBuildState{}
	mut has_any := false
	mut has_unknown := false
	for t in types {
		if t == mem.nil_type_id {
			continue
		}
		f := c.store.flags(t)
		if (f & tf_never) != 0 {
			continue
		}
		if (f & tf_any) != 0 {
			if t == c.store.error_type {
				free_union_buf(mut flat, s_flat_ptr)
				return c.store.error_type
			}
			has_any = true
			continue
		}
		if (f & tf_unknown) != 0 {
			has_unknown = true
			continue
		}
		if (f & tf_union) != 0 {
			d := c.store.get(t)
			if flat.len == 0 && d.scalar1 > 0 && d.scalar1 <= max_union_size {
				mv := c.store.union_members_view(t)
				if !isnil(mv.data) && mv.len > 0 {
					for m in mv {
						mf := c.store.flags(m)
						if (mf & tf_string) != 0 {
							ubs.has_string = true
						} else if (mf & tf_number) != 0 {
							ubs.has_number = true
						} else if (mf & tf_boolean) != 0 {
							ubs.has_boolean = true
						}
						flat << m
					}
				} else {
					for i in 0 .. d.scalar1 {
						m := c.store.type_list_at(d.scalar0 + i)
						mf := c.store.flags(m)
						if (mf & tf_string) != 0 {
							ubs.has_string = true
						} else if (mf & tf_number) != 0 {
							ubs.has_number = true
						} else if (mf & tf_boolean) != 0 {
							ubs.has_boolean = true
						}
						flat << m
					}
				}
			} else {
				mv := c.store.union_members_view(t)
				if !isnil(mv.data) && mv.len > 0 {
					for m in mv {
						c.add_type_to_union_fast(mut flat, mut ubs, m)
					}
				} else {
					for i in 0 .. d.scalar1 {
						c.add_type_to_union_fast(mut flat, mut ubs, c.store.type_list_at(d.scalar0 + i))
					}
				}
			}
		} else {
			c.add_type_to_union_fast(mut flat, mut ubs, t)
		}
		if flat.len > max_union_size {
			free_union_buf(mut flat, s_flat_ptr)
			c.rules.note_limit()
			c.error_at_node(mem.nil_node_id, 2590)
			return c.store.error_type
		}
	}
	if has_any {
		free_union_buf(mut flat, s_flat_ptr)
		return c.store.any_type
	}
	if has_unknown {
		free_union_buf(mut flat, s_flat_ptr)
		return c.store.unknown_type
	}
	if flat.len == 0 {
		free_union_buf(mut flat, s_flat_ptr)
		return c.store.never_type
	}
	if flat.len == 1 {
		r0 := flat[0]
		free_union_buf(mut flat, s_flat_ptr)
		return r0
	}
	// Canonical deterministic sort so union ordering matches across 1T, 4T, and --fast
	if flat.len <= 16 {
		mut sk := [16]u64{}
		for i in 0 .. flat.len {
			sk[i] = c.union_sort_key(flat[i])
		}
		for i := 1; i < flat.len; i++ {
			key_t := flat[i]
			key_k := sk[i]
			mut j := i - 1
			for j >= 0 && c.union_keyed_less(key_k, key_t, sk[j], flat[j]) {
				flat[j + 1] = flat[j]
				sk[j + 1] = sk[j]
				j--
			}
			flat[j + 1] = key_t
			sk[j + 1] = key_k
		}
		res_u := c.store.get_union_type_raw(flat, mem.nil_type_id)
		free_union_buf(mut flat, s_flat_ptr)
		return res_u
	}
	mut s_keys := [64]u64{}
	mut h_keys := if flat.len > 64 {
		[]u64{len: flat.len}
	} else {
		empty_view[u64]()
	}
	mut keys_ptr := unsafe {
		if flat.len <= 64 { &s_keys[0] } else { &h_keys[0] }
	}
	mut run_starts := [32]int{}
	mut run_cnt := 1
	run_starts[0] = 0
	unsafe {
		keys_ptr[0] = c.union_sort_key(flat[0])
		for i := 1; i < flat.len; i++ {
			ki := c.union_sort_key(flat[i])
			keys_ptr[i] = ki
			kp := keys_ptr[i - 1]
			if ki < kp || (ki == kp && c.union_member_less(flat[i], flat[i - 1])) {
				if run_cnt < 32 {
					run_starts[run_cnt] = i
				}
				run_cnt++
			}
		}
	}
	if run_cnt > 1 && run_cnt <= 32 {
		mut spans := [32]UnionRunSpan{}
		for r in 0 .. run_cnt {
			s0 := run_starts[r]
			e0 := if r + 1 < run_cnt { run_starts[r + 1] } else { flat.len }
			spans[r] = UnionRunSpan{
				start: u32(s0)
				len:   u32(e0 - s0)
			}
		}
		mut s_merged := [64]mem.TypeId{}
		s_merged_ptr := unsafe { voidptr(&s_merged[0]) }
		mut merged := if flat.len <= 64 {
			stack_type_id_buf(unsafe { &s_merged[0] })
		} else {
			[]mem.TypeId{cap: flat.len}
		}
		merge_sorted_union_runs(ptr_view(unsafe { &spans[0] }, run_cnt), flat, union_member_cmp_cb,
			voidptr(c), mut merged)
		if flat.len > 64 {
			unsafe {
				h_keys.free()
			}
		}
		free_union_buf(mut flat, s_flat_ptr)
		res_u := c.store.get_union_type_raw(merged, mem.nil_type_id)
		free_union_buf(mut merged, s_merged_ptr)
		return res_u
	}
	if run_cnt > 1 {
		c.sort_union_members_qsort_keys(mut flat, keys_ptr, 0, flat.len - 1)
	}
	if flat.len > 64 {
		unsafe {
			h_keys.free()
		}
	}
	res_u := c.store.get_union_type_raw(flat, mem.nil_type_id)
	free_union_buf(mut flat, s_flat_ptr)
	return res_u
}

@[inline]
fn inline_str_less(a string, b string) bool {
	n := if a.len < b.len { a.len } else { b.len }
	for i in 0 .. n {
		if unsafe { a.str[i] != b.str[i] } {
			return unsafe { a.str[i] < b.str[i] }
		}
	}
	return a.len < b.len
}

@[inline]
fn f64_sort_key_48(v f64) u64 {
	if v != v {
		return u64(0xffff_ffff_ffff)
	}
	nv := if v == 0.0 { 0.0 } else { v }
	bits := f64_to_bits(nv)
	ordered := if (bits & (u64(1) << 63)) != 0 {
		~bits
	} else {
		bits ^ (u64(1) << 63)
	}
	return ordered >> 16
}

@[noinline]
fn object_flags_sort_bucket_slow(of ObjectFlags) u64 {
	// Strictly ascending anchor table covering hot .object flag sets;
	// odd buckets are exact flag matches (safe to pack secondary sort keys).
	if of < of_anonymous {
		return 0
	}
	if of == of_anonymous {
		return 1
	}
	if of < (of_anonymous | of_instantiated) {
		return 2
	}
	if of == (of_anonymous | of_instantiated) {
		return 3
	}
	if of < (of_anonymous | of_members_resolved) {
		return 4
	}
	if of == (of_anonymous | of_members_resolved) {
		return 5
	}
	if of < (of_anonymous | of_instantiated | of_members_resolved) {
		return 6
	}
	if of == (of_anonymous | of_instantiated | of_members_resolved) {
		return 7
	}
	if of < (of_anonymous | of_object_literal | of_members_resolved) {
		return 8
	}
	if of == (of_anonymous | of_object_literal | of_members_resolved) {
		return 9
	}
	if of < (of_anonymous | of_object_literal | of_fresh_literal | of_members_resolved) {
		return 10
	}
	if of == (of_anonymous | of_object_literal | of_fresh_literal | of_members_resolved) {
		return 11
	}
	if of < (of_members_resolved | of_single_signature_type) {
		return 12
	}
	if of == (of_members_resolved | of_single_signature_type) {
		return 13
	}
	if of < (of_anonymous | of_members_resolved | of_single_signature_type) {
		return 14
	}
	if of == (of_anonymous | of_members_resolved | of_single_signature_type) {
		return 15
	}
	if of < (of_anonymous | of_instantiated | of_members_resolved | of_single_signature_type) {
		return 16
	}
	if of == (of_anonymous | of_instantiated | of_members_resolved | of_single_signature_type) {
		return 17
	}
	return 18
}

@[inline]
fn object_flags_sort_bucket(of ObjectFlags) u64 {
	if of == (of_anonymous | of_members_resolved | of_single_signature_type) {
		return 15
	}
	if of == (of_anonymous | of_instantiated | of_members_resolved | of_single_signature_type) {
		return 17
	}
	if of == (of_anonymous | of_members_resolved) {
		return 5
	}
	return object_flags_sort_bucket_slow(of)
}

@[noinline]
fn (c &Checker) union_sort_key_tr_arg0_complex(arg0 mem.TypeId, da0 &TypeData) u64 {
	mut ak := u64(0)
	match da0.kind {
		.object {
			if da0.flags != tf_object {
				ak |= (if da0.flags < tf_object { u64(0) } else { u64(3) }) << 23
			} else if da0.symbol != nil_global_symbol_id || da0.scalar1 != 0 {
				ak |= u64(2) << 23
			} else {
				bkt0 := object_flags_sort_bucket(da0.object_flags)
				ak |= (u64(1) << 23) | (bkt0 << 18)
				if (bkt0 & 1) != 0 {
					if (da0.object_flags & of_single_signature_type) != 0 {
						if da0.scalar0 != 0 {
							s0 := c.store.get_sig(mem.SignatureId(da0.scalar0))
							f0_c := if u32(s0.file_id) > 0x3fff {
								u32(0x3fff)
							} else {
								u32(s0.file_id)
							}
							d0_c := u32(s0.decl_node) >> 12
							d0_cl := if d0_c > 0x0f { u32(0x0f) } else { d0_c }
							ak |= (u64(f0_c) << 4) | u64(d0_cl)
						}
					} else if da0.type0 != mem.nil_type_id {
						ak |= u64(1) << 17
					} else {
						a0_c := u32(arg0) >> 4
						ak |= u64(if a0_c > 0x0001_ffff { u32(0x0001_ffff) } else { a0_c })
					}
				}
			}
		}
		.union, .intersection, .tuple {
			exp_f := if da0.kind == .union {
				tf_union
			} else if da0.kind == .intersection {
				tf_intersection
			} else {
				tf_object
			}
			if da0.flags != exp_f {
				ak |= (if da0.flags < exp_f { u64(0) } else { u64(3) }) << 23
			} else if da0.symbol != nil_global_symbol_id {
				ak |= u64(2) << 23
			} else {
				sc0_c := if da0.scalar1 > 0x007f_ffff { u32(0x007f_ffff) } else { da0.scalar1 }
				ak |= (u64(1) << 23) | u64(sc0_c)
			}
		}
		else {}
	}
	return ak
}

@[inline]
fn (c &Checker) union_sort_key(a mem.TypeId) u64 {
	ta := c.store.get(a)
	// TypeKind has 20 variants (0..19), fitting in 5 bits (63..59).
	hi := u64(u8(ta.kind)) << 59
	match ta.kind {
		.intrinsic {
			return hi | u64(u8(ta.intrinsic))
		}
		.literal {
			lhi := hi | (u64(u8(ta.literal_kind)) << 48)
			match ta.literal_kind {
				.string, .big_int {
					s := c.atom_text(mem.AtomId(ta.scalar0))
					mut acc := u64(0)
					limit := if s.len < 6 { s.len } else { 6 }
					for i in 0 .. limit {
						acc |= u64(unsafe { s.str[i] }) << u32((5 - i) * 8)
					}
					return lhi | acc
				}
				.number {
					return lhi | f64_sort_key_48(ta.f64_val())
				}
				.boolean {
					return lhi | u64(ta.scalar0 & 1)
				}
				.enum_literal {
					return lhi | u64(u32(ta.symbol))
				}
				else {
					return lhi
				}
			}
		}
		.type_parameter, .interface {
			return hi | u64(u32(ta.symbol))
		}
		.object {
			if ta.flags != tf_object {
				tag := if ta.flags < tf_object { u64(0) } else { u64(3) }
				sym_c := if u32(ta.symbol) > 0xffff { u32(0xffff) } else { u32(ta.symbol) }
				sc_c := if ta.scalar1 > 0x01ff { u32(0x01ff) } else { ta.scalar1 }
				return hi | (tag << 54) | (u64(ta.flags & 0x1fff_ffff) << 25) | (u64(sym_c) << 9) | u64(sc_c)
			}
			if ta.symbol != nil_global_symbol_id || ta.scalar1 != 0 {
				sc_c := if ta.scalar1 > 0x003f_ffff { u32(0x003f_ffff) } else { ta.scalar1 }
				return hi | (u64(2) << 54) | (u64(u32(ta.symbol)) << 22) | u64(sc_c)
			}
			bkt := object_flags_sort_bucket(ta.object_flags)
			base := hi | (u64(1) << 54) | (bkt << 49)
			if (bkt & 1) == 0 {
				of_c := if ta.object_flags >= 0x8000_0000 {
					u64(0x7fff_ffff)
				} else {
					u64(ta.object_flags)
				}
				return base | (of_c << 18)
			}
			if (ta.object_flags & of_single_signature_type) != 0 {
				if ta.scalar0 == 0 {
					return base
				}
				sa := c.store.get_sig(mem.SignatureId(ta.scalar0))
				fid_c := if u32(sa.file_id) > 0xffff { u32(0xffff) } else { u32(sa.file_id) }
				dn_c := if u32(sa.decl_node) > 0x03ff_ffff {
					u32(0x03ff_ffff)
				} else {
					u32(sa.decl_node)
				}
				pl_c := if sa.params_len > 0x7f { u32(0x7f) } else { sa.params_len }
				return base | (u64(fid_c) << 33) | (u64(dn_c) << 7) | u64(pl_c)
			}
			if ta.type0 == mem.nil_type_id {
				return base | u64(u32(a))
			}
			dt0 := c.store.get(ta.type0)
			mut t0k := (u64(1) << 32) | (u64(u8(dt0.kind)) << 27)
			if dt0.kind == .type_reference {
				sa0 := if dt0.symbol != nil_global_symbol_id {
					dt0.symbol
				} else if dt0.type0 != mem.nil_type_id {
					c.store.get(dt0.type0).symbol
				} else {
					nil_global_symbol_id
				}
				sa0_c := if u32(sa0) > 0x003f_ffff { u32(0x003f_ffff) } else { u32(sa0) }
				sc0_c := if dt0.scalar1 > 0x1f { u32(0x1f) } else { dt0.scalar1 }
				t0k |= (u64(sa0_c) << 5) | u64(sc0_c)
			}
			return base | t0k
		}
		.type_reference {
			sa := if ta.symbol != nil_global_symbol_id {
				ta.symbol
			} else if ta.type0 != mem.nil_type_id {
				c.store.get(ta.type0).symbol
			} else {
				nil_global_symbol_id
			}
			sa_c := if u32(sa) > 0x003f_ffff { u32(0x003f_ffff) } else { u32(sa) }
			sc_c := if ta.scalar1 > 15 { u32(15) } else { ta.scalar1 }
			mut sub := (u64(sa_c) << 37) | (u64(sc_c) << 33)
			if ta.scalar1 >= 1 {
				arg0 := c.store.type_list_at(ta.scalar0)
				da0 := c.store.get(arg0)
				mut ak := u64(u8(da0.kind)) << 28
				match da0.kind {
					.intrinsic {
						ak |= u64(u8(da0.intrinsic)) << 23
						if ta.scalar1 >= 2 {
							arg1 := c.store.type_list_at(ta.scalar0 + 1)
							da1 := c.store.get(arg1)
							ak |= u64(u8(da1.kind)) << 18
							match da1.kind {
								.intrinsic {
									ak |= u64(u8(da1.intrinsic)) << 13
								}
								.literal {
									ak |= u64(u8(da1.literal_kind)) << 15
									match da1.literal_kind {
										.string, .big_int {
											s1 := c.atom_text(mem.AtomId(da1.scalar0))
											if s1.len >= 1 {
												ak |= u64(unsafe { s1.str[0] }) << 7
											}
											if s1.len >= 2 {
												ak |= u64(unsafe { s1.str[1] }) >> 1
											}
										}
										.number {
											ak |= f64_sort_key_48(da1.f64_val()) >> 33
										}
										.boolean {
											ak |= u64(da1.scalar0 & 1)
										}
										.enum_literal {
											sa1_e := u32(da1.symbol) >> 7
											ak |= u64(if sa1_e > 0x7fff {
												u32(0x7fff)
											} else {
												sa1_e
											})
										}
										else {}
									}
								}
								.type_parameter, .interface {
									sym1_c := u32(da1.symbol) >> 4
									ak |= u64(if sym1_c > 0x0003_ffff {
										u32(0x0003_ffff)
									} else {
										sym1_c
									})
								}
								.type_reference {
									sa1 := if da1.symbol != nil_global_symbol_id {
										da1.symbol
									} else if da1.type0 != mem.nil_type_id {
										c.store.get(da1.type0).symbol
									} else {
										nil_global_symbol_id
									}
									sa1_c := u32(sa1) >> 4
									ak |= u64(if sa1_c > 0x0003_ffff {
										u32(0x0003_ffff)
									} else {
										sa1_c
									})
								}
								else {}
							}
						}
					}
					.literal {
						ak |= u64(u8(da0.literal_kind)) << 20
						match da0.literal_kind {
							.string, .big_int {
								s := c.atom_text(mem.AtomId(da0.scalar0))
								if s.len >= 1 {
									ak |= u64(unsafe { s.str[0] }) << 12
								}
								if s.len >= 2 {
									ak |= u64(unsafe { s.str[1] }) << 4
								}
							}
							.number {
								ak |= f64_sort_key_48(da0.f64_val()) >> 28
							}
							.boolean {
								ak |= u64(da0.scalar0 & 1)
							}
							else {}
						}
					}
					.type_parameter, .interface {
						sym0_c := if u32(da0.symbol) > 0x01ff_ffff {
							u32(0x01ff_ffff)
						} else {
							u32(da0.symbol)
						}
						ak |= u64(sym0_c)
					}
					.type_reference {
						sa0 := if da0.symbol != nil_global_symbol_id {
							da0.symbol
						} else if da0.type0 != mem.nil_type_id {
							c.store.get(da0.type0).symbol
						} else {
							nil_global_symbol_id
						}
						sa0_c := if u32(sa0) > 0x003f_ffff {
							u32(0x003f_ffff)
						} else {
							u32(sa0)
						}
						sc0_c := if da0.scalar1 > 15 { u32(15) } else { da0.scalar1 }
						ak |= (u64(sa0_c) << 6) | (u64(sc0_c) << 2)
					}
					.object, .union, .intersection, .tuple {
						ak |= c.union_sort_key_tr_arg0_complex(arg0, da0)
					}
					else {}
				}
				sub |= ak
			}
			return hi | sub
		}
		else {
			sym_c := if u32(ta.symbol) > 0xffff { u32(0xffff) } else { u32(ta.symbol) }
			sc_c := if ta.scalar1 > 0x7ff { u32(0x7ff) } else { ta.scalar1 }
			return hi | (u64(ta.flags & 0x1fff_ffff) << 27) | (u64(sym_c) << 11) | u64(sc_c)
		}
	}
}

@[inline]
fn (c &Checker) union_keyed_less(ka u64, ta mem.TypeId, kb u64, tb mem.TypeId) bool {
	if ka != kb {
		return ka < kb
	}
	return c.union_member_less(ta, tb)
}

@[noinline]
fn (c &Checker) sort_union_members_qsort_keys(mut arr []mem.TypeId, keys &u64, lo_in int, hi_in int) {
	mut lo := lo_in
	mut hi := hi_in
	for lo < hi {
		if hi - lo <= 16 {
			for i := lo + 1; i <= hi; i++ {
				key_t := arr[i]
				key_k := unsafe { keys[i] }
				mut j := i - 1
				for j >= lo && c.union_keyed_less(key_k, key_t, unsafe { keys[j] }, arr[j]) {
					arr[j + 1] = arr[j]
					unsafe {
						keys[j + 1] = keys[j]
					}
					j--
				}
				arr[j + 1] = key_t
				unsafe {
					keys[j + 1] = key_k
				}
			}
			return
		}
		mid := lo + (hi - lo) / 2
		pivot_t := arr[mid]
		pivot_k := unsafe { keys[mid] }
		mut i := lo
		mut j := hi
		for i <= j {
			for c.union_keyed_less(unsafe { keys[i] }, arr[i], pivot_k, pivot_t) {
				i++
			}
			for c.union_keyed_less(pivot_k, pivot_t, unsafe { keys[j] }, arr[j]) {
				j--
			}
			if i <= j {
				tmp_t := arr[i]
				arr[i] = arr[j]
				arr[j] = tmp_t
				unsafe {
					tmp_k := keys[i]
					keys[i] = keys[j]
					keys[j] = tmp_k
				}
				i++
				j--
			}
		}
		if j - lo < hi - i {
			if lo < j {
				c.sort_union_members_qsort_keys(mut arr, keys, lo, j)
			}
			lo = i
		} else {
			if i < hi {
				c.sort_union_members_qsort_keys(mut arr, keys, i, hi)
			}
			hi = j
		}
	}
}

@[noinline]
fn (c &Checker) union_cmp_struct_top(a mem.TypeId, b mem.TypeId) int {
	if a == b {
		return 0
	}
	lo_id, hi_id, swapped := if a < b { a, b, false } else { b, a, true }
	mut wc := unsafe { &WorkerShadowCache(nil) }
	mut lkey := u64(0)
	mut lidx := 0
	can_slot := c.worker_id >= 0 && c.worker_id < 64 && u32(hi_id) < 0x8000_0000
	if can_slot {
		lkey = (u64(u32(lo_id)) << 31) | u64(u32(hi_id))
		lidx = int(((lkey * u64(0x9e37_79b9_7f4a_7c15)) >> worker_long_cmp_shift) & u64(worker_long_cmp_slots - 2))
		wc = unsafe { c.store.get_worker_cycle_cache(c.worker_id) }
		if !isnil(wc) {
			e0 := wc.long_cmp[lidx]
			if (e0 & long_cmp_key_mask) == lkey {
				cached := int(e0 >> 62) - 2
				return if swapped { -cached } else { cached }
			}
			e1 := wc.long_cmp[lidx + 1]
			if (e1 & long_cmp_key_mask) == lkey {
				cached := int(e1 >> 62) - 2
				return if swapped { -cached } else { cached }
			}
		}
	}
	mut steps := 0
	res := c.union_cmp_struct_slow_counted(lo_id, hi_id, 0, mut &steps)
	if steps > 64 && can_slot {
		ta := c.store.get(lo_id)
		can_cache := ta.kind in [.union, .intersection, .tuple, .conditional, .object]
			|| (ta.kind == .type_reference && ta.scalar1 >= 1)
		if can_cache {
			if isnil(wc) {
				mut st := unsafe { c.store }
				wc = st.ensure_worker_shadow_cache(c.worker_id) or {
					unsafe { &WorkerShadowCache(nil) }
				}
			}
			if !isnil(wc) {
				dst_idx := if wc.long_cmp[lidx] == 0 {
					lidx
				} else if wc.long_cmp[lidx + 1] == 0 {
					lidx + 1
				} else if ((lkey >> 16) & 1) == 0 {
					lidx
				} else {
					lidx + 1
				}
				wc.long_cmp[dst_idx] = (u64(u32(res + 2)) << 62) | lkey
			}
		}
	}
	return if swapped { -res } else { res }
}

@[noinline]
fn (c &Checker) union_cmp_type_lists_slow(sa u32, sb u32, n u32, depth int, mut steps &int) int {
	for i in 0 .. n {
		ma := c.store.type_list_at(sa + i)
		mb := c.store.type_list_at(sb + i)
		if ma != mb {
			ci := c.union_cmp_struct_slow_counted(ma, mb, depth + 1, mut steps)
			if ci != 0 {
				return ci
			}
		}
	}
	return 0
}

@[noinline]
fn (c &Checker) union_cmp_tuple_elems_slow(sa u32, sb u32, n u32, depth int, mut steps &int) int {
	for i in 0 .. n {
		ea := c.store.tuple_elem_at(sa + i)
		eb := c.store.tuple_elem_at(sb + i)
		if ea.flags != eb.flags {
			return if ea.flags < eb.flags { -1 } else { 1 }
		}
		if ea.element_type != eb.element_type {
			ci := c.union_cmp_struct_slow_counted(ea.element_type, eb.element_type,
				depth + 1, mut steps)
			if ci != 0 {
				return ci
			}
		}
	}
	return 0
}

@[noinline]
fn (c &Checker) union_cmp_struct_slow_counted(a mem.TypeId, b mem.TypeId, depth int, mut steps &int) int {
	if a == b || depth >= 3 {
		return 0
	}
	unsafe {
		(*steps)++
	}
	ta := c.store.get(a)
	tb := c.store.get(b)
	if int(ta.kind) != int(tb.kind) {
		return if int(ta.kind) < int(tb.kind) { -1 } else { 1 }
	}
	match ta.kind {
		.intrinsic {
			if int(ta.intrinsic) != int(tb.intrinsic) {
				return if int(ta.intrinsic) < int(tb.intrinsic) { -1 } else { 1 }
			}
			return 0
		}
		.literal {
			if ta.literal_kind != tb.literal_kind {
				return if int(ta.literal_kind) < int(tb.literal_kind) { -1 } else { 1 }
			}
			match ta.literal_kind {
				.string, .big_int {
					if ta.scalar0 != tb.scalar0 {
						sa := c.atom_text(mem.AtomId(ta.scalar0))
						sb := c.atom_text(mem.AtomId(tb.scalar0))
						if sa != sb {
							return if inline_str_less(sa, sb) { -1 } else { 1 }
						}
					}
				}
				.number {
					va := ta.f64_val()
					vb := tb.f64_val()
					if va != vb {
						return if va < vb { -1 } else { 1 }
					}
				}
				.boolean {
					if ta.scalar0 != tb.scalar0 {
						return if ta.scalar0 < tb.scalar0 { -1 } else { 1 }
					}
				}
				else {}
			}
			if ta.symbol != tb.symbol {
				return if ta.symbol < tb.symbol { -1 } else { 1 }
			}
			return 0
		}
		.type_parameter {
			if ta.symbol != tb.symbol {
				return if ta.symbol < tb.symbol { -1 } else { 1 }
			}
			c0 := c.union_cmp_struct_slow_counted(ta.type0, tb.type0, depth + 1, mut steps)
			if c0 != 0 {
				return c0
			}
			return c.union_cmp_struct_slow_counted(ta.type1, tb.type1, depth + 1, mut steps)
		}
		.interface {
			if ta.symbol != tb.symbol {
				return if ta.symbol < tb.symbol { -1 } else { 1 }
			}
			if ta.object_flags != tb.object_flags {
				return if ta.object_flags < tb.object_flags { -1 } else { 1 }
			}
			return 0
		}
		.type_reference {
			if ta.type0 != tb.type0 {
				sa := if ta.symbol != nil_global_symbol_id {
					ta.symbol
				} else if ta.type0 != mem.nil_type_id {
					c.store.get(ta.type0).symbol
				} else {
					nil_global_symbol_id
				}
				sb := if tb.symbol != nil_global_symbol_id {
					tb.symbol
				} else if tb.type0 != mem.nil_type_id {
					c.store.get(tb.type0).symbol
				} else {
					nil_global_symbol_id
				}
				if sa != sb {
					return if sa < sb { -1 } else { 1 }
				}
			}
			if ta.scalar1 != tb.scalar1 {
				return if ta.scalar1 < tb.scalar1 { -1 } else { 1 }
			}
			pa := c.store.type_lists.view_ptr(ta.scalar0, ta.scalar1)
			pb := c.store.type_lists.view_ptr(tb.scalar0, tb.scalar1)
			if isnil(pa) || isnil(pb) {
				return c.union_cmp_type_lists_slow(ta.scalar0, tb.scalar0, ta.scalar1,
					depth, mut steps)
			}
			for i in 0 .. int(ta.scalar1) {
				ma := unsafe { pa[i] }
				mb := unsafe { pb[i] }
				if ma != mb {
					ci := c.union_cmp_struct_slow_counted(ma, mb, depth + 1, mut steps)
					if ci != 0 {
						return ci
					}
				}
			}
			return 0
		}
		else {
			if ta.flags != tb.flags {
				return if ta.flags < tb.flags { -1 } else { 1 }
			}
			if ta.symbol != tb.symbol {
				return if ta.symbol < tb.symbol { -1 } else { 1 }
			}
			if ta.scalar1 != tb.scalar1 {
				return if ta.scalar1 < tb.scalar1 { -1 } else { 1 }
			}
			if ta.kind in [.union, .intersection, .template_literal] {
				pa := c.store.type_lists.view_ptr(ta.scalar0, ta.scalar1)
				pb := c.store.type_lists.view_ptr(tb.scalar0, tb.scalar1)
				if isnil(pa) || isnil(pb) {
					return c.union_cmp_type_lists_slow(ta.scalar0, tb.scalar0, ta.scalar1,
						depth, mut steps)
				}
				for i in 0 .. int(ta.scalar1) {
					ma := unsafe { pa[i] }
					mb := unsafe { pb[i] }
					if ma != mb {
						ci := c.union_cmp_struct_slow_counted(ma, mb, depth + 1, mut steps)
						if ci != 0 {
							return ci
						}
					}
				}
				return 0
			}
			if ta.kind == .tuple {
				pa := c.store.tuple_elems.view_ptr(ta.scalar0, ta.scalar1)
				pb := c.store.tuple_elems.view_ptr(tb.scalar0, tb.scalar1)
				if isnil(pa) || isnil(pb) {
					return c.union_cmp_tuple_elems_slow(ta.scalar0, tb.scalar0, ta.scalar1,
						depth, mut steps)
				}
				for i in 0 .. int(ta.scalar1) {
					ea := unsafe { pa[i] }
					eb := unsafe { pb[i] }
					if ea.flags != eb.flags {
						return if ea.flags < eb.flags { -1 } else { 1 }
					}
					if ea.element_type != eb.element_type {
						ci := c.union_cmp_struct_slow_counted(ea.element_type, eb.element_type,
							depth + 1, mut steps)
						if ci != 0 {
							return ci
						}
					}
				}
				return 0
			}
			if ta.kind == .conditional {
				if ta.type0 != tb.type0 {
					c0 := c.union_cmp_struct_slow_counted(ta.type0, tb.type0, depth + 1, mut steps)
					if c0 != 0 {
						return c0
					}
				}
				if ta.type1 != tb.type1 {
					c1 := c.union_cmp_struct_slow_counted(ta.type1, tb.type1, depth + 1, mut steps)
					if c1 != 0 {
						return c1
					}
				}
				// Rooted conditionals compare canonically by (rooted, root_ty, mapper_id)
				// so ordering stays a strict weak order independent of lazy branch CAS state.
				ta_rooted := ta.scalar0 != 0 && ta.scalar1 != 0
				tb_rooted := tb.scalar0 != 0 && tb.scalar1 != 0
				if ta_rooted || tb_rooted {
					if ta_rooted != tb_rooted {
						return if !ta_rooted { -1 } else { 1 }
					}
					if ta.scalar0 != tb.scalar0 {
						return if ta.scalar0 < tb.scalar0 { -1 } else { 1 }
					}
					if ta.scalar1 != tb.scalar1 {
						return if ta.scalar1 < tb.scalar1 { -1 } else { 1 }
					}
					return 0
				}
				ta_t := c.store.cond_branch_raw(ta, true)
				tb_t := c.store.cond_branch_raw(tb, true)
				if ta_t != tb_t {
					if ta_t == mem.nil_type_id || tb_t == mem.nil_type_id {
						return if ta_t < tb_t { -1 } else { 1 }
					}
					c2 := c.union_cmp_struct_slow_counted(ta_t, tb_t, depth + 1, mut steps)
					if c2 != 0 {
						return c2
					}
				}
				ta_f := c.store.cond_branch_raw(ta, false)
				tb_f := c.store.cond_branch_raw(tb, false)
				if ta_f != tb_f {
					if ta_f == mem.nil_type_id || tb_f == mem.nil_type_id {
						return if ta_f < tb_f { -1 } else { 1 }
					}
					return c.union_cmp_struct_slow_counted(ta_f, tb_f, depth + 1, mut steps)
				}
				return 0
			}
			if ta.kind in [.indexed_access, .substitution] {
				c0 := c.union_cmp_struct_slow_counted(ta.type0, tb.type0, depth + 1, mut steps)
				if c0 != 0 {
					return c0
				}
				return c.union_cmp_struct_slow_counted(ta.type1, tb.type1, depth + 1, mut steps)
			}
			if ta.kind in [.index, .string_mapping] {
				if ta.type0 == tb.type0 {
					return 0
				}
				return c.union_cmp_struct_slow_counted(ta.type0, tb.type0, depth + 1, mut steps)
			}
			if ta.kind == .object {
				if ta.object_flags != tb.object_flags {
					return if ta.object_flags < tb.object_flags { -1 } else { 1 }
				}
				if (ta.object_flags & of_single_signature_type) != 0 {
					sa := c.store.get_sig(mem.SignatureId(ta.scalar0))
					sb := c.store.get_sig(mem.SignatureId(tb.scalar0))
					if sa.file_id != sb.file_id {
						return if sa.file_id < sb.file_id { -1 } else { 1 }
					}
					if sa.decl_node != sb.decl_node {
						return if sa.decl_node < sb.decl_node { -1 } else { 1 }
					}
					if sa.params_len != sb.params_len {
						return if sa.params_len < sb.params_len { -1 } else { 1 }
					}
				}
				ta_has_t0 := ta.type0 != mem.nil_type_id
				tb_has_t0 := tb.type0 != mem.nil_type_id
				if ta_has_t0 != tb_has_t0 {
					return if !ta_has_t0 { -1 } else { 1 }
				}
				if ta.type0 == tb.type0 {
					return 0
				}
				return c.union_cmp_struct_slow_counted(ta.type0, tb.type0, depth + 1, mut steps)
			}
			return 0
		}
	}
}

fn (c &Checker) union_member_cmp(a mem.TypeId, b mem.TypeId) int {
	if a == b {
		return 0
	}
	ta := c.store.get(a)
	tb := c.store.get(b)
	ka := int(ta.kind)
	kb := int(tb.kind)
	if ka != kb {
		return if ka < kb { -1 } else { 1 }
	}
	match ta.kind {
		.intrinsic {
			if int(ta.intrinsic) != int(tb.intrinsic) {
				return if int(ta.intrinsic) < int(tb.intrinsic) { -1 } else { 1 }
			}
			return if a < b { -1 } else { 1 }
		}
		.literal {
			if ta.literal_kind != tb.literal_kind {
				return if int(ta.literal_kind) < int(tb.literal_kind) { -1 } else { 1 }
			}
			match ta.literal_kind {
				.string, .big_int {
					if ta.scalar0 != tb.scalar0 {
						sa := c.atom_text(mem.AtomId(ta.scalar0))
						sb := c.atom_text(mem.AtomId(tb.scalar0))
						if sa != sb {
							return if inline_str_less(sa, sb) { -1 } else { 1 }
						}
					}
				}
				.number {
					va := ta.f64_val()
					vb := tb.f64_val()
					if va != vb {
						if va != va {
							return 1
						}
						if vb != vb {
							return -1
						}
						return if va < vb { -1 } else { 1 }
					}
				}
				.boolean {
					if ta.scalar0 != tb.scalar0 {
						return if ta.scalar0 < tb.scalar0 { -1 } else { 1 }
					}
				}
				else {}
			}
			if ta.symbol != tb.symbol {
				return if ta.symbol < tb.symbol { -1 } else { 1 }
			}
		}
		.type_parameter, .interface {
			if ta.symbol != tb.symbol {
				return if ta.symbol < tb.symbol { -1 } else { 1 }
			}
		}
		.type_reference {
			sa := if ta.symbol != nil_global_symbol_id {
				ta.symbol
			} else if ta.type0 != mem.nil_type_id {
				c.store.get(ta.type0).symbol
			} else {
				nil_global_symbol_id
			}
			sb := if tb.symbol != nil_global_symbol_id {
				tb.symbol
			} else if tb.type0 != mem.nil_type_id {
				c.store.get(tb.type0).symbol
			} else {
				nil_global_symbol_id
			}
			if sa != sb {
				return if sa < sb { -1 } else { 1 }
			}
			if ta.scalar1 != tb.scalar1 {
				return if ta.scalar1 < tb.scalar1 { -1 } else { 1 }
			}
			cmp := c.union_cmp_struct_top(a, b)
			if cmp != 0 {
				return cmp
			}
		}
		.object {
			if ta.flags != tb.flags {
				return if ta.flags < tb.flags { -1 } else { 1 }
			}
			if ta.symbol != tb.symbol {
				return if ta.symbol < tb.symbol { -1 } else { 1 }
			}
			if ta.scalar1 != tb.scalar1 {
				return if ta.scalar1 < tb.scalar1 { -1 } else { 1 }
			}
			if ta.object_flags != tb.object_flags {
				return if ta.object_flags < tb.object_flags { -1 } else { 1 }
			}
			if (ta.object_flags & of_single_signature_type) != 0 {
				sa := c.store.get_sig(mem.SignatureId(ta.scalar0))
				sb := c.store.get_sig(mem.SignatureId(tb.scalar0))
				if sa.file_id != sb.file_id {
					return if sa.file_id < sb.file_id { -1 } else { 1 }
				}
				if sa.decl_node != sb.decl_node {
					return if sa.decl_node < sb.decl_node { -1 } else { 1 }
				}
				if sa.params_len != sb.params_len {
					return if sa.params_len < sb.params_len { -1 } else { 1 }
				}
			}
			ta_has_t0 := ta.type0 != mem.nil_type_id
			tb_has_t0 := tb.type0 != mem.nil_type_id
			if ta_has_t0 != tb_has_t0 {
				return if !ta_has_t0 { -1 } else { 1 }
			}
			if ta.type0 == tb.type0 {
				return if a < b { -1 } else { 1 }
			}
			cmp := c.union_cmp_struct_top(a, b)
			if cmp != 0 {
				return cmp
			}
		}
		else {
			if ta.flags != tb.flags {
				return if ta.flags < tb.flags { -1 } else { 1 }
			}
			if ta.symbol != tb.symbol {
				return if ta.symbol < tb.symbol { -1 } else { 1 }
			}
			if ta.scalar1 != tb.scalar1 {
				return if ta.scalar1 < tb.scalar1 { -1 } else { 1 }
			}
			cmp := c.union_cmp_struct_top(a, b)
			if cmp != 0 {
				return cmp
			}
		}
	}
	return if a < b { -1 } else { 1 }
}

@[inline]
fn (c &Checker) union_member_less(a mem.TypeId, b mem.TypeId) bool {
	return c.union_member_cmp(a, b) < 0
}

fn (mut c Checker) add_type_to_union_fast(mut flat []mem.TypeId, mut ubs UnionBuildState, ty mem.TypeId) {
	tf := c.store.flags(ty)
	if (tf & tf_string_literal) != 0 && ubs.has_string {
		return
	}
	if (tf & tf_number_literal) != 0 && ubs.has_number {
		return
	}
	if (tf & tf_boolean_literal) != 0 && ubs.has_boolean {
		return
	}
	reg := c.store.get_regular_type_of_literal_type(ty)
	if !ubs.use_seen && flat.len >= 24 {
		ubs.use_seen = true
		c.union_seen_scratch.clear()
		for ft in flat {
			c.union_seen_scratch.set(u64(ft), 1)
		}
	}
	if ubs.use_seen {
		if c.union_seen_scratch.contains(u64(reg)) || c.union_seen_scratch.contains(u64(ty)) {
			return
		}
		c.union_seen_scratch.set(u64(ty), 1)
	} else {
		for ft in flat {
			if ft == ty || ft == reg {
				return
			}
		}
	}
	if ty == c.store.string_type {
		if !ubs.has_string {
			ubs.has_string = true
			c.strip_union_subtypes(mut flat, tf_string_literal | tf_template_literal | tf_string_mapping)
		}
	} else if ty == c.store.number_type {
		if !ubs.has_number {
			ubs.has_number = true
			c.strip_union_subtypes(mut flat, tf_number_literal)
		}
	} else if ty == c.store.boolean_type {
		if !ubs.has_boolean {
			ubs.has_boolean = true
			c.strip_union_subtypes(mut flat, tf_boolean_literal)
		}
	}
	flat << ty
}

fn (c &Checker) strip_union_subtypes(mut flat []mem.TypeId, mask TypeFlags) {
	mut w := 0
	for i in 0 .. flat.len {
		if (c.store.flags(flat[i]) & mask) == 0 {
			flat[w] = flat[i]
			w++
		}
	}
	unsafe {
		flat.len = w
	}
}

@[noinline]
fn (mut c Checker) distribute_intersection_2_union(u mem.TypeId, other mem.TypeId, u_first bool) mem.TypeId {
	ud := c.store.get(u)
	n := int(ud.scalar1)
	if n == 0 {
		return c.store.never_type
	}
	if n <= 16 {
		mut dist := [16]mem.TypeId{}
		u_ptr := c.store.type_lists.view_ptr(ud.scalar0, ud.scalar1)
		for i in 0 .. n {
			um := if !isnil(u_ptr) {
				unsafe { u_ptr[i] }
			} else {
				c.store.type_list_at(ud.scalar0 + u32(i))
			}
			dist[i] = if u_first {
				c.get_intersection_type_2(um, other)
			} else {
				c.get_intersection_type_2(other, um)
			}
		}
		return c.get_union_type(ptr_view(unsafe { &dist[0] }, n))
	}
	mut buf := [2]mem.TypeId{}
	if u_first {
		buf[0] = u
		buf[1] = other
	} else {
		buf[0] = other
		buf[1] = u
	}
	return c.get_intersection_type_heap(ptr_view(unsafe { &buf[0] }, 2))
}

@[direct_array_access]
pub fn (mut c Checker) get_intersection_type_2(a mem.TypeId, b mem.TypeId) mem.TypeId {
	if a == b {
		return a
	}
	if a == mem.nil_type_id {
		return if b == mem.nil_type_id { c.store.unknown_type } else { b }
	}
	if b == mem.nil_type_id {
		return a
	}
	fa := c.store.flags(a)
	fb := c.store.flags(b)
	if ((fa | fb) & (tf_never | tf_any | tf_unknown | tf_union | tf_intersection | tf_null | tf_undefined | tf_void | tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_es_symbol | tf_unique_es_symbol)) == 0 {
		m0, m1 := if c.intersection_preserves_order_2(a, b) || c.intersection_member_less(a, b) {
			a, b
		} else {
			b, a
		}
		return c.store.get_intersection_type_pair(m0, m1)
	}
	mut buf := [2]mem.TypeId{}
	res := if (fa & tf_union) != 0 && (fb & (tf_union | tf_intersection | tf_never | tf_any | tf_unknown)) == 0 {
		c.distribute_intersection_2_union(a, b, true)
	} else if (fb & tf_union) != 0 && (fa & (tf_union | tf_intersection | tf_never | tf_any | tf_unknown)) == 0 {
		c.distribute_intersection_2_union(b, a, false)
	} else {
		buf[0] = a
		buf[1] = b
		c.get_intersection_type(ptr_view(unsafe { &buf[0] }, 2))
	}
	return res
}

@[direct_array_access]
pub fn (mut c Checker) get_union_type_2(t0 mem.TypeId, t1 mem.TypeId) mem.TypeId {
	if t0 == t1 {
		return t0
	}
	f0 := c.store.flags(t0)
	f1 := c.store.flags(t1)
	if t0 == mem.nil_type_id || (f0 & tf_never) != 0 {
		return if t1 == mem.nil_type_id { c.store.never_type } else { t1 }
	}
	if t1 == mem.nil_type_id || (f1 & tf_never) != 0 {
		return t0
	}
	if (f0 & (tf_any | tf_unknown | tf_union)) == 0
		&& (f1 & (tf_any | tf_unknown | tf_union)) == 0 {
		r0 := c.store.get_regular_type_of_literal_type(t0)
		r1 := c.store.get_regular_type_of_literal_type(t1)
		if r0 == r1 {
			return if t0 == r0 { t0 } else { t1 }
		}
		if ((f0 & tf_boolean) != 0 && (f1 & tf_boolean_literal) != 0)
			|| ((f0 & tf_string) != 0 && (f1 & (tf_string_literal | tf_template_literal | tf_string_mapping)) != 0)
			|| ((f0 & tf_number) != 0 && (f1 & tf_number_literal) != 0)
			|| ((f0 & tf_big_int) != 0 && (f1 & tf_big_int_literal) != 0)
			|| ((f0 & tf_es_symbol) != 0 && (f1 & tf_unique_es_symbol) != 0) {
			return t0
		}
		if ((f1 & tf_boolean) != 0 && (f0 & tf_boolean_literal) != 0)
			|| ((f1 & tf_string) != 0 && (f0 & (tf_string_literal | tf_template_literal | tf_string_mapping)) != 0)
			|| ((f1 & tf_number) != 0 && (f0 & tf_number_literal) != 0)
			|| ((f1 & tf_big_int) != 0 && (f0 & tf_big_int_literal) != 0)
			|| ((f1 & tf_es_symbol) != 0 && (f0 & tf_unique_es_symbol) != 0) {
			return t1
		}
		mut uslot := unsafe { &UnionL1Slot(nil) }
		if c.store.shared {
			ul1 := c.ensure_union_l1_ex()
			uh := (u64(u32(t0)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(t1)) * u64(0xbf58_476d_1ce4_e5b9))
			uslot = unsafe { &ul1[(uh >> 54) & union_l1_pair_mask] }
			if uslot.hit == 1 && uslot.t0 == u32(t0) && uslot.t1 == u32(t1) {
				return mem.TypeId(uslot.res)
			}
		}
		m0, m1 := if c.union_member_less(t0, t1) { t0, t1 } else { t1, t0 }
		res := c.store.get_union_type_pair(m0, m1)
		if !isnil(uslot) && res != mem.nil_type_id && res != c.store.error_type
			&& res != c.store.resolving_type {
			uslot.t0 = u32(t0)
			uslot.t1 = u32(t1)
			uslot.res = u32(res)
			uslot.hit = 1
		}
		return res
	}
	mut uslot := unsafe { &UnionL1Slot(nil) }
	if c.store.shared {
		ul1 := c.ensure_union_l1_ex()
		uh := (u64(u32(t0)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(t1)) * u64(0xbf58_476d_1ce4_e5b9))
		uslot = unsafe { &ul1[(uh >> 54) & union_l1_pair_mask] }
		if uslot.hit == 1 && uslot.t0 == u32(t0) && uslot.t1 == u32(t1) {
			return mem.TypeId(uslot.res)
		}
	}
	mut buf := [2]mem.TypeId{}
	buf[0] = t0
	buf[1] = t1
	res := c.get_union_type_ring_slow(ptr_view(unsafe { &buf[0] }, 2))
	if res != mem.nil_type_id && res != c.store.error_type && res != c.store.resolving_type {
		if !isnil(uslot) {
			uslot.t0 = u32(t0)
			uslot.t1 = u32(t1)
			uslot.res = u32(res)
			uslot.hit = 1
		}
	}
	return res
}

@[direct_array_access]
fn (mut c Checker) create_type_reference_fast(target mem.TypeId, type_args []mem.TypeId) mem.TypeId {
	if type_args.len == 0 {
		return target
	}
	if c.store.shared {
		if type_args.len == 1 {
			a0 := u32(type_args[0])
			trl1 := c.ensure_tr_l1()
			th := (u64(u32(target)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(a0) * u64(0xbf58_476d_1ce4_e5b9))
			mut slot := unsafe { &trl1[(th >> 53) & 2047] }
			if slot.target == u32(target) && slot.a0 == a0 && slot.a1 == 0 && slot.res != 0 {
				return mem.TypeId(slot.res)
			}
			res := c.store.create_type_reference(target, type_args)
			if res != mem.nil_type_id && res != c.store.error_type {
				slot.target = u32(target)
				slot.a0 = a0
				slot.a1 = 0
				slot.res = u32(res)
			}
			return res
		}
		if type_args.len == 2 && type_args[1] != mem.nil_type_id {
			a0 := u32(type_args[0])
			a1 := u32(type_args[1])
			trl1 := c.ensure_tr_l1()
			th := (u64(u32(target)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(a0) * u64(0xbf58_476d_1ce4_e5b9)) ^ (u64(a1) * u64(0x94d0_49bb_1331_11eb))
			mut slot := unsafe { &trl1[(th >> 53) & 2047] }
			if slot.target == u32(target) && slot.a0 == a0 && slot.a1 == a1 && slot.res != 0 {
				return mem.TypeId(slot.res)
			}
			res := c.store.create_type_reference(target, type_args)
			if res != mem.nil_type_id && res != c.store.error_type {
				slot.target = u32(target)
				slot.a0 = a0
				slot.a1 = a1
				slot.res = u32(res)
			}
			return res
		}
	}
	return c.store.create_type_reference(target, type_args)
}

pub fn (mut c Checker) get_intersection_type(types []mem.TypeId) mem.TypeId {
	if types.len == 0 {
		return c.store.unknown_type
	}
	if types.len == 1 {
		return types[0]
	}
	if types.len == 2 {
		t0 := types[0]
		t1 := types[1]
		if t0 == t1 {
			return t0
		}
		if t0 == mem.nil_type_id {
			return if t1 == mem.nil_type_id { c.store.unknown_type } else { t1 }
		}
		if t1 == mem.nil_type_id {
			return t0
		}
		f0 := c.store.flags(t0)
		f1 := c.store.flags(t1)
		if (f0 & tf_never) != 0 || (f1 & tf_never) != 0 {
			return c.store.never_type
		}
		if (f0 & tf_any) != 0 || (f1 & tf_any) != 0 {
			return c.store.any_type
		}
		if (f0 & tf_unknown) != 0 {
			return t1
		}
		if (f1 & tf_unknown) != 0 {
			return t0
		}
		if ((f0 | f1) & (tf_union | tf_intersection | tf_null | tf_undefined | tf_void | tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_es_symbol | tf_unique_es_symbol)) == 0 {
			m0, m1 := if c.intersection_preserves_order_2(t0, t1)
				|| c.intersection_member_less(t0, t1) {
				t0, t1
			} else {
				t1, t0
			}
			return c.store.get_intersection_type_pair(m0, m1)
		}
		if (f0 & tf_union) != 0 && (f1 & (tf_union | tf_intersection)) == 0
			&& c.store.get(t0).scalar1 <= 16 {
			return c.distribute_intersection_2_union(t0, t1, true)
		}
		if (f1 & tf_union) != 0 && (f0 & (tf_union | tf_intersection)) == 0
			&& c.store.get(t1).scalar1 <= 16 {
			return c.distribute_intersection_2_union(t1, t0, false)
		}
	}
	mut s_flat := [8]mem.TypeId{}
	mut s_len := 0
	mut all_flags := u32(0)
	mut use_heap := types.len > 8
	if !use_heap {
		for t in types {
			if t == mem.nil_type_id {
				continue
			}
			f := c.store.flags(t)
			if (f & tf_never) != 0 {
				return c.store.never_type
			}
			if (f & tf_any) != 0 {
				return c.store.any_type
			}
			if (f & tf_unknown) != 0 {
				continue
			}
			if (f & tf_union) != 0 {
				use_heap = true
				break
			}
			if (f & tf_intersection) != 0 {
				d := c.store.get(t)
				for i in 0 .. d.scalar1 {
					m := c.store.type_list_at(d.scalar0 + i)
					mf := c.store.flags(m)
					if (mf & tf_union) != 0 {
						use_heap = true
						break
					}
					all_flags |= mf
					mut dup := false
					for k in 0 .. s_len {
						if s_flat[k] == m {
							dup = true
							break
						}
					}
					if !dup {
						if s_len >= 8 {
							use_heap = true
							break
						}
						s_flat[s_len] = m
						s_len++
					}
				}
				if use_heap {
					break
				}
			} else {
				all_flags |= f
				mut dup := false
				for k in 0 .. s_len {
					if s_flat[k] == t {
						dup = true
						break
					}
				}
				if !dup {
					if s_len >= 8 {
						use_heap = true
						break
					}
					s_flat[s_len] = t
					s_len++
				}
			}
		}
	}
	if !use_heap {
		if s_len == 0 {
			return c.store.unknown_type
		}
		if s_len == 1 {
			return s_flat[0]
		}
		if (all_flags & (tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_undefined | tf_null | tf_unique_es_symbol)) != 0 {
			mut seen_domains := u32(0)
			mut str_lit := mem.nil_type_id
			mut num_lit := mem.nil_type_id
			mut bool_lit := mem.nil_type_id
			mut big_lit := mem.nil_type_id
			mut uniq_sym := mem.nil_type_id
			mut has_obj_or_sym := false
			mut has_lit_mask := u32(0)
			for idx_s in 0 .. s_len {
				m := s_flat[idx_s]
				mf := c.store.flags(m)
				if (mf & (tf_object | tf_non_primitive | tf_es_symbol | tf_unique_es_symbol)) != 0
					&& (mf & (tf_undefined | tf_null | tf_any | tf_unknown | tf_instantiable_non_primitive)) == 0 {
					if (mf & tf_object) != 0 {
						md_m := c.store.get(m)
						if md_m.kind !in [.mapped, .conditional, .indexed_access, .substitution,
							.type_parameter]
							&& !(md_m.kind == .type_reference && md_m.type0 != mem.nil_type_id
								&& (c.store.get(md_m.type0).object_flags & of_alias_target) != 0) {
							has_obj_or_sym = true
						}
					} else {
						has_obj_or_sym = true
					}
				}
				if (mf & tf_string_literal) != 0 {
					if str_lit != mem.nil_type_id && str_lit != m {
						return c.store.never_type
					}
					str_lit = m
					has_lit_mask |= 1
				} else if (mf & tf_number_literal) != 0 {
					if num_lit != mem.nil_type_id && num_lit != m {
						return c.store.never_type
					}
					num_lit = m
					has_lit_mask |= 2
				} else if (mf & tf_boolean_literal) != 0 {
					if bool_lit != mem.nil_type_id && bool_lit != m {
						return c.store.never_type
					}
					bool_lit = m
					has_lit_mask |= 4
				} else if (mf & tf_big_int_literal) != 0 {
					if big_lit != mem.nil_type_id && big_lit != m {
						return c.store.never_type
					}
					big_lit = m
					has_lit_mask |= 8
				} else if (mf & tf_unique_es_symbol) != 0 {
					if uniq_sym != mem.nil_type_id && uniq_sym != m {
						return c.store.never_type
					}
					uniq_sym = m
				}
				mut dom := u32(0)
				if (mf & tf_string_like) != 0 {
					dom |= 1
				}
				if (mf & tf_number_like) != 0 {
					dom |= 2
				}
				if (mf & tf_boolean_like) != 0 {
					dom |= 4
				}
				if (mf & tf_big_int_like) != 0 {
					dom |= 8
				}
				if (mf & tf_undefined) != 0 {
					dom |= 16
				}
				if (mf & tf_null) != 0 {
					dom |= 32
				}
				if dom != 0 {
					if seen_domains != 0 && (seen_domains & dom) == 0 {
						return c.store.never_type
					}
					seen_domains |= dom
				}
			}
			if has_obj_or_sym && (seen_domains & (16 | 32)) != 0 && c.strict_null_checks() {
				return c.store.never_type
			}
			if has_lit_mask != 0 {
				mut w := 0
				for i in 0 .. s_len {
					m := s_flat[i]
					mf := c.store.flags(m)
					if (mf == tf_string && (has_lit_mask & 1) != 0)
						|| (mf == tf_number && (has_lit_mask & 2) != 0)
						|| (mf == tf_boolean && (has_lit_mask & 4) != 0)
						|| (mf == tf_big_int && (has_lit_mask & 8) != 0) {
						continue
					}
					s_flat[w] = m
					w++
				}
				s_len = w
				if s_len == 1 {
					return s_flat[0]
				}
			}
		}
		s_view := ptr_view(unsafe { &s_flat[0] }, s_len)
		if (all_flags & tf_object) == 0 || !c.intersection_preserves_order(s_view) {
			if s_len == 2 {
				if !c.intersection_member_less(s_flat[0], s_flat[1]) {
					tmp := s_flat[0]
					s_flat[0] = s_flat[1]
					s_flat[1] = tmp
				}
			} else {
				mut s_keys := [8]u64{}
				for i in 0 .. s_len {
					s_keys[i] = c.intersection_sort_key(s_flat[i])
				}
				for i := 1; i < s_len; i++ {
					key_t := s_flat[i]
					key_k := s_keys[i]
					mut j := i - 1
					for j >= 0 && c.intersection_keyed_less(key_k, key_t, s_keys[j], s_flat[j]) {
						s_flat[j + 1] = s_flat[j]
						s_keys[j + 1] = s_keys[j]
						j--
					}
					s_flat[j + 1] = key_t
					s_keys[j + 1] = key_k
				}
			}
		}
		if s_len == 2 {
			return c.store.get_intersection_type_pair(s_flat[0], s_flat[1])
		}
		return c.store.get_intersection_type_raw(s_view)
	}
	return c.get_intersection_type_heap(types)
}

@[direct_array_access; noinline]
fn (mut c Checker) get_intersection_type_large_spill(types []mem.TypeId) mem.TypeId {
	cap_hint := if types.len > 64 { types.len } else { 64 }
	mut flat := []mem.TypeId{cap: cap_hint}
	mut seen_map := mem.new_flat_map_u64[u8](cap_hint * 2)
	mut union_prod := u64(1)
	mut union_count := 0
	mut first_union_idx := -1
	mut all_flags := u32(0)
	for t in types {
		if t == mem.nil_type_id {
			continue
		}
		f := c.store.flags(t)
		if (f & tf_never) != 0 {
			seen_map.free()
			unsafe {
				flat.free()
			}
			return c.store.never_type
		}
		if (f & tf_any) != 0 {
			seen_map.free()
			unsafe {
				flat.free()
			}
			return c.store.any_type
		}
		if (f & tf_unknown) != 0 {
			continue
		}
		if (f & tf_intersection) != 0 {
			d := c.store.get(t)
			for i in 0 .. d.scalar1 {
				m := c.store.type_list_at(d.scalar0 + i)
				if !seen_map.contains(u64(m)) {
					seen_map.set(u64(m), 1)
					mf := c.store.flags(m)
					all_flags |= mf
					if (mf & tf_union) != 0 {
						if first_union_idx < 0 {
							first_union_idx = flat.len
						}
						union_count++
						if union_prod <= 64 {
							union_prod *= u64(c.store.get(m).scalar1)
						}
					}
					flat << m
				}
			}
		} else if !seen_map.contains(u64(t)) {
			seen_map.set(u64(t), 1)
			all_flags |= f
			if (f & tf_union) != 0 {
				if first_union_idx < 0 {
					first_union_idx = flat.len
				}
				union_count++
				if union_prod <= 64 {
					union_prod *= u64(c.store.get(t).scalar1)
				}
			}
			flat << t
		}
	}
	seen_map.free()
	if flat.len == 0 {
		unsafe {
			flat.free()
		}
		return c.store.unknown_type
	}
	if flat.len == 1 {
		r0 := flat[0]
		unsafe {
			flat.free()
		}
		return r0
	}
	if first_union_idx >= 0
		&& c.can_distribute_intersection_unions(flat, union_count, union_prod) {
		res_u := c.distribute_intersection_heap(flat, first_union_idx)
		unsafe {
			flat.free()
		}
		return res_u
	}
	if (all_flags & (tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_undefined | tf_null | tf_unique_es_symbol)) != 0 {
		mut seen_domains := u32(0)
		mut str_lit := mem.nil_type_id
		mut num_lit := mem.nil_type_id
		mut bool_lit := mem.nil_type_id
		mut big_lit := mem.nil_type_id
		mut uniq_sym := mem.nil_type_id
		mut has_obj_or_sym := false
		for m in flat {
			md_m := c.store.get(m)
			mf := md_m.flags
			if (mf & (tf_object | tf_non_primitive | tf_es_symbol | tf_unique_es_symbol)) != 0
				&& (mf & (tf_undefined | tf_null | tf_any | tf_unknown | tf_instantiable_non_primitive)) == 0 {
				if (mf & tf_object) != 0 {
					if md_m.kind !in [.mapped, .conditional, .indexed_access, .substitution,
						.type_parameter]
						&& !(md_m.kind == .type_reference && md_m.type0 != mem.nil_type_id
							&& (c.store.get(md_m.type0).object_flags & of_alias_target) != 0) {
						has_obj_or_sym = true
					}
				} else {
					has_obj_or_sym = true
				}
			}
			if (mf & tf_string_literal) != 0 {
				if str_lit != mem.nil_type_id && str_lit != m {
					unsafe {
						flat.free()
					}
					return c.store.never_type
				}
				str_lit = m
			} else if (mf & tf_number_literal) != 0 {
				if num_lit != mem.nil_type_id && num_lit != m {
					unsafe {
						flat.free()
					}
					return c.store.never_type
				}
				num_lit = m
			} else if (mf & tf_boolean_literal) != 0 {
				if bool_lit != mem.nil_type_id && bool_lit != m {
					unsafe {
						flat.free()
					}
					return c.store.never_type
				}
				bool_lit = m
			} else if (mf & tf_big_int_literal) != 0 {
				if big_lit != mem.nil_type_id && big_lit != m {
					unsafe {
						flat.free()
					}
					return c.store.never_type
				}
				big_lit = m
			} else if (mf & tf_unique_es_symbol) != 0 {
				if uniq_sym != mem.nil_type_id && uniq_sym != m {
					unsafe {
						flat.free()
					}
					return c.store.never_type
				}
				uniq_sym = m
			}
			mut dom := u32(0)
			if (mf & tf_string_like) != 0 {
				dom |= 1
			}
			if (mf & tf_number_like) != 0 {
				dom |= 2
			}
			if (mf & tf_boolean_like) != 0 {
				dom |= 4
			}
			if (mf & tf_big_int_like) != 0 {
				dom |= 8
			}
			if (mf & tf_undefined) != 0 {
				dom |= 16
			}
			if (mf & tf_null) != 0 {
				dom |= 32
			}
			if dom != 0 {
				if seen_domains != 0 && (seen_domains & dom) == 0 {
					unsafe {
						flat.free()
					}
					return c.store.never_type
				}
				seen_domains |= dom
			}
		}
		if has_obj_or_sym && (seen_domains & (16 | 32)) != 0 && c.strict_null_checks() {
			unsafe {
				flat.free()
			}
			return c.store.never_type
		}
		has_lit_mask := (if str_lit != mem.nil_type_id { u32(1) } else { 0 }) |
			(if num_lit != mem.nil_type_id { u32(2) } else { 0 }) |
			(if bool_lit != mem.nil_type_id { u32(4) } else { 0 }) |
			(if big_lit != mem.nil_type_id { u32(8) } else { 0 })
		if has_lit_mask != 0 {
			mut w := 0
			for i in 0 .. flat.len {
				m := flat[i]
				mf := c.store.flags(m)
				if (mf == tf_string && (has_lit_mask & 1) != 0)
					|| (mf == tf_number && (has_lit_mask & 2) != 0)
					|| (mf == tf_boolean && (has_lit_mask & 4) != 0)
					|| (mf == tf_big_int && (has_lit_mask & 8) != 0) {
					continue
				}
				flat[w] = m
				w++
			}
			unsafe {
				flat.len = w
			}
			if flat.len == 1 {
				r0 := flat[0]
				unsafe {
					flat.free()
				}
				return r0
			}
		}
	}
	if (all_flags & tf_object) == 0 || !c.intersection_preserves_order(flat) {
		c.sort_intersection_members(mut flat)
	}
	res_ix := c.store.get_intersection_type_raw(flat)
	unsafe {
		flat.free()
	}
	return res_ix
}

@[direct_array_access; noinline]
fn (mut c Checker) get_intersection_type_heap(types []mem.TypeId) mem.TypeId {
	mut s_flat := [64]mem.TypeId{}
	mut s_len := 0
	mut all_flags := u32(0)
	mut union_prod := u64(1)
	mut union_count := 0
	mut first_union_idx := -1
	for t in types {
		if t == mem.nil_type_id {
			continue
		}
		f := c.store.flags(t)
		if (f & tf_never) != 0 {
			return c.store.never_type
		}
		if (f & tf_any) != 0 {
			return c.store.any_type
		}
		if (f & tf_unknown) != 0 {
			continue
		}
		if (f & tf_intersection) != 0 {
			d := c.store.get(t)
			prev_len := s_len
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if prev_len == 0 && int(d.scalar1) <= 64 {
				for i in 0 .. int(d.scalar1) {
					m := if !isnil(ptr) {
						unsafe { ptr[i] }
					} else {
						c.store.type_list_at(d.scalar0 + u32(i))
					}
					mf := c.store.flags(m)
					all_flags |= mf
					if (mf & tf_union) != 0 {
						if first_union_idx < 0 {
							first_union_idx = s_len
						}
						union_count++
						if union_prod <= 64 {
							union_prod *= u64(c.store.get(m).scalar1)
						}
					}
					s_flat[s_len] = m
					s_len++
				}
				continue
			}
			for i in 0 .. int(d.scalar1) {
				m := if !isnil(ptr) {
					unsafe { ptr[i] }
				} else {
					c.store.type_list_at(d.scalar0 + u32(i))
				}
				mut dup := false
				for k in 0 .. prev_len {
					if s_flat[k] == m {
						dup = true
						break
					}
				}
				if dup {
					continue
				}
				if s_len >= 64 {
					return c.get_intersection_type_large_spill(types)
				}
				mf := c.store.flags(m)
				all_flags |= mf
				if (mf & tf_union) != 0 {
					if first_union_idx < 0 {
						first_union_idx = s_len
					}
					union_count++
					if union_prod <= 64 {
						union_prod *= u64(c.store.get(m).scalar1)
					}
				}
				s_flat[s_len] = m
				s_len++
			}
			continue
		}
		mut dup := false
		for k in 0 .. s_len {
			if s_flat[k] == t {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		if s_len >= 64 {
			return c.get_intersection_type_large_spill(types)
		}
		all_flags |= f
		if (f & tf_union) != 0 {
			if first_union_idx < 0 {
				first_union_idx = s_len
			}
			union_count++
			if union_prod <= 64 {
				union_prod *= u64(c.store.get(t).scalar1)
			}
		}
		s_flat[s_len] = t
		s_len++
	}
	if s_len == 0 {
		return c.store.unknown_type
	}
	if s_len == 1 {
		return s_flat[0]
	}
	if first_union_idx >= 0
		&& c.can_distribute_intersection_unions(ptr_view(unsafe { &s_flat[0] }, s_len),
			union_count, union_prod) {
		return c.distribute_intersection_heap(ptr_view(unsafe { &s_flat[0] }, s_len),
			first_union_idx)
	}
	if (all_flags & (tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_undefined | tf_null | tf_unique_es_symbol)) != 0 {
		mut seen_domains := u32(0)
		mut str_lit := mem.nil_type_id
		mut num_lit := mem.nil_type_id
		mut bool_lit := mem.nil_type_id
		mut big_lit := mem.nil_type_id
		mut uniq_sym := mem.nil_type_id
		mut has_obj_or_sym := false
		has_any_lit := (all_flags & (tf_string_literal | tf_number_literal | tf_boolean_literal | tf_big_int_literal | tf_unique_es_symbol)) != 0
		for idx_f in 0 .. s_len {
			m := s_flat[idx_f]
			md_m := c.store.get(m)
			mf := md_m.flags
			if !has_obj_or_sym
				&& (mf & (tf_object | tf_non_primitive | tf_es_symbol | tf_unique_es_symbol)) != 0
				&& (mf & (tf_undefined | tf_null | tf_any | tf_unknown | tf_instantiable_non_primitive)) == 0 {
				if (mf & tf_object) != 0 {
					if md_m.kind !in [.mapped, .conditional, .indexed_access, .substitution,
						.type_parameter]
						&& !(md_m.kind == .type_reference && md_m.type0 != mem.nil_type_id
							&& (c.store.get(md_m.type0).object_flags & of_alias_target) != 0) {
						has_obj_or_sym = true
					}
				} else {
					has_obj_or_sym = true
				}
			}
			if has_any_lit {
				if (mf & tf_string_literal) != 0 {
					if str_lit != mem.nil_type_id && str_lit != m {
						return c.store.never_type
					}
					str_lit = m
				} else if (mf & tf_number_literal) != 0 {
					if num_lit != mem.nil_type_id && num_lit != m {
						return c.store.never_type
					}
					num_lit = m
				} else if (mf & tf_boolean_literal) != 0 {
					if bool_lit != mem.nil_type_id && bool_lit != m {
						return c.store.never_type
					}
					bool_lit = m
				} else if (mf & tf_big_int_literal) != 0 {
					if big_lit != mem.nil_type_id && big_lit != m {
						return c.store.never_type
					}
					big_lit = m
				} else if (mf & tf_unique_es_symbol) != 0 {
					if uniq_sym != mem.nil_type_id && uniq_sym != m {
						return c.store.never_type
					}
					uniq_sym = m
				}
			}
			mut dom := u32(0)
			if (mf & tf_string_like) != 0 {
				dom |= 1
			}
			if (mf & tf_number_like) != 0 {
				dom |= 2
			}
			if (mf & tf_boolean_like) != 0 {
				dom |= 4
			}
			if (mf & tf_big_int_like) != 0 {
				dom |= 8
			}
			if (mf & tf_undefined) != 0 {
				dom |= 16
			}
			if (mf & tf_null) != 0 {
				dom |= 32
			}
			if dom != 0 {
				if seen_domains != 0 && (seen_domains & dom) == 0 {
					return c.store.never_type
				}
				seen_domains |= dom
			}
		}
		if has_obj_or_sym && (seen_domains & (16 | 32)) != 0 && c.strict_null_checks() {
			return c.store.never_type
		}
		has_lit_mask := (if str_lit != mem.nil_type_id { u32(1) } else { 0 }) |
			(if num_lit != mem.nil_type_id { u32(2) } else { 0 }) |
			(if bool_lit != mem.nil_type_id { u32(4) } else { 0 }) |
			(if big_lit != mem.nil_type_id { u32(8) } else { 0 })
		if has_lit_mask != 0 {
			mut w := 0
			for i in 0 .. s_len {
				m := s_flat[i]
				mf := c.store.flags(m)
				if (mf == tf_string && (has_lit_mask & 1) != 0)
					|| (mf == tf_number && (has_lit_mask & 2) != 0)
					|| (mf == tf_boolean && (has_lit_mask & 4) != 0)
					|| (mf == tf_big_int && (has_lit_mask & 8) != 0) {
					continue
				}
				s_flat[w] = m
				w++
			}
			s_len = w
			if s_len == 1 {
				return s_flat[0]
			}
		}
	}
	flat_v := ptr_view(unsafe { &s_flat[0] }, s_len)
	if (all_flags & tf_object) == 0 || !c.intersection_preserves_order(flat_v) {
		mut s_keys := [64]u64{}
		for i in 0 .. s_len {
			s_keys[i] = c.intersection_sort_key(s_flat[i])
		}
		mut flat_mut := ptr_view(unsafe { &s_flat[0] }, s_len)
		c.sort_intersection_members_qsort_keys(mut flat_mut, unsafe { &s_keys[0] }, 0,
			s_len - 1)
	}
	return c.store.get_intersection_type_raw(flat_v)
}

// Avoid distributing multi-union intersections with non-primitive members when the
// cross product exceeds 16: a 6x6 intersection of wide object unions produces a
// 36-member flat union, and later instantiating T & U_36 for a 28- or 40-member
// union T distributes T across all 36 branches (1,008 / 1,440 members).
// Multi-union products in 17..64 still distribute when every union member is
// primitive/literal/nullish so disjoint literals collapse to never.
@[direct_array_access; inline]
fn (c &Checker) can_distribute_intersection_unions(flat []mem.TypeId, union_count int, union_prod u64) bool {
	if union_prod > 64 {
		return false
	}
	if union_count <= 1 || union_prod <= 16 {
		return true
	}
	prim_mask := tf_primitive | tf_enum_literal
	for m in flat {
		if (c.store.flags(m) & tf_union) == 0 {
			continue
		}
		d := c.store.get(m)
		for i in 0 .. d.scalar1 {
			um := c.store.type_list_at(d.scalar0 + i)
			if (c.store.flags(um) & ~prim_mask) != 0 {
				return false
			}
		}
	}
	return true
}

@[noinline]
fn (mut c Checker) distribute_intersection_heap(flat []mem.TypeId, first_union_idx int) mem.TypeId {
	m := flat[first_union_idx]
	d := c.store.get(m)
	u_members := c.store.type_list_slice(d.scalar0, d.scalar1)
	if flat.len <= 16 && u_members.len <= 16 {
		mut rest_s := [16]mem.TypeId{}
		mut rn := 0
		for j, r in flat {
			if j != first_union_idx {
				rest_s[rn] = r
				rn++
			}
		}
		mut dist_s := [16]mem.TypeId{}
		mut sub_s := [16]mem.TypeId{}
		for ri in 0 .. rn {
			sub_s[ri + 1] = rest_s[ri]
		}
		sub_v := ptr_view(unsafe { &sub_s[0] }, rn + 1)
		for ui, um in u_members {
			sub_s[0] = um
			dist_s[ui] = c.get_intersection_type(sub_v)
		}
		return c.get_union_type(ptr_view(unsafe { &dist_s[0] }, u_members.len))
	}
	mut rest := []mem.TypeId{cap: flat.len - 1}
	for j, r in flat {
		if j != first_union_idx {
			rest << r
		}
	}
	mut dist := []mem.TypeId{cap: u_members.len}
	mut sub := []mem.TypeId{cap: rest.len + 1}
	for um in u_members {
		sub.clear()
		sub << um
		sub << rest
		dist << c.get_intersection_type(sub)
	}
	res_u := c.get_union_type(dist)
	unsafe {
		sub.free()
		dist.free()
		rest.free()
	}
	return res_u
}

@[inline]
fn (c &Checker) intersection_arg_tag(id mem.TypeId) u64 {
	da := c.store.get(id)
	mut tag := u64(u8(da.kind)) << 15
	match da.kind {
		.intrinsic {
			tag |= u64(u8(da.intrinsic))
		}
		.literal {
			tag |= u64(u8(da.literal_kind)) << 10
		}
		else {}
	}
	return tag
}

@[inline]
fn (c &Checker) intersection_sort_key(a mem.TypeId) u64 {
	ta := c.store.get(a)
	match ta.kind {
		.intrinsic {
			return (u64(0) << 60) | u64(u8(ta.intrinsic))
		}
		.literal {
			lhi := (u64(1) << 60) | (u64(u8(ta.literal_kind)) << 48)
			match ta.literal_kind {
				.string, .big_int {
					s := c.atom_text(mem.AtomId(ta.scalar0))
					mut acc := u64(0)
					limit := if s.len < 6 { s.len } else { 6 }
					for i in 0 .. limit {
						acc |= u64(unsafe { s.str[i] }) << u32((5 - i) * 8)
					}
					return lhi | acc
				}
				.number {
					return lhi | f64_sort_key_48(ta.f64_val())
				}
				.boolean {
					return lhi | u64(ta.scalar0 & 1)
				}
				.enum_literal {
					return lhi | u64(u32(ta.symbol))
				}
				else {
					return lhi
				}
			}
		}
		.unique_es_symbol {
			ac := if ta.scalar0 > 0x0fff_ffff { u32(0x0fff_ffff) } else { ta.scalar0 }
			return (u64(2) << 60) | (u64(u32(ta.symbol)) << 28) | u64(ac)
		}
		.type_parameter {
			return (u64(3) << 60) | u64(u32(ta.symbol))
		}
		.interface {
			return (u64(4) << 60) | u64(u32(ta.symbol))
		}
		.type_reference {
			is_alias := if ta.type0 != mem.nil_type_id
				&& (c.store.get(ta.type0).object_flags & of_alias_target) != 0 {
				u64(1)
			} else {
				u64(0)
			}
			sa := if ta.symbol != nil_global_symbol_id {
				ta.symbol
			} else if ta.type0 != mem.nil_type_id {
				c.store.get(ta.type0).symbol
			} else {
				nil_global_symbol_id
			}
			sa_c := if u32(sa) > 0x7fff_ffff { u32(0x7fff_ffff) } else { u32(sa) }
			sc := if ta.scalar1 > 255 { u32(255) } else { ta.scalar1 }
			mut k := (u64(5) << 60) | (is_alias << 59) | (u64(sa_c) << 28) | (u64(sc) << 20)
			if ta.scalar1 >= 1 {
				k |= c.intersection_arg_tag(c.store.type_list_at(ta.scalar0))
			}
			return k
		}
		.object {
			if ta.symbol != nil_global_symbol_id {
				return (u64(6) << 60) | (u64(u32(ta.symbol)) << 28) | u64(ta.object_flags & 0x0fff_ffff)
			}
			if (ta.object_flags & of_single_signature_type) != 0 {
				s := c.store.get_sig(mem.SignatureId(ta.scalar0))
				fc := if u32(s.file_id) > 0xffff { u32(0xffff) } else { u32(s.file_id) }
				pc := if u32(s.params_len) > 0xfff { u32(0xfff) } else { u32(s.params_len) }
				return (u64(7) << 60) | (u64(fc) << 44) | (u64(u32(s.decl_node)) << 12) | u64(pc)
			}
			if rm := c.store.get_members(a) {
				p_c := if rm.props_len > 127 { u32(127) } else { rm.props_len }
				c_c := if rm.call_sigs_len > 7 { u32(7) } else { rm.call_sigs_len }
				ct_c := if rm.ctor_sigs_len > 3 { u32(3) } else { rm.ctor_sigs_len }
				ix_c := if rm.indices_len > 3 { u32(3) } else { rm.indices_len }
				a0_raw := if rm.props_len >= 1 {
					u32(c.store.prop_at(rm.props_start).name_atom)
				} else {
					u32(0)
				}
				a1_raw := if rm.props_len >= 2 {
					u32(c.store.prop_at(rm.props_start + 1).name_atom)
				} else {
					u32(0)
				}
				a0_c := if a0_raw > 0x7f_ffff { u32(0x7f_ffff) } else { a0_raw }
				a1_c := if a1_raw > 0x7f_ffff { u32(0x7f_ffff) } else { a1_raw }
				return (u64(8) << 60) | (u64(p_c) << 53) | (u64(c_c) << 50) | (u64(ct_c) << 48) | (u64(ix_c) << 46) | (u64(a0_c) << 23) | u64(a1_c)
			}
			return u64(8) << 60
		}
		else {
			sym_c := if u32(ta.symbol) > 0xffff { u32(0xffff) } else { u32(ta.symbol) }
			sc_c := if ta.scalar1 > 0x3ff { u32(0x3ff) } else { ta.scalar1 }
			return (u64(9) << 60) | (u64(u8(ta.kind)) << 55) | (u64(ta.flags & 0x1fff_ffff) << 26) | (u64(sym_c) << 10) | u64(sc_c)
		}
	}
}

fn (c &Checker) intersection_member_less_tied(a mem.TypeId, b mem.TypeId) bool {
	if a == b {
		return false
	}
	ta := c.store.get(a)
	tb := c.store.get(b)
	match ta.kind {
		.intrinsic, .type_parameter {
			return a < b
		}
		.literal {
			match ta.literal_kind {
				.string, .big_int {
					if ta.scalar0 != tb.scalar0 {
						sa := c.atom_text(mem.AtomId(ta.scalar0))
						sb := c.atom_text(mem.AtomId(tb.scalar0))
						if sa != sb {
							return inline_str_less(sa, sb)
						}
					}
				}
				.number {
					va := ta.f64_val()
					vb := tb.f64_val()
					if va != vb {
						if va != va {
							return false
						}
						if vb != vb {
							return true
						}
						return va < vb
					}
				}
				else {}
			}
			if ta.symbol != tb.symbol {
				return ta.symbol < tb.symbol
			}
			return a < b
		}
		.unique_es_symbol {
			if ta.scalar0 != tb.scalar0 {
				return ta.scalar0 < tb.scalar0
			}
			return a < b
		}
		.interface {
			if ta.object_flags != tb.object_flags {
				return ta.object_flags < tb.object_flags
			}
			return a < b
		}
		.type_reference {
			sa := if ta.symbol != nil_global_symbol_id {
				ta.symbol
			} else if ta.type0 != mem.nil_type_id {
				c.store.get(ta.type0).symbol
			} else {
				nil_global_symbol_id
			}
			sb := if tb.symbol != nil_global_symbol_id {
				tb.symbol
			} else if tb.type0 != mem.nil_type_id {
				c.store.get(tb.type0).symbol
			} else {
				nil_global_symbol_id
			}
			if sa != sb {
				return sa < sb
			}
			if ta.scalar1 != tb.scalar1 {
				return ta.scalar1 < tb.scalar1
			}
			if ta.scalar1 >= 1 {
				t0a := c.intersection_arg_tag(c.store.type_list_at(ta.scalar0))
				t0b := c.intersection_arg_tag(c.store.type_list_at(tb.scalar0))
				if t0a != t0b {
					return t0a < t0b
				}
			}
			cmp := c.union_cmp_struct_top(a, b)
			if cmp != 0 {
				return cmp < 0
			}
			return a < b
		}
		.object {
			if ta.symbol != nil_global_symbol_id {
				if ta.object_flags != tb.object_flags {
					return ta.object_flags < tb.object_flags
				}
				return a < b
			}
			if (ta.object_flags & of_single_signature_type) != 0 {
				sa := c.store.get_sig(mem.SignatureId(ta.scalar0))
				sb := c.store.get_sig(mem.SignatureId(tb.scalar0))
				if sa.file_id != sb.file_id {
					return sa.file_id < sb.file_id
				}
				if sa.decl_node != sb.decl_node {
					return sa.decl_node < sb.decl_node
				}
				if sa.params_len != sb.params_len {
					return sa.params_len < sb.params_len
				}
				if ta.object_flags != tb.object_flags {
					return ta.object_flags < tb.object_flags
				}
				return a < b
			}
			has_a := c.store.get_members(a)
			has_b := c.store.get_members(b)
			if rma := has_a {
				if rmb := has_b {
					if rma.props_len != rmb.props_len {
						return rma.props_len < rmb.props_len
					}
					if rma.call_sigs_len != rmb.call_sigs_len {
						return rma.call_sigs_len < rmb.call_sigs_len
					}
					if rma.ctor_sigs_len != rmb.ctor_sigs_len {
						return rma.ctor_sigs_len < rmb.ctor_sigs_len
					}
					if rma.indices_len != rmb.indices_len {
						return rma.indices_len < rmb.indices_len
					}
					n_chk := if rma.props_len < 4 { int(rma.props_len) } else { 4 }
					for i in 0 .. n_chk {
						pa := u32(c.store.prop_at(rma.props_start + u32(i)).name_atom)
						pb := u32(c.store.prop_at(rmb.props_start + u32(i)).name_atom)
						if pa != pb {
							return pa < pb
						}
					}
					if ta.object_flags != tb.object_flags {
						return ta.object_flags < tb.object_flags
					}
					return a < b
				}
				return false
			}
			if has_b != none {
				return true
			}
			if ta.object_flags != tb.object_flags {
				return ta.object_flags < tb.object_flags
			}
			return a < b
		}
		else {
			if ta.symbol != tb.symbol {
				return ta.symbol < tb.symbol
			}
			if ta.scalar1 != tb.scalar1 {
				return ta.scalar1 < tb.scalar1
			}
			return a < b
		}
	}
}

@[inline]
fn (c &Checker) intersection_keyed_less(ka u64, ta mem.TypeId, kb u64, tb mem.TypeId) bool {
	if ka != kb {
		return ka < kb
	}
	return c.intersection_member_less_tied(ta, tb)
}

@[inline]
fn (c &Checker) intersection_member_less(a mem.TypeId, b mem.TypeId) bool {
	if a == b {
		return false
	}
	ka := c.intersection_sort_key(a)
	kb := c.intersection_sort_key(b)
	if ka != kb {
		return ka < kb
	}
	return c.intersection_member_less_tied(a, b)
}

@[noinline]
fn (c &Checker) sort_intersection_members_qsort_keys(mut arr []mem.TypeId, keys &u64, lo_in int, hi_in int) {
	mut lo := lo_in
	mut hi := hi_in
	for lo < hi {
		if hi - lo <= 16 {
			for i := lo + 1; i <= hi; i++ {
				key_t := arr[i]
				key_k := unsafe { keys[i] }
				mut j := i - 1
				for j >= lo && c.intersection_keyed_less(key_k, key_t, unsafe { keys[j] }, arr[j]) {
					arr[j + 1] = arr[j]
					unsafe {
						keys[j + 1] = keys[j]
					}
					j--
				}
				arr[j + 1] = key_t
				unsafe {
					keys[j + 1] = key_k
				}
			}
			return
		}
		mid := lo + (hi - lo) / 2
		pivot_t := arr[mid]
		pivot_k := unsafe { keys[mid] }
		mut i := lo
		mut j := hi
		for i <= j {
			for c.intersection_keyed_less(unsafe { keys[i] }, arr[i], pivot_k, pivot_t) {
				i++
			}
			for c.intersection_keyed_less(pivot_k, pivot_t, unsafe { keys[j] }, arr[j]) {
				j--
			}
			if i <= j {
				tmp_t := arr[i]
				arr[i] = arr[j]
				arr[j] = tmp_t
				unsafe {
					tmp_k := keys[i]
					keys[i] = keys[j]
					keys[j] = tmp_k
				}
				i++
				j--
			}
		}
		if j - lo < hi - i {
			if lo < j {
				c.sort_intersection_members_qsort_keys(mut arr, keys, lo, j)
			}
			lo = i
		} else {
			if i < hi {
				c.sort_intersection_members_qsort_keys(mut arr, keys, i, hi)
			}
			hi = j
		}
	}
}

@[noinline]
fn (c &Checker) sort_intersection_members(mut arr []mem.TypeId) {
	if arr.len <= 1 {
		return
	}
	if arr.len <= 64 {
		mut s_keys := [64]u64{}
		for i in 0 .. arr.len {
			s_keys[i] = c.intersection_sort_key(arr[i])
		}
		c.sort_intersection_members_qsort_keys(mut arr, unsafe { &s_keys[0] }, 0, arr.len - 1)
		return
	}
	mut h_keys := []u64{len: arr.len}
	for i in 0 .. arr.len {
		h_keys[i] = c.intersection_sort_key(arr[i])
	}
	c.sort_intersection_members_qsort_keys(mut arr, unsafe { &h_keys[0] }, 0, arr.len - 1)
	unsafe {
		h_keys.free()
	}
}

fn (c &Checker) intersection_preserves_order_2(a mem.TypeId, b mem.TypeId) bool {
	if (c.store.flags(a) & tf_object) == 0 || (c.store.flags(b) & tf_object) == 0 {
		return false
	}
	has_in_prog := c.in_progress_ctors.len > 0
	mut a_ctor := false
	if rm := c.store.get_members(a) {
		a_ctor = rm.ctor_sigs_len > 0
	} else if has_in_prog {
		a_ctor = a in c.in_progress_ctors
	}
	if !a_ctor {
		return false
	}
	if rm := c.store.get_members(b) {
		return rm.ctor_sigs_len > 0
	}
	return has_in_prog && b in c.in_progress_ctors
}

fn (c &Checker) intersection_preserves_order(members []mem.TypeId) bool {
	if members.len < 2 {
		return false
	}
	mut ctor_count := 0
	has_in_prog := c.in_progress_ctors.len > 0
	for m in members {
		if (c.store.flags(m) & tf_object) == 0 {
			continue
		}
		if rm := c.store.get_members(m) {
			if rm.ctor_sigs_len > 0 {
				ctor_count++
				if ctor_count >= 2 {
					return true
				}
			}
		} else if has_in_prog && m in c.in_progress_ctors {
			ctor_count++
			if ctor_count >= 2 {
				return true
			}
		}
	}
	return false
}

pub fn (mut c Checker) get_optional_type(ty mem.TypeId, include_undefined bool) mem.TypeId {
	if !include_undefined {
		return ty
	}
	f := c.store.flags(ty)
	if (f & (tf_undefined | tf_any | tf_unknown | tf_void)) != 0 {
		return ty
	}
	if cached := c.optional_types.get(u64(ty)) {
		return cached
	}
	if (f & tf_union) != 0 {
		ud := c.store.get(ty)
		for i in 0 .. ud.scalar1 {
			m := c.store.type_list_at(ud.scalar0 + i)
			if m == c.store.undefined_type
				|| (c.store.flags(m) & (tf_undefined | tf_any | tf_unknown | tf_void)) != 0 {
				c.optional_types.set(u64(ty), ty)
				return ty
			}
		}
	}
	res := c.get_union_type_2(ty, c.store.undefined_type)
	c.optional_types.set(u64(ty), res)
	return res
}

fn (mut c Checker) get_index_type_unmemoized(ty mem.TypeId, f TypeFlags, index_flags IndexFlags) mem.TypeId {
	if (f & tf_union) != 0 {
		// keyof (A | B) = (keyof A) & (keyof B)
		members := c.get_union_members(ty)
		if members.len <= 8 {
			mut s_ks := [8]mem.TypeId{}
			for i, m in members {
				s_ks[i] = c.get_index_type(m, index_flags)
			}
			return c.get_intersection_type(ptr_view(unsafe { &s_ks[0] }, members.len))
		}
		mut key_sets := []mem.TypeId{cap: members.len}
		for m in members {
			key_sets << c.get_index_type(m, index_flags)
		}
		res_ku := c.get_intersection_type(key_sets)
		unsafe {
			key_sets.free()
		}
		return res_ku
	}
	if (f & tf_intersection) != 0 {
		members := c.get_union_members(ty)
		if members.len <= 8 {
			mut s_ks := [8]mem.TypeId{}
			for i, m in members {
				s_ks[i] = c.get_index_type(m, index_flags)
			}
			return c.get_union_type(ptr_view(unsafe { &s_ks[0] }, members.len))
		}
		mut key_sets := []mem.TypeId{cap: members.len}
		for m in members {
			key_sets << c.get_index_type(m, index_flags)
		}
		res_ki := c.get_union_type(key_sets)
		unsafe {
			key_sets.free()
		}
		return res_ki
	}
	if (c.store.get(ty).object_flags & of_single_signature_type) != 0 {
		return c.store.never_type
	}
	mut rm := unsafe { &ResolvedMembers(nil) }
	if existing_rm := c.store.get_members(ty) {
		rm = existing_rm
	} else {
		di := c.store.get(ty)
		if ((di.kind == .type_reference && di.type0 != mem.nil_type_id
			&& (c.store.get(di.type0).object_flags & of_alias_target) == 0)
			|| (di.kind == .object && (di.object_flags & of_instantiated) != 0
				&& di.type0 != mem.nil_type_id))
			&& !c.resolving_members.contains(u64(ty))
			&& !c.resolving_members.contains(u64(di.type0)) {
			base_rm := c.resolve_structured_type_members(di.type0)
			mut keys_static := true
			for ii in 0 .. base_rm.indices_len {
				ix := c.store.index_at(base_rm.indices_start + ii)
				if (c.store.get_tp_var_bits(ix.key_type) & 3) != 1
					&& c.type_contains_type_parameter(ix.key_type) {
					keys_static = false
					break
				}
			}
			if keys_static {
				rm = base_rm
			}
		}
		if isnil(rm) {
			rm = c.resolve_structured_type_members(ty)
		}
	}
	if int(rm.props_len) <= 13 {
		mut s_keys := [16]mem.TypeId{}
		mut s_len := 0
		for pi in 0 .. rm.props_len {
			p := c.store.prop_at(rm.props_start + pi)
			if !p.is_private() && !p.is_protected() {
				s_keys[s_len] = c.store.get_string_literal_type_atom(p.name_atom, false)
				s_len++
			}
		}
		if rm.has_string_index {
			s_keys[s_len] = c.store.string_type
			s_len++
			if !rm.has_number_index && (c.store.get(ty).object_flags & of_from_type_node) == 0 {
				s_keys[s_len] = c.store.number_type
				s_len++
			}
		}
		if rm.has_number_index {
			s_keys[s_len] = c.store.number_type
			s_len++
		}
		for ii in 0 .. rm.indices_len {
			ix := c.store.index_at(rm.indices_start + ii)
			if (c.store.flags(ix.key_type) & tf_es_symbol) != 0 {
				s_keys[s_len] = c.store.es_symbol_type
				s_len++
				break
			}
		}
		if s_len == 0 {
			return c.store.never_type
		}
		return c.get_union_type(ptr_view(unsafe { &s_keys[0] }, s_len))
	}
	mut keys := []mem.TypeId{cap: int(rm.props_len) + 3}
	for pi in 0 .. rm.props_len {
		p := c.store.prop_at(rm.props_start + pi)
		if !p.is_private() && !p.is_protected() {
			keys << c.store.get_string_literal_type_atom(p.name_atom, false)
		}
	}
	if rm.has_string_index {
		keys << c.store.string_type
		if !rm.has_number_index && (c.store.get(ty).object_flags & of_from_type_node) == 0 {
			keys << c.store.number_type
		}
	}
	if rm.has_number_index {
		keys << c.store.number_type
	}
	for ii in 0 .. rm.indices_len {
		ix := c.store.index_at(rm.indices_start + ii)
		if (c.store.flags(ix.key_type) & tf_es_symbol) != 0 {
			keys << c.store.es_symbol_type
			break
		}
	}
	if keys.len == 0 {
		unsafe {
			keys.free()
		}
		return c.store.never_type
	}
	res_ko := c.get_union_type(keys)
	unsafe {
		keys.free()
	}
	return res_ko
}

pub fn (mut c Checker) get_index_type(ty mem.TypeId, index_flags IndexFlags) mem.TypeId {
	f := c.store.flags(ty)
	if (f & tf_any) != 0 {
		if c.any_index_type == mem.nil_type_id {
			mut abuf := [3]mem.TypeId{}
			abuf[0] = c.store.string_type
			abuf[1] = c.store.number_type
			abuf[2] = c.store.es_symbol_type
			c.any_index_type = c.get_union_type(ptr_view(unsafe { &abuf[0] }, 3))
		}
		return c.any_index_type
	}
	if (f & tf_unknown) != 0 || (f & tf_never) != 0 {
		return c.store.never_type
	}
	if (f & tf_type_variable) != 0 {
		return c.get_index_type_cached(ty, index_flags)
	}
	d := c.store.get(ty)
	if d.kind == .type_reference
		&& (c.store.get(d.type0).object_flags & of_alias_target) != 0
		&& c.type_has_actual_type_parameter(ty) {
		return c.get_index_type_cached(ty, index_flags)
	}
	if d.kind == .mapped && c.type_contains_type_parameter(ty) {
		return c.get_index_type_cached(ty, index_flags)
	}
	if d.kind == .interface {
		if rm := c.store.get_members(ty) {
			if rm.props_len > 4 {
				// Bit 31 separates evaluated keyof memo entries from deferred index-type entries.
				mkey := (u64(ty) << 32) | u64(index_flags) | (u64(1) << 31)
				if cached := c.index_type_l1.get(mkey) {
					return cached
				}
				res := c.get_index_type_unmemoized(ty, f, index_flags)
				if res != mem.nil_type_id && res != c.store.error_type
					&& res != c.store.resolving_type {
					c.index_type_l1.set(mkey, res)
				}
				return res
			}
		}
	}
	should_memo := (f & (tf_union | tf_intersection)) != 0
		|| (d.kind == .mapped && c.store.type_extra_of(d).type3 != mem.nil_type_id)
	if should_memo && !c.in_variance_probe && !c.suppress_errors
		&& c.resolving_members.count() == 0 && c.resolving_declared_symbols.count() == 0
		&& c.resolving_mapped_types.count() == 0 && c.resolving_symbols.count() == 0
		&& c.instantiation_depth < max_instantiation_depth - 4
		&& c.current_inst_count < max_instantiation_count / 2 {
		// Bit 31 separates evaluated keyof memo entries from deferred index-type entries.
		mkey := (u64(ty) << 32) | u64(index_flags) | (u64(1) << 31)
		if cached := c.index_type_l1.get(mkey) {
			return cached
		}
		gate := c.begin_rel_cycle_gate()
		diags0 := c.diagnostics.len
		fdiags0 := c.file_diagnostics.len
		sup_hit0 := c.suppressed_diag_hit
		c.suppressed_diag_hit = false
		inst_before := c.local_inst_count
		depth0 := c.instantiation_depth
		wc0 := unsafe { c.store.get_worker_cycle_cache(c.worker_id) }
		nrel0 := if !isnil(wc0) { wc0.non_rel_seq } else { u64(0) }
		res := c.get_index_type_unmemoized(ty, f, index_flags)
		raw_delta := c.local_inst_count - inst_before
		wc_after := unsafe { c.store.get_worker_cycle_cache(c.worker_id) }
		nrel_ok := (isnil(wc_after) && nrel0 == 0)
			|| (!isnil(wc_after) && wc_after.non_rel_seq == nrel0)
		ok_to_memo := res != mem.nil_type_id && res != c.store.error_type
			&& res != c.store.resolving_type && gate.is_cycle_ok(c) && nrel_ok
			&& c.diagnostics.len == diags0 && c.file_diagnostics.len == fdiags0
			&& !c.suppressed_diag_hit && c.instantiation_depth == depth0
			&& c.resolving_members.count() == 0 && c.resolving_declared_symbols.count() == 0
			&& c.resolving_mapped_types.count() == 0 && c.resolving_symbols.count() == 0
			&& raw_delta <= u64(max_instantiation_count / 2)
		c.suppressed_diag_hit = sup_hit0 || c.suppressed_diag_hit
		if ok_to_memo {
			c.index_type_l1.set(mkey, res)
		}
		return res
	}
	return c.get_index_type_unmemoized(ty, f, index_flags)
}

fn (mut c Checker) get_index_type_or_resolved(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind == .index {
		if !c.type_contains_type_parameter(d.type0) {
			return c.get_index_type(d.type0, d.scalar0)
		}
	}
	return ty
}

pub fn (mut c Checker) get_indexed_access_type(obj mem.TypeId, idx mem.TypeId, acc AccessFlags) mem.TypeId {
	od := c.store.get(obj)
	if (od.flags & tf_any) != 0 {
		return c.store.any_type
	}
	id := c.store.get(idx)
	if (od.flags & tf_never) != 0 || (id.flags & tf_never) != 0 {
		return c.store.never_type
	}
	if c.in_variance_probe && (c.type_contains_variance_marker(obj, 0)
		|| c.type_contains_variance_marker(idx, 0)) {
		return c.get_indexed_access_type_cached(obj, idx, acc)
	}
	idx_has_tp := if (id.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		false
	} else {
		c.type_contains_type_parameter(idx)
	}
	if idx_has_tp || c.type_contains_type_parameter(obj) {
		if !idx_has_tp {
			if c.is_array_type(obj)
				&& ((id.flags & (tf_number | tf_number_literal)) != 0
					|| ((id.flags & tf_string_literal) != 0
						&& mem.AtomId(id.scalar0) == c.store.atom_length)) {
				return c.resolve_concrete_indexed_access(obj, idx, acc)
			}
			// Still simplify tuple when index is `number` or literal index without rest elements
			if od.kind == .tuple {
				if (id.flags & tf_number) != 0 {
					return c.resolve_concrete_indexed_access(obj, idx, acc)
				}
				t_ptr := c.store.tuple_elems.view_ptr(od.scalar0, od.scalar1)
				mut has_rest := false
				if !isnil(t_ptr) {
					for ti in 0 .. int(od.scalar1) {
						if unsafe { t_ptr[ti].is_rest } {
							has_rest = true
							break
						}
					}
				} else {
					for ti in 0 .. od.scalar1 {
						if c.store.tuple_elem_at(od.scalar0 + ti).is_rest {
							has_rest = true
							break
						}
					}
				}
				if !has_rest {
					return c.resolve_concrete_indexed_access(obj, idx, acc)
				}
			}
		}
		if !idx_has_tp && (od.flags & tf_intersection) != 0
			&& (id.flags & (tf_number | tf_number_literal)) != 0 {
			mut s_parts := [16]mem.TypeId{}
			mut s_n := 0
			mut h_parts := []mem.TypeId{}
			mut use_h := false
			for mi in 0 .. od.scalar1 {
				m := c.store.type_list_at(od.scalar0 + mi)
				md := c.store.get(m)
				mut part := mem.nil_type_id
				if md.kind == .tuple {
					t_ptr := c.store.tuple_elems.view_ptr(md.scalar0, md.scalar1)
					mut has_rest := false
					if !isnil(t_ptr) {
						for ti in 0 .. int(md.scalar1) {
							if unsafe { t_ptr[ti].is_rest } {
								has_rest = true
								break
							}
						}
					} else {
						for ti in 0 .. md.scalar1 {
							if c.store.tuple_elem_at(md.scalar0 + ti).is_rest {
								has_rest = true
								break
							}
						}
					}
					if !has_rest {
						part = c.resolve_concrete_indexed_access(m, idx, acc)
					}
				} else if c.is_array_type(m) {
					part = c.resolve_concrete_indexed_access(m, idx, acc)
				}
				if part != mem.nil_type_id {
					if !use_h {
						if s_n < 16 {
							s_parts[s_n] = part
							s_n++
						} else {
							use_h = true
							h_parts = []mem.TypeId{cap: int(od.scalar1)}
							for pi in 0 .. 16 {
								h_parts << s_parts[pi]
							}
							h_parts << part
						}
					} else {
						h_parts << part
					}
				}
			}
			if use_h {
				res_parts := c.get_intersection_type(h_parts)
				unsafe {
					h_parts.free()
				}
				return res_parts
			}
			if s_n > 0 {
				return c.get_intersection_type(ptr_view(unsafe { &s_parts[0] }, s_n))
			}
		}
		if !idx_has_tp && (id.flags & tf_string_literal) != 0 && (od.flags & tf_union) != 0 {
			if od.scalar1 > 0 && od.scalar1 <= 16 {
				mut parts := [16]mem.TypeId{}
				mut any_resolved := false
				u_ptr := c.store.type_lists.view_ptr(od.scalar0, od.scalar1)
				for ui in 0 .. int(od.scalar1) {
					m := if !isnil(u_ptr) {
						unsafe { u_ptr[ui] }
					} else {
						c.store.type_list_at(od.scalar0 + u32(ui))
					}
					ev_m := c.get_indexed_access_type(m, idx, acc)
					parts[ui] = ev_m
					ev_d := c.store.get(ev_m)
					if !(ev_d.kind == .indexed_access && ev_d.type0 == m && ev_d.type1 == idx) {
						any_resolved = true
					}
				}
				if any_resolved {
					return c.get_union_type(ptr_view(unsafe { &parts[0] }, int(od.scalar1)))
				}
			}
		}
		if !idx_has_tp && (id.flags & tf_string_literal) != 0
			&& (od.flags & (tf_object | tf_intersection)) != 0
			&& (od.flags & tf_type_parameter) == 0 {
			mut is_deferred_alias_ref := false
			if od.kind == .type_reference && od.type0 != mem.nil_type_id
				&& c.type_has_actual_type_parameter(obj) {
				td_obj := c.store.get(od.type0)
				if (td_obj.object_flags & of_alias_target) != 0 {
					rds_hit := td_obj.symbol != nil_global_symbol_id
						&& c.resolving_declared_symbols.contains(u64(td_obj.symbol))
					if rds_hit {
						c.note_non_rel_cycle()
					}
					is_deferred_alias_ref = rds_hit
						|| c.is_deferred_cond_or_indexed_alias(od.type0)
						|| (td_obj.symbol != nil_global_symbol_id && !rds_hit
							&& c.should_defer_alias_inst(c.get_declared_type_of_symbol(td_obj.symbol)))
				}
			}
			if od.kind !in [.tuple, .conditional, .mapped, .indexed_access, .substitution]
				&& !is_deferred_alias_ref {
				is_resolving := (c.resolving_members.contains(u64(obj)) && !c.has_resolving_tr_props(obj))
					|| (od.kind == .type_reference && c.resolving_members.contains(u64(od.type0)))
				if !is_resolving {
					if prop := c.get_property_of_type(obj, mem.AtomId(id.scalar0)) {
						mut ty := prop.prop_type
						if prop.is_optional() && c.strict_null_checks() {
							ty = c.get_optional_type(ty, true)
						}
						return ty
					}
				} else if c.resolving_members.contains(u64(obj)) {
					if prop := c.try_get_resolving_type_ref_prop(obj, mem.AtomId(id.scalar0)) {
						mut ty := prop.prop_type
						if prop.is_optional() && c.strict_null_checks() {
							ty = c.get_optional_type(ty, true)
						}
						return ty
					}
				}
			}
		}
		return c.get_indexed_access_type_cached(obj, idx, acc)
	}
	return c.resolve_concrete_indexed_access(obj, idx, acc)
}

@[inline]
fn resolved_idx_l1_hash(obj mem.TypeId, idx mem.TypeId, acc AccessFlags) int {
	h := (u64(u32(obj)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(idx)) * u64(0xbf58_476d_1ce4_e5b9)) ^ (u64(acc) * u64(0x94d0_49bb_1331_11eb))
	return int(((h ^ (h >> 32)) >> 20) & u64(worker_resolved_idx_l1_slots - 1))
}

fn (mut c Checker) resolve_concrete_indexed_access(obj mem.TypeId, idx mem.TypeId, _acc AccessFlags) mem.TypeId {
	if c.in_variance_probe && (c.type_contains_variance_marker(obj, 0)
		|| c.type_contains_variance_marker(idx, 0)) {
		return c.get_indexed_access_type_cached(obj, idx, _acc)
	}
	if (c.store.flags(obj) & tf_never) != 0 {
		return c.store.never_type
	}
	can_cache := !c.in_variance_probe && c.worker_id >= 0 && c.worker_id < 64
		&& c.resolving_members.count() == 0 && c.resolving_declared_symbols.count() == 0
		&& c.resolving_symbols.count() == 0 && c.resolving_mapped_types.count() == 0
	mut slot_i := 0
	if can_cache {
		slot_i = resolved_idx_l1_hash(obj, idx, _acc)
		wc := unsafe { c.store.get_worker_cycle_cache(c.worker_id) }
		if !isnil(wc) {
			slot := wc.resolved_idx_l1[slot_i]
			if slot.obj == obj && slot.idx == idx && slot.acc == u32(_acc)
				&& slot.res != mem.nil_type_id {
				return slot.res
			}
		}
		seq0 := c.rules.cycle_seq
		lim0 := c.rules.limit_seq
		dseq0 := c.def_cycle_seq
		res := c.resolve_concrete_indexed_access_uncached(obj, idx, _acc)
		if res != mem.nil_type_id && res != c.store.any_type && res != c.store.error_type
			&& res != c.store.resolving_type && c.rules.cycle_seq == seq0
			&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
			mut wc_w := c.store.ensure_worker_shadow_cache(c.worker_id) or {
				unsafe { &WorkerShadowCache(nil) }
			}
			if !isnil(wc_w) {
				wc_w.resolved_idx_l1[slot_i] = ResolvedIdxL1Slot{
					obj: obj
					idx: idx
					acc: u32(_acc)
					res: res
				}
			}
		}
		return res
	}
	return c.resolve_concrete_indexed_access_uncached(obj, idx, _acc)
}

fn (mut c Checker) resolve_concrete_indexed_access_uncached(obj mem.TypeId, idx mem.TypeId, _acc AccessFlags) mem.TypeId {
	if (c.store.flags(idx) & tf_union) != 0 {
		id_u := c.store.get(idx)
		n := int(id_u.scalar1)
		u_ptr := c.store.type_lists.view_ptr(id_u.scalar0, id_u.scalar1)
		if n <= 16 {
			mut s_res := [16]mem.TypeId{}
			for ui in 0 .. n {
				m := if !isnil(u_ptr) {
					unsafe { u_ptr[ui] }
				} else {
					c.store.type_list_at(id_u.scalar0 + u32(ui))
				}
				s_res[ui] = c.resolve_concrete_indexed_access(obj, m, _acc)
			}
			v := ptr_view(unsafe { &s_res[0] }, n)
			return if (_acc & acc_writing) != 0 {
				c.get_intersection_type(v)
			} else {
				c.get_union_type(v)
			}
		}
		mut results := []mem.TypeId{cap: n}
		for ui in 0 .. n {
			m := if !isnil(u_ptr) {
				unsafe { u_ptr[ui] }
			} else {
				c.store.type_list_at(id_u.scalar0 + u32(ui))
			}
			results << c.resolve_concrete_indexed_access(obj, m, _acc)
		}
		res_u := if (_acc & acc_writing) != 0 {
			c.get_intersection_type(results)
		} else {
			c.get_union_type(results)
		}
		unsafe {
			results.free()
		}
		return res_u
	}
	if (c.store.flags(obj) & tf_union) != 0 {
		od_u := c.store.get(obj)
		n := int(od_u.scalar1)
		u_ptr := c.store.type_lists.view_ptr(od_u.scalar0, od_u.scalar1)
		if n <= 16 {
			mut s_res := [16]mem.TypeId{}
			for ui in 0 .. n {
				m := if !isnil(u_ptr) {
					unsafe { u_ptr[ui] }
				} else {
					c.store.type_list_at(od_u.scalar0 + u32(ui))
				}
				s_res[ui] = c.resolve_concrete_indexed_access(m, idx, _acc)
			}
			return c.get_union_type(ptr_view(unsafe { &s_res[0] }, n))
		}
		mut results := []mem.TypeId{cap: n}
		for ui in 0 .. n {
			m := if !isnil(u_ptr) {
				unsafe { u_ptr[ui] }
			} else {
				c.store.type_list_at(od_u.scalar0 + u32(ui))
			}
			results << c.resolve_concrete_indexed_access(m, idx, _acc)
		}
		res_u := c.get_union_type(results)
		unsafe {
			results.free()
		}
		return res_u
	}

	od := c.store.get(obj)
	id := c.store.get(idx)

	if od.kind == .tuple {
		elem_len := int(od.scalar1)
		if (id.flags & tf_number_literal) != 0 {
			n := int(id.f64_val())
			if n >= 0 && n < elem_len {
				el := c.store.tuple_elem_at(od.scalar0 + u32(n))
				if el.is_rest || el.flags == elem_variadic {
					return c.get_element_type_of_array_type(el.element_type)
				}
				return el.element_type
			}
			if n >= elem_len && elem_len > 0 {
				last_el := c.store.tuple_elem_at(od.scalar0 + u32(elem_len - 1))
				if last_el.is_rest || last_el.flags == elem_variadic {
					return c.get_element_type_of_array_type(last_el.element_type)
				}
			}
		}
		if (id.flags & tf_string_literal) != 0 {
			sname := c.atom_text(mem.AtomId(id.scalar0))
			if sname == 'length' {
				mut has_rest := false
				for i in 0 .. elem_len {
					if c.store.tuple_elem_at(od.scalar0 + u32(i)).is_rest {
						has_rest = true
						break
					}
				}
				if has_rest {
					return c.store.number_type
				}
				return c.store.get_number_literal_type(f64(elem_len), false)
			}
			n := sname.int()
			if sname == n.str() && n >= 0 && n < elem_len {
				return c.store.tuple_elem_at(od.scalar0 + u32(n)).element_type
			}
		}
		if (id.flags & tf_number) != 0 {
			if elem_len <= 16 {
				mut s_et := [16]mem.TypeId{}
				for i in 0 .. elem_len {
					te := c.store.tuple_elem_at(od.scalar0 + u32(i))
					s_et[i] = if te.flags == elem_variadic {
						c.get_iterated_type(te.element_type)
					} else {
						te.element_type
					}
				}
				return c.get_union_type(ptr_view(unsafe { &s_et[0] }, elem_len))
			}
			mut etypes := []mem.TypeId{cap: elem_len}
			for i in 0 .. elem_len {
				te := c.store.tuple_elem_at(od.scalar0 + u32(i))
				etypes << if te.flags == elem_variadic {
					c.get_iterated_type(te.element_type)
				} else {
					te.element_type
				}
			}
			res_et := c.get_union_type(etypes)
			unsafe {
				etypes.free()
			}
			return res_et
		}
	}

	if c.is_array_type(obj) {
		if (id.flags & (tf_number | tf_number_literal)) != 0 {
			elem_ty := c.get_element_type_of_array_type(obj)
			return if (_acc & acc_expression_position) != 0 && (_acc & acc_writing) == 0
				&& c.no_unchecked_indexed_access() {
				c.get_optional_type(elem_ty, true)
			} else {
				elem_ty
			}
		}
		if (id.flags & tf_string_literal) != 0 {
			if mem.AtomId(id.scalar0) == c.store.atom_length {
				return c.store.number_type
			}
			sname := c.atom_text(mem.AtomId(id.scalar0))
			n := sname.int()
			if sname == n.str() && n >= 0 {
				elem_ty := c.get_element_type_of_array_type(obj)
				return if (_acc & acc_expression_position) != 0 && (_acc & acc_writing) == 0
					&& c.no_unchecked_indexed_access() {
					c.get_optional_type(elem_ty, true)
				} else {
					elem_ty
				}
			}
		}
	}

	if (id.flags & tf_string_literal) != 0 {
		atom := mem.AtomId(id.scalar0)
		if c.resolving_members.contains(u64(obj)) {
			if prop := c.try_get_resolving_type_ref_prop(obj, atom) {
				mut ty := prop.prop_type
				if prop.is_optional() && c.strict_null_checks() {
					ty = c.get_optional_type(ty, true)
				}
				return ty
			}
		}
		if prop := c.get_property_of_type(obj, atom) {
			mut ty := prop.prop_type
			if prop.is_optional() && c.strict_null_checks() {
				ty = c.get_optional_type(ty, true)
			}
			return ty
		}
	}
	if (id.flags & tf_number_literal) != 0 {
		if (od.flags & tf_intersection) != 0 {
			mut s_parts := [16]mem.TypeId{}
			mut s_n := 0
			mut h_parts := []mem.TypeId{}
			mut use_h := false
			for mi in 0 .. od.scalar1 {
				m := c.store.type_list_at(od.scalar0 + mi)
				md := c.store.get(m)
				if md.kind == .tuple || c.is_array_type(m) {
					part := c.resolve_concrete_indexed_access(m, idx, _acc)
					if !use_h {
						if s_n < 16 {
							s_parts[s_n] = part
							s_n++
						} else {
							use_h = true
							h_parts = []mem.TypeId{cap: int(od.scalar1)}
							for pi in 0 .. 16 {
								h_parts << s_parts[pi]
							}
							h_parts << part
						}
					} else {
						h_parts << part
					}
				}
			}
			if use_h {
				res_parts := c.get_intersection_type(h_parts)
				unsafe {
					h_parts.free()
				}
				return res_parts
			}
			if s_n > 0 {
				return c.get_intersection_type(ptr_view(unsafe { &s_parts[0] }, s_n))
			}
		}
		id_nv := id.f64_val()
		n_int := int(id_nv)
		if id_nv >= 0 && f64(n_int) == id_nv {
			num_atom := if n_int < 128 {
				c.store.num_atoms[n_int]
			} else {
				c.intern_atom(n_int.str())
			}
			if prop := c.get_property_of_type(obj, num_atom) {
				mut ty := prop.prop_type
				if prop.is_optional() && c.strict_null_checks() {
					ty = c.get_optional_type(ty, true)
				}
				return ty
			}
		}
		if idx_ty := c.get_index_type_of_type_by_kind(obj, .number) {
			return if (_acc & acc_expression_position) != 0 && (_acc & acc_writing) == 0
				&& c.no_unchecked_indexed_access() {
				c.get_optional_type(idx_ty, true)
			} else {
				idx_ty
			}
		}
	}
	if (id.flags & tf_number) != 0 {
		if (od.flags & tf_intersection) != 0 {
			mut s_parts := [16]mem.TypeId{}
			mut s_n := 0
			mut h_parts := []mem.TypeId{}
			mut use_h := false
			for mi in 0 .. od.scalar1 {
				m := c.store.type_list_at(od.scalar0 + mi)
				md := c.store.get(m)
				if md.kind == .tuple || c.is_array_type(m) {
					part := c.resolve_concrete_indexed_access(m, idx, _acc)
					if !use_h {
						if s_n < 16 {
							s_parts[s_n] = part
							s_n++
						} else {
							use_h = true
							h_parts = []mem.TypeId{cap: int(od.scalar1)}
							for pi in 0 .. 16 {
								h_parts << s_parts[pi]
							}
							h_parts << part
						}
					} else {
						h_parts << part
					}
				}
			}
			if use_h {
				res_parts := c.get_intersection_type(h_parts)
				unsafe {
					h_parts.free()
				}
				return res_parts
			}
			if s_n > 0 {
				return c.get_intersection_type(ptr_view(unsafe { &s_parts[0] }, s_n))
			}
		}
		if idx_ty := c.get_index_type_of_type_by_kind(obj, .number) {
			return if (_acc & acc_expression_position) != 0 && (_acc & acc_writing) == 0
				&& c.no_unchecked_indexed_access() {
				c.get_optional_type(idx_ty, true)
			} else {
				idx_ty
			}
		}
	}
	if (id.flags & tf_string) != 0 {
		if idx_ty := c.get_index_type_of_type_by_kind(obj, .string) {
			return if (_acc & acc_expression_position) != 0 && (_acc & acc_writing) == 0
				&& c.no_unchecked_indexed_access() {
				c.get_optional_type(idx_ty, true)
			} else {
				idx_ty
			}
		}
	}
	if idx_ty := c.get_index_type_of_type_by_kind(obj, .string) {
		return if (_acc & acc_expression_position) != 0 && (_acc & acc_writing) == 0
			&& c.no_unchecked_indexed_access() {
			c.get_optional_type(idx_ty, true)
		} else {
			idx_ty
		}
	}
	return c.store.any_type
}

fn (mut c Checker) get_simplified_type(ty mem.TypeId, _writing bool) mem.TypeId {
	eff := c.unwrap_noinfer_type(ty)
	if eff != ty {
		return c.get_simplified_type(eff, _writing)
	}
	d := c.store.get(ty)
	if d.kind == .indexed_access {
		if !c.type_contains_type_parameter(d.type0) && !c.type_contains_type_parameter(d.type1) {
			return c.resolve_concrete_indexed_access(d.type0, d.type1, d.scalar0)
		}
		if !c.type_contains_type_parameter(d.type1)
			&& c.is_array_type(d.type0)
			&& (c.store.flags(d.type1) & (tf_number | tf_number_literal)) != 0 {
			return c.resolve_concrete_indexed_access(d.type0, d.type1, d.scalar0)
		}
		if !c.type_contains_type_parameter(d.type1)
			&& (c.store.flags(d.type1) & (tf_string_literal | tf_number_literal | tf_number | tf_union)) != 0
			&& c.store.kind(d.type0) in [.interface, .object, .type_reference, .tuple, .intersection] {
			od := c.store.get(d.type0)
			is_res := c.resolving_members.contains(u64(d.type0))
				|| (od.kind == .type_reference && c.resolving_members.contains(u64(od.type0)))
			if !is_res {
				ev := c.resolve_concrete_indexed_access(d.type0, d.type1, d.scalar0)
				if ev != mem.nil_type_id && ev != ty && ev != c.store.any_type {
					return ev
				}
			}
		}
	}
	return ty
}

pub fn (mut c Checker) get_conditional_type(check_t mem.TypeId, extends_t mem.TypeId, true_t mem.TypeId, false_t mem.TypeId) mem.TypeId {
	return c.get_conditional_type_with_root(check_t, extends_t, true_t, false_t,
		mem.nil_type_id, nil_mapper_id)
}

@[inline]
fn (mut c Checker) resolve_rooted_cond_branch(branch_t mem.TypeId, is_true bool, is_rooted bool, root_ty mem.TypeId, cond_mapper MapperId) mem.TypeId {
	if !is_rooted || branch_t != mem.nil_type_id {
		return branch_t
	}
	rb := c.cond_branch_type(root_ty, is_true)
	if rb == mem.nil_type_id {
		return mem.nil_type_id
	}
	return c.instantiate_type(rb, cond_mapper)
}

fn (mut c Checker) get_conditional_type_with_root(check_t mem.TypeId, extends_t mem.TypeId, true_t mem.TypeId, false_t mem.TypeId, root_ty mem.TypeId, cond_mapper MapperId) mem.TypeId {
	is_rooted := root_ty != mem.nil_type_id && cond_mapper != nil_mapper_id
		&& c.store.mappers.get(u32(cond_mapper)).kind() != .function
	if (c.store.flags(check_t) & tf_any) != 0 {
		mut eff_true_t := c.resolve_rooted_cond_branch(true_t, true, is_rooted, root_ty,
			cond_mapper)
		eff_false_t := c.resolve_rooted_cond_branch(false_t, false, is_rooted, root_ty,
			cond_mapper)
		if extends_t != mem.nil_type_id && c.object_could_contain_type_vars(extends_t) {
			mut ip_buf := InferParamsBuf{}
			c.collect_infer_type_params_buf(extends_t, mut ip_buf)
			if ip_buf.len > 0 {
				infer_p := ip_buf.view()
				if ip_buf.len <= 16 {
					mut s_vals := [16]mem.TypeId{}
					for i in 0 .. ip_buf.len {
						s_vals[i] = c.store.any_type
					}
					inf_mapper := c.store.create_type_mapper(infer_p, ptr_view(unsafe { &s_vals[0] },
						ip_buf.len))
					eff_true_t = c.instantiate_type(eff_true_t, inf_mapper)
				} else {
					mut inf_vals := []mem.TypeId{len: infer_p.len, init: c.store.any_type}
					inf_mapper := c.store.create_type_mapper(infer_p, inf_vals)
					eff_true_t = c.instantiate_type(eff_true_t, inf_mapper)
					unsafe {
						inf_vals.free()
					}
				}
			}
			ip_buf.free()
		}
		return c.get_union_type_2(eff_true_t, eff_false_t)
	}
	if (!c.type_contains_type_parameter(check_t)
		|| (!c.type_has_actual_type_parameter(check_t)
			&& c.store.kind(check_t) !in [.type_parameter, .indexed_access, .conditional,
				.substitution]))
		&& !c.type_contains_outer_type_parameter(extends_t) {
		eff_true_t := c.resolve_rooted_cond_branch(true_t, true, is_rooted, root_ty,
			cond_mapper)
		eff_false_t := c.resolve_rooted_cond_branch(false_t, false, is_rooted, root_ty,
			cond_mapper)
		return c.evaluate_conditional_type(check_t, extends_t, eff_true_t, eff_false_t)
	}
	if c.cond_check_definitely_false(check_t, extends_t) {
		eff_false_t := c.resolve_rooted_cond_branch(false_t, false, is_rooted, root_ty,
			cond_mapper)
		if eff_false_t != mem.nil_type_id {
			return eff_false_t
		}
	}
	if !c.type_contains_outer_type_parameter(extends_t)
		&& c.is_single_call_sig_object(check_t)
		&& c.is_single_call_sig_object(extends_t)
		&& c.object_could_contain_type_vars(extends_t) {
		eff_true_t := c.resolve_rooted_cond_branch(true_t, true, is_rooted, root_ty,
			cond_mapper)
		if ev := c.try_evaluate_structural_infer_conditional(check_t, extends_t, eff_true_t) {
			return ev
		}
	}
	mut store_root := u32(0)
	mut store_mapper := u32(0)
	mut store_true := true_t
	mut store_false := false_t
	if is_rooted {
		store_root = u32(root_ty)
		store_mapper = u32(cond_mapper)
		store_true = mem.nil_type_id
		store_false = mem.nil_type_id
	}
	return c.store.get_or_alloc_conditional_type(check_t, extends_t, store_true, store_false,
		store_root, store_mapper)
}

// cond_true_type returns the conditional's true branch, lazily instantiating and
// CAS-publishing it from (root_ty, cond_mapper) when unpopulated.
@[inline]
pub fn (mut c Checker) cond_true_type(tid mem.TypeId) mem.TypeId {
	return c.cond_branch_type(tid, true)
}

// cond_false_type returns the conditional's false branch, lazily instantiating and
// CAS-publishing it from (root_ty, cond_mapper) when unpopulated.
@[inline]
pub fn (mut c Checker) cond_false_type(tid mem.TypeId) mem.TypeId {
	return c.cond_branch_type(tid, false)
}

@[inline]
fn (mut c Checker) cond_branch_type(tid mem.TypeId, is_true bool) mem.TypeId {
	return c.cond_branch_type_depth(tid, is_true, 0)
}

fn (mut c Checker) cond_branch_type_depth(tid mem.TypeId, is_true bool, depth int) mem.TypeId {
	d := c.store.get(tid)
	raw := c.store.cond_branch_raw(d, is_true)
	if raw != mem.nil_type_id {
		return raw
	}
	if depth >= 64 || d.kind != .conditional || d.scalar0 == 0 || d.scalar1 == 0
		|| u32(tid) == d.scalar0 {
		return mem.nil_type_id
	}
	root_ty := mem.TypeId(d.scalar0)
	mapper := MapperId(d.scalar1)
	root_branch := c.cond_branch_type_depth(root_ty, is_true, depth + 1)
	if root_branch == mem.nil_type_id {
		return mem.nil_type_id
	}
	cseq0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	res := c.instantiate_type(root_branch, mapper)
	if res != mem.nil_type_id && res != c.store.error_type && res != c.store.resolving_type
		&& c.rules.cycle_seq == cseq0 && c.def_cycle_seq == dseq0 && c.rules.limit_seq == lim0
		&& !c.suppress_errors {
		return c.store.cond_branch_cas(tid, is_true, res)
	}
	return res
}

fn (c &Checker) mapper_is_pure_structural(m MapperId, depth int) bool {
	if m == nil_mapper_id {
		return true
	}
	if depth >= 8 {
		return false
	}
	md := c.store.mappers.get_unchecked(u32(m))
	return match md.kind() {
		.simple, .array {
			true
		}
		.merged {
			c.mapper_is_pure_structural(md.mapper1(), depth + 1)
				&& c.mapper_is_pure_structural(md.mapper2(), depth + 1)
		}
		.function {
			false
		}
	}
}

// extract_mapper_targets copies target TypeIds from a non-function mapper into out[count..].
// Returns -1 if a .function mapper is encountered, nesting exceeds 8, or total targets exceed 16.
fn (c &Checker) extract_mapper_targets(m MapperId, out &mem.TypeId, count int, depth int) int {
	if m == nil_mapper_id {
		return count
	}
	if depth >= 8 {
		return -1
	}
	md := c.store.mappers.get_unchecked(u32(m))
	match md.kind() {
		.simple {
			if count >= 16 {
				return -1
			}
			unsafe {
				out[count] = md.target()
			}
			return count + 1
		}
		.array {
			ln := int(md.list_len())
			st_idx := md.list_start()
			if st_idx == 0 || ln == 0 {
				return count
			}
			if count + ln > 16 {
				return -1
			}
			for i in 0 .. ln {
				pair := unsafe { c.store.mapper_pairs.base[st_idx + u32(i)] }
				unsafe {
					out[count + i] = pair.target
				}
			}
			return count + ln
		}
		.merged {
			n1 := c.extract_mapper_targets(md.mapper1(), out, count, depth + 1)
			if n1 < 0 {
				return -1
			}
			return c.extract_mapper_targets(md.mapper2(), out, n1, depth + 1)
		}
		.function {
			return -1
		}
	}
}

// mappers_sources_disjoint checks that mapper a does not remap any source in mapper b.
fn (c &Checker) mappers_sources_disjoint(a MapperId, b MapperId, depth int) bool {
	if a == nil_mapper_id || b == nil_mapper_id {
		return true
	}
	if (c.store.mapper_sources_mask(a) & c.store.mapper_sources_mask(b)) == 0 {
		return true
	}
	if depth >= 8 {
		return false
	}
	md := c.store.mappers.get_unchecked(u32(b))
	match md.kind() {
		.simple {
			src := md.source()
			return c.store.map_type_param(a, src) == src
		}
		.array {
			ln := md.list_len()
			st_idx := md.list_start()
			if st_idx == 0 || ln == 0 {
				return true
			}
			if ln > 16 {
				return false
			}
			for i in 0 .. ln {
				pair := unsafe { c.store.mapper_pairs.base[st_idx + i] }
				if c.store.map_type_param(a, pair.source) != pair.source {
					return false
				}
			}
			return true
		}
		.merged {
			return c.mappers_sources_disjoint(a, md.mapper1(), depth + 1)
				&& c.mappers_sources_disjoint(a, md.mapper2(), depth + 1)
		}
		.function {
			return false
		}
	}
}

// cond_template_combine_safe reports whether instantiate_type(tmpl, combine(tm, eff_m))
// is equivalent to instantiate_type(instantiate_type(tmpl, tm), eff_m).
fn (c &Checker) cond_template_combine_safe(tm MapperId, eff_m MapperId, inf_m MapperId) bool {
	if tm == nil_mapper_id {
		return true
	}
	if !c.mapper_is_pure_structural(tm, 0) || !c.mapper_is_pure_structural(eff_m, 0) {
		return false
	}
	if inf_m != nil_mapper_id && !c.mappers_sources_disjoint(tm, inf_m, 0) {
		return false
	}
	eff_mask := c.store.mapper_sources_mask(eff_m)
	if eff_mask == 0 {
		return true
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return false
	}
	for i in 0 .. n {
		if c.type_could_reference_tp_mask(tbuf[i], eff_mask, 0) {
			return false
		}
	}
	return true
}

fn (mut c Checker) instantiate_cond_branch_with_tmpl(ty mem.TypeId, is_true bool, tmpl mem.TypeId, tm MapperId, eff_m MapperId, inf_m MapperId) mem.TypeId {
	if tmpl != mem.nil_type_id {
		if tm == nil_mapper_id {
			return c.instantiate_type(tmpl, eff_m)
		}
		if c.cond_template_combine_safe(tm, eff_m, inf_m) {
			comb := c.store.combine_type_mappers(tm, eff_m)
			return c.instantiate_type(tmpl, comb)
		}
	}
	br := c.cond_branch_type(ty, is_true)
	if br == mem.nil_type_id {
		return mem.nil_type_id
	}
	return c.instantiate_type(br, eff_m)
}

@[inline]
fn (mut c Checker) instantiate_cond_branch(ty mem.TypeId, d &TypeData, is_true bool, eff_m MapperId, inf_m MapperId) mem.TypeId {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	return c.instantiate_cond_branch_with_tmpl(ty, is_true, tmpl, tm, eff_m, inf_m)
}

fn (c &Checker) cond_branch_tmpl_equals_tp(tmpl mem.TypeId, tm MapperId, tp mem.TypeId) bool {
	if tmpl == mem.nil_type_id {
		return false
	}
	if tm == nil_mapper_id {
		return tmpl == tp
	}
	if c.store.kind(tmpl) != .type_parameter || !c.mapper_is_pure_structural(tm, 0) {
		return false
	}
	return c.store.map_type_param(tm, tmpl) == tp
}

fn (c &Checker) cond_branch_tmpl_no_tp(tmpl mem.TypeId, tm MapperId, tp mem.TypeId) bool {
	if tmpl == mem.nil_type_id {
		return false
	}
	if c.type_could_reference_any_tp(tmpl, &tp, 1, 0) {
		return false
	}
	if tm == nil_mapper_id {
		return true
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return false
	}
	for i in 0 .. n {
		if c.type_could_reference_any_tp(tbuf[i], &tp, 1, 0) {
			return false
		}
	}
	return true
}

fn (c &Checker) cond_branch_safe_for_shared_dts_budget(d &TypeData, is_true bool, depth int, mut budget &int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id || !c.type_safe_for_shared_dts_budget(tmpl, depth, mut budget) {
		return false
	}
	if tm == nil_mapper_id {
		return true
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return false
	}
	for i in 0 .. n {
		if !c.type_safe_for_shared_dts_budget(tbuf[i], depth, mut budget) {
			return false
		}
	}
	return true
}

fn (mut c Checker) cond_branch_matches_worker_for_shared_dts_budget(d &TypeData, is_true bool, depth int, mut budget &int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id || !c.type_matches_worker_for_shared_dts_budget(tmpl, depth, mut budget) {
		return false
	}
	if tm == nil_mapper_id {
		return true
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return false
	}
	for i in 0 .. n {
		if !c.type_matches_worker_for_shared_dts_budget(tbuf[i], depth, mut budget) {
			return false
		}
	}
	return true
}

fn (c &Checker) cond_branch_has_unbound_tp_vis(d &TypeData, is_true bool, bound_tps []mem.TypeId, bound_mask u64, depth int, mut vis TpVisitSet) bool {
	return c.cond_branch_has_unbound_tp_vis_hop(d, is_true, bound_tps, bound_mask, depth,
		0, mut vis)
}

fn (c &Checker) cond_branch_has_unbound_tp_vis_hop(d &TypeData, is_true bool, bound_tps []mem.TypeId, bound_mask u64, depth int, hop int, mut vis TpVisitSet) bool {
	raw := c.store.cond_branch_raw(d, is_true)
	if raw != mem.nil_type_id {
		return c.type_has_unbound_tp_vis(raw, bound_tps, bound_mask, depth, mut vis)
	}
	if hop >= 8 || d.kind != .conditional || d.scalar0 == 0 || d.scalar1 == 0 {
		return true
	}
	parent_d := c.store.get(mem.TypeId(d.scalar0))
	if unsafe { voidptr(parent_d) == voidptr(d) } || parent_d.kind != .conditional {
		return true
	}
	tm := MapperId(d.scalar1)
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		mut t_vis := TpVisitSet{}
		if c.type_has_unbound_tp_vis(tbuf[i], bound_tps, bound_mask, depth, mut t_vis) {
			return true
		}
	}
	mut srcs := [16]mem.TypeId{}
	mut src_n := 0
	if extract_mapper_sources(c.store, tm, unsafe { &srcs[0] }, mut &src_n, 0) && src_n > 0
		&& bound_tps.len + src_n <= 32 {
		mut comb := [32]mem.TypeId{}
		mut comb_mask := bound_mask
		for i, bt in bound_tps {
			comb[i] = bt
		}
		for i in 0 .. src_n {
			st_tp := srcs[i]
			comb[bound_tps.len + i] = st_tp
			comb_mask |= u64(1) << (u32(st_tp) & 63)
		}
		mut m_vis := TpVisitSet{}
		return c.cond_branch_has_unbound_tp_vis_hop(parent_d, is_true,
			ptr_view(unsafe { &comb[0] }, bound_tps.len + src_n), comb_mask, depth, hop + 1,
			mut m_vis)
	}
	return c.cond_branch_has_unbound_tp_vis_hop(parent_d, is_true, bound_tps, bound_mask,
		depth, hop + 1, mut vis)
}

fn (c &Checker) cond_branch_references_any_tp(d &TypeData, is_true bool, tps &mem.TypeId, n_tps int, depth int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return true
	}
	if tm == nil_mapper_id {
		return c.type_references_any_tp(tmpl, tps, n_tps, depth)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.type_references_any_tp(c.store.map_type_param(tm, tmpl), tps, n_tps, depth)
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		if c.type_references_any_tp(tbuf[i], tps, n_tps, depth) {
			return true
		}
	}
	if n_tps <= 16 && c.mapper_is_pure_structural(tm, 0) {
		mut rem := [16]mem.TypeId{}
		mut rem_n := 0
		for i in 0 .. n_tps {
			tp := unsafe { tps[i] }
			if c.store.map_type_param(tm, tp) == tp {
				rem[rem_n] = tp
				rem_n++
			}
		}
		if rem_n == 0 {
			return false
		}
		return c.type_references_any_tp(tmpl, unsafe { &rem[0] }, rem_n, depth)
	}
	return c.type_references_any_tp(tmpl, tps, n_tps, depth)
}

fn (c &Checker) cond_branch_contains_variance_marker(d &TypeData, is_true bool, depth int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return true
	}
	if c.type_contains_variance_marker(tmpl, depth) {
		return true
	}
	if tm == nil_mapper_id {
		return false
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		if c.type_contains_variance_marker(tbuf[i], depth) {
			return true
		}
	}
	return false
}

fn (c &Checker) cond_branch_could_reference_any_tp(d &TypeData, is_true bool, tps &mem.TypeId, n_tps int, depth int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return true
	}
	if tm == nil_mapper_id {
		return c.type_could_reference_any_tp(tmpl, tps, n_tps, depth)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.type_could_reference_any_tp(c.store.map_type_param(tm, tmpl), tps, n_tps,
			depth)
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		if c.type_could_reference_any_tp(tbuf[i], tps, n_tps, depth) {
			return true
		}
	}
	if n_tps <= 16 && c.mapper_is_pure_structural(tm, 0) {
		mut rem := [16]mem.TypeId{}
		mut rem_n := 0
		for i in 0 .. n_tps {
			tp := unsafe { tps[i] }
			if c.store.map_type_param(tm, tp) == tp {
				rem[rem_n] = tp
				rem_n++
			}
		}
		if rem_n == 0 {
			return false
		}
		return c.type_could_reference_any_tp(tmpl, unsafe { &rem[0] }, rem_n, depth)
	}
	return c.type_could_reference_any_tp(tmpl, tps, n_tps, depth)
}

fn (c &Checker) cond_branch_tp_mask_excl(d &TypeData, is_true bool, excl &mem.TypeId, excl_n int, depth int, ring &UnionCallRing) (u64, bool) {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return ~u64(0), false
	}
	mut m, mut e := c.compute_type_tp_mask_excl(tmpl, excl, excl_n, depth, ring)
	if tm == nil_mapper_id {
		return m, e
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return ~u64(0), false
	}
	for i in 0 .. n {
		mt, et := c.compute_type_tp_mask_excl(tbuf[i], excl, excl_n, depth, ring)
		m |= mt
		e = e && et
	}
	return m, e
}

fn (c &Checker) cond_branch_tp_mask_ring(d &TypeData, is_true bool, depth int, ring &UnionCallRing) (u64, bool) {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return ~u64(0), false
	}
	mut m, mut e := c.compute_type_tp_mask_ring(tmpl, depth, ring)
	if tm == nil_mapper_id {
		return m, e
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return ~u64(0), false
	}
	for i in 0 .. n {
		mt, et := c.compute_type_tp_mask_ring(tbuf[i], depth, ring)
		m |= mt
		e = e && et
	}
	return m, e
}

fn (c &Checker) cond_branch_could_reference_tp_mask(d &TypeData, is_true bool, mask u64, depth int) bool {
	return c.cond_branch_could_reference_tp_mask_excl_hop(d, is_true, mask,
		unsafe { &mem.TypeId(nil) }, 0, depth, 0)
}

fn (c &Checker) cond_branch_could_reference_tp_mask_excl(d &TypeData, is_true bool, mask u64, excl &mem.TypeId, excl_n int, depth int) bool {
	return c.cond_branch_could_reference_tp_mask_excl_hop(d, is_true, mask, excl, excl_n,
		depth, 0)
}

fn (c &Checker) cond_branch_could_reference_tp_mask_excl_hop(d &TypeData, is_true bool, mask u64, excl &mem.TypeId, excl_n int, depth int, hop int) bool {
	raw := c.store.cond_branch_raw(d, is_true)
	if raw != mem.nil_type_id {
		if excl_n == 0 {
			return c.type_could_reference_tp_mask(raw, mask, depth)
		}
		return c.type_could_reference_tp_mask_excl(raw, mask, excl, excl_n, depth)
	}
	if hop >= 8 || d.kind != .conditional || d.scalar0 == 0 || d.scalar1 == 0 {
		return true
	}
	parent_d := c.store.get(mem.TypeId(d.scalar0))
	if unsafe { voidptr(parent_d) == voidptr(d) } || parent_d.kind != .conditional {
		return true
	}
	tm := MapperId(d.scalar1)
	parent_raw := c.store.cond_branch_raw(parent_d, is_true)
	if hop == 0 && excl_n == 0 && parent_raw != mem.nil_type_id
		&& c.store.kind(parent_raw) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.type_could_reference_tp_mask(c.store.map_type_param(tm, parent_raw), mask,
			depth)
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		hit := if excl_n == 0 {
			c.type_could_reference_tp_mask(tbuf[i], mask, depth)
		} else {
			c.type_could_reference_tp_mask_excl(tbuf[i], mask, excl, excl_n, depth)
		}
		if hit {
			return true
		}
	}
	mut srcs := [16]mem.TypeId{}
	mut src_n := 0
	if extract_mapper_sources(c.store, tm, unsafe { &srcs[0] }, mut &src_n, 0) && src_n > 0
		&& excl_n + src_n <= 32 {
		mut comb := [32]mem.TypeId{}
		mut comb_n := 0
		for i in 0 .. excl_n {
			comb[comb_n] = unsafe { excl[i] }
			comb_n++
		}
		for i in 0 .. src_n {
			if (mask & (u64(1) << (u32(srcs[i]) & 63))) != 0 {
				comb[comb_n] = srcs[i]
				comb_n++
			}
		}
		if comb_n > excl_n {
			return c.cond_branch_could_reference_tp_mask_excl_hop(parent_d, is_true, mask,
				unsafe { &comb[0] }, comb_n, depth, hop + 1)
		}
	}
	return c.cond_branch_could_reference_tp_mask_excl_hop(parent_d, is_true, mask, excl,
		excl_n, depth, hop + 1)
}

fn (c &Checker) cond_branch_has_no_free_vars_except(d &TypeData, is_true bool, bound &mem.TypeId, bound_n int, depth int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return false
	}
	if tm == nil_mapper_id {
		return c.type_has_no_free_vars_except(tmpl, bound, bound_n, depth)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.type_has_no_free_vars_except(c.store.map_type_param(tm, tmpl), bound,
			bound_n, depth)
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return false
	}
	for i in 0 .. n {
		if !c.type_has_no_free_vars_except(tbuf[i], bound, bound_n, depth) {
			return false
		}
	}
	mut srcs := [16]mem.TypeId{}
	mut src_n := 0
	if extract_mapper_sources(c.store, tm, unsafe { &srcs[0] }, mut &src_n, 0) && src_n > 0
		&& bound_n + src_n <= 32 {
		mut comb := [32]mem.TypeId{}
		for i in 0 .. bound_n {
			comb[i] = unsafe { bound[i] }
		}
		for i in 0 .. src_n {
			comb[bound_n + i] = srcs[i]
		}
		return c.type_has_no_free_vars_except(tmpl, unsafe { &comb[0] }, bound_n + src_n,
			depth)
	}
	return c.type_has_no_free_vars_except(tmpl, bound, bound_n, depth)
}

fn (c &Checker) cond_branch_has_actual_tp_vis(d &TypeData, is_true bool, depth int, mut vis TpVisitSet) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return true
	}
	if tm == nil_mapper_id {
		return c.type_has_actual_tp_vis(tmpl, depth, mut vis)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.type_has_actual_tp_vis(c.store.map_type_param(tm, tmpl), depth, mut vis)
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		mut t_vis := TpVisitSet{}
		if c.type_has_actual_tp_vis(tbuf[i], depth, mut t_vis) {
			return true
		}
	}
	mut srcs := [16]mem.TypeId{}
	mut src_n := 0
	if extract_mapper_sources(c.store, tm, unsafe { &srcs[0] }, mut &src_n, 0) && src_n > 0 {
		mut src_mask := u64(0)
		for i in 0 .. src_n {
			src_mask |= u64(1) << (u32(srcs[i]) & 63)
		}
		mut m_vis := TpVisitSet{}
		return c.type_has_actual_tp_vis_excl(tmpl, unsafe { &srcs[0] }, src_n, src_mask,
			depth, mut m_vis)
	}
	return c.type_has_actual_tp_vis(tmpl, depth, mut vis)
}

struct TpVisitSet {
mut:
	ids [32]u32
	len int
}

@[direct_array_access; inline]
fn (mut v TpVisitSet) seen(id u32) bool {
	n := v.len
	for i in 0 .. n {
		if v.ids[i] == id {
			return true
		}
	}
	if n < 32 {
		v.ids[n] = id
		v.len = n + 1
	}
	return false
}

fn (mut c Checker) type_has_unbound_tp_depth(ty mem.TypeId, bound_tps []mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 14 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return false
	}
	if d.kind == .type_parameter {
		if (d.extra_u8 & 1) != 0 {
			return false
		}
		for bt in bound_tps {
			if bt == ty {
				return false
			}
		}
		return true
	}
	if d.kind == .indexed_access || d.kind == .substitution {
		return c.type_has_unbound_tp_depth(d.type0, bound_tps, depth + 1)
			|| c.type_has_unbound_tp_depth(d.type1, bound_tps, depth + 1)
	}
	if d.kind == .index || d.kind == .string_mapping || d.kind == .mapped {
		next_ty := if d.kind == .mapped { d.type1 } else { d.type0 }
		return c.type_has_unbound_tp_depth(next_ty, bound_tps, depth + 1)
	}
	if d.kind == .object && (d.object_flags & of_single_signature_type) != 0 {
		if (c.store.get_sig(mem.SignatureId(d.scalar0)).sig_bits & sig_bit_no_free_tv) != 0 {
			return false
		}
		return c.sig_contains_free_tp_bound(mem.SignatureId(d.scalar0), bound_tps, depth)
	}
	if d.kind == .object && (d.object_flags & of_anonymous) == 0 {
		return false
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference
		|| d.kind == .template_literal {
		if d.scalar1 == 0 {
			return false
		}
		if d.scalar1 == 1 {
			return c.type_has_unbound_tp_depth(c.store.type_list_at(d.scalar0), bound_tps,
				depth + 1)
		}
	}
	return c.type_has_unbound_tp_dag_enter(ty, bound_tps, depth)
}

@[noinline]
fn (mut c Checker) type_has_unbound_tp_dag_enter(ty mem.TypeId, bound_tps []mem.TypeId, depth int) bool {
	mut bound_mask := u64(0)
	for bt in bound_tps {
		bound_mask |= u64(1) << (u32(bt) & 63)
	}
	mut vis := TpVisitSet{}
	return c.type_has_unbound_tp_vis(ty, bound_tps, bound_mask, depth, mut vis)
}

fn (mut c Checker) type_has_unbound_tp_vis(ty mem.TypeId, bound_tps []mem.TypeId, bound_mask u64, depth int, mut vis TpVisitSet) bool {
	if ty == mem.nil_type_id || depth > 14 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return false
	}
	if d.kind == .type_parameter {
		if (d.extra_u8 & 1) != 0 {
			return false
		}
		if (bound_mask & (u64(1) << (u32(ty) & 63))) != 0 {
			for bt in bound_tps {
				if bt == ty {
					return false
				}
			}
		}
		return true
	}
	if depth > 0 && vis.seen(u32(ty)) {
		return false
	}
	if d.kind == .indexed_access || d.kind == .substitution {
		return c.type_has_unbound_tp_vis(d.type0, bound_tps, bound_mask, depth + 1, mut vis)
			|| c.type_has_unbound_tp_vis(d.type1, bound_tps, bound_mask, depth + 1, mut vis)
	}
	if d.kind == .index || d.kind == .string_mapping {
		return c.type_has_unbound_tp_vis(d.type0, bound_tps, bound_mask, depth + 1, mut vis)
	}
	if d.kind == .conditional {
		return c.type_has_unbound_tp_vis(d.type0, bound_tps, bound_mask, depth + 1, mut vis)
			|| c.type_has_unbound_tp_vis(d.type1, bound_tps, bound_mask, depth + 1, mut vis)
			|| c.cond_branch_has_unbound_tp_vis(d, true, bound_tps, bound_mask, depth + 1, mut vis)
			|| c.cond_branch_has_unbound_tp_vis(d, false, bound_tps, bound_mask, depth + 1, mut vis)
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference
		|| d.kind == .template_literal {
		ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
		if !isnil(ptr) {
			for i in 0 .. int(d.scalar1) {
				if c.type_has_unbound_tp_vis(unsafe { ptr[i] }, bound_tps, bound_mask,
					depth + 1, mut vis) {
					return true
				}
			}
			return false
		}
		for i in 0 .. d.scalar1 {
			if c.type_has_unbound_tp_vis(c.store.type_list_at(d.scalar0 + i), bound_tps,
				bound_mask, depth + 1, mut vis) {
				return true
			}
		}
		return false
	}
	if d.kind == .tuple {
		t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
		if !isnil(t_ptr) {
			for i in 0 .. int(d.scalar1) {
				if c.type_has_unbound_tp_vis(unsafe { t_ptr[i].element_type }, bound_tps,
					bound_mask, depth + 1, mut vis) {
					return true
				}
			}
			return false
		}
		for i in 0 .. d.scalar1 {
			if c.type_has_unbound_tp_vis(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				bound_tps, bound_mask, depth + 1, mut vis) {
				return true
			}
		}
		return false
	}
	if d.kind == .mapped {
		return c.type_has_unbound_tp_vis(d.type1, bound_tps, bound_mask, depth + 1, mut vis)
	}
	if d.kind == .object && (d.object_flags & of_single_signature_type) != 0 {
		if (c.store.get_sig(mem.SignatureId(d.scalar0)).sig_bits & sig_bit_no_free_tv) != 0 {
			return false
		}
		return c.sig_contains_free_tp_bound(mem.SignatureId(d.scalar0), bound_tps, depth + 1)
	}
	if d.kind == .object && (d.object_flags & of_anonymous) != 0 {
		if rm := c.store.get_members(ty) {
			if rm.props_len > 0 && rm.props_len <= 16 && rm.call_sigs_len == 0
				&& rm.ctor_sigs_len == 0 && rm.indices_len == 0 {
				for pi in 0 .. rm.props_len {
					if c.type_has_unbound_tp_vis(c.store.prop_at(rm.props_start + pi).prop_type,
						bound_tps, bound_mask, depth + 1, mut vis) {
						return true
					}
				}
			}
		}
	}
	return false
}

fn (mut c Checker) sig_contains_free_tp(sig_id mem.SignatureId, depth int) bool {
	return c.sig_contains_free_tp_bound(sig_id, empty_view[mem.TypeId](), depth)
}

fn (mut c Checker) sig_contains_free_tp_bound(sig_id mem.SignatureId, outer_bound_tps []mem.TypeId, depth int) bool {
	if sig_id == mem.nil_signature_id || depth > 14 {
		return false
	}
	s := c.store.get_sig(sig_id)
	if (s.sig_bits & sig_bit_no_free_tv) != 0 {
		return false
	}
	if s.type_params_len == 0 && !s.is_lazy_shell() && outer_bound_tps.len == 0 {
		if s.resolved_ret_type != mem.nil_type_id
			&& c.type_has_actual_tp_depth(s.resolved_ret_type, depth + 1) {
			return true
		}
		if s.has_type_predicate() {
			spred := c.store.sig_predicate(sig_id)
			if spred.target_type != mem.nil_type_id
				&& c.type_has_actual_tp_depth(spred.target_type, depth + 1) {
				return true
			}
		}
		if s.this_param_type != mem.nil_type_id
			&& c.type_has_actual_tp_depth(s.this_param_type, depth + 1) {
			return true
		}
		for i in 0 .. s.params_len {
			pt := c.store.sig_param_at(s.params_start + i).param_type
			if pt != mem.nil_type_id && c.type_has_actual_tp_depth(pt, depth + 1) {
				return true
			}
		}
		return false
	}
	total_b := outer_bound_tps.len + int(s.type_params_len)
	mut stack_b := [16]mem.TypeId{}
	mut heap_b := []mem.TypeId{}
	mut use_heap := false
	bound_tps := if s.type_params_len == 0 {
		outer_bound_tps
	} else if total_b <= 16 {
		mut bn := 0
		for bt in outer_bound_tps {
			stack_b[bn] = bt
			bn++
		}
		for ti in 0 .. s.type_params_len {
			stack_b[bn] = c.store.type_list_at(s.type_params_start + ti)
			bn++
		}
		ptr_view(unsafe { &stack_b[0] }, bn)
	} else {
		use_heap = true
		heap_b = []mem.TypeId{cap: total_b}
		for bt in outer_bound_tps {
			heap_b << bt
		}
		for ti in 0 .. s.type_params_len {
			heap_b << c.store.type_list_at(s.type_params_start + ti)
		}
		heap_b
	}
	mut res := false
	sret := c.get_sig_ret_type(sig_id)
	if sret != mem.nil_type_id && c.type_has_unbound_tp_depth(sret, bound_tps, depth + 1) {
		res = true
	}
	if !res && s.has_type_predicate() {
		spred := c.get_sig_predicate(sig_id)
		if spred.target_type != mem.nil_type_id
			&& c.type_has_unbound_tp_depth(spred.target_type, bound_tps, depth + 1) {
			res = true
		}
	}
	if !res {
		sthis := c.get_sig_this_type(sig_id)
		if sthis != mem.nil_type_id && c.type_has_unbound_tp_depth(sthis, bound_tps, depth + 1) {
			res = true
		}
	}
	if !res {
		for i in 0 .. s.params_len {
			pt := c.get_sig_param_type_raw(sig_id, i)
			if pt != mem.nil_type_id && c.type_has_unbound_tp_depth(pt, bound_tps, depth + 1) {
				res = true
				break
			}
		}
	}
	if use_heap {
		unsafe {
			heap_b.free()
		}
	}
	return res
}

fn (mut c Checker) type_contains_outer_type_parameter(ty mem.TypeId) bool {
	mut hit_cap := false
	return c.type_contains_outer_tp_depth(ty, 0, mut hit_cap)
}

fn (mut c Checker) type_contains_outer_tp_depth(ty mem.TypeId, depth int, mut hit_cap &bool) bool {
	if ty == mem.nil_type_id {
		return false
	}
	if depth > 16 {
		unsafe {
			*hit_cap = true
		}
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if cached := c.outer_tp_cache.get(u64(ty)) {
		return cached != 0
	}
	mut local_hit_cap := false
	mut res := false
	if d.kind == .type_parameter {
		res = (d.extra_u8 & 1) == 0
	} else if (d.flags & (tf_indexed_access | tf_conditional | tf_substitution | tf_index)) != 0 {
		res = true
	} else if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference {
		for i in 0 .. d.scalar1 {
			if c.type_contains_outer_tp_depth(c.store.type_list_at(d.scalar0 + i), depth + 1,
				mut &local_hit_cap) {
				res = true
				break
			}
		}
	} else if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if c.type_contains_outer_tp_depth(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				depth + 1, mut &local_hit_cap) {
				res = true
				break
			}
		}
	} else if d.kind == .template_literal {
		for i in 0 .. d.scalar1 {
			if c.type_contains_outer_tp_depth(c.store.type_list_at(d.scalar0 + i), depth + 1,
				mut &local_hit_cap) {
				res = true
				break
			}
		}
	} else if d.kind == .string_mapping {
		res = c.type_contains_outer_tp_depth(d.type0, depth + 1, mut &local_hit_cap)
	} else if d.kind == .mapped {
		ex := c.store.type_extra_of(d)
		res = c.type_contains_outer_tp_depth(ex.type2, depth + 1, mut &local_hit_cap)
			|| c.type_contains_outer_tp_depth(d.type1, depth + 1, mut &local_hit_cap)
			|| (ex.type3 != mem.nil_type_id
				&& c.type_contains_outer_tp_depth(ex.type3, depth + 1, mut &local_hit_cap))
	} else if d.kind == .object && (d.object_flags & of_single_signature_type) != 0 {
		res = c.sig_contains_free_tp(mem.SignatureId(d.scalar0), depth)
	} else if d.kind == .object && (d.object_flags & of_anonymous) != 0 {
		mut rm := &ResolvedMembers(unsafe { nil })
		if existing := c.store.get_members(ty) {
			rm = existing
		} else if !c.resolving_members.contains(u64(ty)) && c.resolving_members.count() < 16 {
			rm = c.resolve_structured_type_members(ty)
		} else {
			local_hit_cap = true
		}
		if !isnil(rm) {
			if rm.props_len > 0 && rm.props_len <= 16 && rm.call_sigs_len == 0
				&& rm.ctor_sigs_len == 0 && rm.indices_len == 0 {
				for pi in 0 .. rm.props_len {
					if c.type_contains_outer_tp_depth(c.store.prop_at(rm.props_start + pi).prop_type,
						depth + 1, mut &local_hit_cap) {
						res = true
						break
					}
				}
			} else if rm.call_sigs_len > 0 && rm.call_sigs_len <= 4 {
				for ci in 0 .. rm.call_sigs_len {
					if c.sig_contains_free_tp(c.store.sig_list_at(rm.call_sigs_start + ci),
						depth) {
						res = true
						break
					}
				}
			}
		}
	}
	if res || !local_hit_cap {
		c.outer_tp_cache.set(u64(ty), if res { u8(1) } else { u8(0) })
	} else {
		unsafe {
			*hit_cap = true
		}
	}
	return res
}

fn concrete_scalar_domain(f TypeFlags) u8 {
	if (f & (tf_string | tf_string_literal)) != 0 {
		return 1
	}
	if (f & (tf_number | tf_number_literal)) != 0 {
		return 2
	}
	if (f & (tf_big_int | tf_big_int_literal)) != 0 {
		return 3
	}
	if (f & (tf_boolean | tf_boolean_literal)) != 0 {
		return 4
	}
	if (f & (tf_es_symbol | tf_unique_es_symbol)) != 0 {
		return 5
	}
	if (f & tf_null) != 0 {
		return 6
	}
	if (f & tf_undefined) != 0 {
		return 7
	}
	if (f & tf_void) != 0 {
		return 8
	}
	return 0
}

// concrete_prop_types_incompatible returns true only when src is definitely NOT
// assignable to tgt for any instantiation of outer type parameters.
fn (mut c Checker) concrete_prop_types_incompatible(src mem.TypeId, tgt mem.TypeId, depth int) bool {
	if src == mem.nil_type_id || tgt == mem.nil_type_id || src == tgt || depth > 4 {
		return false
	}
	sf := c.store.flags(src)
	tf := c.store.flags(tgt)
	if (sf & (tf_any | tf_never | tf_type_parameter | tf_conditional | tf_indexed_access | tf_substitution | tf_enum_literal | tf_enum)) != 0
		|| (tf & (tf_any | tf_unknown | tf_type_parameter | tf_conditional | tf_indexed_access | tf_substitution | tf_enum_literal | tf_enum)) != 0 {
		return false
	}
	if (sf & tf_union) != 0 {
		sd := c.store.get(src)
		if sd.scalar1 == 0 || sd.scalar1 > 16 {
			return false
		}
		for i in 0 .. sd.scalar1 {
			if c.concrete_prop_types_incompatible(c.store.type_list_at(sd.scalar0 + i),
				tgt, depth + 1) {
				return true
			}
		}
		return false
	}
	if (tf & tf_union) != 0 {
		td := c.store.get(tgt)
		if td.scalar1 == 0 || td.scalar1 > 16 {
			return false
		}
		for i in 0 .. td.scalar1 {
			if !c.concrete_prop_types_incompatible(src, c.store.type_list_at(td.scalar0 + i),
				depth + 1) {
				return false
			}
		}
		return true
	}
	unit_mask := tf_string_literal | tf_number_literal | tf_big_int_literal | tf_boolean_literal | tf_unique_es_symbol
	prim_mask := tf_string | tf_number | tf_big_int | tf_boolean | tf_es_symbol | tf_null | tf_undefined | tf_void
	if (tf & tf_never) != 0 {
		if !c.strict_null_checks() && (sf & (tf_null | tf_undefined)) != 0 {
			return false
		}
		return (sf & (unit_mask | prim_mask)) != 0
	}
	if (sf & (unit_mask | prim_mask)) == 0 || (tf & (unit_mask | prim_mask)) == 0 {
		return false
	}
	if !c.strict_null_checks() && (sf & (tf_null | tf_undefined)) != 0 {
		return false
	}
	if (sf & unit_mask) != 0 && (tf & unit_mask) != 0 {
		return c.store.get_regular_type_of_literal_type(src) != c.store.get_regular_type_of_literal_type(tgt)
	}
	s_dom := concrete_scalar_domain(sf)
	t_dom := concrete_scalar_domain(tf)
	if s_dom == 0 || t_dom == 0 {
		return false
	}
	if s_dom == t_dom {
		return (sf & unit_mask) == 0 && (tf & unit_mask) != 0
	}
	if (sf & tf_undefined) != 0 && (tf & tf_void) != 0 {
		return false
	}
	if (sf & tf_void) != 0 && (tf & tf_undefined) != 0 {
		return c.strict_null_checks()
	}
	return true
}

fn (mut c Checker) cond_obj_definitely_false_single(cm &ResolvedMembers, target mem.TypeId) bool {
	if target == mem.nil_type_id || cm.props_len == 0 || cm.props_len > 32 {
		return false
	}
	td := c.store.get(target)
	if td.kind != .object || (td.flags & (tf_any | tf_unknown | tf_type_parameter)) != 0
		|| (td.object_flags & (of_alias_target | of_single_signature_type)) != 0 {
		return false
	}
	mut tm := &ResolvedMembers(unsafe { nil })
	if existing := c.store.get_members(target) {
		tm = existing
	} else if (td.object_flags & of_anonymous) != 0 && !c.resolving_members.contains(u64(target))
		&& c.resolving_members.count() < 16 {
		tm = c.resolve_structured_type_members(target)
	}
	if isnil(tm) || tm.props_len == 0 || tm.props_len > 16 {
		return false
	}
	for ei in 0 .. tm.props_len {
		ep := c.store.prop_at(tm.props_start + ei)
		if ep.is_optional() || ep.prop_type == mem.nil_type_id {
			continue
		}
		for ci in 0 .. cm.props_len {
			cp := c.store.prop_at(cm.props_start + ci)
			if cp.name_atom != ep.name_atom {
				continue
			}
			if c.concrete_prop_types_incompatible(cp.prop_type, ep.prop_type, 0) {
				return true
			}
			break
		}
	}
	return false
}

// cond_check_definitely_false returns true when an object check_t (which may
// still hold free type parameters in other properties) has a concrete required
// property that is incompatible with extends_t under every instantiation.
fn (mut c Checker) cond_check_definitely_false(check_t mem.TypeId, extends_t mem.TypeId) bool {
	if c.in_variance_probe || check_t == mem.nil_type_id || extends_t == mem.nil_type_id {
		return false
	}
	cd := c.store.get(check_t)
	if cd.kind != .object || (cd.flags & tf_object) == 0
		|| (cd.flags & (tf_any | tf_never | tf_type_parameter)) != 0
		|| (cd.object_flags & (of_alias_target | of_single_signature_type)) != 0 {
		return false
	}
	if c.object_could_contain_type_vars(extends_t) {
		return false
	}
	cm := c.store.get_members(check_t) or { return false }
	if cm.props_len == 0 || cm.props_len > 32 {
		return false
	}
	ed := c.store.get(extends_t)
	if (ed.flags & tf_union) != 0 {
		if ed.scalar1 == 0 || ed.scalar1 > 16 {
			return false
		}
		for i in 0 .. ed.scalar1 {
			if !c.cond_obj_definitely_false_single(cm, c.store.type_list_at(ed.scalar0 + i)) {
				return false
			}
		}
		return true
	}
	return c.cond_obj_definitely_false_single(cm, extends_t)
}

fn (mut c Checker) get_simplified_conditional_type(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind != .conditional {
		return ty
	}
	ck := d.type0
	ext := d.type1
	if !c.type_contains_type_parameter(ck)
		|| (!c.type_has_actual_type_parameter(ck)
			&& c.store.kind(ck) !in [.type_parameter, .indexed_access, .conditional,
				.substitution]) {
		tt := c.cond_true_type(ty)
		ft := c.cond_false_type(ty)
		if tt == mem.nil_type_id || ft == mem.nil_type_id {
			return ty
		}
		return c.evaluate_conditional_type(ck, ext, tt, ft)
	}
	if c.cond_check_definitely_false(ck, ext) {
		ft := c.cond_false_type(ty)
		if ft != mem.nil_type_id {
			return ft
		}
	}
	if !c.type_contains_outer_type_parameter(ext)
		&& c.is_single_call_sig_object(ck)
		&& c.is_single_call_sig_object(ext)
		&& c.object_could_contain_type_vars(ext) {
		tt := c.cond_true_type(ty)
		if tt != mem.nil_type_id {
			if ev := c.try_evaluate_structural_infer_conditional(ck, ext, tt) {
				return ev
			}
		}
	}
	return ty
}

@[inline]
fn (c &Checker) is_single_call_sig_object(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if d.kind != .object {
		return false
	}
	if (d.object_flags & of_single_signature_type) != 0 {
		return true
	}
	mid := c.store.get_members_id(ty)
	if mid != 0 {
		rm := c.store.members.get(mid)
		return rm.call_sigs_len == 1 && rm.props_len == 0 && rm.ctor_sigs_len == 0
			&& rm.indices_len == 0
	}
	return false
}

fn (c &Checker) type_references_any_tp(ty mem.TypeId, tps &mem.TypeId, n int, depth int) bool {
	if ty == mem.nil_type_id || depth > 8 || n <= 0 {
		return false
	}
	if (c.store.get_tp_var_bits(ty) & 12) == 4 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if d.kind == .type_parameter {
		for i in 0 .. n {
			if unsafe { tps[i] } == ty {
				return true
			}
		}
		return false
	}
	match d.kind {
		.type_reference {
			for i in 0 .. d.scalar1 {
				if c.type_references_any_tp(c.store.type_list_at(d.scalar0 + i), tps, n,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.union, .intersection, .template_literal {
			for i in 0 .. d.scalar1 {
				if c.type_references_any_tp(c.store.type_list_at(d.scalar0 + i), tps, n,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				if c.type_references_any_tp(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					tps, n, depth + 1) {
					return true
				}
			}
			return false
		}
		.conditional {
			return c.type_references_any_tp(d.type0, tps, n, depth + 1)
				|| c.type_references_any_tp(d.type1, tps, n, depth + 1)
				|| c.cond_branch_references_any_tp(d, true, tps, n, depth + 1)
				|| c.cond_branch_references_any_tp(d, false, tps, n, depth + 1)
		}
		.indexed_access, .substitution {
			return c.type_references_any_tp(d.type0, tps, n, depth + 1)
				|| c.type_references_any_tp(d.type1, tps, n, depth + 1)
		}
		.index, .string_mapping {
			return c.type_references_any_tp(d.type0, tps, n, depth + 1)
		}
		.object, .interface {
			if (d.object_flags & of_single_signature_type) != 0 {
				sid := mem.SignatureId(d.scalar0)
				if sid != mem.nil_signature_id {
					sig := c.store.get_sig(sid)
					for pi in 0 .. sig.params_len {
						if c.type_references_any_tp(c.store.sig_param_at(sig.params_start + pi).param_type,
							tps, n, depth + 1) {
							return true
						}
					}
					if c.type_references_any_tp(sig.resolved_ret_type, tps, n, depth + 1) {
						return true
					}
				}
				return false
			}
			return true
		}
		else {
			return true
		}
	}
}

@[inline]
fn tp_in_slice(tps &mem.TypeId, n int, tp mem.TypeId) bool {
	for i in 0 .. n {
		if unsafe { tps[i] } == tp {
			return true
		}
	}
	return false
}

fn extract_mapper_sources(st &TypeStore, m MapperId, out_tps &mem.TypeId, mut out_len &int, depth int) bool {
	if m == nil_mapper_id {
		return true
	}
	if depth > 3 {
		return false
	}
	md := st.mappers.get(u32(m))
	if md.kind() == .simple {
		src := md.source()
		if !tp_in_slice(out_tps, *out_len, src) {
			if *out_len >= 16 {
				return false
			}
			unsafe {
				arr := &mem.TypeId(voidptr(out_tps))
				arr[*out_len] = src
				*out_len = *out_len + 1
			}
		}
		return true
	}
	if md.kind() == .array {
		ln := md.list_len()
		st_i := md.list_start()
		for i in 0 .. ln {
			src := st.mapper_pairs.get(st_i + i).source
			if !tp_in_slice(out_tps, *out_len, src) {
				if *out_len >= 16 {
					return false
				}
				unsafe {
					arr := &mem.TypeId(voidptr(out_tps))
					arr[*out_len] = src
					*out_len = *out_len + 1
				}
			}
		}
		return true
	}
	if md.kind() == .merged {
		return extract_mapper_sources(st, md.mapper1(), out_tps, mut out_len, depth + 1)
			&& extract_mapper_sources(st, md.mapper2(), out_tps, mut out_len, depth + 1)
	}
	return false
}

fn (c &Checker) mapper_targets_could_reference_any_tp(m MapperId, tps &mem.TypeId, n int, depth int) bool {
	if m == nil_mapper_id {
		return false
	}
	if depth > 3 {
		return true
	}
	md := c.store.mappers.get(u32(m))
	if md.kind() == .simple {
		return c.type_could_reference_any_tp(md.target(), tps, n, depth + 1)
	}
	if md.kind() == .array {
		ln := md.list_len()
		st_i := md.list_start()
		for i in 0 .. ln {
			if c.type_could_reference_any_tp(c.store.mapper_pairs.get(st_i + i).target,
				tps, n, depth + 1) {
				return true
			}
		}
		return false
	}
	if md.kind() == .merged {
		return c.mapper_targets_could_reference_any_tp(md.mapper1(), tps, n, depth + 1)
			|| c.mapper_targets_could_reference_any_tp(md.mapper2(), tps, n, depth + 1)
	}
	return true
}

fn (c &Checker) type_contains_variance_marker(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || c.var_marker_sub == mem.nil_type_id || depth > 4 {
		return false
	}
	if ty == c.var_marker_sub || ty == c.var_marker_super || ty == c.var_marker_other {
		return true
	}
	d := c.store.get(ty)
	if (d.flags & (tf_primitive | tf_literal | tf_intrinsic | tf_unique_es_symbol)) != 0 {
		return false
	}
	match d.kind {
		.union, .intersection {
			for i in 0 .. d.scalar1 {
				if c.type_contains_variance_marker(c.store.type_list_at(d.scalar0 + i),
					depth + 1) {
					return true
				}
			}
			return false
		}
		.type_reference {
			for i in 0 .. d.scalar1 {
				if c.type_contains_variance_marker(c.store.type_list_at(d.scalar0 + i),
					depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				if c.type_contains_variance_marker(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.index, .string_mapping {
			return c.type_contains_variance_marker(d.type0, depth + 1)
		}
		.indexed_access, .substitution {
			return c.type_contains_variance_marker(d.type0, depth + 1)
				|| c.type_contains_variance_marker(d.type1, depth + 1)
		}
		.conditional {
			return c.type_contains_variance_marker(d.type0, depth + 1)
				|| c.type_contains_variance_marker(d.type1, depth + 1)
				|| c.cond_branch_contains_variance_marker(d, true, depth + 1)
				|| c.cond_branch_contains_variance_marker(d, false, depth + 1)
		}
		.mapped {
			ex := c.store.type_extra_of(d)
			if c.type_contains_variance_marker(ex.type2, depth + 1)
				|| c.type_contains_variance_marker(d.type1, depth + 1)
				|| c.type_contains_variance_marker(ex.type3, depth + 1) {
				return true
			}
			return ex.alias_sym != 0
				&& c.type_contains_variance_marker(mem.TypeId(ex.alias_sym), depth + 1)
		}
		else {
			return false
		}
	}
}

fn (c &Checker) type_could_reference_any_tp(ty mem.TypeId, tps &mem.TypeId, n int, depth int) bool {
	if ty == mem.nil_type_id || n <= 0 {
		return false
	}
	if depth > 8 {
		return true
	}
	tv := c.store.get_tp_var_bits(ty)
	if (tv & 3) == 1 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if d.kind == .type_parameter {
		return tp_in_slice(tps, n, ty)
	}
	match d.kind {
		.union, .intersection, .template_literal {
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.type_could_reference_any_tp(unsafe { ptr[i] }, tps, n, depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.type_could_reference_any_tp(c.store.type_list_at(d.scalar0 + i),
					tps, n, depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
			if !isnil(t_ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.type_could_reference_any_tp(unsafe { t_ptr[i].element_type }, tps, n,
						depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.type_could_reference_any_tp(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					tps, n, depth + 1) {
					return true
				}
			}
			return false
		}
		.type_reference {
			if d.type0 == mem.nil_type_id {
				return true
			}
			if (c.store.get_tp_var_bits(d.type0) & 3) != 1 {
				td0 := c.store.get(d.type0)
				if !c.interface_is_top_level(td0.symbol) {
					return true
				}
				is_top_iface := td0.kind == .interface && (td0.object_flags & of_anonymous) == 0
				is_top_alias := (td0.object_flags & of_alias_target) != 0
					&& td0.symbol != nil_global_symbol_id
				is_top_class := td0.kind == .object && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_class) != 0
				is_top_sym_alias := !is_top_alias && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_type_alias) != 0
				if !is_top_iface && !is_top_alias && !is_top_class && !is_top_sym_alias {
					return true
				}
			}
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.type_could_reference_any_tp(unsafe { ptr[i] }, tps, n, depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.type_could_reference_any_tp(c.store.type_list_at(d.scalar0 + i),
					tps, n, depth + 1) {
					return true
				}
			}
			return false
		}
		.index, .string_mapping {
			return c.type_could_reference_any_tp(d.type0, tps, n, depth + 1)
		}
		.indexed_access, .substitution {
			return c.type_could_reference_any_tp(d.type0, tps, n, depth + 1)
				|| c.type_could_reference_any_tp(d.type1, tps, n, depth + 1)
		}
		.conditional {
			return c.type_could_reference_any_tp(d.type0, tps, n, depth + 1)
				|| c.type_could_reference_any_tp(d.type1, tps, n, depth + 1)
				|| c.cond_branch_could_reference_any_tp(d, true, tps, n, depth + 1)
				|| c.cond_branch_could_reference_any_tp(d, false, tps, n, depth + 1)
		}
		.mapped {
			if tp_in_slice(tps, n, d.type0) {
				return true
			}
			ex := c.store.type_extra_of(d)
			if ex.alias_sym != 0 && c.type_could_reference_any_tp(mem.TypeId(ex.alias_sym), tps, n,
				depth + 1) {
				return true
			}
			return c.type_could_reference_any_tp(ex.type2, tps, n, depth + 1)
				|| c.type_could_reference_any_tp(d.type1, tps, n, depth + 1)
				|| c.type_could_reference_any_tp(ex.type3, tps, n, depth + 1)
		}
		.interface {
			return !((d.object_flags & of_anonymous) == 0 && c.interface_is_top_level(d.symbol))
		}
		.object {
			if (d.object_flags & of_single_signature_type) != 0 {
				return c.sig_could_reference_any_tp(mem.SignatureId(d.scalar0), tps, n,
					depth + 1)
			}
			if d.symbol != nil_global_symbol_id
				&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
				return false
			}
			if (d.object_flags & of_instantiated) != 0 && d.type0 != mem.nil_type_id
				&& d.scalar0 != 0 && c.store.get_members(ty) == none {
				m1 := MapperId(d.scalar0)
				if c.mapper_targets_could_reference_any_tp(m1, tps, n, depth + 1) {
					return true
				}
				m2 := MapperId(d.scalar1)
				if m2 != nil_mapper_id
					&& c.mapper_targets_could_reference_any_tp(m2, tps, n, depth + 1) {
					return true
				}
				if (c.store.get_tp_var_bits(d.type0) & 3) == 1 {
					return false
				}
				mut m_keys := [16]mem.TypeId{}
				mut m_klen := 0
				if !extract_mapper_sources(c.store, m1, unsafe { &m_keys[0] }, mut &m_klen,
					0) {
					return true
				}
				if m2 != nil_mapper_id
					&& !extract_mapper_sources(c.store, m2, unsafe { &m_keys[0] },
						mut &m_klen, 0) {
					return true
				}
				mut unshad := [16]mem.TypeId{}
				mut unshad_n := 0
				for i in 0 .. n {
					tp := unsafe { tps[i] }
					if !tp_in_slice(unsafe { &m_keys[0] }, m_klen, tp) {
						if unshad_n >= 16 {
							return true
						}
						unshad[unshad_n] = tp
						unshad_n++
					}
				}
				if unshad_n == 0 {
					return false
				}
				return c.type_could_reference_any_tp(d.type0, unsafe { &unshad[0] },
					unshad_n, depth + 1)
			}
			if rm := c.store.get_members(ty) {
				if rm.props_len <= 12 && rm.call_sigs_len <= 6 && rm.ctor_sigs_len <= 4
					&& rm.indices_len <= 4 {
					for pi in 0 .. rm.props_len {
						p := c.store.prop_at(rm.props_start + pi)
						if c.type_could_reference_any_tp(p.prop_type, tps, n, depth + 1) {
							return true
						}
						if p.has_write()
							&& c.type_could_reference_any_tp(c.store.prop_write_type(p),
								tps, n, depth + 1) {
							return true
						}
					}
					for ci in 0 .. rm.call_sigs_len {
						if c.sig_could_reference_any_tp(c.store.sig_list_at(rm.call_sigs_start + ci),
							tps, n, depth + 1) {
							return true
						}
					}
					for ci in 0 .. rm.ctor_sigs_len {
						if c.sig_could_reference_any_tp(c.store.sig_list_at(rm.ctor_sigs_start + ci),
							tps, n, depth + 1) {
							return true
						}
					}
					for ii in 0 .. rm.indices_len {
						ix := c.store.index_at(rm.indices_start + ii)
						if c.type_could_reference_any_tp(ix.key_type, tps, n, depth + 1)
							|| c.type_could_reference_any_tp(ix.value_type, tps, n, depth + 1) {
							return true
						}
					}
					return false
				}
			}
			return true
		}
		else {
			return true
		}
	}
}

fn (c &Checker) sig_could_reference_any_tp(sig_id mem.SignatureId, tps &mem.TypeId, n int, depth int) bool {
	if sig_id == mem.nil_signature_id || n <= 0 {
		return false
	}
	if depth > 8 {
		return true
	}
	sig := c.store.get_sig(sig_id)
	if sig.is_no_free_tv() || (c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 && sig.type_params_len == 0 {
		return false
	}
	if sig.is_lazy_shell() {
		base_sig := c.store.get_sig(sig.target)
		if sig.type_params_len > 0 && sig.type_params_start != base_sig.type_params_start {
			for ti in 0 .. sig.type_params_len {
				tp := c.store.type_list_at(sig.type_params_start + ti)
				if tp_in_slice(tps, n, tp) {
					return true
				}
				tpd := c.store.get(tp)
				if c.type_could_reference_any_tp(tpd.type0, tps, n, depth + 1)
					|| c.type_could_reference_any_tp(tpd.type1, tps, n, depth + 1) {
					return true
				}
			}
		}
		if c.mapper_targets_could_reference_any_tp(sig.mapper, tps, n, depth + 1) {
			return true
		}
		if (c.store.get_sig_tp_var_bits(sig.target) & 3) == 1 && base_sig.type_params_len == 0 {
			return false
		}
		md_sm := c.store.mappers.get(u32(sig.mapper))
		if md_sm.kind() == .simple {
			src := md_sm.source()
			mut unshad := [16]mem.TypeId{}
			mut unshad_n := 0
			for i in 0 .. n {
				tp := unsafe { tps[i] }
				if tp != src {
					if unshad_n >= 16 {
						return true
					}
					unshad[unshad_n] = tp
					unshad_n++
				}
			}
			if unshad_n == 0 {
				return false
			}
			return c.sig_could_reference_any_tp(sig.target, unsafe { &unshad[0] },
				unshad_n, depth + 1)
		}
		mut m_keys := [16]mem.TypeId{}
		mut m_klen := 0
		if !extract_mapper_sources(c.store, sig.mapper, unsafe { &m_keys[0] }, mut &m_klen,
			0) {
			return true
		}
		mut unshad := [16]mem.TypeId{}
		mut unshad_n := 0
		for i in 0 .. n {
			tp := unsafe { tps[i] }
			if !tp_in_slice(unsafe { &m_keys[0] }, m_klen, tp) {
				if unshad_n >= 16 {
					return true
				}
				unshad[unshad_n] = tp
				unshad_n++
			}
		}
		if unshad_n == 0 {
			return false
		}
		return c.sig_could_reference_any_tp(sig.target, unsafe { &unshad[0] }, unshad_n,
			depth + 1)
	}
	for ti in 0 .. sig.type_params_len {
		tp := c.store.type_list_at(sig.type_params_start + ti)
		if tp_in_slice(tps, n, tp) {
			return true
		}
		tpd := c.store.get(tp)
		if c.type_could_reference_any_tp(tpd.type0, tps, n, depth + 1)
			|| c.type_could_reference_any_tp(tpd.type1, tps, n, depth + 1) {
			return true
		}
	}
	if sig.this_param_type != mem.nil_type_id
		&& c.type_could_reference_any_tp(sig.this_param_type, tps, n, depth + 1) {
		return true
	}
	for pi in 0 .. sig.params_len {
		if c.type_could_reference_any_tp(c.store.sig_param_at(sig.params_start + pi).param_type,
			tps, n, depth + 1) {
			return true
		}
	}
	if sig.resolved_ret_type == mem.nil_type_id {
		return true
	}
	if c.type_could_reference_any_tp(sig.resolved_ret_type, tps, n, depth + 1) {
		return true
	}
	if sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig_id)
		if c.type_could_reference_any_tp(spred.target_type, tps, n, depth + 1) {
			return true
		}
	}
	return false
}

@[direct_array_access]
fn (c &Checker) mapper_targets_could_reference_tp_mask(m MapperId, mask u64, depth int) bool {
	if m == nil_mapper_id || mask == 0 {
		return false
	}
	if mask == ~u64(0) || depth > 3 {
		return true
	}
	md := c.store.mappers.get(u32(m))
	if md.kind() == .simple {
		return c.type_could_reference_tp_mask(md.target(), mask, depth + 1)
	}
	if md.kind() == .array {
		ln := md.list_len()
		st_i := md.list_start()
		p_ptr := c.store.mapper_pairs.view_ptr(st_i, ln)
		if !isnil(p_ptr) {
			for i in 0 .. int(ln) {
				if c.type_could_reference_tp_mask(unsafe { p_ptr[i].target }, mask,
					depth + 1) {
					return true
				}
			}
			return false
		}
		for i in 0 .. ln {
			if c.type_could_reference_tp_mask(c.store.mapper_pairs.get(st_i + i).target,
				mask, depth + 1) {
				return true
			}
		}
		return false
	}
	if md.kind() == .merged {
		return c.mapper_targets_could_reference_tp_mask(md.mapper1(), mask, depth + 1)
			|| c.mapper_targets_could_reference_tp_mask(md.mapper2(), mask, depth + 1)
	}
	return true
}

@[direct_array_access; noinline]
fn (c &Checker) type_list_could_ref_tp_mask_slow(start u32, len u32, mask u64, depth int) bool {
	for i in 0 .. len {
		if c.type_could_reference_tp_mask(c.store.type_list_at(start + i), mask, depth) {
			return true
		}
	}
	return false
}

@[direct_array_access; noinline]
fn (c &Checker) tuple_could_ref_tp_mask_slow(start u32, len u32, mask u64, depth int) bool {
	for i in 0 .. len {
		if c.type_could_reference_tp_mask(c.store.tuple_elem_at(start + i).element_type,
			mask, depth) {
			return true
		}
	}
	return false
}

@[inline; unsafe]
fn (c &Checker) worker_ring() &UnionCallRing {
	if !isnil(c.shared_sym_types) && c.shared_sym_types.tags[1] != 0
		&& c.worker_id >= 0 && u64(c.worker_id) < c.shared_sym_types.tags[2] {
		return unsafe { &UnionCallRing(voidptr(c.shared_sym_types.tags[1])) + c.worker_id }
	}
	return unsafe { &UnionCallRing(nil) }
}

@[direct_array_access]
fn (c &Checker) mapper_targets_tp_mask(m MapperId, depth int) (u64, bool) {
	if m == nil_mapper_id {
		return u64(0), true
	}
	if depth > 3 {
		return ~u64(0), false
	}
	md := c.store.mappers.get(u32(m))
	if md.kind() == .simple {
		return c.compute_type_tp_mask(md.target(), depth + 1)
	}
	if md.kind() == .array {
		ln := md.list_len()
		st_i := md.list_start()
		p_ptr := c.store.mapper_pairs.view_ptr(st_i, ln)
		mut acc := u64(0)
		mut exact := true
		if !isnil(p_ptr) {
			for i in 0 .. int(ln) {
				tm, tex := c.compute_type_tp_mask(unsafe { p_ptr[i].target }, depth + 1)
				acc |= tm
				if !tex {
					exact = false
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			return acc, exact
		}
		for i in 0 .. ln {
			tm, tex := c.compute_type_tp_mask(c.store.mapper_pairs.get(st_i + i).target,
				depth + 1)
			acc |= tm
			if !tex {
				exact = false
			}
			if acc == ~u64(0) {
				return ~u64(0), exact
			}
		}
		return acc, exact
	}
	if md.kind() == .merged {
		m1, e1 := c.mapper_targets_tp_mask(md.mapper1(), depth + 1)
		m2, e2 := c.mapper_targets_tp_mask(md.mapper2(), depth + 1)
		return m1 | m2, e1 && e2
	}
	return ~u64(0), false
}

@[direct_array_access; noinline]
fn (c &Checker) type_list_tp_mask_slow(start u32, len u32, depth int, ring &UnionCallRing) (u64, bool) {
	mut acc := u64(0)
	mut exact := true
	for i in 0 .. len {
		tm, tex := c.compute_type_tp_mask_ring(c.store.type_list_at(start + i), depth,
			ring)
		acc |= tm
		if !tex {
			exact = false
		}
		if acc == ~u64(0) {
			return ~u64(0), exact
		}
	}
	return acc, exact
}

@[direct_array_access; noinline]
fn (c &Checker) tuple_tp_mask_slow(start u32, len u32, depth int, ring &UnionCallRing) (u64, bool) {
	mut acc := u64(0)
	mut exact := true
	for i in 0 .. len {
		tm, tex := c.compute_type_tp_mask_ring(c.store.tuple_elem_at(start + i).element_type,
			depth, ring)
		acc |= tm
		if !tex {
			exact = false
		}
		if acc == ~u64(0) {
			return ~u64(0), exact
		}
	}
	return acc, exact
}

@[direct_array_access]
fn (c &Checker) mapper_targets_tp_mask_excl(m MapperId, excl &mem.TypeId, excl_n int, depth int, ring &UnionCallRing) (u64, bool) {
	if m == nil_mapper_id {
		return u64(0), true
	}
	if depth > 3 {
		return ~u64(0), false
	}
	md := c.store.mappers.get(u32(m))
	if md.kind() == .simple {
		return c.compute_type_tp_mask_excl(md.target(), excl, excl_n, depth + 1, ring)
	}
	if md.kind() == .array {
		ln := md.list_len()
		st_i := md.list_start()
		p_ptr := c.store.mapper_pairs.view_ptr(st_i, ln)
		mut acc := u64(0)
		mut exact := true
		if !isnil(p_ptr) {
			for i in 0 .. int(ln) {
				tm, tex := c.compute_type_tp_mask_excl(unsafe { p_ptr[i].target }, excl,
					excl_n, depth + 1, ring)
				acc |= tm
				if !tex {
					exact = false
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			return acc, exact
		}
		for i in 0 .. ln {
			tm, tex := c.compute_type_tp_mask_excl(c.store.mapper_pairs.get(st_i + i).target,
				excl, excl_n, depth + 1, ring)
			acc |= tm
			if !tex {
				exact = false
			}
			if acc == ~u64(0) {
				return ~u64(0), exact
			}
		}
		return acc, exact
	}
	if md.kind() == .merged {
		m1, e1 := c.mapper_targets_tp_mask_excl(md.mapper1(), excl, excl_n, depth + 1,
			ring)
		m2, e2 := c.mapper_targets_tp_mask_excl(md.mapper2(), excl, excl_n, depth + 1,
			ring)
		return m1 | m2, e1 && e2
	}
	return ~u64(0), false
}

@[direct_array_access; noinline]
fn (c &Checker) compute_sig_tp_mask_excl(sig_id mem.SignatureId, excl &mem.TypeId, excl_n int, depth int, ring &UnionCallRing) (u64, bool) {
	if sig_id == mem.nil_signature_id {
		return u64(0), true
	}
	if depth > 8 {
		return ~u64(0), false
	}
	base_sig := c.store.get_sig(sig_id)
	if base_sig.is_no_free_tv()
		|| ((c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 && base_sig.type_params_len == 0) {
		return u64(0), true
	}
	if base_sig.is_lazy_shell() || base_sig.type_params_len != 0
		|| base_sig.resolved_ret_type == mem.nil_type_id {
		return ~u64(0), false
	}
	mut acc := u64(0)
	mut exact := true
	if base_sig.this_param_type != mem.nil_type_id
		&& (c.store.get_tp_var_bits(base_sig.this_param_type) & 3) != 1 {
		tm, te := c.compute_type_tp_mask_excl(base_sig.this_param_type, excl, excl_n,
			depth + 1, ring)
		acc |= tm
		if !te {
			exact = false
		}
		if acc == ~u64(0) {
			return ~u64(0), exact
		}
	}
	for pi in 0 .. base_sig.params_len {
		pt := c.store.sig_param_at(base_sig.params_start + pi).param_type
		if (c.store.get_tp_var_bits(pt) & 3) == 1 {
			continue
		}
		pm, pe := c.compute_type_tp_mask_excl(pt, excl, excl_n, depth + 1, ring)
		acc |= pm
		if !pe {
			exact = false
		}
		if acc == ~u64(0) {
			return ~u64(0), exact
		}
	}
	if (c.store.get_tp_var_bits(base_sig.resolved_ret_type) & 3) != 1 {
		rm, re := c.compute_type_tp_mask_excl(base_sig.resolved_ret_type, excl, excl_n,
			depth + 1, ring)
		acc |= rm
		if !re {
			exact = false
		}
		if acc == ~u64(0) {
			return ~u64(0), exact
		}
	}
	if base_sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig_id)
		if (c.store.get_tp_var_bits(spred.target_type) & 3) != 1 {
			pm, pe := c.compute_type_tp_mask_excl(spred.target_type, excl, excl_n,
				depth + 1, ring)
			acc |= pm
			if !pe {
				exact = false
			}
		}
	}
	return acc, exact
}

@[direct_array_access]
fn (c &Checker) compute_type_tp_mask_excl(ty mem.TypeId, excl &mem.TypeId, excl_n int, depth int, ring &UnionCallRing) (u64, bool) {
	if ty == mem.nil_type_id {
		return u64(0), true
	}
	if depth > 8 {
		return ~u64(0), false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return u64(0), true
	}
	if d.kind == .type_parameter {
		if tp_in_slice(excl, excl_n, ty) {
			return u64(0), true
		}
		return u64(1) << (u32(ty) & 63), true
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return u64(0), true
	}
	match d.kind {
		.union, .intersection, .template_literal {
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			mut acc := u64(0)
			mut exact := true
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					tm, tex := c.compute_type_tp_mask_excl(unsafe { ptr[i] }, excl,
						excl_n, depth + 1, ring)
					acc |= tm
					if !tex {
						exact = false
					}
					if acc == ~u64(0) {
						return ~u64(0), exact
					}
				}
				return acc, exact
			}
			for i in 0 .. d.scalar1 {
				tm, tex := c.compute_type_tp_mask_excl(c.store.type_list_at(d.scalar0 + i),
					excl, excl_n, depth + 1, ring)
				acc |= tm
				if !tex {
					exact = false
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			return acc, exact
		}
		.tuple {
			t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
			mut acc := u64(0)
			mut exact := true
			if !isnil(t_ptr) {
				for i in 0 .. int(d.scalar1) {
					tm, tex := c.compute_type_tp_mask_excl(unsafe { t_ptr[i].element_type },
						excl, excl_n, depth + 1, ring)
					acc |= tm
					if !tex {
						exact = false
					}
					if acc == ~u64(0) {
						return ~u64(0), exact
					}
				}
				return acc, exact
			}
			for i in 0 .. d.scalar1 {
				tm, tex := c.compute_type_tp_mask_excl(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					excl, excl_n, depth + 1, ring)
				acc |= tm
				if !tex {
					exact = false
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			return acc, exact
		}
		.type_reference {
			if d.type0 == mem.nil_type_id {
				return ~u64(0), false
			}
			td0 := c.store.get(d.type0)
			td0_ib := td0.extra_u8 >> 4
			td0_tv := if td0_ib != 0 { td0_ib } else { c.store.get_tp_var_bits(d.type0) }
			if (td0_tv & 3) != 1 {
				is_top_iface := td0.kind == .interface && (td0.object_flags & of_anonymous) == 0
				is_top_alias := (td0.object_flags & of_alias_target) != 0
					&& td0.symbol != nil_global_symbol_id
				is_top_class := td0.kind == .object && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_class) != 0
				is_top_sym_alias := !is_top_alias && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_type_alias) != 0
				if (!is_top_iface && !is_top_alias && !is_top_class && !is_top_sym_alias)
					|| !c.interface_is_top_level(td0.symbol) {
					return ~u64(0), false
				}
			}
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			mut acc := u64(0)
			mut exact := true
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					tm, tex := c.compute_type_tp_mask_excl(unsafe { ptr[i] }, excl,
						excl_n, depth + 1, ring)
					acc |= tm
					if !tex {
						exact = false
					}
					if acc == ~u64(0) {
						return ~u64(0), exact
					}
				}
				return acc, exact
			}
			for i in 0 .. d.scalar1 {
				tm, tex := c.compute_type_tp_mask_excl(c.store.type_list_at(d.scalar0 + i),
					excl, excl_n, depth + 1, ring)
				acc |= tm
				if !tex {
					exact = false
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			return acc, exact
		}
		.index, .string_mapping {
			return c.compute_type_tp_mask_excl(d.type0, excl, excl_n, depth + 1, ring)
		}
		.indexed_access, .substitution {
			m0, e0 := c.compute_type_tp_mask_excl(d.type0, excl, excl_n, depth + 1, ring)
			m1, e1 := c.compute_type_tp_mask_excl(d.type1, excl, excl_n, depth + 1, ring)
			return m0 | m1, e0 && e1
		}
		.conditional {
			m0, e0 := c.compute_type_tp_mask_excl(d.type0, excl, excl_n, depth + 1, ring)
			m1, e1 := c.compute_type_tp_mask_excl(d.type1, excl, excl_n, depth + 1, ring)
			m2, e2 := c.cond_branch_tp_mask_excl(d, true, excl, excl_n, depth + 1, ring)
			m3, e3 := c.cond_branch_tp_mask_excl(d, false, excl, excl_n, depth + 1, ring)
			return m0 | m1 | m2 | m3, e0 && e1 && e2 && e3
		}
		.interface {
			if (d.object_flags & of_anonymous) == 0 && c.interface_is_top_level(d.symbol) {
				return u64(0), true
			}
			return ~u64(0), false
		}
		.object {
			if (d.object_flags & of_single_signature_type) != 0 {
				return c.compute_sig_tp_mask_excl(mem.SignatureId(d.scalar0), excl, excl_n,
					depth + 1, ring)
			}
			if d.symbol != nil_global_symbol_id
				&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
				return u64(0), true
			}
			if (d.object_flags & of_instantiated) != 0 && d.type0 != mem.nil_type_id
				&& d.scalar0 != 0 && c.store.get_members(ty) == none {
				m1 := MapperId(d.scalar0)
				mt1, e1 := c.mapper_targets_tp_mask_excl(m1, excl, excl_n, depth + 1, ring)
				m2 := MapperId(d.scalar1)
				mt2, e2 := if m2 != nil_mapper_id {
					c.mapper_targets_tp_mask_excl(m2, excl, excl_n, depth + 1, ring)
				} else {
					u64(0), true
				}
				mut acc := mt1 | mt2
				mut exact := e1 && e2
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
				if (c.store.get_tp_var_bits(d.type0) & 3) != 1 {
					mut inner_excl := [16]mem.TypeId{}
					mut inner_n := 0
					if excl_n > 16 {
						return ~u64(0), false
					}
					for i in 0 .. excl_n {
						inner_excl[i] = unsafe { excl[i] }
					}
					inner_n = excl_n
					if !extract_mapper_sources(c.store, m1, unsafe { &inner_excl[0] },
						mut &inner_n, 0) {
						return ~u64(0), false
					}
					if m2 != nil_mapper_id
						&& !extract_mapper_sources(c.store, m2, unsafe { &inner_excl[0] },
							mut &inner_n, 0) {
						return ~u64(0), false
					}
					t0m, e0 := c.compute_type_tp_mask_excl(d.type0, unsafe { &inner_excl[0] },
						inner_n, depth + 1, ring)
					acc |= t0m
					if !e0 {
						exact = false
					}
				}
				return acc, exact
			}
			if rm := c.store.get_members(ty) {
				if rm.props_len <= 24 && rm.call_sigs_len <= 6 && rm.ctor_sigs_len <= 4
					&& rm.indices_len <= 4 {
					mut acc := u64(0)
					mut exact := true
					for pi in 0 .. rm.props_len {
						p := c.store.prop_at(rm.props_start + pi)
						if (c.store.get_tp_var_bits(p.prop_type) & 3) != 1 {
							pm, pe := c.compute_type_tp_mask_excl(p.prop_type, excl,
								excl_n, depth + 1, ring)
							acc |= pm
							if !pe {
								exact = false
							}
						}
						if p.has_write() {
							wt := c.store.prop_write_type(p)
							if (c.store.get_tp_var_bits(wt) & 3) != 1 {
								wm, we := c.compute_type_tp_mask_excl(wt, excl, excl_n,
									depth + 1, ring)
								acc |= wm
								if !we {
									exact = false
								}
							}
						}
						if acc == ~u64(0) {
							return ~u64(0), exact
						}
					}
					for ci in 0 .. rm.call_sigs_len {
						sm, se := c.compute_sig_tp_mask_excl(c.store.sig_list_at(rm.call_sigs_start + ci),
							excl, excl_n, depth + 1, ring)
						acc |= sm
						if !se {
							exact = false
						}
						if acc == ~u64(0) {
							return ~u64(0), exact
						}
					}
					for ci in 0 .. rm.ctor_sigs_len {
						sm, se := c.compute_sig_tp_mask_excl(c.store.sig_list_at(rm.ctor_sigs_start + ci),
							excl, excl_n, depth + 1, ring)
						acc |= sm
						if !se {
							exact = false
						}
						if acc == ~u64(0) {
							return ~u64(0), exact
						}
					}
					for ii in 0 .. rm.indices_len {
						ix := c.store.index_at(rm.indices_start + ii)
						km, ke := c.compute_type_tp_mask_excl(ix.key_type, excl, excl_n,
							depth + 1, ring)
						vm, ve := c.compute_type_tp_mask_excl(ix.value_type, excl, excl_n,
							depth + 1, ring)
						acc |= km | vm
						if !ke || !ve {
							exact = false
						}
						if acc == ~u64(0) {
							return ~u64(0), exact
						}
					}
					return acc, exact
				}
			}
			return ~u64(0), false
		}
		else {
			return ~u64(0), false
		}
	}
}

@[direct_array_access; noinline]
fn (c &Checker) object_tp_mask_slow(ty mem.TypeId, d &TypeData, depth int, ring &UnionCallRing) (u64, bool) {
	if (d.object_flags & of_single_signature_type) != 0 {
		return c.compute_sig_tp_mask(mem.SignatureId(d.scalar0), depth + 1)
	}
	if d.symbol != nil_global_symbol_id
		&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
		return u64(0), true
	}
	if (d.object_flags & of_instantiated) != 0 && d.type0 != mem.nil_type_id
		&& d.scalar0 != 0 && c.store.get_members(ty) == none {
		m1 := MapperId(d.scalar0)
		mt1, e1 := c.mapper_targets_tp_mask(m1, depth + 1)
		m2 := MapperId(d.scalar1)
		mt2, e2 := if m2 != nil_mapper_id {
			c.mapper_targets_tp_mask(m2, depth + 1)
		} else {
			u64(0), true
		}
		mut acc := mt1 | mt2
		mut exact := e1 && e2
		if acc == ~u64(0) {
			return ~u64(0), exact
		}
		if (c.store.get_tp_var_bits(d.type0) & 3) != 1 {
			mut excl_tps := [16]mem.TypeId{}
			mut excl_n := 0
			ok1 := extract_mapper_sources(c.store, m1, unsafe { &excl_tps[0] }, mut &excl_n,
				0)
			ok2 := ok1 && (m2 == nil_mapper_id
				|| extract_mapper_sources(c.store, m2, unsafe { &excl_tps[0] }, mut &excl_n,
					0))
			if !ok2 {
				return ~u64(0), false
			}
			t0m, e0 := if excl_n == 0 {
				c.compute_type_tp_mask_ring(d.type0, depth + 1, ring)
			} else {
				c.compute_type_tp_mask_excl(d.type0, unsafe { &excl_tps[0] }, excl_n,
					depth + 1, ring)
			}
			acc |= t0m
			if !e0 {
				exact = false
			}
		}
		return acc, exact
	}
	if rm := c.store.get_members(ty) {
		if rm.props_len <= 24 && rm.call_sigs_len <= 6 && rm.ctor_sigs_len <= 4
			&& rm.indices_len <= 4 {
			mut acc := u64(0)
			mut exact := true
			for pi in 0 .. rm.props_len {
				p := c.store.prop_at(rm.props_start + pi)
				if (c.store.get_tp_var_bits(p.prop_type) & 3) != 1 {
					pm, pe := c.compute_type_tp_mask_ring(p.prop_type, depth + 1, ring)
					acc |= pm
					if !pe {
						exact = false
					}
				}
				if p.has_write() {
					wt := c.store.prop_write_type(p)
					if (c.store.get_tp_var_bits(wt) & 3) != 1 {
						wm, we := c.compute_type_tp_mask_ring(wt, depth + 1, ring)
						acc |= wm
						if !we {
							exact = false
						}
					}
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			for ci in 0 .. rm.call_sigs_len {
				sm, se := c.compute_sig_tp_mask(c.store.sig_list_at(rm.call_sigs_start + ci),
					depth + 1)
				acc |= sm
				if !se {
					exact = false
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			for ci in 0 .. rm.ctor_sigs_len {
				sm, se := c.compute_sig_tp_mask(c.store.sig_list_at(rm.ctor_sigs_start + ci),
					depth + 1)
				acc |= sm
				if !se {
					exact = false
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			for ii in 0 .. rm.indices_len {
				ix := c.store.index_at(rm.indices_start + ii)
				km, ke := c.compute_type_tp_mask_ring(ix.key_type, depth + 1, ring)
				vm, ve := c.compute_type_tp_mask_ring(ix.value_type, depth + 1, ring)
				acc |= km | vm
				if !ke || !ve {
					exact = false
				}
				if acc == ~u64(0) {
					return ~u64(0), exact
				}
			}
			return acc, exact
		}
		return ~u64(0), true
	}
	return ~u64(0), false
}

@[inline]
fn (c &Checker) compute_type_tp_mask(ty mem.TypeId, depth int) (u64, bool) {
	return c.compute_type_tp_mask_ring(ty, depth, unsafe { c.worker_ring() })
}

@[direct_array_access]
fn (c &Checker) compute_type_tp_mask_ring(ty mem.TypeId, depth int, ring &UnionCallRing) (u64, bool) {
	if ty == mem.nil_type_id {
		return u64(0), true
	}
	if depth > 8 {
		return ~u64(0), false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return u64(0), true
	}
	if d.kind == .type_parameter {
		return u64(1) << (u32(ty) & 63), true
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return u64(0), true
	}
	pm_cached := c.store.get_tp_mask_shared(ty)
	if pm_cached != 0 {
		return pm_cached, true
	}
	if d.kind == .interface {
		if (d.object_flags & of_anonymous) == 0 && c.interface_is_top_level(d.symbol) {
			if (tv & 1) == 0 {
				mut st := unsafe { c.store }
				st.set_tp_var_bits(ty, 1)
			}
			return u64(0), true
		}
		return ~u64(0), true
	}
	if d.kind == .object && d.symbol != nil_global_symbol_id
		&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
		if (tv & 1) == 0 {
			mut st := unsafe { c.store }
			st.set_tp_var_bits(ty, 1)
		}
		return u64(0), true
	}
	mut res_mask := ~u64(0)
	mut exact := true
	match d.kind {
		.union, .intersection, .template_literal {
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if isnil(ptr) {
				res_mask, exact = c.type_list_tp_mask_slow(d.scalar0, d.scalar1, depth + 1,
					ring)
			} else {
				mut acc := u64(0)
				for i in 0 .. int(d.scalar1) {
					elem := unsafe { ptr[i] }
					ed := c.store.get(elem)
					if (ed.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
						continue
					}
					if ed.kind == .type_parameter {
						acc |= u64(1) << (u32(elem) & 63)
					} else {
						e_ib := ed.extra_u8 >> 4
						eb := if e_ib != 0 { e_ib } else { c.store.get_tp_var_bits(elem) }
						if (eb & 3) == 1 {
							continue
						}
						tm, tex := c.compute_type_tp_mask_ring(elem, depth + 1, ring)
						acc |= tm
						if !tex {
							exact = false
						}
					}
					if acc == ~u64(0) {
						break
					}
				}
				res_mask = acc
			}
		}
		.tuple {
			t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
			if isnil(t_ptr) {
				res_mask, exact = c.tuple_tp_mask_slow(d.scalar0, d.scalar1, depth + 1,
					ring)
			} else {
				mut acc := u64(0)
				for i in 0 .. int(d.scalar1) {
					elem := unsafe { t_ptr[i].element_type }
					ed := c.store.get(elem)
					if (ed.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
						continue
					}
					if ed.kind == .type_parameter {
						acc |= u64(1) << (u32(elem) & 63)
					} else {
						e_ib := ed.extra_u8 >> 4
						eb := if e_ib != 0 { e_ib } else { c.store.get_tp_var_bits(elem) }
						if (eb & 3) == 1 {
							continue
						}
						tm, tex := c.compute_type_tp_mask_ring(elem, depth + 1, ring)
						acc |= tm
						if !tex {
							exact = false
						}
					}
					if acc == ~u64(0) {
						break
					}
				}
				res_mask = acc
			}
		}
		.type_reference {
			if d.type0 == mem.nil_type_id {
				return ~u64(0), true
			}
			mut top_ok := true
			td0 := c.store.get(d.type0)
			td0_ib := td0.extra_u8 >> 4
			td0_tv := if td0_ib != 0 { td0_ib } else { c.store.get_tp_var_bits(d.type0) }
			if (td0_tv & 3) != 1 {
				is_top_iface := td0.kind == .interface && (td0.object_flags & of_anonymous) == 0
				is_top_alias := (td0.object_flags & of_alias_target) != 0
					&& td0.symbol != nil_global_symbol_id
				is_top_class := td0.kind == .object && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_class) != 0
				is_top_sym_alias := !is_top_alias && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_type_alias) != 0
				if (!is_top_iface && !is_top_alias && !is_top_class && !is_top_sym_alias)
					|| !c.interface_is_top_level(td0.symbol) {
					top_ok = false
				}
			}
			if !top_ok {
				res_mask = ~u64(0)
			} else {
				ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
				if isnil(ptr) {
					res_mask, exact = c.type_list_tp_mask_slow(d.scalar0, d.scalar1,
						depth + 1, ring)
				} else {
					mut acc := u64(0)
					for i in 0 .. int(d.scalar1) {
						elem := unsafe { ptr[i] }
						ed := c.store.get(elem)
						if (ed.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
							continue
						}
						if ed.kind == .type_parameter {
							acc |= u64(1) << (u32(elem) & 63)
						} else {
							e_ib := ed.extra_u8 >> 4
							eb := if e_ib != 0 { e_ib } else { c.store.get_tp_var_bits(elem) }
							if (eb & 3) == 1 {
								continue
							}
							tm, tex := c.compute_type_tp_mask_ring(elem, depth + 1,
								ring)
							acc |= tm
							if !tex {
								exact = false
							}
						}
						if acc == ~u64(0) {
							break
						}
					}
					res_mask = acc
				}
			}
		}
		.index, .string_mapping {
			res_mask, exact = c.compute_type_tp_mask_ring(d.type0, depth + 1, ring)
		}
		.indexed_access, .substitution {
			m0, e0 := c.compute_type_tp_mask_ring(d.type0, depth + 1, ring)
			m1, e1 := c.compute_type_tp_mask_ring(d.type1, depth + 1, ring)
			res_mask = m0 | m1
			exact = e0 && e1
		}
		.conditional {
			m0, e0 := c.compute_type_tp_mask_ring(d.type0, depth + 1, ring)
			m1, e1 := c.compute_type_tp_mask_ring(d.type1, depth + 1, ring)
			m2, e2 := c.cond_branch_tp_mask_ring(d, true, depth + 1, ring)
			m3, e3 := c.cond_branch_tp_mask_ring(d, false, depth + 1, ring)
			res_mask = m0 | m1 | m2 | m3
			exact = e0 && e1 && e2 && e3
		}
		.mapped {
			mut acc := u64(1) << (u32(d.type0) & 63)
			ex := c.store.type_extra_of(d)
			if ex.alias_sym != 0 {
				am, ae := c.compute_type_tp_mask_ring(mem.TypeId(ex.alias_sym), depth + 1,
					ring)
				acc |= am
				if !ae {
					exact = false
				}
			}
			m2, e2 := c.compute_type_tp_mask_ring(ex.type2, depth + 1, ring)
			m1, e1 := c.compute_type_tp_mask_ring(d.type1, depth + 1, ring)
			m3, e3 := c.compute_type_tp_mask_ring(ex.type3, depth + 1, ring)
			res_mask = acc | m2 | m1 | m3
			exact = exact && e2 && e1 && e3
		}
		.interface {
			res_mask = if (d.object_flags & of_anonymous) == 0 && c.interface_is_top_level(d.symbol) {
				u64(0)
			} else {
				~u64(0)
			}
		}
		.object {
			res_mask, exact = c.object_tp_mask_slow(ty, d, depth, ring)
		}
		else {
			res_mask = ~u64(0)
		}
	}
	if exact {
		mut st := unsafe { c.store }
		if res_mask == 0 {
			if (tv & 1) == 0 {
				st.set_tp_var_bits(ty, 1)
			}
		} else {
			st.set_tp_mask_shared(ty, res_mask)
		}
	}
	return res_mask, exact
}

@[inline]
fn (c &Checker) get_type_tp_mask(ty mem.TypeId) u64 {
	m, _ := c.compute_type_tp_mask(ty, 0)
	return m
}

@[direct_array_access]
fn (c &Checker) compute_sig_tp_mask(sig_id mem.SignatureId, depth int) (u64, bool) {
	if sig_id == mem.nil_signature_id {
		return u64(0), true
	}
	if depth > 8 {
		return ~u64(0), false
	}
	sig := c.store.get_sig(sig_id)
	if sig.is_no_free_tv() || ((c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 && sig.type_params_len == 0) {
		return u64(0), true
	}
	ring := unsafe { c.worker_ring() }
	mut ring_idx := u64(0)
	if !isnil(ring) {
		ring_idx = ((u64(u32(sig_id)) * u64(0x9e37_79b9_7f4a_7c15)) >> 51) & sig_tp_mask_cache_mask
		slot := unsafe { &ring.sig_tp_mask_slots[ring_idx] }
		if slot.flag == 1 && slot.ty == u32(sig_id) {
			return slot.mask, true
		}
	}
	sm_cached := c.store.get_sig_tp_mask_shared(sig_id)
	if sm_cached != 0 {
		if !isnil(ring) {
			mut slot := unsafe { &ring.sig_tp_mask_slots[ring_idx] }
			slot.ty = u32(sig_id)
			slot.flag = 1
			slot.mask = sm_cached
		}
		return sm_cached, true
	}
	mut acc := u64(0)
	mut exact := true
	if sig.is_lazy_shell() {
		base_sig := c.store.get_sig(sig.target)
		if sig.type_params_len > 0 && sig.type_params_start != base_sig.type_params_start {
			for ti in 0 .. sig.type_params_len {
				tp := c.store.type_list_at(sig.type_params_start + ti)
				acc |= u64(1) << (u32(tp) & 63)
				tpd := c.store.get(tp)
				m0, e0 := c.compute_type_tp_mask(tpd.type0, depth + 1)
				m1, e1 := c.compute_type_tp_mask(tpd.type1, depth + 1)
				acc |= m0 | m1
				if !e0 || !e1 {
					exact = false
				}
			}
		}
		mt, me := c.mapper_targets_tp_mask(sig.mapper, depth + 1)
		acc |= mt
		if !me {
			exact = false
		}
		if (c.store.get_sig_tp_var_bits(sig.target) & 3) != 1 || base_sig.type_params_len != 0 {
			sm_mask := c.store.mapper_sources_mask(sig.mapper)
			tm, te := c.compute_sig_tp_mask(sig.target, depth + 1)
			if !te {
				exact = false
			}
			if (sm_mask & tm) == 0 {
				acc |= tm
			} else {
				return ~u64(0), false
			}
		}
	} else {
		for ti in 0 .. sig.type_params_len {
			tp := c.store.type_list_at(sig.type_params_start + ti)
			acc |= u64(1) << (u32(tp) & 63)
			tpd := c.store.get(tp)
			m0, e0 := c.compute_type_tp_mask(tpd.type0, depth + 1)
			m1, e1 := c.compute_type_tp_mask(tpd.type1, depth + 1)
			acc |= m0 | m1
			if !e0 || !e1 {
				exact = false
			}
		}
		if sig.this_param_type != mem.nil_type_id
			&& (c.store.get_tp_var_bits(sig.this_param_type) & 3) != 1 {
			tm, te := c.compute_type_tp_mask(sig.this_param_type, depth + 1)
			acc |= tm
			if !te {
				exact = false
			}
		}
		for pi in 0 .. sig.params_len {
			pt := c.store.sig_param_at(sig.params_start + pi).param_type
			if (c.store.get_tp_var_bits(pt) & 3) == 1 {
				continue
			}
			pm, pe := c.compute_type_tp_mask(pt, depth + 1)
			acc |= pm
			if !pe {
				exact = false
			}
		}
		if sig.resolved_ret_type == mem.nil_type_id {
			return ~u64(0), false
		}
		if (c.store.get_tp_var_bits(sig.resolved_ret_type) & 3) != 1 {
			rm, re := c.compute_type_tp_mask(sig.resolved_ret_type, depth + 1)
			acc |= rm
			if !re {
				exact = false
			}
		}
		if sig.has_type_predicate() {
			spred := c.store.sig_predicate(sig_id)
			if (c.store.get_tp_var_bits(spred.target_type) & 3) != 1 {
				pm, pe := c.compute_type_tp_mask(spred.target_type, depth + 1)
				acc |= pm
				if !pe {
					exact = false
				}
			}
		}
	}
	if exact {
		mut st := unsafe { c.store }
		if acc != 0 {
			st.set_sig_tp_mask_shared(sig_id, acc)
			if !isnil(ring) {
				mut slot := unsafe { &ring.sig_tp_mask_slots[ring_idx] }
				slot.ty = u32(sig_id)
				slot.flag = 1
				slot.mask = acc
			}
		} else if !sig.is_lazy_shell() && sig.type_params_len == 0 {
			if (c.store.get_sig_tp_var_bits(sig_id) & 1) == 0 {
				st.set_sig_tp_var_bits(sig_id, 1)
			}
		} else if !isnil(ring) {
			mut slot := unsafe { &ring.sig_tp_mask_slots[ring_idx] }
			slot.ty = u32(sig_id)
			slot.flag = 1
			slot.mask = acc
		}
	}
	return acc, exact
}

@[direct_array_access]
fn (c &Checker) type_could_reference_tp_mask(ty mem.TypeId, mask u64, depth int) bool {
	if ty == mem.nil_type_id || mask == 0 {
		return false
	}
	if mask == ~u64(0) || depth > 8 {
		return true
	}
	if depth == 0 {
		return (c.get_type_tp_mask(ty) & mask) != 0
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if d.kind == .type_parameter {
		return (mask & (u64(1) << (u32(ty) & 63))) != 0
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return false
	}
	match d.kind {
		.union, .intersection, .template_literal {
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if isnil(ptr) {
				return c.type_list_could_ref_tp_mask_slow(d.scalar0, d.scalar1, mask,
					depth + 1)
			}
			for i in 0 .. int(d.scalar1) {
				if c.type_could_reference_tp_mask(unsafe { ptr[i] }, mask, depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
			if isnil(t_ptr) {
				return c.tuple_could_ref_tp_mask_slow(d.scalar0, d.scalar1, mask, depth + 1)
			}
			for i in 0 .. int(d.scalar1) {
				if c.type_could_reference_tp_mask(unsafe { t_ptr[i].element_type }, mask,
					depth + 1) {
					return true
				}
			}
			return false
		}
		.type_reference {
			if d.type0 == mem.nil_type_id {
				return true
			}
			if (c.store.get_tp_var_bits(d.type0) & 3) != 1 {
				td0 := c.store.get(d.type0)
				is_top_iface := td0.kind == .interface && (td0.object_flags & of_anonymous) == 0
				is_top_alias := (td0.object_flags & of_alias_target) != 0
					&& td0.symbol != nil_global_symbol_id
				is_top_class := td0.kind == .object && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_class) != 0
				is_top_sym_alias := !is_top_alias && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_type_alias) != 0
				if (!is_top_iface && !is_top_alias && !is_top_class && !is_top_sym_alias)
					|| !c.interface_is_top_level(td0.symbol) {
					return true
				}
			}
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if isnil(ptr) {
				return c.type_list_could_ref_tp_mask_slow(d.scalar0, d.scalar1, mask,
					depth + 1)
			}
			for i in 0 .. int(d.scalar1) {
				if c.type_could_reference_tp_mask(unsafe { ptr[i] }, mask, depth + 1) {
					return true
				}
			}
			return false
		}
		.index, .string_mapping {
			return c.type_could_reference_tp_mask(d.type0, mask, depth + 1)
		}
		.indexed_access, .substitution {
			return c.type_could_reference_tp_mask(d.type0, mask, depth + 1)
				|| c.type_could_reference_tp_mask(d.type1, mask, depth + 1)
		}
		.conditional {
			return c.type_could_reference_tp_mask(d.type0, mask, depth + 1)
				|| c.type_could_reference_tp_mask(d.type1, mask, depth + 1)
				|| c.cond_branch_could_reference_tp_mask(d, true, mask, depth + 1)
				|| c.cond_branch_could_reference_tp_mask(d, false, mask, depth + 1)
		}
		.mapped {
			if (mask & (u64(1) << (u32(d.type0) & 63))) != 0 {
				return true
			}
			ex := c.store.type_extra_of(d)
			if ex.alias_sym != 0
				&& c.type_could_reference_tp_mask(mem.TypeId(ex.alias_sym), mask, depth + 1) {
				return true
			}
			return c.type_could_reference_tp_mask(ex.type2, mask, depth + 1)
				|| c.type_could_reference_tp_mask(d.type1, mask, depth + 1)
				|| c.type_could_reference_tp_mask(ex.type3, mask, depth + 1)
		}
		.interface {
			return !((d.object_flags & of_anonymous) == 0 && c.interface_is_top_level(d.symbol))
		}
		.object {
			if (d.object_flags & of_single_signature_type) != 0 {
				return c.sig_could_reference_tp_mask(mem.SignatureId(d.scalar0), mask,
					depth + 1)
			}
			if d.symbol != nil_global_symbol_id
				&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
				return false
			}
			if (d.object_flags & of_instantiated) != 0 && d.type0 != mem.nil_type_id
				&& d.scalar0 != 0 && c.store.get_members(ty) == none {
				m1 := MapperId(d.scalar0)
				if c.mapper_targets_could_reference_tp_mask(m1, mask, depth + 1) {
					return true
				}
				m2 := MapperId(d.scalar1)
				if m2 != nil_mapper_id
					&& c.mapper_targets_could_reference_tp_mask(m2, mask, depth + 1) {
					return true
				}
				if (c.store.get_tp_var_bits(d.type0) & 3) == 1 {
					return false
				}
				m1_mask := c.store.mapper_sources_mask(m1)
				m2_mask := if m2 != nil_mapper_id {
					c.store.mapper_sources_mask(m2)
				} else {
					u64(0)
				}
				if ((m1_mask | m2_mask) & mask) == 0 {
					return c.type_could_reference_tp_mask(d.type0, mask, depth + 1)
				}
				return true
			}
			if rm := c.store.get_members(ty) {
				if rm.props_len <= 12 && rm.call_sigs_len <= 6 && rm.ctor_sigs_len <= 4
					&& rm.indices_len <= 4 {
					for pi in 0 .. rm.props_len {
						p := c.store.prop_at(rm.props_start + pi)
						if c.type_could_reference_tp_mask(p.prop_type, mask, depth + 1) {
							return true
						}
						if p.has_write()
							&& c.type_could_reference_tp_mask(c.store.prop_write_type(p),
								mask, depth + 1) {
							return true
						}
					}
					for ci in 0 .. rm.call_sigs_len {
						if c.sig_could_reference_tp_mask(c.store.sig_list_at(rm.call_sigs_start + ci),
							mask, depth + 1) {
							return true
						}
					}
					for ci in 0 .. rm.ctor_sigs_len {
						if c.sig_could_reference_tp_mask(c.store.sig_list_at(rm.ctor_sigs_start + ci),
							mask, depth + 1) {
							return true
						}
					}
					for ii in 0 .. rm.indices_len {
						ix := c.store.index_at(rm.indices_start + ii)
						if c.type_could_reference_tp_mask(ix.key_type, mask, depth + 1)
							|| c.type_could_reference_tp_mask(ix.value_type, mask, depth + 1) {
							return true
						}
					}
					return false
				}
			}
			return true
		}
		else {
			return true
		}
	}
}

@[direct_array_access]
fn (c &Checker) type_could_reference_tp_mask_excl(ty mem.TypeId, mask u64, excl &mem.TypeId, excl_n int, depth int) bool {
	if ty == mem.nil_type_id || mask == 0 {
		return false
	}
	if mask == ~u64(0) || depth > 8 {
		return true
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if d.kind == .type_parameter {
		if (mask & (u64(1) << (u32(ty) & 63))) == 0 {
			return false
		}
		return !tp_in_slice(excl, excl_n, ty)
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return false
	}
	match d.kind {
		.union, .intersection, .template_literal {
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.type_could_reference_tp_mask_excl(unsafe { ptr[i] }, mask, excl,
						excl_n, depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.type_could_reference_tp_mask_excl(c.store.type_list_at(d.scalar0 + i),
					mask, excl, excl_n, depth + 1) {
					return true
				}
			}
			return false
		}
		.tuple {
			t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
			if !isnil(t_ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.type_could_reference_tp_mask_excl(unsafe { t_ptr[i].element_type },
						mask, excl, excl_n, depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.type_could_reference_tp_mask_excl(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					mask, excl, excl_n, depth + 1) {
					return true
				}
			}
			return false
		}
		.type_reference {
			if d.type0 == mem.nil_type_id {
				return true
			}
			if (c.store.get_tp_var_bits(d.type0) & 3) != 1 {
				td0 := c.store.get(d.type0)
				if !c.interface_is_top_level(td0.symbol) {
					return true
				}
				is_top_iface := td0.kind == .interface && (td0.object_flags & of_anonymous) == 0
				is_top_alias := (td0.object_flags & of_alias_target) != 0
					&& td0.symbol != nil_global_symbol_id
				is_top_class := td0.kind == .object && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_class) != 0
				is_top_sym_alias := !is_top_alias && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_type_alias) != 0
				if !is_top_iface && !is_top_alias && !is_top_class && !is_top_sym_alias {
					return true
				}
			}
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					if c.type_could_reference_tp_mask_excl(unsafe { ptr[i] }, mask, excl,
						excl_n, depth + 1) {
						return true
					}
				}
				return false
			}
			for i in 0 .. d.scalar1 {
				if c.type_could_reference_tp_mask_excl(c.store.type_list_at(d.scalar0 + i),
					mask, excl, excl_n, depth + 1) {
					return true
				}
			}
			return false
		}
		.index, .string_mapping {
			return c.type_could_reference_tp_mask_excl(d.type0, mask, excl, excl_n,
				depth + 1)
		}
		.indexed_access, .substitution {
			return c.type_could_reference_tp_mask_excl(d.type0, mask, excl, excl_n,
				depth + 1)
				|| c.type_could_reference_tp_mask_excl(d.type1, mask, excl, excl_n, depth + 1)
		}
		.conditional {
			return c.type_could_reference_tp_mask_excl(d.type0, mask, excl, excl_n,
				depth + 1)
				|| c.type_could_reference_tp_mask_excl(d.type1, mask, excl, excl_n, depth + 1)
				|| c.cond_branch_could_reference_tp_mask_excl(d, true, mask, excl, excl_n,
					depth + 1)
				|| c.cond_branch_could_reference_tp_mask_excl(d, false, mask, excl, excl_n,
					depth + 1)
		}
		.interface {
			return !((d.object_flags & of_anonymous) == 0 && c.interface_is_top_level(d.symbol))
		}
		else {
			return true
		}
	}
}

@[direct_array_access; noinline]
fn (c &Checker) sig_could_reference_tp_mask_excl(sig_id mem.SignatureId, mask u64, excl_mapper MapperId, depth int) bool {
	if depth > 8 {
		return true
	}
	base_sig := c.store.get_sig(sig_id)
	if base_sig.is_lazy_shell() || base_sig.type_params_len != 0
		|| base_sig.resolved_ret_type == mem.nil_type_id {
		return true
	}
	mut excl_tps := [16]mem.TypeId{}
	mut excl_n := 0
	if !extract_mapper_sources(c.store, excl_mapper, unsafe { &excl_tps[0] }, mut &excl_n, 0) {
		return true
	}
	if excl_n == 0 {
		return c.sig_could_reference_tp_mask(sig_id, mask, depth)
	}
	excl_ptr := unsafe { &excl_tps[0] }
	if base_sig.this_param_type != mem.nil_type_id
		&& c.type_could_reference_tp_mask_excl(base_sig.this_param_type, mask, excl_ptr,
			excl_n, depth + 1) {
		return true
	}
	for pi in 0 .. base_sig.params_len {
		if c.type_could_reference_tp_mask_excl(c.store.sig_param_at(base_sig.params_start + pi).param_type,
			mask, excl_ptr, excl_n, depth + 1) {
			return true
		}
	}
	if c.type_could_reference_tp_mask_excl(base_sig.resolved_ret_type, mask, excl_ptr,
		excl_n, depth + 1) {
		return true
	}
	if base_sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig_id)
		if c.type_could_reference_tp_mask_excl(spred.target_type, mask, excl_ptr, excl_n,
			depth + 1) {
			return true
		}
	}
	return false
}

@[direct_array_access; noinline]
fn (c &Checker) sig_could_reference_tp_mask(sig_id mem.SignatureId, mask u64, depth int) bool {
	if sig_id == mem.nil_signature_id || mask == 0 {
		return false
	}
	if mask == ~u64(0) || depth > 8 {
		return true
	}
	if depth == 0 && !isnil(unsafe { c.worker_ring() }) {
		sm, exact := c.compute_sig_tp_mask(sig_id, 0)
		if exact {
			return (sm & mask) != 0
		}
	}
	sig := c.store.get_sig(sig_id)
	if sig.is_no_free_tv() || ((c.store.get_sig_tp_var_bits(sig_id) & 3) == 1 && sig.type_params_len == 0) {
		return false
	}
	if sig.is_lazy_shell() {
		base_sig := c.store.get_sig(sig.target)
		if sig.type_params_len > 0 && sig.type_params_start != base_sig.type_params_start {
			for ti in 0 .. sig.type_params_len {
				tp := c.store.type_list_at(sig.type_params_start + ti)
				if (mask & (u64(1) << (u32(tp) & 63))) != 0 {
					return true
				}
				tpd := c.store.get(tp)
				if c.type_could_reference_tp_mask(tpd.type0, mask, depth + 1)
					|| c.type_could_reference_tp_mask(tpd.type1, mask, depth + 1) {
					return true
				}
			}
		}
		if c.mapper_targets_could_reference_tp_mask(sig.mapper, mask, depth + 1) {
			return true
		}
		if (c.store.get_sig_tp_var_bits(sig.target) & 3) == 1 && base_sig.type_params_len == 0 {
			return false
		}
		sm_mask := c.store.mapper_sources_mask(sig.mapper)
		if (sm_mask & mask) == 0 {
			return c.sig_could_reference_tp_mask(sig.target, mask, depth + 1)
		}
		if sig.type_params_len == 0 && !base_sig.is_lazy_shell() && base_sig.type_params_len == 0 {
			return c.sig_could_reference_tp_mask_excl(sig.target, mask, sig.mapper, depth + 1)
		}
		return true
	}
	for ti in 0 .. sig.type_params_len {
		tp := c.store.type_list_at(sig.type_params_start + ti)
		if (mask & (u64(1) << (u32(tp) & 63))) != 0 {
			return true
		}
		tpd := c.store.get(tp)
		if c.type_could_reference_tp_mask(tpd.type0, mask, depth + 1)
			|| c.type_could_reference_tp_mask(tpd.type1, mask, depth + 1) {
			return true
		}
	}
	if sig.this_param_type != mem.nil_type_id
		&& c.type_could_reference_tp_mask(sig.this_param_type, mask, depth + 1) {
		return true
	}
	for pi in 0 .. sig.params_len {
		if c.type_could_reference_tp_mask(c.store.sig_param_at(sig.params_start + pi).param_type,
			mask, depth + 1) {
			return true
		}
	}
	if sig.resolved_ret_type == mem.nil_type_id {
		return true
	}
	if c.type_could_reference_tp_mask(sig.resolved_ret_type, mask, depth + 1) {
		return true
	}
	if sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig_id)
		if c.type_could_reference_tp_mask(spred.target_type, mask, depth + 1) {
			return true
		}
	}
	return false
}

fn (mut c Checker) try_evaluate_structural_infer_conditional(check_t mem.TypeId, extends_t mem.TypeId, true_t mem.TypeId) ?mem.TypeId {
	mut ip_buf := InferParamsBuf{}
	c.collect_infer_type_params_buf(extends_t, mut ip_buf)
	if ip_buf.len == 0 {
		ip_buf.free()
		return none
	}
	infer_params := ip_buf.view()
	mut inf_ctx, inf_pooled := c.acquire_inference_context_ptr(infer_params)
	c.infer_types(mut inf_ctx, check_t, extends_t, false, 0)
	mut mapper := nil_mapper_id
	mut constraints_ok := true
	if infer_params.len <= 8 {
		mut s_inf := [8]mem.TypeId{}
		mut inf_v := ptr_view(unsafe { &s_inf[0] }, infer_params.len)
		c.fill_inferred_types_into(mut inf_ctx, mut inf_v)
		mapper = inf_ctx.mapper
		c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
		for iv in inf_v {
			if iv == mem.nil_type_id {
				ip_buf.free()
				return none
			}
		}
		for i, itp in infer_params {
			con := c.get_constraint_of_type_parameter(itp)
			if con != mem.nil_type_id {
				inst_con := c.instantiate_type(con, mapper)
				if !c.is_type_assignable_to(inf_v[i], inst_con) {
					constraints_ok = false
					break
				}
			}
		}
		ip_buf.free()
	} else {
		inferred := c.get_inferred_types(mut inf_ctx)
		mapper = inf_ctx.mapper
		c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
		for iv in inferred {
			if iv == mem.nil_type_id {
				unsafe {
					inferred.free()
				}
				ip_buf.free()
				return none
			}
		}
		for i, itp in infer_params {
			con := c.get_constraint_of_type_parameter(itp)
			if con != mem.nil_type_id {
				inst_con := c.instantiate_type(con, mapper)
				if !c.is_type_assignable_to(inferred[i], inst_con) {
					constraints_ok = false
					break
				}
			}
		}
		unsafe {
			inferred.free()
		}
		ip_buf.free()
	}
	if !constraints_ok {
		return none
	}
	inst_extends := c.instantiate_type(extends_t, mapper)
	if c.is_type_assignable_to(check_t, inst_extends) {
		return c.instantiate_type(true_t, mapper)
	}
	return none
}

fn (mut c Checker) evaluate_conditional_type(check_t mem.TypeId, extends_t mem.TypeId, true_t mem.TypeId, false_t mem.TypeId) mem.TypeId {
	mut cslot := unsafe { &CondEvalL1Slot(nil) }
	seq0 := c.rules.cycle_seq
	lim0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	if c.store.shared && !c.in_variance_probe {
		ce := c.ensure_cond_eval_l1()
		ch := (u64(u32(check_t)) * u64(0x9e37_79b9_7f4a_7c15)) ^ (u64(u32(extends_t)) * u64(0xbf58_476d_1ce4_e5b9)) ^ (u64(u32(true_t)) * u64(0x94d0_49bb_1331_11eb)) ^ (u64(u32(false_t)) * u64(0x517cc1b727220a95))
		cslot = unsafe { &ce[(ch >> 54) & 1023] }
		if cslot.hit == 1 && cslot.ck == u32(check_t) && cslot.ext == u32(extends_t)
			&& cslot.tt == u32(true_t) && cslot.ft == u32(false_t) {
			return mem.TypeId(cslot.res)
		}
	}
	mut out_res := mem.nil_type_id
	mut have_res := false
	// Collect any `infer R` type parameters inside `extends_t`
	if c.object_could_contain_type_vars(extends_t) {
		ck_d := c.store.get(check_t)
		ext_d := c.store.get(extends_t)
		if !c.type_contains_outer_type_parameter(extends_t) && ck_d.kind == .type_reference
			&& ext_d.kind == .type_reference && ck_d.type0 != mem.nil_type_id
			&& ck_d.type0 == ext_d.type0 && ck_d.scalar1 == ext_d.scalar1 && ck_d.scalar1 > 0 {
			res_fast := c.try_fast_type_ref_infer_conditional(ck_d, ext_d, true_t, false_t,
				nil_mapper_id)
			if res_fast != mem.nil_type_id {
				out_res = res_fast
				have_res = true
			}
		}
		if !have_res {
			mut ip_buf := InferParamsBuf{}
			c.collect_infer_type_params_buf(extends_t, mut ip_buf)
			if ip_buf.len > 0 {
				infer_params := ip_buf.view()
				mut inf_ctx, inf_pooled := c.acquire_inference_context_ptr(infer_params)
				c.infer_types(mut inf_ctx, check_t, extends_t, false, 0)
				mapper := c.compute_inferred_mapper(mut inf_ctx)
				c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
				ip_buf.free()
				inst_extends := c.instantiate_type(extends_t, mapper)
				if c.is_type_assignable_to(check_t, inst_extends) {
					out_res = c.instantiate_type(true_t, mapper)
				} else {
					out_res = false_t
				}
				have_res = true
			} else {
				ip_buf.free()
			}
		}
	}
	if !have_res {
		if c.is_type_assignable_to(check_t, extends_t) {
			out_res = true_t
		} else {
			out_res = false_t
		}
	}
	if !isnil(cslot) && out_res != mem.nil_type_id && out_res != c.store.error_type
		&& out_res != c.store.resolving_type && c.rules.cycle_seq == seq0
		&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
		cslot.ck = u32(check_t)
		cslot.ext = u32(extends_t)
		cslot.tt = u32(true_t)
		cslot.ft = u32(false_t)
		cslot.res = u32(out_res)
		cslot.hit = 1
	}
	return out_res
}

fn (mut c Checker) try_get_resolving_type_ref_prop(ty mem.TypeId, atom mem.AtomId) ?PropertyInfo {
	if ty == mem.nil_type_id || atom == mem.empty_atom_id {
		return none
	}
	if p := c.find_resolving_tr_prop(ty, atom) {
		return p
	}
	d := c.store.get(ty)
	if d.kind != .type_reference || d.type0 == mem.nil_type_id || d.scalar1 == 0 {
		return none
	}
	target := d.type0
	if c.resolving_members.contains(u64(target)) {
		return none
	}
	t_rm := c.store.get_members(target) or { return none }
	p := c.store.find_property_in_members(t_rm, atom) or { return none }
	cache_key := (u64(u32(ty)) << 32) | u64(atom)
	if c.resolving_lazy_props.contains(cache_key) {
		return none
	}
	c.resolving_lazy_props.set(cache_key, 1)
	lm_id := c.store.get_lazy_members_id(ty)
	lm_ptr := if lm_id != 0 {
		c.store.lazy_members.get(lm_id)
	} else {
		unsafe { &LazyMembers(nil) }
	}
	mapper := if !isnil(lm_ptr) && lm_ptr.mapper != nil_mapper_id {
		lm_ptr.mapper
	} else {
		args := c.store.type_list_slice(d.scalar0, d.scalar1)
		tp_list := c.get_type_parameters_of_type(target)
		target_this := c.get_this_type_if_present(target) or { mem.nil_type_id }
		if (tp_list.len == 0 && target_this == mem.nil_type_id) || args.len == 0 {
			c.resolving_lazy_props.delete(cache_key)
			return p
		}
		c.build_type_ref_mapper(ty, target, args, tp_list, target_this)
	}
	pt := c.instantiate_type(p.prop_type, mapper)
	p_wt := c.store.prop_write_type(p)
	wt := if p_wt == p.prop_type {
		pt
	} else {
		c.instantiate_type(p_wt, mapper)
	}
	c.resolving_lazy_props.delete(cache_key)
	return c.store.with_prop_types(p, pt, wt)
}

struct InferParamsBuf {
mut:
	items [8]mem.TypeId
	heap  []mem.TypeId
	len   int
}

@[inline]
fn (mut b InferParamsBuf) clear() {
	b.len = 0
	if b.heap.len > 0 {
		b.heap.clear()
	}
}

@[inline]
fn (b &InferParamsBuf) view() []mem.TypeId {
	if b.len <= 8 {
		return if b.len == 0 {
			empty_view[mem.TypeId]()
		} else {
			ptr_view(unsafe { &b.items[0] }, b.len)
		}
	}
	return b.heap
}

@[inline]
fn (mut b InferParamsBuf) free() {
	if b.len > 8 {
		unsafe {
			b.heap.free()
		}
	}
}

@[inline]
fn (mut b InferParamsBuf) push_unique(ty mem.TypeId) {
	if b.len <= 8 {
		for i in 0 .. b.len {
			if b.items[i] == ty {
				return
			}
		}
		if b.len < 8 {
			b.items[b.len] = ty
			b.len++
			return
		}
		b.heap = []mem.TypeId{cap: 16}
		for i in 0 .. 8 {
			b.heap << b.items[i]
		}
		b.heap << ty
		b.len = 9
		return
	}
	if !slice_has_type_id(b.heap, ty) {
		b.heap << ty
		b.len++
	}
}

@[noinline]
fn (mut c Checker) collect_infer_type_params_buf(ty mem.TypeId, mut out InferParamsBuf) {
	c.infer_seen_scratch.clear()
	mappers := [8]MapperId{}
	c.collect_infer_type_params_buf_stack(ty, unsafe { &mappers[0] }, 0, mut out, 0)
}

fn (mut c Checker) collect_infer_type_params(ty mem.TypeId, mut out []mem.TypeId, _depth int) {
	mut ip_buf := InferParamsBuf{}
	c.infer_seen_scratch.clear()
	mappers := [8]MapperId{}
	c.collect_infer_type_params_buf_stack(ty, unsafe { &mappers[0] }, 0, mut ip_buf, 0)
	for tp in ip_buf.view() {
		if !slice_has_type_id(out, tp) {
			out << tp
		}
	}
	ip_buf.free()
}

fn (mut c Checker) collect_infer_type_params_buf_stack(ty mem.TypeId, mappers &MapperId, m_len int, mut out InferParamsBuf, depth int) {
	if depth > 24 || ty == mem.nil_type_id {
		return
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return
	}
	if m_len == 0 {
		tv_bits := c.store.get_tp_var_bits(ty)
		if (tv_bits & 3) == 1 || (tv_bits & 12) == 4 {
			return
		}
		if d.kind == .type_parameter {
			if (d.extra_u8 & 1) != 0 {
				out.push_unique(ty)
			}
			return
		}
	}
	mut mtag := u64(0)
	if m_len == 1 {
		mtag = u64(unsafe { mappers[0] })
	} else if m_len > 1 {
		mut h := u64(0x9e3779b97f4a7c15)
		for mi in 0 .. m_len {
			h ^= u64(unsafe { mappers[mi] }) + u64(0x9e3779b97f4a7c15) + (h << 6) + (h >> 2)
		}
		mtag = (h & u64(0x7fff_ffff)) | u64(0x8000_0000)
	}
	seen_k := (u64(ty) << 32) | mtag
	if c.infer_seen_scratch.contains(seen_k) {
		return
	}
	c.infer_seen_scratch.set(seen_k, 1)
	if d.kind == .type_parameter {
		if m_len > 0 {
			mut cur_tp := ty
			for mi := m_len - 1; mi >= 0; mi-- {
				mapped := c.store.map_type_param(unsafe { mappers[mi] }, cur_tp)
				if mapped != cur_tp {
					if c.store.kind(mapped) == .type_parameter && mi > 0 {
						cur_tp = mapped
						continue
					}
					c.collect_infer_type_params_buf_stack(mapped, mappers, mi, mut out,
						depth + 1)
					return
				}
			}
			if cur_tp != ty {
				c.collect_infer_type_params_buf_stack(cur_tp, mappers, 0, mut out, depth + 1)
				return
			}
		}
		if (d.extra_u8 & 1) != 0 {
			out.push_unique(ty)
		}
		return
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference
		|| d.kind == .template_literal {
		ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
		if !isnil(ptr) {
			for i in 0 .. int(d.scalar1) {
				m := unsafe { ptr[i] }
				c.collect_infer_type_params_buf_stack(m, mappers, m_len, mut out, depth + 1)
			}
		} else {
			for i in 0 .. d.scalar1 {
				m := mem.TypeId(*c.store.type_lists.get(d.scalar0 + i))
				c.collect_infer_type_params_buf_stack(m, mappers, m_len, mut out, depth + 1)
			}
		}
	} else if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			e := c.store.tuple_elems.get(d.scalar0 + i)
			c.collect_infer_type_params_buf_stack(e.element_type, mappers, m_len, mut out,
				depth + 1)
		}
	} else if d.kind == .string_mapping {
		c.collect_infer_type_params_buf_stack(d.type0, mappers, m_len, mut out, depth + 1)
	} else if (d.flags & tf_object) != 0
		&& (d.kind != .interface || (d.object_flags & of_anonymous) != 0) {
		if (d.object_flags & of_single_signature_type) != 0 {
			sid := mem.SignatureId(d.scalar0)
			if sid != mem.nil_signature_id {
				sig := c.store.get_sig(sid)
				mut next_mappers := [8]MapperId{}
				mut next_ptr := unsafe { mappers }
				mut next_len := m_len
				if sig.is_lazy_shell() && sig.mapper != nil_mapper_id {
					for mi in 0 .. m_len {
						next_mappers[mi] = unsafe { mappers[mi] }
					}
					if next_len < 8 {
						next_mappers[next_len] = sig.mapper
						next_len++
					}
					next_ptr = unsafe { &next_mappers[0] }
				}
				for j in 0 .. sig.params_len {
					sp := c.store.sig_params.get(sig.params_start + j)
					c.collect_infer_type_params_buf_stack(sp.param_type, next_ptr, next_len,
						mut out, depth + 1)
				}
				c.collect_infer_type_params_buf_stack(sig.resolved_ret_type, next_ptr, next_len,
					mut out, depth + 1)
				if sig.has_type_predicate() {
					spred := c.get_sig_predicate(sid)
					if spred.target_type != mem.nil_type_id {
						c.collect_infer_type_params_buf_stack(spred.target_type, next_ptr,
							next_len, mut out, depth + 1)
					}
				}
			}
			return
		}
		if rm := c.store.get_members(ty) {
			for i in 0 .. rm.props_len {
				p := c.store.props.get(rm.props_start + i)
				c.collect_infer_type_params_buf_stack(p.prop_type, mappers, m_len, mut out,
					depth + 1)
			}
			mut next_mappers := [8]MapperId{}
			for i in 0 .. rm.call_sigs_len {
				sid := mem.SignatureId(*c.store.sig_lists.get(rm.call_sigs_start + i))
				sig := c.store.get_sig(sid)
				mut next_ptr := unsafe { mappers }
				mut next_len := m_len
				if sig.is_lazy_shell() && sig.mapper != nil_mapper_id {
					for mi in 0 .. m_len {
						next_mappers[mi] = unsafe { mappers[mi] }
					}
					if next_len < 8 {
						next_mappers[next_len] = sig.mapper
						next_len++
					}
					next_ptr = unsafe { &next_mappers[0] }
				}
				for j in 0 .. sig.params_len {
					sp := c.store.sig_params.get(sig.params_start + j)
					c.collect_infer_type_params_buf_stack(sp.param_type, next_ptr, next_len,
						mut out, depth + 1)
				}
				c.collect_infer_type_params_buf_stack(sig.resolved_ret_type, next_ptr, next_len,
					mut out, depth + 1)
			}
			for i in 0 .. rm.ctor_sigs_len {
				sid := mem.SignatureId(*c.store.sig_lists.get(rm.ctor_sigs_start + i))
				sig := c.store.get_sig(sid)
				mut next_ptr := unsafe { mappers }
				mut next_len := m_len
				if sig.is_lazy_shell() && sig.mapper != nil_mapper_id {
					for mi in 0 .. m_len {
						next_mappers[mi] = unsafe { mappers[mi] }
					}
					if next_len < 8 {
						next_mappers[next_len] = sig.mapper
						next_len++
					}
					next_ptr = unsafe { &next_mappers[0] }
				}
				for j in 0 .. sig.params_len {
					sp := c.store.sig_params.get(sig.params_start + j)
					c.collect_infer_type_params_buf_stack(sp.param_type, next_ptr, next_len,
						mut out, depth + 1)
				}
				c.collect_infer_type_params_buf_stack(sig.resolved_ret_type, next_ptr, next_len,
					mut out, depth + 1)
			}
			for i in 0 .. rm.indices_len {
				ix := c.store.index_at(rm.indices_start + i)
				c.collect_infer_type_params_buf_stack(ix.value_type, mappers, m_len, mut out,
					depth + 1)
			}
		}
	}
}

fn (mut c Checker) evaluate_string_mapping(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind != .string_mapping {
		return ty
	}
	arg := d.type0
	kind := unsafe { StringMappingKind(u8(d.scalar0)) }
	if (c.store.flags(arg) & tf_union) != 0 {
		members := c.get_union_members(arg)
		mut mapped := []mem.TypeId{cap: members.len}
		for m in members {
			mapped << c.apply_string_mapping(kind, m)
		}
		return c.get_union_type(mapped)
	}
	return c.apply_string_mapping(kind, arg)
}

fn (mut c Checker) apply_string_mapping(kind StringMappingKind, arg mem.TypeId) mem.TypeId {
	if (c.store.flags(arg) & tf_union) != 0 {
		members := c.get_union_members(arg)
		mut mapped := []mem.TypeId{cap: members.len}
		for m in members {
			mapped << c.apply_string_mapping(kind, m)
		}
		return c.get_union_type(mapped)
	}
	if (c.store.flags(arg) & tf_string_literal) != 0 {
		txt := c.atom_text(mem.AtomId(c.store.get(arg).scalar0))
		transformed := match kind {
			.uppercase { txt.to_upper() }
			.lowercase { txt.to_lower() }
			.capitalize {
				if txt.len > 0 { txt[..1].to_upper() + txt[1..] } else { txt }
			}
			.uncapitalize {
				if txt.len > 0 { txt[..1].to_lower() + txt[1..] } else { txt }
			}
		}
		return c.store.get_string_literal_type(transformed, false)
	}
	ad := c.store.get(arg)
	if ad.kind == .string_mapping {
		inner_kind := unsafe { StringMappingKind(u8(ad.scalar0)) }
		inner_arg := ad.type0
		match kind {
			.uppercase {
				return c.store.get_string_mapping_type_raw(.uppercase, inner_arg)
			}
			.lowercase {
				return c.store.get_string_mapping_type_raw(.lowercase, inner_arg)
			}
			.capitalize {
				if inner_kind == .uppercase {
					return arg
				}
				if inner_kind == .capitalize || inner_kind == .uncapitalize {
					return c.store.get_string_mapping_type_raw(.capitalize, inner_arg)
				}
			}
			.uncapitalize {
				if inner_kind == .lowercase {
					return arg
				}
				if inner_kind == .capitalize || inner_kind == .uncapitalize {
					return c.store.get_string_mapping_type_raw(.uncapitalize, inner_arg)
				}
			}
		}
	}
	return c.store.get_string_mapping_type_raw(kind, arg)
}

// ============================================================================
// Type & Signature Instantiation
// ============================================================================

fn (mut c Checker) get_index_type_cached(ty mem.TypeId, index_flags IndexFlags) mem.TypeId {
	key := (u64(ty) << 32) | u64(index_flags)
	if cached := c.index_type_l1.get(key) {
		return cached
	}
	res := c.store.get_index_type_raw(ty, index_flags)
	c.index_type_l1.set(key, res)
	return res
}

fn (mut c Checker) get_indexed_access_type_cached(obj mem.TypeId, idx mem.TypeId, access_flags AccessFlags) mem.TypeId {
	base_key := (u64(obj) << 32) | u64(idx)
	if access_flags == acc_none {
		if cached := c.indexed_access_l1.get(base_key) {
			cd := c.store.get(cached)
			if cd.type0 == obj && cd.type1 == idx && cd.scalar0 == 0 {
				return cached
			}
		}
		mut res := c.store.get_indexed_access_type_raw(obj, idx, acc_none)
		if c.store.get(res).scalar0 != 0 {
			res = c.store.alloc_raw_type(TypeData{
				flags:   tf_indexed_access
				kind:    .indexed_access
				type0:   obj
				type1:   idx
				scalar0: 0
			})
		}
		c.indexed_access_l1.set(base_key, res)
		return res
	}
	fkey := base_key ^ (u64(access_flags) * u64(0x9e37_79b9_7f4a_7c15))
	if cached := c.indexed_access_l1.get(fkey) {
		cd := c.store.get(cached)
		if cd.type0 == obj && cd.type1 == idx && cd.scalar0 == u32(access_flags) {
			return cached
		}
	}
	res := c.store.alloc_raw_type(TypeData{
		flags:   tf_indexed_access
		kind:    .indexed_access
		type0:   obj
		type1:   idx
		scalar0: u32(access_flags)
	})
	c.indexed_access_l1.set(fkey, res)
	return res
}

@[inline]
fn inst_l1_get(slots &InstL1Slot, mask u64, key u64) u32 {
	slot := unsafe { &slots[fast_mix64(key) & mask] }
	if slot.k0 == key && slot.v0 != 0 {
		return slot.v0
	}
	if slot.k1 == key && slot.v1 != 0 {
		return slot.v1
	}
	return 0
}

@[inline]
fn inst_l1_put(slots &InstL1Slot, mask u64, key u64, val u32) {
	mut mslot := unsafe { &slots[fast_mix64(key) & mask] }
	if mslot.k0 == key || mslot.v0 == 0 {
		mslot.k0 = key
		mslot.v0 = val
	} else if mslot.k1 == key || mslot.v1 == 0 {
		mslot.k1 = key
		mslot.v1 = val
	} else if (mslot.turn & 1) == 0 {
		mslot.k0 = key
		mslot.v0 = val
		mslot.turn = 1
	} else {
		mslot.k1 = key
		mslot.v1 = val
		mslot.turn = 0
	}
}

struct RelCycleGate {
	wc    &WorkerShadowCache
	nrel0 u32
	seq0  u32
	lim0  u32
	dseq0 u32
	ok0   bool
}

@[inline]
fn (mut c Checker) begin_rel_cycle_gate() RelCycleGate {
	ok0 := c.rel_scratch_used == 0 && c.resolving_declared_symbols.count() == 0
		&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
	mut wc := unsafe { c.store.get_worker_cycle_cache(c.worker_id) }
	if ok0 && isnil(wc) && c.worker_id >= 0 && c.worker_id < 64 {
		wc = c.store.ensure_worker_shadow_cache(c.worker_id) or {
			unsafe { &WorkerShadowCache(nil) }
		}
	}
	return RelCycleGate{
		wc:    wc
		nrel0: if !isnil(wc) { wc.non_rel_seq } else { u32(0) }
		seq0:  c.rules.cycle_seq
		lim0:  c.rules.limit_seq
		dseq0: c.def_cycle_seq
		ok0:   ok0 && !isnil(wc)
	}
}

@[inline]
fn (g RelCycleGate) is_cycle_ok(c &Checker) bool {
	if c.rules.limit_seq != g.lim0 || c.def_cycle_seq != g.dseq0 || c.rules.cycle_seq != g.seq0 {
		return false
	}
	if !isnil(g.wc) {
		return g.wc.non_rel_seq == g.nrel0
	}
	wc_after := unsafe { c.store.get_worker_cycle_cache(c.worker_id) }
	return isnil(wc_after) || wc_after.non_rel_seq == g.nrel0
}

@[inline]
fn (mut c Checker) note_non_rel_cycle() {
	mut wc := unsafe { c.store.get_worker_cycle_cache(c.worker_id) }
	if !isnil(wc) {
		wc.non_rel_seq++
	}
}

@[inline]
fn (c &Checker) get_active_inst(ikey u64) ?mem.TypeId {
	n := if c.inst_stack_len < 8 { c.inst_stack_len } else { 8 }
	for i := n - 1; i >= 0; i-- {
		if c.inst_active_keys[i] == ikey {
			return c.inst_active_vals[i]
		}
	}
	if c.inst_stack_len > 8 {
		return c.active_instantiations.get(ikey)
	}
	return none
}

@[noinline]
fn (mut c Checker) push_active_inst_spill(ikey u64, val mem.TypeId) {
	c.active_instantiations.set(ikey, val)
}

@[noinline]
fn (mut c Checker) pop_active_inst_spill(ikey u64) {
	c.active_instantiations.delete(ikey)
}

@[inline]
fn (mut c Checker) push_active_inst(ikey u64, val mem.TypeId) {
	if c.inst_stack_len < 8 {
		c.inst_active_keys[c.inst_stack_len] = ikey
		c.inst_active_vals[c.inst_stack_len] = val
	} else {
		c.push_active_inst_spill(ikey, val)
	}
	c.inst_stack_len++
	_ = c.rules.push_cycle_frame(cycle_tag_inst, ikey, 0)
}

@[inline]
fn (mut c Checker) push_active_inst_update(ikey u64, val mem.TypeId) {
	n := if c.inst_stack_len < 8 { c.inst_stack_len } else { 8 }
	for i := n - 1; i >= 0; i-- {
		if c.inst_active_keys[i] == ikey {
			c.inst_active_vals[i] = val
			return
		}
	}
	if c.inst_stack_len > 8 {
		c.push_active_inst_spill(ikey, val)
	}
}

@[inline]
fn (mut c Checker) pop_active_inst(ikey u64) {
	c.rules.pop_cycle_frame(true, cycle_tag_inst, ikey)
	c.inst_stack_len--
	if c.inst_stack_len >= 8 {
		c.pop_active_inst_spill(ikey)
	}
}

@[inline]
fn (c &Checker) get_active_sig_inst(skey u64) ?mem.SignatureId {
	n := if c.sig_inst_stack_len < 8 { c.sig_inst_stack_len } else { 8 }
	for i := n - 1; i >= 0; i-- {
		if c.sig_inst_active_keys[i] == skey {
			return mem.SignatureId(c.sig_inst_active_ids[i])
		}
	}
	if c.sig_inst_stack_len > 8 {
		return c.active_sig_insts.get(skey)
	}
	return none
}

@[inline]
fn (c &Checker) active_sig_reentry_count(sig_id mem.SignatureId) u8 {
	n := if c.sig_inst_stack_len < 8 { c.sig_inst_stack_len } else { 8 }
	mut cnt := u8(0)
	sid_u := u32(sig_id)
	for i := 0; i < n; i++ {
		if c.sig_inst_active_ids[i] == sid_u {
			cnt++
		}
	}
	if c.sig_inst_stack_len > 8 {
		cnt += c.active_sig_inst_ids.get_or_default(u64(sig_id), 0)
	}
	return cnt
}

@[inline]
fn (mut c Checker) push_active_sig_inst(skey u64, sig_id mem.SignatureId, _reentry u8) {
	if c.sig_inst_stack_len < 8 {
		c.sig_inst_active_keys[c.sig_inst_stack_len] = skey
		c.sig_inst_active_ids[c.sig_inst_stack_len] = u32(sig_id)
	} else {
		c.active_sig_insts.set(skey, sig_id)
		ov := c.active_sig_inst_ids.get_or_default(u64(sig_id), 0)
		c.active_sig_inst_ids.set(u64(sig_id), ov + 1)
	}
	c.sig_inst_stack_len++
	_ = c.rules.push_cycle_frame(cycle_tag_sig, skey, u32(sig_id))
}

@[inline]
fn (mut c Checker) pop_active_sig_inst(skey u64, sig_id mem.SignatureId, _reentry u8) {
	c.rules.pop_cycle_frame(true, cycle_tag_sig, skey)
	c.sig_inst_stack_len--
	if c.sig_inst_stack_len >= 8 {
		c.active_sig_insts.delete(skey)
		ov := c.active_sig_inst_ids.get_or_default(u64(sig_id), 0)
		if ov <= 1 {
			c.active_sig_inst_ids.delete(u64(sig_id))
		} else {
			c.active_sig_inst_ids.set(u64(sig_id), ov - 1)
		}
	}
}

@[noinline]
fn (mut c Checker) refresh_last_inst_mapper(mapper MapperId) u64 {
	c.last_inst_mapper = mapper
	md := c.store.mappers.get_unchecked(u32(mapper))
	c.last_inst_src_mask = md.sources_mask
	if md.kind() == .simple {
		c.last_inst_kind = 1
		c.last_inst_simple_src = md.val0()
		c.last_inst_simple_dst = md.val1
	} else {
		c.last_inst_kind = 0
	}
	return md.sources_mask
}

pub fn (mut c Checker) instantiate_type(ty mem.TypeId, mapper MapperId) mem.TypeId {
	if ty == mem.nil_type_id || mapper == nil_mapper_id {
		return ty
	}
	d0 := c.store.get(ty)
	if (d0.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return ty
	}
	if d0.kind == .type_parameter {
		sources_mask := if mapper == c.last_inst_mapper {
			c.last_inst_src_mask
		} else {
			c.refresh_last_inst_mapper(mapper)
		}
		if sources_mask == 0 {
			return ty
		}
		if c.last_inst_kind == 1 {
			return if u32(ty) == c.last_inst_simple_src {
				mem.TypeId(c.last_inst_simple_dst)
			} else {
				ty
			}
		}
		if sources_mask != ~u64(0) && (sources_mask & (u64(1) << (u32(ty) & 63))) == 0 {
			return ty
		}
		return c.store.map_type_param(mapper, ty)
	}
	ib := d0.extra_u8 >> 4
	tv_bits := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv_bits & 1) != 0 && (tv_bits & 2) == 0 {
		return ty
	}
	ikey := (u64(ty) << 32) | u64(mapper)
	if !isnil(c.inst_l1) {
		hit := inst_l1_get(c.inst_l1, c.inst_l1_mask, ikey)
		if hit != 0 {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.inst_l1_hits++
				}
			}
			return mem.TypeId(hit)
		}
	}
	return c.instantiate_type_slow(ty, mapper, d0, tv_bits, ikey)
}

@[inline]
fn (mut c Checker) instantiate_elem_with_mask(ty mem.TypeId, mapper MapperId, sources_mask u64) mem.TypeId {
	if ty == mem.nil_type_id || sources_mask == 0 {
		return ty
	}
	d0 := c.store.get(ty)
	if (d0.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return ty
	}
	if d0.kind == .type_parameter {
		if sources_mask != ~u64(0) && (sources_mask & (u64(1) << (u32(ty) & 63))) == 0 {
			return ty
		}
		if mapper == c.last_inst_mapper && c.last_inst_kind == 1 {
			return if u32(ty) == c.last_inst_simple_src {
				mem.TypeId(c.last_inst_simple_dst)
			} else {
				ty
			}
		}
		return c.store.map_type_param(mapper, ty)
	}
	ib := d0.extra_u8 >> 4
	tv_bits := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv_bits & 1) != 0 && (tv_bits & 2) == 0 {
		return ty
	}
	ikey := (u64(ty) << 32) | u64(mapper)
	if !isnil(c.inst_l1) {
		hit := inst_l1_get(c.inst_l1, c.inst_l1_mask, ikey)
		if hit != 0 {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.inst_l1_hits++
				}
			}
			return mem.TypeId(hit)
		}
	}
	return c.instantiate_type_slow(ty, mapper, d0, tv_bits, ikey)
}

@[direct_array_access; noinline]
fn (mut c Checker) try_mark_concrete_inst_ty(ty mem.TypeId, d0 &TypeData, ikey u64) bool {
	if d0.kind == .interface && (d0.object_flags & of_anonymous) == 0 {
		if c.interface_is_top_level(d0.symbol) {
			c.store.set_tp_var_bits(ty, 5)
		}
		if !isnil(c.inst_l1) {
			inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(ty))
		}
		return true
	}
	if d0.type0 != mem.nil_type_id && d0.kind == .type_reference && d0.scalar1 >= 1
		&& d0.scalar1 <= 16 {
		td0 := c.store.get(d0.type0)
		if td0.kind == .interface && (td0.object_flags & of_alias_target) == 0 {
			mut td0_bits := c.store.get_tp_var_bits(d0.type0)
			if (td0_bits & 1) == 0 && (td0.object_flags & of_anonymous) == 0
				&& c.interface_is_top_level(td0.symbol) {
				c.store.set_tp_var_bits(d0.type0, 5)
				td0_bits = 5
			}
			if (td0_bits & 3) == 1 {
				mut all_conc := true
				mut all_no_any := (td0_bits & 12) == 4
				for ai in 0 .. d0.scalar1 {
					ta := c.store.type_list_at(d0.scalar0 + ai)
					ta_bits := c.store.get_tp_var_bits(ta)
					if (ta_bits & 3) != 1 {
						all_conc = false
						break
					}
					if (ta_bits & 12) != 4 {
						all_no_any = false
					}
				}
				if all_conc {
					c.store.set_tp_var_bits(ty, if all_no_any { u8(5) } else { u8(1) })
					if !isnil(c.inst_l1) {
						inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(ty))
					}
					return true
				}
			}
		}
	} else if d0.kind in [.object, .union, .intersection, .tuple, .type_reference] {
		if !c.object_could_contain_free_type_vars(ty) {
			if !isnil(c.inst_l1) {
				inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(ty))
			}
			return true
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) mapper_disjoint_fallback(ty mem.TypeId, mapper MapperId) bool {
	mut m_tps := [16]mem.TypeId{}
	mut m_n := 0
	return extract_mapper_sources(c.store, mapper, unsafe { &m_tps[0] }, mut &m_n, 0)
		&& (m_n == 0 || !c.type_could_reference_any_tp(ty, unsafe { &m_tps[0] }, m_n, 0))
}

@[noinline]
fn (mut c Checker) instantiate_limit_error(depth_limit bool) mem.TypeId {
	c.rules.note_limit()
	if depth_limit {
		c.error_at_node(mem.nil_node_id, 2589)
	}
	return c.store.error_type
}

@[inline]
fn (c &Checker) is_elem_trivially_disjoint(el mem.TypeId, sources_mask u64) bool {
	ed := c.store.get(el)
	if (ed.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	if ed.kind == .type_parameter {
		return sources_mask != ~u64(0) && (sources_mask & (u64(1) << (u32(el) & 63))) == 0
	}
	ib := ed.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(el) }
	return (tv & 3) == 1
}

@[inline]
fn (mut c Checker) cache_instantiation_local(ikey u64, ty mem.TypeId) mem.TypeId {
	c.instantiation_cache.set(ikey, ty)
	if !isnil(c.inst_l1) {
		inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(ty))
	}
	return ty
}

@[inline]
fn test_and_set_ring_bit(bits &u64, bit_mask u64, key u64) bool {
	h := (key ^ (key >> 29)) * u64(0x9e37_79b9_7f4a_7c15)
	idx := (h >> 32) & bit_mask
	widx := idx >> 6
	bmask := u64(1) << (idx & 63)
	unsafe {
		w := bits[widx]
		if (w & bmask) != 0 {
			return true
		}
		mut pw := bits + widx
		*pw = w | bmask
		return false
	}
}

@[noinline]
fn (mut c Checker) cache_instantiation_result(ikey u64, res mem.TypeId, publish_shared bool) mem.TypeId {
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.cache_inst_calls++
		}
	}
	mut final_res := res
	mut did_pub := false
	if publish_shared && c.store.shared && !c.store.disable_selective_shared_inst {
		m_id := u32(ikey)
		if m_id == 0 || c.store.mappers.get(m_id).kind() != .function {
			final_res = mem.TypeId(c.store.shared_inst_cache.insert_or_get(ikey, u32(res)))
			did_pub = true
		}
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			if did_pub {
				pw.cache_inst_shared_publishes++
			} else {
				pw.cache_inst_local_only++
			}
		}
	}
	_ = did_pub
	c.instantiation_cache.set(ikey, final_res)
	if !isnil(c.inst_l1) {
		inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(final_res))
	}
	return final_res
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_union_2_slow(ty mem.TypeId, d0 &TypeData, tv_bits u8, mapper MapperId, sources_mask u64, ikey u64) mem.TypeId {
	u0 := c.store.type_list_at(d0.scalar0)
	u1 := c.store.type_list_at(d0.scalar0 + 1)
	seq0 := c.rules.cycle_seq
	lim0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	nu0 := c.instantiate_elem_with_mask(u0, mapper, sources_mask)
	nu1 := c.instantiate_elem_with_mask(u1, mapper, sources_mask)
	if nu0 == u0 && nu1 == u1 {
		if c.rules.cycle_seq == seq0 && c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
			if (tv_bits & 1) == 0 {
				b0 := c.store.known_tp_var_mask(u0)
				b1 := c.store.known_tp_var_mask(u1)
				if (b0 & 3) == 1 && (b1 & 3) == 1 {
					c.store.set_tp_var_bits(ty, if (b0 & 12) == 4 && (b1 & 12) == 4 {
						u8(5)
					} else {
						u8(1)
					})
				}
			}
			return c.cache_instantiation_local(ikey, ty)
		}
		if !isnil(c.inst_l1) {
			inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(ty))
		}
		return ty
	}
	res_u := c.get_union_type_2(nu0, nu1)
	if res_u != c.store.error_type && res_u != c.store.resolving_type
		&& c.rules.cycle_seq == seq0 && c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
		return c.cache_instantiation_local(ikey, res_u)
	}
	return res_u
}

@[noinline]
fn (mut c Checker) create_tr_1to3_fast(target mem.TypeId, a0 mem.TypeId, a1 mem.TypeId, a2 mem.TypeId, n u32) mem.TypeId {
	mut tr_buf := [3]mem.TypeId{}
	tr_buf[0] = a0
	tr_buf[1] = a1
	tr_buf[2] = a2
	return c.create_type_reference_fast(target, ptr_view(unsafe { &tr_buf[0] }, int(n)))
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_tr_1to3_slow(ty mem.TypeId, d0 &TypeData, mapper MapperId, sources_mask u64, ikey u64, a0 mem.TypeId, a1 mem.TypeId, a2 mem.TypeId) mem.TypeId {
	if c.get_active_inst(ikey) != none {
		return mem.nil_type_id
	}
	c.local_inst_count++
	if c.instantiation_depth == 0 {
		c.current_inst_count = 0
		c.inst_budget_resets = 0
		c.top_inst_start = c.local_inst_count
	}
	if c.current_inst_count > max_instantiation_count {
		return c.instantiate_limit_error(false)
	}
	if c.instantiation_depth >= max_instantiation_depth {
		return c.instantiate_limit_error(true)
	}
	c.current_inst_count++
	c.instantiation_depth++
	seq0 := c.rules.cycle_seq
	lim0 := c.rules.limit_seq
	dseq0 := c.def_cycle_seq
	c.push_active_inst(ikey, ty)
	na0 := c.instantiate_elem_with_mask(a0, mapper, sources_mask)
	na1 := if d0.scalar1 >= 2 {
		c.instantiate_elem_with_mask(a1, mapper, sources_mask)
	} else {
		mem.nil_type_id
	}
	na2 := if d0.scalar1 == 3 {
		c.instantiate_elem_with_mask(a2, mapper, sources_mask)
	} else {
		mem.nil_type_id
	}
	c.pop_active_inst(ikey)
	c.instantiation_depth--
	res_tr := if na0 == a0 && na1 == a1 && na2 == a2 {
		ty
	} else {
		c.create_tr_1to3_fast(d0.type0, na0, na1, na2, d0.scalar1)
	}
	if res_tr != c.store.error_type && res_tr != c.store.resolving_type && c.rules.cycle_seq == seq0
		&& c.rules.limit_seq == lim0 && c.def_cycle_seq == dseq0 {
		return c.cache_instantiation_local(ikey, res_tr)
	}
	return res_tr
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_type_slow(ty mem.TypeId, mapper MapperId, d0 &TypeData, tv_bits u8, ikey u64) mem.TypeId {
	sources_mask := if mapper == c.last_inst_mapper {
		c.last_inst_src_mask
	} else {
		c.refresh_last_inst_mapper(mapper)
	}
	if sources_mask == 0 {
		if !isnil(c.inst_l1) {
			inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(ty))
		}
		return ty
	}
	if sources_mask != ~u64(0) {
		pm := c.store.get_tp_mask_shared(ty)
		if pm != 0 && (pm & sources_mask) == 0 {
			if !isnil(c.inst_l1) {
				inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(ty))
			}
			return ty
		}
	}
	if cached := c.instantiation_cache.get(ikey) {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.inst_local_hits++
			}
		}
		mut final_cached := cached
		if c.store.shared && cached != ty {
			m_id := u32(ikey)
			if m_id == 0 || c.store.mappers.get(m_id).kind() != .function {
				ring := unsafe { c.worker_ring() }
				if isnil(ring)
					|| !test_and_set_ring_bit(unsafe { &ring.promoted_inst_bits[0] },
						promoted_inst_mask, ikey) {
					canon := mem.TypeId(c.store.shared_inst_cache.insert_or_get(ikey, u32(cached)))
					if canon != cached {
						final_cached = canon
						c.instantiation_cache.set(ikey, canon)
					}
				}
			}
		}
		if !isnil(c.inst_l1) {
			inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(final_cached))
		}
		return final_cached
	}
	if (tv_bits & 1) == 0 {
		if c.try_mark_concrete_inst_ty(ty, d0, ikey) {
			return ty
		}
	} else if d0.kind == .interface && (d0.object_flags & of_anonymous) == 0 {
		if !isnil(c.inst_l1) {
			inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, u32(ty))
		}
		return ty
	}
	if d0.kind == .union && d0.scalar1 == 2 && c.instantiation_depth < max_instantiation_depth - 2
		&& c.current_inst_count + 4 <= max_instantiation_count {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.inst_union2_cnt++
			}
		}
		return c.instantiate_union_2_slow(ty, d0, tv_bits, mapper, sources_mask, ikey)
	}
	if d0.kind == .type_reference && d0.scalar1 >= 1 && d0.scalar1 <= 3
		&& d0.type0 != mem.nil_type_id && c.instantiation_depth < max_instantiation_depth - 2
		&& c.current_inst_count + 4 <= max_instantiation_count {
		td0_fast := c.store.get(d0.type0)
		// Bit 0 of extra_u8 on .interface records merged sym_type_alias without chasing env.symbol_flags.
		if td0_fast.kind == .interface && (td0_fast.object_flags & (of_alias_target | of_noinfer)) == 0
			&& (td0_fast.extra_u8 & 1) == 0 {
			args_ptr := c.store.type_lists.view_ptr(d0.scalar0, d0.scalar1)
			a0 := if !isnil(args_ptr) {
				unsafe { args_ptr[0] }
			} else {
				c.store.type_list_at(d0.scalar0)
			}
			a1 := if d0.scalar1 >= 2 {
				if !isnil(args_ptr) {
					unsafe { args_ptr[1] }
				} else {
					c.store.type_list_at(d0.scalar0 + 1)
				}
			} else {
				mem.nil_type_id
			}
			a2 := if d0.scalar1 == 3 {
				if !isnil(args_ptr) {
					unsafe { args_ptr[2] }
				} else {
					c.store.type_list_at(d0.scalar0 + 2)
				}
			} else {
				mem.nil_type_id
			}
			da0 := c.store.get(a0)
			a0_is_tp := da0.kind == .type_parameter
			mut a0_disjoint := (da0.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
			mut a0_fast_ok := a0_disjoint || a0_is_tp
			if !a0_fast_ok {
				a0_ib := da0.extra_u8 >> 4
				a0_tv := if a0_ib != 0 { a0_ib } else { c.store.get_tp_var_bits(a0) }
				a0_disjoint = (a0_tv & 3) == 1
				a0_fast_ok = a0_disjoint
			} else if a0_is_tp {
				a0_disjoint = sources_mask != ~u64(0)
					&& (sources_mask & (u64(1) << (u32(a0) & 63))) == 0
			}
			mut a1_is_tp := false
			mut a1_disjoint := a1 == mem.nil_type_id
			if !a1_disjoint && (a0_disjoint || a0_fast_ok) {
				da1 := c.store.get(a1)
				a1_is_tp = da1.kind == .type_parameter
				a1_disjoint = (da1.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
				mut a1_fast_ok := a1_disjoint || a1_is_tp
				if !a1_fast_ok {
					a1_ib := da1.extra_u8 >> 4
					a1_tv := if a1_ib != 0 { a1_ib } else { c.store.get_tp_var_bits(a1) }
					a1_disjoint = (a1_tv & 3) == 1
					a1_fast_ok = a1_disjoint
				} else if a1_is_tp {
					a1_disjoint = sources_mask != ~u64(0)
						&& (sources_mask & (u64(1) << (u32(a1) & 63))) == 0
				}
				a0_fast_ok = a0_fast_ok && a1_fast_ok
			}
			mut a2_is_tp := false
			mut a2_disjoint := a2 == mem.nil_type_id
			if !a2_disjoint && ((a0_disjoint && a1_disjoint) || a0_fast_ok) {
				da2 := c.store.get(a2)
				a2_is_tp = da2.kind == .type_parameter
				a2_disjoint = (da2.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
				mut a2_fast_ok := a2_disjoint || a2_is_tp
				if !a2_fast_ok {
					a2_ib := da2.extra_u8 >> 4
					a2_tv := if a2_ib != 0 { a2_ib } else { c.store.get_tp_var_bits(a2) }
					a2_disjoint = (a2_tv & 3) == 1
					a2_fast_ok = a2_disjoint
				} else if a2_is_tp {
					a2_disjoint = sources_mask != ~u64(0)
						&& (sources_mask & (u64(1) << (u32(a2) & 63))) == 0
				}
				a0_fast_ok = a0_fast_ok && a2_fast_ok
			}
			if a0_disjoint && a1_disjoint && a2_disjoint {
				return c.cache_instantiation_local(ikey, ty)
			}
			if a0_fast_ok {
				na0 := if a0_is_tp {
					c.store.map_type_param(mapper, a0)
				} else {
					a0
				}
				na1 := if a1 == mem.nil_type_id {
					mem.nil_type_id
				} else if a1_is_tp {
					c.store.map_type_param(mapper, a1)
				} else {
					a1
				}
				na2 := if a2 == mem.nil_type_id {
					mem.nil_type_id
				} else if a2_is_tp {
					c.store.map_type_param(mapper, a2)
				} else {
					a2
				}
				if na0 == a0 && na1 == a1 && na2 == a2 {
					return c.cache_instantiation_local(ikey, ty)
				}
				res_fast_tr := c.create_tr_1to3_fast(d0.type0, na0, na1, na2, d0.scalar1)
				c.local_inst_count++
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.inst_fast_tr_1to3_cnt++
					}
				}
				return c.cache_instantiation_local(ikey, res_fast_tr)
			}
			if c.store.shared {
				if shared_cached := c.store.shared_inst_cache.get(ikey) {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.inst_shared_hits++
						}
					}
					res_s := mem.TypeId(shared_cached)
					c.instantiation_cache.set(ikey, res_s)
					if !isnil(c.inst_l1) {
						inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, shared_cached)
					}
					return res_s
				}
			}
			res_tr := c.instantiate_tr_1to3_slow(ty, d0, mapper, sources_mask, ikey, a0,
				a1, a2)
			if res_tr != mem.nil_type_id {
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.inst_slow_tr_1to3_cnt++
					}
				}
				return res_tr
			}
		}
	}
	can_disjoint_check := match d0.kind {
		.object {
			(d0.object_flags & of_single_signature_type) != 0
				|| ((d0.object_flags & of_instantiated) != 0 && d0.type0 != mem.nil_type_id
					&& d0.scalar0 != 0)
				|| ((d0.object_flags & of_anonymous) != 0 && c.store.get_members_id(ty) != 0)
		}
		.index, .indexed_access, .template_literal, .string_mapping, .substitution, .tuple,
		.conditional, .mapped {
			true
		}
		.union, .intersection {
			d0.scalar1 <= 64
		}
		.type_reference {
			d0.scalar1 <= 16 && d0.type0 != mem.nil_type_id
		}
		else {
			false
		}
	}
	if can_disjoint_check {
		if c.store.shared {
			c.store.shared_inst_cache.prefetch_read(ikey)
		}
		disjoint := if sources_mask != ~u64(0) {
			!c.type_could_reference_tp_mask(ty, sources_mask, 0)
		} else {
			c.mapper_disjoint_fallback(ty, mapper)
		}
		if disjoint {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.inst_disjoint_cnt++
				}
			}
			return c.cache_instantiation_local(ikey, ty)
		}
	}
	if c.store.shared {
		if shared_cached := c.store.shared_inst_cache.get(ikey) {
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.inst_shared_hits++
				}
			}
			res_s := mem.TypeId(shared_cached)
			c.instantiation_cache.set(ikey, res_s)
			if !isnil(c.inst_l1) {
				inst_l1_put(c.inst_l1, c.inst_l1_mask, ikey, shared_cached)
			}
			return res_s
		}
	}
	c.local_inst_count++
	if c.instantiation_depth == 0 {
		c.current_inst_count = 0
		c.inst_budget_resets = 0
		c.top_inst_start = c.local_inst_count
	}
	c.current_inst_count++
	if c.current_inst_count > max_instantiation_count {
		return c.instantiate_limit_error(false)
	}
	if active := c.get_active_inst(ikey) {
		c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_inst, ikey))
		c.note_non_rel_cycle()
		return active
	}
	if c.instantiation_depth >= max_instantiation_depth {
		return c.instantiate_limit_error(true)
	}
	gate := c.begin_rel_cycle_gate()
	c.instantiation_depth++
	c.push_active_inst(ikey, ty)
	inst_before := c.local_inst_count
	mut prof_inst_t0 := u64(0)
	$if kestrel_prof ? {
		prof_inst_t0 = prof_now_ns()
	}
	res := c.instantiate_type_worker(ty, mapper, ikey, sources_mask)
	$if kestrel_prof ? {
		dt := prof_now_ns() - prof_inst_t0
		if mut pw := prof_worker(c.worker_id) {
			pw.inst_expensive_calls++
			pw.inst_expensive_ns += dt
		}
		prof_record_inst_slow(c, d0, dt)
	}
	_ = prof_inst_t0
	c.pop_active_inst(ikey)
	c.instantiation_depth--
	cycle_ok := gate.is_cycle_ok(c)
	if res != c.store.error_type && res != c.store.resolving_type && cycle_ok {
		inst_delta := c.local_inst_count - inst_before
		if res != ty && inst_delta >= 64 && c.store.shared && !c.store.disable_selective_shared_inst {
			return c.cache_instantiation_result(ikey, res, true)
		}
		return c.cache_instantiation_local(ikey, res)
	}
	$if kestrel_prof ? {
		if res != c.store.error_type && res != c.store.resolving_type {
			if mut pw := prof_worker(c.worker_id) {
				if c.rules.cycle_seq != gate.seq0 {
					pw.inst_cycle_blocked++
					if c.rel_scratch_used > 0 {
						pw.inst_blk_rel++
					} else if c.resolving_declared_symbols.count() > 0 {
						pw.inst_blk_rds++
					} else if c.resolving_members.count() > 0 {
						pw.inst_blk_rm++
					} else if c.resolving_symbols.count() > 0 {
						pw.inst_blk_rs++
					} else if !isnil(gate.wc) && gate.wc.non_rel_seq != gate.nrel0 {
						pw.inst_blk_nrel++
					}
				}
				if c.def_cycle_seq != gate.dseq0 {
					pw.inst_def_cycle_blocked++
				}
			}
		}
	}
	return res
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_union_worker(ty mem.TypeId, d &TypeData, mapper MapperId, sources_mask u64) mem.TypeId {
	n := int(d.scalar1)
	u_ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
	if n <= 32 {
		mut buf := [32]mem.TypeId{}
		mut changed := false
		for i in 0 .. n {
			m := if !isnil(u_ptr) {
				unsafe { u_ptr[i] }
			} else {
				c.store.type_list_at(d.scalar0 + u32(i))
			}
			im := c.instantiate_elem_with_mask(m, mapper, sources_mask)
			if im != m {
				changed = true
			}
			buf[i] = im
		}
		if !changed {
			return ty
		}
		return c.get_union_type(ptr_view(unsafe { &buf[0] }, n))
	}
	mut inst := []mem.TypeId{cap: n}
	mut changed := false
	for i in 0 .. n {
		m := if !isnil(u_ptr) {
			unsafe { u_ptr[i] }
		} else {
			c.store.type_list_at(d.scalar0 + u32(i))
		}
		im := c.instantiate_elem_with_mask(m, mapper, sources_mask)
		if im == c.store.error_type && c.current_inst_count > max_instantiation_count {
			unsafe {
				inst.free()
			}
			return c.store.error_type
		}
		if im != m {
			changed = true
		}
		inst << im
	}
	if !changed {
		unsafe {
			inst.free()
		}
		return ty
	}
	res_u := c.get_union_type(inst)
	unsafe {
		inst.free()
	}
	return res_u
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_intersection_worker(ty mem.TypeId, d &TypeData, mapper MapperId, sources_mask u64) mem.TypeId {
	n := int(d.scalar1)
	i_ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
	if n <= 16 {
		mut buf := [16]mem.TypeId{}
		mut changed := false
		for i in 0 .. n {
			m := if !isnil(i_ptr) {
				unsafe { i_ptr[i] }
			} else {
				c.store.type_list_at(d.scalar0 + u32(i))
			}
			im := c.instantiate_elem_with_mask(m, mapper, sources_mask)
			if im != m {
				changed = true
			}
			buf[i] = im
		}
		if !changed {
			return ty
		}
		return c.get_intersection_type(ptr_view(unsafe { &buf[0] }, n))
	}
	mut inst := []mem.TypeId{cap: n}
	mut changed := false
	for i in 0 .. n {
		m := if !isnil(i_ptr) {
			unsafe { i_ptr[i] }
		} else {
			c.store.type_list_at(d.scalar0 + u32(i))
		}
		im := c.instantiate_elem_with_mask(m, mapper, sources_mask)
		if im == c.store.error_type && c.current_inst_count > max_instantiation_count {
			unsafe {
				inst.free()
			}
			return c.store.error_type
		}
		if im != m {
			changed = true
		}
		inst << im
	}
	if !changed {
		unsafe {
			inst.free()
		}
		return ty
	}
	res := c.get_intersection_type(inst)
	unsafe {
		inst.free()
	}
	return res
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_type_reference_alias_eval_slow(asym GlobalSymbolId, tp_list []mem.TypeId, eff_args []mem.TypeId, body0 mem.TypeId, force_eval_alias bool) mem.TypeId {
	akey := hash_alias_inst(asym, eff_args)
	if cached := c.store.lookup_alias_inst_worker(c.worker_id, akey, asym, eff_args) {
		$if kestrel_prof ? {
			if mut pw := prof_worker(c.worker_id) {
				pw.alias_cache_hits++
			}
		}
		return cached
	}
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.alias_cache_misses++
		}
	}
	if active := c.lookup_alias_frame(akey, asym, eff_args) {
		c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_alias, u64(asym)))
		return active
	}
	alias_cnt := c.active_alias_sym_count(asym)
	if !force_eval_alias && c.resolving_members.count() > 0 && alias_cnt >= 4 {
		c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_alias, u64(asym)))
		c.note_non_rel_cycle()
		return c.create_type_reference_fast(c.get_or_alloc_alias_target(asym), eff_args)
	}
	body := if body0 != mem.nil_type_id {
		body0
	} else {
		c.get_declared_type_of_symbol(asym)
	}
	if body != c.store.resolving_type && body != mem.nil_type_id {
		bd_kind := c.store.kind(body)
		is_structural_alias := bd_kind != .type_reference && bd_kind != .conditional
		in_mutual_or_heavy := c.active_alias_frames.len > alias_cnt
			|| c.current_inst_count >= 2048
			|| (c.local_inst_count - c.top_inst_start) >= 2048
			|| (c.instantiation_depth >= 30 && c.instantiation_depth >= alias_cnt * 3)
		if !force_eval_alias && (is_structural_alias || in_mutual_or_heavy)
			&& (alias_cnt >= 5
				|| (c.instantiation_depth >= 28 && alias_cnt >= 3)
				|| (c.instantiation_depth >= 34 && alias_cnt >= 2)) {
			if alias_cnt >= 5 {
				c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_alias, u64(asym)))
			} else {
				c.rules.note_cycle()
			}
			c.note_non_rel_cycle()
			return c.create_type_reference_fast(c.get_or_alloc_alias_target(asym), eff_args)
		}
		cm_gate := c.begin_rel_cycle_gate()
		mut owns_al_work := false
		mut al_fact := u64(0)
		if c.store.shared && !c.store.disable_cond_work && !isnil(c.store.cond_work)
			&& c.instantiation_depth <= 4 && c.active_alias_frames.len <= 2 && cm_gate.ok0
			&& c.store.kind(body) in [.conditional, .mapped] {
			al_fact = akey & ((u64(1) << 40) - 1)
			if al_fact == 0 {
				al_fact = 1
			}
			owns_al_work = c.store.cond_work.begin(al_fact, c.worker_id, c.cancel)
			if cached_after := c.store.lookup_alias_inst_worker(c.worker_id, akey, asym,
				eff_args) {
				if owns_al_work {
					c.store.cond_work.end(al_fact, false)
				}
				$if kestrel_prof ? {
					if mut pw := prof_worker(c.worker_id) {
						pw.alias_cache_hits++
					}
				}
				return cached_after
			}
		}
		c.push_alias_frame(akey, asym, eff_args, mem.nil_type_id)
		c.alias_expand_depth++
		res_alias := c.instantiate_type_alias_body(asym, tp_list, eff_args, body)
		c.alias_expand_depth--
		c.pop_alias_frame()
		cycle_ok := cm_gate.is_cycle_ok(c)
		mut final_al := res_alias
		if res_alias != c.store.error_type && res_alias != c.store.resolving_type && cycle_ok {
			final_al = c.store.store_alias_inst_worker(c.worker_id, akey, asym, eff_args,
				res_alias)
			if owns_al_work {
				c.store.cond_work.end(al_fact, false)
			}
			$if kestrel_prof ? {
				if mut pw := prof_worker(c.worker_id) {
					pw.alias_store_ok++
				}
			}
		} else {
			if owns_al_work {
				c.store.cond_work.end(al_fact, true)
			}
			$if kestrel_prof ? {
				if res_alias != c.store.error_type && res_alias != c.store.resolving_type {
					if mut pw := prof_worker(c.worker_id) {
						if c.rules.cycle_seq != cm_gate.seq0 {
							pw.alias_cycle_blocked++
						}
						if c.def_cycle_seq != cm_gate.dseq0 {
							pw.alias_def_cycle_blocked++
						}
						if c.rules.limit_seq != cm_gate.lim0 {
							pw.alias_limit_blocked++
						}
					}
				}
			}
		}
		return final_al
	}
	return mem.nil_type_id
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_type_reference_alias(asym GlobalSymbolId, sym &CompactGlobalSymbol, inst_args []mem.TypeId) mem.TypeId {
	mut d0 := c.env.symbol_decl_first(asym) or { return mem.nil_type_id }
	if sym.decl_len > 1 {
		decl_cnt := c.env.symbol_decl_count(asym)
		for di in 0 .. decl_cnt {
			dm := c.env.symbol_decl_at(asym, di) or { continue }
			dsf := c.env.source_file(dm.file_id)
			if !isnil(dsf) && is_type_alias_like_kind(dsf.kind(dm.node)) {
				d0 = dm
				break
			}
		}
	}
	is_extract_or_exclude := sym.name_atom == c.extract_atom || sym.name_atom == c.exclude_atom
	tp_list := c.get_type_alias_type_parameters(asym, d0.file_id, d0.node)
	if tp_list.len == 0 {
		return mem.nil_type_id
	}
	mut eff_buf := [16]mem.TypeId{}
	eff_args := c.fill_default_type_arguments_into(tp_list, inst_args, unsafe { &eff_buf[0] },
		16)
	eff_heap := eff_args.data != inst_args.data && eff_args.data != unsafe { &eff_buf[0] }
	mut has_tp_arg := false
	for ia in inst_args {
		if c.type_contains_type_parameter(ia)
			|| (is_extract_or_exclude && c.type_has_actual_type_parameter(ia)) {
			has_tp_arg = true
			break
		}
	}
	mut res_out := mem.nil_type_id
	mut body0 := mem.nil_type_id
	mut force_eval_alias := false
	mut deferred := false
	if has_tp_arg {
		body0 = c.get_declared_type_of_symbol(asym)
		force_eval_alias = c.should_force_eval_conditional_alias(body0, tp_list, eff_args)
		if !force_eval_alias && c.should_defer_alias_inst(body0) {
			res_out = c.create_type_reference_fast(c.get_or_alloc_alias_target(asym),
				eff_args)
			deferred = true
		}
	}
	if !deferred && (force_eval_alias || !has_tp_arg) {
		res_out = c.instantiate_type_reference_alias_eval_slow(asym, tp_list, eff_args,
			body0, force_eval_alias)
	}
	if eff_heap {
		unsafe {
			eff_args.free()
		}
	}
	return res_out
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_type_reference_worker(ty mem.TypeId, d &TypeData, mapper MapperId, sources_mask u64) mem.TypeId {
	arg_n := int(d.scalar1)
	a_ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
	mut s_args := [16]mem.TypeId{}
	mut h_args := if arg_n > 16 {
		[]mem.TypeId{cap: arg_n}
	} else {
		empty_view[mem.TypeId]()
	}
	mut changed := false
	for i in 0 .. d.scalar1 {
		ta := if !isnil(a_ptr) {
			unsafe { a_ptr[int(i)] }
		} else {
			c.store.type_list_at(d.scalar0 + i)
		}
		ia := c.instantiate_elem_with_mask(ta, mapper, sources_mask)
		if ia != ta {
			changed = true
		}
		if arg_n <= 16 {
			s_args[int(i)] = ia
		} else {
			h_args << ia
		}
	}
	mut has_sym := false
	mut is_builtin_or_alias := false
	td0_sym := if d.type0 != mem.nil_type_id {
		c.store.get(d.type0).symbol
	} else {
		nil_global_symbol_id
	}
	if td0_sym != nil_global_symbol_id {
		has_sym = true
		asym := td0_sym
		sym := c.env.get_symbol_compact(asym)
		is_alias := (sym.flags & binder.sym_type_alias) != 0
		is_builtin_or_alias = is_alias
		if sym.name_atom == c.no_infer_atom && arg_n >= 1 {
			a0 := if arg_n <= 16 { s_args[0] } else { h_args[0] }
			if arg_n > 16 {
				unsafe {
					h_args.free()
				}
			}
			if !c.type_contains_type_parameter(a0) {
				return a0
			}
			if !changed {
				return ty
			}
			mut ni_buf := [1]mem.TypeId{}
			ni_buf[0] = a0
			return c.store.create_type_reference(d.type0, ptr_view(unsafe { &ni_buf[0] }, 1))
		}
		if !changed {
			if !is_alias
				|| (c.interface_is_top_level(asym) && (c.store.get_tp_var_bits(ty) & 3) == 2) {
				if arg_n > 16 {
					unsafe {
						h_args.free()
					}
				}
				return ty
			}
			td0_obj_flags := if d.type0 != mem.nil_type_id {
				c.store.get(d.type0).object_flags
			} else {
				of_none
			}
			if (td0_obj_flags & of_alias_target) == 0
				&& !c.resolving_declared_symbols.contains(u64(asym)) {
				mut any_arg_tp := false
				for ai in 0 .. arg_n {
					av := if arg_n <= 16 { s_args[ai] } else { h_args[ai] }
					if (c.store.get_tp_var_bits(av) & 3) != 1
						&& c.type_contains_type_parameter(av) {
						any_arg_tp = true
						break
					}
				}
				if !any_arg_tp {
					c.store.set_tp_var_bits(ty, 1)
					if arg_n > 16 {
						unsafe {
							h_args.free()
						}
					}
					return ty
				}
			}
		}
		if is_alias && c.store.may_be_builtin_utility(sym.name_atom) {
			inst_args_b := if arg_n == 0 {
				empty_view[mem.TypeId]()
			} else if arg_n <= 16 {
				ptr_view(unsafe { &s_args[0] }, arg_n)
			} else {
				h_args
			}
			if eval := c.try_evaluate_builtin_utility_type(c.atom_text(sym.name_atom),
				inst_args_b) {
				if arg_n > 16 {
					unsafe {
						h_args.free()
					}
				}
				return eval
			}
		}
		if is_alias && sym.decl_len > 0 && c.alias_expand_depth < max_instantiation_depth {
			if c.resolving_declared_symbols.contains(u64(asym)) {
				c.note_non_rel_cycle()
			} else {
				inst_args := if arg_n == 0 {
					empty_view[mem.TypeId]()
				} else if arg_n <= 16 {
					ptr_view(unsafe { &s_args[0] }, arg_n)
				} else {
					h_args
				}
				res_alias := c.instantiate_type_reference_alias(asym, sym, inst_args)
				if res_alias != mem.nil_type_id {
					if arg_n > 16 {
						unsafe {
							h_args.free()
						}
					}
					return res_alias
				}
			}
		}
	}
	if !changed && (!has_sym || !is_builtin_or_alias) {
		if arg_n > 16 {
			unsafe {
				h_args.free()
			}
		}
		return ty
	}
	inst_args_out := if arg_n == 0 {
		empty_view[mem.TypeId]()
	} else if arg_n <= 16 {
		ptr_view(unsafe { &s_args[0] }, arg_n)
	} else {
		h_args
	}
	res_tr := c.create_type_reference_fast(d.type0, inst_args_out)
	if arg_n > 16 {
		unsafe {
			h_args.free()
		}
	}
	return res_tr
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_template_literal_worker(ty mem.TypeId, d &TypeData, mapper MapperId, sources_mask u64) mem.TypeId {
	n := int(d.scalar1)
	mut changed := false
	if n <= 8 {
		mut buf := [8]mem.TypeId{}
		for i in 0 .. n {
			p := c.store.type_list_at(d.scalar0 + u32(i))
			ip := c.instantiate_elem_with_mask(p, mapper, sources_mask)
			if ip != p {
				changed = true
			}
			buf[i] = ip
		}
		if !changed {
			return ty
		}
		return c.get_template_literal_type(ptr_view(unsafe { &buf[0] }, n))
	}
	mut inst := []mem.TypeId{cap: n}
	for i in 0 .. n {
		p := c.store.type_list_at(d.scalar0 + u32(i))
		ip := c.instantiate_elem_with_mask(p, mapper, sources_mask)
		if ip != p {
			changed = true
		}
		inst << ip
	}
	if !changed {
		unsafe {
			inst.free()
		}
		return ty
	}
	res_tl := c.get_template_literal_type(inst)
	unsafe {
		inst.free()
	}
	return res_tl
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_type_worker(ty mem.TypeId, mapper MapperId, ikey u64, sources_mask u64) mem.TypeId {
	d := c.store.get(ty)
	match d.kind {
		.intrinsic, .literal, .unique_es_symbol {
			return ty
		}
		.type_parameter {
			if sources_mask != ~u64(0) && (sources_mask & (u64(1) << (u32(ty) & 63))) == 0 {
				return ty
			}
			return c.store.map_type_param(mapper, ty)
		}
		.union {
			return c.instantiate_union_worker(ty, d, mapper, sources_mask)
		}
		.intersection {
			return c.instantiate_intersection_worker(ty, d, mapper, sources_mask)
		}
		.tuple {
			return c.instantiate_tuple_type_worker(d, mapper)
		}
		.type_reference {
			return c.instantiate_type_reference_worker(ty, d, mapper, sources_mask)
		}
		.index {
			inner := c.instantiate_elem_with_mask(d.type0, mapper, sources_mask)
			if inner == d.type0 && c.store.kind(d.type0) == .type_parameter {
				return ty
			}
			return c.get_index_type(inner, d.scalar0)
		}
		.indexed_access {
			obj := c.instantiate_elem_with_mask(d.type0, mapper, sources_mask)
			idx := c.instantiate_elem_with_mask(d.type1, mapper, sources_mask)
			if obj == d.type0 && idx == d.type1 && c.store.kind(d.type0) == .type_parameter {
				return ty
			}
			return c.get_indexed_access_type(obj, idx, d.scalar0)
		}
		.conditional {
			return c.instantiate_conditional_type_worker(ty, d, mapper)
		}
		.mapped {
			$if kestrel_prof ? {
				t0 := prof_now_ns()
				res_m := c.instantiate_mapped_type_worker(ty, d, mapper)
				ex := c.store.type_extra_of(d)
				root_id := if ex.alias_sym != 0 {
					(u64(ex.alias_sym) << 32) | u64(d.type1)
				} else {
					(u64(d.type1) << 32) | u64(ex.type2)
				}
				sh := c.prof_shadow_mapper_key(root_id, mapper)
				prof_record_mapped(c, u32(ty), d, mapper, sh, prof_now_ns() - t0)
				return res_m
			}
			return c.instantiate_mapped_type_worker(ty, d, mapper)
		}
		.template_literal {
			return c.instantiate_template_literal_worker(ty, d, mapper, sources_mask)
		}
		.string_mapping {
			arg := c.instantiate_elem_with_mask(d.type0, mapper, sources_mask)
			if arg == d.type0 && c.store.kind(d.type0) == .type_parameter {
				return ty
			}
			return c.apply_string_mapping(unsafe { StringMappingKind(u8(d.scalar0)) }, arg)
		}
		.substitution {
			base := c.instantiate_elem_with_mask(d.type0, mapper, sources_mask)
			con := c.instantiate_elem_with_mask(d.type1, mapper, sources_mask)
			return c.store.get_substitution_type_raw(base, con)
		}
		.object, .interface {
			return c.instantiate_object_type_worker(ty, d, mapper, ikey)
		}
		else {
			return ty
		}
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_object_type_worker(ty mem.TypeId, d &TypeData, mapper MapperId, ikey u64) mem.TypeId {
	if (d.object_flags & of_anonymous) != 0 || d.kind == .object {
		if (c.store.get_tp_var_bits(ty) & 3) != 3 && !c.object_could_contain_free_type_vars(ty) {
			return ty
		}
		if d.kind == .object && (d.object_flags & of_instantiated) != 0
			&& d.type0 != mem.nil_type_id && d.scalar0 != 0
			&& !c.resolving_members.contains(u64(ty)) && c.store.get_members(ty) == none {
			if d.scalar1 == 0 {
				comp_m := c.compose_sequential_mapper(MapperId(d.scalar0), mapper)
				if comp_m != nil_mapper_id {
					if comp_m == MapperId(d.scalar0) {
						return ty
					}
					return c.instantiate_type(d.type0, comp_m)
				}
				return c.store.alloc_raw_type(TypeData{
					flags:        tf_object
					object_flags: of_anonymous | of_instantiated
					kind:         .object
					type0:        d.type0
					scalar0:      d.scalar0
					scalar1:      u32(mapper)
				})
			}
			comp_m := c.compose_sequential_mapper(MapperId(d.scalar1), mapper)
			if comp_m != nil_mapper_id {
				if comp_m == MapperId(d.scalar1) {
					return ty
				}
				return c.store.alloc_raw_type(TypeData{
					flags:        tf_object
					object_flags: of_anonymous | of_instantiated
					kind:         .object
					type0:        d.type0
					scalar0:      d.scalar0
					scalar1:      u32(comp_m)
				})
			}
		}
		if (d.object_flags & of_single_signature_type) != 0 {
			sid0 := mem.SignatureId(d.scalar0)
			isig0 := c.instantiate_signature(sid0, mapper)
			if isig0 == sid0 {
				return ty
			}
			return c.store.get_or_create_function_type(isig0, of_anonymous | of_instantiated)
		}
		rm := c.resolve_structured_type_members(ty)
		if rm.props_len == 0 && rm.ctor_sigs_len == 0 && rm.indices_len == 0
			&& rm.call_sigs_len == 1 {
			sid0 := c.store.sig_list_at(rm.call_sigs_start)
			isig0 := c.instantiate_signature(sid0, mapper)
			if isig0 == sid0 {
				return ty
			}
			return c.store.get_or_create_function_type(isig0, of_anonymous | of_instantiated)
		}
		if rm.props_len > 2 && (d.object_flags & of_instantiated) == 0
			&& !c.resolving_members.contains(u64(ty)) && c.store.get_members(ty) != none {
			pruned_m := c.prune_object_mapper(ty, rm, mapper)
			if pruned_m == nil_mapper_id {
				return ty
			}
			if pruned_m != mapper {
				return c.instantiate_type(ty, pruned_m)
			}
			return c.store.alloc_raw_type(TypeData{
				flags:        tf_object
				object_flags: of_anonymous | of_instantiated
				kind:         .object
				type0:        ty
				scalar0:      u32(mapper)
			})
		}
		return c.instantiate_object_members_worker(ty, rm, mapper, ikey)
	}
	return ty
}

@[inline]
fn narrow_merged_mapper_by_mask(st &TypeStore, mapper MapperId, md_in &MapperData, rmask u64) (MapperId, &MapperData) {
	if rmask == 0 {
		return nil_mapper_id, md_in
	}
	mut cur := mapper
	mut cur_md := unsafe { md_in }
	for _ in 0 .. 6 {
		if cur_md.kind() != .merged {
			break
		}
		m1 := cur_md.mapper1()
		m2 := cur_md.mapper2()
		k1 := (st.mapper_sources_mask(m1) & rmask) != 0
		k2 := (st.mapper_sources_mask(m2) & rmask) != 0
		if !k1 && !k2 {
			return nil_mapper_id, cur_md
		}
		if !k1 {
			cur = m2
			cur_md = st.mappers.get(u32(cur))
		} else if !k2 {
			cur = m1
			cur_md = st.mappers.get(u32(cur))
		} else {
			break
		}
	}
	return cur, cur_md
}

@[direct_array_access; noinline]
fn (mut c Checker) prune_object_mapper(ty mem.TypeId, rm &ResolvedMembers, mapper MapperId) MapperId {
	md := c.store.mappers.get(u32(mapper))
	if md.kind() !in [.array, .merged] {
		return mapper
	}
	if rm.props_len > 12 || rm.call_sigs_len > 6 || rm.ctor_sigs_len > 4 || rm.indices_len > 4 {
		return mapper
	}
	rmask := c.get_type_tp_mask(ty)
	if rmask == 0 {
		return nil_mapper_id
	}
	if (md.sources_mask & rmask) == 0 {
		return nil_mapper_id
	}
	cur, cur_md := narrow_merged_mapper_by_mask(c.store, mapper, md, rmask)
	if cur == nil_mapper_id {
		return nil_mapper_id
	}
	if cur != mapper && cur_md.kind() !in [.array, .merged] {
		return cur
	}
	if cur_md.kind() == .array {
		ln := cur_md.list_len()
		if ln == 0 {
			return nil_mapper_id
		}
		if ln == 1 {
			return cur
		}
	}
	mut tps := [16]mem.TypeId{}
	mut vals := [16]mem.TypeId{}
	mut n := 0
	mut seen_mask := u64(0)
	if !append_mapper_pairs(c.store, cur, unsafe { &tps[0] }, unsafe { &vals[0] },
		mut &n, mut &seen_mask, 0) || n <= 1 {
		return cur
	}
	mut kept_tps := [16]mem.TypeId{}
	mut kept_vals := [16]mem.TypeId{}
	mut kept_n := 0
	for i in 0 .. n {
		bit := u64(1) << (u32(tps[i]) & 63)
		if (rmask & bit) != 0 {
			kept_tps[kept_n] = tps[i]
			kept_vals[kept_n] = vals[i]
			kept_n++
		}
	}
	if kept_n == 0 {
		return nil_mapper_id
	}
	if kept_n == n {
		return cur
	}
	return c.store.create_type_mapper(ptr_view(unsafe { &kept_tps[0] }, kept_n), ptr_view(unsafe { &kept_vals[0] },
		kept_n))
}

@[noinline]
fn (mut c Checker) instantiate_tuple_type_worker(d &TypeData, mapper MapperId) mem.TypeId {
	n_el := int(d.scalar1)
	t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
	mut s_elems := [16]TupleElementInfo{}
	mut use_heap := n_el > 16
	mut h_elems := if use_heap {
		[]TupleElementInfo{cap: n_el}
	} else {
		empty_view[TupleElementInfo]()
	}
	mut s_len := 0
	for i in 0 .. d.scalar1 {
		e := if !isnil(t_ptr) {
			unsafe { t_ptr[int(i)] }
		} else {
			c.store.tuple_elem_at(d.scalar0 + i)
		}
		et := c.instantiate_type(e.element_type, mapper)
		if (e.is_rest || e.flags == elem_variadic) && c.store.kind(et) == .tuple {
			sub_d := c.store.get(et)
			if !use_heap && s_len + int(sub_d.scalar1) > 16 {
				use_heap = true
				h_elems = []TupleElementInfo{cap: s_len + int(sub_d.scalar1) + (n_el - int(i))}
				for k in 0 .. s_len {
					h_elems << s_elems[k]
				}
			}
			for si in 0 .. sub_d.scalar1 {
				se := c.store.tuple_elem_at(sub_d.scalar0 + si)
				if use_heap {
					h_elems << se
				} else {
					s_elems[s_len] = se
					s_len++
				}
			}
		} else {
			out_e := if (e.is_rest || e.flags == elem_variadic) && c.is_array_type(et) {
				TupleElementInfo{
					flags:        elem_rest
					element_type: c.get_element_type_of_array_type(et)
					labeled_name: e.labeled_name
					is_optional:  false
					is_rest:      true
				}
			} else {
				TupleElementInfo{
					flags:        e.flags
					element_type: et
					labeled_name: e.labeled_name
					is_optional:  e.is_optional
					is_rest:      e.is_rest
				}
			}
			if !use_heap && s_len >= 16 {
				use_heap = true
				h_elems = []TupleElementInfo{cap: s_len + (n_el - int(i))}
				for k in 0 .. s_len {
					h_elems << s_elems[k]
				}
			}
			if use_heap {
				h_elems << out_e
			} else {
				s_elems[s_len] = out_e
				s_len++
			}
		}
	}
	res_tup := if use_heap {
		c.store.create_tuple_type(h_elems, (d.object_flags & of_is_readonly) != 0, d.type0)
	} else {
		c.store.create_tuple_type(ptr_view(unsafe { &s_elems[0] }, s_len), (d.object_flags & of_is_readonly) != 0,
			d.type0)
	}
	if use_heap {
		unsafe {
			h_elems.free()
		}
	}
	return res_tup
}

@[inline]
fn (c &Checker) tag_memo_tag_ok(ty mem.TypeId, f TypeFlags) bool {
	if (f & (tf_string_literal | tf_number_literal | tf_unique_es_symbol)) == 0
		|| (f & tf_enum_literal) != 0 {
		return false
	}
	if (f & tf_unique_es_symbol) != 0 {
		return c.store.get(ty).symbol != nil_global_symbol_id
	}
	return true
}

@[inline]
fn (c &Checker) tag_memo_tags_distinct(m_tag mem.TypeId, loop_tag mem.TypeId) bool {
	if m_tag == loop_tag {
		return false
	}
	if (c.store.flags(m_tag) & tf_unique_es_symbol) != 0
		&& (c.store.flags(loop_tag) & tf_unique_es_symbol) != 0 {
		ms := c.store.get(m_tag).symbol
		ls := c.store.get(loop_tag).symbol
		return ms != nil_global_symbol_id && ls != nil_global_symbol_id && ms != ls
	}
	return true
}

@[inline]
fn (c &Checker) dist_memo_arg_safe(ty mem.TypeId) bool {
	f := c.store.flags(ty)
	if (f & (tf_enum_literal | tf_void)) != 0 {
		return false
	}
	d := c.store.get(ty)
	if d.kind == .type_reference && d.scalar1 > 0 {
		if d.scalar1 > 16 {
			return false
		}
		for i in 0 .. int(d.scalar1) {
			af := c.store.flags(c.store.type_list_at(d.scalar0 + u32(i)))
			if (af & (tf_enum_literal | tf_void)) != 0 {
				return false
			}
		}
	}
	return true
}

@[inline]
fn dist_memo_slot(root u32, member mem.TypeId) int {
	key := (u64(root) << 32) | u64(u32(member))
	return int(((key * u64(0x9e37_79b9_7f4a_7c15)) >> 52) & u64(worker_dist_memo_slots - 1))
}

@[inline]
fn (c &Checker) is_object_proto_prop_name(name string) bool {
	return name in ['constructor', 'toString', 'valueOf', 'toLocaleString', 'hasOwnProperty',
		'isPrototypeOf', 'propertyIsEnumerable']
}

@[inline]
fn (c &Checker) tuple_infer_iface_target_mismatch(ck_in mem.TypeId, ext_in mem.TypeId) bool {
	ck_in_d := c.store.get(ck_in)
	ext_in_d := c.store.get(ext_in)
	if ck_in_d.kind != .type_reference || ext_in_d.kind != .type_reference {
		return false
	}
	if ck_in_d.type0 == mem.nil_type_id || ext_in_d.type0 == mem.nil_type_id {
		return false
	}
	ck_t0_d := c.store.get(ck_in_d.type0)
	ext_t0_d := c.store.get(ext_in_d.type0)
	if ck_t0_d.kind != .interface || ext_t0_d.kind != .interface {
		return false
	}
	if (ck_t0_d.object_flags & of_alias_target) != 0
		|| (ext_t0_d.object_flags & of_alias_target) != 0 {
		return false
	}
	if ck_t0_d.symbol == nil_global_symbol_id || ext_t0_d.symbol == nil_global_symbol_id
		|| ck_t0_d.symbol == ext_t0_d.symbol {
		return false
	}
	if c.resolving_members.contains(u64(ck_in_d.type0))
		|| c.resolving_members.contains(u64(ext_in_d.type0)) {
		return false
	}
	rm_a := c.store.get_members(ck_in_d.type0) or { return false }
	rm_b := c.store.get_members(ext_in_d.type0) or { return false }
	if rm_a.indices_len != 0 || rm_a.call_sigs_len != 0 || rm_a.ctor_sigs_len != 0
		|| rm_b.call_sigs_len != 0 || rm_b.ctor_sigs_len != 0 || rm_b.props_len == 0 {
		return false
	}
	for bi in 0 .. rm_b.props_len {
		bp := c.store.prop_at(rm_b.props_start + bi)
		if bp.is_optional() || bp.name_atom == mem.empty_atom_id {
			continue
		}
		if c.store.find_property_in_members(rm_a, bp.name_atom) == none {
			bname := c.atom_text(bp.name_atom)
			if !c.is_object_proto_prop_name(bname) {
				return true
			}
		}
	}
	return false
}

@[noinline]
fn (mut c Checker) instantiate_conditional_distributive_union(ty mem.TypeId, d &TypeData, mapper MapperId, ck_orig mem.TypeId, mapped_ck mem.TypeId) mem.TypeId {
	mut prof_dist_t0 := u64(0)
	$if kestrel_prof ? {
		prof_dist_t0 = prof_now_ns()
	}
	members := c.get_union_members(mapped_ck)
	$if kestrel_prof ? {
		if mut pw := prof_worker(c.worker_id) {
			pw.cond_dist_members += u64(members.len)
		}
	}
	mut mapper_tps := [16]mem.TypeId{}
	mut mapper_tps_n := 0
	has_other_tps := !extract_mapper_sources(c.store, mapper, unsafe { &mapper_tps[0] },
		mut &mapper_tps_n, 0)
	mut other_tps := [16]mem.TypeId{}
	mut other_n := 0
	if !has_other_tps {
		for mti in 0 .. mapper_tps_n {
			if mapper_tps[mti] != ck_orig {
				other_tps[other_n] = mapper_tps[mti]
				other_n++
			}
		}
	}
	mut tag_arg_idx := -1
	mut loop_tag := mem.nil_type_id
	mut ext_target_sym := nil_global_symbol_id
	mut ext_tr_target := mem.nil_type_id
	mut use_tag_memo := false
	d_type0 := d.type0
	d_type1 := d.type1
	t_tmpl, t_tm := c.store.cond_branch_uninst_template(d, true)
	f_tmpl, f_tm := c.store.cond_branch_uninst_template(d, false)
	root_ty := if d.scalar0 != 0 { d.scalar0 } else { u32(ty) }
	dist_root := u32(ty)
	use_dist_memo := !has_other_tps && other_n == 0 && !c.in_variance_probe
		&& !c.suppress_errors && c.instantiation_depth < 90 && c.worker_id >= 0
		&& c.worker_id < 64 && c.resolving_members.count() == 0
		&& c.resolving_declared_symbols.count() == 0 && c.resolving_symbols.count() == 0
		&& c.resolving_mapped_types.count() == 0
	if members.len >= 4 && f_tmpl == c.store.never_type && !has_other_tps
		&& other_n >= 1 && !c.in_variance_probe && c.instantiation_depth < 90
		&& c.store.kind(d_type1) == .type_reference {
		mut orig_tag_tp := other_tps[0]
		mut tag_tp_ok := other_n == 1
		if other_n > 1 {
			ext_mask := c.get_type_tp_mask(d.type1)
			mut ext_other_cnt := 0
			for oi in 0 .. other_n {
				otp := other_tps[oi]
				if ext_mask != ~u64(0) && (ext_mask & (u64(1) << (u32(otp) & 63))) == 0 {
					continue
				}
				if c.type_could_reference_any_tp(d.type1, unsafe { &otp }, 1, 0) {
					orig_tag_tp = otp
					ext_other_cnt++
					if ext_other_cnt > 1 {
						break
					}
				}
			}
			tag_tp_ok = ext_other_cnt == 1
		}
		if tag_tp_ok {
			ext_orig_d := c.store.get(d.type1)
			if ext_orig_d.type0 != mem.nil_type_id && ext_orig_d.scalar1 > 0
				&& (c.store.get(ext_orig_d.type0).object_flags & of_alias_target) == 0 {
				ext_tr_target = ext_orig_d.type0
				ext_target_sym = c.store.get(ext_orig_d.type0).symbol
				mapped_tag_raw := c.store.map_type_param(mapper, orig_tag_tp)
				mapped_tag_f := c.store.flags(mapped_tag_raw)
				if c.tag_memo_tag_ok(mapped_tag_raw, mapped_tag_f) {
					mapped_tag := c.store.get_regular_type_of_literal_type(mapped_tag_raw)
					for ai in 0 .. int(ext_orig_d.scalar1) {
						at := c.store.type_list_at(ext_orig_d.scalar0 + u32(ai))
						if at == orig_tag_tp {
							tag_arg_idx = ai
							loop_tag = mapped_tag
							use_tag_memo = true
							break
						}
						at_d := c.store.get(at)
						if at != ck_orig && at_d.kind == .type_parameter
							&& (at_d.extra_u8 & 1) != 0 {
							con_t := c.get_constraint_of_type_parameter(at)
							if con_t == orig_tag_tp {
								tag_arg_idx = ai
								loop_tag = mapped_tag
								use_tag_memo = true
								break
							}
						}
					}
				}
			}
		}
	}
	ext_only_ck := !has_other_tps && (other_n == 0
		|| !c.type_could_reference_any_tp(d.type1, unsafe { &other_tps[0] }, other_n, 0))
	tt_only_ck := t_tmpl != mem.nil_type_id && t_tm == nil_mapper_id && !has_other_tps
		&& (other_n == 0
			|| !c.type_could_reference_any_tp(t_tmpl, unsafe { &other_tps[0] }, other_n, 0))
	ft_only_ck := f_tmpl != mem.nil_type_id && f_tm == nil_mapper_id && !has_other_tps
		&& (other_n == 0
			|| !c.type_could_reference_any_tp(f_tmpl, unsafe { &other_tps[0] }, other_n, 0))
	ext_no_ck := !c.type_could_reference_any_tp(d_type1, unsafe { &ck_orig }, 1, 0)
	hoisted_ext := if ext_no_ck {
		c.instantiate_type(d_type1, mapper)
	} else {
		mem.nil_type_id
	}
	ext_has_infer := c.object_could_contain_type_vars(d_type1)
	tt_is_ck := c.cond_branch_tmpl_equals_tp(t_tmpl, t_tm, ck_orig)
	tt_hoisted := if !tt_is_ck && !ext_has_infer && c.cond_branch_tmpl_no_tp(t_tmpl, t_tm, ck_orig) {
		c.instantiate_cond_branch_with_tmpl(ty, true, t_tmpl, t_tm, mapper, nil_mapper_id)
	} else {
		mem.nil_type_id
	}
	ft_is_ck := c.cond_branch_tmpl_equals_tp(f_tmpl, f_tm, ck_orig)
	ft_hoisted := if !ft_is_ck && c.cond_branch_tmpl_no_tp(f_tmpl, f_tm, ck_orig) {
		c.instantiate_cond_branch_with_tmpl(ty, false, f_tmpl, f_tm, mapper, nil_mapper_id)
	} else {
		mem.nil_type_id
	}
	mut s_out := [16]mem.TypeId{}
	mut s_out_n := 0
	mut h_out := []mem.TypeId{}
	mut use_h_out := false
	mut ip_buf := InferParamsBuf{}
	mut tm_tgt_state := u8(0)
	for m in members {
		if (c.store.flags(m) & tf_never) != 0 {
			continue
		}
		can_dist_memo_m := use_dist_memo && (c.store.flags(m) & tf_any) == 0
			&& !c.type_contains_type_parameter(m) && c.dist_memo_arg_safe(m)
		if can_dist_memo_m {
			wc_dm := unsafe { c.store.get_worker_cycle_cache(c.worker_id) }
			if !isnil(wc_dm) {
				dm_slot := wc_dm.dist_memo[dist_memo_slot(dist_root, m)]
				if dm_slot.root == dist_root && dm_slot.member == m
					&& dm_slot.result != mem.nil_type_id {
					$if kestrel_prof ? {
						if mut pw := prof_worker(c.worker_id) {
							pw.cond_dist_tag_memo_hits++
						}
					}
					c.current_inst_count += int(dm_slot.inst_delta)
					if c.current_inst_count > max_instantiation_count {
						c.rules.note_limit()
					}
					if !use_h_out {
						if s_out_n < 16 {
							s_out[s_out_n] = dm_slot.result
							s_out_n++
						} else {
							use_h_out = true
							h_out = []mem.TypeId{cap: members.len}
							for oi in 0 .. 16 {
								h_out << s_out[oi]
							}
							h_out << dm_slot.result
						}
					} else {
						h_out << dm_slot.result
					}
					continue
				}
			}
		}
		if use_tag_memo && c.instantiation_depth < 90 {
			md_t := c.store.get(m)
			if md_t.kind == .type_reference && int(md_t.scalar1) > tag_arg_idx
				&& md_t.type0 != mem.nil_type_id {
				m_tag_raw := c.store.type_list_at(md_t.scalar0 + u32(tag_arg_idx))
				m_tag_f := c.store.flags(m_tag_raw)
				if c.tag_memo_tag_ok(m_tag_raw, m_tag_f) {
					m_tag := c.store.get_regular_type_of_literal_type(m_tag_raw)
					if c.tag_memo_tags_distinct(m_tag, loop_tag) {
						tkey := (u64(root_ty) << 32) | u64(u32(m))
						if tm_idx1 := c.tag_memo_map.get(tkey) {
							ent := c.tag_memo_entries[int(tm_idx1 - 1)]
							if ent.ok && ent.root == root_ty
								&& ent.tag_arg_idx == u16(tag_arg_idx)
								&& ent.m_tag == m_tag && ent.target_sym == ext_target_sym {
								$if kestrel_prof ? {
									if mut pw := prof_worker(c.worker_id) {
										pw.cond_dist_tag_memo_hits++
									}
								}
								c.current_inst_count += int(ent.inst_delta)
								if c.current_inst_count > max_instantiation_count {
									c.rules.note_limit()
								}
								if !use_h_out {
									if s_out_n < 16 {
										s_out[s_out_n] = c.store.never_type
										s_out_n++
									} else {
										use_h_out = true
										h_out = []mem.TypeId{cap: members.len}
										for oi in 0 .. 16 {
											h_out << s_out[oi]
										}
										h_out << c.store.never_type
									}
								} else {
									h_out << c.store.never_type
								}
								continue
							}
						}
					}
				}
			}
		}
		inst_before := c.current_inst_count
		dist_diags0 := c.diagnostics.len
		dist_fdiags0 := c.file_diagnostics.len
		dist_sup0 := c.suppressed_diag_hit
		dist_gate := if use_tag_memo || can_dist_memo_m {
			c.begin_rel_cycle_gate()
		} else {
			RelCycleGate{
				wc: unsafe { &WorkerShadowCache(nil) }
			}
		}
		mut simple_m := nil_mapper_id
		mut sub_mapper := nil_mapper_id
		if (c.store.flags(m) & tf_any) != 0 {
			tt_a := if tt_is_ck {
				m
			} else if tt_hoisted != mem.nil_type_id {
				tt_hoisted
			} else {
				if simple_m == nil_mapper_id {
					simple_m = c.store.create_simple_type_mapper(ck_orig, m)
				}
				eff_m := if tt_only_ck {
					simple_m
				} else {
					if sub_mapper == nil_mapper_id {
						sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
					}
					sub_mapper
				}
				c.instantiate_cond_branch_with_tmpl(ty, true, t_tmpl, t_tm, eff_m, nil_mapper_id)
			}
			ft_a := if ft_is_ck {
				m
			} else if ft_hoisted != mem.nil_type_id {
				ft_hoisted
			} else {
				if simple_m == nil_mapper_id {
					simple_m = c.store.create_simple_type_mapper(ck_orig, m)
				}
				eff_m := if ft_only_ck {
					simple_m
				} else {
					if sub_mapper == nil_mapper_id {
						sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
					}
					sub_mapper
				}
				c.instantiate_cond_branch_with_tmpl(ty, false, f_tmpl, f_tm, eff_m, nil_mapper_id)
			}
			if !use_h_out {
				if s_out_n + 2 <= 16 {
					s_out[s_out_n] = tt_a
					s_out[s_out_n + 1] = ft_a
					s_out_n += 2
				} else {
					use_h_out = true
					h_out = []mem.TypeId{cap: members.len + 2}
					for oi in 0 .. s_out_n {
						h_out << s_out[oi]
					}
					h_out << tt_a
					h_out << ft_a
				}
			} else {
				h_out << tt_a
				h_out << ft_a
			}
			continue
		}
		ext := if ext_no_ck {
			hoisted_ext
		} else {
			if simple_m == nil_mapper_id {
				simple_m = c.store.create_simple_type_mapper(ck_orig, m)
			}
			eff_m := if ext_only_ck {
				simple_m
			} else {
				if sub_mapper == nil_mapper_id {
					sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
				}
				sub_mapper
			}
			c.instantiate_type(d.type1, eff_m)
		}
		mut res_m := mem.nil_type_id
		mut is_tag_memo_branch := false
		mut tag_memo_ext := mem.nil_type_id
		if (!c.type_contains_type_parameter(m)
			|| (!c.type_has_actual_type_parameter(m)
				&& c.store.kind(m) !in [.type_parameter, .indexed_access, .conditional, .substitution]))
			&& !c.type_contains_outer_type_parameter(ext) {
			if c.object_could_contain_type_vars(ext) {
				ip_buf.clear()
				c.collect_infer_type_params_buf(ext, mut ip_buf)
				if ip_buf.len > 0 {
					mut inf_ctx, inf_pooled := c.acquire_inference_context_ptr(ip_buf.view())
					c.infer_types(mut inf_ctx, m, ext, false, 0)
					inf_mapper := c.compute_inferred_mapper(mut inf_ctx)
					c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
					inst_ext := c.instantiate_type(ext, inf_mapper)
					tag_memo_ext = inst_ext
					if c.is_type_assignable_to(m, inst_ext) {
						if simple_m == nil_mapper_id {
							simple_m = c.store.create_simple_type_mapper(ck_orig, m)
						}
						eff_m := if tt_only_ck {
							simple_m
						} else {
							if sub_mapper == nil_mapper_id {
								sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
							}
							sub_mapper
						}
						comb := c.store.combine_type_mappers(inf_mapper, eff_m)
						res_m = c.instantiate_cond_branch_with_tmpl(ty, true, t_tmpl, t_tm, comb,
							inf_mapper)
					} else if ft_is_ck {
						res_m = m
					} else if ft_hoisted != mem.nil_type_id {
						res_m = ft_hoisted
					} else {
						if simple_m == nil_mapper_id {
							simple_m = c.store.create_simple_type_mapper(ck_orig, m)
						}
						eff_m := if ft_only_ck {
							simple_m
						} else {
							if sub_mapper == nil_mapper_id {
								sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
							}
							sub_mapper
						}
						res_m = c.instantiate_cond_branch_with_tmpl(ty, false, f_tmpl, f_tm, eff_m,
							nil_mapper_id)
					}
					is_tag_memo_branch = true
				}
			}
			if !is_tag_memo_branch {
				is_tag_memo_branch = true
				tag_memo_ext = ext
				if c.is_type_assignable_to(m, ext) {
					res_m = if tt_is_ck {
						m
					} else if tt_hoisted != mem.nil_type_id {
						tt_hoisted
					} else {
						if simple_m == nil_mapper_id {
							simple_m = c.store.create_simple_type_mapper(ck_orig, m)
						}
						eff_m := if tt_only_ck {
							simple_m
						} else {
							if sub_mapper == nil_mapper_id {
								sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
							}
							sub_mapper
						}
						c.instantiate_cond_branch_with_tmpl(ty, true, t_tmpl, t_tm, eff_m,
							nil_mapper_id)
					}
				} else {
					res_m = if ft_is_ck {
						m
					} else if ft_hoisted != mem.nil_type_id {
						ft_hoisted
					} else {
						if simple_m == nil_mapper_id {
							simple_m = c.store.create_simple_type_mapper(ck_orig, m)
						}
						eff_m := if ft_only_ck {
							simple_m
						} else {
							if sub_mapper == nil_mapper_id {
								sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
							}
							sub_mapper
						}
						c.instantiate_cond_branch_with_tmpl(ty, false, f_tmpl, f_tm, eff_m,
							nil_mapper_id)
					}
				}
			}
		} else if c.cond_check_definitely_false(m, ext) {
			res_m = if ft_is_ck {
				m
			} else if ft_hoisted != mem.nil_type_id {
				ft_hoisted
			} else {
				if simple_m == nil_mapper_id {
					simple_m = c.store.create_simple_type_mapper(ck_orig, m)
				}
				eff_m := if ft_only_ck {
					simple_m
				} else {
					if sub_mapper == nil_mapper_id {
						sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
					}
					sub_mapper
				}
				c.instantiate_cond_branch_with_tmpl(ty, false, f_tmpl, f_tm, eff_m,
					nil_mapper_id)
			}
		} else {
			if simple_m == nil_mapper_id {
				simple_m = c.store.create_simple_type_mapper(ck_orig, m)
			}
			if sub_mapper == nil_mapper_id {
				sub_mapper = c.store.combine_type_mappers(simple_m, mapper)
			}
			mut dist_root_ty := ty
			mut dist_eff_m := sub_mapper
			mut dist_combine_ok := false
			if d.scalar0 != 0 && d.scalar1 != 0
				&& c.cond_template_combine_safe(MapperId(d.scalar1), sub_mapper, nil_mapper_id) {
				dist_root_ty = mem.TypeId(d.scalar0)
				dist_eff_m = c.store.combine_type_mappers(MapperId(d.scalar1), sub_mapper)
				dist_combine_ok = true
			}
			if m == d_type0 && ext == d_type1 && ((dist_combine_ok
				&& dist_eff_m == MapperId(d.scalar1)) || (d.scalar1 == 0
				&& dist_eff_m == nil_mapper_id)) {
				res_m = ty
			} else if dist_root_ty != mem.nil_type_id && dist_eff_m != nil_mapper_id
				&& c.store.mappers.get(u32(dist_eff_m)).kind() != .function {
				res_m = c.get_conditional_type_with_root(m, ext, mem.nil_type_id,
					mem.nil_type_id, dist_root_ty, dist_eff_m)
			} else {
				tt := if tt_is_ck {
					m
				} else if tt_hoisted != mem.nil_type_id {
					tt_hoisted
				} else {
					eff_m := if tt_only_ck { simple_m } else { sub_mapper }
					c.instantiate_cond_branch_with_tmpl(ty, true, t_tmpl, t_tm, eff_m,
						nil_mapper_id)
				}
				ft := if ft_is_ck {
					m
				} else if ft_hoisted != mem.nil_type_id {
					ft_hoisted
				} else {
					eff_m := if ft_only_ck { simple_m } else { sub_mapper }
					c.instantiate_cond_branch_with_tmpl(ty, false, f_tmpl, f_tm, eff_m,
						nil_mapper_id)
				}
				t_raw := c.store.cond_branch_raw(d, true)
				f_raw := c.store.cond_branch_raw(d, false)
				res_m = if m == d_type0 && ext == d_type1 && tt == t_raw && ft == f_raw {
					ty
				} else {
					c.get_conditional_type(m, ext, tt, ft)
				}
			}
		}
		if !use_h_out {
			if s_out_n < 16 {
				s_out[s_out_n] = res_m
				s_out_n++
			} else {
				use_h_out = true
				h_out = []mem.TypeId{cap: members.len}
				for oi in 0 .. 16 {
					h_out << s_out[oi]
				}
				h_out << res_m
			}
		} else {
			h_out << res_m
		}
		if can_dist_memo_m && res_m != mem.nil_type_id && res_m != c.store.error_type
			&& res_m != c.store.resolving_type && dist_gate.is_cycle_ok(c)
			&& c.diagnostics.len == dist_diags0 && c.file_diagnostics.len == dist_fdiags0
			&& c.suppressed_diag_hit == dist_sup0 {
			inst_after_dm := c.current_inst_count
			delta_dm := if inst_after_dm > inst_before {
				u32(inst_after_dm - inst_before)
			} else {
				u32(1)
			}
			mut wc_dm_w := c.store.ensure_worker_shadow_cache(c.worker_id) or {
				unsafe { &WorkerShadowCache(nil) }
			}
			if !isnil(wc_dm_w) {
				wc_dm_w.dist_memo[dist_memo_slot(dist_root, m)] = DistMemberMemoSlot{
					root:       dist_root
					member:     m
					result:     res_m
					inst_delta: delta_dm
				}
			}
		}
		if is_tag_memo_branch && use_tag_memo && res_m == c.store.never_type
			&& !c.in_variance_probe && tag_memo_ext != mem.nil_type_id
			&& dist_gate.is_cycle_ok(c) {
			inst_after_check := c.current_inst_count
			md_t := c.store.get(m)
			ext_chk_d := c.store.get(tag_memo_ext)
			if md_t.kind == .type_reference && int(md_t.scalar1) > tag_arg_idx
				&& ext_chk_d.kind == .type_reference && ext_chk_d.scalar1 == md_t.scalar1
				&& (md_t.type0 == ext_tr_target || c.same_target_symbol(md_t.type0, ext_tr_target))
				&& (ext_chk_d.type0 == ext_tr_target
					|| c.same_target_symbol(ext_chk_d.type0, ext_tr_target)) {
				m_tag_raw := c.store.type_list_at(md_t.scalar0 + u32(tag_arg_idx))
				m_tag_f := c.store.flags(m_tag_raw)
				ext_tag_raw := c.store.type_list_at(ext_chk_d.scalar0 + u32(tag_arg_idx))
				ext_tag_f := c.store.flags(ext_tag_raw)
				if c.tag_memo_tag_ok(m_tag_raw, m_tag_f)
					&& c.tag_memo_tag_ok(ext_tag_raw, ext_tag_f) {
					m_tag := c.store.get_regular_type_of_literal_type(m_tag_raw)
					ext_tag := c.store.get_regular_type_of_literal_type(ext_tag_raw)
					if c.tag_memo_tags_distinct(m_tag, loop_tag) && ext_tag == loop_tag {
						mut has_void_arg := false
						for vi in 0 .. int(ext_chk_d.scalar1) {
							ea := c.store.type_list_at(ext_chk_d.scalar0 + u32(vi))
							if (c.store.flags(ea) & tf_void) != 0 {
								has_void_arg = true
								break
							}
						}
						if !has_void_arg {
							tkey := (u64(root_ty) << 32) | u64(u32(m))
							if !c.tag_memo_map.contains(tkey) {
								mut tgt_ok := false
								if md_t.type0 == ext_tr_target && tm_tgt_state != 0 {
									tgt_ok = tm_tgt_state == 1
								} else {
									ext_rm := c.resolve_structured_type_members(md_t.type0)
									has_members := ext_rm.props_len > 0 || ext_rm.call_sigs_len > 0
										|| ext_rm.ctor_sigs_len > 0
									if ext_rm.indices_len == 0 && has_members {
										packed := c.get_type_variances(md_t.type0, md_t.scalar1)
										mut var_ok := packed != 0
											&& (packed & u64(0x4000000000000000)) == 0
										if var_ok {
											for vi in 0 .. int(md_t.scalar1) {
												vv := (packed >> u32(vi * 4)) & u64(0xf)
												if vv == 0 || vv == 6 {
													var_ok = false
													break
												}
											}
											tag_v := (packed >> u32(tag_arg_idx * 4)) & u64(0xf)
											if tag_v != 1 && tag_v != 2 && tag_v != 3 {
												var_ok = false
											}
										}
										tgt_ok = var_ok
									}
									if md_t.type0 == ext_tr_target {
										tm_tgt_state = if tgt_ok { u8(1) } else { u8(2) }
									}
								}
								if tgt_ok {
									delta := if inst_after_check > inst_before {
										u32(inst_after_check - inst_before)
									} else {
										u32(1)
									}
									c.tag_memo_entries << TagMemoEntry{
										root:        root_ty
										member:      m
										tag_arg_idx: u16(tag_arg_idx)
										target_sym:  ext_target_sym
										m_tag:       m_tag
										inst_delta:  delta
										ok:          true
									}
									c.tag_memo_map.set(tkey, u32(c.tag_memo_entries.len))
								}
							}
						}
					}
				}
			}
		}
	}
	ip_buf.free()
	out_view := if use_h_out {
		h_out
	} else if s_out_n == 0 {
		empty_view[mem.TypeId]()
	} else {
		ptr_view(unsafe { &s_out[0] }, s_out_n)
	}
	res_dist := c.get_union_type(out_view)
	if use_h_out {
		unsafe {
			h_out.free()
		}
	}
	$if kestrel_prof ? {
		root_id := if d.scalar0 != 0 { (u64(d.scalar0) << 32) | u64(ty) } else { u64(ty) }
		sh := c.prof_shadow_mapper_key(root_id, mapper)
		prof_record_cond(c, u32(ty), d, mapper, sh, true, prof_now_ns() - prof_dist_t0)
	}
	_ = prof_dist_t0
	return res_dist
}

@[noinline]
fn (mut c Checker) infer_conditional_ext_mapper(ck mem.TypeId, ext mem.TypeId) (bool, MapperId) {
	mut ip_buf := InferParamsBuf{}
	c.collect_infer_type_params_buf(ext, mut ip_buf)
	if ip_buf.len == 0 {
		ip_buf.free()
		return false, nil_mapper_id
	}
	mut inf_ctx, inf_pooled := c.acquire_inference_context_ptr(ip_buf.view())
	c.infer_types(mut inf_ctx, ck, ext, false, 0)
	inf_mapper := c.compute_inferred_mapper(mut inf_ctx)
	c.release_inference_context_ptr(mut inf_ctx, inf_pooled)
	ip_buf.free()
	return true, inf_mapper
}

@[noinline]
fn (mut c Checker) instantiate_conditional_tuple_infer(ty mem.TypeId, d &TypeData, mapper MapperId, ck mem.TypeId, ext mem.TypeId, ck_d &TypeData, ext_d &TypeData) mem.TypeId {
	ck_e0 := c.store.tuple_elem_at(ck_d.scalar0)
	ext_e0 := c.store.tuple_elem_at(ext_d.scalar0)
	if !ck_e0.is_rest && !ext_e0.is_rest {
		ck_in := ck_e0.element_type
		ext_in := ext_e0.element_type
		if (c.store.flags(ext_in) & tf_never) != 0 {
			if (c.store.flags(ck_in) & tf_never) != 0 {
				return c.instantiate_cond_branch(ty, d, true, mapper, nil_mapper_id)
			}
			mut ck_not_never := (c.store.flags(ck_in) & tf_never) == 0
				&& c.store.kind(ck_in) in [.type_reference, .interface, .object, .literal, .intrinsic,
					.tuple]
			if !ck_not_never && (c.store.flags(ck_in) & tf_union) != 0 {
				ck_ud := c.store.get(ck_in)
				for ui in 0 .. ck_ud.scalar1 {
					um := c.store.type_list_at(ck_ud.scalar0 + ui)
					if (c.store.flags(um) & tf_never) == 0
						&& c.store.kind(um) in [.type_reference, .interface, .object, .literal,
							.intrinsic, .tuple] {
						ck_not_never = true
						break
					}
				}
			}
			if ck_not_never {
				return c.instantiate_cond_branch(ty, d, false, mapper, nil_mapper_id)
			}
		}
		mut ref_match := c.store.kind(ck_in) == .type_reference
			&& c.store.kind(ext_in) == .type_reference
			&& (c.store.get(ck_in).type0 == c.store.get(ext_in).type0
				|| c.same_target_symbol(c.store.get(ck_in).type0, c.store.get(ext_in).type0))
		if !ref_match && (c.store.flags(ck_in) & tf_union) != 0
			&& c.store.kind(ext_in) == .type_reference {
			ck_ud := c.store.get(ck_in)
			ext_t0 := c.store.get(ext_in).type0
			mut has_one_match := false
			mut all_safe := ck_ud.scalar1 > 0
			for ui in 0 .. ck_ud.scalar1 {
				um := c.store.type_list_at(ck_ud.scalar0 + ui)
				um_k := c.store.kind(um)
				if um_k == .type_reference {
					um_t0 := c.store.get(um).type0
					if um_t0 == ext_t0 || c.same_target_symbol(um_t0, ext_t0) {
						has_one_match = true
						continue
					}
				}
				if c.type_contains_outer_type_parameter(um) {
					all_safe = false
					break
				}
			}
			ref_match = all_safe && has_one_match
		}
		if ref_match && !c.type_contains_outer_type_parameter(ext)
			&& c.object_could_contain_type_vars(ext) {
			has_inf, inf_mapper := c.infer_conditional_ext_mapper(ck, ext)
			if has_inf {
				inst_ext := c.instantiate_type(ext, inf_mapper)
				if c.is_type_assignable_to(ck, inst_ext) {
					comb := c.store.combine_type_mappers(inf_mapper, mapper)
					return c.instantiate_cond_branch(ty, d, true, comb, inf_mapper)
				}
				return c.instantiate_cond_branch(ty, d, false, mapper, nil_mapper_id)
			}
		}
		if !ref_match && !c.type_contains_type_parameter(ck_in)
			&& !c.type_contains_outer_type_parameter(ext_in)
			&& c.object_could_contain_type_vars(ext_in)
			&& c.tuple_infer_iface_target_mismatch(ck_in, ext_in) {
			return c.instantiate_cond_branch(ty, d, false, mapper, nil_mapper_id)
		}
	}
	return mem.nil_type_id
}

@[noinline]
fn (mut c Checker) try_fast_type_ref_infer_conditional(ck_d &TypeData, ext_d &TypeData, true_t mem.TypeId, false_t mem.TypeId, outer_mapper MapperId) mem.TypeId {
	if c.in_variance_probe || ck_d.kind != .type_reference || ext_d.kind != .type_reference {
		return mem.nil_type_id
	}
	target := ck_d.type0
	n := int(ck_d.scalar1)
	if target == mem.nil_type_id || target != ext_d.type0 || n <= 0 || n > 15
		|| int(ext_d.scalar1) != n {
		return mem.nil_type_id
	}
	tgt_d := c.store.get(target)
	if (tgt_d.object_flags & of_alias_target) != 0 || tgt_d.kind !in [.interface, .object] {
		return mem.nil_type_id
	}
	mut has_rm := false
	mut rm := ResolvedMembers{}
	if got_rm := c.store.get_members(target) {
		rm = got_rm
		has_rm = true
	}
	mut tp_list_loaded := false
	mut tp_list := empty_view[mem.TypeId]()
	// Pass 1: exact literal mismatch on a non-infer arg backed by a direct required bare-TP property.
	if has_rm && rm.props_len > 0 {
		for i in 0 .. n {
			ca := c.store.type_list_at(ck_d.scalar0 + u32(i))
			ea := c.store.type_list_at(ext_d.scalar0 + u32(i))
			cf := c.store.flags(ca)
			ef := c.store.flags(ea)
			if c.tag_memo_tag_ok(ca, cf) && c.tag_memo_tag_ok(ea, ef) {
				ca_r := c.store.get_regular_type_of_literal_type(ca)
				ea_r := c.store.get_regular_type_of_literal_type(ea)
				if c.tag_memo_tags_distinct(ca_r, ea_r) {
					if !tp_list_loaded {
						tp_list = c.get_type_parameters_of_type(target)
						tp_list_loaded = true
					}
					if tp_list.len == n {
						tpi := tp_list[i]
						for pi in 0 .. rm.props_len {
							prop := c.store.prop_at(rm.props_start + pi)
							if !prop.is_optional() && prop.prop_type == tpi {
								return if outer_mapper != nil_mapper_id {
									c.instantiate_type(false_t, outer_mapper)
								} else {
									false_t
								}
							}
						}
					}
				}
			}
		}
	}
	// Pass 2: every arg is either a distinct unconstrained bare infer TP or an exact-matching invariant type.
	mut sources := [15]mem.TypeId{}
	mut targets := [15]mem.TypeId{}
	mut inf_pos := [15]u8{}
	mut m := 0
	for i in 0 .. n {
		ca := c.store.type_list_at(ck_d.scalar0 + u32(i))
		ea := c.store.type_list_at(ext_d.scalar0 + u32(i))
		if ca == mem.nil_type_id || ca == c.store.error_type || ca == c.store.resolving_type
			|| ea == mem.nil_type_id || ea == c.store.error_type || ea == c.store.resolving_type {
			return mem.nil_type_id
		}
		ed := c.store.get(ea)
		if ed.kind == .type_parameter && (ed.extra_u8 & 1) != 0 && (ed.extra_u8 & 2) == 0 {
			if c.get_constraint_of_type_parameter(ea) != mem.nil_type_id {
				return mem.nil_type_id
			}
			for si in 0 .. m {
				if sources[si] == ea {
					return mem.nil_type_id
				}
			}
			sources[m] = ea
			targets[m] = ca
			inf_pos[m] = u8(i)
			m++
			continue
		}
		if ea != ca || c.object_could_contain_type_vars(ea) {
			return mem.nil_type_id
		}
	}
	if m == 0 {
		return mem.nil_type_id
	}
	// Verify each inferred position actually participates in `target` (reject phantom/unmeasurable TPs).
	mut need_var := false
	mut pos_ok := [15]bool{}
	if has_rm && rm.props_len > 0 {
		if !tp_list_loaded {
			tp_list = c.get_type_parameters_of_type(target)
			tp_list_loaded = true
		}
		if tp_list.len == n {
			for si in 0 .. m {
				tpi := tp_list[int(inf_pos[si])]
				for pi in 0 .. rm.props_len {
					if c.store.prop_at(rm.props_start + pi).prop_type == tpi {
						pos_ok[si] = true
						break
					}
				}
				if !pos_ok[si] {
					need_var = true
				}
			}
		} else {
			need_var = true
		}
	} else {
		need_var = true
	}
	if need_var {
		packed := c.type_variances.get(u64(target)) or { return mem.nil_type_id }
		if packed == 0 || (packed & u64(0x4000000000000000)) != 0 {
			return mem.nil_type_id
		}
		for si in 0 .. m {
			if pos_ok[si] {
				continue
			}
			vv := (packed >> u32(int(inf_pos[si]) * 4)) & u64(0xf)
			if vv != 1 && vv != 2 && vv != 3 {
				return mem.nil_type_id
			}
		}
	}
	inf_mapper := c.store.create_type_mapper(ptr_view(unsafe { &sources[0] }, m),
		ptr_view(unsafe { &targets[0] }, m))
	comb := if outer_mapper != nil_mapper_id {
		c.store.combine_type_mappers(inf_mapper, outer_mapper)
	} else {
		inf_mapper
	}
	return c.instantiate_type(true_t, comb)
}

@[noinline]
fn (mut c Checker) instantiate_conditional_infer_type_ref(ty mem.TypeId, d &TypeData, mapper MapperId, ck mem.TypeId, ext mem.TypeId) mem.TypeId {
	ck_t := c.store.get(ck).type0
	ext_t := c.store.get(ext).type0
	if ck_t != mem.nil_type_id && (ck_t == ext_t || c.same_target_symbol(ck_t, ext_t)) {
		has_inf, inf_mapper := c.infer_conditional_ext_mapper(ck, ext)
		if has_inf {
			inst_ext := c.instantiate_type(ext, inf_mapper)
			if c.is_type_assignable_to(ck, inst_ext) {
				comb := c.store.combine_type_mappers(inf_mapper, mapper)
				return c.instantiate_cond_branch(ty, d, true, comb, inf_mapper)
			}
		}
	}
	return mem.nil_type_id
}

struct FreeTpCollector {
mut:
	visited   [64]u32
	vis_len   int
	excluded  [16]mem.TypeId
	excl_len  int
	base_excl int
	outer_tps [16]mem.TypeId
	outer_len int
}

@[inline]
fn (mut col FreeTpCollector) push_outer_tp(tp mem.TypeId) bool {
	for i in 0 .. col.outer_len {
		if col.outer_tps[i] == tp {
			return true
		}
		if u32(tp) < u32(col.outer_tps[i]) {
			if col.outer_len >= 16 {
				return false
			}
			for j := col.outer_len; j > i; j-- {
				col.outer_tps[j] = col.outer_tps[j - 1]
			}
			col.outer_tps[i] = tp
			col.outer_len++
			return true
		}
	}
	if col.outer_len >= 16 {
		return false
	}
	col.outer_tps[col.outer_len] = tp
	col.outer_len++
	return true
}

@[inline]
fn (col &FreeTpCollector) is_excluded(tp mem.TypeId) bool {
	for i in 0 .. col.excl_len {
		if col.excluded[i] == tp {
			return true
		}
	}
	return false
}

fn (mut c Checker) collect_free_outer_tps(ty mem.TypeId, mut col FreeTpCollector, depth int) bool {
	if ty == mem.nil_type_id {
		return true
	}
	if depth > 20 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return true
	}
	if d.kind == .type_parameter {
		if col.is_excluded(ty) {
			return true
		}
		return col.push_outer_tp(ty)
	}
	if col.excl_len == col.base_excl {
		id32 := u32(ty)
		for i in 0 .. col.vis_len {
			if col.visited[i] == id32 {
				return true
			}
		}
		if col.vis_len >= 64 {
			return false
		}
		col.visited[col.vis_len] = id32
		col.vis_len++
	}
	match d.kind {
		.index, .string_mapping {
			return c.collect_free_outer_tps(d.type0, mut col, depth + 1)
		}
		.indexed_access, .substitution {
			return c.collect_free_outer_tps(d.type0, mut col, depth + 1)
				&& c.collect_free_outer_tps(d.type1, mut col, depth + 1)
		}
		.union, .intersection, .template_literal {
			for i in 0 .. d.scalar1 {
				if !c.collect_free_outer_tps(c.store.type_list_at(d.scalar0 + i), mut col,
					depth + 1) {
					return false
				}
			}
			return true
		}
		.type_reference {
			if d.type0 != mem.nil_type_id
				&& (c.store.get(d.type0).object_flags & of_alias_target) == 0 {
				if !c.collect_free_outer_tps(d.type0, mut col, depth + 1) {
					return false
				}
			}
			for i in 0 .. d.scalar1 {
				if !c.collect_free_outer_tps(c.store.type_list_at(d.scalar0 + i), mut col,
					depth + 1) {
					return false
				}
			}
			return true
		}
		.tuple {
			for i in 0 .. d.scalar1 {
				el := c.store.tuple_elem_at(d.scalar0 + i).element_type
				if !c.collect_free_outer_tps(el, mut col, depth + 1) {
					return false
				}
			}
			return true
		}
		.conditional {
			tt := c.store.cond_branch_raw(d, true)
			ft := c.store.cond_branch_raw(d, false)
			if tt == mem.nil_type_id || ft == mem.nil_type_id {
				return false
			}
			return c.collect_free_outer_tps(d.type0, mut col, depth + 1)
				&& c.collect_free_outer_tps(d.type1, mut col, depth + 1)
				&& c.collect_free_outer_tps(tt, mut col, depth + 1)
				&& c.collect_free_outer_tps(ft, mut col, depth + 1)
		}
		.mapped {
			prev_excl := col.excl_len
			if d.type0 != mem.nil_type_id && !col.is_excluded(d.type0) {
				if col.excl_len >= 16 {
					return false
				}
				col.excluded[col.excl_len] = d.type0
				col.excl_len++
			}
			ex := c.store.type_extra_of(d)
			ok := c.collect_free_outer_tps(d.type1, mut col, depth + 1)
				&& c.collect_free_outer_tps(ex.type2, mut col, depth + 1)
				&& c.collect_free_outer_tps(ex.type3, mut col, depth + 1)
				&& (ex.alias_sym == 0
					|| c.collect_free_outer_tps(mem.TypeId(ex.alias_sym), mut col, depth + 1))
			col.excl_len = prev_excl
			return ok
		}
		.object, .interface {
			if (d.object_flags & of_single_signature_type) != 0 {
				sid := mem.SignatureId(d.scalar0)
				if sid == mem.nil_signature_id {
					return true
				}
				sig := c.store.get_sig(sid)
				if sig.is_no_free_tv() {
					return true
				}
				if sig.is_lazy_shell() || sig.target != mem.nil_signature_id
					|| sig.mapper != nil_mapper_id || sig.type_params_len != 0
					|| sig.has_type_predicate() || sig.resolved_ret_type == mem.nil_type_id
					|| sig.params_len > 8 {
					return false
				}
				if !c.collect_free_outer_tps(sig.this_param_type, mut col, depth + 1)
					|| !c.collect_free_outer_tps(sig.resolved_ret_type, mut col, depth + 1) {
					return false
				}
				for pi in 0 .. sig.params_len {
					pt := c.store.sig_param_at(sig.params_start + pi).param_type
					if !c.collect_free_outer_tps(pt, mut col, depth + 1) {
						return false
					}
				}
				return true
			}
			if d.kind == .interface && (d.object_flags & of_anonymous) == 0 {
				return (d.object_flags & of_alias_target) != 0
					|| c.interface_is_top_level(d.symbol)
			}
			if (d.object_flags & of_anonymous) != 0 {
				if rm := c.store.get_members(ty) {
					if rm.indices_len != 0 || rm.call_sigs_len != 0 || rm.ctor_sigs_len != 0
						|| rm.props_len > 16 {
						return false
					}
					for pi in 0 .. rm.props_len {
						p := c.store.prop_at(rm.props_start + pi)
						if !c.collect_free_outer_tps(p.prop_type, mut col, depth + 1) {
							return false
						}
						wt := c.store.prop_write_type(p)
						if wt != p.prop_type && !c.collect_free_outer_tps(wt, mut col, depth + 1) {
							return false
						}
					}
					return true
				}
				if (d.object_flags & of_instantiated) != 0 && d.type0 != mem.nil_type_id
					&& d.scalar0 != 0 && d.scalar1 == 0 {
					md1 := c.store.mappers.get(d.scalar0)
					if md1.kind() == .simple {
						if !c.collect_free_outer_tps(md1.target(), mut col, depth + 1) {
							return false
						}
						prev_excl := col.excl_len
						src := md1.source()
						if src != mem.nil_type_id && !col.is_excluded(src) {
							if col.excl_len >= 16 {
								return false
							}
							col.excluded[col.excl_len] = src
							col.excl_len++
						}
						ok := c.collect_free_outer_tps(d.type0, mut col, depth + 1)
						col.excl_len = prev_excl
						return ok
					}
					if md1.kind() == .array && md1.list_len() <= 8 {
						ln := md1.list_len()
						st_i := md1.list_start()
						for mi in 0 .. ln {
							pair := c.store.mapper_pairs.get(st_i + mi)
							if !c.collect_free_outer_tps(pair.target, mut col, depth + 1) {
								return false
							}
						}
						prev_excl := col.excl_len
						for mi in 0 .. ln {
							src := c.store.mapper_pairs.get(st_i + mi).source
							if src != mem.nil_type_id && !col.is_excluded(src) {
								if col.excl_len >= 16 {
									col.excl_len = prev_excl
									return false
								}
								col.excluded[col.excl_len] = src
								col.excl_len++
							}
						}
						ok := c.collect_free_outer_tps(d.type0, mut col, depth + 1)
						col.excl_len = prev_excl
						return ok
					}
				}
			}
			return false
		}
		else {
			return false
		}
	}
}

@[inline]
fn hash_shadow_key(root_ty mem.TypeId, alias_sym GlobalSymbolId, flags_mode u16, args &mem.TypeId, n int) u64 {
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ (u64(root_ty) << 17) ^ (u64(alias_sym) * u64(0x94d0_49bb_1331_11eb)) ^ (u64(flags_mode) << 48) ^ u64(n)
	for i in 0 .. n {
		h ^= u64(unsafe { args[i] }) + u64(0x9e37_79b9_7f4a_7c15) + (h << 6) + (h >> 2)
		h *= u64(0xbf58_476d_1ce4_e5b9)
	}
	h ^= h >> 31
	return if h <= 1 { h ^ u64(0x9e37_79b9_7f4a_7c15) } else { h }
}

@[inline]
fn (c &Checker) can_use_shadow_cache(mapper MapperId) bool {
	if c.in_variance_probe || c.suppress_errors {
		return false
	}
	if c.resolving_declared_symbols.count() > 0 || c.resolving_members.count() > 0 {
		return false
	}
	if c.instantiation_depth >= max_instantiation_depth - 4
		|| c.current_inst_count + 32 >= max_instantiation_count {
		return false
	}
	m_id := u32(mapper)
	if m_id != 0 && c.store.mappers.get(m_id).kind() == .function {
		return false
	}
	return true
}

@[noinline]
fn (mut c Checker) get_cond_shadow_meta_id(ty mem.TypeId, d &TypeData) u32 {
	mut wc := c.store.ensure_worker_shadow_cache(c.worker_id) or {
		unsafe { &WorkerShadowCache(nil) }
	}
	mslot := int(u32(ty) & u32(worker_shadow_meta_l1_slots - 1))
	if !isnil(wc) {
		mid := wc.meta_l1[mslot]
		if mid != 0 && c.store.get_shadow_root_meta(mid).root_ty == ty {
			return mid
		}
	}
	existing := c.store.lookup_shadow_root_meta(ty)
	if existing != 0 {
		if !isnil(wc) {
			wc.meta_l1[mslot] = existing
		}
		return existing
	}
	mut meta := ShadowRootMeta{
		root_ty: ty
	}
	mut ip_buf := InferParamsBuf{}
	if d.type1 != mem.nil_type_id && c.object_could_contain_type_vars(d.type1) {
		c.collect_infer_type_params_buf(d.type1, mut ip_buf)
	}
	mut col := FreeTpCollector{}
	mut eligible := ip_buf.len <= 8
	if eligible {
		for bi in 0 .. ip_buf.len {
			itp := ip_buf.view()[bi]
			meta.bound_infers[bi] = itp
			col.excluded[col.excl_len] = itp
			col.excl_len++
		}
		meta.infer_len = u8(ip_buf.len)
		col.base_excl = col.excl_len
		tt := c.store.cond_branch_raw(d, true)
		ft := c.store.cond_branch_raw(d, false)
		eligible = tt != mem.nil_type_id && ft != mem.nil_type_id
			&& c.collect_free_outer_tps(d.type0, mut col, 0)
			&& c.collect_free_outer_tps(d.type1, mut col, 0)
			&& c.collect_free_outer_tps(tt, mut col, 0)
			&& c.collect_free_outer_tps(ft, mut col, 0)
	}
	ip_buf.free()
	if eligible && col.outer_len > 0 {
		meta.eligible = 1
		meta.outer_len = u8(col.outer_len)
		for i in 0 .. col.outer_len {
			meta.outer_tps[i] = col.outer_tps[i]
		}
	}
	id := c.store.store_shadow_root_meta(meta)
	if !isnil(wc) {
		wc.meta_l1[mslot] = id
	}
	return id
}

@[noinline]
fn (mut c Checker) get_mapped_shadow_meta_id(ty mem.TypeId, d &TypeData) u32 {
	mut wc := c.store.ensure_worker_shadow_cache(c.worker_id) or {
		unsafe { &WorkerShadowCache(nil) }
	}
	mslot := int(u32(ty) & u32(worker_shadow_meta_l1_slots - 1))
	if !isnil(wc) {
		mid := wc.meta_l1[mslot]
		if mid != 0 && c.store.get_shadow_root_meta(mid).root_ty == ty {
			return mid
		}
	}
	existing := c.store.lookup_shadow_root_meta(ty)
	if existing != 0 {
		if !isnil(wc) {
			wc.meta_l1[mslot] = existing
		}
		return existing
	}
	mut meta := ShadowRootMeta{
		root_ty:     ty
		bound_param: d.type0
	}
	mut hom_var := mem.nil_type_id
	ex := c.store.type_extra_of(d)
	d_con := c.store.get(ex.type2)
	if ex.alias_sym != 0 {
		hom_var = mem.TypeId(ex.alias_sym)
	} else if d_con.kind == .index {
		hom_var = d_con.type0
	} else if d_con.kind == .type_parameter {
		tp_con := c.get_constraint_of_type_parameter(ex.type2)
		if tp_con != mem.nil_type_id && c.store.get(tp_con).kind == .index {
			hom_var = c.store.get(tp_con).type0
		}
	}
	mut col := FreeTpCollector{}
	mut eligible := d.type0 != mem.nil_type_id
	if eligible {
		col.excluded[0] = d.type0
		col.excl_len = 1
		col.base_excl = 1
		eligible = c.collect_free_outer_tps(d.type1, mut col, 0)
			&& c.collect_free_outer_tps(ex.type2, mut col, 0)
			&& c.collect_free_outer_tps(ex.type3, mut col, 0)
			&& (hom_var == mem.nil_type_id || c.collect_free_outer_tps(hom_var, mut col, 0))
	}
	if eligible && col.outer_len > 0 {
		meta.eligible = 2
		meta.outer_len = u8(col.outer_len)
		for i in 0 .. col.outer_len {
			meta.outer_tps[i] = col.outer_tps[i]
		}
	}
	id := c.store.store_shadow_root_meta(meta)
	if !isnil(wc) {
		wc.meta_l1[mslot] = id
	}
	return id
}

@[noinline]
fn (mut c Checker) instantiate_conditional_shadow_hot(ty mem.TypeId, d &TypeData, mapper MapperId) mem.TypeId {
	meta_id := c.get_cond_shadow_meta_id(ty, d)
	if meta_id == 0 {
		return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
	}
	meta := c.store.get_shadow_root_meta(meta_id)
	if meta.eligible != 1 || meta.outer_len == 0 {
		return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
	}
	for bi in 0 .. int(meta.infer_len) {
		itp := meta.bound_infers[bi]
		if c.store.map_type_param(mapper, itp) != itp {
			return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
		}
	}
	k := int(meta.outer_len)
	mut proj_args := [16]mem.TypeId{}
	for i in 0 .. k {
		pa := c.store.map_type_param(mapper, meta.outer_tps[i])
		if pa == mem.nil_type_id || pa == c.store.error_type || pa == c.store.resolving_type {
			return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
		}
		proj_args[i] = pa
	}
	d_asym := GlobalSymbolId(c.store.type_extra_of(d).alias_sym)
	sh := hash_shadow_key(ty, d_asym, 0, unsafe { &proj_args[0] }, k)
	mut wc := c.store.ensure_worker_shadow_cache(c.worker_id) or {
		unsafe { &WorkerShadowCache(nil) }
	}
	l1_idx := int(sh & u64(worker_shadow_l1_slots - 1))
	if !isnil(wc) {
		eid := wc.shadow_l1[l1_idx]
		if eid != 0 {
			ce := c.store.get_cond_shadow(eid)
			if ce.hash64 == sh && ce.root_ty == ty && ce.alias_sym == d_asym
				&& ce.flags_mode == 0 && ce.args_len == u16(k)
				&& c.store.type_list_matches_ptr(ce.args_start, unsafe { &proj_args[0] }, k) {
				if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
					c.current_inst_count += int(ce.inst_cost)
					return ce.result
				}
				return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
			}
		}
	}
	eid_shared := c.store.lookup_cond_shadow(sh, ty, d_asym, 0, unsafe { &proj_args[0] },
		k)
	if eid_shared != 0 {
		ce := c.store.get_cond_shadow(eid_shared)
		if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
			if !isnil(wc) {
				wc.shadow_l1[l1_idx] = eid_shared
			}
			c.current_inst_count += int(ce.inst_cost)
			return ce.result
		}
		return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
	}
	gate := c.begin_rel_cycle_gate()
	mut owns_work := false
	mut fact := sh & ((u64(1) << 40) - 1)
	if fact == 0 {
		fact = 1
	}
	if c.store.shared && !c.store.disable_cond_work && !isnil(c.store.cond_work)
		&& c.instantiation_depth <= 8 {
		owns_work = c.store.cond_work.begin(fact, c.worker_id, c.cancel)
		eid_after := c.store.lookup_cond_shadow(sh, ty, d_asym, 0, unsafe { &proj_args[0] },
			k)
		if eid_after != 0 {
			ce := c.store.get_cond_shadow(eid_after)
			if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
				if owns_work {
					c.store.cond_work.end(fact, false)
				}
				if !isnil(wc) {
					wc.shadow_l1[l1_idx] = eid_after
				}
				c.current_inst_count += int(ce.inst_cost)
				return ce.result
			}
		}
	}
	inst_before := c.local_inst_count
	diags0 := c.diagnostics.len
	fdiags0 := c.file_diagnostics.len
	sup_hit0 := c.suppressed_diag_hit
	c.suppressed_diag_hit = false
	res := c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
	raw_delta := c.local_inst_count - inst_before
	mut inst_cost := if raw_delta > 0 { u32(raw_delta) } else { u32(1) }
	if inst_cost > 50000 {
		inst_cost = 50000
	}
	cycle_ok := gate.is_cycle_ok(c)
	ok_to_cache := res != mem.nil_type_id && res != c.store.error_type
		&& res != c.store.resolving_type && cycle_ok
		&& c.diagnostics.len == diags0 && c.file_diagnostics.len == fdiags0
		&& !c.suppressed_diag_hit
	c.suppressed_diag_hit = sup_hit0 || c.suppressed_diag_hit
	if ok_to_cache && raw_delta >= 8 {
		eid_new := c.store.store_cond_shadow(sh, ty, d_asym, 0, unsafe { &proj_args[0] },
			k, res, inst_cost)
		if eid_new != 0 {
			c.store.set_shadow_root_bit(ty)
			if !isnil(wc) {
				wc.shadow_l1[l1_idx] = eid_new
			}
			canon_res := c.store.get_cond_shadow(eid_new).result
			if owns_work {
				c.store.cond_work.end(fact, false)
			}
			return canon_res
		}
	}
	if owns_work {
		c.store.cond_work.end(fact, true)
	}
	return res
}

@[noinline]
fn (mut c Checker) instantiate_conditional_lazy_mapper(ty mem.TypeId, d &TypeData, root_ty mem.TypeId, m1 MapperId, mapper MapperId) mem.TypeId {
	root_d := c.store.get(root_ty)
	d_asym := GlobalSymbolId(c.store.type_extra_of(d).alias_sym)
	if root_d.kind != .conditional || d_asym != GlobalSymbolId(c.store.type_extra_of(root_d).alias_sym) {
		return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
	}
	meta_id := c.get_cond_shadow_meta_id(root_ty, root_d)
	if meta_id == 0 {
		return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
	}
	meta := c.store.get_shadow_root_meta(meta_id)
	if meta.eligible != 1 || meta.outer_len == 0 {
		return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
	}
	for bi in 0 .. int(meta.infer_len) {
		itp := meta.bound_infers[bi]
		if c.store.map_type_param(m1, itp) != itp || c.store.map_type_param(mapper, itp) != itp {
			return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
		}
	}
	k := int(meta.outer_len)
	mut proj_args := [16]mem.TypeId{}
	for i in 0 .. k {
		tp := meta.outer_tps[i]
		t1 := c.store.map_type_param(m1, tp)
		pa := if t1 == tp {
			c.store.map_type_param(mapper, tp)
		} else {
			c.instantiate_type(t1, mapper)
		}
		if pa == mem.nil_type_id || pa == c.store.error_type || pa == c.store.resolving_type {
			return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
		}
		proj_args[i] = pa
	}
	sh := hash_shadow_key(root_ty, d_asym, 0, unsafe { &proj_args[0] }, k)
	mut wc := c.store.ensure_worker_shadow_cache(c.worker_id) or {
		unsafe { &WorkerShadowCache(nil) }
	}
	l1_idx := int(sh & u64(worker_shadow_l1_slots - 1))
	if !isnil(wc) {
		eid := wc.shadow_l1[l1_idx]
		if eid != 0 {
			ce := c.store.get_cond_shadow(eid)
			if ce.hash64 == sh && ce.root_ty == root_ty && ce.alias_sym == d_asym
				&& ce.flags_mode == 0 && ce.args_len == u16(k)
				&& c.store.type_list_matches_ptr(ce.args_start, unsafe { &proj_args[0] }, k) {
				if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
					c.current_inst_count += int(ce.inst_cost)
					return ce.result
				}
				return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
			}
		}
	}
	eid_shared := c.store.lookup_cond_shadow(sh, root_ty, d_asym, 0, unsafe { &proj_args[0] },
		k)
	if eid_shared != 0 {
		ce := c.store.get_cond_shadow(eid_shared)
		if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
			if !isnil(wc) {
				wc.shadow_l1[l1_idx] = eid_shared
			}
			c.current_inst_count += int(ce.inst_cost)
			return ce.result
		}
		return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
	}
	gate := c.begin_rel_cycle_gate()
	mut owns_work := false
	mut fact := sh & ((u64(1) << 40) - 1)
	if fact == 0 {
		fact = 1
	}
	if c.store.shared && !c.store.disable_cond_work && !isnil(c.store.cond_work)
		&& c.instantiation_depth <= 8 {
		owns_work = c.store.cond_work.begin(fact, c.worker_id, c.cancel)
		eid_after := c.store.lookup_cond_shadow(sh, root_ty, d_asym, 0, unsafe { &proj_args[0] },
			k)
		if eid_after != 0 {
			ce := c.store.get_cond_shadow(eid_after)
			if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
				if owns_work {
					c.store.cond_work.end(fact, false)
				}
				if !isnil(wc) {
					wc.shadow_l1[l1_idx] = eid_after
				}
				c.current_inst_count += int(ce.inst_cost)
				return ce.result
			}
		}
	}
	flat_m := c.store.create_type_mapper(ptr_view(unsafe { &meta.outer_tps[0] }, k),
		ptr_view(unsafe { &proj_args[0] }, k))
	inst_before := c.local_inst_count
	diags0 := c.diagnostics.len
	fdiags0 := c.file_diagnostics.len
	sup_hit0 := c.suppressed_diag_hit
	c.suppressed_diag_hit = false
	res := c.instantiate_conditional_type_worker_untracked(root_ty, root_d, flat_m)
	raw_delta := c.local_inst_count - inst_before
	mut inst_cost := if raw_delta > 0 { u32(raw_delta) } else { u32(1) }
	if inst_cost > 50000 {
		inst_cost = 50000
	}
	cycle_ok := gate.is_cycle_ok(c)
	ok_to_cache := res != mem.nil_type_id && res != c.store.error_type
		&& res != c.store.resolving_type && cycle_ok
		&& c.diagnostics.len == diags0 && c.file_diagnostics.len == fdiags0
		&& !c.suppressed_diag_hit
	c.suppressed_diag_hit = sup_hit0 || c.suppressed_diag_hit
	if ok_to_cache && raw_delta >= 8 {
		eid_new := c.store.store_cond_shadow(sh, root_ty, d_asym, 0, unsafe { &proj_args[0] },
			k, res, inst_cost)
		if eid_new != 0 {
			c.store.set_shadow_root_bit(root_ty)
			if !isnil(wc) {
				wc.shadow_l1[l1_idx] = eid_new
			}
			canon_res := c.store.get_cond_shadow(eid_new).result
			if owns_work {
				c.store.cond_work.end(fact, false)
			}
			return canon_res
		}
	}
	if owns_work {
		c.store.cond_work.end(fact, true)
	}
	return res
}

@[noinline]
fn (mut c Checker) try_promote_cond_shadow(ty mem.TypeId, d &TypeData, mapper MapperId, res mem.TypeId, raw_delta u64) mem.TypeId {
	if !c.can_use_shadow_cache(mapper) {
		return res
	}
	meta_id := c.get_cond_shadow_meta_id(ty, d)
	if meta_id == 0 {
		return res
	}
	meta := c.store.get_shadow_root_meta(meta_id)
	if meta.eligible != 1 || meta.outer_len == 0 {
		return res
	}
	for bi in 0 .. int(meta.infer_len) {
		itp := meta.bound_infers[bi]
		if c.store.map_type_param(mapper, itp) != itp {
			return res
		}
	}
	k := int(meta.outer_len)
	mut proj_args := [16]mem.TypeId{}
	for i in 0 .. k {
		pa := c.store.map_type_param(mapper, meta.outer_tps[i])
		if pa == mem.nil_type_id || pa == c.store.error_type || pa == c.store.resolving_type {
			return res
		}
		proj_args[i] = pa
	}
	d_asym := GlobalSymbolId(c.store.type_extra_of(d).alias_sym)
	sh := hash_shadow_key(ty, d_asym, 0, unsafe { &proj_args[0] }, k)
	mut inst_cost := if raw_delta > 0 { u32(raw_delta) } else { u32(1) }
	if inst_cost > 50000 {
		inst_cost = 50000
	}
	eid_new := c.store.store_cond_shadow(sh, ty, d_asym, 0, unsafe { &proj_args[0] },
		k, res, inst_cost)
	if eid_new != 0 {
		c.store.set_shadow_root_bit(ty)
		mut wc := c.store.ensure_worker_shadow_cache(c.worker_id) or {
			unsafe { &WorkerShadowCache(nil) }
		}
		if !isnil(wc) {
			l1_idx := int(sh & u64(worker_shadow_l1_slots - 1))
			wc.shadow_l1[l1_idx] = eid_new
		}
		return c.store.get_cond_shadow(eid_new).result
	}
	return res
}

@[noinline]
fn (mut c Checker) instantiate_conditional_type_worker(ty mem.TypeId, d &TypeData, mapper MapperId) mem.TypeId {
	if !c.store.disable_cond_shadow {
		if d.scalar0 != 0 && d.scalar1 != 0 && c.can_use_shadow_cache(mapper)
			&& c.can_use_shadow_cache(MapperId(d.scalar1)) {
			return c.instantiate_conditional_lazy_mapper(ty, d, mem.TypeId(d.scalar0),
				MapperId(d.scalar1), mapper)
		}
		if c.store.has_shadow_root_bit(ty) {
			if c.can_use_shadow_cache(mapper) {
				return c.instantiate_conditional_shadow_hot(ty, d, mapper)
			}
			return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
		}
		if c.instantiation_depth <= 16 && c.can_use_shadow_cache(mapper) {
			gate := c.begin_rel_cycle_gate()
			inst_before := c.local_inst_count
			diags0 := c.diagnostics.len
			fdiags0 := c.file_diagnostics.len
			sup_hit0 := c.suppressed_diag_hit
			c.suppressed_diag_hit = false
			res := c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
			raw_delta := c.local_inst_count - inst_before
			cycle_ok := gate.is_cycle_ok(c)
			ok_to_cache := raw_delta >= 8 && res != mem.nil_type_id
				&& res != c.store.error_type && res != c.store.resolving_type && cycle_ok
				&& c.diagnostics.len == diags0 && c.file_diagnostics.len == fdiags0
				&& !c.suppressed_diag_hit
			c.suppressed_diag_hit = sup_hit0 || c.suppressed_diag_hit
			if ok_to_cache {
				return c.try_promote_cond_shadow(ty, d, mapper, res, raw_delta)
			}
			return res
		}
	}
	return c.instantiate_conditional_type_worker_untracked(ty, d, mapper)
}

@[inline]
fn (mut c Checker) instantiate_conditional_type_worker_untracked(ty mem.TypeId, d &TypeData, mapper MapperId) mem.TypeId {
	ck_orig := d.type0
	if c.store.kind(ck_orig) == .type_parameter {
		mapped_ck := c.store.map_type_param(mapper, ck_orig)
		if (c.store.flags(mapped_ck) & tf_union) != 0 {
			if c.strict_null_checks() {
				tt_tmpl, _ := c.store.cond_branch_uninst_template(d, true)
				ft_tmpl, ft_m := c.store.cond_branch_uninst_template(d, false)
				if tt_tmpl != mem.nil_type_id && (c.store.flags(tt_tmpl) & tf_never) != 0
					&& c.cond_branch_tmpl_equals_tp(ft_tmpl, ft_m, ck_orig) {
					strip_mask := non_nullable_cond_strip_mask(c.store, d.type1)
					if strip_mask != 0 {
						if nn := c.try_strip_nullish_union(mapped_ck, strip_mask) {
							return nn
						}
					}
				}
			}
			return c.instantiate_conditional_distributive_union(ty, d, mapper, ck_orig,
				mapped_ck)
		}
	}
	$if kestrel_prof ? {
		t0 := prof_now_ns()
		res_c := c.instantiate_conditional_type_worker_body(ty, d, mapper)
		root_id := if d.scalar0 != 0 { (u64(d.scalar0) << 32) | u64(ty) } else { u64(ty) }
		sh := c.prof_shadow_mapper_key(root_id, mapper)
		prof_record_cond(c, u32(ty), d, mapper, sh, false, prof_now_ns() - t0)
		return res_c
	}
	return c.instantiate_conditional_type_worker_body(ty, d, mapper)
}

@[inline]
fn (mut c Checker) instantiate_conditional_type_worker_body(ty mem.TypeId, d &TypeData, mapper MapperId) mem.TypeId {
	d_type0 := d.type0
	d_type1 := d.type1
	d_scalar0 := d.scalar0
	d_scalar1 := d.scalar1
	ck := c.instantiate_type(d_type0, mapper)
	ext := c.instantiate_type(d_type1, mapper)
	if c.store.kind(d_type0) == .type_parameter && (c.store.flags(ck) & tf_never) != 0 {
		return c.store.never_type
	}
	if c.strict_null_checks() && c.store.kind(d_type0) == .type_parameter {
		tt_tmpl, _ := c.store.cond_branch_uninst_template(d, true)
		ft_tmpl, ft_m := c.store.cond_branch_uninst_template(d, false)
		if tt_tmpl != mem.nil_type_id && (c.store.flags(tt_tmpl) & tf_never) != 0
			&& c.cond_branch_tmpl_equals_tp(ft_tmpl, ft_m, d_type0) {
			strip_mask := non_nullable_cond_strip_mask(c.store, ext)
			if strip_mask != 0 {
				if nn := c.try_strip_nullish_union(ck, strip_mask) {
					return nn
				}
			}
		}
	}
	ck_d := c.store.get(ck)
	ext_d := c.store.get(ext)
	if ck_d.kind == .tuple && ext_d.kind == .tuple && ck_d.scalar1 == 1 && ext_d.scalar1 == 1 {
		res_tup := c.instantiate_conditional_tuple_infer(ty, d, mapper, ck, ext, ck_d, ext_d)
		if res_tup != mem.nil_type_id {
			return res_tup
		}
	}
	ext_has_outer := c.type_contains_outer_type_parameter(ext)
	if !ext_has_outer && ck_d.kind == .type_reference && ext_d.kind == .type_reference
		&& ck_d.type0 != mem.nil_type_id && ck_d.type0 == ext_d.type0
		&& ck_d.scalar1 == ext_d.scalar1 && ck_d.scalar1 > 0
		&& c.object_could_contain_type_vars(ext) {
		tt_f := c.cond_true_type(ty)
		ft_f := c.cond_false_type(ty)
		res_fast := c.try_fast_type_ref_infer_conditional(ck_d, ext_d, tt_f, ft_f,
			mapper)
		if res_fast != mem.nil_type_id {
			return res_fast
		}
	}
	ck_has_tp := c.type_contains_type_parameter(ck)
	ck_is_any := (c.store.flags(ck) & tf_any) != 0
	if !ext_has_outer && (ck_has_tp || ck_is_any) && ck_d.kind == .type_reference
		&& ext_d.kind == .type_reference && c.object_could_contain_type_vars(ext) {
		res_tr := c.instantiate_conditional_infer_type_ref(ty, d, mapper, ck, ext)
		if res_tr != mem.nil_type_id {
			return res_tr
		}
	}
	if !ck_has_tp && !ext_has_outer && !ck_is_any {
		if c.object_could_contain_type_vars(ext) {
			has_inf, inf_mapper := c.infer_conditional_ext_mapper(ck, ext)
			if has_inf {
				inst_ext := c.instantiate_type(ext, inf_mapper)
				if c.is_type_assignable_to(ck, inst_ext) {
					comb := c.store.combine_type_mappers(inf_mapper, mapper)
					return c.instantiate_cond_branch(ty, d, true, comb, inf_mapper)
				}
				return c.instantiate_cond_branch(ty, d, false, mapper, nil_mapper_id)
			}
		}
		if c.is_type_assignable_to(ck, ext) {
			return c.instantiate_cond_branch(ty, d, true, mapper, nil_mapper_id)
		}
		return c.instantiate_cond_branch(ty, d, false, mapper, nil_mapper_id)
	}
	mut root_ty := ty
	mut eff_m := mapper
	if d_scalar0 != 0 && d_scalar1 != 0 {
		if c.cond_template_combine_safe(MapperId(d_scalar1), mapper, nil_mapper_id) {
			root_ty = mem.TypeId(d_scalar0)
			eff_m = c.store.combine_type_mappers(MapperId(d_scalar1), mapper)
			if ck == d_type0 && ext == d_type1 && eff_m == MapperId(d_scalar1) {
				return ty
			}
		}
	} else if d_scalar1 == 0 && ck == d_type0 && ext == d_type1 && eff_m == nil_mapper_id {
		return ty
	}
	if root_ty != mem.nil_type_id && eff_m != nil_mapper_id
		&& c.store.mappers.get(u32(eff_m)).kind() != .function {
		return c.get_conditional_type_with_root(ck, ext, mem.nil_type_id, mem.nil_type_id,
			root_ty, eff_m)
	}
	tt := c.instantiate_cond_branch(ty, d, true, mapper, nil_mapper_id)
	ft := c.instantiate_cond_branch(ty, d, false, mapper, nil_mapper_id)
	t_raw := c.store.cond_branch_raw(d, true)
	f_raw := c.store.cond_branch_raw(d, false)
	if ck == d_type0 && ext == d_type1 && tt == t_raw && ft == f_raw {
		return ty
	}
	return c.get_conditional_type_with_root(ck, ext, tt, ft, root_ty, eff_m)
}

@[noinline]
fn (mut c Checker) instantiate_mapped_shadow_hot(ty mem.TypeId, d &TypeData, mapper MapperId) mem.TypeId {
	meta_id := c.get_mapped_shadow_meta_id(ty, d)
	if meta_id == 0 {
		return c.instantiate_mapped_type_worker_untracked(d, mapper)
	}
	meta := c.store.get_shadow_root_meta(meta_id)
	if meta.eligible != 2 || meta.outer_len == 0 || meta.bound_param == mem.nil_type_id {
		return c.instantiate_mapped_type_worker_untracked(d, mapper)
	}
	if c.store.map_type_param(mapper, meta.bound_param) != meta.bound_param {
		return c.instantiate_mapped_type_worker_untracked(d, mapper)
	}
	k := int(meta.outer_len)
	mut proj_args := [16]mem.TypeId{}
	for i in 0 .. k {
		pa := c.store.map_type_param(mapper, meta.outer_tps[i])
		if pa == mem.nil_type_id || pa == c.store.error_type || pa == c.store.resolving_type {
			return c.instantiate_mapped_type_worker_untracked(d, mapper)
		}
		proj_args[i] = pa
	}
	d_asym := GlobalSymbolId(c.store.type_extra_of(d).alias_sym)
	sh := hash_shadow_key(ty, d_asym, 1, unsafe { &proj_args[0] }, k)
	mut wc := c.store.ensure_worker_shadow_cache(c.worker_id) or {
		unsafe { &WorkerShadowCache(nil) }
	}
	l1_idx := int(sh & u64(worker_shadow_l1_slots - 1))
	if !isnil(wc) {
		eid := wc.shadow_l1[l1_idx]
		if eid != 0 {
			ce := c.store.get_cond_shadow(eid)
			if ce.hash64 == sh && ce.root_ty == ty && ce.alias_sym == d_asym
				&& ce.flags_mode == 1 && ce.args_len == u16(k)
				&& c.store.type_list_matches_ptr(ce.args_start, unsafe { &proj_args[0] }, k) {
				if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
					c.current_inst_count += int(ce.inst_cost)
					return ce.result
				}
				return c.instantiate_mapped_type_worker_untracked(d, mapper)
			}
		}
	}
	eid_shared := c.store.lookup_cond_shadow(sh, ty, d_asym, 1, unsafe { &proj_args[0] },
		k)
	if eid_shared != 0 {
		ce := c.store.get_cond_shadow(eid_shared)
		if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
			if !isnil(wc) {
				wc.shadow_l1[l1_idx] = eid_shared
			}
			c.current_inst_count += int(ce.inst_cost)
			return ce.result
		}
		return c.instantiate_mapped_type_worker_untracked(d, mapper)
	}
	mut owns_work := false
	mut fact := sh & ((u64(1) << 40) - 1)
	if fact == 0 {
		fact = 1
	}
	if c.store.shared && !c.store.disable_cond_work && !isnil(c.store.cond_work)
		&& c.instantiation_depth <= 8 && c.resolving_mapped_types.count() == 0 {
		owns_work = c.store.cond_work.begin(fact, c.worker_id, c.cancel)
		eid_after := c.store.lookup_cond_shadow(sh, ty, d_asym, 1, unsafe { &proj_args[0] },
			k)
		if eid_after != 0 {
			ce := c.store.get_cond_shadow(eid_after)
			if c.current_inst_count + int(ce.inst_cost) <= max_instantiation_count {
				if owns_work {
					c.store.cond_work.end(fact, false)
				}
				if !isnil(wc) {
					wc.shadow_l1[l1_idx] = eid_after
				}
				c.current_inst_count += int(ce.inst_cost)
				return ce.result
			}
		}
	}
	inst_before := c.local_inst_count
	gate := c.begin_rel_cycle_gate()
	diags0 := c.diagnostics.len
	fdiags0 := c.file_diagnostics.len
	sup_hit0 := c.suppressed_diag_hit
	c.suppressed_diag_hit = false
	res := c.instantiate_mapped_type_worker_untracked(d, mapper)
	raw_delta := c.local_inst_count - inst_before
	mut inst_cost := if raw_delta > 0 { u32(raw_delta) } else { u32(1) }
	if inst_cost > 50000 {
		inst_cost = 50000
	}
	cycle_ok := gate.is_cycle_ok(c)
	ok_to_cache := res != mem.nil_type_id && res != c.store.error_type
		&& res != c.store.resolving_type && cycle_ok
		&& c.diagnostics.len == diags0 && c.file_diagnostics.len == fdiags0
		&& !c.suppressed_diag_hit && c.resolving_mapped_types.count() == 0
	c.suppressed_diag_hit = sup_hit0 || c.suppressed_diag_hit
	if ok_to_cache && raw_delta >= 8 {
		eid_new := c.store.store_cond_shadow(sh, ty, d_asym, 1, unsafe { &proj_args[0] },
			k, res, inst_cost)
		if eid_new != 0 {
			if !isnil(wc) {
				wc.shadow_l1[l1_idx] = eid_new
			}
			canon_res := c.store.get_cond_shadow(eid_new).result
			if owns_work {
				c.store.cond_work.end(fact, false)
			}
			return canon_res
		}
	}
	if owns_work {
		c.store.cond_work.end(fact, true)
	}
	return res
}

@[noinline]
fn (mut c Checker) try_promote_mapped_shadow(ty mem.TypeId, d &TypeData, mapper MapperId, res mem.TypeId, raw_delta u64) mem.TypeId {
	if c.resolving_mapped_types.count() > 0 || !c.can_use_shadow_cache(mapper) {
		return res
	}
	meta_id := c.get_mapped_shadow_meta_id(ty, d)
	if meta_id == 0 {
		return res
	}
	meta := c.store.get_shadow_root_meta(meta_id)
	if meta.eligible != 2 || meta.outer_len == 0 || meta.bound_param == mem.nil_type_id {
		return res
	}
	if c.store.map_type_param(mapper, meta.bound_param) != meta.bound_param {
		return res
	}
	k := int(meta.outer_len)
	mut proj_args := [16]mem.TypeId{}
	for i in 0 .. k {
		pa := c.store.map_type_param(mapper, meta.outer_tps[i])
		if pa == mem.nil_type_id || pa == c.store.error_type || pa == c.store.resolving_type {
			return res
		}
		proj_args[i] = pa
	}
	d_asym := GlobalSymbolId(c.store.type_extra_of(d).alias_sym)
	sh := hash_shadow_key(ty, d_asym, 1, unsafe { &proj_args[0] }, k)
	mut inst_cost := if raw_delta > 0 { u32(raw_delta) } else { u32(1) }
	if inst_cost > 50000 {
		inst_cost = 50000
	}
	eid_new := c.store.store_cond_shadow(sh, ty, d_asym, 1, unsafe { &proj_args[0] },
		k, res, inst_cost)
	if eid_new != 0 {
		c.store.set_shadow_root_bit(ty)
		mut wc := c.store.ensure_worker_shadow_cache(c.worker_id) or {
			unsafe { &WorkerShadowCache(nil) }
		}
		if !isnil(wc) {
			l1_idx := int(sh & u64(worker_shadow_l1_slots - 1))
			wc.shadow_l1[l1_idx] = eid_new
		}
		return c.store.get_cond_shadow(eid_new).result
	}
	return res
}

@[noinline]
fn (mut c Checker) instantiate_mapped_type_worker(ty mem.TypeId, d &TypeData, mapper MapperId) mem.TypeId {
	if !c.store.disable_mapped_shadow {
		if c.store.has_shadow_root_bit(ty) {
			if c.resolving_mapped_types.count() == 0 && c.can_use_shadow_cache(mapper) {
				return c.instantiate_mapped_shadow_hot(ty, d, mapper)
			}
			return c.instantiate_mapped_type_worker_untracked(d, mapper)
		}
		if c.instantiation_depth <= 16 && c.resolving_mapped_types.count() == 0
			&& c.can_use_shadow_cache(mapper) {
			inst_before := c.local_inst_count
			gate := c.begin_rel_cycle_gate()
			diags0 := c.diagnostics.len
			fdiags0 := c.file_diagnostics.len
			sup_hit0 := c.suppressed_diag_hit
			c.suppressed_diag_hit = false
			res := c.instantiate_mapped_type_worker_untracked(d, mapper)
			raw_delta := c.local_inst_count - inst_before
			ok_to_cache := raw_delta >= 8 && res != mem.nil_type_id
				&& res != c.store.error_type && res != c.store.resolving_type
				&& gate.is_cycle_ok(c) && c.diagnostics.len == diags0
				&& c.file_diagnostics.len == fdiags0 && !c.suppressed_diag_hit
			c.suppressed_diag_hit = sup_hit0 || c.suppressed_diag_hit
			if ok_to_cache {
				return c.try_promote_mapped_shadow(ty, d, mapper, res, raw_delta)
			}
			return res
		}
	}
	return c.instantiate_mapped_type_worker_untracked(d, mapper)
}

@[inline]
fn (mut c Checker) instantiate_mapped_type_worker_untracked(d &TypeData, mapper MapperId) mem.TypeId {
	mut hom_var := mem.nil_type_id
	ex := c.store.type_extra_of(d)
	d_con := c.store.get(ex.type2)
	if ex.alias_sym != 0 {
		hom_var = mem.TypeId(ex.alias_sym)
	} else if d_con.kind == .index {
		hom_var = d_con.type0
	} else if d_con.kind == .type_parameter {
		tp_con := c.get_constraint_of_type_parameter(ex.type2)
		if tp_con != mem.nil_type_id && c.store.get(tp_con).kind == .index {
			hom_var = c.store.get(tp_con).type0
		}
	}
	inst_hs := if hom_var != mem.nil_type_id {
		c.instantiate_type(hom_var, mapper)
	} else {
		mem.nil_type_id
	}
	if ex.type3 == mem.nil_type_id && inst_hs != mem.nil_type_id && d_con.kind == .index
		&& d_con.type0 == hom_var {
		hf := c.store.flags(inst_hs)
		if (hf & (tf_union | tf_object)) == 0
			&& (hf & (tf_primitive | tf_literal | tf_enum_literal | tf_unique_es_symbol | tf_es_symbol | tf_big_int | tf_void | tf_undefined | tf_null | tf_never | tf_any | tf_unknown | tf_non_primitive)) != 0 {
			return inst_hs
		}
	}
	con := c.instantiate_type(ex.type2, mapper)
	tmpl := c.instantiate_type(d.type1, mapper)
	nt := if ex.type3 != mem.nil_type_id {
		c.instantiate_type(ex.type3, mapper)
	} else {
		mem.nil_type_id
	}
	new_mapped := c.store.get_mapped_type_raw(of_mapped, GlobalSymbolId(inst_hs), d.type0,
		tmpl, con, nt, d.scalar0, d.scalar1, ex.scalar2)
	if !c.type_contains_type_parameter(con) {
		return c.evaluate_mapped_type(new_mapped)
	}
	con_d2 := c.store.get(con)
	if ex.type3 == mem.nil_type_id && inst_hs != mem.nil_type_id && con_d2.kind == .index
		&& con_d2.type0 == inst_hs {
		tmpl_d := c.store.get(tmpl)
		if tmpl_d.kind == .indexed_access && tmpl_d.type0 == inst_hs && tmpl_d.type1 == d.type0 {
			if mres := c.apply_mapped_transform_checked(inst_hs, (d.scalar0 & 4) != 0,
				(d.scalar0 & 8) != 0, (d.scalar0 & 1) != 0, (d.scalar0 & 2) != 0, 0) {
				return mres
			}
		}
	}
	return new_mapped
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_object_props_only_worker(ty mem.TypeId, rm &ResolvedMembers, mapper MapperId, sources_mask u64, ikey u64) mem.TypeId {
	p_len := int(rm.props_len)
	vp_ptr := c.store.props.view_ptr(rm.props_start, rm.props_len)
	mut obj_changed := false
	mut hit_resolving := false
	mut s_props := [16]PropertyInfo{}
	for pi in 0 .. rm.props_len {
		p := if !isnil(vp_ptr) {
			unsafe { vp_ptr[int(pi)] }
		} else {
			c.store.prop_at(rm.props_start + pi)
		}
		pt := c.instantiate_elem_with_mask(p.prop_type, mapper, sources_mask)
		p_wt := c.store.prop_write_type(p)
		wt := if p_wt == p.prop_type {
			pt
		} else {
			c.instantiate_elem_with_mask(p_wt, mapper, sources_mask)
		}
		if pt != p.prop_type || wt != p_wt {
			obj_changed = true
		}
		if pt == c.store.resolving_type || wt == c.store.resolving_type {
			hit_resolving = true
		}
		s_props[int(pi)] = c.store.with_prop_types(p, pt, wt)
	}
	if !obj_changed && !hit_resolving {
		return ty
	}
	eff_flags := of_anonymous | of_instantiated | of_members_resolved
	ring := if !hit_resolving { unsafe { c.worker_ring() } } else { unsafe { &UnionCallRing(nil) } }
	mut anon_h := u64(0)
	if !isnil(ring) {
		p_ptr_chk := if p_len == 0 {
			unsafe { &PropertyInfo(nil) }
		} else {
			unsafe { &s_props[0] }
		}
		anon_h = unsafe {
			hash_anon_obj_parts_raw(p_ptr_chk, p_len, nil, 0, nil, 0, nil, 0, eff_flags)
		}
		existing := unsafe {
			c.lookup_anon_obj_ring(ring, anon_h, eff_flags, p_ptr_chk, p_len, nil, 0,
				nil, 0, nil, 0)
		}
		if existing != mem.nil_type_id {
			return existing
		}
	}
	mut inst_obj := mem.nil_type_id
	mut created_anon := true
	if !hit_resolving {
		p_ptr := if p_len == 0 {
			unsafe { &PropertyInfo(nil) }
		} else {
			unsafe { &s_props[0] }
		}
		inst_obj, created_anon = unsafe {
			c.store.get_or_create_anon_obj_raw(eff_flags, p_ptr, p_len, &mem.SignatureId(nil),
				0, &mem.SignatureId(nil), 0, &IndexInfo(nil), 0)
		}
	} else {
		inst_obj = c.store.alloc_raw_type(TypeData{
			flags:        tf_object
			object_flags: eff_flags
			kind:         .object
		})
		if hit_resolving {
			c.push_active_inst_update(ikey, inst_obj)
			for pi in 0 .. rm.props_len {
				p := if !isnil(vp_ptr) {
					unsafe { vp_ptr[int(pi)] }
				} else {
					c.store.prop_at(rm.props_start + pi)
				}
				pt := c.instantiate_elem_with_mask(p.prop_type, mapper, sources_mask)
				p_wt := c.store.prop_write_type(p)
				wt := if p_wt == p.prop_type {
					pt
				} else {
					c.instantiate_elem_with_mask(p_wt, mapper, sources_mask)
				}
				s_props[int(pi)] = c.store.with_prop_types(p, pt, wt)
			}
		}
		unsafe {
			p_ptr := if p_len == 0 { &PropertyInfo(nil) } else { &s_props[0] }
			c.store.publish_members_raw(inst_obj, p_ptr, p_len, &mem.SignatureId(nil), 0,
				&mem.SignatureId(nil), 0, &IndexInfo(nil), 0)
		}
	}
	if !hit_resolving {
		if created_anon {
			mut all_conc := true
			for si in 0 .. p_len {
				sp := s_props[si]
				if sp.has_write() || (c.store.known_tp_var_mask(sp.prop_type) & 5) != 5 {
					all_conc = false
					break
				}
			}
			if all_conc {
				c.store.set_tp_var_bits(inst_obj, 5)
			}
		}
		if !isnil(ring) {
			insert_anon_obj_ring(ring, anon_h, inst_obj, eff_flags)
		}
	}
	return inst_obj
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_object_members_worker(ty mem.TypeId, rm &ResolvedMembers, mapper MapperId, ikey u64) mem.TypeId {
	c.push_active_inst_update(ikey, c.store.resolving_type)
	sources_mask := if mapper == c.last_inst_mapper {
		c.last_inst_src_mask
	} else {
		c.store.mapper_sources_mask(mapper)
	}
	if rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0 && rm.indices_len == 0 && rm.props_len <= 16 {
		return c.instantiate_object_props_only_worker(ty, rm, mapper, sources_mask, ikey)
	}
	mut obj_changed := false
	mut hit_resolving := false
	p_len := int(rm.props_len)
	vp_ptr := c.store.props.view_ptr(rm.props_start, rm.props_len)
	mut s_props := [16]PropertyInfo{}
	mut h_props := if p_len > 16 {
		[]PropertyInfo{cap: p_len}
	} else {
		empty_view[PropertyInfo]()
	}
	for pi in 0 .. rm.props_len {
		p := if !isnil(vp_ptr) {
			unsafe { vp_ptr[int(pi)] }
		} else {
			c.store.prop_at(rm.props_start + pi)
		}
		pt := c.instantiate_elem_with_mask(p.prop_type, mapper, sources_mask)
		p_wt := c.store.prop_write_type(p)
		wt := if p_wt == p.prop_type {
			pt
		} else {
			c.instantiate_elem_with_mask(p_wt, mapper, sources_mask)
		}
		if pt != p.prop_type || wt != p_wt {
			obj_changed = true
		}
		if pt == c.store.resolving_type || wt == c.store.resolving_type {
			hit_resolving = true
		}
		pi_out := c.store.with_prop_types(p, pt, wt)
		if p_len <= 16 {
			s_props[int(pi)] = pi_out
		} else {
			h_props << pi_out
		}
	}
	c_len := int(rm.call_sigs_len)
	vc_ptr := c.store.sig_lists.view_ptr(rm.call_sigs_start, rm.call_sigs_len)
	mut s_calls := [8]mem.SignatureId{}
	mut h_calls := if c_len > 8 {
		[]mem.SignatureId{cap: c_len}
	} else {
		empty_view[mem.SignatureId]()
	}
	for ci in 0 .. rm.call_sigs_len {
		sid := if !isnil(vc_ptr) {
			unsafe { vc_ptr[int(ci)] }
		} else {
			c.store.sig_list_at(rm.call_sigs_start + ci)
		}
		isig := c.instantiate_signature(sid, mapper)
		if isig != sid {
			obj_changed = true
		}
		if c_len <= 8 {
			s_calls[int(ci)] = isig
		} else {
			h_calls << isig
		}
	}
	ct_len := int(rm.ctor_sigs_len)
	vct_ptr := c.store.sig_lists.view_ptr(rm.ctor_sigs_start, rm.ctor_sigs_len)
	mut s_ctors := [4]mem.SignatureId{}
	mut h_ctors := if ct_len > 4 {
		[]mem.SignatureId{cap: ct_len}
	} else {
		empty_view[mem.SignatureId]()
	}
	for ci in 0 .. rm.ctor_sigs_len {
		sid := if !isnil(vct_ptr) {
			unsafe { vct_ptr[int(ci)] }
		} else {
			c.store.sig_list_at(rm.ctor_sigs_start + ci)
		}
		isig := c.instantiate_signature(sid, mapper)
		if isig != sid {
			obj_changed = true
		}
		if ct_len <= 4 {
			s_ctors[int(ci)] = isig
		} else {
			h_ctors << isig
		}
	}
	ix_len := int(rm.indices_len)
	mut s_ixs := [4]IndexInfo{}
	mut h_ixs := if ix_len > 4 {
		[]IndexInfo{cap: ix_len}
	} else {
		empty_view[IndexInfo]()
	}
	for ii in 0 .. rm.indices_len {
		ix := c.store.index_at(rm.indices_start + ii)
		ik_t := c.instantiate_elem_with_mask(ix.key_type, mapper, sources_mask)
		iv_t := c.instantiate_elem_with_mask(ix.value_type, mapper, sources_mask)
		if ik_t != ix.key_type || iv_t != ix.value_type {
			obj_changed = true
		}
		if ik_t == c.store.resolving_type || iv_t == c.store.resolving_type {
			hit_resolving = true
		}
		ix_out := IndexInfo{
			key_type:    ik_t
			value_type:  iv_t
			is_readonly: ix.is_readonly
			decl_file:   ix.decl_file
			decl_node:   ix.decl_node
		}
		if ix_len <= 4 {
			s_ixs[int(ii)] = ix_out
		} else {
			h_ixs << ix_out
		}
	}
	if !obj_changed && !hit_resolving {
		unsafe {
			if p_len > 16 {
				h_props.free()
			}
			if c_len > 8 {
				h_calls.free()
			}
			if ct_len > 4 {
				h_ctors.free()
			}
			if ix_len > 4 {
				h_ixs.free()
			}
		}
		return ty
	}
	eff_flags := of_anonymous | of_instantiated | of_members_resolved
	can_dedup := !hit_resolving && p_len <= 24 && c_len <= 4 && ct_len <= 2 && ix_len <= 4
	ring := if can_dedup { unsafe { c.worker_ring() } } else { unsafe { &UnionCallRing(nil) } }
	mut anon_h := u64(0)
	if !isnil(ring) {
		unsafe {
			p_ptr_chk := if p_len == 0 {
				&PropertyInfo(nil)
			} else if p_len <= 16 {
				&s_props[0]
			} else {
				&h_props[0]
			}
			c_ptr_chk := if c_len == 0 { &mem.SignatureId(nil) } else { &s_calls[0] }
			ct_ptr_chk := if ct_len == 0 { &mem.SignatureId(nil) } else { &s_ctors[0] }
			ix_ptr_chk := if ix_len == 0 { &IndexInfo(nil) } else { &s_ixs[0] }
			anon_h = hash_anon_obj_parts_raw(p_ptr_chk, p_len, c_ptr_chk, c_len, ct_ptr_chk,
				ct_len, ix_ptr_chk, ix_len, eff_flags)
			existing := c.lookup_anon_obj_ring(ring, anon_h, eff_flags, p_ptr_chk, p_len,
				c_ptr_chk, c_len, ct_ptr_chk, ct_len, ix_ptr_chk, ix_len)
			if existing != mem.nil_type_id {
				if p_len > 16 {
					h_props.free()
				}
				return existing
			}
		}
	}
	mut inst_obj := mem.nil_type_id
	mut created_anon := true
	if !hit_resolving {
		unsafe {
			p_ptr := if p_len == 0 {
				&PropertyInfo(nil)
			} else if p_len <= 16 {
				&s_props[0]
			} else {
				&h_props[0]
			}
			c_ptr := if c_len == 0 {
				&mem.SignatureId(nil)
			} else if c_len <= 8 {
				&s_calls[0]
			} else {
				&h_calls[0]
			}
			ct_ptr := if ct_len == 0 {
				&mem.SignatureId(nil)
			} else if ct_len <= 4 {
				&s_ctors[0]
			} else {
				&h_ctors[0]
			}
			ix_ptr := if ix_len == 0 {
				&IndexInfo(nil)
			} else if ix_len <= 4 {
				&s_ixs[0]
			} else {
				&h_ixs[0]
			}
			inst_obj, created_anon = c.store.get_or_create_anon_obj_raw(eff_flags, p_ptr,
				p_len, c_ptr, c_len, ct_ptr, ct_len, ix_ptr, ix_len)
		}
	} else {
		inst_obj = c.store.alloc_raw_type(TypeData{
			flags:        tf_object
			object_flags: eff_flags
			kind:         .object
		})
		if hit_resolving {
			c.push_active_inst_update(ikey, inst_obj)
			h_props.clear()
			for pi in 0 .. rm.props_len {
				p := c.store.prop_at(rm.props_start + pi)
				pt := c.instantiate_type(p.prop_type, mapper)
				p_wt := c.store.prop_write_type(p)
				wt := if p_wt == p.prop_type { pt } else { c.instantiate_type(p_wt, mapper) }
				pi_out := c.store.with_prop_types(p, pt, wt)
				if p_len <= 16 {
					s_props[int(pi)] = pi_out
				} else {
					h_props << pi_out
				}
			}
			h_calls.clear()
			for ci in 0 .. rm.call_sigs_len {
				isig := c.instantiate_signature(c.store.sig_list_at(rm.call_sigs_start + ci),
					mapper)
				if c_len <= 8 {
					s_calls[int(ci)] = isig
				} else {
					h_calls << isig
				}
			}
			h_ctors.clear()
			for ci in 0 .. rm.ctor_sigs_len {
				isig := c.instantiate_signature(c.store.sig_list_at(rm.ctor_sigs_start + ci),
					mapper)
				if ct_len <= 4 {
					s_ctors[int(ci)] = isig
				} else {
					h_ctors << isig
				}
			}
			h_ixs.clear()
			for ii in 0 .. rm.indices_len {
				ix := c.store.index_at(rm.indices_start + ii)
				ix_out := IndexInfo{
					key_type:    c.instantiate_type(ix.key_type, mapper)
					value_type:  c.instantiate_type(ix.value_type, mapper)
					is_readonly: ix.is_readonly
					decl_file:   ix.decl_file
					decl_node:   ix.decl_node
				}
				if ix_len <= 4 {
					s_ixs[int(ii)] = ix_out
				} else {
					h_ixs << ix_out
				}
			}
		}
		unsafe {
			p_ptr := if p_len == 0 {
				&PropertyInfo(nil)
			} else if p_len <= 16 {
				&s_props[0]
			} else {
				&h_props[0]
			}
			c_ptr := if c_len == 0 {
				&mem.SignatureId(nil)
			} else if c_len <= 8 {
				&s_calls[0]
			} else {
				&h_calls[0]
			}
			ct_ptr := if ct_len == 0 {
				&mem.SignatureId(nil)
			} else if ct_len <= 4 {
				&s_ctors[0]
			} else {
				&h_ctors[0]
			}
			ix_ptr := if ix_len == 0 {
				&IndexInfo(nil)
			} else if ix_len <= 4 {
				&s_ixs[0]
			} else {
				&h_ixs[0]
			}
			c.store.publish_members_raw(inst_obj, p_ptr, p_len, c_ptr, c_len, ct_ptr, ct_len,
				ix_ptr, ix_len)
		}
	}
	unsafe {
		if !hit_resolving && created_anon && p_len <= 64 && c_len <= 16 && ct_len <= 8
			&& ix_len <= 8 {
			mut all_conc := true
			for si in 0 .. p_len {
				sp := if p_len <= 16 { s_props[si] } else { h_props[si] }
				if sp.has_write() || (c.store.known_tp_var_mask(sp.prop_type) & 5) != 5 {
					all_conc = false
					break
				}
			}
			if all_conc {
				for si in 0 .. c_len {
					cs := if c_len <= 8 { s_calls[si] } else { h_calls[si] }
					if !c.store.get_sig(cs).is_no_free_tv() {
						all_conc = false
						break
					}
				}
			}
			if all_conc {
				for si in 0 .. ct_len {
					cts := if ct_len <= 4 { s_ctors[si] } else { h_ctors[si] }
					if !c.store.get_sig(cts).is_no_free_tv() {
						all_conc = false
						break
					}
				}
			}
			if all_conc {
				for si in 0 .. ix_len {
					ixs := if ix_len <= 4 { s_ixs[si] } else { h_ixs[si] }
					if (c.store.known_tp_var_mask(ixs.key_type) & 5) != 5
						|| (c.store.known_tp_var_mask(ixs.value_type) & 5) != 5 {
						all_conc = false
						break
					}
				}
			}
			if all_conc {
				c.store.set_tp_var_bits(inst_obj, 5)
			}
		}
	}
	if !isnil(ring) {
		insert_anon_obj_ring(ring, anon_h, inst_obj, eff_flags)
	}
	unsafe {
		if p_len > 16 {
			h_props.free()
		}
		if c_len > 8 {
			h_calls.free()
		}
		if ct_len > 4 {
			h_ctors.free()
		}
		if ix_len > 4 {
			h_ixs.free()
		}
	}
	return inst_obj
}

@[direct_array_access]
fn append_mapper_pairs(st &TypeStore, m MapperId, tps &mem.TypeId, vals &mem.TypeId, mut out_len &int, mut seen_mask &u64, depth int) bool {
	if depth > 6 || m == nil_mapper_id {
		return false
	}
	md := st.mappers.get(u32(m))
	if md.kind() == .simple {
		src := md.source()
		// Modulo-64 bit guard: exact skip when unset for all TypeIds (including >= 64);
		// collisions/duplicates fall through to the exact linear scan.
		tp_bit := u64(1) << (u32(src) & 63)
		if (*seen_mask & tp_bit) != 0 {
			for j in 0 .. *out_len {
				if unsafe { tps[j] } == src {
					return true
				}
			}
		}
		if *out_len >= 16 {
			return false
		}
		unsafe {
			t_arr := &mem.TypeId(voidptr(tps))
			v_arr := &mem.TypeId(voidptr(vals))
			t_arr[*out_len] = src
			v_arr[*out_len] = md.target()
			*out_len = *out_len + 1
			*seen_mask = *seen_mask | tp_bit
		}
		return true
	}
	if md.kind() == .array {
		ln := md.list_len()
		if ln == 0 {
			return true
		}
		st_i := md.list_start()
		p_ptr := st.mapper_pairs.view_ptr(st_i, ln)
		if !isnil(p_ptr) {
			for i in 0 .. ln {
				pair := unsafe { p_ptr[i] }
				tp_bit := u64(1) << (u32(pair.source) & 63)
				mut seen := false
				if (*seen_mask & tp_bit) != 0 {
					for j in 0 .. *out_len {
						if unsafe { tps[j] } == pair.source {
							seen = true
							break
						}
					}
				}
				if !seen {
					if *out_len >= 16 {
						return false
					}
					unsafe {
						t_arr := &mem.TypeId(voidptr(tps))
						v_arr := &mem.TypeId(voidptr(vals))
						t_arr[*out_len] = pair.source
						v_arr[*out_len] = pair.target
						*out_len = *out_len + 1
						*seen_mask = *seen_mask | tp_bit
					}
				}
			}
			return true
		}
		for i in 0 .. ln {
			pair := st.mapper_pairs.get(st_i + i)
			tp_bit := u64(1) << (u32(pair.source) & 63)
			mut seen := false
			if (*seen_mask & tp_bit) != 0 {
				for j in 0 .. *out_len {
					if unsafe { tps[j] } == pair.source {
						seen = true
						break
					}
				}
			}
			if !seen {
				if *out_len >= 16 {
					return false
				}
				unsafe {
					t_arr := &mem.TypeId(voidptr(tps))
					v_arr := &mem.TypeId(voidptr(vals))
					t_arr[*out_len] = pair.source
					v_arr[*out_len] = pair.target
					*out_len = *out_len + 1
					*seen_mask = *seen_mask | tp_bit
				}
			}
		}
		return true
	}
	if md.kind() == .merged {
		return append_mapper_pairs(st, md.mapper1(), tps, vals, mut out_len, mut seen_mask,
			depth + 1)
			&& append_mapper_pairs(st, md.mapper2(), tps, vals, mut out_len, mut seen_mask,
				depth + 1)
	}
	return false
}

@[inline]
fn (c &Checker) target_disjoint_from_mask(v mem.TypeId, mask2 u64) bool {
	if mask2 == 0 {
		return true
	}
	vd := c.store.get(v)
	if (vd.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	if vd.kind == .type_parameter {
		return mask2 != ~u64(0) && (mask2 & (u64(1) << (u32(v) & 63))) == 0
	}
	ib := vd.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(v) }
	if (tv & 3) == 1 {
		return true
	}
	return mask2 != ~u64(0) && !c.type_could_reference_tp_mask(v, mask2, 0)
}

@[direct_array_access; noinline]
fn (mut c Checker) compose_sequential_mapper(m1 MapperId, m2 MapperId) MapperId {
	if m1 == nil_mapper_id {
		return m2
	}
	if m2 == nil_mapper_id || m1 == m2 {
		return m1
	}
	md1 := c.store.mappers.get(u32(m1))
	md2 := c.store.mappers.get(u32(m2))
	if md1.kind() == .simple && md2.kind() == .simple {
		s1 := md1.source()
		v1 := md1.target()
		mask2 := md2.sources_mask
		nv := if (c.store.get_tp_var_bits(v1) & 3) == 1 || mask2 == 0
			|| (mask2 != ~u64(0) && !c.type_could_reference_tp_mask(v1, mask2, 0)) {
			v1
		} else {
			c.instantiate_type(v1, m2)
		}
		s2 := md2.source()
		if s1 == s2 {
			if nv == v1 {
				return m1
			}
			return c.store.create_simple_type_mapper(s1, nv)
		}
		if nv == v1 && md2.target() == s2 {
			return m1
		}
		mut t2 := [s1, s2]!
		mut v2 := [nv, md2.target()]!
		return c.store.create_type_mapper(ptr_view(unsafe { &t2[0] }, 2), ptr_view(unsafe { &v2[0] },
			2))
	}
	if md1.kind() == .array && md2.kind() == .simple {
		mask1 := md1.sources_mask
		mask2 := md2.sources_mask
		if mask1 != ~u64(0) && mask2 != ~u64(0) && (mask1 & mask2) == 0 {
			n1 := int(md1.list_len())
			if n1 == 0 {
				return m2
			}
			if n1 >= 16 {
				return nil_mapper_id
			}
			p_ptr := c.store.mapper_pairs.view_ptr(md1.list_start(), u32(n1))
			mut tps := [16]mem.TypeId{}
			mut vals := [16]mem.TypeId{}
			mut all_disjoint := true
			if !isnil(p_ptr) {
				for i in 0 .. n1 {
					pair := unsafe { p_ptr[i] }
					if !c.target_disjoint_from_mask(pair.target, mask2) {
						all_disjoint = false
						break
					}
					tps[i] = pair.source
					vals[i] = pair.target
				}
			} else {
				for i in 0 .. n1 {
					pair := c.store.mapper_pairs.get(md1.list_start() + u32(i))
					if !c.target_disjoint_from_mask(pair.target, mask2) {
						all_disjoint = false
						break
					}
					tps[i] = pair.source
					vals[i] = pair.target
				}
			}
			if all_disjoint {
				s2 := md2.source()
				t2 := md2.target()
				if t2 == s2 {
					return m1
				}
				tps[n1] = s2
				vals[n1] = t2
				return c.store.create_type_mapper(ptr_view(unsafe { &tps[0] }, n1 + 1),
					ptr_view(unsafe { &vals[0] }, n1 + 1))
			}
		}
	}
	if md1.kind() !in [.simple, .array, .merged] || md2.kind() !in [.simple, .array, .merged] {
		return nil_mapper_id
	}
	return c.compose_sequential_mapper_slow(m1, m2, md1, md2)
}

@[direct_array_access; noinline]
fn (mut c Checker) compose_sequential_mapper_slow(m1 MapperId, m2 MapperId, md1 &MapperData, md2 &MapperData) MapperId {
	mut tps := [16]mem.TypeId{}
	mut vals := [16]mem.TypeId{}
	mut len := 0
	mut seen_mask := u64(0)
	if md1.kind() == .simple {
		s1 := md1.source()
		tps[0] = s1
		vals[0] = md1.target()
		seen_mask = tp_mask_bit(s1)
		len = 1
	} else if md1.kind() == .array {
		n1 := int(md1.list_len())
		if n1 == 0 {
			return m2
		}
		if n1 > 16 {
			return nil_mapper_id
		}
		p_ptr := c.store.mapper_pairs.view_ptr(md1.list_start(), md1.list_len())
		if !isnil(p_ptr) {
			for i in 0 .. n1 {
				pair := unsafe { p_ptr[i] }
				tps[i] = pair.source
				vals[i] = pair.target
				seen_mask |= tp_mask_bit(pair.source)
			}
			len = n1
		} else {
			for i in 0 .. n1 {
				pair := c.store.mapper_pairs.get(md1.list_start() + u32(i))
				tps[i] = pair.source
				vals[i] = pair.target
				seen_mask |= tp_mask_bit(pair.source)
			}
			len = n1
		}
	} else if !append_mapper_pairs(c.store, m1, unsafe { &tps[0] }, unsafe { &vals[0] },
		mut &len, mut &seen_mask, 0) {
		return nil_mapper_id
	}
	n1 := len
	if n1 == 0 {
		return m2
	}
	mut any_changed := false
	mask2 := md2.sources_mask
	if mask2 != 0 {
		for i in 0 .. n1 {
			vi := vals[i]
			if c.target_disjoint_from_mask(vi, mask2) {
				continue
			}
			nv := if c.store.kind(vi) == .type_parameter {
				c.store.map_type_param(m2, vi)
			} else {
				c.instantiate_type(vi, m2)
			}
			if nv != vi {
				any_changed = true
				vals[i] = nv
			}
		}
	}
	if md2.kind() == .simple {
		s2 := md2.source()
		s2_bit := tp_mask_bit(s2)
		mut seen := false
		if (seen_mask & s2_bit) != 0 {
			for j in 0 .. len {
				if tps[j] == s2 {
					seen = true
					break
				}
			}
		}
		if !seen {
			if len >= 16 {
				return nil_mapper_id
			}
			tps[len] = s2
			vals[len] = md2.target()
			len++
		}
	} else if !append_mapper_pairs(c.store, m2, unsafe { &tps[0] }, unsafe { &vals[0] },
		mut &len, mut &seen_mask, 0) {
		return nil_mapper_id
	}
	if !any_changed && len == n1 {
		return m1
	}
	return c.store.create_type_mapper(ptr_view(unsafe { &tps[0] }, len), ptr_view(unsafe { &vals[0] },
		len))
}

@[inline]
fn (mut c Checker) get_sig_min_arg_count(sig_id mem.SignatureId) u16 {
	sig := c.store.get_sig(sig_id)
	if !sig.is_lazy_shell() || sig.min_arg_count == 0 || sig.params_len == 0 {
		return sig.min_arg_count
	}
	mut eff_len := int(sig.params_len)
	for eff_len > 0 {
		p := c.store.sig_param_at(sig.params_start + u32(eff_len - 1))
		if p.is_optional || p.has_init || p.is_rest {
			eff_len--
		} else {
			raw_pt := p.param_type
			raw_f := c.store.flags(raw_pt)
			raw_k := c.store.kind(raw_pt)
			can_be_void := (raw_f & (tf_void | tf_type_variable | tf_conditional | tf_indexed_access)) != 0
				|| raw_k == .type_reference || raw_k == .union || raw_k == .intersection
			if !can_be_void {
				break
			}
			pt := c.get_sig_param_type_raw(sig_id, u32(eff_len - 1))
			if c.type_contains_void(pt) {
				eff_len--
			} else {
				break
			}
		}
	}
	mut min_args := u16(0)
	for i in 0 .. eff_len {
		p := c.store.sig_param_at(sig.params_start + u32(i))
		if !p.is_optional && !p.has_init && !p.is_rest {
			min_args++
		}
	}
	return min_args
}

fn (mut c Checker) get_sig_ret_type(sig_id mem.SignatureId) mem.TypeId {
	if sig_id == mem.nil_signature_id {
		return mem.nil_type_id
	}
	s := c.store.get_sig(sig_id)
	if !s.is_lazy_shell() || s.resolved_ret_type == mem.nil_type_id {
		return s.resolved_ret_type
	}
	return c.instantiate_type(s.resolved_ret_type, s.mapper)
}

@[inline]
fn (mut c Checker) get_sig_this_type(sig_id mem.SignatureId) mem.TypeId {
	if sig_id == mem.nil_signature_id {
		return mem.nil_type_id
	}
	s := c.store.get_sig(sig_id)
	if !s.is_lazy_shell() || s.this_param_type == mem.nil_type_id {
		return s.this_param_type
	}
	return c.instantiate_type(s.this_param_type, s.mapper)
}

@[inline]
fn (mut c Checker) get_sig_param_type_raw(sig_id mem.SignatureId, idx u32) mem.TypeId {
	s := c.store.get_sig(sig_id)
	raw := c.store.sig_param_at(s.params_start + idx).param_type
	if !s.is_lazy_shell() || raw == mem.nil_type_id {
		return raw
	}
	return c.instantiate_type(raw, s.mapper)
}

@[inline]
fn (mut c Checker) get_sig_predicate(sig_id mem.SignatureId) TypePredicate {
	if sig_id == mem.nil_signature_id {
		return TypePredicate{}
	}
	s := c.store.get_sig(sig_id)
	if !s.has_type_predicate() {
		return TypePredicate{}
	}
	if !s.is_lazy_shell() {
		return c.store.sig_predicate(sig_id)
	}
	mut p := c.store.sig_predicate(s.target)
	if p.target_type != mem.nil_type_id {
		p.target_type = c.instantiate_type(p.target_type, s.mapper)
	}
	return p
}

pub fn (mut c Checker) materialize_signature(sig_id mem.SignatureId) mem.SignatureId {
	if sig_id == mem.nil_signature_id {
		return sig_id
	}
	sig := c.store.get_sig(sig_id)
	if !sig.is_lazy_shell() {
		return sig_id
	}
	return c.materialize_signature_slow(sig_id, sig)
}

@[direct_array_access; noinline]
fn (mut c Checker) materialize_signature_slow(sig_id mem.SignatureId, sig &SignatureData) mem.SignatureId {
	if c.store.shared {
		if existing := c.store.shared_sig_mat_map.get(u64(sig_id)) {
			return mem.SignatureId(existing)
		}
	} else {
		if existing := c.store.sig_mat_map.get(u64(sig_id)) {
			return existing
		}
	}
	eff_mapper := sig.mapper
	mut stack_params := [8]SignatureParam{}
	mut heap_params := []SignatureParam{}
	mut stack_n := 0
	mut unpacked_rest_tuple := false
	for pi in 0 .. sig.params_len {
		p := c.store.sig_param_at(sig.params_start + pi)
		inst_pty := c.instantiate_type(p.param_type, eff_mapper)
		if p.is_rest && c.store.kind(inst_pty) == .tuple {
			if !unpacked_rest_tuple && stack_n > 0 {
				heap_params = []SignatureParam{cap: int(sig.params_len) + 4}
				for k in 0 .. stack_n {
					heap_params << stack_params[k]
				}
			}
			unpacked_rest_tuple = true
			c.append_unpacked_tuple_rest_params(inst_pty, p.name_atom, p.symbol, mut heap_params,
				0)
			continue
		}
		sp_out := SignatureParam{
			name_atom:   p.name_atom
			symbol:      p.symbol
			param_type:  inst_pty
			is_optional: p.is_optional
			is_rest:     p.is_rest
			has_init:    p.has_init
		}
		if !unpacked_rest_tuple && stack_n < 8 && heap_params.len == 0 {
			stack_params[stack_n] = sp_out
			stack_n++
		} else {
			if heap_params.len == 0 && stack_n > 0 {
				heap_params = []SignatureParam{cap: int(sig.params_len)}
				for k in 0 .. stack_n {
					heap_params << stack_params[k]
				}
			}
			heap_params << sp_out
		}
	}
	ret := if sig.resolved_ret_type != mem.nil_type_id {
		c.instantiate_type(sig.resolved_ret_type, eff_mapper)
	} else {
		mem.nil_type_id
	}
	this_t := if sig.this_param_type != mem.nil_type_id {
		c.instantiate_type(sig.this_param_type, eff_mapper)
	} else {
		mem.nil_type_id
	}
	mut pred := TypePredicate{}
	if sig.has_type_predicate() {
		pred = c.store.sig_predicate(sig.target)
		if pred.target_type != mem.nil_type_id {
			pred.target_type = c.instantiate_type(pred.target_type, eff_mapper)
		}
	}
	ps, pl := if heap_params.len > 0 {
		c.store.sig_params.alloc_slice(heap_params)
	} else if stack_n > 0 {
		c.store.sig_params.alloc_slice_raw(&stack_params[0], stack_n)
	} else {
		u32(0), u32(0)
	}
	mut mat_flags := sig.flags
	if unpacked_rest_tuple {
		mut has_rest_now := false
		for np in heap_params {
			if np.is_rest {
				has_rest_now = true
				break
			}
		}
		if has_rest_now {
			mat_flags |= sig_has_rest_parameter
		} else {
			mat_flags &= ~sig_has_rest_parameter
		}
	}
	mat_min := if heap_params.len > 0 {
		c.compute_min_arg_count(heap_params)
	} else if stack_n > 0 {
		c.compute_min_arg_count_ptr(unsafe { &stack_params[0] }, stack_n)
	} else {
		u16(0)
	}
	if heap_params.len > 0 {
		unsafe {
			heap_params.free()
		}
	}
	mat_id := c.store.alloc_signature_with_pred(SignatureData{
		flags:             mat_flags
		kind:              sig.kind
		min_arg_count:     mat_min
		file_id:           sig.file_id
		decl_node:         sig.decl_node
		type_params_start: sig.type_params_start
		type_params_len:   sig.type_params_len
		params_start:      ps
		params_len:        pl
		this_param_type:   this_t
		this_param_name:   sig.this_param_name
		resolved_ret_type: ret
		target:            sig.target
		mapper:            eff_mapper
	}, sig.has_type_predicate(), pred)
	if c.store.shared {
		return mem.SignatureId(c.store.shared_sig_mat_map.insert_or_get(u64(sig_id),
			u32(mat_id)))
	}
	c.store.sig_mat_map.set(u64(sig_id), mat_id)
	return mat_id
}

fn (mut c Checker) has_tuple_rest_inst_ex(sig_id mem.SignatureId, eff_mapper MapperId) bool {
	sig := c.store.get_sig(sig_id)
	if sig.params_len == 0 || (sig.flags & sig_has_rest_parameter) == 0 {
		return false
	}
	for pi in 0 .. sig.params_len {
		p := c.store.sig_param_at(sig.params_start + pi)
		if !p.is_rest {
			continue
		}
		raw_pt := c.get_sig_param_type_raw(sig_id, pi)
		pt_kind := c.store.kind(raw_pt)
		if pt_kind == .tuple {
			return true
		}
		if pt_kind == .type_parameter
			&& c.store.kind(c.store.map_type_param(eff_mapper, raw_pt)) == .tuple {
			return true
		}
		if !c.is_array_type(p.param_type) {
			if (c.store.get_tp_var_bits(p.param_type) & 3) == 1 && c.store.kind(p.param_type) != .tuple {
				continue
			}
			pty := c.instantiate_type(p.param_type, eff_mapper)
			if c.store.kind(pty) == .tuple {
				return true
			}
		}
	}
	return false
}

fn (c &Checker) type_has_no_free_vars_except(ty mem.TypeId, bound &mem.TypeId, bound_n int, depth int) bool {
	if ty == mem.nil_type_id {
		return true
	}
	if depth > 6 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	tv := c.store.get_tp_var_bits(ty)
	if (tv & 3) == 1 {
		return true
	}
	if d.kind == .type_parameter {
		return tp_in_slice(bound, bound_n, ty)
	}
	match d.kind {
		.union, .intersection, .template_literal {
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					if !c.type_has_no_free_vars_except(unsafe { ptr[i] }, bound, bound_n,
						depth + 1) {
						return false
					}
				}
				return true
			}
			for i in 0 .. d.scalar1 {
				if !c.type_has_no_free_vars_except(c.store.type_list_at(d.scalar0 + i),
					bound, bound_n, depth + 1) {
					return false
				}
			}
			return true
		}
		.tuple {
			t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
			if !isnil(t_ptr) {
				for i in 0 .. int(d.scalar1) {
					if !c.type_has_no_free_vars_except(unsafe { t_ptr[i].element_type },
						bound, bound_n, depth + 1) {
						return false
					}
				}
				return true
			}
			for i in 0 .. d.scalar1 {
				if !c.type_has_no_free_vars_except(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					bound, bound_n, depth + 1) {
					return false
				}
			}
			return true
		}
		.type_reference {
			if d.type0 == mem.nil_type_id {
				return false
			}
			td0 := c.store.get(d.type0)
			if (td0.object_flags & of_alias_target) != 0 {
				if bound_n == 0 || !c.interface_is_top_level(td0.symbol) {
					return false
				}
			} else if td0.symbol != nil_global_symbol_id
				&& (c.env.symbol_flags(td0.symbol) & binder.sym_type_alias) != 0 {
				if bound_n == 0 || !c.interface_is_top_level(td0.symbol) {
					return false
				}
			} else if !(td0.kind == .interface && (td0.object_flags & of_anonymous) == 0
				&& c.interface_is_top_level(td0.symbol))
				&& !(td0.kind == .object && td0.symbol != nil_global_symbol_id
					&& (c.env.symbol_flags(td0.symbol) & binder.sym_class) != 0) {
				return false
			}
			ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
			if !isnil(ptr) {
				for i in 0 .. int(d.scalar1) {
					if !c.type_has_no_free_vars_except(unsafe { ptr[i] }, bound, bound_n,
						depth + 1) {
						return false
					}
				}
				return true
			}
			for i in 0 .. d.scalar1 {
				if !c.type_has_no_free_vars_except(c.store.type_list_at(d.scalar0 + i),
					bound, bound_n, depth + 1) {
					return false
				}
			}
			return true
		}
		.index, .string_mapping {
			return c.type_has_no_free_vars_except(d.type0, bound, bound_n, depth + 1)
		}
		.indexed_access, .substitution {
			return c.type_has_no_free_vars_except(d.type0, bound, bound_n, depth + 1)
				&& c.type_has_no_free_vars_except(d.type1, bound, bound_n, depth + 1)
		}
		.conditional {
			return c.type_has_no_free_vars_except(d.type0, bound, bound_n, depth + 1)
				&& c.type_has_no_free_vars_except(d.type1, bound, bound_n, depth + 1)
				&& c.cond_branch_has_no_free_vars_except(d, true, bound, bound_n, depth + 1)
				&& c.cond_branch_has_no_free_vars_except(d, false, bound, bound_n, depth + 1)
		}
		.interface {
			return (d.object_flags & of_anonymous) == 0 && c.interface_is_top_level(d.symbol)
		}
		.object {
			if d.symbol != nil_global_symbol_id
				&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
				return true
			}
			if (d.object_flags & of_single_signature_type) != 0 {
				sid := mem.SignatureId(d.scalar0)
				if sid == mem.nil_signature_id {
					return true
				}
				ssig := c.store.get_sig(sid)
				if ssig.is_no_free_tv() {
					return true
				}
				if ssig.is_lazy_shell() || ssig.resolved_ret_type == mem.nil_type_id
					|| bound_n + int(ssig.type_params_len) > 8 {
					return false
				}
				mut comb := [8]mem.TypeId{}
				for i in 0 .. bound_n {
					comb[i] = unsafe { bound[i] }
				}
				mut cn := bound_n
				for ti in 0 .. ssig.type_params_len {
					tp := c.store.type_list_at(ssig.type_params_start + ti)
					tpd := c.store.get(tp)
					if tpd.symbol != nil_global_symbol_id
						&& c.resolving_declared_symbols.contains(u64(tpd.symbol)) {
						return false
					}
					if !c.type_has_no_free_vars_except(tpd.type0, bound, bound_n, depth + 1)
						|| !c.type_has_no_free_vars_except(tpd.type1, bound, bound_n, depth + 1) {
						return false
					}
					comb[cn] = tp
					cn++
				}
				cb := unsafe { &comb[0] }
				if !c.type_has_no_free_vars_except(ssig.this_param_type, cb, cn, depth + 1)
					|| !c.type_has_no_free_vars_except(ssig.resolved_ret_type, cb, cn,
						depth + 1) {
					return false
				}
				for pi in 0 .. ssig.params_len {
					if !c.type_has_no_free_vars_except(c.store.sig_param_at(ssig.params_start + pi).param_type,
						cb, cn, depth + 1) {
						return false
					}
				}
				if ssig.has_type_predicate()
					&& !c.type_has_no_free_vars_except(c.store.sig_predicate(sid).target_type,
						cb, cn, depth + 1) {
					return false
				}
				return true
			}
			return false
		}
		else {
			return false
		}
	}
}

fn (mut c Checker) stamp_sig_tp_var_bits(sig_id mem.SignatureId) u8 {
	sig := c.store.get_sig(sig_id)
	if sig.type_params_len > 8 || sig.params_len > 8 || sig.is_lazy_shell()
		|| sig.resolved_ret_type == mem.nil_type_id {
		return 0
	}
	if sig.type_params_len == 0 && !sig.has_type_predicate() {
		if !c.store.is_sig_concrete_type(sig.resolved_ret_type)
			|| !c.store.is_sig_concrete_type(sig.this_param_type) {
			return 0
		}
		for pi in 0 .. sig.params_len {
			pt := c.store.sig_param_at(sig.params_start + pi).param_type
			if pt == mem.nil_type_id || !c.store.is_sig_concrete_type(pt) {
				return 0
			}
		}
		c.store.set_sig_tp_var_bits(sig_id, 1)
		return 1
	}
	mut own_tps := [8]mem.TypeId{}
	own_n := int(sig.type_params_len)
	for ti in 0 .. own_n {
		tp := c.store.type_list_at(sig.type_params_start + u32(ti))
		tpd := c.store.get(tp)
		if tpd.symbol != nil_global_symbol_id
			&& c.resolving_declared_symbols.contains(u64(tpd.symbol)) {
			return 0
		}
		own_tps[ti] = tp
	}
	ot_ptr := if own_n > 0 { unsafe { &own_tps[0] } } else { &mem.TypeId(unsafe { nil }) }
	for ti in 0 .. own_n {
		tpd := c.store.get(own_tps[ti])
		if !c.type_has_no_free_vars_except(tpd.type0, ot_ptr, own_n, 0)
			|| !c.type_has_no_free_vars_except(tpd.type1, ot_ptr, own_n, 0) {
			c.store.set_sig_tp_var_bits(sig_id, 3)
			return 3
		}
	}
	if !c.type_has_no_free_vars_except(sig.resolved_ret_type, ot_ptr, own_n, 0)
		|| !c.type_has_no_free_vars_except(sig.this_param_type, ot_ptr, own_n, 0) {
		c.store.set_sig_tp_var_bits(sig_id, 3)
		return 3
	}
	for pi in 0 .. sig.params_len {
		pt := c.store.sig_param_at(sig.params_start + pi).param_type
		if pt == mem.nil_type_id || !c.type_has_no_free_vars_except(pt, ot_ptr, own_n, 0) {
			c.store.set_sig_tp_var_bits(sig_id, 3)
			return 3
		}
	}
	if sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig_id)
		if !c.type_has_no_free_vars_except(spred.target_type, ot_ptr, own_n, 0) {
			c.store.set_sig_tp_var_bits(sig_id, 3)
			return 3
		}
	}
	c.store.set_sig_tp_var_bits(sig_id, 1)
	return 1
}

@[noinline]
fn (mut c Checker) cache_sig_inst_result(skey u64, res mem.SignatureId, publish_shared bool) mem.SignatureId {
	mut final_res := res
	if publish_shared && c.store.shared {
		m_id := u32(skey)
		if m_id == 0 || c.store.mappers.get(m_id).kind() != .function {
			final_res = mem.SignatureId(c.store.shared_sig_inst_cache.insert_or_get(skey,
				u32(res)))
			ring := unsafe { c.worker_ring() }
			if !isnil(ring) {
				_ = test_and_set_ring_bit(unsafe { &ring.promoted_sig_bits[0] },
					promoted_sig_mask, skey)
			}
		}
	}
	c.sig_inst_cache.set(skey, final_res)
	if !isnil(c.sig_inst_l1) {
		inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(final_res))
	}
	return final_res
}

@[direct_array_access]
fn (c &Checker) collect_mapper_bound_tps_concrete(m MapperId, tps &mem.TypeId, mut out_len &int, mut seen_mask &u64, depth int) bool {
	if depth > 6 || m == nil_mapper_id {
		return false
	}
	md := c.store.mappers.get(u32(m))
	nil_tp_ptr := &mem.TypeId(unsafe { nil })
	match md.kind() {
		.simple {
			src := md.source()
			tp_bit := u64(1) << (u32(src) & 63)
			if (*seen_mask & tp_bit) != 0 && tp_in_slice(tps, *out_len, src) {
				return true
			}
			tgt := md.target()
			if !c.store.is_known_no_free_tv(tgt)
				&& !c.type_has_no_free_vars_except(tgt, nil_tp_ptr, 0, 0) {
				return false
			}
			if *out_len >= 16 {
				return false
			}
			unsafe {
				t_arr := &mem.TypeId(voidptr(tps))
				t_arr[*out_len] = src
				*out_len = *out_len + 1
				*seen_mask = *seen_mask | tp_bit
			}
			return true
		}
		.array {
			ln := md.list_len()
			if ln == 0 {
				return true
			}
			st_i := md.list_start()
			p_ptr := c.store.mapper_pairs.view_ptr(st_i, ln)
			if !isnil(p_ptr) {
				for i in 0 .. ln {
					pair := unsafe { p_ptr[i] }
					tp_bit := u64(1) << (u32(pair.source) & 63)
					if (*seen_mask & tp_bit) != 0 && tp_in_slice(tps, *out_len, pair.source) {
						continue
					}
					if !c.store.is_known_no_free_tv(pair.target)
						&& !c.type_has_no_free_vars_except(pair.target, nil_tp_ptr, 0, 0) {
						return false
					}
					if *out_len >= 16 {
						return false
					}
					unsafe {
						t_arr := &mem.TypeId(voidptr(tps))
						t_arr[*out_len] = pair.source
						*out_len = *out_len + 1
						*seen_mask = *seen_mask | tp_bit
					}
				}
				return true
			}
			for i in 0 .. ln {
				pair := c.store.mapper_pairs.get(st_i + i)
				tp_bit := u64(1) << (u32(pair.source) & 63)
				if (*seen_mask & tp_bit) != 0 && tp_in_slice(tps, *out_len, pair.source) {
					continue
				}
				if !c.store.is_known_no_free_tv(pair.target)
					&& !c.type_has_no_free_vars_except(pair.target, nil_tp_ptr, 0, 0) {
					return false
				}
				if *out_len >= 16 {
					return false
				}
				unsafe {
					t_arr := &mem.TypeId(voidptr(tps))
					t_arr[*out_len] = pair.source
					*out_len = *out_len + 1
					*seen_mask = *seen_mask | tp_bit
				}
			}
			return true
		}
		.merged {
			return c.collect_mapper_bound_tps_concrete(md.mapper1(), tps, mut out_len,
				mut seen_mask, depth + 1)
				&& c.collect_mapper_bound_tps_concrete(md.mapper2(), tps, mut out_len,
					mut seen_mask, depth + 1)
		}
		.function {
			return false
		}
	}
}

@[noinline]
fn (mut c Checker) stamp_lazy_shell_tp_var_bits(sig_id mem.SignatureId, sig0 &SignatureData) u8 {
	if sig0.type_params_len != 0 || sig0.mapper == nil_mapper_id {
		return 0
	}
	base_sig := c.store.get_sig(sig0.target)
	if base_sig.is_lazy_shell() || base_sig.type_params_len != 0 || base_sig.params_len > 16
		|| base_sig.resolved_ret_type == mem.nil_type_id {
		return 0
	}
	if (c.store.get_sig_tp_var_bits(sig0.target) & 3) == 1 {
		c.store.set_sig_tp_var_bits(sig_id, 1)
		return 1
	}
	mut tps := [16]mem.TypeId{}
	mut n := 0
	mut seen_mask := u64(0)
	if !c.collect_mapper_bound_tps_concrete(sig0.mapper, unsafe { &tps[0] }, mut &n,
		mut &seen_mask, 0) {
		c.store.set_sig_tp_var_bits(sig_id, 3)
		return 3
	}
	nil_tp_ptr := &mem.TypeId(unsafe { nil })
	tp_ptr := if n > 0 { unsafe { &tps[0] } } else { nil_tp_ptr }
	if !c.type_has_no_free_vars_except(base_sig.resolved_ret_type, tp_ptr, n, 0)
		|| !c.type_has_no_free_vars_except(base_sig.this_param_type, tp_ptr, n, 0) {
		c.store.set_sig_tp_var_bits(sig_id, 3)
		return 3
	}
	for pi in 0 .. base_sig.params_len {
		pt := c.store.sig_param_at(base_sig.params_start + pi).param_type
		if pt == mem.nil_type_id || !c.type_has_no_free_vars_except(pt, tp_ptr, n, 0) {
			c.store.set_sig_tp_var_bits(sig_id, 3)
			return 3
		}
	}
	if base_sig.has_type_predicate() {
		spred := c.store.sig_predicate(sig0.target)
		if !c.type_has_no_free_vars_except(spred.target_type, tp_ptr, n, 0) {
			c.store.set_sig_tp_var_bits(sig_id, 3)
			return 3
		}
	}
	c.store.set_sig_tp_var_bits(sig_id, 1)
	return 1
}

pub fn (mut c Checker) instantiate_signature(sig_id mem.SignatureId, mapper MapperId) mem.SignatureId {
	if sig_id == mem.nil_signature_id || mapper == nil_mapper_id {
		return sig_id
	}
	sig0 := c.store.get_sig(sig_id)
	if sig0.is_no_free_tv() {
		return sig_id
	}
	skey := (u64(sig_id) << 32) | u64(mapper)
	if !isnil(c.sig_inst_l1) {
		shit := inst_l1_get(c.sig_inst_l1, c.sig_inst_l1_mask, skey)
		if shit != 0 {
			return mem.SignatureId(shit)
		}
	}
	sig_tv := c.store.get_sig_tp_var_bits(sig_id)
	if (sig_tv & 3) == 1 && sig0.type_params_len == 0 {
		return sig_id
	}
	return c.instantiate_signature_entry_slow(sig_id, sig0, sig_tv, mapper, skey)
}

@[noinline]
fn (mut c Checker) try_prune_sig_mapper(mapper MapperId, sm u64) (MapperId, bool) {
	if sm == 0 {
		return nil_mapper_id, true
	}
	md := c.store.mappers.get(u32(mapper))
	if (md.sources_mask & sm) == 0 {
		return nil_mapper_id, true
	}
	cur, cur_md := narrow_merged_mapper_by_mask(c.store, mapper, md, sm)
	if cur == nil_mapper_id {
		return nil_mapper_id, true
	}
	if cur != mapper && cur_md.kind() !in [.array, .merged] {
		return cur, true
	}
	if cur_md.kind() == .array {
		ln := cur_md.list_len()
		if ln == 0 {
			return nil_mapper_id, true
		}
		if ln == 1 {
			return cur, cur != mapper
		}
	}
	mut tps := [16]mem.TypeId{}
	mut vals := [16]mem.TypeId{}
	mut n := 0
	mut seen_mask := u64(0)
	if !append_mapper_pairs(c.store, cur, unsafe { &tps[0] }, unsafe { &vals[0] },
		mut &n, mut &seen_mask, 0) || n <= 1 {
		return cur, cur != mapper
	}
	mut kept_tps := [16]mem.TypeId{}
	mut kept_vals := [16]mem.TypeId{}
	mut kept_n := 0
	for i in 0 .. n {
		bit := u64(1) << (u32(tps[i]) & 63)
		if (sm & bit) != 0 {
			kept_tps[kept_n] = tps[i]
			kept_vals[kept_n] = vals[i]
			kept_n++
		}
	}
	if kept_n == n {
		return cur, cur != mapper
	}
	if kept_n == 0 {
		return nil_mapper_id, true
	}
	pruned := c.store.create_type_mapper(ptr_view(unsafe { &kept_tps[0] }, kept_n),
		ptr_view(unsafe { &kept_vals[0] }, kept_n))
	return pruned, true
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_signature_entry_slow(sig_id mem.SignatureId, sig0 &SignatureData, sig_tv_in u8, mapper MapperId, skey u64) mem.SignatureId {
	sources_mask := if mapper == c.last_inst_mapper {
		c.last_inst_src_mask
	} else {
		c.store.mapper_sources_mask(mapper)
	}
	if sources_mask == 0 {
		if !isnil(c.sig_inst_l1) {
			inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
		}
		return sig_id
	}
	if sources_mask != ~u64(0) {
		ring := unsafe { c.worker_ring() }
		if !isnil(ring) {
			idx := ((u64(u32(sig_id)) * u64(0x9e37_79b9_7f4a_7c15)) >> 51) & sig_tp_mask_cache_mask
			slot := unsafe { &ring.sig_tp_mask_slots[idx] }
			if slot.flag == 1 && slot.ty == u32(sig_id) {
				if (slot.mask & sources_mask) == 0 {
					if !isnil(c.sig_inst_l1) {
						inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
					}
					return sig_id
				}
			} else {
				sm_cached := c.store.get_sig_tp_mask_shared(sig_id)
				if sm_cached != 0 {
					mut wslot := unsafe { &ring.sig_tp_mask_slots[idx] }
					wslot.ty = u32(sig_id)
					wslot.flag = 1
					wslot.mask = sm_cached
					if (sm_cached & sources_mask) == 0 {
						if !isnil(c.sig_inst_l1) {
							inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
						}
						return sig_id
					}
				}
			}
		} else {
			sm_cached := c.store.get_sig_tp_mask_shared(sig_id)
			if sm_cached != 0 && (sm_cached & sources_mask) == 0 {
				if !isnil(c.sig_inst_l1) {
					inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
				}
				return sig_id
			}
		}
	}
	if cached := c.sig_inst_cache.get(skey) {
		mut final_cached := cached
		if c.store.shared && cached != sig_id {
			m_id := u32(skey)
			if m_id == 0 || c.store.mappers.get(m_id).kind() != .function {
				ring := unsafe { c.worker_ring() }
				if isnil(ring)
					|| !test_and_set_ring_bit(unsafe { &ring.promoted_sig_bits[0] },
						promoted_sig_mask, skey) {
					canon := mem.SignatureId(c.store.shared_sig_inst_cache.insert_or_get(skey,
						u32(cached)))
					if canon != cached {
						final_cached = canon
						c.sig_inst_cache.set(skey, canon)
					}
				}
			}
		}
		if !isnil(c.sig_inst_l1) {
			inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(final_cached))
		}
		return final_cached
	}
	if c.store.shared {
		if shared_cached := c.store.shared_sig_inst_cache.get(skey) {
			ring := unsafe { c.worker_ring() }
			if !isnil(ring) {
				_ = test_and_set_ring_bit(unsafe { &ring.promoted_sig_bits[0] },
					promoted_sig_mask, skey)
			}
			return c.cache_sig_inst_result(skey, mem.SignatureId(shared_cached), false)
		}
	}
	mut sig_tv := sig_tv_in
	if (sig_tv & 1) == 0 && sig0.params_len <= 16 {
		if sig0.is_lazy_shell() {
			if sig0.type_params_len == 0 {
				sig_tv = c.stamp_lazy_shell_tp_var_bits(sig_id, sig0)
				if (sig_tv & 3) == 1 {
					return sig_id
				}
			}
		} else if sig0.params_len <= 8 && sig0.type_params_len <= 8 {
			sig_tv = c.stamp_sig_tp_var_bits(sig_id)
		}
	}
	if (sig_tv & 3) == 1 {
		if sig0.type_params_len == 0 {
			return sig_id
		}
		md_m := c.store.mappers.get(u32(mapper))
		is_simple_m := md_m.kind() == .simple
		simple_src := if is_simple_m { md_m.source() } else { mem.nil_type_id }
		mut maps_own := false
		if is_simple_m {
			for ti in 0 .. sig0.type_params_len {
				if c.store.type_list_at(sig0.type_params_start + ti) == simple_src {
					maps_own = true
					break
				}
			}
		} else {
			for ti in 0 .. sig0.type_params_len {
				tp := c.store.type_list_at(sig0.type_params_start + ti)
				if sources_mask != ~u64(0) && (sources_mask & (u64(1) << (u32(tp) & 63))) == 0 {
					continue
				}
				if c.store.map_type_param(mapper, tp) != tp {
					maps_own = true
					break
				}
			}
		}
		if !maps_own {
			if !isnil(c.sig_inst_l1) {
				inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
			}
			return sig_id
		}
	} else {
		mut sig_sm := ~u64(0)
		mut sig_sm_exact := false
		if sources_mask != ~u64(0) {
			if !isnil(unsafe { c.worker_ring() }) {
				sig_sm, sig_sm_exact = c.compute_sig_tp_mask(sig_id, 0)
				if sig_sm_exact {
					if (sig_sm & sources_mask) == 0 {
						if !isnil(c.sig_inst_l1) {
							inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
						}
						return sig_id
					}
				} else if !c.sig_could_reference_tp_mask(sig_id, sources_mask, 0) {
					if !isnil(c.sig_inst_l1) {
						inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
					}
					return sig_id
				}
			} else if !c.sig_could_reference_tp_mask(sig_id, sources_mask, 0) {
				if !isnil(c.sig_inst_l1) {
					inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
				}
				return sig_id
			}
		} else {
			mut m_tps := [16]mem.TypeId{}
			mut m_n := 0
			if extract_mapper_sources(c.store, mapper, unsafe { &m_tps[0] }, mut &m_n, 0)
				&& (m_n == 0 || !c.sig_could_reference_any_tp(sig_id, unsafe { &m_tps[0] }, m_n, 0)) {
				if !isnil(c.sig_inst_l1) {
					inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, skey, u32(sig_id))
				}
				return sig_id
			}
		}
		if sig_sm_exact && sig_sm != ~u64(0) && (sig_sm & sources_mask) != sources_mask
			&& sig0.params_len <= 8 && sig0.type_params_len <= 4 {
			md_m := c.store.mappers.get(u32(mapper))
			if md_m.kind() in [.array, .merged] {
				pm, pchanged := c.try_prune_sig_mapper(mapper, sig_sm)
				if pchanged {
					res_p := if pm == nil_mapper_id {
						sig_id
					} else {
						c.instantiate_signature(sig_id, pm)
					}
					return c.cache_sig_inst_result(skey, res_p, false)
				}
			}
		}
	}
	if active := c.get_active_sig_inst(skey) {
		c.rules.note_cycle_at(c.rules.cycle_scope_depth(cycle_tag_sig, skey))
		c.note_non_rel_cycle()
		return active
	}
	c.local_inst_count++
	if c.instantiation_depth == 0 {
		c.current_inst_count = 0
		c.inst_budget_resets = 0
		c.top_inst_start = c.local_inst_count
	}
	c.current_inst_count++
	if c.instantiation_depth >= max_instantiation_depth || c.current_inst_count > max_instantiation_count {
		c.rules.note_limit()
		return sig_id
	}
	sig_reentry := c.active_sig_reentry_count(sig_id)
	if sig_reentry >= 4 {
		c.rules.note_cycle_at(c.rules.cycle_scope_depth_aux(cycle_tag_sig, u32(sig_id)))
		c.note_non_rel_cycle()
		return sig_id
	}
	seq0 := c.rules.cycle_seq
	lim0 := c.rules.limit_seq
	c.instantiation_depth++
	c.push_active_sig_inst(skey, sig_id, sig_reentry)
	if sig0.is_lazy_shell() {
		return c.instantiate_lazy_shell_signature(sig_id, sig0, mapper, skey, sig_reentry)
	}
	if sig0.type_params_len == 0
		&& ((sig0.flags & sig_has_rest_parameter) == 0 || !c.has_tuple_rest_inst_ex(sig_id, mapper)) {
		c.instantiation_depth--
		c.pop_active_sig_inst(skey, sig_id, sig_reentry)
		if sig0.params_len == 0 && sig0.resolved_ret_type == mem.nil_type_id
			&& sig0.this_param_type == mem.nil_type_id && !sig0.has_type_predicate() {
			return sig_id
		}
		shell_id := c.store.alloc_signature(SignatureData{
			flags:             sig0.flags
			kind:              sig0.kind
			sig_bits:          (sig0.sig_bits & sig_bit_has_predicate) | sig_bit_lazy_shell
			min_arg_count:     sig0.min_arg_count
			type_params_len:   0
			file_id:           sig0.file_id
			decl_node:         sig0.decl_node
			type_params_start: 0
			params_start:      sig0.params_start
			params_len:        sig0.params_len
			this_param_type:   sig0.this_param_type
			this_param_name:   sig0.this_param_name
			resolved_ret_type: sig0.resolved_ret_type
			target:            sig_id
			mapper:            mapper
		})
		// Defer publishing cheap lazy shells until reused (promoted via promoted_sig_bits),
		// avoiding cold cross-core RFOs and overflow spills in shared_sig_inst_cache.
		return c.cache_sig_inst_result(skey, shell_id, false)
	}
	return c.instantiate_signature_slow(sig_id, sig0, mapper, skey, sig_reentry, seq0, lim0)
}

@[noinline]
fn (mut c Checker) instantiate_lazy_shell_signature(sig_id mem.SignatureId, sig0 &SignatureData, mapper MapperId, skey u64, sig_reentry u8) mem.SignatureId {
	base_sig := c.store.get_sig(sig0.target)
	if sig0.type_params_len == 0 || sig0.type_params_start == base_sig.type_params_start {
		comp := c.compose_sequential_mapper(sig0.mapper, mapper)
		if comp == sig0.mapper {
			c.instantiation_depth--
			c.pop_active_sig_inst(skey, sig_id, sig_reentry)
			return c.cache_sig_inst_result(skey, sig_id, false)
		}
		if comp != nil_mapper_id {
			c.instantiation_depth--
			c.pop_active_sig_inst(skey, sig_id, sig_reentry)
			composed := if sig0.type_params_len == 0 && base_sig.type_params_len == 0
				&& (base_sig.flags & sig_has_rest_parameter) == 0
				&& !(base_sig.params_len == 0 && base_sig.resolved_ret_type == mem.nil_type_id
					&& base_sig.this_param_type == mem.nil_type_id && !base_sig.has_type_predicate()) {
				c.instantiate_non_generic_shell_target(sig0.target, base_sig, comp)
			} else {
				c.instantiate_signature(sig0.target, comp)
			}
			return c.cache_sig_inst_result(skey, composed, false)
		}
	} else if sig0.type_params_len <= 8 {
		return c.instantiate_lazy_shell_rem_tps(sig_id, *sig0, mapper, skey, sig_reentry)
	}
	mat_sig_id := c.materialize_signature(sig_id)
	c.instantiation_depth--
	c.pop_active_sig_inst(skey, sig_id, sig_reentry)
	return c.instantiate_signature(mat_sig_id, mapper)
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_non_generic_shell_target(target_id mem.SignatureId, base_sig &SignatureData, comp MapperId) mem.SignatureId {
	tkey := (u64(target_id) << 32) | u64(comp)
	if !isnil(c.sig_inst_l1) {
		thit := inst_l1_get(c.sig_inst_l1, c.sig_inst_l1_mask, tkey)
		if thit != 0 {
			return mem.SignatureId(thit)
		}
	}
	if c.store.shared {
		c.store.shared_sig_inst_cache.prefetch_read(tkey)
	}
	if cached := c.sig_inst_cache.get(tkey) {
		mut final_cached := cached
		if c.store.shared && cached != target_id && !c.suppress_errors && !c.in_variance_probe {
			m_id := u32(tkey)
			if m_id == 0 || c.store.mappers.get(m_id).kind() != .function {
				ring := unsafe { c.worker_ring() }
				if isnil(ring)
					|| !test_and_set_ring_bit(unsafe { &ring.promoted_sig_bits[0] },
						promoted_sig_mask, tkey) {
					canon := mem.SignatureId(c.store.shared_sig_inst_cache.insert_or_get(tkey,
						u32(cached)))
					if canon != cached {
						final_cached = canon
						c.sig_inst_cache.set(tkey, canon)
					}
				}
			}
		}
		if !isnil(c.sig_inst_l1) {
			inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, tkey, u32(final_cached))
		}
		return final_cached
	}
	if c.store.shared && !c.suppress_errors && !c.in_variance_probe {
		m_id := u32(tkey)
		if m_id == 0 || c.store.mappers.get(m_id).kind() != .function {
			if shared_cached := c.store.shared_sig_inst_cache.get(tkey) {
				ring := unsafe { c.worker_ring() }
				if !isnil(ring) {
					_ = test_and_set_ring_bit(unsafe { &ring.promoted_sig_bits[0] },
						promoted_sig_mask, tkey)
				}
				return c.cache_sig_inst_result(tkey, mem.SignatureId(shared_cached), false)
			}
		}
	}
	mut eff_comp := comp
	if c.store.mappers.get(u32(comp)).kind() in [.array, .merged] {
		src_m := c.store.mapper_sources_mask(comp)
		sm, sm_exact := c.compute_sig_tp_mask(target_id, 0)
		if sm_exact && sm != ~u64(0) && (sm & src_m) != src_m {
			pm, pchanged := c.try_prune_sig_mapper(comp, sm)
			if pchanged {
				if pm == nil_mapper_id {
					c.sig_inst_cache.set(tkey, target_id)
					if !isnil(c.sig_inst_l1) {
						inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, tkey, u32(target_id))
					}
					return target_id
				}
				eff_id := c.instantiate_non_generic_shell_target(target_id, base_sig,
					pm)
				c.sig_inst_cache.set(tkey, eff_id)
				if !isnil(c.sig_inst_l1) {
					inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, tkey, u32(eff_id))
				}
				return eff_id
			}
		}
	}
	shell_id := c.store.alloc_signature(SignatureData{
		flags:             base_sig.flags
		kind:              base_sig.kind
		sig_bits:          (base_sig.sig_bits & sig_bit_has_predicate) | sig_bit_lazy_shell
		min_arg_count:     base_sig.min_arg_count
		type_params_len:   0
		file_id:           base_sig.file_id
		decl_node:         base_sig.decl_node
		type_params_start: 0
		params_start:      base_sig.params_start
		params_len:        base_sig.params_len
		this_param_type:   base_sig.this_param_type
		this_param_name:   base_sig.this_param_name
		resolved_ret_type: base_sig.resolved_ret_type
		target:            target_id
		mapper:            eff_comp
	})
	c.sig_inst_cache.set(tkey, shell_id)
	if !isnil(c.sig_inst_l1) {
		inst_l1_put(c.sig_inst_l1, c.sig_inst_l1_mask, tkey, u32(shell_id))
	}
	return shell_id
}

@[noinline]
fn (mut c Checker) instantiate_lazy_shell_rem_tps(sig_id mem.SignatureId, sig0 SignatureData, mapper MapperId, skey u64, sig_reentry u8) mem.SignatureId {
	mut sh_rem_tps := [8]mem.TypeId{}
	mut sh_rem_len := 0
	mut sh_tp_old := [8]mem.TypeId{}
	mut sh_tp_new := [8]mem.TypeId{}
	mut sh_tp_con := [8]mem.TypeId{}
	mut sh_tp_def := [8]mem.TypeId{}
	mut sh_tp_changed_n := 0
	for ti in 0 .. sig0.type_params_len {
		tp := c.store.type_list_at(sig0.type_params_start + ti)
		if c.store.map_type_param(mapper, tp) == tp {
			tpd := c.store.get(tp)
			mut changed_tp := false
			mut new_con := tpd.type0
			mut new_def := tpd.type1
			if tpd.type0 != mem.nil_type_id {
				new_con = c.instantiate_type(tpd.type0, mapper)
				if new_con != tpd.type0 {
					changed_tp = true
				}
			}
			if tpd.type1 != mem.nil_type_id {
				new_def = c.instantiate_type(tpd.type1, mapper)
				if new_def != tpd.type1 {
					changed_tp = true
				}
			}
			out_tp := if changed_tp {
				ntp := c.store.alloc_raw_type(TypeData{
					flags:    tf_type_parameter
					kind:     .type_parameter
					symbol:   tpd.symbol
					extra_u8: tpd.extra_u8
				})
				c.store.set_type_parameter_bounds(ntp, new_con, new_def)
				sh_tp_old[sh_tp_changed_n] = tp
				sh_tp_new[sh_tp_changed_n] = ntp
				sh_tp_con[sh_tp_changed_n] = new_con
				sh_tp_def[sh_tp_changed_n] = new_def
				sh_tp_changed_n++
				ntp
			} else {
				tp
			}
			sh_rem_tps[sh_rem_len] = out_tp
			sh_rem_len++
		}
	}
	eff_after := if sh_tp_changed_n > 0 {
		c.store.combine_type_mappers(c.store.create_type_mapper(ptr_view(unsafe { &sh_tp_old[0] },
			sh_tp_changed_n), ptr_view(unsafe { &sh_tp_new[0] }, sh_tp_changed_n)),
			mapper)
	} else {
		mapper
	}
	if sh_tp_changed_n > 0 {
		for k in 0 .. sh_tp_changed_n {
			orig_d := c.store.get(sh_tp_old[k])
			c0 := sh_tp_con[k]
			d0_b := sh_tp_def[k]
			fc := if c0 != mem.nil_type_id
				&& c.type_references_any_tp(orig_d.type0, unsafe { &sh_tp_old[0] }, sh_tp_changed_n, 0) {
				c.instantiate_type(orig_d.type0, eff_after)
			} else {
				c0
			}
			fd := if d0_b != mem.nil_type_id
				&& c.type_references_any_tp(orig_d.type1, unsafe { &sh_tp_old[0] }, sh_tp_changed_n, 0) {
				c.instantiate_type(orig_d.type1, eff_after)
			} else {
				d0_b
			}
			if fc != c0 || fd != d0_b {
				c.store.set_type_parameter_bounds(sh_tp_new[k], fc, fd)
			}
		}
	}
	comp := c.compose_sequential_mapper(sig0.mapper, eff_after)
	if comp != nil_mapper_id && ((sig0.flags & sig_has_rest_parameter) == 0
		|| !c.has_tuple_rest_inst_ex(sig0.target, comp)) {
		if comp == sig0.mapper && sh_tp_changed_n == 0
			&& sh_rem_len == int(sig0.type_params_len) {
			c.instantiation_depth--
			c.pop_active_sig_inst(skey, sig_id, sig_reentry)
			return c.cache_sig_inst_result(skey, sig_id, false)
		}
		c.instantiation_depth--
		c.pop_active_sig_inst(skey, sig_id, sig_reentry)
		new_ts, new_tl := if sh_rem_len == 0 {
			u32(0), u32(0)
		} else if sh_tp_changed_n == 0 && sh_rem_len == int(sig0.type_params_len) {
			sig0.type_params_start, u32(sig0.type_params_len)
		} else {
			c.store.alloc_type_list_raw(unsafe { &sh_rem_tps[0] }, sh_rem_len)
		}
		shell_id := c.store.alloc_signature(SignatureData{
			flags:             sig0.flags
			kind:              sig0.kind
			sig_bits:          (sig0.sig_bits & sig_bit_has_predicate) | sig_bit_lazy_shell
			min_arg_count:     sig0.min_arg_count
			type_params_len:   u16(new_tl)
			file_id:           sig0.file_id
			decl_node:         sig0.decl_node
			type_params_start: new_ts
			params_start:      sig0.params_start
			params_len:        sig0.params_len
			this_param_type:   sig0.this_param_type
			this_param_name:   sig0.this_param_name
			resolved_ret_type: sig0.resolved_ret_type
			target:            sig0.target
			mapper:            comp
		})
		return c.cache_sig_inst_result(skey, shell_id, false)
	}
	mat_sig_id := c.materialize_signature(sig_id)
	c.instantiation_depth--
	c.pop_active_sig_inst(skey, sig_id, sig_reentry)
	return c.instantiate_signature(mat_sig_id, mapper)
}

@[noinline]
fn (mut c Checker) instantiate_signature_slow(sig_id mem.SignatureId, sig SignatureData, mapper MapperId, skey u64, sig_reentry u8, seq0 u32, lim0 u32) mem.SignatureId {
	mut s_rem_tps := [8]mem.TypeId{}
	mut s_rem_len := 0
	mut h_rem_tps := []mem.TypeId{}
	mut s_tp_old := [8]mem.TypeId{}
	mut s_tp_new := [8]mem.TypeId{}
	mut s_tp_con := [8]mem.TypeId{}
	mut s_tp_def := [8]mem.TypeId{}
	mut s_tp_changed_n := 0
	mut tp_old := []mem.TypeId{}
	mut tp_new := []mem.TypeId{}
	if sig.type_params_len > 0 {
		if sig.type_params_len > 8 {
			h_rem_tps = []mem.TypeId{cap: int(sig.type_params_len)}
		}
		for ti in 0 .. sig.type_params_len {
			tp := c.store.type_list_at(sig.type_params_start + ti)
			if c.store.map_type_param(mapper, tp) == tp {
				tpd := c.store.get(tp)
				mut changed_tp := false
				mut new_con := tpd.type0
				mut new_def := tpd.type1
				if tpd.type0 != mem.nil_type_id {
					new_con = c.instantiate_type(tpd.type0, mapper)
					if new_con != tpd.type0 {
						changed_tp = true
					}
				}
				if tpd.type1 != mem.nil_type_id {
					new_def = c.instantiate_type(tpd.type1, mapper)
					if new_def != tpd.type1 {
						changed_tp = true
					}
				}
				out_tp := if changed_tp {
					ntp := c.store.alloc_raw_type(TypeData{
						flags:    tf_type_parameter
						kind:     .type_parameter
						symbol:   tpd.symbol
						extra_u8: tpd.extra_u8
					})
					c.store.set_type_parameter_bounds(ntp, new_con, new_def)
					if sig.type_params_len <= 8 && s_tp_changed_n < 8 {
						s_tp_old[s_tp_changed_n] = tp
						s_tp_new[s_tp_changed_n] = ntp
						s_tp_con[s_tp_changed_n] = new_con
						s_tp_def[s_tp_changed_n] = new_def
						s_tp_changed_n++
					} else {
						tp_old << tp
						tp_new << ntp
					}
					ntp
				} else {
					tp
				}
				if sig.type_params_len <= 8 {
					s_rem_tps[s_rem_len] = out_tp
					s_rem_len++
				} else {
					h_rem_tps << out_tp
				}
			}
		}
	}
	eff_mapper := if s_tp_changed_n > 0 {
		c.store.combine_type_mappers(c.store.create_type_mapper(ptr_view(unsafe { &s_tp_old[0] },
			s_tp_changed_n), ptr_view(unsafe { &s_tp_new[0] }, s_tp_changed_n)), mapper)
	} else if tp_old.len > 0 {
		c.store.combine_type_mappers(c.store.create_type_mapper(tp_old, tp_new), mapper)
	} else {
		mapper
	}
	if s_tp_changed_n > 0 {
		for k in 0 .. s_tp_changed_n {
			orig_d := c.store.get(s_tp_old[k])
			c0 := s_tp_con[k]
			d0_b := s_tp_def[k]
			fc := if c0 != mem.nil_type_id
				&& c.type_references_any_tp(orig_d.type0, unsafe { &s_tp_old[0] }, s_tp_changed_n, 0) {
				c.instantiate_type(orig_d.type0, eff_mapper)
			} else {
				c0
			}
			fd := if d0_b != mem.nil_type_id
				&& c.type_references_any_tp(orig_d.type1, unsafe { &s_tp_old[0] }, s_tp_changed_n, 0) {
				c.instantiate_type(orig_d.type1, eff_mapper)
			} else {
				d0_b
			}
			if fc != c0 || fd != d0_b {
				c.store.set_type_parameter_bounds(s_tp_new[k], fc, fd)
			}
		}
	} else if tp_old.len > 0 {
		for k in 0 .. tp_old.len {
			orig_d := c.store.get(tp_old[k])
			fc := if orig_d.type0 != mem.nil_type_id {
				c.instantiate_type(orig_d.type0, eff_mapper)
			} else {
				mem.nil_type_id
			}
			fd := if orig_d.type1 != mem.nil_type_id {
				c.instantiate_type(orig_d.type1, eff_mapper)
			} else {
				mem.nil_type_id
			}
			c.store.set_type_parameter_bounds(tp_new[k], fc, fd)
		}
	}
	rem_len := if sig.type_params_len <= 8 { s_rem_len } else { h_rem_tps.len }
	mut sig_changed := s_tp_changed_n > 0 || tp_old.len > 0 || rem_len != int(sig.type_params_len)
	if tp_old.len > 0 {
		unsafe {
			tp_old.free()
			tp_new.free()
		}
	}
	if !c.has_tuple_rest_inst_ex(sig_id, eff_mapper) {
		c.instantiation_depth--
		c.pop_active_sig_inst(skey, sig_id, sig_reentry)
		new_ts, new_tl := if rem_len == 0 {
			u32(0), u32(0)
		} else if !sig_changed {
			sig.type_params_start, u32(sig.type_params_len)
		} else if sig.type_params_len <= 8 {
			c.store.alloc_type_list_raw(unsafe { &s_rem_tps[0] }, s_rem_len)
		} else {
			c.store.alloc_type_list(h_rem_tps)
		}
		if h_rem_tps.len > 0 {
			unsafe {
				h_rem_tps.free()
			}
		}
		if !sig_changed && sig.params_len == 0 && sig.resolved_ret_type == mem.nil_type_id
			&& sig.this_param_type == mem.nil_type_id && !sig.has_type_predicate() {
			return sig_id
		}
		shell_id := c.store.alloc_signature(SignatureData{
			flags:             sig.flags
			kind:              sig.kind
			sig_bits:          (sig.sig_bits & sig_bit_has_predicate) | sig_bit_lazy_shell
			min_arg_count:     sig.min_arg_count
			type_params_len:   u16(new_tl)
			file_id:           sig.file_id
			decl_node:         sig.decl_node
			type_params_start: new_ts
			params_start:      sig.params_start
			params_len:        sig.params_len
			this_param_type:   sig.this_param_type
			this_param_name:   sig.this_param_name
			resolved_ret_type: sig.resolved_ret_type
			target:            sig_id
			mapper:            eff_mapper
		})
		return c.cache_sig_inst_result(skey, shell_id, false)
	}
	mut stack_params := [8]SignatureParam{}
	mut heap_params := []SignatureParam{}
	mut stack_n := 0
	mut unpacked_rest_tuple := false
	for pi in 0 .. sig.params_len {
		p := c.store.sig_param_at(sig.params_start + pi)
		inst_pty := c.instantiate_type(p.param_type, eff_mapper)
		if inst_pty != p.param_type {
			sig_changed = true
		}
		if p.is_rest && c.store.kind(inst_pty) == .tuple {
			td := c.store.get(inst_pty)
			if td.scalar1 == 1 {
				te0 := c.store.tuple_elem_at(td.scalar0)
				if te0.flags == elem_variadic
					&& (c.store.flags(te0.element_type) & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution)) != 0 {
					sp_var := SignatureParam{
						name_atom:  p.name_atom
						symbol:     p.symbol
						param_type: inst_pty
						is_rest:    true
					}
					if unpacked_rest_tuple {
						heap_params << sp_var
					} else if stack_n < 8 {
						stack_params[stack_n] = sp_var
						stack_n++
					} else {
						heap_params = []SignatureParam{cap: int(sig.params_len) + 4}
						for k in 0 .. stack_n {
							heap_params << stack_params[k]
						}
						heap_params << sp_var
						unpacked_rest_tuple = true
					}
					continue
				}
			}
			sig_changed = true
			if !unpacked_rest_tuple && stack_n > 0 {
				heap_params = []SignatureParam{cap: int(sig.params_len) + 4}
				for k in 0 .. stack_n {
					heap_params << stack_params[k]
				}
			}
			unpacked_rest_tuple = true
			c.append_unpacked_tuple_rest_params(inst_pty, p.name_atom, p.symbol, mut heap_params,
				0)
			continue
		}
		sp_out := SignatureParam{
			name_atom:   p.name_atom
			symbol:      p.symbol
			param_type:  inst_pty
			is_optional: p.is_optional
			is_rest:     p.is_rest
			has_init:    p.has_init
		}
		if !unpacked_rest_tuple && stack_n < 8 && heap_params.len == 0 {
			stack_params[stack_n] = sp_out
			stack_n++
		} else {
			if heap_params.len == 0 && stack_n > 0 {
				heap_params = []SignatureParam{cap: int(sig.params_len)}
				for k in 0 .. stack_n {
					heap_params << stack_params[k]
				}
			}
			heap_params << sp_out
		}
	}
	ret := c.instantiate_type(sig.resolved_ret_type, eff_mapper)
	if ret != sig.resolved_ret_type {
		sig_changed = true
	}
	this_t := if sig.this_param_type != mem.nil_type_id {
		c.instantiate_type(sig.this_param_type, eff_mapper)
	} else {
		mem.nil_type_id
	}
	if this_t != sig.this_param_type {
		sig_changed = true
	}
	orig_pred := if sig.has_type_predicate() {
		c.store.sig_predicate(sig_id)
	} else {
		TypePredicate{}
	}
	mut pred := orig_pred
	if sig.has_type_predicate() && pred.target_type != mem.nil_type_id {
		pred.target_type = c.instantiate_type(pred.target_type, eff_mapper)
		if pred.target_type != orig_pred.target_type {
			sig_changed = true
		}
	}
	c.instantiation_depth--
	c.pop_active_sig_inst(skey, sig_id, sig_reentry)
	if !sig_changed {
		return c.cache_sig_inst_result(skey, sig_id, false)
	}
	ps, pl := if heap_params.len > 0 {
		c.store.sig_params.alloc_slice(heap_params)
	} else if stack_n > 0 {
		c.store.sig_params.alloc_slice_raw(&stack_params[0], stack_n)
	} else {
		u32(0), u32(0)
	}
	mut new_flags := sig.flags
	if unpacked_rest_tuple {
		mut has_rest_now := false
		for np in heap_params {
			if np.is_rest {
				has_rest_now = true
				break
			}
		}
		if has_rest_now {
			new_flags |= sig_has_rest_parameter
		} else {
			new_flags &= ~sig_has_rest_parameter
		}
	}
	new_min := if heap_params.len > 0 {
		c.compute_min_arg_count(heap_params)
	} else if stack_n > 0 {
		c.compute_min_arg_count_ptr(unsafe { &stack_params[0] }, stack_n)
	} else {
		u16(0)
	}
	new_ts, new_tl := if sig.type_params_len <= 8 {
		c.store.alloc_type_list_raw(unsafe { &s_rem_tps[0] }, s_rem_len)
	} else {
		c.store.alloc_type_list(h_rem_tps)
	}
	res_sig := c.store.alloc_signature_with_pred(SignatureData{
		flags:             new_flags
		kind:              sig.kind
		min_arg_count:     new_min
		file_id:           sig.file_id
		decl_node:         sig.decl_node
		type_params_start: new_ts
		type_params_len:   u16(new_tl)
		params_start:      ps
		params_len:        pl
		this_param_type:   this_t
		this_param_name:   sig.this_param_name
		resolved_ret_type: ret
		target:            sig_id
		mapper:            eff_mapper
	}, sig.has_type_predicate(), pred)
	unsafe {
		if heap_params.len > 0 {
			heap_params.free()
		}
		if h_rem_tps.len > 0 {
			h_rem_tps.free()
		}
	}
	return c.cache_sig_inst_result(skey, res_sig, c.rules.cycle_seq == seq0
		&& c.rules.limit_seq == lim0)
}

fn (mut c Checker) type_list_could_have_vars(tys []mem.TypeId) bool {
	for t in tys {
		if t != mem.nil_type_id && c.object_could_contain_type_vars(t) {
			return true
		}
	}
	return false
}

fn (mut c Checker) append_unpacked_tuple_rest_params(tuple_ty mem.TypeId, fallback_name mem.AtomId, sym GlobalSymbolId, mut out []SignatureParam, depth int) {
	td := c.store.get(tuple_ty)
	for ei in 0 .. td.scalar1 {
		te := c.store.tuple_elem_at(td.scalar0 + ei)
		pname := if te.labeled_name != mem.empty_atom_id {
			te.labeled_name
		} else {
			fallback_name
		}
		if te.is_rest || te.flags == elem_variadic {
			if c.store.kind(te.element_type) == .tuple && depth < 4 {
				c.append_unpacked_tuple_rest_params(te.element_type, pname, sym, mut out,
					depth + 1)
			} else {
				rest_ty := if te.flags == elem_variadic || c.is_array_type(te.element_type) {
					te.element_type
				} else {
					c.create_array_type(te.element_type, false)
				}
				out << SignatureParam{
					name_atom:  pname
					symbol:     sym
					param_type: rest_ty
					is_rest:    true
				}
			}
		} else {
			out << SignatureParam{
				name_atom:   pname
				symbol:      sym
				param_type:  te.element_type
				is_optional: te.is_optional
			}
		}
	}
}

@[noinline]
fn (mut c Checker) instantiate_cond_alias_infer_step(ck mem.TypeId, ext mem.TypeId, body mem.TypeId, sub_mapper MapperId) (bool, mem.TypeId, MapperId) {
	has_inf, inf_mapper := c.infer_conditional_ext_mapper(ck, ext)
	if !has_inf {
		return false, mem.nil_type_id, sub_mapper
	}
	inst_ext := c.instantiate_type(ext, inf_mapper)
	if c.is_type_assignable_to(ck, inst_ext) {
		return true, c.cond_true_type(body), c.store.combine_type_mappers(inf_mapper, sub_mapper)
	}
	return true, c.cond_false_type(body), sub_mapper
}

@[noinline]
fn (mut c Checker) instantiate_cond_alias_tail_args(cd &TypeData, tp_list []mem.TypeId, chosen_mapper MapperId) []mem.TypeId {
	mut next_args := []mem.TypeId{cap: int(cd.scalar1)}
	for ni in 0 .. cd.scalar1 {
		na := c.store.type_list_at(cd.scalar0 + ni)
		next_args << c.instantiate_type(na, chosen_mapper)
	}
	new_eff := c.fill_default_type_arguments(tp_list, next_args)
	unsafe {
		if new_eff.data != next_args.data {
			next_args.free()
		}
	}
	return new_eff
}

@[direct_array_access; noinline]
fn (mut c Checker) instantiate_type_alias_body(asym GlobalSymbolId, tp_list []mem.TypeId, eff_args_in []mem.TypeId, body mem.TypeId) mem.TypeId {
	bd := c.store.get(body)
	if bd.kind != .conditional {
		sub_mapper := c.store.create_type_mapper(tp_list, eff_args_in)
		return c.instantiate_type(body, sub_mapper)
	}
	mut bd_ext_has_infer := false
	if c.object_could_contain_type_vars(bd.type1) {
		mut bd_buf := InferParamsBuf{}
		c.collect_infer_type_params_buf(bd.type1, mut bd_buf)
		bd_ext_has_infer = bd_buf.len > 0
		bd_buf.free()
	}
	mut owned_args := empty_view[mem.TypeId]()
	mut has_owned := false
	mut use_owned := false
	mid_gate := c.begin_rel_cycle_gate()
	mut mid_keys := [4]u64{}
	mut mid_lens := [4]int{}
	mut mid_args := [4][8]mem.TypeId{}
	mut mid_cnt := 0
	for tail_iter := 0; tail_iter < max_tail_recursion_depth; tail_iter++ {
		eff_args := if use_owned { owned_args } else { eff_args_in }
		if tail_iter > 0 && tail_iter <= 4 && !c.type_list_could_have_vars(eff_args) {
			mid_k := hash_alias_inst(asym, eff_args)
			if cached_mid := c.store.lookup_alias_inst_worker(c.worker_id, mid_k, asym,
				eff_args) {
				if has_owned {
					unsafe {
						owned_args.free()
					}
				}
				return cached_mid
			}
		}
		sub_mapper := c.store.create_type_mapper(tp_list, eff_args)
		if c.store.kind(bd.type0) == .type_parameter {
			mapped_ck := c.store.map_type_param(sub_mapper, bd.type0)
			if (c.store.flags(mapped_ck) & tf_union) != 0 {
				res_u := c.instantiate_type(body, sub_mapper)
				if has_owned {
					unsafe {
						owned_args.free()
					}
				}
				return res_u
			}
		}
		ck := c.instantiate_type(bd.type0, sub_mapper)
		ext := c.instantiate_type(bd.type1, sub_mapper)
		if c.store.kind(bd.type0) == .type_parameter && (c.store.flags(ck) & tf_never) != 0 {
			if has_owned {
				unsafe {
					owned_args.free()
				}
			}
			return c.store.never_type
		}
		if c.type_contains_type_parameter(ck) || c.type_contains_outer_type_parameter(ext)
			|| (c.store.flags(ck) & tf_any) != 0 {
			res_c := c.instantiate_type(body, sub_mapper)
			if has_owned {
				unsafe {
					owned_args.free()
				}
			}
			return res_c
		}
		mut chosen := mem.nil_type_id
		mut chosen_mapper := sub_mapper
		mut did_infer := false
		if (bd_ext_has_infer || c.type_list_could_have_vars(eff_args))
			&& c.object_could_contain_type_vars(ext) {
			did_infer, chosen, chosen_mapper = c.instantiate_cond_alias_infer_step(ck, ext,
				body, sub_mapper)
		}
		if !did_infer {
			if c.is_type_assignable_to(ck, ext) {
				chosen = c.cond_true_type(body)
			} else {
				chosen = c.cond_false_type(body)
			}
		}
		cd := c.store.get(chosen)
		if cd.kind == .type_reference && cd.type0 != mem.nil_type_id
			&& c.store.get(cd.type0).symbol == asym {
			new_eff := c.instantiate_cond_alias_tail_args(cd, tp_list, chosen_mapper)
			if tail_iter < 4 && mid_cnt < 4 && new_eff.len <= 8
				&& !c.type_list_could_have_vars(new_eff) {
				mid_keys[mid_cnt] = hash_alias_inst(asym, new_eff)
				mid_lens[mid_cnt] = new_eff.len
				for mj in 0 .. new_eff.len {
					mid_args[mid_cnt][mj] = new_eff[mj]
				}
				mid_cnt++
			}
			unsafe {
				if has_owned {
					owned_args.free()
				}
				owned_args = new_eff
			}
			has_owned = true
			use_owned = true
			continue
		}
		res_f := c.instantiate_type(chosen, chosen_mapper)
		if mid_cnt > 0 && res_f != c.store.error_type && res_f != c.store.resolving_type
			&& mid_gate.is_cycle_ok(c) {
			for mi in 0 .. mid_cnt {
				m_view := ptr_view(unsafe { &mid_args[mi][0] }, mid_lens[mi])
				_ = c.store.store_alias_inst_worker(c.worker_id, mid_keys[mi], asym,
					m_view, res_f)
			}
		}
		if has_owned {
			unsafe {
				owned_args.free()
			}
		}
		return res_f
	}
	if has_owned {
		unsafe {
			owned_args.free()
		}
	}
	c.rules.note_limit()
	c.error_at_node(mem.nil_node_id, 2589)
	return c.store.error_type
}

fn (mut c Checker) is_function_object_type(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if d.kind != .object {
		return false
	}
	if d.symbol != nil_global_symbol_id || d.type1 != mem.nil_type_id {
		return false
	}
	if (d.object_flags & of_single_signature_type) != 0 {
		return true
	}
	rm := c.resolve_structured_type_members(ty)
	return rm.props_len == 0 && rm.indices_len == 0
		&& ((rm.call_sigs_len == 1 && rm.ctor_sigs_len == 0)
			|| (rm.ctor_sigs_len == 1 && rm.call_sigs_len == 0))
}

// ============================================================================
// Built-in Utility Types & Helpers
// ============================================================================

fn (mut c Checker) try_evaluate_builtin_utility_type(name string, targs []mem.TypeId) ?mem.TypeId {
	if name.len < 4 || name.len > 21 {
		return none
	}
	b0 := name[0]
	match b0 {
		`P`, `R`, `O`, `E`, `N`, `I`, `C`, `A`, `U`, `L` {}
		else { return none }
	}
	if b0 != `N` && b0 != `A` && b0 != `U` && b0 != `L` && b0 != `C` {
		if targs.len >= 1 && name in ['Partial', 'Required', 'Readonly'] {
			add_opt := name == 'Partial'
			remove_opt := name == 'Required'
			add_ro := name == 'Readonly'
			if res := c.apply_mapped_transform_checked(targs[0], add_opt, remove_opt,
				add_ro, false, 0)
			{
				return res
			}
			return none
		}
		check_actual_obj := name == 'Extract' || name == 'Exclude'
		for ta in targs {
			if c.type_contains_type_parameter(ta)
				|| (check_actual_obj && c.type_has_actual_type_parameter(ta)) {
				return none
			}
		}
	} else if name !in ['NoInfer', 'Awaited', 'Uppercase', 'Lowercase', 'Capitalize', 'Uncapitalize'] {
		for ta in targs {
			if c.type_contains_type_parameter(ta) {
				return none
			}
		}
	}
	match name {
		'Partial' {
			if targs.len >= 1 {
				return c.apply_mapped_transform(targs[0], true, false, false, false)
			}
		}
		'Required' {
			if targs.len >= 1 {
				return c.apply_mapped_transform(targs[0], false, true, false, false)
			}
		}
		'Readonly' {
			if targs.len >= 1 {
				return c.apply_mapped_transform(targs[0], false, false, true, false)
			}
		}
		'Record' {
			if targs.len >= 2 {
				return c.evaluate_record_type(targs[0], targs[1])
			}
		}
		'Pick' {
			if targs.len >= 2 {
				return c.evaluate_pick_or_omit_type(targs[0], targs[1], true)
			}
		}
		'Omit' {
			if targs.len >= 2 {
				return c.evaluate_pick_or_omit_type(targs[0], targs[1], false)
			}
		}
		'Exclude' {
			if targs.len >= 2 {
				return c.evaluate_exclude_type(targs[0], targs[1])
			}
		}
		'Extract' {
			if targs.len >= 2 {
				return c.evaluate_extract_type(targs[0], targs[1])
			}
		}
		'NonNullable' {
			if targs.len >= 1 {
				return c.get_non_nullable_type(targs[0])
			}
		}
		'ReturnType' {
			if targs.len >= 1 {
				sigs := c.get_call_signatures_of_type(targs[0])
				if sigs.len > 0 {
					sig := c.store.get_sig(sigs[0])
					sret := c.get_sig_ret_type(sigs[0])
					if sig.type_params_len > 0 {
						mapper := c.create_sig_tp_fallback_mapper(sig)
						return c.instantiate_type(sret, mapper)
					}
					return sret
				}
				return c.store.any_type
			}
		}
		'InstanceType' {
			if targs.len >= 1 {
				ctors := c.get_construct_signatures_of_type(targs[0])
				if ctors.len > 0 {
					sig := c.store.get_sig(ctors[0])
					sret := c.get_sig_ret_type(ctors[0])
					if sig.type_params_len > 0 {
						mapper := c.create_sig_tp_fallback_mapper(sig)
						return c.instantiate_type(sret, mapper)
					}
					return sret
				}
				return c.store.any_type
			}
		}
		'Parameters' {
			if targs.len >= 1 {
				sigs := c.get_call_signatures_of_type(targs[0])
				if sigs.len > 0 {
					mat_sid := c.materialize_signature(sigs[0])
					sig := c.store.get_sig(mat_sid)
					mapper := if sig.type_params_len > 0 {
						c.create_sig_tp_fallback_mapper(sig)
					} else {
						nil_mapper_id
					}
					params := c.store.sig_param_slice(sig.params_start, sig.params_len)
					mut elems := []TupleElementInfo{cap: params.len}
					for p in params {
						mut elem_ty := if mapper != nil_mapper_id {
							c.instantiate_type(p.param_type, mapper)
						} else {
							p.param_type
						}
						mut e_flags := if p.is_rest {
							elem_rest
						} else if p.is_optional {
							elem_optional
						} else {
							elem_required
						}
						if p.is_rest {
							if c.is_array_type(elem_ty) {
								elem_ty = c.get_element_type_of_array_type(elem_ty)
							} else if c.store.kind(elem_ty) != .tuple {
								e_flags = elem_variadic
							}
						}
						elems << TupleElementInfo{
							flags:        e_flags
							element_type: elem_ty
							is_optional:  p.is_optional
							is_rest:      p.is_rest
						}
					}
					res_ptup := c.store.create_tuple_type(elems, false, mem.nil_type_id)
					unsafe {
						elems.free()
					}
					return res_ptup
				}
				return c.store.never_type
			}
		}
		'ConstructorParameters' {
			if targs.len >= 1 {
				ctors := c.get_construct_signatures_of_type(targs[0])
				if ctors.len > 0 {
					mat_cid := c.materialize_signature(ctors[0])
					sig := c.store.get_sig(mat_cid)
					params := c.store.sig_param_slice(sig.params_start, sig.params_len)
					mut elems := []TupleElementInfo{cap: params.len}
					for p in params {
						mut elem_ty := p.param_type
						mut e_flags := if p.is_rest {
							elem_rest
						} else if p.is_optional {
							elem_optional
						} else {
							elem_required
						}
						if p.is_rest {
							if c.is_array_type(p.param_type) {
								elem_ty = c.get_element_type_of_array_type(p.param_type)
							} else if c.store.kind(p.param_type) != .tuple {
								e_flags = elem_variadic
							}
						}
						elems << TupleElementInfo{
							flags:        e_flags
							element_type: elem_ty
							is_optional:  p.is_optional
							is_rest:      p.is_rest
						}
					}
					res_ctup := c.store.create_tuple_type(elems, false, mem.nil_type_id)
					unsafe {
						elems.free()
					}
					return res_ctup
				}
				return c.store.never_type
			}
		}
		'Awaited' {
			if targs.len >= 1 {
				res := c.unwrap_awaited_type(targs[0])
				if res != targs[0] || !c.type_contains_type_parameter(res) {
					return res
				}
			}
		}
		'NoInfer' {
			if targs.len >= 1 {
				return targs[0]
			}
		}
		'Uppercase' {
			if targs.len >= 1 {
				return c.apply_string_mapping(.uppercase, targs[0])
			}
		}
		'Lowercase' {
			if targs.len >= 1 {
				return c.apply_string_mapping(.lowercase, targs[0])
			}
		}
		'Capitalize' {
			if targs.len >= 1 {
				return c.apply_string_mapping(.capitalize, targs[0])
			}
		}
		'Uncapitalize' {
			if targs.len >= 1 {
				return c.apply_string_mapping(.uncapitalize, targs[0])
			}
		}
		else {}
	}
	return none
}

fn (mut c Checker) apply_mapped_transform(ty mem.TypeId, add_opt bool, remove_opt bool, add_ro bool, remove_ro bool) mem.TypeId {
	if res := c.apply_mapped_transform_checked(ty, add_opt, remove_opt, add_ro, remove_ro, 0) {
		return res
	}
	return ty
}

@[noinline]
fn (mut c Checker) apply_mapped_transform_checked(ty mem.TypeId, add_opt bool, remove_opt bool, add_ro bool, remove_ro bool, depth int) ?mem.TypeId {
	if depth > 16 {
		return none
	}
	if (c.store.flags(ty) & tf_union) != 0 {
		has_tp := c.type_contains_type_parameter(ty)
		members := c.get_union_members(ty)
		mut parts := []mem.TypeId{cap: members.len}
		mut changed := false
		for m in members {
			mf := c.store.flags(m)
			mk := c.store.kind(m)
			if (mf & (tf_object | tf_intersection | tf_union)) == 0
				&& mk !in [.tuple, .conditional, .mapped] {
				if has_tp
					&& (mf & (tf_primitive | tf_literal | tf_enum_literal | tf_unique_es_symbol | tf_es_symbol | tf_big_int | tf_void | tf_undefined | tf_null | tf_never | tf_any | tf_unknown | tf_non_primitive)) == 0 {
					unsafe {
						parts.free()
					}
					return none
				}
				parts << m
				continue
			}
			if tm := c.apply_mapped_transform_checked(m, add_opt, remove_opt, add_ro, remove_ro,
				depth + 1)
			{
				if tm != m {
					changed = true
				}
				parts << tm
			} else {
				unsafe {
					parts.free()
				}
				return none
			}
		}
		res_u := if changed { c.get_union_type(parts) } else { ty }
		unsafe {
			parts.free()
		}
		return res_u
	}
	sd := c.store.get(ty)
	if sd.kind == .tuple {
		elems := c.store.tuple_elem_slice(sd.scalar0, sd.scalar1)
		if c.type_contains_type_parameter(ty) && elems.any(it.is_rest) {
			return none
		}
		is_ro := if add_ro {
			true
		} else if remove_ro {
			false
		} else {
			(sd.object_flags & of_is_readonly) != 0
		}
		mut new_elems := []TupleElementInfo{cap: elems.len}
		for e in elems {
			mut val_ty := e.element_type
			mut is_opt := e.is_optional
			if add_opt {
				is_opt = true
			} else if remove_opt {
				is_opt = false
			}
			if is_opt && !e.is_optional && c.strict_null_checks() {
				val_ty = c.get_optional_type(val_ty, true)
			}
			mut eflags := if is_opt { elem_optional } else { elem_required }
			if e.is_rest {
				eflags |= elem_rest
			} else if e.flags == elem_variadic {
				eflags = elem_variadic
			}
			new_elems << TupleElementInfo{
				flags:        eflags
				element_type: val_ty
				labeled_name: e.labeled_name
				is_optional:  is_opt
				is_rest:      e.is_rest
			}
		}
		res_tup := c.store.create_tuple_type(new_elems, is_ro, mem.nil_type_id)
		unsafe {
			new_elems.free()
		}
		return res_tup
	}
	if sd.kind == .conditional {
		if c.type_contains_type_parameter(ty) {
			if c.store.kind(sd.type0) != .type_parameter
				&& !c.object_could_contain_type_vars(sd.type1) {
				s_t2 := c.cond_true_type(ty)
				s_t3 := c.cond_false_type(ty)
				if s_t2 != mem.nil_type_id && s_t3 != mem.nil_type_id {
					t2 := c.apply_mapped_transform_checked(s_t2, add_opt, remove_opt,
						add_ro, remove_ro, depth + 1) or { return none }
					t3 := c.apply_mapped_transform_checked(s_t3, add_opt, remove_opt,
						add_ro, remove_ro, depth + 1) or { return none }
					if t2 == t3 || c.is_type_identical_to(t2, t3) {
						return t2
					}
				}
			}
			return none
		}
		return ty
	}
	if sd.kind == .intersection && c.type_contains_type_parameter(ty) {
		members := c.store.type_list_slice(sd.scalar0, sd.scalar1)
		mut parts := []mem.TypeId{cap: members.len}
		mut changed := false
		for m in members {
			if tm := c.apply_mapped_transform_checked(m, add_opt, remove_opt, add_ro, remove_ro,
				depth + 1)
			{
				if tm != m {
					changed = true
				}
				parts << tm
			} else {
				unsafe {
					parts.free()
				}
				return none
			}
		}
		res_i := if changed { c.get_intersection_type(parts) } else { ty }
		unsafe {
			parts.free()
		}
		return res_i
	}
	if sd.kind == .mapped {
		s_ex := c.store.type_extra_of(sd)
		if s_ex.type3 == mem.nil_type_id {
			m_tp := sd.type0
			m_tmpl_id := sd.type1
			m_con_id := s_ex.type2
			inner_mod := sd.scalar0
			m_con := c.store.get(m_con_id)
			m_tmpl := c.store.get(m_tmpl_id)
			if m_con.kind == .index && m_tmpl.kind == .indexed_access
				&& m_tmpl.type0 == m_con.type0 && m_tmpl.type1 == m_tp {
				m_src := m_con.type0
			new_ro := if add_ro {
				true
			} else if remove_ro {
				false
			} else {
				(inner_mod & 1) != 0
			}
			new_rm_ro := if remove_ro {
				true
			} else if add_ro {
				false
			} else {
				(inner_mod & 2) != 0
			}
			new_opt := if add_opt {
				true
			} else if remove_opt {
				false
			} else {
				(inner_mod & 4) != 0
			}
			new_rm_opt := if remove_opt {
				true
			} else if add_opt {
				false
			} else {
				(inner_mod & 8) != 0
			}
			new_bits := (if new_ro { u32(1) } else { u32(0) }) | (if new_rm_ro {
				u32(2)
			} else {
				u32(0)
			}) | (if new_opt { u32(4) } else { u32(0) }) | (if new_rm_opt {
				u32(8)
			} else {
				u32(0)
			})
			if inner_res := c.apply_mapped_transform_checked(m_src, new_opt, new_rm_opt,
				new_ro, new_rm_ro, depth + 1) {
				return inner_res
			}
				if new_bits == inner_mod {
					return ty
				}
				return none
			}
		}
	}
	if !add_opt && !remove_opt && (add_ro || remove_ro) && c.is_array_type(ty) {
		is_ro := if add_ro { true } else { false }
		return c.create_array_type(c.get_element_type_of_array_type(ty), is_ro)
	}
	if c.type_contains_type_parameter(ty) {
		if sd.kind == .type_reference
			&& (c.store.get(sd.type0).object_flags & of_alias_target) != 0 && depth < 14
			&& c.alias_expand_depth < 8 {
			asym := c.store.get(sd.type0).symbol
			if asym != nil_global_symbol_id && !c.resolving_declared_symbols.contains(u64(asym)) {
				body := c.get_declared_type_of_symbol(asym)
				bd := c.store.get(body)
				if bd.kind in [.conditional, .intersection, .union, .mapped]
					|| (bd.kind == .object && (bd.object_flags & of_mapped) == 0)
					|| (bd.kind == .type_reference && bd.type0 != mem.nil_type_id
						&& (c.store.get(bd.type0).object_flags & of_alias_target) != 0) {
					exp := c.expand_deferred_alias_type_ref(ty)
					if exp != ty && exp != mem.nil_type_id {
						return c.apply_mapped_transform_checked(exp, add_opt, remove_opt,
							add_ro, remove_ro, depth + 1)
					}
				}
			}
		}
		can_obj := (sd.kind == .object && (sd.object_flags & of_mapped) == 0)
			|| sd.kind == .interface
			|| (sd.kind == .type_reference && (sd.object_flags & of_alias_target) == 0
				&& (c.store.get(sd.type0).object_flags & of_alias_target) == 0
				&& c.store.kind(sd.type0) in [.interface, .object])
		if !can_obj || c.is_array_type(ty) {
			return none
		}
	}
	rm := c.resolve_structured_type_members(ty)
	mut this_mapper := nil_mapper_id
	this_target := if sd.kind == .type_reference { sd.type0 } else { ty }
	if c.store.kind(this_target) == .interface {
		if o_this := c.get_this_type_if_present(this_target) {
			this_mapper = c.store.create_simple_type_mapper(o_this, ty)
		}
	}
	p_n := int(rm.props_len)
	mut s_props := [16]PropertyInfo{}
	mut h_props := if p_n > 16 {
		[]PropertyInfo{cap: p_n}
	} else {
		empty_view[PropertyInfo]()
	}
	mut changed := false
	for pi in 0 .. rm.props_len {
		p := c.store.prop_at(rm.props_start + pi)
		mut np := p
		if this_mapper != nil_mapper_id {
			pt := c.instantiate_type(p.prop_type, this_mapper)
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type { pt } else { c.instantiate_type(p_wt, this_mapper) }
			if pt != p.prop_type || wt != p_wt {
				np = c.store.with_prop_types(p, pt, wt)
				changed = true
			}
		}
		if add_opt {
			if !np.is_optional() {
				changed = true
			}
			np.set_optional(true)
		} else if remove_opt {
			if np.is_optional() {
				changed = true
			}
			np.set_optional(false)
		}
		if add_ro {
			if !np.is_readonly() {
				changed = true
			}
			np.set_readonly(true)
		} else if remove_ro {
			if np.is_readonly() {
				changed = true
			}
			np.set_readonly(false)
		}
		if p_n <= 16 {
			s_props[int(pi)] = np
		} else {
			h_props << np
		}
	}
	ix_n := int(rm.indices_len)
	mut s_ix := [4]IndexInfo{}
	mut h_ix := if ix_n > 4 { []IndexInfo{cap: ix_n} } else { empty_view[IndexInfo]() }
	for ii in 0 .. rm.indices_len {
		mut ix := c.store.index_at(rm.indices_start + ii)
		if this_mapper != nil_mapper_id {
			nvt := c.instantiate_type(ix.value_type, this_mapper)
			if nvt != ix.value_type {
				ix.value_type = nvt
				changed = true
			}
		}
		if add_opt && c.strict_null_checks() {
			nvt := c.get_optional_type(ix.value_type, true)
			if nvt != ix.value_type {
				changed = true
			}
			ix.value_type = nvt
		}
		if ix_n <= 4 {
			s_ix[int(ii)] = ix
		} else {
			h_ix << ix
		}
	}
	if !changed && rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0 {
		unsafe {
			if p_n > 16 {
				h_props.free()
			}
			if ix_n > 4 {
				h_ix.free()
			}
		}
		return ty
	}
	p_view := if p_n <= 16 {
		ptr_view(unsafe { &s_props[0] }, p_n)
	} else {
		h_props
	}
	ix_view := if ix_n <= 4 {
		ptr_view(unsafe { &s_ix[0] }, ix_n)
	} else {
		h_ix
	}
	res_mt := c.create_anonymous_object_type(p_view, empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), ix_view, of_anonymous)
	unsafe {
		if p_n > 16 {
			h_props.free()
		}
		if ix_n > 4 {
			h_ix.free()
		}
	}
	return res_mt
}

fn (mut c Checker) evaluate_record_type(keys_ty mem.TypeId, val_ty mem.TypeId) mem.TypeId {
	mut props := []PropertyInfo{}
	mut indices := []IndexInfo{}
	mut has_num := false
	for k in c.get_union_members(keys_ty) {
		kf := c.store.flags(k)
		if (kf & tf_string_literal) != 0 {
			props << new_property_info(mem.AtomId(c.store.get(k).scalar0), val_ty)
		} else if (kf & (tf_string | tf_number | tf_es_symbol)) != 0 {
			if (kf & tf_number) != 0 {
				has_num = true
			}
			indices << IndexInfo{
				key_type:   k
				value_type: val_ty
			}
		}
	}
	rec_flags := if indices.len > 0 && !has_num {
		of_anonymous | of_from_type_node
	} else {
		of_anonymous
	}
	res_rec := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), indices, rec_flags)
	unsafe {
		props.free()
		indices.free()
	}
	return res_rec
}

fn (mut c Checker) evaluate_pick_or_omit_type(obj_ty mem.TypeId, keys_ty mem.TypeId, is_pick bool) mem.TypeId {
	key_members := c.get_union_members(keys_ty)
	mut key_atoms := []mem.AtomId{cap: key_members.len}
	mut has_string_key := false
	mut has_number_key := false
	mut has_symbol_key := false
	for km in key_members {
		kf := c.store.flags(km)
		if (kf & tf_string_literal) != 0 {
			key_atoms << mem.AtomId(c.store.get(km).scalar0)
		} else if (kf & tf_number_literal) != 0 {
			n_int := int(c.store.get(km).f64_val())
			key_atoms << c.intern_atom(n_int.str())
		} else if (kf & tf_string) != 0 {
			has_string_key = true
		} else if (kf & tf_number) != 0 {
			has_number_key = true
		} else if (kf & tf_es_symbol) != 0 {
			has_symbol_key = true
		}
	}
	if is_pick && (c.store.flags(obj_ty) & tf_union) != 0 {
		mut props := []PropertyInfo{cap: key_atoms.len}
		for ka in key_atoms {
			if p := c.get_property_of_type(obj_ty, ka) {
				props << p
			}
		}
		mut indices := []IndexInfo{}
		if has_string_key {
			if st_idx := c.get_index_type_of_type_by_kind(obj_ty, .string) {
				indices << IndexInfo{
					key_type:   c.store.string_type
					value_type: st_idx
				}
			}
		}
		if has_number_key {
			if nm_idx := c.get_index_type_of_type_by_kind(obj_ty, .number) {
				indices << IndexInfo{
					key_type:   c.store.number_type
					value_type: nm_idx
				}
			}
		}
		res_po_u := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](),
			empty_view[mem.SignatureId](), indices, of_anonymous)
		unsafe {
			key_atoms.free()
			props.free()
			indices.free()
		}
		return res_po_u
	}
	rm := c.resolve_structured_type_members(obj_ty)
	mut this_mapper := nil_mapper_id
	if c.store.kind(obj_ty) == .interface {
		if o_this := c.get_this_type_if_present(obj_ty) {
			mut tps_o := [1]mem.TypeId{}
			mut args_o := [1]mem.TypeId{}
			tps_o[0] = o_this
			args_o[0] = obj_ty
			this_mapper = c.store.create_type_mapper(ptr_view(unsafe { &tps_o[0] }, 1),
				ptr_view(unsafe { &args_o[0] }, 1))
		}
	}
	use_key_set := key_atoms.len > 8 && int(rm.props_len) > 8
	mut key_set := if use_key_set {
		mem.new_flat_map_u32(key_atoms.len)
	} else {
		mem.FlatMapU32{}
	}
	if use_key_set {
		for ka in key_atoms {
			key_set.set(u32(ka), 1)
		}
	}
	mut props := []PropertyInfo{cap: if is_pick { key_atoms.len } else { int(rm.props_len) }}
	for pi in 0 .. rm.props_len {
		p := c.store.prop_at(rm.props_start + pi)
		mut in_keys := if use_key_set {
			key_set.contains(u32(p.name_atom))
		} else {
			slice_has_atom_id(key_atoms, p.name_atom)
		}
		if !in_keys && (has_string_key || has_number_key || has_symbol_key) {
			aname := c.atom_text(p.name_atom)
			is_sym_prop := aname.len >= 3
				&& ((aname[0] == `_` && aname.starts_with('__@'))
					|| (aname[0] == `[` && aname.starts_with('[Symbol.')))
			if is_sym_prop {
				if has_symbol_key {
					in_keys = true
				}
			} else if is_pick {
				// Pick<T, string> does not copy named props if T has a string index, only if K matches.
				// Wait: in TS Pick<T, string | "a"> is {[x: string]: T[string]}, no named props when T has string index.
				if has_string_key && !rm.has_string_index {
					in_keys = true
				} else if has_number_key && !rm.has_number_index && is_numeric_prop_atom(aname) {
					in_keys = true
				}
			} else {
				if has_string_key || (has_number_key && is_numeric_prop_atom(aname)) {
					in_keys = true
				}
			}
		}
		if (is_pick && in_keys) || (!is_pick && !in_keys) {
			if this_mapper != nil_mapper_id {
				pt := c.instantiate_type(p.prop_type, this_mapper)
				p_wt := c.store.prop_write_type(p)
				wt := if p_wt == p.prop_type { pt } else { c.instantiate_type(p_wt, this_mapper) }
				props << c.store.with_prop_types(p, pt, wt)
			} else {
				props << p
			}
		}
	}
	mut indices := []IndexInfo{}
	if is_pick {
		if has_string_key {
			if st_idx := c.get_index_type_of_type_by_kind(obj_ty, .string) {
				indices << IndexInfo{
					key_type:   c.store.string_type
					value_type: st_idx
				}
			}
		}
		if has_number_key {
			if nm_idx := c.get_index_type_of_type_by_kind(obj_ty, .number) {
				indices << IndexInfo{
					key_type:   c.store.number_type
					value_type: nm_idx
				}
			}
		}
		if has_symbol_key {
			for ii in 0 .. rm.indices_len {
				ix := c.store.index_at(rm.indices_start + ii)
				if (c.store.flags(ix.key_type) & tf_es_symbol) != 0 {
					indices << ix
				}
			}
		}
	} else {
		for ii in 0 .. rm.indices_len {
			ix := c.store.index_at(rm.indices_start + ii)
			ikf := c.store.flags(ix.key_type)
			if (ikf & tf_string) != 0 && has_string_key {
				continue
			}
			if (ikf & tf_number) != 0 && (has_number_key || has_string_key) {
				continue
			}
			if (ikf & tf_es_symbol) != 0 && has_symbol_key {
				continue
			}
			indices << ix
		}
	}
	res_po := c.create_anonymous_object_type(props, empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
		indices, of_anonymous)
	if use_key_set {
		key_set.free()
	}
	unsafe {
		key_atoms.free()
		props.free()
		indices.free()
	}
	return res_po
}

fn (mut c Checker) evaluate_exclude_type(t mem.TypeId, u mem.TypeId) mem.TypeId {
	members := c.get_union_members(t)
	if members.len <= 16 {
		mut s_kept := [16]mem.TypeId{}
		mut s_len := 0
		for m in members {
			if !c.is_type_assignable_to(m, u) {
				s_kept[s_len] = m
				s_len++
			}
		}
		return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, s_len))
	}
	mut kept := []mem.TypeId{cap: members.len}
	for m in members {
		if !c.is_type_assignable_to(m, u) {
			kept << m
		}
	}
	res_ex := c.get_union_type(kept)
	unsafe {
		kept.free()
	}
	return res_ex
}

fn (mut c Checker) evaluate_extract_type(t mem.TypeId, u mem.TypeId) mem.TypeId {
	members := c.get_union_members(t)
	if members.len <= 16 {
		mut s_kept := [16]mem.TypeId{}
		mut s_len := 0
		for m in members {
			if c.is_type_assignable_to(m, u) {
				s_kept[s_len] = m
				s_len++
			}
		}
		return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, s_len))
	}
	mut kept := []mem.TypeId{cap: members.len}
	for m in members {
		if c.is_type_assignable_to(m, u) {
			kept << m
		}
	}
	res_et := c.get_union_type(kept)
	unsafe {
		kept.free()
	}
	return res_et
}

fn (mut c Checker) remove_undefined_from_type(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if (d.flags & (tf_undefined | tf_void)) != 0 {
		return c.store.never_type
	}
	if (d.flags & tf_union) != 0 {
		if d.scalar1 <= 16 {
			mut s_kept := [16]mem.TypeId{}
			mut s_len := 0
			for i in 0 .. d.scalar1 {
				m := c.store.type_list_at(d.scalar0 + i)
				if (c.store.flags(m) & (tf_undefined | tf_void)) == 0 {
					s_kept[s_len] = m
					s_len++
				}
			}
			if s_len == 0 {
				return c.store.never_type
			}
			return c.get_union_type(ptr_view(unsafe { &s_kept[0] }, s_len))
		}
		mut kept := []mem.TypeId{cap: int(d.scalar1)}
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if (c.store.flags(m) & (tf_undefined | tf_void)) == 0 {
				kept << m
			}
		}
		res_ru := if kept.len == 0 {
			c.store.never_type
		} else {
			c.get_union_type(kept)
		}
		unsafe {
			kept.free()
		}
		return res_ru
	}
	return ty
}

fn (mut c Checker) unwrap_awaited_type(ty mem.TypeId) mem.TypeId {
	mut cur := ty
	for depth := 0; depth < 8; depth++ {
		d := c.store.get(cur)
		if (d.flags & tf_union) != 0 {
			mut parts := []mem.TypeId{cap: int(d.scalar1)}
			for ui in 0 .. d.scalar1 {
				parts << c.unwrap_awaited_type(c.store.type_list_at(d.scalar0 + ui))
			}
			res_aw := c.get_union_type(parts)
			unsafe {
				parts.free()
			}
			return res_aw
		}
		if d.kind == .type_reference && d.type0 != mem.nil_type_id && d.scalar1 > 0 {
			sym := c.env.get_symbol_compact(c.store.get(d.type0).symbol)
			if sym.name_atom == c.promise_atom || sym.name_atom == c.promise_like_atom {
				cur = c.store.type_list_at(d.scalar0)
				continue
			}
		}
		if c.then_atom != mem.empty_atom_id {
			if then_prop := c.get_property_of_type(cur, c.then_atom) {
				sigs := c.get_call_signatures_of_type(then_prop.prop_type)
				if sigs.len > 0 {
					sig0_id := sigs[0]
					sig0 := c.store.get_sig(sig0_id)
					unsafe {
						sigs.free()
					}
					if sig0.params_len > 0 {
						p0_ty := c.get_sig_param_type_raw(sig0_id, 0)
						onful_fn := c.get_non_nullable_type(p0_ty)
						onful_sigs := c.get_call_signatures_of_type(onful_fn)
						if onful_sigs.len > 0 {
							osig0_id := onful_sigs[0]
							osig0 := c.store.get_sig(osig0_id)
							unsafe {
								onful_sigs.free()
							}
							if osig0.params_len > 0 {
								cur = c.get_sig_param_type_raw(osig0_id, 0)
								continue
							}
						} else {
							unsafe {
								onful_sigs.free()
							}
						}
					}
				} else {
					unsafe {
						sigs.free()
					}
				}
			}
		}
		break
	}
	return cur
}

fn (mut c Checker) awaited_constraint_could_be_thenable(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 8 {
		return true
	}
	d := c.store.get(ty)
	f := d.flags
	if (f & (tf_any | tf_unknown | tf_type_parameter | tf_conditional | tf_indexed_access | tf_substitution | tf_intersection | tf_non_primitive)) != 0 {
		if d.kind == .type_parameter {
			con := c.get_constraint_of_type_parameter(ty)
			if con == mem.nil_type_id {
				return true
			}
			return c.awaited_constraint_could_be_thenable(con, depth + 1)
		}
		return true
	}
	if (f & tf_union) != 0 {
		for i in 0 .. d.scalar1 {
			if c.awaited_constraint_could_be_thenable(c.store.type_list_at(d.scalar0 + i),
				depth + 1) {
				return true
			}
		}
		return false
	}
	if (f & (tf_string_like | tf_number_like | tf_boolean_like | tf_big_int_like | tf_es_symbol | tf_unique_es_symbol | tf_void | tf_undefined | tf_null | tf_never)) != 0 {
		return false
	}
	if d.kind == .type_reference && d.type0 != mem.nil_type_id {
		sym := c.env.get_symbol_compact(c.store.get(d.type0).symbol)
		if sym.name_atom == c.promise_atom || sym.name_atom == c.promise_like_atom {
			return true
		}
	}
	if c.then_atom != mem.empty_atom_id && c.get_property_of_type(ty, c.then_atom) != none {
		return true
	}
	if (f & tf_object) != 0 {
		rm := c.resolve_structured_type_members(ty)
		if rm.props_len == 0 && rm.indices_len == 0 && rm.call_sigs_len == 0
			&& rm.ctor_sigs_len == 0 {
			return true
		}
	}
	return false
}

fn (mut c Checker) wrap_for_await_awaited_type(ty mem.TypeId) mem.TypeId {
	if ty == mem.nil_type_id {
		return ty
	}
	d := c.store.get(ty)
	if (d.flags & tf_union) != 0 {
		members := c.get_union_members(ty)
		mut parts := []mem.TypeId{cap: members.len}
		mut changed := false
		for m in members {
			wm := c.wrap_for_await_awaited_type(m)
			if wm != m {
				changed = true
			}
			parts << wm
		}
		res_w := if changed { c.get_union_type(parts) } else { ty }
		unsafe {
			parts.free()
		}
		return res_w
	}
	if d.kind == .type_parameter {
		con := c.get_constraint_of_type_parameter(ty)
		if con != mem.nil_type_id && !c.awaited_constraint_could_be_thenable(con, 0) {
			return ty
		}
		aw_gid := c.env.lookup_global('Awaited')
		if aw_gid != nil_global_symbol_id {
			return c.store.create_type_reference(c.get_or_alloc_alias_target(aw_gid),
				[ty])
		}
	}
	return ty
}

fn (mut c Checker) get_builtin_declared_type(name string) mem.TypeId {
	if name == 'PropertyKey' {
		return c.get_union_type([c.store.string_type, c.store.number_type, c.store.es_symbol_type])
	}
	gid := c.env.lookup_global(name)
	alias_bit := if gid != nil_global_symbol_id
		&& (c.env.symbol_flags(gid) & binder.sym_type_alias) != 0 {
		u8(1)
	} else {
		u8(0)
	}
	return c.store.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_interface
		kind:         .interface
		symbol:       gid
		extra_u8:     alias_bit
	})
}

fn (mut c Checker) get_builtin_value_type(name string) mem.TypeId {
	match name {
		'undefined' {
			return c.store.undefined_type
		}
		'NaN', 'Infinity' {
			return c.store.number_type
		}
		'console' {
			log_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('data'), c.store.any_type,
				false, true)], c.store.void_type)
			fn_ty := c.create_function_type_from_sig(log_sig)
			return c.create_anonymous_object_type([
				new_property_info(c.intern_atom('log'), fn_ty),
				new_property_info(c.intern_atom('error'), fn_ty),
				new_property_info(c.intern_atom('warn'), fn_ty),
				new_property_info(c.intern_atom('info'), fn_ty),
				new_property_info(c.intern_atom('debug'), fn_ty),
			], []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{}, of_anonymous)
		}
		'Array' {
			// Array constructor + Array.isArray
			is_arr_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('arg'), c.store.any_type,
				false, false)], c.store.boolean_type)
			return c.create_anonymous_object_type([
				new_property_info(c.intern_atom('isArray'), c.create_function_type_from_sig(is_arr_sig)),
			], []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{}, of_anonymous)
		}
		'Promise' {
			res_sig := c.alloc_simple_sig([new_signature_param(c.intern_atom('val'), c.store.any_type,
				true, false)], c.store.any_type)
			return c.create_anonymous_object_type([
				new_property_info(c.intern_atom('resolve'), c.create_function_type_from_sig(res_sig)),
				new_property_info(c.intern_atom('reject'), c.create_function_type_from_sig(res_sig)),
				new_property_info(c.intern_atom('all'), c.create_function_type_from_sig(res_sig)),
			], []mem.SignatureId{}, []mem.SignatureId{}, []IndexInfo{}, of_anonymous)
		}
		'Math', 'JSON', 'Object' {
			return c.store.any_type
		}
		'parseInt', 'parseFloat' {
			s := c.alloc_simple_sig([new_signature_param(c.intern_atom('s'), c.store.string_type,
				false, false)], c.store.number_type)
			return c.create_function_type_from_sig(s)
		}
		'isNaN', 'isFinite' {
			s := c.alloc_simple_sig([new_signature_param(c.intern_atom('n'), c.store.number_type,
				false, false)], c.store.boolean_type)
			return c.create_function_type_from_sig(s)
		}
		else {
			return c.store.any_type
		}
	}
}

fn (c &Checker) type_contains_void(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & tf_void) != 0 {
		return true
	}
	if (d.flags & tf_union) != 0 {
		for i in 0 .. d.scalar1 {
			if (c.store.flags(c.store.type_list_at(d.scalar0 + i)) & tf_void) != 0 {
				return true
			}
		}
	}
	return false
}

fn (c &Checker) compute_min_arg_count_ptr(params &SignatureParam, count int) u16 {
	mut eff_len := count
	for eff_len > 0 {
		p := unsafe { params[eff_len - 1] }
		if p.is_optional || p.has_init || p.is_rest || c.type_contains_void(p.param_type) {
			eff_len--
		} else {
			break
		}
	}
	mut min_args := u16(0)
	for i in 0 .. eff_len {
		p := unsafe { params[i] }
		if !p.is_optional && !p.has_init && !p.is_rest {
			min_args++
		}
	}
	return min_args
}

fn (c &Checker) compute_min_arg_count(params []SignatureParam) u16 {
	if params.len == 0 {
		return 0
	}
	return c.compute_min_arg_count_ptr(&params[0], params.len)
}

fn (mut c Checker) alloc_simple_sig(params []SignatureParam, ret mem.TypeId) mem.SignatureId {
	ps, pl := c.store.sig_params.alloc_slice(params)
	min_args := c.compute_min_arg_count(params)
	return c.store.alloc_signature(SignatureData{
		kind:              .call
		min_arg_count:     min_args
		params_start:      ps
		params_len:        pl
		resolved_ret_type: ret
	})
}

fn (mut c Checker) alloc_simple_sig_raw(ptr &SignatureParam, len int, ret mem.TypeId) mem.SignatureId {
	ps, pl := c.store.sig_params.alloc_slice_raw(ptr, len)
	min_args := if len > 0 { c.compute_min_arg_count_ptr(ptr, len) } else { u16(0) }
	return c.store.alloc_signature(SignatureData{
		kind:              .call
		min_arg_count:     min_args
		params_start:      ps
		params_len:        pl
		resolved_ret_type: ret
	})
}

// ============================================================================
// Type Utilities & Formatting
// ============================================================================

@[inline]
fn (c &Checker) get_union_members(ty mem.TypeId) []mem.TypeId {
	d := c.store.get(ty)
	if (d.flags & (tf_union | tf_intersection)) != 0 {
		return c.store.type_list_slice(d.scalar0, d.scalar1)
	}
	return [ty]
}

fn (mut c Checker) resolve_type_query_property(qname mem.NodeId) ?mem.TypeId {
	left := c.sf.tree.get_node_field_row(qname, &ast.slot_left)
	right := c.sf.tree.get_node_field_row(qname, &ast.slot_right)
	rname := c.sf.tree.identifier_text(right)
	if rname == '' {
		return none
	}
	mut base_ty := mem.nil_type_id
	ls := c.get_resolved_symbol(left)
	if ls != nil_global_symbol_id {
		base_ty = c.get_type_of_symbol(ls)
	} else if c.sf.kind(left) == .qualified_name {
		base_ty = c.resolve_type_query_property(left) or { return none }
	} else {
		return none
	}
	if prop := c.get_property_of_type(base_ty, c.intern_atom(rname)) {
		return prop.prop_type
	}
	return none
}

fn (mut c Checker) object_could_contain_type_vars(ty mem.TypeId) bool {
	bits := c.store.get_tp_var_bits(ty)
	if (bits & 4) != 0 {
		return (bits & 8) != 0
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		|| (d.kind == .interface && (d.object_flags & of_anonymous) == 0
			&& c.interface_is_top_level(d.symbol))
		|| (d.kind == .object && d.symbol != nil_global_symbol_id
			&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0) {
		c.store.set_tp_var_bits(ty, 5)
		return false
	}
	if cached := c.object_has_tp_cache.get(u64(ty)) {
		return cached == 2
	}
	c.tp_seen_scratch.clear()
	res := c.type_has_any_vars_worker(ty, 0)
	v := u8(if res { 2 } else { 1 })
	can_cache_lazy := !res && d.kind == .object && (d.object_flags & of_instantiated) != 0
		&& d.type0 != mem.nil_type_id && d.scalar0 != 0 && c.store.get_members(d.type0) != none
	if res || (d.kind != .interface && d.kind != .object) || c.store.get_members(ty) != none
		|| (d.object_flags & of_single_signature_type) != 0 || can_cache_lazy {
		c.object_has_tp_cache.set(u64(ty), v)
		c.store.set_tp_var_bits(ty, if res { u8(12) } else { u8(4) })
	}
	return res
}

fn (mut c Checker) type_has_any_vars_worker(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 10 {
		return false
	}
	tv_bits := c.store.get_tp_var_bits(ty)
	if (tv_bits & 4) != 0 {
		return (tv_bits & 8) != 0
	}
	d := c.store.get(ty)
	if (d.flags & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution | tf_index | tf_template_literal | tf_string_mapping)) != 0 {
		return true
	}
	if d.kind == .mapped {
		return true
	}
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if c.tp_seen_scratch.contains(u64(ty)) {
		return false
	}
	c.tp_seen_scratch.set(u64(ty), 1)
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference {
		for i in 0 .. d.scalar1 {
			if c.type_has_any_vars_worker(c.store.type_list_at(d.scalar0 + i), depth + 1) {
				return true
			}
		}
		return false
	}
	if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if c.type_has_any_vars_worker(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				depth + 1) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_object) != 0 {
		if (d.object_flags & of_anonymous) == 0 && d.kind == .interface
			&& c.interface_is_top_level(d.symbol) {
			return false
		}
		if d.kind == .object && d.symbol != nil_global_symbol_id
			&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
			return false
		}
		if d.kind == .object && (d.object_flags & of_instantiated) != 0
			&& d.type0 != mem.nil_type_id && d.scalar0 != 0
			&& c.store.get_members(ty) == none {
			if base_rm := c.store.get_members(d.type0) {
				m1 := MapperId(d.scalar0)
				m2 := MapperId(d.scalar1)
				no_b := empty_view[mem.TypeId]()
				for i in 0 .. base_rm.props_len {
					if c.type_has_free_vars_with_mapper(c.store.prop_at(base_rm.props_start + i).prop_type,
						m1, m2, no_b, depth + 1) {
						return true
					}
				}
				for i in 0 .. base_rm.call_sigs_len {
					if c.sig_has_free_vars_with_mapper(c.store.sig_list_at(base_rm.call_sigs_start + i),
						m1, m2, no_b, depth) {
						return true
					}
				}
				for i in 0 .. base_rm.ctor_sigs_len {
					if c.sig_has_free_vars_with_mapper(c.store.sig_list_at(base_rm.ctor_sigs_start + i),
						m1, m2, no_b, depth) {
						return true
					}
				}
				for i in 0 .. base_rm.indices_len {
					if c.type_has_free_vars_with_mapper(c.store.index_at(base_rm.indices_start + i).value_type,
						m1, m2, no_b, depth + 1) {
						return true
					}
				}
				return false
			}
		}
		if (d.object_flags & of_single_signature_type) != 0 {
			csid := mem.SignatureId(d.scalar0)
			if csid != mem.nil_signature_id {
				sig := c.store.get_sig(csid)
				if sig.is_no_free_tv() && sig.type_params_len == 0 {
					return false
				}
				sthis := c.get_sig_this_type(csid)
				if sthis != mem.nil_type_id && c.type_has_any_vars_worker(sthis, depth + 1) {
					return true
				}
				for ti in 0 .. sig.type_params_len {
					if c.type_has_any_vars_worker(c.store.type_list_at(sig.type_params_start + ti),
						depth + 1) {
						return true
					}
				}
				for pi in 0 .. sig.params_len {
					if c.type_has_any_vars_worker(c.get_sig_param_type_raw(csid, pi),
						depth + 1) {
						return true
					}
				}
				sret := c.get_sig_ret_type(csid)
				if c.type_has_any_vars_worker(sret, depth + 1) {
					return true
				}
				if sig.has_type_predicate() {
					spred := c.get_sig_predicate(csid)
					if spred.target_type != mem.nil_type_id
						&& c.type_has_any_vars_worker(spred.target_type, depth + 1) {
						return true
					}
				}
			}
			return false
		}
		rm := c.resolve_structured_type_members(ty)
		for i in 0 .. rm.props_len {
			if c.type_has_any_vars_worker(c.store.prop_at(rm.props_start + i).prop_type,
				depth + 1) {
				return true
			}
		}
		for i in 0 .. rm.call_sigs_len {
			csid := c.store.sig_list_at(rm.call_sigs_start + i)
			sig := c.store.get_sig(csid)
			sthis := c.get_sig_this_type(csid)
			if sthis != mem.nil_type_id && c.type_has_any_vars_worker(sthis, depth + 1) {
				return true
			}
			for pi in 0 .. sig.params_len {
				if c.type_has_any_vars_worker(c.get_sig_param_type_raw(csid, pi), depth + 1) {
					return true
				}
			}
			sret := c.get_sig_ret_type(csid)
			if c.type_has_any_vars_worker(sret, depth + 1) {
				return true
			}
			if sig.has_type_predicate() {
				spred := c.get_sig_predicate(csid)
				if spred.target_type != mem.nil_type_id
					&& c.type_has_any_vars_worker(spred.target_type, depth + 1) {
					return true
				}
			}
		}
		for i in 0 .. rm.ctor_sigs_len {
			csid := c.store.sig_list_at(rm.ctor_sigs_start + i)
			sig := c.store.get_sig(csid)
			sthis := c.get_sig_this_type(csid)
			if sthis != mem.nil_type_id && c.type_has_any_vars_worker(sthis, depth + 1) {
				return true
			}
			for pi in 0 .. sig.params_len {
				if c.type_has_any_vars_worker(c.get_sig_param_type_raw(csid, pi), depth + 1) {
					return true
				}
			}
			sret := c.get_sig_ret_type(csid)
			if c.type_has_any_vars_worker(sret, depth + 1) {
				return true
			}
			if sig.has_type_predicate() {
				spred := c.get_sig_predicate(csid)
				if spred.target_type != mem.nil_type_id
					&& c.type_has_any_vars_worker(spred.target_type, depth + 1) {
					return true
				}
			}
		}
		for i in 0 .. rm.indices_len {
			if c.type_has_any_vars_worker(c.store.index_at(rm.indices_start + i).value_type,
				depth + 1) {
				return true
			}
		}
	}
	return false
}

@[inline]
fn (c &Checker) interface_is_top_level(sym_id GlobalSymbolId) bool {
	if sym_id == nil_global_symbol_id {
		return true
	}
	sym := c.env.get_symbol_compact(sym_id)
	if sym.is_builtin || sym.parent == nil_global_symbol_id || sym.parent == sym_id {
		return true
	}
	return (c.env.symbol_flags(sym.parent) & (binder.sym_value_module | binder.sym_namespace_module)) != 0
}

fn (mut c Checker) object_could_contain_free_type_vars(ty mem.TypeId) bool {
	bits := c.store.get_tp_var_bits(ty)
	if (bits & 1) != 0 {
		return (bits & 2) != 0
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0
		|| (d.kind == .interface && (d.object_flags & of_anonymous) == 0
			&& c.interface_is_top_level(d.symbol)) {
		c.store.set_tp_var_bits(ty, 5)
		return false
	}
	if cached := c.object_free_tp_cache.get(u64(ty)) {
		return cached == 2
	}
	if (d.kind != .type_reference
		|| (d.type0 != mem.nil_type_id && (c.store.get(d.type0).object_flags & of_alias_target) == 0))
		&& !isnil(unsafe { c.worker_ring() }) {
		tm, exact := c.compute_type_tp_mask(ty, 0)
		if exact && tm == 0 {
			can_set := (d.kind != .interface && d.kind != .object) || c.store.get_members(ty) != none
				|| (d.object_flags & of_single_signature_type) != 0
				|| (d.kind == .object && (d.object_flags & of_instantiated) != 0
					&& d.type0 != mem.nil_type_id && d.scalar0 != 0
					&& c.store.get_members(d.type0) != none)
			if can_set {
				c.object_free_tp_cache.set(u64(ty), 1)
				c.store.set_tp_var_bits(ty, 1)
			}
			return false
		}
	}
	if c.in_free_vars_check {
		return true
	}
	c.in_free_vars_check = true
	c.tp_seen_scratch.clear()
	res := c.type_has_free_vars_worker(ty, empty_view[mem.TypeId](), 0)
	c.in_free_vars_check = false
	v := u8(if res { 2 } else { 1 })
	can_cache_lazy := !res && d.kind == .object && (d.object_flags & of_instantiated) != 0
		&& d.type0 != mem.nil_type_id && d.scalar0 != 0 && c.store.get_members(d.type0) != none
	if res || (d.kind != .interface && d.kind != .object) || c.store.get_members(ty) != none
		|| (d.object_flags & of_single_signature_type) != 0 || can_cache_lazy {
		c.object_free_tp_cache.set(u64(ty), v)
		mut bits_out := if res { u8(3) } else { u8(1) }
		if !res && d.kind == .type_reference {
			mut all_no_any := true
			for ai in 0 .. d.scalar1 {
				if (c.store.known_tp_var_mask(c.store.type_list_at(d.scalar0 + ai)) & 4) == 0 {
					all_no_any = false
					break
				}
			}
			if all_no_any {
				bits_out = 5
			}
		}
		c.store.set_tp_var_bits(ty, bits_out)
	}
	return res
}

fn (mut c Checker) type_has_free_vars_worker(ty mem.TypeId, bound_tps []mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id {
		return false
	}
	if depth > 16 {
		return true
	}
	tv_bits := c.store.get_tp_var_bits(ty)
	if (tv_bits & 1) != 0 {
		if (tv_bits & 2) == 0 {
			return false
		}
		if bound_tps.len == 0 {
			return true
		}
	}
	d := c.store.get(ty)
	if d.kind == .type_parameter {
		for bt in bound_tps {
			if bt == ty {
				return false
			}
		}
		return true
	}
	if (d.flags & (tf_indexed_access | tf_conditional | tf_substitution | tf_index | tf_template_literal | tf_string_mapping)) != 0 {
		return true
	}
	if d.kind == .mapped {
		return true
	}
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if bound_tps.len == 0 {
		if c.tp_seen_scratch.contains(u64(ty)) {
			return false
		}
		c.tp_seen_scratch.set(u64(ty), 1)
	}
	if d.kind == .type_reference {
		if d.type0 != mem.nil_type_id {
			t0d := c.store.get(d.type0)
			if t0d.symbol != nil_global_symbol_id {
				sym := c.env.get_symbol_compact(t0d.symbol)
				if !sym.is_builtin {
					psym := sym.parent
					if psym != nil_global_symbol_id && psym != t0d.symbol
						&& (c.env.symbol_flags(psym) & (binder.sym_value_module | binder.sym_namespace_module)) == 0 {
						return true
					}
				}
			} else if (t0d.object_flags & of_alias_target) != 0 {
				return true
			}
		}
		ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
		if !isnil(ptr) {
			for i in 0 .. int(d.scalar1) {
				if c.type_has_free_vars_worker(unsafe { ptr[i] }, bound_tps, depth + 1) {
					return true
				}
			}
		} else {
			for i in 0 .. d.scalar1 {
				if c.type_has_free_vars_worker(c.store.type_list_at(d.scalar0 + i),
					bound_tps, depth + 1) {
					return true
				}
			}
		}
		return false
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 {
		ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
		if !isnil(ptr) {
			for i in 0 .. int(d.scalar1) {
				if c.type_has_free_vars_worker(unsafe { ptr[i] }, bound_tps, depth + 1) {
					return true
				}
			}
		} else {
			for i in 0 .. d.scalar1 {
				if c.type_has_free_vars_worker(c.store.type_list_at(d.scalar0 + i),
					bound_tps, depth + 1) {
					return true
				}
			}
		}
		return false
	}
	if d.kind == .tuple {
		t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
		if !isnil(t_ptr) {
			for i in 0 .. int(d.scalar1) {
				if c.type_has_free_vars_worker(unsafe { t_ptr[i].element_type }, bound_tps,
					depth + 1) {
					return true
				}
			}
		} else {
			for i in 0 .. d.scalar1 {
				if c.type_has_free_vars_worker(c.store.tuple_elem_at(d.scalar0 + i).element_type,
					bound_tps, depth + 1) {
					return true
				}
			}
		}
		return false
	}
	if (d.flags & tf_object) != 0 {
		if (d.object_flags & of_anonymous) == 0 && d.kind == .interface
			&& c.interface_is_top_level(d.symbol) {
			return false
		}
		if d.kind == .object && d.symbol != nil_global_symbol_id
			&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
			return false
		}
		if d.kind == .object && (d.object_flags & of_instantiated) != 0
			&& d.type0 != mem.nil_type_id && d.scalar0 != 0
			&& c.store.get_members(ty) == none {
			if base_rm := c.store.get_members(d.type0) {
				m1 := MapperId(d.scalar0)
				m2 := MapperId(d.scalar1)
				for i in 0 .. base_rm.props_len {
					if c.type_has_free_vars_with_mapper(c.store.prop_at(base_rm.props_start + i).prop_type,
						m1, m2, bound_tps, depth + 1) {
						return true
					}
				}
				for i in 0 .. base_rm.call_sigs_len {
					if c.sig_has_free_vars_with_mapper(c.store.sig_list_at(base_rm.call_sigs_start + i),
						m1, m2, bound_tps, depth) {
						return true
					}
				}
				for i in 0 .. base_rm.ctor_sigs_len {
					if c.sig_has_free_vars_with_mapper(c.store.sig_list_at(base_rm.ctor_sigs_start + i),
						m1, m2, bound_tps, depth) {
						return true
					}
				}
				for i in 0 .. base_rm.indices_len {
					if c.type_has_free_vars_with_mapper(c.store.index_at(base_rm.indices_start + i).value_type,
						m1, m2, bound_tps, depth + 1) {
						return true
					}
				}
				return false
			}
		}
		if (d.object_flags & of_single_signature_type) != 0 {
			csid := mem.SignatureId(d.scalar0)
			if csid == mem.nil_signature_id || c.store.get_sig(csid).is_no_free_tv() {
				return false
			}
			return c.sig_has_free_vars(csid, bound_tps, depth)
		}
		rm := c.store.get_members(ty) or { c.resolve_structured_type_members(ty) }
		for i in 0 .. rm.props_len {
			if c.type_has_free_vars_worker(c.store.prop_at(rm.props_start + i).prop_type,
				bound_tps, depth + 1) {
				return true
			}
		}
		for i in 0 .. rm.call_sigs_len {
			if c.sig_has_free_vars(c.store.sig_list_at(rm.call_sigs_start + i), bound_tps,
				depth) {
				return true
			}
		}
		for i in 0 .. rm.ctor_sigs_len {
			if c.sig_has_free_vars(c.store.sig_list_at(rm.ctor_sigs_start + i), bound_tps,
				depth) {
				return true
			}
		}
		for i in 0 .. rm.indices_len {
			if c.type_has_free_vars_worker(c.store.index_at(rm.indices_start + i).value_type,
				bound_tps, depth + 1) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) sig_has_free_vars(sid mem.SignatureId, bound_tps []mem.TypeId, depth int) bool {
	sig := c.store.get_sig(sid)
	if sig.type_params_len > 0 {
		for ti in 0 .. sig.type_params_len {
			tp := c.store.type_list_at(sig.type_params_start + ti)
			tpd := c.store.get(tp)
			if tpd.type0 != mem.nil_type_id
				&& c.type_has_free_vars_worker(tpd.type0, bound_tps, depth + 1) {
				return true
			}
			if tpd.type1 != mem.nil_type_id
				&& c.type_has_free_vars_worker(tpd.type1, bound_tps, depth + 1) {
				return true
			}
		}
		total_b := bound_tps.len + int(sig.type_params_len)
		mut stack_b := [16]mem.TypeId{}
		mut heap_b := if total_b > 16 {
			[]mem.TypeId{cap: total_b}
		} else {
			empty_view[mem.TypeId]()
		}
		mut bn := 0
		if total_b <= 16 {
			for bt in bound_tps {
				stack_b[bn] = bt
				bn++
			}
			for ti in 0 .. sig.type_params_len {
				stack_b[bn] = c.store.type_list_at(sig.type_params_start + ti)
				bn++
			}
		} else {
			for bt in bound_tps {
				heap_b << bt
			}
			for ti in 0 .. sig.type_params_len {
				heap_b << c.store.type_list_at(sig.type_params_start + ti)
			}
		}
		next_b := if total_b <= 16 {
			ptr_view(unsafe { &stack_b[0] }, bn)
		} else {
			heap_b
		}
		mut found_fv := false
		sthis := c.get_sig_this_type(sid)
		if sthis != mem.nil_type_id && c.type_has_free_vars_worker(sthis, next_b, depth + 1) {
			found_fv = true
		}
		if !found_fv {
			for pi in 0 .. sig.params_len {
				if c.type_has_free_vars_worker(c.get_sig_param_type_raw(sid, pi), next_b,
					depth + 1) {
					found_fv = true
					break
				}
			}
		}
		if !found_fv && sig.has_type_predicate() {
			spred := c.get_sig_predicate(sid)
			if spred.target_type != mem.nil_type_id
				&& c.type_has_free_vars_worker(spred.target_type, next_b, depth + 1) {
				found_fv = true
			}
		}
		if !found_fv {
			sret := c.get_sig_ret_type(sid)
			found_fv = c.type_has_free_vars_worker(sret, next_b, depth + 1)
		}
		if total_b > 16 {
			unsafe {
				heap_b.free()
			}
		}
		return found_fv
	}
	sthis := c.get_sig_this_type(sid)
	if sthis != mem.nil_type_id && c.type_has_free_vars_worker(sthis, bound_tps, depth + 1) {
		return true
	}
	for pi in 0 .. sig.params_len {
		if c.type_has_free_vars_worker(c.get_sig_param_type_raw(sid, pi), bound_tps,
			depth + 1) {
			return true
		}
	}
	if sig.has_type_predicate() {
		spred := c.get_sig_predicate(sid)
		if spred.target_type != mem.nil_type_id
			&& c.type_has_free_vars_worker(spred.target_type, bound_tps, depth + 1) {
			return true
		}
	}
	sret := c.get_sig_ret_type(sid)
	return c.type_has_free_vars_worker(sret, bound_tps, depth + 1)
}

fn (mut c Checker) type_has_free_vars_with_mapper(ty mem.TypeId, m1 MapperId, m2 MapperId, bound_tps []mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 10 {
		return false
	}
	tv_bits := c.store.get_tp_var_bits(ty)
	if (tv_bits & 1) != 0 && (tv_bits & 2) == 0 {
		return false
	}
	d := c.store.get(ty)
	if d.kind == .type_parameter {
		if m1 != nil_mapper_id {
			t1 := c.store.map_type_param(m1, ty)
			if t1 != ty {
				return c.type_has_free_vars_with_mapper(t1, m2, nil_mapper_id, bound_tps,
					depth + 1)
			}
		}
		if m2 != nil_mapper_id {
			t2 := c.store.map_type_param(m2, ty)
			if t2 != ty {
				return c.type_has_free_vars_with_mapper(t2, nil_mapper_id, nil_mapper_id,
					bound_tps, depth + 1)
			}
		}
		for bt in bound_tps {
			if bt == ty {
				return false
			}
		}
		return true
	}
	if (d.flags & (tf_indexed_access | tf_conditional | tf_substitution | tf_index | tf_template_literal | tf_string_mapping)) != 0 {
		return true
	}
	if d.kind == .mapped {
		return true
	}
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if d.kind == .type_reference {
		if d.type0 != mem.nil_type_id {
			t0d := c.store.get(d.type0)
			if t0d.symbol != nil_global_symbol_id {
				sym := c.env.get_symbol_compact(t0d.symbol)
				if !sym.is_builtin {
					psym := sym.parent
					if psym != nil_global_symbol_id && psym != t0d.symbol
						&& (c.env.symbol_flags(psym) & (binder.sym_value_module | binder.sym_namespace_module)) == 0 {
						return true
					}
				}
			} else if (t0d.object_flags & of_alias_target) != 0 {
				return true
			}
		}
		for i in 0 .. d.scalar1 {
			if c.type_has_free_vars_with_mapper(c.store.type_list_at(d.scalar0 + i),
				m1, m2, bound_tps, depth + 1) {
				return true
			}
		}
		return false
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 {
		for i in 0 .. d.scalar1 {
			if c.type_has_free_vars_with_mapper(c.store.type_list_at(d.scalar0 + i),
				m1, m2, bound_tps, depth + 1) {
				return true
			}
		}
		return false
	}
	if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if c.type_has_free_vars_with_mapper(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				m1, m2, bound_tps, depth + 1) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_object) != 0 {
		if (d.object_flags & of_anonymous) == 0 && d.kind == .interface
			&& c.interface_is_top_level(d.symbol) {
			return false
		}
		if d.kind == .object && d.symbol != nil_global_symbol_id
			&& (c.env.symbol_flags(d.symbol) & (binder.sym_class | binder.sym_enum | binder.sym_value_module)) != 0 {
			return false
		}
		if (d.object_flags & of_single_signature_type) != 0 {
			csid := mem.SignatureId(d.scalar0)
			if csid == mem.nil_signature_id || c.store.get_sig(csid).is_no_free_tv() {
				return false
			}
			return c.sig_has_free_vars_with_mapper(csid, m1, m2, bound_tps, depth)
		}
		if sub_rm := c.store.get_members(ty) {
			for i in 0 .. sub_rm.props_len {
				if c.type_has_free_vars_with_mapper(c.store.prop_at(sub_rm.props_start + i).prop_type,
					m1, m2, bound_tps, depth + 1) {
					return true
				}
			}
			for i in 0 .. sub_rm.call_sigs_len {
				if c.sig_has_free_vars_with_mapper(c.store.sig_list_at(sub_rm.call_sigs_start + i),
					m1, m2, bound_tps, depth) {
					return true
				}
			}
			for i in 0 .. sub_rm.ctor_sigs_len {
				if c.sig_has_free_vars_with_mapper(c.store.sig_list_at(sub_rm.ctor_sigs_start + i),
					m1, m2, bound_tps, depth) {
					return true
				}
			}
			for i in 0 .. sub_rm.indices_len {
				if c.type_has_free_vars_with_mapper(c.store.index_at(sub_rm.indices_start + i).value_type,
					m1, m2, bound_tps, depth + 1) {
					return true
				}
			}
			return false
		}
		return true
	}
	return false
}

fn (mut c Checker) sig_has_free_vars_with_mapper(sid mem.SignatureId, m1 MapperId, m2 MapperId, bound_tps []mem.TypeId, depth int) bool {
	if depth > 10 {
		return false
	}
	sig := c.store.get_sig(sid)
	if sig.type_params_len > 0 {
		for ti in 0 .. sig.type_params_len {
			tp := c.store.type_list_at(sig.type_params_start + ti)
			tpd := c.store.get(tp)
			if tpd.type0 != mem.nil_type_id
				&& c.type_has_free_vars_with_mapper(tpd.type0, m1, m2, bound_tps, depth + 1) {
				return true
			}
			if tpd.type1 != mem.nil_type_id
				&& c.type_has_free_vars_with_mapper(tpd.type1, m1, m2, bound_tps, depth + 1) {
				return true
			}
		}
		total_b := bound_tps.len + int(sig.type_params_len)
		mut stack_b := [16]mem.TypeId{}
		mut heap_b := if total_b > 16 {
			[]mem.TypeId{cap: total_b}
		} else {
			empty_view[mem.TypeId]()
		}
		mut bn := 0
		if total_b <= 16 {
			for bt in bound_tps {
				stack_b[bn] = bt
				bn++
			}
			for ti in 0 .. sig.type_params_len {
				stack_b[bn] = c.store.type_list_at(sig.type_params_start + ti)
				bn++
			}
		} else {
			for bt in bound_tps {
				heap_b << bt
			}
			for ti in 0 .. sig.type_params_len {
				heap_b << c.store.type_list_at(sig.type_params_start + ti)
			}
		}
		next_b := if total_b <= 16 {
			ptr_view(unsafe { &stack_b[0] }, bn)
		} else {
			heap_b
		}
		mut found_fv := false
		sthis := c.get_sig_this_type(sid)
		if sthis != mem.nil_type_id
			&& c.type_has_free_vars_with_mapper(sthis, m1, m2, next_b, depth + 1) {
			found_fv = true
		}
		if !found_fv {
			for pi in 0 .. sig.params_len {
				if c.type_has_free_vars_with_mapper(c.get_sig_param_type_raw(sid, pi), m1,
					m2, next_b, depth + 1) {
					found_fv = true
					break
				}
			}
		}
		if !found_fv && sig.has_type_predicate() {
			spred := c.get_sig_predicate(sid)
			if spred.target_type != mem.nil_type_id
				&& c.type_has_free_vars_with_mapper(spred.target_type, m1, m2, next_b,
					depth + 1) {
				found_fv = true
			}
		}
		if !found_fv {
			sret := c.get_sig_ret_type(sid)
			found_fv = c.type_has_free_vars_with_mapper(sret, m1, m2, next_b, depth + 1)
		}
		if total_b > 16 {
			unsafe {
				heap_b.free()
			}
		}
		return found_fv
	}
	sthis := c.get_sig_this_type(sid)
	if sthis != mem.nil_type_id
		&& c.type_has_free_vars_with_mapper(sthis, m1, m2, bound_tps, depth + 1) {
		return true
	}
	for pi in 0 .. sig.params_len {
		if c.type_has_free_vars_with_mapper(c.get_sig_param_type_raw(sid, pi), m1, m2,
			bound_tps, depth + 1) {
			return true
		}
	}
	if sig.has_type_predicate() {
		spred := c.get_sig_predicate(sid)
		if spred.target_type != mem.nil_type_id
			&& c.type_has_free_vars_with_mapper(spred.target_type, m1, m2, bound_tps,
				depth + 1) {
			return true
		}
	}
	sret := c.get_sig_ret_type(sid)
	return c.type_has_free_vars_with_mapper(sret, m1, m2, bound_tps, depth + 1)
}

fn (mut c Checker) type_contains_type_parameter(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	d0 := c.store.get(ty)
	if (d0.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if cached := c.has_tp_cache.get(u64(u32(ty))) {
		return cached != 0
	}
	mut hit_cap := false
	return c.type_contains_type_parameter_depth(ty, 0, mut hit_cap)
}

fn (mut c Checker) create_sig_tp_fallback_mapper(sig &SignatureData) MapperId {
	n := int(sig.type_params_len)
	if n <= 0 {
		return nil_mapper_id
	}
	tps := c.store.type_list_slice(sig.type_params_start, sig.type_params_len)
	if n <= 8 {
		mut vals := [8]mem.TypeId{}
		for i in 0 .. n {
			con := c.get_constraint_of_type_parameter(tps[i])
			vals[i] = if con != mem.nil_type_id && !c.type_contains_type_parameter(con) {
				con
			} else {
				c.store.unknown_type
			}
		}
		return c.store.create_type_mapper(tps, ptr_view(unsafe { &vals[0] }, n))
	}
	mut hvals := []mem.TypeId{cap: n}
	for i in 0 .. n {
		con := c.get_constraint_of_type_parameter(tps[i])
		hvals << if con != mem.nil_type_id && !c.type_contains_type_parameter(con) {
			con
		} else {
			c.store.unknown_type
		}
	}
	m := c.store.create_type_mapper(tps, hvals)
	unsafe {
		hvals.free()
	}
	return m
}

fn (mut c Checker) type_contains_type_parameter_depth(ty mem.TypeId, depth int, mut hit_cap &bool) bool {
	if ty == mem.nil_type_id {
		return false
	}
	if depth > 16 {
		unsafe {
			*hit_cap = true
		}
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if depth > 0 {
		if cached := c.has_tp_cache.get(u64(u32(ty))) {
			return cached != 0
		}
	}
	if (d.flags & (tf_type_parameter | tf_indexed_access | tf_conditional | tf_substitution | tf_index)) != 0 {
		c.has_tp_cache.set(u64(u32(ty)), u8(1))
		return true
	}
	mut local_hit_cap := false
	mut res := false
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference {
		for i in 0 .. d.scalar1 {
			if c.type_contains_type_parameter_depth(c.store.type_list_at(d.scalar0 + i),
				depth + 1, mut &local_hit_cap) {
				res = true
				break
			}
		}
	} else if d.kind == .tuple {
		for i in 0 .. d.scalar1 {
			if c.type_contains_type_parameter_depth(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				depth + 1, mut &local_hit_cap) {
				res = true
				break
			}
		}
	} else if d.kind == .template_literal {
		for i in 0 .. d.scalar1 {
			if c.type_contains_type_parameter_depth(c.store.type_list_at(d.scalar0 + i),
				depth + 1, mut &local_hit_cap) {
				res = true
				break
			}
		}
	} else if d.kind == .string_mapping {
		res = c.type_contains_type_parameter_depth(d.type0, depth + 1, mut &local_hit_cap)
	} else if d.kind == .mapped {
		res = c.type_contains_type_parameter_depth(c.store.type_extra_of(d).type2, depth + 1,
			mut &local_hit_cap)
	} else if d.kind == .object && (d.object_flags & of_single_signature_type) != 0 {
		res = c.sig_contains_free_tp(mem.SignatureId(d.scalar0), depth)
	} else if d.kind == .object && (d.object_flags & of_anonymous) != 0 {
		if rm := c.store.get_members(ty) {
			for pi in 0 .. rm.props_len {
				p := c.store.prop_at(rm.props_start + pi)
				if p.prop_type != mem.nil_type_id {
					pd := c.store.get(p.prop_type)
					if pd.kind == .type_parameter && (pd.extra_u8 & 1) == 0 {
						res = true
						break
					}
				}
			}
			if !res && rm.call_sigs_len > 0 && rm.call_sigs_len <= 4 {
				for ci in 0 .. rm.call_sigs_len {
					if c.sig_contains_free_tp(c.store.sig_list_at(rm.call_sigs_start + ci),
						depth) {
						res = true
						break
					}
				}
			}
		}
	}
	if res || !local_hit_cap {
		c.has_tp_cache.set(u64(u32(ty)), if res { u8(1) } else { u8(0) })
	} else {
		unsafe {
			*hit_cap = true
		}
	}
	return res
}

fn (mut c Checker) type_has_actual_type_parameter(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return false
	}
	if (c.store.get_tp_var_bits(ty) & 3) == 1 {
		return false
	}
	return c.type_has_actual_tp_depth(ty, 0)
}

fn (mut c Checker) type_has_actual_tp_depth(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth > 16 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if d.kind == .type_parameter {
		return (d.extra_u8 & 1) == 0
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return false
	}
	if d.kind == .type_parameter {
		return true
	}
	if d.kind == .indexed_access || d.kind == .substitution {
		return c.type_has_actual_tp_depth(d.type0, depth + 1)
			|| c.type_has_actual_tp_depth(d.type1, depth + 1)
	}
	if d.kind == .index || d.kind == .string_mapping || d.kind == .mapped {
		next_ty := if d.kind == .mapped { d.type1 } else { d.type0 }
		return c.type_has_actual_tp_depth(next_ty, depth + 1)
	}
	if d.kind == .object {
		if (d.object_flags & of_single_signature_type) != 0 {
			if (c.store.get_sig(mem.SignatureId(d.scalar0)).sig_bits & sig_bit_no_free_tv) != 0 {
				return false
			}
			return c.sig_contains_free_tp(mem.SignatureId(d.scalar0), depth)
		}
		if (d.object_flags & of_anonymous) == 0 {
			return false
		}
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference
		|| d.kind == .template_literal {
		if d.scalar1 == 0 {
			return false
		}
		if d.scalar1 == 1 {
			return c.type_has_actual_tp_depth(c.store.type_list_at(d.scalar0), depth + 1)
		}
	}
	return c.type_has_actual_tp_dag_enter(ty, depth)
}

@[noinline]
fn (mut c Checker) type_has_actual_tp_dag_enter(ty mem.TypeId, depth int) bool {
	mut vis := TpVisitSet{}
	return c.type_has_actual_tp_vis(ty, depth, mut vis)
}

fn (mut c Checker) type_has_actual_tp_vis(ty mem.TypeId, depth int, mut vis TpVisitSet) bool {
	return c.type_has_actual_tp_vis_excl(ty, unsafe { &mem.TypeId(nil) }, 0, 0, depth, mut vis)
}

fn (mut c Checker) type_has_actual_tp_vis_excl(ty mem.TypeId, excl &mem.TypeId, excl_n int, excl_mask u64, depth int, mut vis TpVisitSet) bool {
	if ty == mem.nil_type_id || depth > 16 {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return false
	}
	if d.kind == .type_parameter {
		if (d.extra_u8 & 1) != 0 {
			return false
		}
		if excl_n > 0 && (excl_mask & (u64(1) << (u32(ty) & 63))) != 0 {
			for i in 0 .. excl_n {
				if unsafe { excl[i] } == ty {
					return false
				}
			}
		}
		return true
	}
	ib := d.extra_u8 >> 4
	tv := if ib != 0 { ib } else { c.store.get_tp_var_bits(ty) }
	if (tv & 3) == 1 {
		return false
	}
	if depth > 0 && vis.seen(u32(ty)) {
		return false
	}
	if d.kind == .indexed_access || d.kind == .substitution {
		return c.type_has_actual_tp_vis_excl(d.type0, excl, excl_n, excl_mask, depth + 1,
			mut vis)
			|| c.type_has_actual_tp_vis_excl(d.type1, excl, excl_n, excl_mask, depth + 1,
				mut vis)
	}
	if d.kind == .index || d.kind == .string_mapping {
		return c.type_has_actual_tp_vis_excl(d.type0, excl, excl_n, excl_mask, depth + 1,
			mut vis)
	}
	if d.kind == .conditional {
		if excl_n > 0 {
			return c.type_has_actual_tp_vis_excl(d.type0, excl, excl_n, excl_mask, depth + 1,
				mut vis)
				|| c.type_has_actual_tp_vis_excl(d.type1, excl, excl_n, excl_mask, depth + 1,
					mut vis)
				|| c.cond_branch_has_actual_tp_vis_excl(d, true, excl, excl_n, excl_mask,
					depth + 1, mut vis)
				|| c.cond_branch_has_actual_tp_vis_excl(d, false, excl, excl_n, excl_mask,
					depth + 1, mut vis)
		}
		return c.type_has_actual_tp_vis_excl(d.type0, excl, excl_n, excl_mask, depth + 1,
			mut vis)
			|| c.type_has_actual_tp_vis_excl(d.type1, excl, excl_n, excl_mask, depth + 1,
				mut vis)
			|| c.cond_branch_has_actual_tp_vis(d, true, depth + 1, mut vis)
			|| c.cond_branch_has_actual_tp_vis(d, false, depth + 1, mut vis)
	}
	if (d.flags & (tf_union | tf_intersection)) != 0 || d.kind == .type_reference
		|| d.kind == .template_literal {
		ptr := c.store.type_lists.view_ptr(d.scalar0, d.scalar1)
		if !isnil(ptr) {
			for i in 0 .. int(d.scalar1) {
				if c.type_has_actual_tp_vis_excl(unsafe { ptr[i] }, excl, excl_n, excl_mask,
					depth + 1, mut vis) {
					return true
				}
			}
			return false
		}
		for i in 0 .. d.scalar1 {
			if c.type_has_actual_tp_vis_excl(c.store.type_list_at(d.scalar0 + i), excl,
				excl_n, excl_mask, depth + 1, mut vis) {
				return true
			}
		}
		return false
	}
	if d.kind == .tuple {
		t_ptr := c.store.tuple_elems.view_ptr(d.scalar0, d.scalar1)
		if !isnil(t_ptr) {
			for i in 0 .. int(d.scalar1) {
				if c.type_has_actual_tp_vis_excl(unsafe { t_ptr[i].element_type }, excl,
					excl_n, excl_mask, depth + 1, mut vis) {
					return true
				}
			}
			return false
		}
		for i in 0 .. d.scalar1 {
			if c.type_has_actual_tp_vis_excl(c.store.tuple_elem_at(d.scalar0 + i).element_type,
				excl, excl_n, excl_mask, depth + 1, mut vis) {
				return true
			}
		}
		return false
	}
	if d.kind == .mapped {
		return c.type_has_actual_tp_vis_excl(d.type1, excl, excl_n, excl_mask, depth + 1,
			mut vis)
	}
	if d.kind == .object {
		if (d.object_flags & of_single_signature_type) != 0 {
			if (c.store.get_sig(mem.SignatureId(d.scalar0)).sig_bits & sig_bit_no_free_tv) != 0 {
				return false
			}
			return c.sig_contains_free_tp(mem.SignatureId(d.scalar0), depth)
		}
		if (d.object_flags & of_anonymous) == 0 {
			return false
		}
		mut rm := &ResolvedMembers(unsafe { nil })
		if existing := c.store.get_members(ty) {
			rm = existing
		} else if !c.resolving_members.contains(u64(ty)) && c.resolving_members.count() < 16 {
			rm = c.resolve_structured_type_members(ty)
		}
		if !isnil(rm) {
			if rm.props_len > 0 && rm.props_len <= 16 && rm.call_sigs_len == 0
				&& rm.ctor_sigs_len == 0 && rm.indices_len == 0 {
				for pi in 0 .. rm.props_len {
					if c.type_has_actual_tp_vis_excl(c.store.prop_at(rm.props_start + pi).prop_type,
						excl, excl_n, excl_mask, depth + 1, mut vis) {
						return true
					}
				}
			} else if rm.call_sigs_len > 0 && rm.call_sigs_len <= 4 {
				for ci in 0 .. rm.call_sigs_len {
					if c.sig_contains_free_tp(c.store.sig_list_at(rm.call_sigs_start + ci),
						depth) {
						return true
					}
				}
			}
		}
	}
	return false
}

fn (c &Checker) cond_branch_has_actual_tp_vis_excl(d &TypeData, is_true bool, excl &mem.TypeId, excl_n int, excl_mask u64, depth int, mut vis TpVisitSet) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		return true
	}
	if tm == nil_mapper_id {
		return c.type_has_actual_tp_vis_excl(tmpl, excl, excl_n, excl_mask, depth, mut vis)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.type_has_actual_tp_vis_excl(c.store.map_type_param(tm, tmpl), excl, excl_n,
			excl_mask, depth, mut vis)
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		mut t_vis := TpVisitSet{}
		if c.type_has_actual_tp_vis_excl(tbuf[i], excl, excl_n, excl_mask, depth, mut t_vis) {
			return true
		}
	}
	mut srcs := [16]mem.TypeId{}
	mut src_n := 0
	if extract_mapper_sources(c.store, tm, unsafe { &srcs[0] }, mut &src_n, 0) && src_n > 0
		&& excl_n + src_n <= 32 {
		mut comb := [32]mem.TypeId{}
		mut comb_mask := excl_mask
		for i in 0 .. excl_n {
			comb[i] = unsafe { excl[i] }
		}
		for i in 0 .. src_n {
			st_tp := srcs[i]
			comb[excl_n + i] = st_tp
			comb_mask |= u64(1) << (u32(st_tp) & 63)
		}
		mut m_vis := TpVisitSet{}
		return c.type_has_actual_tp_vis_excl(tmpl, unsafe { &comb[0] }, excl_n + src_n,
			comb_mask, depth, mut m_vis)
	}
	return c.type_has_actual_tp_vis_excl(tmpl, excl, excl_n, excl_mask, depth, mut vis)
}

fn (c &Checker) get_constraint_of_type_parameter(tp mem.TypeId) mem.TypeId {
	d := c.store.get(tp)
	if d.kind == .type_parameter {
		return d.type0
	}
	return mem.nil_type_id
}

@[noinline]
fn (mut c Checker) try_evaluate_homomorphic_array_or_tuple(tp_ty mem.TypeId, tmpl_ty mem.TypeId, mod_bits u32, src_ty mem.TypeId) ?mem.TypeId {
	if (c.store.flags(src_ty) & tf_union) != 0 {
		members := c.get_union_members(src_ty)
		mut parts := []mem.TypeId{cap: members.len}
		for m in members {
			mf := c.store.flags(m)
			if (mf & tf_object) == 0
				&& (mf & (tf_primitive | tf_literal | tf_enum_literal | tf_unique_es_symbol | tf_es_symbol | tf_big_int | tf_void | tf_undefined | tf_null | tf_never | tf_any | tf_unknown | tf_non_primitive)) != 0 {
				parts << m
				continue
			}
			if ev := c.try_evaluate_homomorphic_array_or_tuple(tp_ty, tmpl_ty, mod_bits, m) {
				parts << ev
			} else {
				// Evaluate non-array/tuple member via regular mapped type
				idx_k := c.get_index_type_cached(m, idx_none)
				sub_map := c.store.get_mapped_type_raw(of_mapped, 0, tp_ty, tmpl_ty,
					idx_k, mem.nil_type_id, mod_bits, 0, 0)
				parts << c.evaluate_mapped_type(sub_map)
			}
		}
		return c.get_union_type(parts)
	}
	if c.is_array_type(src_ty) {
		mapper := c.store.create_simple_type_mapper(tp_ty, c.store.number_type)
		mut val_ty := c.instantiate_type(tmpl_ty, mapper)
		if (mod_bits & 4) != 0 && c.strict_null_checks() {
			val_ty = c.get_optional_type(val_ty, true)
		}
		is_ro := if (mod_bits & 1) != 0 {
			true
		} else if (mod_bits & 2) != 0 {
			false
		} else {
			c.is_readonly_array_type(src_ty)
		}
		return c.create_array_type(val_ty, is_ro)
	}
	sd := c.store.get(src_ty)
	if sd.kind == .tuple {
		elems := c.store.tuple_elem_slice(sd.scalar0, sd.scalar1)
		if c.type_contains_type_parameter(src_ty) && elems.any(it.is_rest) {
			return none
		}
		is_ro := if (mod_bits & 1) != 0 {
			true
		} else if (mod_bits & 2) != 0 {
			false
		} else {
			(sd.object_flags & of_is_readonly) != 0
		}
		mut new_elems := []TupleElementInfo{cap: elems.len}
		for i, e in elems {
			k_lit := c.store.get_string_literal_type(i.str(), false)
			mapper := c.store.create_simple_type_mapper(tp_ty, k_lit)
			mut val_ty := c.instantiate_type(tmpl_ty, mapper)
			mut is_opt := e.is_optional
			if (mod_bits & 4) != 0 {
				is_opt = true
			} else if (mod_bits & 8) != 0 {
				is_opt = false
			}
			if is_opt && c.strict_null_checks() {
				val_ty = c.get_optional_type(val_ty, true)
			}
			mut eflags := if is_opt { elem_optional } else { elem_required }
			if e.is_rest {
				eflags |= elem_rest
			}
			new_elems << TupleElementInfo{
				flags:        eflags
				element_type: val_ty
				is_optional:  is_opt
				is_rest:      e.is_rest
			}
		}
		return c.store.create_tuple_type(new_elems, is_ro, mem.nil_type_id)
	}
	return none
}

fn (mut c Checker) get_base_constraint_of_type(ty mem.TypeId) mem.TypeId {
	if cached := c.base_constraint_cache.get(u64(ty)) {
		return cached
	}
	res := c.get_base_constraint_of_type_depth(ty, 0)
	if !c.resolving_base_con.contains(u64(ty)) {
		c.base_constraint_cache.set(u64(ty), res)
	}
	return res
}

fn (mut c Checker) get_base_constraint_of_type_depth(ty mem.TypeId, depth int) mem.TypeId {
	if ty == mem.nil_type_id || depth > 8 {
		return mem.nil_type_id
	}
	if depth > 0 {
		if cached := c.base_constraint_cache.get(u64(ty)) {
			return cached
		}
	}
	if c.resolving_base_con.contains(u64(ty)) {
		return mem.nil_type_id
	}
	c.resolving_base_con.set(u64(ty), 1)
	defer {
		c.resolving_base_con.delete(u64(ty))
	}
	res := c.get_base_constraint_of_type_inner(ty, depth)
	c.base_constraint_cache.set(u64(ty), res)
	return res
}

fn (mut c Checker) get_base_constraint_of_type_inner(ty mem.TypeId, depth int) mem.TypeId {
	eff := c.unwrap_noinfer_type(ty)
	if eff != ty {
		return c.get_base_constraint_of_type_depth(eff, depth + 1)
	}
	d := c.store.get(ty)
	if d.kind == .type_reference && c.alias_expand_depth < 12 && d.type0 != mem.nil_type_id
		&& (c.store.get(d.type0).object_flags & of_alias_target) != 0 {
		expanded := c.expand_deferred_alias_type_ref(ty)
		if expanded != mem.nil_type_id && expanded != ty {
			c.alias_expand_depth++
			bc := c.get_base_constraint_of_type_depth(expanded, depth + 1)
			c.alias_expand_depth--
			return if bc != mem.nil_type_id { bc } else { expanded }
		}
	}
	if d.kind == .intersection {
		mut out := []mem.TypeId{cap: int(d.scalar1)}
		mut changed := false
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			mc := c.get_base_constraint_of_type_depth(m, depth + 1)
			if mc != mem.nil_type_id && mc != m {
				out << mc
				changed = true
			} else {
				out << m
			}
		}
		if changed {
			res_i := c.get_intersection_type(out)
			unsafe {
				out.free()
			}
			return res_i
		}
		unsafe {
			out.free()
		}
		return mem.nil_type_id
	}
	if d.kind == .type_parameter {
		return d.type0
	}
	if d.kind == .substitution {
		return d.type1
	}
	if d.kind == .union {
		mut out := []mem.TypeId{cap: int(d.scalar1)}
		mut changed := false
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			mc := c.get_base_constraint_of_type_depth(m, depth + 1)
			if mc != mem.nil_type_id && mc != m {
				out << mc
				changed = true
			} else if (c.store.flags(m) & tf_type_parameter) != 0 {
				return mem.nil_type_id
			} else {
				out << m
			}
		}
		if changed {
			return c.get_union_type(out)
		}
		return mem.nil_type_id
	}
	if d.kind == .conditional {
		d_type0 := d.type0
		d_type1 := d.type1
		mut ip_buf := InferParamsBuf{}
		if d_type1 != mem.nil_type_id && c.object_could_contain_type_vars(d_type1) {
			c.collect_infer_type_params_buf(d_type1, mut ip_buf)
		}
		tt := c.cond_true_type(ty)
		ft := c.cond_false_type(ty)
		if d_type0 != mem.nil_type_id && d_type1 != mem.nil_type_id && ip_buf.len > 0 {
			c0 := c.get_base_constraint_of_type_depth(d_type0, depth + 1)
			if c0 != mem.nil_type_id && c0 != d_type0 && !c.type_contains_type_parameter(c0) {
				ev := c.evaluate_conditional_type(c0, d_type1, tt, ft)
				if ev != c.store.any_type && ev != c.store.error_type {
					ip_buf.free()
					return ev
				}
			}
		}
		if tt != mem.nil_type_id && ft != mem.nil_type_id {
			mut raw_t := tt
			if ip_buf.len > 0 {
				infer_p := ip_buf.view()
				if ip_buf.len <= 16 {
					mut rep_s := [16]mem.TypeId{}
					for i, ip in infer_p {
						icon := c.get_constraint_of_type_parameter(ip)
						rep_s[i] = if icon != mem.nil_type_id && icon != ip {
							icon
						} else {
							c.store.unknown_type
						}
					}
					imap := c.store.create_type_mapper(infer_p, ptr_view(unsafe { &rep_s[0] },
						infer_p.len))
					raw_t = c.instantiate_type(tt, imap)
				} else {
					mut rep_vals := []mem.TypeId{cap: infer_p.len}
					for ip in infer_p {
						icon := c.get_constraint_of_type_parameter(ip)
						rep_vals << if icon != mem.nil_type_id && icon != ip {
							icon
						} else {
							c.store.unknown_type
						}
					}
					imap := c.store.create_type_mapper(infer_p, rep_vals)
					raw_t = c.instantiate_type(tt, imap)
					unsafe {
						rep_vals.free()
					}
				}
			}
			ip_buf.free()
			tc := c.get_base_constraint_of_type_depth(raw_t, depth + 1)
			fc := c.get_base_constraint_of_type_depth(ft, depth + 1)
			et := if tc != mem.nil_type_id { tc } else { raw_t }
			ef := if fc != mem.nil_type_id { fc } else { ft }
			return c.get_union_type_2(et, ef)
		}
		ip_buf.free()
	}
	if d.kind == .indexed_access {
		mut obj_t := d.type0
		mut obj_d := c.store.get(obj_t)
		if obj_d.kind == .type_reference && c.alias_expand_depth < 12 && obj_d.type0 != mem.nil_type_id
			&& (c.store.get(obj_d.type0).object_flags & of_alias_target) != 0 {
			exp_obj := c.expand_deferred_alias_type_ref(obj_t)
			if exp_obj != mem.nil_type_id && exp_obj != obj_t
				&& c.store.get(exp_obj).kind == .mapped {
				obj_t = exp_obj
				obj_d = c.store.get(obj_t)
			}
		}
		if obj_d.kind == .mapped && obj_d.type0 != mem.nil_type_id {
			idx_sub := if d.type1 != mem.nil_type_id {
				d.type1
			} else {
				c.store.type_extra_of(obj_d).type2
			}
			if idx_sub != mem.nil_type_id {
				inst_tmpl := c.instantiate_type(obj_d.type1, c.store.create_simple_type_mapper(obj_d.type0,
					idx_sub))
				tmpl_con := c.get_base_constraint_of_type_depth(inst_tmpl, depth + 1)
				return if tmpl_con != mem.nil_type_id { tmpl_con } else { inst_tmpl }
			}
		}
		obj_con := c.get_base_constraint_of_type_depth(d.type0, depth + 1)
		if obj_con != mem.nil_type_id && obj_con != d.type0 {
			return c.get_indexed_access_type(obj_con, d.type1, d.scalar0)
		}
	}
	if d.kind == .mapped {
		con_d := c.store.get(c.store.type_extra_of(d).type2)
		if con_d.kind == .index {
			hom := con_d.type0
			hom_con := c.get_base_constraint_of_type_depth(hom, depth + 1)
			if hom_con != mem.nil_type_id && hom_con != hom {
				mut sub_tmpl := d.type1
				if c.store.get(hom).kind == .type_parameter {
					sub_tmpl = c.instantiate_type(d.type1, c.store.create_simple_type_mapper(hom,
						hom_con))
				}
				if hres := c.try_evaluate_homomorphic_array_or_tuple(d.type0, sub_tmpl,
					d.scalar0, hom_con)
				{
					return hres
				}
			}
		}
	}
	return mem.nil_type_id
}

fn (mut c Checker) get_regular_type_of_const_init(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if (d.flags & tf_union) != 0 && d.scalar1 > 0 {
		mut parts := []mem.TypeId{cap: int(d.scalar1)}
		mut changed := false
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			rm := c.store.get_regular_type_of_literal_type(m)
			if rm != m {
				changed = true
			}
			parts << rm
		}
		if changed {
			return c.get_union_type(parts)
		}
		return ty
	}
	return c.store.get_regular_type_of_literal_type(ty)
}

fn (mut c Checker) get_regular_type_of_object_literal(ty mem.TypeId) mem.TypeId {
	if ty == mem.nil_type_id {
		return ty
	}
	d := c.store.get(ty)
	if (d.flags & tf_union) != 0 {
		members := c.get_union_members(ty)
		if members.len <= 16 {
			mut s_out := [16]mem.TypeId{}
			mut changed := false
			for i, m in members {
				rm := c.get_regular_type_of_object_literal(m)
				if rm != m {
					changed = true
				}
				s_out[i] = rm
			}
			if changed {
				return c.get_union_type(ptr_view(unsafe { &s_out[0] }, members.len))
			}
			return ty
		}
		mut out := []mem.TypeId{cap: members.len}
		mut changed := false
		for m in members {
			rm := c.get_regular_type_of_object_literal(m)
			if rm != m {
				changed = true
			}
			out << rm
		}
		res_u := if changed { c.get_union_type(out) } else { ty }
		unsafe {
			out.free()
		}
		return res_u
	}
	if (d.flags & tf_object) == 0 || (d.object_flags & of_fresh_literal) == 0 {
		return ty
	}
	if rm := c.store.get_members(ty) {
		p_n := int(rm.props_len)
		mut s_props := [16]PropertyInfo{}
		mut h_props := if p_n > 16 {
			[]PropertyInfo{cap: p_n}
		} else {
			empty_view[PropertyInfo]()
		}
		mut any_changed := false
		for pi in 0 .. rm.props_len {
			p := c.store.prop_at(rm.props_start + pi)
			pt := c.get_regular_type_of_object_literal(p.prop_type)
			p_wt := c.store.prop_write_type(p)
			wt := if p_wt == p.prop_type { pt } else { c.get_regular_type_of_object_literal(p_wt) }
			if pt != p.prop_type || wt != p_wt {
				any_changed = true
			}
			np := c.store.with_prop_types(p, pt, wt)
			if p_n <= 16 {
				s_props[int(pi)] = np
			} else {
				h_props << np
			}
		}
		if !any_changed {
			if p_n > 16 {
				unsafe {
					h_props.free()
				}
			}
			mid := c.store.get_members_id(ty)
			eff_flags := (d.object_flags & ~of_fresh_literal) | of_members_resolved
			if mid != 0 {
				key := (u64(mid) << 32) | u64(eff_flags)
				if c.store.shared {
					if !isnil(c.store.shared_anon_obj_cache) {
						mut ctx := StoreAnonObjCtx{
							st:        c.store
							mid:       mid
							eff_flags: eff_flags
						}
						tid := mem.TypeId(c.store.shared_anon_obj_cache.reserve_or_get_hashed(key,
							fast_pair_hash(key), voidptr(&ctx), create_anon_obj_cb))
						if ctx.created {
							orig_bits := c.store.get_tp_var_bits(ty)
							if orig_bits != 0 {
								c.store.set_tp_var_bits(tid, orig_bits)
							}
						}
						return tid
					}
				} else {
					if existing := c.store.anon_obj_map.get(key) {
						return mem.TypeId(existing)
					}
					tid := c.store.alloc_raw_type(TypeData{
						flags:        tf_object
						object_flags: eff_flags
						kind:         .object
					})
					c.store.alias_members(tid, mid)
					orig_bits := c.store.get_tp_var_bits(ty)
					if orig_bits != 0 {
						c.store.set_tp_var_bits(tid, orig_bits)
					}
					c.store.anon_obj_map.set(key, u32(tid))
					return tid
				}
			}
			tid := c.store.alloc_raw_type(TypeData{
				flags:        tf_object
				object_flags: eff_flags
				kind:         .object
			})
			c.store.alias_members(tid, mid)
			orig_bits := c.store.get_tp_var_bits(ty)
			if orig_bits != 0 {
				c.store.set_tp_var_bits(tid, orig_bits)
			}
			return tid
		}
		calls := c.store.sig_list_slice(rm.call_sigs_start, rm.call_sigs_len)
		ctors := c.store.sig_list_slice(rm.ctor_sigs_start, rm.ctor_sigs_len)
		indices := c.store.index_slice(rm.indices_start, rm.indices_len)
		p_view := if p_n <= 16 {
			ptr_view(unsafe { &s_props[0] }, p_n)
		} else {
			h_props
		}
		res_reg := c.create_anonymous_object_type(p_view, calls, ctors, indices,
			d.object_flags & ~of_fresh_literal)
		if p_n > 16 {
			unsafe {
				h_props.free()
			}
		}
		return res_reg
	}
	return ty
}

fn (mut c Checker) get_widened_type(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind == .literal && ((d.object_flags & of_fresh_literal) != 0 || d.literal_kind == .enum_literal) {
		if d.literal_kind == .enum_literal && d.symbol != nil_global_symbol_id {
			psym := c.env.get_symbol_compact(d.symbol).parent
			if psym != nil_global_symbol_id && !c.resolving_declared_symbols.contains(u64(psym)) {
				return c.get_declared_type_of_symbol(psym)
			}
		}
		return c.store.get_widened_literal_type(ty)
	}
	if (d.flags & tf_object) != 0 && (d.object_flags & of_fresh_literal) != 0 {
		return c.get_regular_type_of_object_literal(ty)
	}
	if (d.flags & tf_union) != 0 {
		mut widened := []mem.TypeId{cap: int(d.scalar1)}
		mut changed := false
		for ui in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + ui)
			wm := c.get_widened_type(m)
			if wm != m {
				changed = true
			}
			widened << wm
		}
		res_w := if changed { c.get_union_type(widened) } else { ty }
		unsafe {
			widened.free()
		}
		return res_w
	}
	if (d.flags & (tf_undefined | tf_null)) != 0 && !c.strict_null_checks() {
		return c.store.any_type
	}
	return ty
}

fn (mut c Checker) get_widened_mutable_type(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind == .literal {
		if d.literal_kind == .enum_literal && d.symbol != nil_global_symbol_id {
			psym := c.env.get_symbol_compact(d.symbol).parent
			if psym != nil_global_symbol_id && !c.resolving_declared_symbols.contains(u64(psym)) {
				return c.get_declared_type_of_symbol(psym)
			}
			return c.store.get_widened_literal_type(ty)
		}
		return match d.literal_kind {
			.string { c.store.string_type }
			.number { c.store.number_type }
			.boolean { c.store.boolean_type }
			.big_int { c.store.big_int_type }
			else { c.store.get_widened_literal_type(ty) }
		}
	}
	if (d.flags & tf_union) != 0 {
		members := c.get_union_members(ty)
		mut widened := []mem.TypeId{cap: members.len}
		mut changed := false
		for m in members {
			wm := c.get_widened_mutable_type(m)
			if wm != m {
				changed = true
			}
			widened << wm
		}
		if changed {
			return c.get_union_type(widened)
		}
		return ty
	}
	return c.get_widened_type(ty)
}

fn (mut c Checker) create_array_type(elem mem.TypeId, is_readonly bool) mem.TypeId {
	target_name := if is_readonly { 'ReadonlyArray' } else { 'Array' }
	gid := c.env.lookup_global(target_name)
	target := if gid != nil_global_symbol_id {
		c.get_declared_type_of_symbol(gid)
	} else {
		c.store.alloc_raw_type(TypeData{
			flags:        tf_object
			object_flags: of_interface
			kind:         .interface
		})
	}
	mut abuf := [1]mem.TypeId{init: elem}
	return c.store.create_type_reference(target, ptr_view(unsafe { &abuf[0] }, 1))
}

fn (c &Checker) is_array_type(ty mem.TypeId) bool {
	d := c.store.get(ty)
	if d.kind == .type_reference && d.type0 != mem.nil_type_id {
		sym_id := c.store.get(d.type0).symbol
		if sym_id != nil_global_symbol_id {
			natom := c.env.get_symbol_compact(sym_id).name_atom
			return natom == c.array_atom || natom == c.readonly_array_atom
		}
	}
	return false
}

fn (c &Checker) is_readonly_array_type(ty mem.TypeId) bool {
	d := c.store.get(ty)
	if d.kind == .type_reference && d.type0 != mem.nil_type_id {
		sym_id := c.store.get(d.type0).symbol
		if sym_id != nil_global_symbol_id {
			return c.env.get_symbol_compact(sym_id).name_atom == c.readonly_array_atom
		}
	}
	return false
}

fn (c &Checker) get_element_type_of_array_type(ty mem.TypeId) mem.TypeId {
	d := c.store.get(ty)
	if d.kind == .type_reference && d.scalar1 > 0 && c.is_array_type(ty) {
		return c.store.type_list_at(d.scalar0)
	}
	if d.kind == .tuple && d.scalar1 > 0 {
		elems := c.store.tuple_elem_slice(d.scalar0, d.scalar1)
		e0 := elems[0]
		if e0.is_rest || e0.flags == elem_variadic {
			mut inner := e0.element_type
			if (c.store.flags(inner) & tf_type_parameter) != 0 {
				con := c.get_constraint_of_type_parameter(inner)
				if con != mem.nil_type_id {
					inner = con
				}
			}
			if c.is_array_type(inner) || c.store.kind(inner) == .tuple {
				return c.get_element_type_of_array_type(inner)
			}
			return inner
		}
		return e0.element_type
	}
	if (d.flags & tf_type_parameter) != 0 {
		con := c.get_constraint_of_type_parameter(ty)
		if con != mem.nil_type_id && con != ty {
			return c.get_element_type_of_array_type(con)
		}
	}
	return c.store.any_type
}

fn (mut c Checker) is_iterable_or_array(ty mem.TypeId) bool {
	d := c.store.get(ty)
	if d.kind == .tuple || c.is_array_type(ty) || (d.flags & tf_string_like) != 0 {
		return true
	}
	return c.get_index_type_of_type_by_kind(ty, .number) != none
}

fn (mut c Checker) get_iterated_type(ty mem.TypeId) mem.TypeId {
	if c.iterated_type_depth >= 12 {
		return c.store.any_type
	}
	c.iterated_type_depth++
	defer {
		c.iterated_type_depth--
	}
	return c.get_iterated_type_depth(ty, 0)
}

fn (mut c Checker) get_iterated_type_depth(ty mem.TypeId, depth int) mem.TypeId {
	if depth > 16 || ty == mem.nil_type_id {
		return c.store.any_type
	}
	if c.is_array_type(ty) {
		return c.get_element_type_of_array_type(ty)
	}
	d := c.store.get(ty)
	if (d.flags & tf_union) != 0 {
		mut parts := []mem.TypeId{cap: int(d.scalar1)}
		for i in 0 .. d.scalar1 {
			parts << c.get_iterated_type_depth(c.store.type_list_at(d.scalar0 + i), depth + 1)
		}
		return c.get_union_type(parts)
	}
	if (d.flags & tf_type_parameter) != 0 {
		con := c.get_base_constraint_of_type(ty)
		if con != mem.nil_type_id && con != ty {
			return c.get_iterated_type_depth(con, depth + 1)
		}
	}
	if d.kind == .tuple {
		elems := c.store.tuple_elem_slice(d.scalar0, d.scalar1)
		mut etypes := []mem.TypeId{cap: elems.len}
		for e in elems {
			etypes << if e.flags == elem_variadic {
				c.get_iterated_type_depth(e.element_type, depth + 1)
			} else {
				e.element_type
			}
		}
		return c.get_union_type(etypes)
	}
	if (d.flags & tf_string_like) != 0 {
		return c.store.string_type
	}
	if d.kind == .type_reference && d.scalar1 > 0 {
		sym := c.env.get_symbol_compact(c.store.get(d.type0).symbol)
		sname := c.atom_text(sym.name_atom)
		if sname in ['Set', 'SetIterator', 'MapIterator', 'ArrayIterator', 'Iterable',
			'IterableIterator', 'AsyncIterable', 'AsyncIterableIterator', 'AsyncIterator', 'Iterator',
			'Generator', 'AsyncGenerator'] {
			return c.store.type_list_at(d.scalar0)
		}
		if sname == 'Map' && d.scalar1 >= 2 {
			mut tbuf := [
				TupleElementInfo{
					element_type: c.store.type_list_at(d.scalar0)
				},
				TupleElementInfo{
					element_type: c.store.type_list_at(d.scalar0 + 1)
				},
			]!
			return c.store.create_tuple_type(ptr_view(unsafe { &tbuf[0] }, 2), false,
				mem.nil_type_id)
		}
	}
	if !c.resolving_members.contains(u64(ty)) {
		if idx := c.get_index_type_of_type_by_kind(ty, .number) {
			return idx
		}
	}
	return c.store.any_type
}

fn (mut c Checker) create_empty_object_type() mem.TypeId {
	return c.store.empty_object_type
}

@[direct_array_access; unsafe]
fn hash_anon_obj_parts_raw(p_ptr &PropertyInfo, p_len int, c_ptr &mem.SignatureId, c_len int, ct_ptr &mem.SignatureId, ct_len int, ix_ptr &IndexInfo, ix_len int, eff_flags ObjectFlags) u64 {
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(eff_flags) ^ (u64(p_len) << 32) ^ (u64(c_len) << 40) ^ (u64(ct_len) << 48) ^ (u64(ix_len) << 56)
	for i in 0 .. p_len {
		p := unsafe { p_ptr[i] }
		h ^= (u64(p.name_atom) << 32) | u64(p.prop_type)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(p.decl_file_and_flags) << 32) | u64(p.aux_id)
		h ^= u64(p.symbol)
	}
	for i in 0 .. c_len {
		h ^= u64(unsafe { c_ptr[i] }) + u64(0x9e37_79b9_7f4a_7c15)
		h *= u64(0x94d0_49bb_1331_11eb)
	}
	for i in 0 .. ct_len {
		h ^= u64(unsafe { ct_ptr[i] }) + u64(0x517c_c1b7_2722_0a95)
		h *= u64(0x94d0_49bb_1331_11eb)
	}
	for i in 0 .. ix_len {
		ix := unsafe { ix_ptr[i] }
		h ^= (u64(ix.key_type) << 32) | u64(ix.value_type)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(ix.decl_file) << 32) | u64(ix.decl_node) ^ u64(ix.is_readonly)
	}
	h ^= h >> 31
	return if h == 0 { u64(1) } else { h }
}

@[direct_array_access; noinline; unsafe]
fn (c &Checker) anon_obj_match_raw(tid mem.TypeId, eff_flags ObjectFlags, p_ptr &PropertyInfo, p_len int, c_ptr &mem.SignatureId, c_len int, ct_ptr &mem.SignatureId, ct_len int, ix_ptr &IndexInfo, ix_len int) bool {
	td := c.store.get(tid)
	if td.object_flags != eff_flags || td.symbol != nil_global_symbol_id
		|| td.type1 != mem.nil_type_id || td.type0 != mem.nil_type_id {
		return false
	}
	rm := c.store.get_members(tid) or { return false }
	if rm.props_len != u32(p_len) || rm.call_sigs_len != u32(c_len)
		|| rm.ctor_sigs_len != u32(ct_len) || rm.indices_len != u32(ix_len) {
		return false
	}
	for i in 0 .. p_len {
		a := c.store.prop_at(rm.props_start + u32(i))
		b := unsafe { p_ptr[i] }
		if a.name_atom != b.name_atom || a.prop_type != b.prop_type
			|| a.decl_file_and_flags != b.decl_file_and_flags || a.symbol != b.symbol
			|| a.aux_id != b.aux_id {
			return false
		}
	}
	for i in 0 .. c_len {
		if c.store.sig_list_at(rm.call_sigs_start + u32(i)) != unsafe { c_ptr[i] } {
			return false
		}
	}
	for i in 0 .. ct_len {
		if c.store.sig_list_at(rm.ctor_sigs_start + u32(i)) != unsafe { ct_ptr[i] } {
			return false
		}
	}
	for i in 0 .. ix_len {
		a := c.store.index_at(rm.indices_start + u32(i))
		b := unsafe { ix_ptr[i] }
		if a.key_type != b.key_type || a.value_type != b.value_type
			|| a.is_readonly != b.is_readonly || a.decl_file != b.decl_file
			|| a.decl_node != b.decl_node {
			return false
		}
	}
	return true
}

@[inline; unsafe]
fn (c &Checker) lookup_anon_obj_ring(ring &UnionCallRing, h u64, eff_flags ObjectFlags, p_ptr &PropertyInfo, p_len int, c_ptr &mem.SignatureId, c_len int, ct_ptr &mem.SignatureId, ct_len int, ix_ptr &IndexInfo, ix_len int) mem.TypeId {
	idx := ((h * u64(0x9e37_79b9_7f4a_7c15)) >> 52) & anon_obj_cache_mask
	slot0 := unsafe { &ring.anon_obj_slots[idx] }
	if slot0.hash == h && slot0.tid != 0 && slot0.obj_flags == u32(eff_flags) {
		if unsafe {
			c.anon_obj_match_raw(mem.TypeId(slot0.tid), eff_flags, p_ptr, p_len, c_ptr,
				c_len, ct_ptr, ct_len, ix_ptr, ix_len)
		} {
			return mem.TypeId(slot0.tid)
		}
	}
	idx1 := idx ^ 1
	slot1 := unsafe { &ring.anon_obj_slots[idx1] }
	if slot1.hash == h && slot1.tid != 0 && slot1.obj_flags == u32(eff_flags) {
		if unsafe {
			c.anon_obj_match_raw(mem.TypeId(slot1.tid), eff_flags, p_ptr, p_len, c_ptr,
				c_len, ct_ptr, ct_len, ix_ptr, ix_len)
		} {
			return mem.TypeId(slot1.tid)
		}
	}
	return mem.nil_type_id
}

@[inline]
fn insert_anon_obj_ring(ring &UnionCallRing, h u64, tid mem.TypeId, eff_flags ObjectFlags) {
	idx0 := ((h * u64(0x9e37_79b9_7f4a_7c15)) >> 52) & anon_obj_cache_mask
	idx1 := idx0 ^ 1
	mut slot := unsafe { &ring.anon_obj_slots[idx0] }
	if slot.tid != 0 {
		s1 := unsafe { &ring.anon_obj_slots[idx1] }
		if s1.tid == 0 || ((h >> 17) & 1) != 0 {
			slot = s1
		}
	}
	slot.hash = h
	slot.tid = u32(tid)
	slot.obj_flags = u32(eff_flags)
}

@[direct_array_access]
fn hash_anon_obj_parts(props []PropertyInfo, calls []mem.SignatureId, ctors []mem.SignatureId, indices []IndexInfo, eff_flags ObjectFlags) u64 {
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(eff_flags) ^ (u64(props.len) << 32) ^ (u64(calls.len) << 40) ^ (u64(ctors.len) << 48) ^ (u64(indices.len) << 56)
	for p in props {
		h ^= (u64(p.name_atom) << 32) | u64(p.prop_type)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(p.decl_file_and_flags) << 32) | u64(p.aux_id)
		h ^= u64(p.symbol)
	}
	for cs in calls {
		h ^= u64(cs) + u64(0x9e37_79b9_7f4a_7c15)
		h *= u64(0x94d0_49bb_1331_11eb)
	}
	for cts in ctors {
		h ^= u64(cts) + u64(0x517c_c1b7_2722_0a95)
		h *= u64(0x94d0_49bb_1331_11eb)
	}
	for ix in indices {
		h ^= (u64(ix.key_type) << 32) | u64(ix.value_type)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(ix.decl_file) << 32) | u64(ix.decl_node) ^ u64(ix.is_readonly)
	}
	h ^= h >> 31
	return if h == 0 { u64(1) } else { h }
}

@[direct_array_access; noinline]
fn (c &Checker) anon_obj_match(tid mem.TypeId, eff_flags ObjectFlags, props []PropertyInfo, calls []mem.SignatureId, ctors []mem.SignatureId, indices []IndexInfo) bool {
	if c.store.get(tid).object_flags != eff_flags {
		return false
	}
	rm := c.store.get_members(tid) or { return false }
	if rm.props_len != u32(props.len) || rm.call_sigs_len != u32(calls.len)
		|| rm.ctor_sigs_len != u32(ctors.len) || rm.indices_len != u32(indices.len) {
		return false
	}
	for i in 0 .. props.len {
		a := c.store.prop_at(rm.props_start + u32(i))
		b := props[i]
		if a.name_atom != b.name_atom || a.prop_type != b.prop_type
			|| a.decl_file_and_flags != b.decl_file_and_flags || a.symbol != b.symbol
			|| a.aux_id != b.aux_id {
			return false
		}
	}
	for i in 0 .. calls.len {
		if c.store.sig_list_at(rm.call_sigs_start + u32(i)) != calls[i] {
			return false
		}
	}
	for i in 0 .. ctors.len {
		if c.store.sig_list_at(rm.ctor_sigs_start + u32(i)) != ctors[i] {
			return false
		}
	}
	for i in 0 .. indices.len {
		a := c.store.index_at(rm.indices_start + u32(i))
		b := indices[i]
		if a.key_type != b.key_type || a.value_type != b.value_type
			|| a.is_readonly != b.is_readonly || a.decl_file != b.decl_file
			|| a.decl_node != b.decl_node {
			return false
		}
	}
	return true
}

fn (mut c Checker) create_anonymous_object_type(props []PropertyInfo, calls []mem.SignatureId, ctors []mem.SignatureId, indices []IndexInfo, obj_flags ObjectFlags) mem.TypeId {
	if props.len == 0 && calls.len == 1 && ctors.len == 0 && indices.len == 0
		&& (obj_flags & ~(of_anonymous | of_instantiated)) == 0 && (obj_flags & of_anonymous) != 0 {
		return c.store.get_or_create_function_type(calls[0], obj_flags)
	}
	eff_flags := obj_flags | of_members_resolved
	can_dedup_flags := (obj_flags & ~(of_anonymous | of_from_type_node | of_instantiated | of_members_resolved | of_is_readonly | of_object_literal | of_fresh_literal | of_jsx_attributes)) == 0
	can_ring := can_dedup_flags && props.len <= 24 && calls.len <= 4 && ctors.len <= 2
		&& indices.len <= 4
	ring := if can_ring { unsafe { c.worker_ring() } } else { unsafe { &UnionCallRing(nil) } }
	mut h := u64(0)
	if !isnil(ring) {
		h = hash_anon_obj_parts(props, calls, ctors, indices, eff_flags)
		idx := ((h * u64(0x9e37_79b9_7f4a_7c15)) >> 52) & anon_obj_cache_mask
		slot0 := unsafe { &ring.anon_obj_slots[idx] }
		if slot0.hash == h && slot0.tid != 0 && slot0.obj_flags == u32(eff_flags) {
			if c.anon_obj_match(mem.TypeId(slot0.tid), eff_flags, props, calls, ctors,
				indices) {
				return mem.TypeId(slot0.tid)
			}
		}
		idx1 := idx ^ 1
		slot1 := unsafe { &ring.anon_obj_slots[idx1] }
		if slot1.hash == h && slot1.tid != 0 && slot1.obj_flags == u32(eff_flags) {
			if c.anon_obj_match(mem.TypeId(slot1.tid), eff_flags, props, calls, ctors,
				indices) {
				return mem.TypeId(slot1.tid)
			}
		}
	}
	mut tid := mem.nil_type_id
	mut created_anon := true
	if can_dedup_flags {
		p_ptr := if props.len > 0 { unsafe { &props[0] } } else { unsafe { &PropertyInfo(nil) } }
		c_ptr := if calls.len > 0 {
			unsafe { &calls[0] }
		} else {
			unsafe { &mem.SignatureId(nil) }
		}
		ct_ptr := if ctors.len > 0 {
			unsafe { &ctors[0] }
		} else {
			unsafe { &mem.SignatureId(nil) }
		}
		ix_ptr := if indices.len > 0 {
			unsafe { &indices[0] }
		} else {
			unsafe { &IndexInfo(nil) }
		}
		tid, created_anon = unsafe {
			c.store.get_or_create_anon_obj_raw(eff_flags, p_ptr, props.len, c_ptr, calls.len,
				ct_ptr, ctors.len, ix_ptr, indices.len)
		}
	} else {
		tid = c.store.alloc_raw_type(TypeData{
			flags:        tf_object
			object_flags: eff_flags
			kind:         .object
		})
		c.store.publish_members(tid, props, calls, ctors, indices)
	}
	if created_anon && props.len <= 64 && calls.len <= 16 && ctors.len <= 8 && indices.len <= 8 {
		mut all_conc := true
		for p in props {
			if p.has_write() || (c.store.known_tp_var_mask(p.prop_type) & 5) != 5 {
				all_conc = false
				break
			}
		}
		if all_conc {
			for cs in calls {
				if !c.store.get_sig(cs).is_no_free_tv() {
					all_conc = false
					break
				}
			}
		}
		if all_conc {
			for cts in ctors {
				if !c.store.get_sig(cts).is_no_free_tv() {
					all_conc = false
					break
				}
			}
		}
		if all_conc {
			for ix in indices {
				if (c.store.known_tp_var_mask(ix.key_type) & 5) != 5
					|| (c.store.known_tp_var_mask(ix.value_type) & 5) != 5 {
					all_conc = false
					break
				}
			}
		}
		if all_conc {
			c.store.set_tp_var_bits(tid, 5)
		}
	}
	if !isnil(ring) {
		idx0 := ((h * u64(0x9e37_79b9_7f4a_7c15)) >> 52) & anon_obj_cache_mask
		idx1 := idx0 ^ 1
		mut slot := unsafe { &ring.anon_obj_slots[idx0] }
		if slot.tid != 0 {
			s1 := unsafe { &ring.anon_obj_slots[idx1] }
			if s1.tid == 0 || ((h >> 17) & 1) != 0 {
				slot = s1
			}
		}
		slot.hash = h
		slot.tid = u32(tid)
		slot.obj_flags = u32(eff_flags)
	}
	return tid
}

fn (mut c Checker) create_function_type_from_sig(sig mem.SignatureId) mem.TypeId {
	return c.store.get_or_create_function_type(sig, of_anonymous)
}

fn (c &Checker) is_empty_object_type(ty mem.TypeId) bool {
	d := c.store.get(ty)
	if d.kind == .intersection && d.scalar1 > 0 {
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if !c.is_empty_object_type(m) {
				return false
			}
		}
		return true
	}
	if (d.flags & tf_object) == 0 {
		return false
	}
	if (d.object_flags & of_single_signature_type) != 0 {
		return false
	}
	if rm := c.store.get_members(ty) {
		return rm.props_len == 0 && rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0
			&& rm.indices_len == 0
	}
	return false
}

fn (c &Checker) is_string_only_enum(ty mem.TypeId) bool {
	d := c.store.get(ty)
	if d.symbol == nil_global_symbol_id {
		return false
	}
	sym := c.env.get_symbol(d.symbol)
	mut has_member := false
	mut eeid := sym.first_export
	for eeid != 0 {
		edge := c.env.child_edges.get(eeid)
		mgid := edge.target
		eeid = edge.next
		msym := c.env.get_symbol(mgid)
		if (msym.flags & binder.sym_enum_member) != 0 && msym.declarations.len > 0 {
			has_member = true
			d0 := msym.declarations[0]
			sf := c.env.source_file(d0.file_id)
			if !isnil(sf) {
				init := sf.tree.initializer_of(d0.node)
				if init == mem.nil_node_id || sf.kind(init) == .numeric_literal {
					return false
				}
			}
		}
	}
	return has_member
}

fn (c &Checker) is_derived_from_symbol(derived GlobalSymbolId, base GlobalSymbolId) bool {
	if derived == base {
		return true
	}
	sym := c.env.get_symbol(derived)
	for d in sym.declarations {
		sf := c.env.source_file(d.file_id)
		if isnil(sf) {
			continue
		}
		for cl in sf.tree.list_slice(sf.tree.get_list_field_row(d.node, &ast.slot_heritage_clauses)) {
			for ht in sf.tree.list_slice(sf.tree.get_list_field_row(cl, &ast.slot_types)) {
				expr := sf.tree.expression_of(ht)
				if sf.kind(expr) == .identifier && sf.tree.identifier_text(expr) == c.env.get_symbol(base).name {
					return true
				}
			}
		}
	}
	return false
}

fn (c &Checker) string_matches_template_literal(s string, tmpl mem.TypeId) bool {
	d := c.store.get(tmpl)
	if d.kind != .template_literal {
		return false
	}
	parts := c.store.type_list_slice(d.scalar0, d.scalar1)
	mut pos := 0
	for i, p in parts {
		pd := c.store.get(p)
		if (pd.flags & tf_string_literal) != 0 {
			lit := c.atom_text(mem.AtomId(pd.scalar0))
			if pos + lit.len > s.len || s[pos..pos + lit.len] != lit {
				return false
			}
			pos += lit.len
		} else {
			mut end_pos := s.len
			if i + 1 < parts.len {
				nd := c.store.get(parts[i + 1])
				if (nd.flags & tf_string_literal) != 0 {
					nlit := c.atom_text(mem.AtomId(nd.scalar0))
					if nlit.len > 0 {
						found := s.index_after(nlit, pos) or { return false }
						end_pos = found
					}
				}
			}
			sub := s[pos..end_pos]
			if (pd.flags & tf_number) != 0 {
				if sub.len == 0 {
					return false
				}
			}
			pos = end_pos
		}
	}
	return pos == s.len
}

struct TmplMatchSeg {
	lit    string
	ty     mem.TypeId
	is_lit bool
}

fn (c &Checker) collect_template_segs(ty mem.TypeId, buf &TmplMatchSeg, depth int) int {
	if depth > 4 {
		return -1
	}
	d := c.store.get(ty)
	if d.kind != .template_literal {
		return -1
	}
	mut n := 0
	mut mut_buf := unsafe { &TmplMatchSeg(buf) }
	for i in 0 .. d.scalar1 {
		p := c.store.type_list_at(d.scalar0 + i)
		pd := c.store.get(p)
		if (pd.flags & tf_string_literal) != 0 {
			txt := c.atom_text(mem.AtomId(pd.scalar0))
			if txt.len == 0 {
				continue
			}
			if n > 0 && unsafe { mut_buf[n - 1].is_lit } {
				unsafe {
					mut_buf[n - 1] = TmplMatchSeg{
						lit:    mut_buf[n - 1].lit + txt
						is_lit: true
					}
				}
			} else {
				if n >= 32 {
					return -1
				}
				unsafe {
					mut_buf[n] = TmplMatchSeg{
						lit:    txt
						is_lit: true
					}
				}
				n++
			}
		} else if pd.kind == .template_literal {
			sub := [32]TmplMatchSeg{}
			sn := c.collect_template_segs(p, unsafe { &sub[0] }, depth + 1)
			if sn < 0 {
				return -1
			}
			for j in 0 .. sn {
				seg := sub[j]
				if seg.is_lit && n > 0 && unsafe { mut_buf[n - 1].is_lit } {
					unsafe {
						mut_buf[n - 1] = TmplMatchSeg{
							lit:    mut_buf[n - 1].lit + seg.lit
							is_lit: true
						}
					}
				} else {
					if n >= 32 {
						return -1
					}
					unsafe {
						mut_buf[n] = seg
					}
					n++
				}
			}
		} else {
			if n >= 32 {
				return -1
			}
			unsafe {
				mut_buf[n] = TmplMatchSeg{
					ty: p
				}
			}
			n++
		}
	}
	return n
}

fn (mut c Checker) match_template_segs(s_segs &TmplMatchSeg, s_len int, si int, s_off int, t_segs &TmplMatchSeg, t_len int, ti int, t_off int, mut state RelationState, depth int) bool {
	if depth > 24 {
		return false
	}
	if ti == t_len {
		return si == s_len && s_off == 0
	}
	t_seg := unsafe { t_segs[ti] }
	if t_seg.is_lit {
		t_lit := t_seg.lit[t_off..]
		if si >= s_len || !unsafe { s_segs[si].is_lit } {
			return false
		}
		s_lit := unsafe { s_segs[si].lit[s_off..] }
		min_len := if s_lit.len < t_lit.len { s_lit.len } else { t_lit.len }
		if s_lit[..min_len] != t_lit[..min_len] {
			return false
		}
		if s_lit.len == t_lit.len {
			return c.match_template_segs(s_segs, s_len, si + 1, 0, t_segs, t_len, ti + 1,
				0, mut state, depth + 1)
		}
		if s_lit.len < t_lit.len {
			return c.match_template_segs(s_segs, s_len, si + 1, 0, t_segs, t_len, ti,
				t_off + min_len, mut state, depth + 1)
		}
		return c.match_template_segs(s_segs, s_len, si, s_off + min_len, t_segs, t_len,
			ti + 1, 0, mut state, depth + 1)
	}
	t_ty := t_seg.ty
	accepts_str := (c.store.flags(t_ty) & (tf_string | tf_any)) != 0
		|| c.relate_types(c.store.string_type, t_ty, mut state) == .true_
	if ti + 1 == t_len {
		if accepts_str {
			return true
		}
		if si + 1 == s_len {
			s_seg := unsafe { s_segs[si] }
			if !s_seg.is_lit && s_off == 0 {
				return c.relate_types(s_seg.ty, t_ty, mut state) != .false_
			}
			if s_seg.is_lit {
				rem := s_seg.lit[s_off..]
				lit_ty := c.store.get_string_literal_type(rem, false)
				return c.relate_types(lit_ty, t_ty, mut state) != .false_
			}
		}
		return false
	}
	if si < s_len && !unsafe { s_segs[si].is_lit } && s_off == 0
		&& c.relate_types(unsafe { s_segs[si].ty }, t_ty, mut state) != .false_ {
		if c.match_template_segs(s_segs, s_len, si + 1, 0, t_segs, t_len, ti + 1, 0,
			mut state, depth + 1) {
			return true
		}
	}
	if si < s_len && unsafe { s_segs[si].is_lit } {
		s_full_lit := unsafe { s_segs[si].lit }
		s_rem := s_full_lit[s_off..]
		t_next := unsafe { t_segs[ti + 1] }
		if t_next.is_lit {
			needle := t_next.lit
			if needle.len <= s_rem.len {
				mut pos := s_rem.index(needle) or { -1 }
				for pos >= 0 {
					pref_ty := c.store.get_string_literal_type(s_rem[..pos], false)
					if c.relate_types(pref_ty, t_ty, mut state) != .false_ {
						next_si, next_off := if s_off + pos >= s_full_lit.len {
							si + 1, 0
						} else {
							si, s_off + pos
						}
						if c.match_template_segs(s_segs, s_len, next_si, next_off, t_segs,
							t_len, ti + 1, 0, mut state, depth + 1) {
							return true
						}
					}
					pos = s_rem.index_after(needle, pos + 1) or { -1 }
				}
			}
		}
		full_lit := c.store.get_string_literal_type(s_rem, false)
		if c.relate_types(full_lit, t_ty, mut state) != .false_
			&& c.match_template_segs(s_segs, s_len, si + 1, 0, t_segs, t_len, ti + 1,
				0, mut state, depth + 1) {
			return true
		}
	}
	if accepts_str {
		t_next := unsafe { t_segs[ti + 1] }
		if t_next.is_lit {
			needle := t_next.lit
			for sj in si .. s_len {
				if unsafe { s_segs[sj].is_lit } {
					start_k := if sj == si { s_off } else { 0 }
					hay := unsafe { s_segs[sj].lit }
					if needle.len <= hay.len - start_k {
						mut pos := hay.index_after(needle, start_k) or { -1 }
						for pos >= 0 {
							if c.match_template_segs(s_segs, s_len, sj, pos, t_segs,
								t_len, ti + 1, 0, mut state, depth + 1) {
								return true
							}
							pos = hay.index_after(needle, pos + 1) or { -1 }
						}
					}
				}
			}
		} else {
			for sj in si .. s_len {
				if !unsafe { s_segs[sj].is_lit } {
					if c.match_template_segs(s_segs, s_len, sj, 0, t_segs, t_len, ti + 1,
						0, mut state, depth + 1) {
						return true
					}
				}
			}
		}
	}
	return false
}

fn (mut c Checker) relate_template_literals(a mem.TypeId, b mem.TypeId, mut state RelationState) Ternary {
	s_buf := [32]TmplMatchSeg{}
	t_buf := [32]TmplMatchSeg{}
	sn := c.collect_template_segs(a, unsafe { &s_buf[0] }, 0)
	tn := c.collect_template_segs(b, unsafe { &t_buf[0] }, 0)
	if sn < 0 || tn < 0 {
		return .false_
	}
	return if c.match_template_segs(unsafe { &s_buf[0] }, sn, 0, 0, unsafe { &t_buf[0] },
		tn, 0, 0, mut state, 0) {
		Ternary.true_
	} else {
		Ternary.false_
	}
}

fn (mut c Checker) get_apparent_type(ty mem.TypeId) mem.TypeId {
	f := c.store.flags(ty)
	if (f & tf_string_like) != 0 {
		gid := c.env.lookup_global_atom(c.intern_atom('String'))
		if gid != nil_global_symbol_id {
			return c.get_declared_type_of_symbol(gid)
		}
	}
	if (f & tf_number_like) != 0 {
		gid := c.env.lookup_global_atom(c.intern_atom('Number'))
		if gid != nil_global_symbol_id {
			return c.get_declared_type_of_symbol(gid)
		}
	}
	if (f & tf_boolean_like) != 0 {
		gid := c.env.lookup_global_atom(c.intern_atom('Boolean'))
		if gid != nil_global_symbol_id {
			return c.get_declared_type_of_symbol(gid)
		}
	}
	if (f & tf_es_symbol_like) != 0 {
		gid := c.env.lookup_global_atom(c.intern_atom('Symbol'))
		if gid != nil_global_symbol_id {
			return c.get_declared_type_of_symbol(gid)
		}
	}
	if (f & tf_big_int_like) != 0 {
		gid := c.env.lookup_global_atom(c.intern_atom('BigInt'))
		if gid != nil_global_symbol_id {
			return c.get_declared_type_of_symbol(gid)
		}
	}
	return ty
}

const type_to_string_char_budget = 320

@[noinline]
pub fn (mut c Checker) type_to_string(ty mem.TypeId) string {
	mut sb := strings.new_builder(128)
	c.write_type_to_builder(mut sb, ty, 0)
	return unsafe { sb.str_and_free() }
}

fn (c &Checker) format_symbol_display_name(sym_id GlobalSymbolId) string {
	sym := c.env.get_symbol(sym_id)
	name := sym.name
	if name == '' || !name.starts_with(binder.internal_symbol_name_prefix) {
		return name
	}
	if name == binder.internal_symbol_name_class {
		return '(Anonymous class)'
	}
	if name == binder.internal_symbol_name_function {
		return '(Anonymous function)'
	}
	if name == binder.internal_symbol_name_type {
		return '(Anonymous type)'
	}
	if name == binder.internal_symbol_name_object {
		return '{}'
	}
	return binder.escape_internal_symbol_name(name)
}

fn (mut c Checker) write_type_to_builder(mut sb strings.Builder, ty mem.TypeId, depth int) {
	if ty == mem.nil_type_id || depth > 5 {
		sb.write_string('any')
		return
	}
	d := c.store.get(ty)
	match d.kind {
		.intrinsic {
			sb.write_string(match d.intrinsic {
				.any, .error, .wildcard, .auto, .resolving { 'any' }
				.unknown { 'unknown' }
				.string { 'string' }
				.number { 'number' }
				.boolean { 'boolean' }
				.big_int { 'bigint' }
				.es_symbol { 'symbol' }
				.void { 'void' }
				.undefined { 'undefined' }
				.null { 'null' }
				.never, .silent_never { 'never' }
				.non_primitive { 'object' }
				else { 'any' }
			})
		}
		.literal {
			match d.literal_kind {
				.string {
					sb.write_u8(`"`)
					sb.write_string(c.atom_text(mem.AtomId(d.scalar0)))
					sb.write_u8(`"`)
				}
				.number {
					sb.write_string(scanner.js_number_to_string(d.f64_val()))
				}
				.boolean {
					sb.write_string(if d.scalar0 != 0 { 'true' } else { 'false' })
				}
				.big_int {
					sb.write_string(c.atom_text(mem.AtomId(d.scalar0)))
					sb.write_u8(`n`)
				}
				.enum_literal {
					if d.symbol != nil_global_symbol_id {
						sb.write_string(c.format_symbol_display_name(d.symbol))
					} else {
						sb.write_string('enum')
					}
				}
				else {
					sb.write_string('literal')
				}
			}
		}
		.unique_es_symbol {
			sb.write_string('unique symbol')
		}
		.type_parameter {
			if (d.extra_u8 & 4) != 0 {
				sb.write_string('this')
			} else if d.symbol != nil_global_symbol_id {
				sb.write_string(c.format_symbol_display_name(d.symbol))
			} else {
				sb.write_u8(`T`)
			}
		}
		.union {
			c.write_union_or_isect_to_builder(mut sb, d, depth, false)
		}
		.intersection {
			c.write_union_or_isect_to_builder(mut sb, d, depth, true)
		}
		.tuple {
			c.write_tuple_to_builder(mut sb, d, depth)
		}
		.type_reference {
			c.write_type_ref_to_builder(mut sb, d, depth)
		}
		.interface {
			if d.symbol != nil_global_symbol_id {
				sb.write_string(c.format_symbol_display_name(d.symbol))
			} else {
				sb.write_string('interface')
			}
		}
		.object {
			c.write_object_to_builder(mut sb, ty, d, depth)
		}
		.index {
			sb.write_string('keyof ')
			c.write_type_to_builder(mut sb, d.type0, depth + 1)
		}
		.indexed_access {
			c.write_type_to_builder(mut sb, d.type0, depth + 1)
			sb.write_u8(`[`)
			c.write_type_to_builder(mut sb, d.type1, depth + 1)
			sb.write_u8(`]`)
		}
		.template_literal {
			c.write_template_literal_to_builder(mut sb, d, depth)
		}
		.string_mapping {
			sm_kind := unsafe { StringMappingKind(u8(d.scalar0)) }
			kname := match sm_kind {
				.uppercase { 'Uppercase' }
				.lowercase { 'Lowercase' }
				.capitalize { 'Capitalize' }
				.uncapitalize { 'Uncapitalize' }
			}
			sb.write_string(kname)
			sb.write_u8(`<`)
			c.write_type_to_builder(mut sb, d.type0, depth + 1)
			sb.write_u8(`>`)
		}
		.conditional {
			d_type0 := d.type0
			d_type1 := d.type1
			tt := c.cond_true_type(ty)
			ft := c.cond_false_type(ty)
			c.write_type_to_builder(mut sb, d_type0, depth + 1)
			sb.write_string(' extends ')
			c.write_type_to_builder(mut sb, d_type1, depth + 1)
			sb.write_string(' ? ')
			c.write_type_to_builder(mut sb, tt, depth + 1)
			sb.write_string(' : ')
			c.write_type_to_builder(mut sb, ft, depth + 1)
		}
		.mapped {
			ex := c.store.type_extra_of(d)
			sb.write_string('{ ')
			if (d.scalar0 & 1) != 0 {
				sb.write_string('readonly ')
			} else if (d.scalar0 & 2) != 0 {
				sb.write_string('-readonly ')
			}
			sb.write_u8(`[`)
			c.write_type_to_builder(mut sb, d.type0, depth + 1)
			sb.write_string(' in ')
			c.write_type_to_builder(mut sb, ex.type2, depth + 1)
			if ex.type3 != mem.nil_type_id {
				sb.write_string(' as ')
				c.write_type_to_builder(mut sb, ex.type3, depth + 1)
			}
			sb.write_u8(`]`)
			if (d.scalar0 & 4) != 0 {
				sb.write_u8(`?`)
			} else if (d.scalar0 & 8) != 0 {
				sb.write_string('-?')
			}
			sb.write_string(': ')
			c.write_type_to_builder(mut sb, d.type1, depth + 1)
			sb.write_string('; }')
		}
		else {
			sb.write_string('object')
		}
	}
}

@[noinline]
fn (mut c Checker) write_union_or_isect_to_builder(mut sb strings.Builder, d &TypeData, depth int, is_isect bool) {
	total := int(d.scalar1)
	max_lim := if depth == 0 {
		12
	} else if depth == 1 {
		6
	} else {
		3
	}
	limit := if total > max_lim { max_lim } else { total }
	sep := if is_isect { ' & ' } else { ' | ' }
	more_sep := if is_isect { ' & ... ' } else { ' | ... ' }
	mut printed := 0
	if !is_isect && total > 1 {
		awaited_atom := c.find_atom('Awaited')
		mut has_deferred_awaited := false
		if awaited_atom != mem.empty_atom_id {
			for i in 0 .. total {
				m := c.store.type_list_at(d.scalar0 + u32(i))
				dm := c.store.get(m)
				if dm.kind == .type_reference && dm.type0 != mem.nil_type_id
					&& (c.store.get(dm.type0).object_flags & of_alias_target) != 0
					&& c.env.get_symbol_compact(c.store.get(dm.type0).symbol).name_atom == awaited_atom {
					has_deferred_awaited = true
					break
				}
			}
		}
		// Pass 0: regular members, Pass 1: Awaited<...>, Pass 2: null, Pass 3: undefined
		for pass in 0 .. 4 {
			if pass == 1 && !has_deferred_awaited {
				continue
			}
			for i in 0 .. total {
				if printed >= limit {
					break
				}
				m := c.store.type_list_at(d.scalar0 + u32(i))
				mf := c.store.flags(m)
				is_null := (mf & tf_null) != 0
				is_undef := (mf & tf_undefined) != 0
				mut is_awaited := false
				if has_deferred_awaited && !is_null && !is_undef {
					dm := c.store.get(m)
					is_awaited = dm.kind == .type_reference && dm.type0 != mem.nil_type_id
						&& (c.store.get(dm.type0).object_flags & of_alias_target) != 0
						&& c.env.get_symbol_compact(c.store.get(dm.type0).symbol).name_atom == awaited_atom
				}
				if pass == 0 && (is_null || is_undef || is_awaited) {
					continue
				}
				if pass == 1 && !is_awaited {
					continue
				}
				if pass == 2 && !is_null {
					continue
				}
				if pass == 3 && (is_null || !is_undef) {
					continue
				}
				if printed > 0 {
					if sb.len >= type_to_string_char_budget {
						sb.write_string(more_sep)
						sb.write_decimal(total - printed)
						sb.write_string(' more ...')
						return
					}
					sb.write_string(sep)
				}
				wrap := c.is_function_object_type(m)
				if wrap {
					sb.write_u8(`(`)
				}
				c.write_type_to_builder(mut sb, m, depth + 1)
				if wrap {
					sb.write_u8(`)`)
				}
				printed++
			}
		}
		if total > printed {
			sb.write_string(more_sep)
			sb.write_decimal(total - printed)
			sb.write_string(' more ...')
		}
		return
	}
	for i in 0 .. limit {
		if i > 0 {
			if sb.len >= type_to_string_char_budget {
				sb.write_string(more_sep)
				sb.write_decimal(total - printed)
				sb.write_string(' more ...')
				return
			}
			sb.write_string(sep)
		}
		m := c.store.type_list_at(d.scalar0 + u32(i))
		wrap := total > 1 && (c.is_function_object_type(m)
			|| (is_isect && (c.store.flags(m) & tf_union) != 0))
		if wrap {
			sb.write_u8(`(`)
		}
		c.write_type_to_builder(mut sb, m, depth + 1)
		if wrap {
			sb.write_u8(`)`)
		}
		printed++
	}
	if total > printed {
		sb.write_string(more_sep)
		sb.write_decimal(total - printed)
		sb.write_string(' more ...')
	}
}

@[noinline]
fn (mut c Checker) write_tuple_to_builder(mut sb strings.Builder, d &TypeData, depth int) {
	total := int(d.scalar1)
	sb.write_u8(`[`)
	if total > 4 {
		start_sb_len := sb.len
		for i in 0 .. total - 1 {
			if i > 0 {
				sb.write_string(', ')
			}
			if i >= 1 && (sb.len - start_sb_len) > 160 {
				sb.write_string('... ')
				sb.write_decimal(total - i - 1)
				sb.write_string(' more ..., ')
				le := c.store.tuple_elem_at(d.scalar0 + u32(total - 1))
				if le.is_rest {
					sb.write_string('...')
					c.write_type_to_builder(mut sb, le.element_type, depth + 1)
					sb.write_string('[]')
				} else {
					c.write_type_to_builder(mut sb, le.element_type, depth + 1)
					if le.is_optional {
						sb.write_u8(`?`)
					}
				}
				sb.write_u8(`]`)
				return
			}
			e := c.store.tuple_elem_at(d.scalar0 + u32(i))
			if e.is_rest {
				sb.write_string('...')
				c.write_type_to_builder(mut sb, e.element_type, depth + 1)
				sb.write_string('[]')
			} else {
				c.write_type_to_builder(mut sb, e.element_type, depth + 1)
				if e.is_optional {
					sb.write_u8(`?`)
				}
			}
		}
		if total > 1 {
			sb.write_string(', ')
		}
		le := c.store.tuple_elem_at(d.scalar0 + u32(total - 1))
		if le.is_rest {
			sb.write_string('...')
			c.write_type_to_builder(mut sb, le.element_type, depth + 1)
			sb.write_string('[]')
		} else {
			c.write_type_to_builder(mut sb, le.element_type, depth + 1)
			if le.is_optional {
				sb.write_u8(`?`)
			}
		}
		sb.write_u8(`]`)
		return
	}
	for i in 0 .. total {
		if i > 0 {
			sb.write_string(', ')
		}
		e := c.store.tuple_elem_at(d.scalar0 + u32(i))
		if e.is_rest {
			sb.write_string('...')
			c.write_type_to_builder(mut sb, e.element_type, depth + 1)
			sb.write_string('[]')
		} else {
			c.write_type_to_builder(mut sb, e.element_type, depth + 1)
			if e.is_optional {
				sb.write_u8(`?`)
			}
		}
	}
	sb.write_u8(`]`)
}

@[noinline]
fn (mut c Checker) write_type_ref_to_builder(mut sb strings.Builder, d &TypeData, depth int) {
	tname := if d.type0 != mem.nil_type_id
		&& c.store.get(d.type0).symbol != nil_global_symbol_id {
		c.format_symbol_display_name(c.store.get(d.type0).symbol)
	} else {
		'Array'
	}
	n := int(d.scalar1)
	if tname == 'Array' && n == 1 {
		a0 := c.store.type_list_at(d.scalar0)
		wrap := (c.store.flags(a0) & (tf_union | tf_intersection)) != 0
			|| c.is_function_object_type(a0)
		if wrap {
			sb.write_u8(`(`)
		}
		c.write_type_to_builder(mut sb, a0, depth + 1)
		if wrap {
			sb.write_u8(`)`)
		}
		sb.write_string('[]')
		return
	}
	sb.write_string(tname)
	sb.write_u8(`<`)
	for i in 0 .. n {
		if i > 0 {
			if sb.len >= type_to_string_char_budget {
				sb.write_string(', ...')
				break
			}
			sb.write_string(', ')
		}
		a := c.store.type_list_at(d.scalar0 + u32(i))
		c.write_type_to_builder(mut sb, a, depth + 1)
	}
	sb.write_u8(`>`)
}

@[noinline]
fn (mut c Checker) write_sig_core_to_builder(mut sb strings.Builder, csid mem.SignatureId, depth int, use_arrow bool) {
	sig := c.store.get_sig(csid)
	if sig.kind == .construct {
		sb.write_string('new ')
	}
	if sig.type_params_len > 0 {
		sb.write_u8(`<`)
		for ti in 0 .. int(sig.type_params_len) {
			if ti > 0 {
				if sb.len >= type_to_string_char_budget {
					sb.write_string(', ...')
					break
				}
				sb.write_string(', ')
			}
			c.write_type_to_builder(mut sb, c.store.type_list_at(sig.type_params_start + u32(ti)),
				depth + 1)
		}
		sb.write_u8(`>`)
	}
	plen := int(sig.params_len)
	sb.write_u8(`(`)
	for i in 0 .. plen {
		if i > 0 {
			sb.write_string(', ')
		}
		p := c.store.sig_param_at(sig.params_start + u32(i))
		if p.is_rest {
			sb.write_string('...')
		}
		if p.name_atom != mem.empty_atom_id {
			sb.write_string(c.atom_text(p.name_atom))
		} else {
			sb.write_string('arg')
			sb.write_decimal(i)
		}
		if p.is_optional {
			sb.write_u8(`?`)
		}
		sb.write_string(': ')
		if depth >= 4 || sb.len >= type_to_string_char_budget {
			sb.write_string('any')
		} else {
			mut p_ty := c.get_sig_param_type_raw(csid, u32(i))
			if p.is_optional && !p.is_rest && c.strict_null_checks() {
				p_ty = c.get_optional_type(p_ty, true)
			}
			c.write_type_to_builder(mut sb, p_ty, depth + 1)
		}
	}
	sb.write_string(if use_arrow { ') => ' } else { '): ' })
	if depth >= 4 || sb.len >= type_to_string_char_budget {
		sb.write_string('any')
	} else if sig.has_type_predicate() {
		pred := c.get_sig_predicate(csid)
		match pred.kind {
			.this {
				sb.write_string('this is ')
				if pred.target_type != mem.nil_type_id {
					c.write_type_to_builder(mut sb, pred.target_type, depth + 1)
				} else {
					sb.write_string('any')
				}
			}
			.asserts_this {
				sb.write_string('asserts this')
				if pred.target_type != mem.nil_type_id {
					sb.write_string(' is ')
					c.write_type_to_builder(mut sb, pred.target_type, depth + 1)
				}
			}
			.identifier {
				sb.write_string(c.atom_text(pred.param_name))
				sb.write_string(' is ')
				if pred.target_type != mem.nil_type_id {
					c.write_type_to_builder(mut sb, pred.target_type, depth + 1)
				} else {
					sb.write_string('any')
				}
			}
			.asserts_ident {
				sb.write_string('asserts ')
				sb.write_string(c.atom_text(pred.param_name))
				if pred.target_type != mem.nil_type_id {
					sb.write_string(' is ')
					c.write_type_to_builder(mut sb, pred.target_type, depth + 1)
				}
			}
		}
	} else {
		sret := c.get_sig_ret_type(csid)
		c.write_type_to_builder(mut sb, sret, depth + 1)
	}
}

@[noinline]
fn (mut c Checker) write_sig_to_builder(mut sb strings.Builder, csid mem.SignatureId, depth int) {
	c.write_sig_core_to_builder(mut sb, csid, depth, true)
}

@[noinline]
fn (mut c Checker) write_object_to_builder(mut sb strings.Builder, ty mem.TypeId, d &TypeData, depth int) {
	if d.symbol != nil_global_symbol_id {
		sym := c.env.get_symbol_compact(d.symbol)
		if (sym.flags & (binder.sym_class | binder.sym_enum | binder.sym_value_module | binder.sym_namespace_module)) != 0
			&& (sym.flags & binder.sym_type_alias) == 0 {
			name := c.format_symbol_display_name(d.symbol)
			if (sym.flags & (binder.sym_value_module | binder.sym_namespace_module)) != 0
				&& name.len >= 2 && name[0] == `"` && name[name.len - 1] == `"` {
				sb.write_string('typeof import(')
				sb.write_string(name)
				sb.write_u8(`)`)
			} else {
				sb.write_string('typeof ')
				sb.write_string(name)
			}
			return
		}
	}
	if d.type1 != mem.nil_type_id {
		asym := c.env.get_symbol_compact(GlobalSymbolId(d.type1))
		if (asym.flags & binder.sym_type_alias) != 0 {
			sb.write_string(c.format_symbol_display_name(GlobalSymbolId(d.type1)))
			if (d.object_flags & (of_single_signature_type | of_instantiated)) == 0
				&& d.scalar1 > 0 {
				sb.write_u8(`<`)
				n := int(d.scalar1)
				for i in 0 .. n {
					if i > 0 {
						if sb.len >= type_to_string_char_budget {
							sb.write_string(', ...')
							break
						}
						sb.write_string(', ')
					}
					c.write_type_to_builder(mut sb, c.store.type_list_at(d.scalar0 + u32(i)),
						depth + 1)
				}
				sb.write_u8(`>`)
			}
			return
		}
	}
	if (d.object_flags & of_single_signature_type) != 0 {
		c.write_sig_to_builder(mut sb, mem.SignatureId(d.scalar0), depth)
		return
	}
	if depth >= 3 && c.store.get_members(ty) == none {
		sb.write_string('{ ... }')
		return
	}
	rm := c.resolve_structured_type_members(ty)
	if rm.call_sigs_len == 1 && rm.ctor_sigs_len == 0 && rm.props_len == 0 && rm.indices_len == 0 {
		c.write_sig_to_builder(mut sb, c.store.sig_list_at(rm.call_sigs_start), depth)
		return
	}
	if rm.ctor_sigs_len == 1 && rm.call_sigs_len == 0 && rm.props_len == 0 && rm.indices_len == 0 {
		c.write_sig_to_builder(mut sb, c.store.sig_list_at(rm.ctor_sigs_start), depth)
		return
	}
	total := int(rm.props_len)
	if total == 0 && rm.indices_len == 0 && rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0 {
		sb.write_string('{}')
		return
	}
	if depth >= 2 {
		sb.write_string('{ ... }')
		return
	}
	max_props := if depth == 0 { 10 } else { 4 }
	limit := if total > max_props { max_props } else { total }
	sb.write_string('{ ')
	mut any_written := false
	max_sigs := if depth == 0 { 4 } else { 2 }
	call_lim := if int(rm.call_sigs_len) > max_sigs {
		max_sigs
	} else {
		int(rm.call_sigs_len)
	}
	for ci in 0 .. call_lim {
		if any_written {
			if sb.len >= type_to_string_char_budget {
				break
			}
			sb.write_string('; ')
		}
		c.write_sig_core_to_builder(mut sb, c.store.sig_list_at(rm.call_sigs_start + u32(ci)),
			depth, false)
		any_written = true
	}
	ctor_lim := if int(rm.ctor_sigs_len) > max_sigs {
		max_sigs
	} else {
		int(rm.ctor_sigs_len)
	}
	for ki in 0 .. ctor_lim {
		if any_written {
			if sb.len >= type_to_string_char_budget {
				break
			}
			sb.write_string('; ')
		}
		c.write_sig_core_to_builder(mut sb, c.store.sig_list_at(rm.ctor_sigs_start + u32(ki)),
			depth, false)
		any_written = true
	}
	for ii in 0 .. rm.indices_len {
		if any_written {
			sb.write_string('; ')
		}
		ix := c.store.index_at(rm.indices_start + ii)
		if ix.is_readonly {
			sb.write_string('readonly ')
		}
		sb.write_string('[x: ')
		c.write_type_to_builder(mut sb, ix.key_type, depth + 1)
		sb.write_string(']: ')
		c.write_type_to_builder(mut sb, ix.value_type, depth + 1)
		any_written = true
	}
	mut printed := 0
	for i in 0 .. limit {
		if any_written {
			if i >= 1 && sb.len >= type_to_string_char_budget {
				break
			}
			sb.write_string('; ')
		}
		p := c.store.prop_at(rm.props_start + u32(i))
		if p.is_readonly() {
			sb.write_string('readonly ')
		}
		sb.write_string(c.atom_text(p.name_atom))
		if p.is_optional() {
			sb.write_u8(`?`)
		}
		mut wrote_method := false
		if p.is_method() && p.prop_type != mem.nil_type_id {
			pd := c.store.get(p.prop_type)
			if pd.kind == .object {
				if (pd.object_flags & of_single_signature_type) != 0 {
					c.write_sig_core_to_builder(mut sb, mem.SignatureId(pd.scalar0),
						depth, false)
					wrote_method = true
				} else {
					prm := c.resolve_structured_type_members(p.prop_type)
					if prm.call_sigs_len == 1 && prm.ctor_sigs_len == 0
						&& prm.props_len == 0 && prm.indices_len == 0 {
						c.write_sig_core_to_builder(mut sb,
							c.store.sig_list_at(prm.call_sigs_start), depth, false)
						wrote_method = true
					}
				}
			}
		}
		if !wrote_method {
			sb.write_string(': ')
			c.write_type_to_builder(mut sb, p.prop_type, depth + 1)
		}
		any_written = true
		printed++
	}
	if total > printed {
		if any_written {
			sb.write_string('; ')
		}
		sb.write_string('... ')
		sb.write_decimal(total - printed)
		sb.write_string(' more ...')
	}
	sb.write_string('; }')
}

@[noinline]
fn (mut c Checker) write_template_literal_to_builder(mut sb strings.Builder, d &TypeData, depth int) {
	sb.write_u8(u8(96))
	for i in 0 .. d.scalar1 {
		p := c.store.type_list_at(d.scalar0 + i)
		pd := c.store.get(p)
		if (pd.flags & tf_string_literal) != 0 {
			sb.write_string(c.atom_text(mem.AtomId(pd.scalar0)))
		} else {
			sb.write_string(r'${')
			c.write_type_to_builder(mut sb, p, depth + 1)
			sb.write_u8(`}`)
		}
	}
	sb.write_u8(u8(96))
}

$if kestrel_prof ? {
	@[inline]
	fn (c &Checker) prof_shadow_mapper_key(root_id u64, mapper MapperId) u64 {
		mut h := prof_mix64(root_id)
		mut m_tps := [16]mem.TypeId{}
		mut m_n := 0
		ok := extract_mapper_sources(c.store, mapper, unsafe { &m_tps[0] }, mut &m_n,
			0)
		if !ok {
			return h ^ prof_mix64(u64(mapper)) ^ u64(0x55aa_55aa_55aa_55aa)
		}
		h ^= prof_mix64(u64(m_n))
		for i in 0 .. m_n {
			tp := m_tps[i]
			mapped := c.store.map_type_param(mapper, tp)
			h = prof_mix64(h ^ (u64(tp) << 32) ^ u64(mapped))
		}
		return if h == 0 { u64(1) } else { h }
	}
}
