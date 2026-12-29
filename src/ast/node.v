module ast

import math.bits as mbits
import mem

pub struct NodeListMeta {
pub:
	pos            i32
	end            i32
	start          u32
	len            u32
	modifier_flags ModifierFlags
}

// AstTree holds the flat 24-byte-header + u32-slot slab for all AST nodes,
// compact NodeList storage (0=nil, 1=empty), and string/atom references.
// Call freeze() after parsing to enforce strict post-parse immutability.
pub struct AstTree {
pub mut:
	pool            mem.NodeSlabPool
	list_metas      []NodeListMeta
	list_nodes      []mem.NodeId
	texts           []string
	atoms           &mem.AtomTable = unsafe { nil }
	next_id         u32            = 1
	frozen          bool
	unmanaged_lists bool
	init_text_cap   u16
}

pub fn new_ast_tree(initial_words int, atoms &mem.AtomTable) AstTree {
	return new_ast_tree_sized(initial_words, 64, 128, 16, atoms)
}

pub fn new_ast_tree_sized(initial_words int, initial_lists int, initial_list_nodes int, initial_texts int, atoms &mem.AtomTable) AstTree {
	mut t := AstTree{}
	init_ast_tree_sized_into(mut t, initial_words, initial_lists, initial_list_nodes,
		initial_texts, atoms)
	return t
}

@[noinline]
fn ast_tree_oom() {
	panic('AstTree: out of memory')
}

@[inline]
fn ast_alloc_noscan_raw(bytes uint) voidptr {
	sz := if bytes == 0 { uint(1) } else { bytes }
	ptr := unsafe { C.malloc(sz) }
	if _unlikely_(ptr == unsafe { nil }) {
		ast_tree_oom()
	}
	return ptr
}

@[noinline]
fn ast_default_atom_table() &mem.AtomTable {
	return mem.new_atom_table()
}

pub fn init_ast_tree_sized_into(mut t AstTree, initial_words int, initial_lists int, initial_list_nodes int, initial_texts int, atoms &mem.AtomTable) {
	// Parser passes est_words = len/2, est_lists = len/96 for .d.ts (ratio ~48)
	// vs est_words = len, est_lists = len/40 for .ts/.tsx (ratio ~40).
	// Require initial_words > 768 so <=768B .ts files (where est_lists=16 gives
	// ratio up to 48) are not misclassified as .d.ts.
	// Dense .d.ts files reach ~1.25x source bytes (2.5x est_words) and dense .ts
	// files (e.g. effect/matcher.ts, schedule.ts) reach ~2.55x; freeze() trims
	// any unused tail immediately post-parse so pre-parse headroom costs 0 final RSS.
	is_dts_hint := initial_words > 768 && initial_lists > 0
		&& initial_words >= initial_lists * 44
	cap_words := if is_dts_hint {
		if initial_words <= 4096 {
			initial_words * 3 + (initial_words >> 1)
		} else {
			initial_words * 2 + (initial_words >> 1)
		}
	} else if initial_words >= 256 {
		w := initial_words * 2 + (initial_words >> 1) + (initial_words >> 3)
		if w < 672 { 672 } else { w }
	} else if initial_words < 64 {
		64
	} else {
		initial_words
	}
	cap_metas := if is_dts_hint {
		m := initial_lists + (initial_lists >> 2)
		if m < 16 { 16 } else { m }
	} else {
		m := initial_lists + (initial_lists >> 1)
		if m < 20 { 20 } else { m }
	}
	cap_nodes := if is_dts_hint {
		n := initial_list_nodes + (initial_list_nodes >> 2)
		if n < 24 { 24 } else { n }
	} else {
		n := initial_list_nodes + (initial_list_nodes >> 1)
		if n < 24 { 24 } else { n }
	}
	raw_t := if is_dts_hint { int((u64(cap_words) * 205) >> 15) } else { cap_words >> 7 }
	est_t := if initial_texts > raw_t { initial_texts } else { raw_t }
	clamped_t := if est_t < 8 {
		u16(8)
	} else if est_t > 96 {
		u16(96)
	} else {
		u16(est_t)
	}
	metas_ptr := unsafe {
		&NodeListMeta(ast_alloc_noscan_raw(uint(cap_metas) * uint(sizeof(NodeListMeta))))
	}
	// Index 0 = nil list, Index 1 = empty list (zero start/len/flags, -1 pos/end)
	unsafe {
		q := &u64(metas_ptr)
		q[0] = u64(0xffffffff_ffffffff)
		q[1] = 0
		q[2] = 0
		q[3] = u64(0xffffffff_ffffffff)
		q[4] = 0
		q[5] = 0
	}
	nodes_ptr := unsafe {
		&mem.NodeId(ast_alloc_noscan_raw(uint(cap_nodes) * uint(sizeof(mem.NodeId))))
	}
	words_cap := if cap_words < 64 { 64 } else { cap_words }
	words_ptr := unsafe { &u32(ast_alloc_noscan_raw(uint(words_cap + 8) * 4)) }
	eff_atoms := if _likely_(!isnil(atoms)) {
		unsafe { atoms }
	} else {
		ast_default_atom_table()
	}
	unsafe {
		qw := &u64(words_ptr)
		qw[0] = 0
		qw[1] = 0
		qw[2] = 0
		mut ap := &array(&t.pool.words)
		ap.data = words_ptr
		ap.offset = 0
		ap.len = mem.node_header_words
		ap.cap = words_cap
		ap.element_size = 4
		ap.flags = .noscan_data
		t.pool.count = 0
		t.pool.unmanaged = true
		mut am := &array(&t.list_metas)
		am.data = metas_ptr
		am.offset = 0
		am.len = 2
		am.cap = cap_metas
		am.element_size = int(sizeof(NodeListMeta))
		am.flags = .nofree | .noscan_data
		mut an := &array(&t.list_nodes)
		an.data = nodes_ptr
		an.offset = 0
		an.len = 0
		an.cap = cap_nodes
		an.element_size = int(sizeof(mem.NodeId))
		an.flags = .nofree | .noscan_data
		mut at := &array(&t.texts)
		at.data = nil
		at.offset = 0
		at.len = 0
		at.cap = 0
		at.element_size = int(sizeof(string))
		at.flags = ArrayFlags(0)
	}
	t.atoms = eff_atoms
	t.next_id = 1
	t.frozen = false
	t.unmanaged_lists = true
	t.init_text_cap = clamped_t
}

