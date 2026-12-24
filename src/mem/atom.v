module mem

import math.bits
import strings
import sync
import sync.stdatomic

const atom_shard_bits = 6
const atom_shard_count = 1 << atom_shard_bits
const atom_shard_mask = u32(atom_shard_count - 1)
const atom_chunk_size = 65536
const atom_meta_segs = 26
const atom_max_chunks = 28

struct AtomMeta {
mut:
	chunk_idx u32
	offset    u32
	len       u32
	hash      u32
}

@[aligned: 64]
struct AtomShard {
mut:
	published_meta_len u64
	meta_segs          [26]&AtomMeta
	chunks             [28]&u8
	mu                 sync.RwMutex
	chunk_count        int
	active_chunk_cap   int
	chunk_used         int
	meta_len           int
	slots              &u32 = unsafe { nil }
	slot_cap           int
	mask               u32
	count              int
	grow               int
}

// AtomTable is a 64-shard concurrent string interner storing flat unmanaged C-heap
// byte chunks and u32 metadata (zero Boehm GC overhead). AtomId(0) is always "".
// Note: @[nocopy] omitted on AtomTable because V 0.5.3 rejects `&AtomTable = unsafe { nil }` defaults.
pub struct AtomTable {
mut:
	shards [64]AtomShard
}

// new_atom_table creates an empty lazily-initialized concurrent AtomTable.
@[must_use]
pub fn new_atom_table() &AtomTable {
	return &AtomTable{}
}

@[inline]
fn meta_seg_coords(local_idx u32) (int, int) {
	if local_idx < 64 {
		return 0, int(local_idx)
	}
	msb := bits.len_32(local_idx) - 1
	return msb - 5, int(local_idx ^ (u32(1) << msb))
}

fn (mut s AtomShard) init_lazy() {
	init_cap := 64
	s.meta_segs[0] = alloc_noscan_array[AtomMeta](64)
	s.meta_len = 1 // local_idx 0 reserved
	stdatomic.store_u64(&s.published_meta_len, 1)
	s.chunk_count = 0
	s.active_chunk_cap = 0
	s.slots = alloc_noscan_array[u32](init_cap)
	s.slot_cap = init_cap
	s.mask = u32(init_cap - 1)
	s.grow = (init_cap * 3) >> 2
}

// hash_bytes_32 computes a fast 32-bit hash over byte slices using 8-byte word loads.
@[direct_array_access; inline]
pub fn hash_bytes_32(data []u8) u32 {
	if data.len == 0 {
		return 0
	}
	return hash_ptr_32(unsafe { &u8(data.data) }, data.len)
}

// hash_ptr_32 computes a fast 32-bit hash over `n` bytes starting at `ptr`.
@[inline; noescape: 'ptr'; nonnull: 'ptr'; ignore_overflow]
pub fn hash_ptr_32(ptr &u8, n int) u32 {
	if n <= 0 {
		return 0
	}
	k1 := u64(0x2d35_8dcc_aa6c_78a5)
	k2 := u64(0x8bb8_4b93_962e_acc9)
	mut h := k1 ^ u64(n)
	mut a := u64(0)
	mut b := u64(0)
	if n > 16 {
		mut at := 0
		for at + 16 < n {
			mut w0 := u64(0)
			mut w1 := u64(0)
			unsafe {
				C.memcpy(&w0, ptr + at, 8)
				C.memcpy(&w1, ptr + at + 8, 8)
			}
			hi, lo := bits.mul_64(w0 ^ h, w1 ^ k2)
			h = lo ^ hi
			at += 16
		}
		unsafe {
			C.memcpy(&a, ptr + n - 16, 8)
			C.memcpy(&b, ptr + n - 8, 8)
		}
	} else if n >= 8 {
		unsafe {
			C.memcpy(&a, ptr, 8)
			C.memcpy(&b, ptr + n - 8, 8)
		}
	} else if n >= 4 {
		mut lo4 := u32(0)
		mut hi4 := u32(0)
		unsafe {
			C.memcpy(&lo4, ptr, 4)
			C.memcpy(&hi4, ptr + n - 4, 4)
		}
		a = u64(lo4)
		b = u64(hi4)
	} else {
		unsafe {
			a = (u64(ptr[0]) << 16) | (u64(ptr[n >> 1]) << 8) | u64(ptr[n - 1])
		}
	}
	hi2, lo2 := bits.mul_64(a ^ h, b ^ k2)
	mixed := lo2 ^ hi2
	return u32(mixed ^ (mixed >> 32))
}