@[inline]
fn je_bin_size(b uint) uint {
	if b <= 8 {
		return 8
	}
	if b <= 128 {
		return (b + 15) & ~uint(15)
	}
	v := u64(b - 1)
	msb := mbits.len_64(v) - 1
	step := uint(1) << (msb - 2)
	return uint((v + u64(step)) & ~u64(step - 1))
}

pub fn (mut t AstTree) freeze() {
	t.frozen = true
	if t.pool.unmanaged && t.pool.words.data != unsafe { nil }
		&& t.pool.words.cap > t.pool.words.len + 64 {
		mut a := unsafe { &array(&t.pool.words) }
		keep := if a.len > 0 { uint(a.len) } else { uint(1) }
		keep_bin := je_bin_size(keep * sizeof(u32))
		cap_bin := je_bin_size(uint(a.cap) * sizeof(u32))
		if keep_bin < cap_bin && (cap_bin - keep_bin) >= 1024 && keep_bin * 4 <= cap_bin * 3 {
			next := unsafe { C.realloc(a.data, keep * sizeof(u32)) }
			if next != unsafe { nil } {
				a.data = next
				a.cap = if a.len > 0 { a.len } else { 1 }
			}
		}
	}
	if t.unmanaged_lists {
		if t.list_metas.cap > t.list_metas.len + 8 && t.list_metas.data != unsafe { nil } {
			mut am := unsafe { &array(&t.list_metas) }
			keep_m := if am.len > 0 { uint(am.len) } else { uint(1) }
			keep_m_bin := je_bin_size(keep_m * sizeof(NodeListMeta))
			cap_m_bin := je_bin_size(uint(am.cap) * sizeof(NodeListMeta))
			if keep_m_bin < cap_m_bin && (cap_m_bin - keep_m_bin) >= 512 {
				next_m := unsafe { C.realloc(am.data, keep_m * sizeof(NodeListMeta)) }
				if next_m != unsafe { nil } {
					am.data = next_m
					am.cap = if am.len > 0 { am.len } else { 1 }
				}
			}
		}
		if t.list_nodes.data != unsafe { nil } {
			mut an := unsafe { &array(&t.list_nodes) }
			if t.list_nodes.len == 0 {
				mem.free_noscan(an.data)
				an.data = unsafe { nil }
				an.cap = 0
			} else if t.list_nodes.cap > t.list_nodes.len + 32 {
				keep_n_bin := je_bin_size(uint(an.len) * sizeof(mem.NodeId))
				cap_n_bin := je_bin_size(uint(an.cap) * sizeof(mem.NodeId))
				if keep_n_bin < cap_n_bin && (cap_n_bin - keep_n_bin) >= 512 {
					next_n := unsafe { C.realloc(an.data, uint(an.len) * sizeof(mem.NodeId)) }
					if next_n != unsafe { nil } {
						an.data = next_n
						an.cap = an.len
					}
				}
			}
		}
	}
	if t.texts.data != unsafe { nil } && unsafe { (&array(&t.texts)).flags.has(.nofree) }
		&& t.texts.cap > t.texts.len + 8 {
		mut at := unsafe { &array(&t.texts) }
		keep_t := if at.len > 0 { uint(at.len) } else { uint(1) }
		keep_t_bin := je_bin_size(keep_t * sizeof(string))
		cap_t_bin := je_bin_size(uint(at.cap) * sizeof(string))
		if keep_t_bin < cap_t_bin && (cap_t_bin - keep_t_bin) >= 512 {
			next_t := unsafe { C.realloc(at.data, keep_t * sizeof(string)) }
			if next_t != unsafe { nil } {
				at.data = next_t
				at.cap = if at.len > 0 { at.len } else { 1 }
			}
		}
	}
}

@[inline; noalloc]
pub fn (t &AstTree) is_frozen() bool {
	return t.frozen
}

@[inline; noalloc]
fn (t &AstTree) ensure_mutable() {
	if _unlikely_(t.frozen) {
		panic('ast: attempted to mutate frozen AstTree post-parse')
	}
}

@[noinline]
fn (mut t AstTree) grow_list_metas_cold() {
	mut a := unsafe { &array(&t.list_metas) }
	new_cap := if a.cap < 16 { 16 } else { a.cap * 2 }
	new_bytes := uint(new_cap) * sizeof(NodeListMeta)
	next := unsafe { C.realloc(a.data, new_bytes) }
	if _unlikely_(next == unsafe { nil }) {
		panic('AstTree: out of memory growing list_metas')
	}
	a.data = next
	a.cap = new_cap
}

@[inline]
fn (mut t AstTree) push_list_meta(meta NodeListMeta) mem.NodeListId {
	id := mem.NodeListId(t.list_metas.len)
	if !t.unmanaged_lists {
		t.list_metas << meta
		return id
	}
	mut a := unsafe { &array(&t.list_metas) }
	if _unlikely_(a.len >= a.cap) {
		t.grow_list_metas_cold()
	}
	unsafe {
		mut p := &NodeListMeta(a.data)
		p[a.len] = meta
	}
	a.len++
	return id
}

@[noinline]
fn (mut t AstTree) grow_list_nodes_cold(need int) {
	mut a := unsafe { &array(&t.list_nodes) }
	mut new_cap := if a.cap < 16 { 16 } else { a.cap * 2 }
	for new_cap < need {
		new_cap *= 2
	}
	new_bytes := uint(new_cap) * sizeof(mem.NodeId)
	next := unsafe { C.realloc(a.data, new_bytes) }
	if _unlikely_(next == unsafe { nil }) {
		panic('AstTree: out of memory growing list_nodes')
	}
	a.data = next
	a.cap = new_cap
}

@[inline]
fn (mut t AstTree) ensure_list_nodes_cap(need int) {
	a := unsafe { &array(&t.list_nodes) }
	if _unlikely_(need > a.cap) {
		t.grow_list_nodes_cold(need)
	}
}

@[inline]
fn (mut t AstTree) push_list_node_1(node mem.NodeId) u32 {
	start := u32(t.list_nodes.len)
	if !t.unmanaged_lists {
		t.list_nodes << node
		return start
	}
	t.ensure_list_nodes_cap(int(start) + 1)
	mut a := unsafe { &array(&t.list_nodes) }
	unsafe {
		mut p := &mem.NodeId(a.data)
		p[a.len] = node
	}
	a.len++
	return start
}

@[inline]
fn (mut t AstTree) push_list_nodes_ptr(nodes &mem.NodeId, count int) u32 {
	start := u32(t.list_nodes.len)
	if !t.unmanaged_lists {
		for i in 0 .. count {
			t.list_nodes << unsafe { nodes[i] }
		}
		return start
	}
	t.ensure_list_nodes_cap(int(start) + count)
	mut a := unsafe { &array(&t.list_nodes) }
	unsafe {
		mut dst := &mem.NodeId(a.data) + a.len
		if count <= 8 {
			match count {
				1 {
					dst[0] = nodes[0]
				}
				2 {
					dst[0] = nodes[0]
					dst[1] = nodes[1]
				}
				3 {
					dst[0] = nodes[0]
					dst[1] = nodes[1]
					dst[2] = nodes[2]
				}
				4 {
					dst[0] = nodes[0]
					dst[1] = nodes[1]
					dst[2] = nodes[2]
					dst[3] = nodes[3]
				}
				else {
					for i in 0 .. count {
						dst[i] = nodes[i]
					}
				}
			}
		} else {
			C.memcpy(dst, nodes, uint(count) * sizeof(mem.NodeId))
		}
	}
	a.len += count
	return start
}

// ── Allocation (parse / emit factory only) ────────────────────────────────────

@[direct_array_access; inline]
pub fn (mut t AstTree) alloc_node(kind SyntaxKind, bits u8, flags NodeFlags, pos i32, end i32) mem.NodeId {
	t.ensure_mutable()
	cls := kind_to_class[int(kind)]
	scount := int(class_slots[cls])
	nid := t.next_id
	t.next_id++
	w0 := u32(kind) | (u32(cls) << 16) | (u32(bits) << 24)
	pos_end := u64(u32(pos)) | (u64(u32(end)) << 32)
	return t.pool.alloc_node_packed(w0, flags, pos_end, nid, scount)
}

@[direct_array_access; inline]
pub fn (mut t AstTree) alloc_node_with_class(kind SyntaxKind, cls u8, bits u8, flags NodeFlags, pos i32, end i32) mem.NodeId {
	t.ensure_mutable()
	scount := int(class_slots[cls])
	nid := t.next_id
	t.next_id++
	w0 := u32(kind) | (u32(cls) << 16) | (u32(bits) << 24)
	pos_end := u64(u32(pos)) | (u64(u32(end)) << 32)
	return t.pool.alloc_node_packed(w0, flags, pos_end, nid, scount)
}

// alloc_identifier allocates an Identifier or PrivateIdentifier (class 1, slot 0 = atom) directly.
@[direct_array_access; inline]
pub fn (mut t AstTree) alloc_identifier(kind SyntaxKind, flags NodeFlags, pos i32, end i32, atom mem.AtomId) mem.NodeId {
	t.ensure_mutable()
	nid := t.next_id
	t.next_id++
	return t.pool.alloc_node_1slot(u16(kind), 1, nb_none, flags, mem.nil_node_id, pos, end,
		nid, u32(atom))
}

@[direct_array_access]
pub fn (mut t AstTree) alloc_list(nodes []mem.NodeId, pos i32, end i32, mod_flags ModifierFlags) mem.NodeListId {
	t.ensure_mutable()
	if nodes.len == 0 && pos < 0 && end < 0 && mod_flags == mf_none {
		return mem.empty_node_list_id
	}
	start := if nodes.len > 0 {
		t.push_list_nodes_ptr(&nodes[0], nodes.len)
	} else {
		u32(t.list_nodes.len)
	}
	return t.push_list_meta(NodeListMeta{
		pos:            pos
		end:            end
		start:          start
		len:            u32(nodes.len)
		modifier_flags: mod_flags
	})
}

@[direct_array_access; inline]
pub fn (mut t AstTree) alloc_empty_list(pos i32, end i32, mod_flags ModifierFlags) mem.NodeListId {
	t.ensure_mutable()
	if pos < 0 && end < 0 && mod_flags == mf_none {
		return mem.empty_node_list_id
	}
	return t.push_list_meta(NodeListMeta{
		pos:            pos
		end:            end
		start:          u32(t.list_nodes.len)
		len:            0
		modifier_flags: mod_flags
	})
}

@[direct_array_access; inline]
pub fn (mut t AstTree) alloc_list_1(node mem.NodeId, pos i32, end i32, mod_flags ModifierFlags) mem.NodeListId {
	t.ensure_mutable()
	start := t.push_list_node_1(node)
	return t.push_list_meta(NodeListMeta{
		pos:            pos
		end:            end
		start:          start
		len:            1
		modifier_flags: mod_flags
	})
}

@[direct_array_access]
pub fn (mut t AstTree) alloc_list_ptr(nodes &mem.NodeId, count int, pos i32, end i32, mod_flags ModifierFlags) mem.NodeListId {
	t.ensure_mutable()
	if count <= 0 {
		return t.alloc_empty_list(pos, end, mod_flags)
	}
	if count == 1 {
		return t.alloc_list_1(unsafe { nodes[0] }, pos, end, mod_flags)
	}
	start := t.push_list_nodes_ptr(nodes, count)
	return t.push_list_meta(NodeListMeta{
		pos:            pos
		end:            end
		start:          start
		len:            u32(count)
		modifier_flags: mod_flags
	})
}

@[noinline]
fn (mut t AstTree) add_text_managed_cold(s string) u32 {
	idx := u32(t.texts.len)
	t.texts << s
	return idx
}