// hash_string_32 computes a fast 32-bit hash over string `s`.
@[inline]
pub fn hash_string_32(s string) u32 {
	if s == '' {
		return 0
	}
	return hash_ptr_32(unsafe { &u8(s.str) }, s.len)
}

@[inline]
fn atom_shard_index(hash u32) int {
	return int((hash >> (32 - atom_shard_bits)) & atom_shard_mask)
}

@[inline]
fn make_atom_id(shard_idx int, local_idx u32) AtomId {
	return AtomId((local_idx << atom_shard_bits) | u32(shard_idx))
}

@[noescape: 'ptr'; nonnull: 'ptr']
fn (s &AtomShard) find_local_ptr(ptr &u8, len int, hash u32) u32 {
	if _unlikely_(s.count == 0 || s.slots == unsafe { nil }) {
		return 0
	}
	mut idx := (hash ^ (hash >> 16)) & s.mask
	for {
		local_idx := unsafe { s.slots[idx] }
		if local_idx == 0 {
			return 0
		}
		seg, off := meta_seg_coords(local_idx)
		meta := unsafe { s.meta_segs[seg][off] }
		if meta.hash == hash && int(meta.len) == len {
			chunk_ptr := unsafe { s.chunks[meta.chunk_idx] }
			if unsafe { C.memcmp(chunk_ptr + meta.offset, ptr, len) == 0 } {
				return local_idx
			}
		}
		idx = (idx + 1) & s.mask
	}
	return 0
}

fn (mut s AtomShard) rehash() {
	new_cap := s.slot_cap * 2
	old_slots := s.slots
	old_cap := s.slot_cap
	s.slots = alloc_noscan_array[u32](new_cap)
	s.slot_cap = new_cap
	s.mask = u32(new_cap - 1)
	s.grow = (new_cap * 3) >> 2
	for i in 0 .. old_cap {
		local_idx := unsafe { old_slots[i] }
		if local_idx != 0 {
			seg, off := meta_seg_coords(local_idx)
			h := unsafe { s.meta_segs[seg][off].hash }
			mut idx := (h ^ (h >> 16)) & s.mask
			for unsafe { s.slots[idx] } != 0 {
				idx = (idx + 1) & s.mask
			}
			unsafe {
				s.slots[idx] = local_idx
			}
		}
	}
	free_noscan(old_slots)
}

@[noescape: 'ptr'; nonnull: 'ptr']
fn (mut s AtomShard) insert_ptr(ptr &u8, len int, hash u32) u32 {
	if _unlikely_(s.slots == unsafe { nil }) {
		s.init_lazy()
	}
	if _unlikely_(s.count >= s.grow) {
		s.rehash()
	}
	// Allocate space in immutable chunks (+1 trailing NUL byte for safe zero-copy string view)
	need := len + 1
	if s.chunk_count == 0 || s.chunk_used + need > s.active_chunk_cap {
		if s.chunk_count >= atom_max_chunks {
			panic('AtomShard exceeded maximum chunk count')
		}
		base_cap := if s.chunk_count == 0 {
			4096
		} else if s.chunk_count == 1 {
			16384
		} else if s.chunk_count < 8 {
			atom_chunk_size
		} else {
			sh := s.chunk_count - 8
			c := atom_chunk_size << (if sh > 6 { 6 } else { sh })
			c
		}
		cap := if need > base_cap { need } else { base_cap }
		s.chunks[s.chunk_count] = alloc_noscan_array[u8](cap)
		s.active_chunk_cap = cap
		s.chunk_count++
		s.chunk_used = 0
	}
	chunk_idx := u32(s.chunk_count - 1)
	offset := u32(s.chunk_used)
	unsafe {
		dst := s.chunks[chunk_idx] + offset
		C.memcpy(dst, ptr, len)
		dst[len] = 0
	}
	s.chunk_used += need

	local_idx := u32(s.meta_len)
	seg, off := meta_seg_coords(local_idx)
	if _unlikely_(seg >= atom_meta_segs) {
		panic('AtomShard exceeded maximum atom capacity')
	}
	if _unlikely_(s.meta_segs[seg] == unsafe { nil }) {
		seg_cap := if seg == 0 { 64 } else { 1 << (seg + 5) }
		s.meta_segs[seg] = alloc_noscan_array[AtomMeta](seg_cap)
	}
	unsafe {
		s.meta_segs[seg][off] = AtomMeta{
			chunk_idx: chunk_idx
			offset:    offset
			len:       u32(len)
			hash:      hash
		}
	}
	s.meta_len++

	mut idx := (hash ^ (hash >> 16)) & s.mask
	for unsafe { s.slots[idx] } != 0 {
		idx = (idx + 1) & s.mask
	}
	unsafe {
		s.slots[idx] = local_idx
	}
	s.count++
	stdatomic.store_u64(&s.published_meta_len, u64(s.meta_len))
	return local_idx
}