@[noinline]
fn (mut t AstTree) add_text_init_noscan() {
	tcap := if t.init_text_cap > 0 { int(t.init_text_cap) } else { 16 }
	$if !gcboehm ? {
		ptr := mem.alloc_noscan_raw(uint(tcap) * uint(sizeof(string)))
		unsafe {
			mut p := &string(ptr)
			p[0] = ''
			t.texts = array{
				data:         ptr
				offset:       0
				len:          1
				cap:          tcap
				flags:        .nofree
				element_size: int(sizeof(string))
			}
		}
	} $else {
		t.texts = []string{cap: tcap}
		t.texts << ''
	}
}

@[noinline]
fn (mut t AstTree) add_text_grow_noscan() {
	mut a := unsafe { &array(&t.texts) }
	new_cap := a.cap * 2
	next := unsafe { C.realloc(a.data, uint(new_cap) * sizeof(string)) }
	if _unlikely_(next == unsafe { nil }) {
		panic('AstTree.add_text: out of memory')
	}
	a.data = next
	a.cap = new_cap
}

@[direct_array_access]
pub fn (mut t AstTree) add_text(s string) u32 {
	t.ensure_mutable()
	if s.len == 0 {
		return 0
	}
	if _unlikely_(t.texts.len == 0) {
		t.add_text_init_noscan()
	}
	idx := u32(t.texts.len)
	if _likely_(unsafe { (&array(&t.texts)).flags.has(.nofree) }) {
		mut a := unsafe { &array(&t.texts) }
		if _unlikely_(a.len >= a.cap) {
			t.add_text_grow_noscan()
		}
		unsafe {
			mut p := &string(a.data)
			p[a.len] = s
		}
		a.len++
		return idx
	}
	return t.add_text_managed_cold(s)
}

@[direct_array_access; inline]
pub fn (mut t AstTree) intern_atom(s string) mem.AtomId {
	t.ensure_mutable()
	return t.atoms.intern(s)
}

@[direct_array_access; inline]
pub fn (mut t AstTree) set_slot(id mem.NodeId, slot_idx int, val u32) {
	t.ensure_mutable()
	if id == mem.nil_node_id || slot_idx < 0 {
		return
	}
	t.pool.set_slot(id, slot_idx, val)
}

@[direct_array_access; inline]
pub fn (mut t AstTree) set_field(id mem.NodeId, row []i8, val u32) {
	t.ensure_mutable()
	if id == mem.nil_node_id {
		return
	}
	cls := t.class(id)
	idx := int(row[cls])
	if idx >= 0 {
		t.pool.set_slot(id, idx, val)
	}
}

@[direct_array_access; inline]
pub fn (mut t AstTree) set_field_row(id mem.NodeId, row &[113]i8, val u32) {
	t.ensure_mutable()
	if id == mem.nil_node_id {
		return
	}
	cls := t.class(id)
	idx := int((*row)[cls])
	if idx >= 0 {
		t.pool.set_slot(id, idx, val)
	}
}

@[direct_array_access; inline]
pub fn (mut t AstTree) set_flags(id mem.NodeId, flags NodeFlags) {
	t.ensure_mutable()
	if id == mem.nil_node_id {
		return
	}
	t.pool.set_flags(id, flags)
}

@[direct_array_access; inline]
pub fn (mut t AstTree) add_flags(id mem.NodeId, flags NodeFlags) {
	t.ensure_mutable()
	if id == mem.nil_node_id {
		return
	}
	t.pool.set_flags(id, t.pool.flags(id) | flags)
}

@[direct_array_access; inline]
pub fn (mut t AstTree) set_parent(id mem.NodeId, parent mem.NodeId) {
	t.ensure_mutable()
	if id == mem.nil_node_id {
		return
	}
	t.pool.set_parent(id, parent)
}

@[direct_array_access; inline]
pub fn (mut t AstTree) set_loc(id mem.NodeId, pos i32, end i32) {
	t.ensure_mutable()
	if id == mem.nil_node_id {
		return
	}
	t.pool.words[id + 3] = u32(pos)
	t.pool.words[id + 4] = u32(end)
}

@[direct_array_access; inline]
pub fn (mut t AstTree) set_bits(id mem.NodeId, bits u8) {
	t.ensure_mutable()
	if id == mem.nil_node_id {
		return
	}
	w0 := t.pool.words[id]
	t.pool.words[id] = (w0 & u32(0x00ff_ffff)) | (u32(bits) << 24)
}

// ── Read-only getters (safe post-freeze across concurrent M4/M5 workers) ──────

@[direct_array_access; inline]
pub fn (t &AstTree) kind(id mem.NodeId) SyntaxKind {
	if id == mem.nil_node_id {
		return .unknown
	}
	return unsafe { SyntaxKind(t.pool.kind(id)) }
}

@[direct_array_access; inline]
pub fn (t &AstTree) class(id mem.NodeId) u8 {
	if id == mem.nil_node_id {
		return 0
	}
	return u8((t.pool.words[id] >> 16) & 0xff)
}

@[direct_array_access; inline]
pub fn (t &AstTree) bits(id mem.NodeId) u8 {
	if id == mem.nil_node_id {
		return 0
	}
	return u8((t.pool.words[id] >> 24) & 0xff)
}

@[direct_array_access; inline]
pub fn (t &AstTree) has_bit(id mem.NodeId, bit u8) bool {
	return (t.bits(id) & bit) != 0
}

@[direct_array_access; inline]
pub fn (t &AstTree) flags(id mem.NodeId) NodeFlags {
	if id == mem.nil_node_id {
		return nf_none
	}
	return t.pool.flags(id)
}

@[direct_array_access; inline]
pub fn (t &AstTree) parent(id mem.NodeId) mem.NodeId {
	if id == mem.nil_node_id {
		return mem.nil_node_id
	}
	return t.pool.parent(id)
}

@[direct_array_access; inline]
pub fn (t &AstTree) pos(id mem.NodeId) i32 {
	if id == mem.nil_node_id {
		return -1
	}
	return i32(t.pool.words[id + 3])
}

@[direct_array_access; inline]
pub fn (t &AstTree) end(id mem.NodeId) i32 {
	if id == mem.nil_node_id {
		return -1
	}
	return i32(t.pool.words[id + 4])
}