// intern interns string `s` and returns its canonical AtomId.
pub fn (mut t AtomTable) intern(s string) AtomId {
	if s == '' {
		return empty_atom_id
	}
	return t.intern_ptr(unsafe { &u8(s.str) }, s.len)
}

// intern_bytes interns byte slice `data` and returns its canonical AtomId.
pub fn (mut t AtomTable) intern_bytes(data []u8) AtomId {
	if data.len == 0 {
		return empty_atom_id
	}
	return t.intern_ptr(unsafe { &u8(data.data) }, data.len)
}

// intern_ptr interns `len` bytes starting at `ptr` and returns its AtomId.
@[noescape: 'ptr'; nonnull: 'ptr']
pub fn (mut t AtomTable) intern_ptr(ptr &u8, len int) AtomId {
	if len <= 0 {
		return empty_atom_id
	}
	h := hash_ptr_32(ptr, len)
	return t.intern_ptr_with_hash(ptr, len, h)
}

// intern_with_hash interns `data` using precomputed `hash`.
pub fn (mut t AtomTable) intern_with_hash(data []u8, hash u32) AtomId {
	if data.len == 0 {
		return empty_atom_id
	}
	return t.intern_ptr_with_hash(unsafe { &u8(data.data) }, data.len, hash)
}

// intern_ptr_with_hash interns `len` bytes at `ptr` using precomputed `hash`.
@[noescape: 'ptr'; nonnull: 'ptr']
pub fn (mut t AtomTable) intern_ptr_with_hash(ptr &u8, len int, hash u32) AtomId {
	if len <= 0 {
		return empty_atom_id
	}
	s_idx := atom_shard_index(hash)
	// Skip rwlock acquisition if shard is still unpopulated; otherwise read-lock slots.
	if _likely_(stdatomic.load_u64(&t.shards[s_idx].published_meta_len) > 1) {
		t.shards[s_idx].mu.rlock()
		existing := t.shards[s_idx].find_local_ptr(ptr, len, hash)
		t.shards[s_idx].mu.runlock()
		if _likely_(existing != 0) {
			return make_atom_id(s_idx, existing)
		}
	}
	// Slow write path with double-check
	t.shards[s_idx].mu.lock()
	defer {
		t.shards[s_idx].mu.unlock()
	}
	existing2 := t.shards[s_idx].find_local_ptr(ptr, len, hash)
	if existing2 != 0 {
		return make_atom_id(s_idx, existing2)
	}
	local_idx := t.shards[s_idx].insert_ptr(ptr, len, hash)
	return make_atom_id(s_idx, local_idx)
}

// get looks up `s` without inserting, returning none if absent.
pub fn (mut t AtomTable) get(s string) ?AtomId {
	if s == '' {
		return empty_atom_id
	}
	return t.get_ptr(unsafe { &u8(s.str) }, s.len)
}

// get_bytes looks up byte slice `data` without inserting.
pub fn (mut t AtomTable) get_bytes(data []u8) ?AtomId {
	if data.len == 0 {
		return empty_atom_id
	}
	return t.get_ptr(unsafe { &u8(data.data) }, data.len)
}

// get_ptr looks up `len` bytes at `ptr` without inserting.
@[noescape: 'ptr'; nonnull: 'ptr']
pub fn (mut t AtomTable) get_ptr(ptr &u8, len int) ?AtomId {
	if len <= 0 {
		return empty_atom_id
	}
	h := hash_ptr_32(ptr, len)
	s_idx := atom_shard_index(h)
	if stdatomic.load_u64(&t.shards[s_idx].published_meta_len) <= 1 {
		return none
	}
	t.shards[s_idx].mu.rlock()
	local_idx := t.shards[s_idx].find_local_ptr(ptr, len, h)
	t.shards[s_idx].mu.runlock()
	if local_idx == 0 {
		return none
	}
	return make_atom_id(s_idx, local_idx)
}

@[inline]
fn (t &AtomTable) lookup_meta(id AtomId) (bool, AtomMeta, &u8) {
	if _unlikely_(id == empty_atom_id) {
		return false, AtomMeta{}, unsafe { nil }
	}
	s_idx := int(id & atom_shard_mask)
	local_idx := id >> atom_shard_bits
	pub_len := stdatomic.load_u64(&t.shards[s_idx].published_meta_len)
	if _unlikely_(local_idx == 0 || u64(local_idx) >= pub_len) {
		return false, AtomMeta{}, unsafe { nil }
	}
	seg, off := meta_seg_coords(local_idx)
	meta := unsafe { t.shards[s_idx].meta_segs[seg][off] }
	chunk_ptr := unsafe { t.shards[s_idx].chunks[meta.chunk_idx] }
	return true, meta, chunk_ptr
}

// text returns an owned copy of the interned atom string (safe past AtomTable.free()).
// Lock-free via release/acquire published_meta_len + immutable meta segments & byte chunks.
pub fn (t &AtomTable) text(id AtomId) string {
	ok, meta, chunk_ptr := t.lookup_meta(id)
	if !ok {
		return ''
	}
	n := int(meta.len)
	mut buf := unsafe { malloc_noscan(n + 1) }
	unsafe {
		C.memcpy(buf, chunk_ptr + meta.offset, n)
		buf[n] = 0
		return tos(buf, n)
	}
}

// text_view returns a zero-copy, zero-allocation view into the immutable atom chunk.
// Valid only while this AtomTable remains alive (must NOT outlive AtomTable.free()).
@[inline]
pub fn (t &AtomTable) text_view(id AtomId) string {
	ok, meta, chunk_ptr := t.lookup_meta(id)
	if !ok {
		return ''
	}
	return string{
		str:    unsafe { chunk_ptr + meta.offset }
		len:    int(meta.len)
		is_lit: 1
	}
}

// write_to appends the atom bytes directly to `sb` with zero string allocations.
@[inline]
pub fn (t &AtomTable) write_to(id AtomId, mut sb strings.Builder) {
	ok, meta, chunk_ptr := t.lookup_meta(id)
	if !ok {
		return
	}
	unsafe {
		sb.write_ptr(chunk_ptr + meta.offset, int(meta.len))
	}
}

// equals_str checks lock-free whether atom `id` matches string `s`.
@[inline]
pub fn (t &AtomTable) equals_str(id AtomId, s string) bool {
	if s == '' {
		return id == empty_atom_id
	}
	return t.equals_ptr(id, unsafe { &u8(s.str) }, s.len)
}

// equals_bytes checks lock-free whether atom `id` matches byte slice `data`.
pub fn (t &AtomTable) equals_bytes(id AtomId, data []u8) bool {
	if data.len == 0 {
		return id == empty_atom_id
	}
	return t.equals_ptr(id, unsafe { &u8(data.data) }, data.len)
}