@[direct_array_access; inline]
pub fn (t &AstTree) node_uid(id mem.NodeId) u32 {
	if id == mem.nil_node_id {
		return 0
	}
	return t.pool.words[id + 5]
}

@[direct_array_access; inline]
pub fn (t &AstTree) header(id mem.NodeId) mem.NodeHeader {
	return t.pool.get_header(id)
}

@[direct_array_access; inline]
pub fn (t &AstTree) node_is_missing(id mem.NodeId) bool {
	if id == mem.nil_node_id {
		return false
	}
	p := t.pos(id)
	e := t.end(id)
	return p == e && p >= 0 && t.kind(id) != .end_of_file
}

@[direct_array_access; inline]
pub fn (t &AstTree) slot(id mem.NodeId, slot_idx int) u32 {
	if id == mem.nil_node_id || slot_idx < 0 {
		return 0
	}
	return t.pool.get_slot(id, slot_idx)
}

@[direct_array_access; inline]
pub fn (t &AstTree) get_field(id mem.NodeId, row []i8) u32 {
	if id == mem.nil_node_id {
		return 0
	}
	cls := t.class(id)
	idx := int(row[cls])
	if idx < 0 {
		return 0
	}
	return t.pool.get_slot(id, idx)
}

@[direct_array_access; inline]
pub fn (t &AstTree) get_field_row(id mem.NodeId, row &[113]i8) u32 {
	if id == mem.nil_node_id {
		return 0
	}
	cls := t.class(id)
	idx := int((*row)[cls])
	if idx < 0 {
		return 0
	}
	return t.pool.get_slot(id, idx)
}

@[direct_array_access; inline]
pub fn (t &AstTree) get_node_field(id mem.NodeId, row []i8) mem.NodeId {
	return mem.NodeId(t.get_field(id, row))
}

@[direct_array_access; inline]
pub fn (t &AstTree) get_node_field_row(id mem.NodeId, row &[113]i8) mem.NodeId {
	return mem.NodeId(t.get_field_row(id, row))
}

@[direct_array_access; inline]
pub fn (t &AstTree) get_list_field(id mem.NodeId, row []i8) mem.NodeListId {
	return mem.NodeListId(t.get_field(id, row))
}

@[direct_array_access; inline]
pub fn (t &AstTree) get_list_field_row(id mem.NodeId, row &[113]i8) mem.NodeListId {
	return mem.NodeListId(t.get_field_row(id, row))
}

// ── NodeList accessors ────────────────────────────────────────────────────────

@[direct_array_access; inline; noalloc]
pub fn (t &AstTree) list_meta(list_id mem.NodeListId) NodeListMeta {
	if int(list_id) >= t.list_metas.len {
		return NodeListMeta{
			pos: -1
			end: -1
		}
	}
	return t.list_metas[list_id]
}

@[direct_array_access; inline; noalloc]
pub fn (t &AstTree) list_len(list_id mem.NodeListId) int {
	if list_id <= mem.empty_node_list_id || int(list_id) >= t.list_metas.len {
		return 0
	}
	return int(t.list_metas[list_id].len)
}

@[direct_array_access; inline; noalloc]
pub fn (t &AstTree) list_at(list_id mem.NodeListId, index int) mem.NodeId {
	if list_id <= mem.empty_node_list_id || int(list_id) >= t.list_metas.len {
		return mem.nil_node_id
	}
	meta := t.list_metas[list_id]
	if index < 0 || index >= int(meta.len) {
		return mem.nil_node_id
	}
	return t.list_nodes[int(meta.start) + index]
}

@[direct_array_access; inline]
pub fn (t &AstTree) list_slice(list_id mem.NodeListId) []mem.NodeId {
	if list_id <= mem.empty_node_list_id || int(list_id) >= t.list_metas.len {
		return []mem.NodeId{}
	}
	meta := t.list_metas[list_id]
	if meta.len == 0 {
		return []mem.NodeId{}
	}
	start := int(meta.start)
	return t.list_nodes[start..start + int(meta.len)]
}

@[direct_array_access; inline; noalloc]
pub fn (t &AstTree) list_modifier_flags(list_id mem.NodeListId) ModifierFlags {
	if list_id <= mem.empty_node_list_id || int(list_id) >= t.list_metas.len {
		return mf_none
	}
	return t.list_metas[list_id].modifier_flags
}

@[direct_array_access; inline]
pub fn (t &AstTree) modifier_flags_of(id mem.NodeId) ModifierFlags {
	if id == mem.nil_node_id {
		return mf_none
	}
	mods := t.get_list_field_row(id, &slot_modifiers)
	if mods <= mem.empty_node_list_id {
		return mf_none
	}
	return t.list_modifier_flags(mods)
}

// ── Text & Atom accessors ─────────────────────────────────────────────────────

@[direct_array_access; inline; noalloc]
pub fn (t &AstTree) text_by_idx(idx u32) string {
	if idx == 0 || int(idx) >= t.texts.len {
		return ''
	}
	return t.texts[idx]
}

@[direct_array_access; inline]
pub fn (t &AstTree) identifier_atom(id mem.NodeId) mem.AtomId {
	if id == mem.nil_node_id {
		return mem.empty_atom_id
	}
	return mem.AtomId(t.get_field_row(id, &slot_text))
}

// identifier_text_view returns a zero-copy string view of an identifier's atom text.
@[direct_array_access; inline]
pub fn (t &AstTree) identifier_text_view(id mem.NodeId) string {
	atom := t.identifier_atom(id)
	if atom == mem.empty_atom_id {
		return ''
	}
	return unsafe { t.atoms }.text_view(atom)
}

@[direct_array_access; inline]
pub fn (t &AstTree) identifier_text(id mem.NodeId) string {
	return t.identifier_text_view(id)
}

@[direct_array_access; inline]
pub fn (t &AstTree) literal_text(id mem.NodeId) string {
	if id == mem.nil_node_id {
		return ''
	}
	idx := t.get_field_row(id, &slot_text)
	return t.text_by_idx(idx)
}

@[direct_array_access; inline]
pub fn (t &AstTree) template_raw_text(id mem.NodeId) string {
	if id == mem.nil_node_id {
		return ''
	}
	idx := t.get_field_row(id, &slot_raw_text)
	return t.text_by_idx(idx)
}