// equals_ptr checks lock-free whether atom `id` equals `len` bytes at `ptr`.
@[noescape: 'ptr'; nonnull: 'ptr']
pub fn (t &AtomTable) equals_ptr(id AtomId, ptr &u8, len int) bool {
	if id == empty_atom_id {
		return len == 0
	}
	ok, meta, chunk_ptr := t.lookup_meta(id)
	if !ok || int(meta.len) != len {
		return false
	}
	return unsafe { C.memcmp(chunk_ptr + meta.offset, ptr, len) == 0 }
}

// hash_of returns the stored 32-bit hash of atom `id` lock-free.
@[inline]
pub fn (t &AtomTable) hash_of(id AtomId) u32 {
	ok, meta, _ := t.lookup_meta(id)
	if !ok {
		return 0
	}
	return meta.hash
}

// len_of returns the byte length of atom `id` lock-free.
@[inline]
pub fn (t &AtomTable) len_of(id AtomId) int {
	ok, meta, _ := t.lookup_meta(id)
	if !ok {
		return 0
	}
	return int(meta.len)
}

// count returns the total number of interned atoms across all shards.
pub fn (t &AtomTable) count() int {
	mut total := 0
	for i in 0 .. atom_shard_count {
		pub_len := stdatomic.load_u64(&t.shards[i].published_meta_len)
		if pub_len > 1 {
			total += int(pub_len - 1)
		}
	}
	return total
}

// free releases all unmanaged C-heap chunks, meta segments, and slot tables.
pub fn (mut t AtomTable) free() {
	for i in 0 .. atom_shard_count {
		t.shards[i].mu.lock()
		stdatomic.store_u64(&t.shards[i].published_meta_len, 0)
		for ci in 0 .. t.shards[i].chunk_count {
			free_noscan(t.shards[i].chunks[ci])
			t.shards[i].chunks[ci] = unsafe { nil }
		}
		for si in 0 .. atom_meta_segs {
			if t.shards[i].meta_segs[si] != unsafe { nil } {
				free_noscan(t.shards[i].meta_segs[si])
				t.shards[i].meta_segs[si] = unsafe { nil }
			}
		}
		free_noscan(t.shards[i].slots)
		t.shards[i].slots = unsafe { nil }
		t.shards[i].chunk_count = 0
		t.shards[i].active_chunk_cap = 0
		t.shards[i].chunk_used = 0
		t.shards[i].meta_len = 0
		t.shards[i].slot_cap = 0
		t.shards[i].count = 0
		t.shards[i].mu.unlock()
	}
}

// ============================================================================
// Per-thread NameCache: 4096 short (<=16B) + 2048 long (<=32B) slots
// Backed by unmanaged C.calloc (alloc_noscan_array) with C.memcpy 8-byte loads.
// ============================================================================

pub const name_cache_short_bits = 12
pub const name_cache_short_slots = 1 << name_cache_short_bits // 4096
pub const name_cache_short_mask = name_cache_short_slots - 1

pub const name_cache_long_bits = 11
pub const name_cache_long_slots = 1 << name_cache_long_bits // 2048
pub const name_cache_long_mask = name_cache_long_slots - 1

pub struct ShortNameSlot {
pub mut:
	lo   u64
	hi   u64
	atom AtomId
	kind u16
	len  u8
}

pub struct LongNameSlot {
pub mut:
	w0   u64
	w1   u64
	w2   u64
	w3   u64
	atom AtomId
	kind u16
	len  u16
}

pub struct NameCache {
pub mut:
	short []ShortNameSlot
	long  []LongNameSlot
}

// new_name_cache allocates a per-thread 4096-short / 2048-long NameCache on C heap.
@[must_use]
pub fn new_name_cache() NameCache {
	return NameCache{
		short: make_unmanaged_array[ShortNameSlot](name_cache_short_slots, name_cache_short_slots)
		long:  make_unmanaged_array[LongNameSlot](name_cache_long_slots, name_cache_long_slots)
	}
}

@[ignore_overflow; inline]
fn name_cache_index(lo u64, hi u64, bits_count u32) int {
	k1 := u64(0x9e37_79b9_7f4a_7c15)
	k2 := u64(0xc2b2_ae3d_27d4_eb4f)
	h := (lo ^ (hi * k2)) * k1
	return int(h >> (64 - bits_count))
}

// load_short_words reads up to 16 bytes from `buf[pos..pos+len]` as two u64 words.
@[direct_array_access; inline]
pub fn load_short_words(buf []u8, pos int, len int) (u64, u64) {
	mut lo := u64(0)
	mut hi := u64(0)
	if len <= 0 {
		return 0, 0
	}
	if _likely_(pos + 16 <= buf.len) {
		lo = load_u64_le(buf, pos)
		hi = load_u64_le(buf, pos + 8)
		if len < 8 {
			lo &= (u64(1) << (u64(len) * 8)) - 1
			hi = 0
		} else if len == 8 {
			hi = 0
		} else if len < 16 {
			hi &= (u64(1) << (u64(len - 8) * 8)) - 1
		}
		return lo, hi
	}
	if len <= 8 {
		unsafe {
			C.memcpy(&lo, &buf[pos], len)
		}
	} else {
		unsafe {
			C.memcpy(&lo, &buf[pos], 8)
			C.memcpy(&hi, &buf[pos + 8], len - 8)
		}
	}
	return lo, hi
}

// load_long_words reads up to 32 bytes from `buf[pos..pos+len]` as four u64 words.
@[direct_array_access; inline]
pub fn load_long_words(buf []u8, pos int, len int) (u64, u64, u64, u64) {
	mut w0 := u64(0)
	mut w1 := u64(0)
	mut w2 := u64(0)
	mut w3 := u64(0)
	if _likely_(pos + 32 <= buf.len) {
		w0 = load_u64_le(buf, pos)
		w1 = load_u64_le(buf, pos + 8)
		w2 = load_u64_le(buf, pos + 16)
		w3 = load_u64_le(buf, pos + 24)
		if len < 24 {
			if len > 16 {
				w2 &= (u64(1) << (u64(len - 16) * 8)) - 1
			} else {
				w2 = 0
			}
			w3 = 0
		} else if len == 24 {
			w3 = 0
		} else if len < 32 {
			w3 &= (u64(1) << (u64(len - 24) * 8)) - 1
		}
		return w0, w1, w2, w3
	}
	// Near buffer end: safe bounded copies
	unsafe {
		c0 := if len < 8 { len } else { 8 }
		C.memcpy(&w0, &buf[pos], c0)
		if len > 8 {
			c1 := if len - 8 < 8 { len - 8 } else { 8 }
			C.memcpy(&w1, &buf[pos + 8], c1)
		}
		if len > 16 {
			c2 := if len - 16 < 8 { len - 16 } else { 8 }
			C.memcpy(&w2, &buf[pos + 16], c2)
		}
		if len > 24 {
			c3 := if len - 24 < 8 { len - 24 } else { 8 }
			C.memcpy(&w3, &buf[pos + 24], c3)
		}
	}
	return w0, w1, w2, w3
}

// lookup_short probes the short-name slot matching `(lo, hi, len)`.
@[direct_array_access; inline]
pub fn (c &NameCache) lookup_short(lo u64, hi u64, len u8) (AtomId, u16, bool) {
	if c.short.len == 0 {
		return empty_atom_id, 0, false
	}
	idx := name_cache_index(lo, hi, name_cache_short_bits)
	slot := c.short[idx]
	if slot.len == len && ((slot.lo ^ lo) | (slot.hi ^ hi)) == 0 && slot.atom != empty_atom_id {
		return slot.atom, slot.kind, true
	}
	return empty_atom_id, 0, false
}

// insert_short populates the short-name slot for `(lo, hi, len)`.
@[direct_array_access; inline]
pub fn (mut c NameCache) insert_short(lo u64, hi u64, len u8, atom AtomId, kind u16) {
	if c.short.len == 0 {
		return
	}
	idx := name_cache_index(lo, hi, name_cache_short_bits)
	c.short[idx] = ShortNameSlot{
		lo:   lo
		hi:   hi
		atom: atom
		kind: kind
		len:  len
	}
}