// text_view_of returns a zero-copy view of a node's identifier, literal, or token text.
@[direct_array_access; inline]
pub fn (t &AstTree) text_view_of(id mem.NodeId) string {
	if id == mem.nil_node_id {
		return ''
	}
	k := t.kind(id)
	if k == .identifier || k == .private_identifier {
		return t.identifier_text_view(id)
	}
	if is_literal_kind(k) || is_template_token_kind(k) {
		return t.literal_text(id)
	}
	return token_to_string(k)
}

@[direct_array_access]
pub fn (t &AstTree) text_of(id mem.NodeId) string {
	return t.text_view_of(id)
}

// ── Common polymorphic slot helpers ───────────────────────────────────────────

@[inline]
pub fn (t &AstTree) name_of(id mem.NodeId) mem.NodeId {
	return t.get_node_field_row(id, &slot_name)
}

@[inline]
pub fn (t &AstTree) expression_of(id mem.NodeId) mem.NodeId {
	return t.get_node_field_row(id, &slot_expression)
}

@[inline]
pub fn (t &AstTree) type_of(id mem.NodeId) mem.NodeId {
	return t.get_node_field_row(id, &slot_type)
}

@[inline]
pub fn (t &AstTree) initializer_of(id mem.NodeId) mem.NodeId {
	return t.get_node_field_row(id, &slot_initializer)
}

@[inline]
pub fn (t &AstTree) body_of(id mem.NodeId) mem.NodeId {
	return t.get_node_field_row(id, &slot_body)
}

@[inline]
pub fn (t &AstTree) statements_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_statements)
}

@[inline]
pub fn (t &AstTree) modifiers_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_modifiers)
}

@[inline]
pub fn (t &AstTree) parameters_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_parameters)
}

@[inline]
pub fn (t &AstTree) type_parameters_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_type_parameters)
}

@[inline]
pub fn (t &AstTree) type_arguments_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_type_arguments)
}

@[inline]
pub fn (t &AstTree) arguments_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_arguments)
}

@[inline]
pub fn (t &AstTree) members_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_members)
}

@[inline]
pub fn (t &AstTree) elements_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_elements)
}

@[inline]
pub fn (t &AstTree) properties_of(id mem.NodeId) mem.NodeListId {
	return t.get_list_field_row(id, &slot_properties)
}

@[inline]
pub fn (t &AstTree) token_flags_of(id mem.NodeId) TokenFlags {
	return t.get_field_row(id, &slot_token_flags)
}

// ── Typed AST Node Views & as_* Accessors ─────────────────────────────────────

pub struct IdentifierView {
pub:
	id        mem.NodeId
	kind      SyntaxKind
	flags     NodeFlags
	pos       i32
	end       i32
	text_atom mem.AtomId
	text      string
}

pub fn (t &AstTree) as_identifier(id mem.NodeId) IdentifierView {
	return IdentifierView{
		id:        id
		kind:      t.kind(id)
		flags:     t.flags(id)
		pos:       t.pos(id)
		end:       t.end(id)
		text_atom: t.identifier_atom(id)
		text:      t.identifier_text(id)
	}
}

pub struct LiteralView {
pub:
	id             mem.NodeId
	kind           SyntaxKind
	flags          NodeFlags
	pos            i32
	end            i32
	text           string
	raw_text       string
	token_flags    TokenFlags
	template_flags TokenFlags
}

pub fn (t &AstTree) as_literal(id mem.NodeId) LiteralView {
	return LiteralView{
		id:             id
		kind:           t.kind(id)
		flags:          t.flags(id)
		pos:            t.pos(id)
		end:            t.end(id)
		text:           t.literal_text(id)
		raw_text:       t.template_raw_text(id)
		token_flags:    t.get_field_row(id, &slot_token_flags)
		template_flags: t.get_field_row(id, &slot_template_flags)
	}
}

pub struct SourceFileNodeView {
pub:
	id                mem.NodeId
	statements        mem.NodeListId
	end_of_file_token mem.NodeId
}

pub fn (t &AstTree) as_source_file(id mem.NodeId) SourceFileNodeView {
	return SourceFileNodeView{
		id:                id
		statements:        t.get_list_field_row(id, &slot_statements)
		end_of_file_token: t.get_node_field_row(id, &slot_end_of_file_token)
	}
}

pub struct FunctionDeclView {
pub:
	id              mem.NodeId
	kind            SyntaxKind
	modifiers       mem.NodeListId
	asterisk_token  mem.NodeId
	name            mem.NodeId
	type_parameters mem.NodeListId
	parameters      mem.NodeListId
	return_type     mem.NodeId
	full_signature  mem.NodeId
	body            mem.NodeId
}

pub fn (t &AstTree) as_function_decl(id mem.NodeId) FunctionDeclView {
	return FunctionDeclView{
		id:              id
		kind:            t.kind(id)
		modifiers:       t.get_list_field_row(id, &slot_modifiers)
		asterisk_token:  t.get_node_field_row(id, &slot_asterisk_token)
		name:            t.get_node_field_row(id, &slot_name)
		type_parameters: t.get_list_field_row(id, &slot_type_parameters)
		parameters:      t.get_list_field_row(id, &slot_parameters)
		return_type:     t.get_node_field_row(id, &slot_type)
		full_signature:  t.get_node_field_row(id, &slot_full_signature)
		body:            t.get_node_field_row(id, &slot_body)
	}
}

pub struct ArrowFunctionView {
pub:
	id                        mem.NodeId
	modifiers                 mem.NodeListId
	type_parameters           mem.NodeListId
	parameters                mem.NodeListId
	return_type               mem.NodeId
	full_signature            mem.NodeId
	equals_greater_than_token mem.NodeId
	body                      mem.NodeId
}

pub fn (t &AstTree) as_arrow_function(id mem.NodeId) ArrowFunctionView {
	return ArrowFunctionView{
		id:                        id
		modifiers:                 t.get_list_field_row(id, &slot_modifiers)
		type_parameters:           t.get_list_field_row(id, &slot_type_parameters)
		parameters:                t.get_list_field_row(id, &slot_parameters)
		return_type:               t.get_node_field_row(id, &slot_type)
		full_signature:            t.get_node_field_row(id, &slot_full_signature)
		equals_greater_than_token: t.get_node_field_row(id, &slot_equals_greater_than_token)
		body:                      t.get_node_field_row(id, &slot_body)
	}
}

pub struct ClassDeclView {
pub:
	id               mem.NodeId
	kind             SyntaxKind
	modifiers        mem.NodeListId
	name             mem.NodeId
	type_parameters  mem.NodeListId
	heritage_clauses mem.NodeListId
	members          mem.NodeListId
}

pub fn (t &AstTree) as_class_decl(id mem.NodeId) ClassDeclView {
	return ClassDeclView{
		id:               id
		kind:             t.kind(id)
		modifiers:        t.get_list_field_row(id, &slot_modifiers)
		name:             t.get_node_field_row(id, &slot_name)
		type_parameters:  t.get_list_field_row(id, &slot_type_parameters)
		heritage_clauses: t.get_list_field_row(id, &slot_heritage_clauses)
		members:          t.get_list_field_row(id, &slot_members)
	}
}

pub struct InterfaceDeclView {
pub:
	id               mem.NodeId
	modifiers        mem.NodeListId
	name             mem.NodeId
	type_parameters  mem.NodeListId
	heritage_clauses mem.NodeListId
	members          mem.NodeListId
}

pub fn (t &AstTree) as_interface_decl(id mem.NodeId) InterfaceDeclView {
	return InterfaceDeclView{
		id:               id
		modifiers:        t.get_list_field_row(id, &slot_modifiers)
		name:             t.get_node_field_row(id, &slot_name)
		type_parameters:  t.get_list_field_row(id, &slot_type_parameters)
		heritage_clauses: t.get_list_field_row(id, &slot_heritage_clauses)
		members:          t.get_list_field_row(id, &slot_members)
	}
}

pub struct TypeAliasDeclView {
pub:
	id              mem.NodeId
	modifiers       mem.NodeListId
	name            mem.NodeId
	type_parameters mem.NodeListId
	type_node       mem.NodeId
}

pub fn (t &AstTree) as_type_alias_decl(id mem.NodeId) TypeAliasDeclView {
	return TypeAliasDeclView{
		id:              id
		modifiers:       t.get_list_field_row(id, &slot_modifiers)
		name:            t.get_node_field_row(id, &slot_name)
		type_parameters: t.get_list_field_row(id, &slot_type_parameters)
		type_node:       t.get_node_field_row(id, &slot_type)
	}
}

pub struct EnumDeclView {
pub:
	id        mem.NodeId
	modifiers mem.NodeListId
	name      mem.NodeId
	members   mem.NodeListId
}

pub fn (t &AstTree) as_enum_decl(id mem.NodeId) EnumDeclView {
	return EnumDeclView{
		id:        id
		modifiers: t.get_list_field_row(id, &slot_modifiers)
		name:      t.get_node_field_row(id, &slot_name)
		members:   t.get_list_field_row(id, &slot_members)
	}
}

pub struct VariableDeclView {
pub:
	id                mem.NodeId
	name              mem.NodeId
	exclamation_token mem.NodeId
	type_node         mem.NodeId
	initializer       mem.NodeId
}

pub fn (t &AstTree) as_variable_decl(id mem.NodeId) VariableDeclView {
	return VariableDeclView{
		id:                id
		name:              t.get_node_field_row(id, &slot_name)
		exclamation_token: t.get_node_field_row(id, &slot_exclamation_token)
		type_node:         t.get_node_field_row(id, &slot_type)
		initializer:       t.get_node_field_row(id, &slot_initializer)
	}
}

pub struct VariableDeclListView {
pub:
	id           mem.NodeId
	flags        NodeFlags
	declarations mem.NodeListId
}

pub fn (t &AstTree) as_variable_decl_list(id mem.NodeId) VariableDeclListView {
	return VariableDeclListView{
		id:           id
		flags:        t.flags(id)
		declarations: t.get_list_field_row(id, &slot_declarations)
	}
}

pub struct ParameterDeclView {
pub:
	id                mem.NodeId
	modifiers         mem.NodeListId
	dot_dot_dot_token mem.NodeId
	name              mem.NodeId
	question_token    mem.NodeId
	type_node         mem.NodeId
	initializer       mem.NodeId
}

pub fn (t &AstTree) as_parameter_decl(id mem.NodeId) ParameterDeclView {
	return ParameterDeclView{
		id:                id
		modifiers:         t.get_list_field_row(id, &slot_modifiers)
		dot_dot_dot_token: t.get_node_field_row(id, &slot_dot_dot_dot_token)
		name:              t.get_node_field_row(id, &slot_name)
		question_token:    t.get_node_field_row(id, &slot_question_token)
		type_node:         t.get_node_field_row(id, &slot_type)
		initializer:       t.get_node_field_row(id, &slot_initializer)
	}
}

pub struct PropertyDeclView {
pub:
	id            mem.NodeId
	modifiers     mem.NodeListId
	name          mem.NodeId
	postfix_token mem.NodeId
	type_node     mem.NodeId
	initializer   mem.NodeId
}

pub fn (t &AstTree) as_property_decl(id mem.NodeId) PropertyDeclView {
	return PropertyDeclView{
		id:            id
		modifiers:     t.get_list_field_row(id, &slot_modifiers)
		name:          t.get_node_field_row(id, &slot_name)
		postfix_token: t.get_node_field_row(id, &slot_postfix_token)
		type_node:     t.get_node_field_row(id, &slot_type)
		initializer:   t.get_node_field_row(id, &slot_initializer)
	}
}

pub struct BinaryExprView {
pub:
	id             mem.NodeId
	modifiers      mem.NodeListId
	left           mem.NodeId
	operator_token mem.NodeId
	type_node      mem.NodeId
	right          mem.NodeId
}