// get_or_intern resolves `buf[pos..pos+len]` via thread-local cache or falls back to `table`.
@[direct_array_access]
pub fn (mut c NameCache) get_or_intern(mut table AtomTable, buf []u8, pos int, len int, kind_fn fn ([]u8) u16) (AtomId, u16) {
	if len <= 0 {
		return empty_atom_id, 0
	}
	if c.short.len == 0 {
		c.short = make_unmanaged_array[ShortNameSlot](name_cache_short_slots, name_cache_short_slots)
	}
	if c.long.len == 0 {
		c.long = make_unmanaged_array[LongNameSlot](name_cache_long_slots, name_cache_long_slots)
	}
	if len <= 16 {
		lo, hi := load_short_words(buf, pos, len)
		idx := name_cache_index(lo, hi, name_cache_short_bits)
		slot := c.short[idx]
		if _likely_(slot.len == u8(len) && ((slot.lo ^ lo) | (slot.hi ^ hi)) == 0
			&& slot.atom != empty_atom_id) {
			return slot.atom, slot.kind
		}
		ptr := unsafe { &u8(buf.data) + pos }
		atom := table.intern_ptr(ptr, len)
		kind := kind_fn(buf[pos..pos + len])
		c.short[idx] = ShortNameSlot{
			lo:   lo
			hi:   hi
			atom: atom
			kind: kind
			len:  u8(len)
		}
		return atom, kind
	}
	if len <= 32 {
		w0, w1, w2, w3 := load_long_words(buf, pos, len)
		mixed0 := w0 ^ ((w2 << 32) | (w2 >> 32))
		mixed1 := w1 ^ ((w3 << 32) | (w3 >> 32))
		idx := name_cache_index(mixed0, mixed1, name_cache_long_bits)
		slot := c.long[idx]
		if _likely_(slot.len == u16(len)
			&& ((slot.w0 ^ w0) | (slot.w1 ^ w1) | (slot.w2 ^ w2) | (slot.w3 ^ w3)) == 0
			&& slot.atom != empty_atom_id) {
			return slot.atom, slot.kind
		}
		ptr := unsafe { &u8(buf.data) + pos }
		atom := table.intern_ptr(ptr, len)
		kind := kind_fn(buf[pos..pos + len])
		c.long[idx] = LongNameSlot{
			w0:   w0
			w1:   w1
			w2:   w2
			w3:   w3
			atom: atom
			kind: kind
			len:  u16(len)
		}
		return atom, kind
	}
	// Very long (>32B): cache hash + check bytes against AtomTable
	ptr := unsafe { &u8(buf.data) + pos }
	h := hash_ptr_32(ptr, len)
	key := u64(h) | (u64(1) << 63)
	idx := name_cache_index(key, u64(len), name_cache_long_bits)
	slot := c.long[idx]
	if slot.len == 0xffff && slot.w0 == key && slot.w1 == u64(len) && slot.atom != empty_atom_id {
		if table.equals_ptr(slot.atom, ptr, len) {
			return slot.atom, slot.kind
		}
	}
	atom := table.intern_ptr_with_hash(ptr, len, h)
	kind := kind_fn(buf[pos..pos + len])
	c.long[idx] = LongNameSlot{
		w0:   key
		w1:   u64(len)
		w2:   0
		w3:   0
		atom: atom
		kind: kind
		len:  0xffff
	}
	return atom, kind
}

// reset zeroes all cached short and long name slots.
pub fn (mut c NameCache) reset() {
	unsafe {
		if c.short.len > 0 && c.short.data != nil {
			C.memset(c.short.data, 0, uint(c.short.len) * uint(sizeof(ShortNameSlot)))
		}
		if c.long.len > 0 && c.long.data != nil {
			C.memset(c.long.data, 0, uint(c.long.len) * uint(sizeof(LongNameSlot)))
		}
	}
}

// free releases the C-heap short and long slot tables.
pub fn (mut c NameCache) free() {
	free_unmanaged_array(mut c.short)
	free_unmanaged_array(mut c.long)
}