pub fn (t &AstTree) as_binary_expr(id mem.NodeId) BinaryExprView {
	return BinaryExprView{
		id:             id
		modifiers:      t.get_list_field_row(id, &slot_modifiers)
		left:           t.get_node_field_row(id, &slot_left)
		operator_token: t.get_node_field_row(id, &slot_operator_token)
		type_node:      t.get_node_field_row(id, &slot_type)
		right:          t.get_node_field_row(id, &slot_right)
	}
}

pub struct CallExprView {
pub:
	id                 mem.NodeId
	expression         mem.NodeId
	question_dot_token mem.NodeId
	type_arguments     mem.NodeListId
	arguments          mem.NodeListId
}

pub fn (t &AstTree) as_call_expr(id mem.NodeId) CallExprView {
	return CallExprView{
		id:                 id
		expression:         t.get_node_field_row(id, &slot_expression)
		question_dot_token: t.get_node_field_row(id, &slot_question_dot_token)
		type_arguments:     t.get_list_field_row(id, &slot_type_arguments)
		arguments:          t.get_list_field_row(id, &slot_arguments)
	}
}

pub struct PropertyAccessExprView {
pub:
	id                 mem.NodeId
	expression         mem.NodeId
	question_dot_token mem.NodeId
	name               mem.NodeId
}

pub fn (t &AstTree) as_property_access_expr(id mem.NodeId) PropertyAccessExprView {
	return PropertyAccessExprView{
		id:                 id
		expression:         t.get_node_field_row(id, &slot_expression)
		question_dot_token: t.get_node_field_row(id, &slot_question_dot_token)
		name:               t.get_node_field_row(id, &slot_name)
	}
}

pub struct ElementAccessExprView {
pub:
	id                  mem.NodeId
	expression          mem.NodeId
	question_dot_token  mem.NodeId
	argument_expression mem.NodeId
}

pub fn (t &AstTree) as_element_access_expr(id mem.NodeId) ElementAccessExprView {
	return ElementAccessExprView{
		id:                  id
		expression:          t.get_node_field_row(id, &slot_expression)
		question_dot_token:  t.get_node_field_row(id, &slot_question_dot_token)
		argument_expression: t.get_node_field_row(id, &slot_argument_expression)
	}
}

pub struct TypeReferenceView {
pub:
	id             mem.NodeId
	type_name      mem.NodeId
	type_arguments mem.NodeListId
}

pub fn (t &AstTree) as_type_reference(id mem.NodeId) TypeReferenceView {
	return TypeReferenceView{
		id:             id
		type_name:      t.get_node_field_row(id, &slot_type_name)
		type_arguments: t.get_list_field_row(id, &slot_type_arguments)
	}
}

pub struct ImportDeclView {
pub:
	id               mem.NodeId
	modifiers        mem.NodeListId
	import_clause    mem.NodeId
	module_specifier mem.NodeId
	attributes       mem.NodeId
}

pub fn (t &AstTree) as_import_decl(id mem.NodeId) ImportDeclView {
	return ImportDeclView{
		id:               id
		modifiers:        t.get_list_field_row(id, &slot_modifiers)
		import_clause:    t.get_node_field_row(id, &slot_import_clause)
		module_specifier: t.get_node_field_row(id, &slot_module_specifier)
		attributes:       t.get_node_field_row(id, &slot_attributes)
	}
}

pub struct ImportClauseView {
pub:
	id             mem.NodeId
	phase_modifier SyntaxKind
	name           mem.NodeId
	named_bindings mem.NodeId
}

pub fn (t &AstTree) as_import_clause(id mem.NodeId) ImportClauseView {
	pm := t.get_field_row(id, &slot_phase_modifier)
	return ImportClauseView{
		id:             id
		phase_modifier: unsafe { SyntaxKind(u16(pm)) }
		name:           t.get_node_field_row(id, &slot_name)
		named_bindings: t.get_node_field_row(id, &slot_named_bindings)
	}
}

pub struct ExportDeclView {
pub:
	id               mem.NodeId
	modifiers        mem.NodeListId
	is_type_only     bool
	export_clause    mem.NodeId
	module_specifier mem.NodeId
	attributes       mem.NodeId
}

pub fn (t &AstTree) as_export_decl(id mem.NodeId) ExportDeclView {
	return ExportDeclView{
		id:               id
		modifiers:        t.get_list_field_row(id, &slot_modifiers)
		is_type_only:     t.has_bit(id, nb_is_type_only)
		export_clause:    t.get_node_field_row(id, &slot_export_clause)
		module_specifier: t.get_node_field_row(id, &slot_module_specifier)
		attributes:       t.get_node_field_row(id, &slot_attributes)
	}
}

pub struct JsxElementView {
pub:
	id              mem.NodeId
	opening_element mem.NodeId
	children        mem.NodeListId
	closing_element mem.NodeId
}

pub fn (t &AstTree) as_jsx_element(id mem.NodeId) JsxElementView {
	return JsxElementView{
		id:              id
		opening_element: t.get_node_field_row(id, &slot_opening_element)
		children:        t.get_list_field_row(id, &slot_children)
		closing_element: t.get_node_field_row(id, &slot_closing_element)
	}
}

pub fn (mut t AstTree) free() {
	t.pool.free()
	if t.unmanaged_lists {
		mem.free_noscan(t.list_metas.data)
		mem.free_noscan(t.list_nodes.data)
		unsafe {
			C.memset(&t.list_metas, 0, sizeof([]NodeListMeta))
			C.memset(&t.list_nodes, 0, sizeof([]mem.NodeId))
		}
		t.unmanaged_lists = false
	} else {
		unsafe {
			if t.list_metas.data != nil {
				t.list_metas.free()
			}
			if t.list_nodes.data != nil {
				t.list_nodes.free()
			}
			C.memset(&t.list_metas, 0, sizeof([]NodeListMeta))
			C.memset(&t.list_nodes, 0, sizeof([]mem.NodeId))
		}
	}
	if t.texts.data != unsafe { nil } {
		if unsafe { (&array(&t.texts)).flags.has(.nofree) } {
			mem.free_noscan(t.texts.data)
		} else {
			unsafe {
				t.texts.free()
			}
		}
	}
	unsafe {
		C.memset(&t.texts, 0, sizeof([]string))
	}
	t.atoms = unsafe { nil }
	t.next_id = 0
	t.frozen = false
}
