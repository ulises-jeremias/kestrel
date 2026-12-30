module mem

import math.bits
import strings

const atom_shard_bits = 7
const atom_shard_count = 1 << atom_shard_bits
const atom_shard_mask = u32(atom_shard_count - 1)
const atom_chunk_size = 16384
const atom_meta_segs = 20
const atom_max_chunks = 28
const atom_max_slot_gens = 30
const atom_preseed_base_local = u32(5) // local_idx >= 5 => AtomId >= 640 (> 384 > 256)
const ascii_num_atom_base = u32(257)
const ascii_num_atom_end = u32(257 + 128) // 385 (< 640 dynamic floor)

const ascii_num_atom_texts = [
	'0',
	'1',
	'2',
	'3',
	'4',
	'5',
	'6',
	'7',
	'8',
	'9',
	'10',
	'11',
	'12',
	'13',
	'14',
	'15',
	'16',
	'17',
	'18',
	'19',
	'20',
	'21',
	'22',
	'23',
	'24',
	'25',
	'26',
	'27',
	'28',
	'29',
	'30',
	'31',
	'32',
	'33',
	'34',
	'35',
	'36',
	'37',
	'38',
	'39',
	'40',
	'41',
	'42',
	'43',
	'44',
	'45',
	'46',
	'47',
	'48',
	'49',
	'50',
	'51',
	'52',
	'53',
	'54',
	'55',
	'56',
	'57',
	'58',
	'59',
	'60',
	'61',
	'62',
	'63',
	'64',
	'65',
	'66',
	'67',
	'68',
	'69',
	'70',
	'71',
	'72',
	'73',
	'74',
	'75',
	'76',
	'77',
	'78',
	'79',
	'80',
	'81',
	'82',
	'83',
	'84',
	'85',
	'86',
	'87',
	'88',
	'89',
	'90',
	'91',
	'92',
	'93',
	'94',
	'95',
	'96',
	'97',
	'98',
	'99',
	'100',
	'101',
	'102',
	'103',
	'104',
	'105',
	'106',
	'107',
	'108',
	'109',
	'110',
	'111',
	'112',
	'113',
	'114',
	'115',
	'116',
	'117',
	'118',
	'119',
	'120',
	'121',
	'122',
	'123',
	'124',
	'125',
	'126',
	'127',
]!

// Well-known TypeScript / JavaScript / DOM identifiers reserved at fixed AtomId 1..N (<= 256)
// when AtomTable.preseed_well_known_atoms() or new_preseeded_atom_table() is opted into.
const well_known_atom_texts = [
	'', // 0: empty_atom_id
	// 1..38: common single-char identifiers and generic type parameters
	'a',
	'b',
	'c',
	'd',
	'e',
	'f',
	'g',
	'h',
	'i',
	'j',
	'k',
	'l',
	'm',
	'n',
	'o',
	'p',
	'q',
	'r',
	's',
	't',
	'u',
	'v',
	'w',
	'x',
	'y',
	'z',
	'T',
	'K',
	'V',
	'U',
	'R',
	'P',
	'A',
	'B',
	'E',
	'S',
	'N',
	'O',
	// 39..112: TS/JS keywords, primitives, contextual keywords
	'any',
	'unknown',
	'never',
	'void',
	'undefined',
	'null',
	'boolean',
	'number',
	'string',
	'symbol',
	'bigint',
	'object',
	'true',
	'false',
	'this',
	'super',
	'new',
	'delete',
	'typeof',
	'instanceof',
	'in',
	'of',
	'if',
	'else',
	'for',
	'while',
	'do',
	'switch',
	'case',
	'default',
	'break',
	'continue',
	'return',
	'throw',
	'try',
	'catch',
	'finally',
	'const',
	'let',
	'var',
	'function',
	'class',
	'interface',
	'type',
	'enum',
	'namespace',
	'module',
	'declare',
	'export',
	'import',
	'from',
	'as',
	'extends',
	'implements',
	'public',
	'private',
	'protected',
	'readonly',
	'static',
	'abstract',
	'override',
	'async',
	'await',
	'yield',
	'keyof',
	'infer',
	'is',
	'asserts',
	'satisfies',
	'out',
	'accessor',
	'using',
	'get',
	'set',
	'constructor',
	'prototype',
	'arguments',
	// 113..240: built-in types, lib.es5/es2015+, and high-frequency property names
	'Object',
	'Function',
	'Array',
	'String',
	'Number',
	'Boolean',
	'Symbol',
	'BigInt',
	'Error',
	'TypeError',
	'RangeError',
	'SyntaxError',
	'ReferenceError',
	'RegExp',
	'Date',
	'Math',
	'JSON',
	'Promise',
	'PromiseLike',
	'ArrayLike',
	'ReadonlyArray',
	'Readonly',
	'Partial',
	'Required',
	'Pick',
	'Omit',
	'Record',
	'Exclude',
	'Extract',
	'NonNullable',
	'Parameters',
	'ConstructorParameters',
	'ReturnType',
	'InstanceType',
	'ThisParameterType',
	'OmitThisParameter',
	'ThisType',
	'Awaited',
	'Uppercase',
	'Lowercase',
	'Capitalize',
	'Uncapitalize',
	'NoInfer',
	'Map',
	'Set',
	'WeakMap',
	'WeakSet',
	'ReadonlyMap',
	'ReadonlySet',
	'Iterable',
	'Iterator',
	'IterableIterator',
	'AsyncIterable',
	'AsyncIterator',
	'AsyncIterableIterator',
	'Generator',
	'AsyncGenerator',
	'IteratorResult',
	'IteratorYieldResult',
	'IteratorReturnResult',
	'PropertyKey',
	'PropertyDescriptor',
	'PropertyDescriptorMap',
	'TemplateStringsArray',
	'ArrayBuffer',
	'ArrayBufferLike',
	'ArrayBufferView',
	'SharedArrayBuffer',
	'DataView',
	'Uint8Array',
	'Int32Array',
	'Float64Array',
	'length',
	'toString',
	'valueOf',
	'hasOwnProperty',
	'toLocaleString',
	'value',
	'done',
	'next',
	'name',
	'message',
	'stack',
	'cause',
	'code',
	'key',
	'index',
	'count',
	'size',
	'data',
	'id',
	'kind',
	'result',
	'error',
	'err',
	'res',
	'req',
	'ctx',
	'env',
	'opts',
	'options',
	'config',
	'params',
	'args',
	'props',
	'state',
	'children',
	'ref',
	'target',
	'currentTarget',
	'event',
	'then',
	'resolve',
	'reject',
	'push',
	'pop',
	'slice',
	'concat',
	'join',
	'map',
	'filter',
	'reduce',
	'forEach',
	'find',
	'some',
	'every',
	'includes',
	'indexOf',
	'keys',
	'values',
	'entries',
	'has',
	'add',
	'clear',
	'apply',
	'call',
	'bind',
	'create',
	'assign',
	'isArray',
	'parse',
]!

struct AtomMeta {
mut:
	ptr  &u8 = unsafe { nil }
	len  u32
	hash u32
}

struct AtomSlotTable {
mut:
	mask u32
	cap  u32
	grow u32
	pad  u32
}

@[inline]
fn (t &AtomSlotTable) slots_ptr() &u64 {
	return unsafe { &u64(&u8(t) + 16) }
}

struct AtomShardCold {
mut:
	chunks           [atom_max_chunks]&u8
	chunk_caps       [atom_max_chunks]int
	slot_tables      [atom_max_slot_gens]&AtomSlotTable
	slot_gen         int
	chunk_count      int
	active_chunk_cap int
	chunk_used       int
	meta_len         int
	count            int
	base_local_idx   u32
}

@[aligned: 64]
struct AtomShard {
mut:
	// Cache line 0 (64 B): cur_slot_table + published_meta_len + preseeded_count + meta_segs[0..4]
	cur_slot_table     u64 // atomic pointer (&AtomSlotTable)
	published_meta_len u64
	preseeded_count    u32
	pad0               u32
	meta_segs          [atom_meta_segs]&AtomMeta
	published_count    u64
	cold               &AtomShardCold = unsafe { nil }
	spin_lock          u32
}

// AtomTable is a 128-shard concurrent string interner storing flat unmanaged C-heap
// byte chunks and u32 metadata (zero Boehm GC overhead). AtomId(0) is always "".
// Lock-free on all lookups and intern hits via release/acquire slot-table & meta publication.
@[nocopy]
pub struct AtomTable {
mut:
	shards          [atom_shard_count]AtomShard
	preseeded_count u32
}

// new_atom_table creates an empty lazily-initialized concurrent AtomTable.
@[must_use]
pub fn new_atom_table() &AtomTable {
	return &AtomTable{}
}

// new_preseeded_atom_table creates an AtomTable pre-seeded with well-known TS/JS identifiers
// at fixed base AtomIds 1..well_known_atom_count().
@[must_use]
pub fn new_preseeded_atom_table() &AtomTable {
	mut t := &AtomTable{}
	t.preseed_well_known_atoms()
	return t
}

pub const well_known_arguments_atom_id = AtomId(115)

// well_known_atom_count returns the number of fixed well-known atoms (excluding empty_atom_id=0).
@[inline; noalloc]
pub fn well_known_atom_count() int {
	return well_known_atom_texts.len - 1
}

// allocated_bytes returns exact unmanaged bytes held across all AtomTable shards.
pub fn (t &AtomTable) allocated_bytes() u64 {
	mut total := u64(sizeof(AtomTable))
	for si in 0 .. atom_shard_count {
		sh := unsafe { &t.shards[si] }
		if isnil(sh.cold) {
			continue
		}
		c := sh.cold
		total += u64(sizeof(AtomShardCold))
		for ci in 0 .. c.chunk_count {
			total += u64(c.chunk_caps[ci])
		}
		if !isnil(sh.meta_segs[0]) {
			total += u64(64) * u64(sizeof(AtomMeta))
		}
		for seg in 1 .. atom_meta_segs {
			if isnil(sh.meta_segs[seg]) {
				break
			}
			total += u64(1 << (seg + 5)) * u64(sizeof(AtomMeta))
		}
		for gi in 0 .. c.slot_gen + 1 {
			st := c.slot_tables[gi]
			if !isnil(st) {
				total += u64(sizeof(AtomSlotTable)) + u64(st.cap) * u64(sizeof(u64))
			}
		}
	}
	return total
}

// well_known_atom_text returns the static text for fixed well-known AtomId `id`, or ''.
@[direct_array_access; inline; noalloc]
pub fn well_known_atom_text(id AtomId) string {
	if id == empty_atom_id || int(id) >= well_known_atom_texts.len {
		return ''
	}
	return well_known_atom_texts[id]
}

// well_known_atom_hash returns the 32-bit hash for fixed well-known AtomId `id`, or 0.
@[direct_array_access; inline]
pub fn well_known_atom_hash(id AtomId) u32 {
	if id == empty_atom_id || int(id) >= well_known_atom_texts.len {
		return 0
	}
	return hash_string_32(well_known_atom_texts[id])
}

// lookup_well_known_atom returns the fixed AtomId if `s` is a well-known atom, or none.
pub fn lookup_well_known_atom(s string) ?AtomId {
	if s == '' {
		return empty_atom_id
	}
	for i in 1 .. well_known_atom_texts.len {
		if well_known_atom_texts[i] == s {
			return AtomId(i)
		}
	}
	return none
}

// is_preseeded reports whether well-known fixed base atom IDs are active on this table.
@[inline; noalloc]
pub fn (t &AtomTable) is_preseeded() bool {
	return t.preseeded_count > 0
}

// preseeded_atom_count returns the number of active fixed base atoms (0 if not preseeded).
@[inline; noalloc]
pub fn (t &AtomTable) preseeded_atom_count() int {
	return int(t.preseeded_count)
}

@[inline]
fn meta_seg_coords(local_idx u32) (int, int) {
	if local_idx < 64 {
		return 0, int(local_idx)
	}
	msb := bits.len_32(local_idx) - 1
	return msb - 5, int(local_idx ^ (u32(1) << msb))
}

fn new_atom_slot_table(cap int) &AtomSlotTable {
	total_bytes := uint(16) + uint(cap) * uint(sizeof(u64))
	raw := alloc_noscan_raw(total_bytes)
	unsafe {
		C.memset(raw, 0, total_bytes)
	}
	mut tbl := unsafe { &AtomSlotTable(raw) }
	tbl.mask = u32(cap - 1)
	tbl.cap = u32(cap)
	tbl.grow = u32((cap * 5) >> 3)
	return tbl
}

@[inline]
fn (mut s AtomShard) ensure_cold() &AtomShardCold {
	if _unlikely_(isnil(s.cold)) {
		s.cold = alloc_noscan_item[AtomShardCold]()
	}
	return s.cold
}

fn (mut s AtomShard) ensure_slot_table(base_local u32) &AtomSlotTable {
	mut c := s.ensure_cold()
	if isnil(c.slot_tables[0]) {
		tbl := new_atom_slot_table(64)
		c.slot_tables[0] = tbl
		c.slot_gen = 0
		if c.base_local_idx == 0 {
			c.base_local_idx = base_local
			c.meta_len = int(base_local)
		}
		atomic_store_rel_u64(&s.cur_slot_table, u64(voidptr(tbl)))
		return tbl
	}
	return c.slot_tables[c.slot_gen]
}

fn (mut s AtomShard) ensure_meta_lazy(base_local u32) {
	s.ensure_slot_table(base_local)
	mut c := s.cold
	if isnil(s.meta_segs[0]) {
		s.meta_segs[0] = alloc_noscan_array[AtomMeta](64)
		if c.base_local_idx == 0 {
			c.base_local_idx = base_local
		}
		if c.meta_len < int(c.base_local_idx) {
			c.meta_len = int(c.base_local_idx)
		}
		c.chunk_count = 0
		c.active_chunk_cap = 0
		atomic_store_rel_u64(&s.published_meta_len, u64(c.meta_len))
	}
}

// hash_bytes_32 computes a fast 32-bit hash over byte slices using 8-byte word loads.
@[direct_array_access; inline]
pub fn hash_bytes_32(data []u8) u32 {
	if data.len == 0 {
		return 0
	}
	return hash_ptr_32(unsafe { &u8(data.data) }, data.len)
}

@[noinline; noescape: 'ptr'; nonnull: 'ptr'; ignore_overflow]
fn hash_ptr_32_long(ptr &u8, n int) u32 {
	k1 := u64(0x2d35_8dcc_aa6c_78a5)
	k2 := u64(0x8bb8_4b93_962e_acc9)
	mut h := k1 ^ u64(n)
	mut h1 := k2 ^ u64(n)
	mut at := 0
	for at + 32 < n {
		mut w0 := u64(0)
		mut w1 := u64(0)
		mut w2 := u64(0)
		mut w3 := u64(0)
		unsafe {
			C.memcpy(&w0, ptr + at, 8)
			C.memcpy(&w1, ptr + at + 8, 8)
			C.memcpy(&w2, ptr + at + 16, 8)
			C.memcpy(&w3, ptr + at + 24, 8)
		}
		hi0, lo0 := bits.mul_64(w0 ^ h, w1 ^ k2)
		hi1, lo1 := bits.mul_64(w2 ^ h1, w3 ^ k1)
		h = lo0 ^ hi0
		h1 = lo1 ^ hi1
		at += 32
	}
	h ^= h1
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
	mut a := u64(0)
	mut b := u64(0)
	unsafe {
		C.memcpy(&a, ptr + n - 16, 8)
		C.memcpy(&b, ptr + n - 8, 8)
	}
	hi2, lo2 := bits.mul_64(a ^ h, b ^ k2)
	mixed := lo2 ^ hi2
	return u32(mixed ^ (mixed >> 32))
}

// hash_and_words_short_32 computes hash_ptr_32 and the exact (b0, b1) comparison words
// used by find_atom_lockfree_short_words from LE-packed (lo, hi) registers.
@[ignore_overflow; inline]
pub fn hash_and_words_short_32(lo u64, hi u64, n int) (u32, u64, u64) {
	if n <= 0 {
		return 0, 0, 0
	}
	k1 := u64(0x2d35_8dcc_aa6c_78a5)
	k2 := u64(0x8bb8_4b93_962e_acc9)
	h := k1 ^ u64(n)
	mut a := u64(0)
	mut b := u64(0)
	if n >= 8 {
		a = lo
		if n == 8 {
			b = lo
		} else if n >= 16 {
			b = hi
		} else {
			b = (lo >> u64((n - 8) << 3)) | (hi << u64((16 - n) << 3))
		}
	} else if n >= 4 {
		a = u64(u32(lo))
		b = u64(u32(lo >> u64((n - 4) << 3)))
	} else {
		a = ((lo & 0xff) << 16) | (((lo >> u64((n >> 1) << 3)) & 0xff) << 8) | ((lo >> u64((n - 1) << 3)) & 0xff)
	}
	hi2, lo2 := bits.mul_64(a ^ h, b ^ k2)
	mixed := lo2 ^ hi2
	return u32(mixed ^ (mixed >> 32)), a, b
}

// hash_short_words_32 computes the exact same 32-bit hash as hash_ptr_32 over 1..16 bytes
// already packed in little-endian u64 registers (unused high bytes zero-masked).
@[ignore_overflow; inline]
pub fn hash_short_words_32(lo u64, hi u64, n int) u32 {
	h, _, _ := hash_and_words_short_32(lo, hi, n)
	return h
}

// hash_ptr_32 computes a fast 32-bit hash over `n` bytes starting at `ptr`.
@[inline; noescape: 'ptr'; nonnull: 'ptr'; ignore_overflow]
pub fn hash_ptr_32(ptr &u8, n int) u32 {
	if n <= 0 {
		return 0
	}
	if _unlikely_(n > 32) {
		return hash_ptr_32_long(ptr, n)
	}
	k1 := u64(0x2d35_8dcc_aa6c_78a5)
	k2 := u64(0x8bb8_4b93_962e_acc9)
	mut h := k1 ^ u64(n)
	mut a := u64(0)
	mut b := u64(0)
	if _likely_(n <= 16) {
		if n >= 8 {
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
	} else {
		mut w0 := u64(0)
		mut w1 := u64(0)
		unsafe {
			C.memcpy(&w0, ptr, 8)
			C.memcpy(&w1, ptr + 8, 8)
			C.memcpy(&a, ptr + n - 16, 8)
			C.memcpy(&b, ptr + n - 8, 8)
		}
		hi0, lo0 := bits.mul_64(w0 ^ h, w1 ^ k2)
		h = lo0 ^ hi0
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

// mem_eq_ptr compares two `len`-byte buffers, inlining <= 16 B word XOR directly into
@[noinline; noescape: 'a'; nonnull: 'a']
fn mem_eq_ptr_rare(a &u8, b &u8, len int) bool {
	if _unlikely_(len <= 0) {
		return true
	}
	if len > 16 {
		return mem_eq_simd(a, b, len)
	}
	unsafe {
		if a[0] != b[0] {
			return false
		}
		if len >= 2 && a[1] != b[1] {
			return false
		}
		if len >= 3 && a[2] != b[2] {
			return false
		}
		return true
	}
}

// mem_eq_ptr compares `len` bytes from `a` and `b` using unaligned u64/u32 loads for <= 16 B
// and SIMD for > 16 B.
@[inline; noescape: 'a'; nonnull: 'a']
fn mem_eq_ptr(a &u8, b &u8, len int) bool {
	if _unlikely_(u32(len - 4) > u32(12)) {
		return mem_eq_ptr_rare(a, b, len)
	}
	if len >= 8 {
		mut a0 := u64(0)
		mut b0 := u64(0)
		mut a1 := u64(0)
		mut b1 := u64(0)
		unsafe {
			C.memcpy(&a0, a, 8)
			C.memcpy(&b0, b, 8)
			C.memcpy(&a1, a + len - 8, 8)
			C.memcpy(&b1, b + len - 8, 8)
		}
		return ((a0 ^ b0) | (a1 ^ b1)) == 0
	}
	mut a0 := u32(0)
	mut b0 := u32(0)
	mut a1 := u32(0)
	mut b1 := u32(0)
	unsafe {
		C.memcpy(&a0, a, 4)
		C.memcpy(&b0, b, 4)
		C.memcpy(&a1, a + len - 4, 4)
		C.memcpy(&b1, b + len - 4, 4)
	}
	return ((a0 ^ b0) | (a1 ^ b1)) == 0
}

@[noinline; noescape: 'ptr'; nonnull: 'ptr']
fn (s &AtomShard) find_atom_lockfree_other(tbl &AtomSlotTable, ptr &u8, len int, hash u32) AtomId {
	slots := tbl.slots_ptr()
	mask := tbl.mask
	preseeded_count := s.preseeded_count
	mut idx := (hash ^ (hash >> 16)) & mask
	is_short := len <= 3
	is_17_32 := len >= 17 && len <= 32
	tiny_sig := if is_short && len > 0 {
		unsafe { (u32(ptr[0]) << 16) | (u32(ptr[len >> 1]) << 8) | u32(ptr[len - 1]) }
	} else {
		u32(0)
	}
	mut p0 := u64(0)
	mut p1 := u64(0)
	mut p2 := u64(0)
	mut p3 := u64(0)
	if is_17_32 {
		unsafe {
			C.memcpy(&p0, ptr, 8)
			C.memcpy(&p1, ptr + 8, 8)
			C.memcpy(&p2, ptr + len - 16, 8)
			C.memcpy(&p3, ptr + len - 8, 8)
		}
	}
	for {
		slot := atomic_load_acq_u64(unsafe { &slots[idx] })
		if slot == 0 {
			return empty_atom_id
		}
		if _likely_(u32(slot >> 32) == hash) {
			aid := AtomId(u32(slot))
			mut cand_ptr := unsafe { &u8(nil) }
			mut cand_len := 0
			if _unlikely_(aid <= preseeded_count) {
				wk := unsafe { &well_known_atom_texts[aid] }
				cand_ptr = wk.str
				cand_len = wk.len
			} else {
				local_idx := aid >> atom_shard_bits
				seg, off := meta_seg_coords(local_idx)
				meta := unsafe { &s.meta_segs[seg][off] }
				cand_ptr = meta.ptr
				cand_len = int(meta.len)
			}
			if _likely_(cand_len == len) {
				if is_short {
					if _unlikely_(len <= 0) {
						return aid
					}
					cand_sig := unsafe {
						(u32(cand_ptr[0]) << 16) | (u32(cand_ptr[len >> 1]) << 8) | u32(cand_ptr[len - 1])
					}
					if cand_sig == tiny_sig {
						return aid
					}
				} else if is_17_32 {
					mut a0 := u64(0)
					mut a1 := u64(0)
					mut a2 := u64(0)
					mut a3 := u64(0)
					unsafe {
						C.memcpy(&a0, cand_ptr, 8)
						C.memcpy(&a1, cand_ptr + 8, 8)
						C.memcpy(&a2, cand_ptr + len - 16, 8)
						C.memcpy(&a3, cand_ptr + len - 8, 8)
					}
					if ((a0 ^ p0) | (a1 ^ p1) | (a2 ^ p2) | (a3 ^ p3)) == 0 {
						return aid
					}
				} else {
					if len > 64 {
						C.kestrel_prefetch_read(unsafe { cand_ptr + 64 })
					}
					if mem_eq_simd(cand_ptr, ptr, len) {
						return aid
					}
				}
			}
		}
		idx = (idx + 1) & mask
	}
	return empty_atom_id
}

@[direct_array_access; inline]
fn (s &AtomShard) find_atom_lockfree_short_words(tbl &AtomSlotTable, len int, hash u32, b0 u64, b1 u64) AtomId {
	slots := tbl.slots_ptr()
	mask := tbl.mask
	preseeded_count := s.preseeded_count
	mut idx := (hash ^ (hash >> 16)) & mask
	is_ge8 := len >= 8
	is_ge4 := len >= 4
	for {
		slot := atomic_load_acq_u64(unsafe { &slots[idx] })
		if slot == 0 {
			return empty_atom_id
		}
		if _likely_(u32(slot >> 32) == hash) {
			aid := AtomId(u32(slot))
			mut cand_ptr := unsafe { &u8(nil) }
			mut cand_len := 0
			if _unlikely_(aid <= preseeded_count) {
				wk := unsafe { &well_known_atom_texts[aid] }
				cand_ptr = wk.str
				cand_len = wk.len
			} else {
				local_idx := aid >> atom_shard_bits
				seg, off := meta_seg_coords(local_idx)
				meta := unsafe { &s.meta_segs[seg][off] }
				cand_ptr = meta.ptr
				cand_len = int(meta.len)
			}
			if _likely_(cand_len == len) {
				mut eq := false
				if is_ge8 {
					mut a0 := u64(0)
					mut a1 := u64(0)
					unsafe {
						C.memcpy(&a0, cand_ptr, 8)
						C.memcpy(&a1, cand_ptr + len - 8, 8)
					}
					eq = ((a0 ^ b0) | (a1 ^ b1)) == 0
				} else if is_ge4 {
					mut a0 := u32(0)
					mut a1 := u32(0)
					unsafe {
						C.memcpy(&a0, cand_ptr, 4)
						C.memcpy(&a1, cand_ptr + len - 4, 4)
					}
					eq = ((u64(a0) ^ b0) | (u64(a1) ^ b1)) == 0
				} else {
					eq = unsafe {
						((u64(cand_ptr[0]) << 16) | (u64(cand_ptr[len >> 1]) << 8) | u64(cand_ptr[len - 1])) == b0
					}
				}
				if eq {
					return aid
				}
			}
		}
		idx = (idx + 1) & mask
	}
	return empty_atom_id
}

@[direct_array_access; inline; noescape: 'ptr'; nonnull: 'ptr']
fn (s &AtomShard) find_atom_lockfree(tbl &AtomSlotTable, ptr &u8, len int, hash u32) AtomId {
	if _unlikely_(u32(len - 4) > u32(12)) {
		return s.find_atom_lockfree_other(tbl, ptr, len, hash)
	}
	slots := tbl.slots_ptr()
	mask := tbl.mask
	preseeded_count := s.preseeded_count
	mut idx := (hash ^ (hash >> 16)) & mask
	is_ge8 := len >= 8
	mut b0 := u64(0)
	mut b1 := u64(0)
	if is_ge8 {
		unsafe {
			C.memcpy(&b0, ptr, 8)
			C.memcpy(&b1, ptr + len - 8, 8)
		}
	} else {
		mut lo0 := u32(0)
		mut lo1 := u32(0)
		unsafe {
			C.memcpy(&lo0, ptr, 4)
			C.memcpy(&lo1, ptr + len - 4, 4)
		}
		b0 = u64(lo0)
		b1 = u64(lo1)
	}
	for {
		slot := atomic_load_acq_u64(unsafe { &slots[idx] })
		if slot == 0 {
			return empty_atom_id
		}
		if _likely_(u32(slot >> 32) == hash) {
			aid := AtomId(u32(slot))
			mut cand_ptr := unsafe { &u8(nil) }
			mut cand_len := 0
			if _unlikely_(aid <= preseeded_count) {
				wk := unsafe { &well_known_atom_texts[aid] }
				cand_ptr = wk.str
				cand_len = wk.len
			} else {
				local_idx := aid >> atom_shard_bits
				seg, off := meta_seg_coords(local_idx)
				meta := unsafe { &s.meta_segs[seg][off] }
				cand_ptr = meta.ptr
				cand_len = int(meta.len)
			}
			if _likely_(cand_len == len) {
				mut eq := false
				if is_ge8 {
					mut a0 := u64(0)
					mut a1 := u64(0)
					unsafe {
						C.memcpy(&a0, cand_ptr, 8)
						C.memcpy(&a1, cand_ptr + len - 8, 8)
					}
					eq = ((a0 ^ b0) | (a1 ^ b1)) == 0
				} else {
					mut a0 := u32(0)
					mut a1 := u32(0)
					unsafe {
						C.memcpy(&a0, cand_ptr, 4)
						C.memcpy(&a1, cand_ptr + len - 4, 4)
					}
					eq = ((u64(a0) ^ b0) | (u64(a1) ^ b1)) == 0
				}
				if eq {
					return aid
				}
			}
		}
		idx = (idx + 1) & mask
	}
	return empty_atom_id
}

@[noinline]
fn (mut s AtomShard) rehash() {
	mut c := s.cold
	old_tbl := c.slot_tables[c.slot_gen]
	new_cap := int(old_tbl.cap) * 2
	next_gen := c.slot_gen + 1
	if next_gen >= atom_max_slot_gens {
		panic('AtomShard exceeded maximum slot table generation count')
	}
	mut new_tbl := new_atom_slot_table(new_cap)
	old_slots := old_tbl.slots_ptr()
	new_slots := new_tbl.slots_ptr()
	for i in 0 .. int(old_tbl.cap) {
		slot := atomic_load_rlx_u64(unsafe { &old_slots[i] })
		if slot != 0 {
			h := u32(slot >> 32)
			mut idx := (h ^ (h >> 16)) & new_tbl.mask
			for unsafe { new_slots[idx] } != 0 {
				idx = (idx + 1) & new_tbl.mask
			}
			unsafe {
				new_slots[idx] = slot
			}
		}
	}
	c.slot_tables[next_gen] = new_tbl
	c.slot_gen = next_gen
	// Release-publish new slot table only after all existing entries are populated.
	atomic_store_rel_u64(&s.cur_slot_table, u64(voidptr(new_tbl)))
}

@[inline; noescape: 'dst, ptr'; nonnull: 'dst, ptr']
fn copy_atom_bytes(dst &u8, ptr &u8, len int) {
	if _likely_(len <= 32) {
		if len >= 16 {
			unsafe {
				C.memcpy(dst, ptr, 16)
				C.memcpy(dst + len - 16, ptr + len - 16, 16)
			}
			return
		}
		if len >= 8 {
			unsafe {
				C.memcpy(dst, ptr, 8)
				C.memcpy(dst + len - 8, ptr + len - 8, 8)
			}
			return
		}
		if len >= 4 {
			unsafe {
				C.memcpy(dst, ptr, 4)
				C.memcpy(dst + len - 4, ptr + len - 4, 4)
			}
			return
		}
		unsafe {
			if len == 3 {
				dst[0] = ptr[0]
				dst[1] = ptr[1]
				dst[2] = ptr[2]
			} else if len == 2 {
				dst[0] = ptr[0]
				dst[1] = ptr[1]
			} else if len == 1 {
				dst[0] = ptr[0]
			}
		}
		return
	}
	unsafe {
		C.memcpy(dst, ptr, len)
	}
}

@[noinline; noescape: 'ptr'; nonnull: 'ptr']
fn (mut s AtomShard) alloc_and_publish_atom_at(shard_idx int, cur_tbl &AtomSlotTable, slot_idx u32, ptr &u8, len int, hash u32) AtomId {
	mut c := s.cold
	// Allocate space in immutable chunks (+1 trailing NUL byte for safe zero-copy string view)
	need := len + 1
	if c.chunk_count == 0 || c.chunk_used + need > c.active_chunk_cap {
		if c.chunk_count >= atom_max_chunks {
			panic('AtomShard exceeded maximum chunk count')
		}
		base_cap := if c.chunk_count == 0 {
			1024
		} else if c.chunk_count == 1 {
			4096
		} else if c.chunk_count < 4 {
			atom_chunk_size
		} else {
			sh := c.chunk_count - 3
			atom_chunk_size << (if sh > 6 { 6 } else { sh })
		}
		cap := if need > base_cap { need } else { base_cap }
		c.chunks[c.chunk_count] = unsafe { &u8(alloc_noscan_raw(uint(cap))) }
		c.chunk_caps[c.chunk_count] = cap
		c.active_chunk_cap = cap
		c.chunk_count++
		c.chunk_used = 0
	}
	chunk_idx := u32(c.chunk_count - 1)
	offset := u32(c.chunk_used)
	dst := unsafe { c.chunks[chunk_idx] + offset }
	copy_atom_bytes(dst, ptr, len)
	unsafe {
		dst[len] = 0
	}
	c.chunk_used += need

	local_idx := u32(c.meta_len)
	seg, off := meta_seg_coords(local_idx)
	if _unlikely_(seg >= atom_meta_segs) {
		panic('AtomShard exceeded maximum atom capacity')
	}
	if _unlikely_(isnil(s.meta_segs[seg])) {
		seg_cap := if seg == 0 { 64 } else { 1 << (seg + 5) }
		s.meta_segs[seg] = alloc_noscan_array[AtomMeta](seg_cap)
	}
	unsafe {
		s.meta_segs[seg][off] = AtomMeta{
			ptr:  dst
			len:  u32(len)
			hash: hash
		}
	}
	c.meta_len++
	// Publish meta_len before exposing the slot to lock-free readers.
	atomic_store_rel_u64(&s.published_meta_len, u64(c.meta_len))

	aid := make_atom_id(shard_idx, local_idx)
	packed := (u64(hash) << 32) | u64(aid)
	cur_slots := cur_tbl.slots_ptr()
	atomic_store_rel_u64(unsafe { &cur_slots[slot_idx] }, packed)
	c.count++
	atomic_store_rlx_u64(&s.published_count, atomic_load_rlx_u64(&s.published_count) + 1)
	return aid
}

@[noescape: 'ptr'; nonnull: 'ptr']
fn (mut s AtomShard) insert_ptr(shard_idx int, base_local u32, ptr &u8, len int, hash u32) AtomId {
	s.ensure_meta_lazy(base_local)
	mut c := s.cold
	mut cur_tbl := c.slot_tables[c.slot_gen]
	if _unlikely_(c.count >= int(cur_tbl.grow)) {
		s.rehash()
		cur_tbl = c.slot_tables[c.slot_gen]
	}
	cur_slots := cur_tbl.slots_ptr()
	mut idx := (hash ^ (hash >> 16)) & cur_tbl.mask
	for atomic_load_rlx_u64(unsafe { &cur_slots[idx] }) != 0 {
		idx = (idx + 1) & cur_tbl.mask
	}
	return s.alloc_and_publish_atom_at(shard_idx, cur_tbl, idx, ptr, len, hash)
}

// preseed_well_known_atoms reserves fixed base AtomIds 1..well_known_atom_count() on an empty
// AtomTable so subsequent interns return deterministic compact IDs and text_view() hits static .rodata.
// Returns false if dynamic atoms were already interned before calling preseed_well_known_atoms().
@[direct_array_access]
pub fn (mut t AtomTable) preseed_well_known_atoms() bool {
	if t.preseeded_count > 0 {
		return true
	}
	if t.count() > 0 {
		return false
	}
	n := well_known_atom_texts.len - 1
	if n <= 0 || n > 256 {
		return false
	}
	t.preseeded_count = u32(n)
	for si in 0 .. atom_shard_count {
		t.shards[si].preseeded_count = u32(n)
	}
	for i in 1 .. well_known_atom_texts.len {
		s := well_known_atom_texts[i]
		h := hash_string_32(s)
		s_idx := atom_shard_index(h)
		mut sh := unsafe { &t.shards[s_idx] }
		C.kestrel_spin_lock(&sh.spin_lock)
		mut tbl := sh.ensure_slot_table(atom_preseed_base_local)
		mut c := sh.cold
		if c.count >= int(tbl.grow) {
			sh.rehash()
			tbl = c.slot_tables[c.slot_gen]
		}
		slots := tbl.slots_ptr()
		mut idx := (h ^ (h >> 16)) & tbl.mask
		for atomic_load_rlx_u64(unsafe { &slots[idx] }) != 0 {
			idx = (idx + 1) & tbl.mask
		}
		atomic_store_rel_u64(unsafe { &slots[idx] }, (u64(h) << 32) | u64(i))
		c.count++
		C.kestrel_spin_unlock(&sh.spin_lock)
	}
	return true
}

// intern interns string `s` and returns its canonical AtomId.
@[inline]
pub fn (mut t AtomTable) intern(s string) AtomId {
	if s == '' {
		return empty_atom_id
	}
	return t.intern_ptr(unsafe { &u8(s.str) }, s.len)
}

// intern_bytes interns byte slice `data` and returns its canonical AtomId.
@[inline]
pub fn (mut t AtomTable) intern_bytes(data []u8) AtomId {
	if data.len == 0 {
		return empty_atom_id
	}
	return t.intern_ptr(unsafe { &u8(data.data) }, data.len)
}

@[inline; noalloc; noescape: 'ptr'; nonnull: 'ptr']
fn try_ascii_num_atom(ptr &u8, len int) AtomId {
	if len > 0 && len <= 3 {
		c0 := unsafe { ptr[0] }
		if u32(c0 - `0`) <= 9 {
			if len == 1 {
				return AtomId(ascii_num_atom_base + u32(c0 - `0`))
			}
			if c0 != `0` {
				c1 := unsafe { ptr[1] }
				if u32(c1 - `0`) <= 9 {
					if len == 2 {
						return AtomId(ascii_num_atom_base + u32(c0 - `0`) * 10 + u32(c1 - `0`))
					}
					if c0 == `1` {
						c2 := unsafe { ptr[2] }
						v := 100 + int(c1 - `0`) * 10 + int(c2 - `0`)
						if u32(c2 - `0`) <= 9 && v <= 127 {
							return AtomId(ascii_num_atom_base + u32(v))
						}
					}
				}
			}
		}
	}
	return empty_atom_id
}

@[inline; noalloc]
fn try_ascii_num_atom_words(len int, b0 u64) AtomId {
	c0 := u8(b0 >> 16)
	if u32(c0 - `0`) <= 9 {
		if len == 1 {
			return AtomId(ascii_num_atom_base + u32(c0 - `0`))
		}
		if c0 != `0` {
			if len == 2 {
				c1 := u8(b0 & 0xff)
				if u32(c1 - `0`) <= 9 {
					return AtomId(ascii_num_atom_base + u32(c0 - `0`) * 10 + u32(c1 - `0`))
				}
			} else if len == 3 && c0 == `1` {
				c1 := u8((b0 >> 8) & 0xff)
				c2 := u8(b0 & 0xff)
				if u32(c1 - `0`) <= 9 && u32(c2 - `0`) <= 9 {
					v := 100 + int(c1 - `0`) * 10 + int(c2 - `0`)
					if v <= 127 {
						return AtomId(ascii_num_atom_base + u32(v))
					}
				}
			}
		}
	}
	return empty_atom_id
}

// intern_ptr interns `len` bytes starting at `ptr` and returns its AtomId.
@[inline; noescape: 'ptr'; nonnull: 'ptr']
pub fn (mut t AtomTable) intern_ptr(ptr &u8, len int) AtomId {
	if len <= 0 {
		return empty_atom_id
	}
	if t.preseeded_count > 0 && len <= 3 {
		aid := try_ascii_num_atom(ptr, len)
		if aid != empty_atom_id {
			return aid
		}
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

@[noinline; noescape: 'ptr'; nonnull: 'ptr']
fn (mut t AtomTable) intern_ptr_slow(s_idx int, ptr &u8, len int, hash u32) AtomId {
	mut msh := unsafe { &t.shards[s_idx] }
	base_local := if t.preseeded_count > 0 { atom_preseed_base_local } else { u32(1) }
	C.kestrel_spin_lock(&msh.spin_lock)
	msh.ensure_meta_lazy(base_local)
	c := msh.cold
	cur_tbl := c.slot_tables[c.slot_gen]
	if _likely_(c.count < int(cur_tbl.grow) && len <= 16) {
		slots := cur_tbl.slots_ptr()
		mask := cur_tbl.mask
		preseeded_count := msh.preseeded_count
		mut idx := (hash ^ (hash >> 16)) & mask
		is_ge8 := len >= 8
		is_ge4 := len >= 4
		mut b0 := u64(0)
		mut b1 := u64(0)
		if is_ge8 {
			unsafe {
				C.memcpy(&b0, ptr, 8)
				C.memcpy(&b1, ptr + len - 8, 8)
			}
		} else if is_ge4 {
			mut lo0 := u32(0)
			mut lo1 := u32(0)
			unsafe {
				C.memcpy(&lo0, ptr, 4)
				C.memcpy(&lo1, ptr + len - 4, 4)
			}
			b0 = u64(lo0)
			b1 = u64(lo1)
		} else if len > 0 {
			unsafe {
				b0 = (u64(ptr[0]) << 16) | (u64(ptr[len >> 1]) << 8) | u64(ptr[len - 1])
			}
		}
		for {
			slot := atomic_load_rlx_u64(unsafe { &slots[idx] })
			if slot == 0 {
				aid := msh.alloc_and_publish_atom_at(s_idx, cur_tbl, idx, ptr, len, hash)
				C.kestrel_spin_unlock(&msh.spin_lock)
				return aid
			}
			if u32(slot >> 32) == hash {
				cand := AtomId(u32(slot))
				mut cand_ptr := unsafe { &u8(nil) }
				mut cand_len := 0
				if cand <= preseeded_count {
					wk := unsafe { &well_known_atom_texts[cand] }
					cand_ptr = wk.str
					cand_len = wk.len
				} else {
					local_idx := cand >> atom_shard_bits
					seg, off := meta_seg_coords(local_idx)
					meta := unsafe { &msh.meta_segs[seg][off] }
					cand_ptr = meta.ptr
					cand_len = int(meta.len)
				}
				if cand_len == len {
					mut eq := false
					if is_ge8 {
						mut a0 := u64(0)
						mut a1 := u64(0)
						unsafe {
							C.memcpy(&a0, cand_ptr, 8)
							C.memcpy(&a1, cand_ptr + len - 8, 8)
						}
						eq = ((a0 ^ b0) | (a1 ^ b1)) == 0
					} else if is_ge4 {
						mut a0 := u32(0)
						mut a1 := u32(0)
						unsafe {
							C.memcpy(&a0, cand_ptr, 4)
							C.memcpy(&a1, cand_ptr + len - 4, 4)
						}
						eq = ((u64(a0) ^ b0) | (u64(a1) ^ b1)) == 0
					} else {
						eq = unsafe {
							((u64(cand_ptr[0]) << 16) | (u64(cand_ptr[len >> 1]) << 8) | u64(cand_ptr[len - 1])) == b0
						}
					}
					if eq {
						C.kestrel_spin_unlock(&msh.spin_lock)
						return cand
					}
				}
			}
			idx = (idx + 1) & mask
		}
	}
	existing2 := msh.find_atom_lockfree(cur_tbl, ptr, len, hash)
	if existing2 != empty_atom_id {
		C.kestrel_spin_unlock(&msh.spin_lock)
		return existing2
	}
	aid := msh.insert_ptr(s_idx, base_local, ptr, len, hash)
	C.kestrel_spin_unlock(&msh.spin_lock)
	return aid
}

// prefetch_shard_for_hash prefetches the AtomShard metadata cache line for `hash`.
@[inline]
pub fn (t &AtomTable) prefetch_shard_for_hash(hash u32) {
	s_idx := atom_shard_index(hash)
	C.kestrel_prefetch_read(unsafe { &t.shards[s_idx] })
}

// intern_short_words_with_hash interns 1..16 bytes at `ptr` using precomputed hash and
// register comparison words `(b0, b1)` for 4..16 byte identifiers.
@[inline; noescape: 'ptr'; nonnull: 'ptr']
pub fn (mut t AtomTable) intern_short_words_with_hash(ptr &u8, len int, hash u32, b0 u64, b1 u64) AtomId {
	if len <= 0 {
		return empty_atom_id
	}
	if len <= 3 && t.preseeded_count > 0 {
		aid := try_ascii_num_atom_words(len, b0)
		if aid != empty_atom_id {
			return aid
		}
	}
	s_idx := atom_shard_index(hash)
	sh := unsafe { &t.shards[s_idx] }
	tbl_u64 := atomic_load_acq_u64(&sh.cur_slot_table)
	if _likely_(tbl_u64 != 0) {
		tbl := unsafe { &AtomSlotTable(voidptr(tbl_u64)) }
		existing := if _likely_(len <= 16) {
			sh.find_atom_lockfree_short_words(tbl, len, hash, b0, b1)
		} else {
			sh.find_atom_lockfree_other(tbl, ptr, len, hash)
		}
		if _likely_(existing != empty_atom_id) {
			return existing
		}
	}
	return t.intern_ptr_slow(s_idx, ptr, len, hash)
}

// intern_ptr_with_hash interns `len` bytes at `ptr` using precomputed `hash`.
@[inline; noescape: 'ptr'; nonnull: 'ptr']
pub fn (mut t AtomTable) intern_ptr_with_hash(ptr &u8, len int, hash u32) AtomId {
	if len <= 0 {
		return empty_atom_id
	}
	if len <= 3 && t.preseeded_count > 0 {
		aid := try_ascii_num_atom(ptr, len)
		if aid != empty_atom_id {
			return aid
		}
	}
	s_idx := atom_shard_index(hash)
	sh := unsafe { &t.shards[s_idx] }
	// 100% lock-free read path via atomic slot-table pointer + atomic u64 slots
	tbl_u64 := atomic_load_acq_u64(&sh.cur_slot_table)
	if _likely_(tbl_u64 != 0) {
		tbl := unsafe { &AtomSlotTable(voidptr(tbl_u64)) }
		existing := sh.find_atom_lockfree(tbl, ptr, len, hash)
		if _likely_(existing != empty_atom_id) {
			return existing
		}
	}
	return t.intern_ptr_slow(s_idx, ptr, len, hash)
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
	if len <= 3 && t.preseeded_count > 0 {
		aid := try_ascii_num_atom(ptr, len)
		if aid != empty_atom_id {
			return aid
		}
	}
	h := hash_ptr_32(ptr, len)
	s_idx := atom_shard_index(h)
	sh := unsafe { &t.shards[s_idx] }
	tbl_u64 := atomic_load_acq_u64(&sh.cur_slot_table)
	if tbl_u64 == 0 {
		return none
	}
	tbl := unsafe { &AtomSlotTable(voidptr(tbl_u64)) }
	found := sh.find_atom_lockfree(tbl, ptr, len, h)
	if found == empty_atom_id {
		return none
	}
	return found
}

// text returns an owned copy of the interned atom string (safe past AtomTable.free()).
// Preseeded well-known atoms return static string literals (zero heap allocation).
// Lock-free via release/acquire published_meta_len + immutable meta segments & byte chunks.
@[direct_array_access]
pub fn (t &AtomTable) text(id AtomId) string {
	if id < ascii_num_atom_end && t.preseeded_count > 0 {
		if id <= t.preseeded_count {
			if id == empty_atom_id {
				return ''
			}
			return well_known_atom_texts[id]
		}
		if id >= ascii_num_atom_base {
			return ascii_num_atom_texts[id - ascii_num_atom_base]
		}
		return ''
	}
	s_idx := int(id & atom_shard_mask)
	local_idx := id >> atom_shard_bits
	sh := unsafe { &t.shards[s_idx] }
	pub_len := atomic_load_acq_u64(&sh.published_meta_len)
	if _unlikely_(local_idx == 0 || u64(local_idx) >= pub_len) {
		return ''
	}
	seg, off := meta_seg_coords(local_idx)
	meta := unsafe { sh.meta_segs[seg][off] }
	n := int(meta.len)
	if _unlikely_(n <= 0) {
		return ''
	}
	mut buf := unsafe { malloc_noscan(n + 1) }
	unsafe {
		C.memcpy(buf, meta.ptr, n)
		buf[n] = 0
		return tos(buf, n)
	}
}

// text_view returns a zero-copy, zero-allocation view into the immutable atom chunk.
// Valid only while this AtomTable remains alive (must NOT outlive AtomTable.free()).
@[direct_array_access; inline]
pub fn (t &AtomTable) text_view(id AtomId) string {
	if id < ascii_num_atom_end && t.preseeded_count > 0 {
		if id <= t.preseeded_count {
			if id == empty_atom_id {
				return ''
			}
			return well_known_atom_texts[id]
		}
		if id >= ascii_num_atom_base {
			return ascii_num_atom_texts[id - ascii_num_atom_base]
		}
		return ''
	}
	s_idx := int(id & atom_shard_mask)
	local_idx := id >> atom_shard_bits
	sh := unsafe { &t.shards[s_idx] }
	pub_len := atomic_load_acq_u64(&sh.published_meta_len)
	if _unlikely_(local_idx == 0 || u64(local_idx) >= pub_len) {
		return ''
	}
	seg, off := meta_seg_coords(local_idx)
	meta := unsafe { sh.meta_segs[seg][off] }
	if _unlikely_(meta.len == 0) {
		return ''
	}
	return string{
		str:    meta.ptr
		len:    int(meta.len)
		is_lit: 1
	}
}

// write_to appends the atom bytes directly to `sb` with zero string allocations.
@[direct_array_access; inline]
pub fn (t &AtomTable) write_to(id AtomId, mut sb strings.Builder) {
	v := t.text_view(id)
	if v.len > 0 {
		unsafe {
			sb.write_ptr(v.str, v.len)
		}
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
@[direct_array_access; noescape: 'ptr'; nonnull: 'ptr']
pub fn (t &AtomTable) equals_ptr(id AtomId, ptr &u8, len int) bool {
	if id == empty_atom_id {
		return len == 0
	}
	if id < ascii_num_atom_end && t.preseeded_count > 0 {
		if id <= t.preseeded_count {
			wk := well_known_atom_texts[id]
			return wk.len == len && mem_eq_ptr(unsafe { &u8(wk.str) }, ptr, len)
		}
		if id >= ascii_num_atom_base {
			nk := ascii_num_atom_texts[id - ascii_num_atom_base]
			return nk.len == len && mem_eq_ptr(unsafe { &u8(nk.str) }, ptr, len)
		}
		return false
	}
	s_idx := int(id & atom_shard_mask)
	local_idx := id >> atom_shard_bits
	sh := unsafe { &t.shards[s_idx] }
	pub_len := atomic_load_acq_u64(&sh.published_meta_len)
	if _unlikely_(local_idx == 0 || u64(local_idx) >= pub_len) {
		return false
	}
	seg, off := meta_seg_coords(local_idx)
	meta := unsafe { sh.meta_segs[seg][off] }
	if int(meta.len) != len {
		return false
	}
	return mem_eq_ptr(meta.ptr, ptr, len)
}

// hash_of returns the stored 32-bit hash of atom `id` lock-free.
@[direct_array_access; inline]
pub fn (t &AtomTable) hash_of(id AtomId) u32 {
	if id < ascii_num_atom_end && t.preseeded_count > 0 {
		if id <= t.preseeded_count {
			if id == empty_atom_id {
				return 0
			}
			return hash_string_32(well_known_atom_texts[id])
		}
		if id >= ascii_num_atom_base {
			nk := ascii_num_atom_texts[id - ascii_num_atom_base]
			return hash_string_32(nk)
		}
		return 0
	}
	s_idx := int(id & atom_shard_mask)
	local_idx := id >> atom_shard_bits
	sh := unsafe { &t.shards[s_idx] }
	pub_len := atomic_load_acq_u64(&sh.published_meta_len)
	if _unlikely_(local_idx == 0 || u64(local_idx) >= pub_len) {
		return 0
	}
	seg, off := meta_seg_coords(local_idx)
	meta := unsafe { sh.meta_segs[seg][off] }
	if _unlikely_(meta.len == 0) {
		return 0
	}
	return meta.hash
}

// len_of returns the byte length of atom `id` lock-free.
@[direct_array_access; inline]
pub fn (t &AtomTable) len_of(id AtomId) int {
	if id < ascii_num_atom_end && t.preseeded_count > 0 {
		if id <= t.preseeded_count {
			if id == empty_atom_id {
				return 0
			}
			return well_known_atom_texts[id].len
		}
		if id >= ascii_num_atom_base {
			return ascii_num_atom_texts[id - ascii_num_atom_base].len
		}
		return 0
	}
	s_idx := int(id & atom_shard_mask)
	local_idx := id >> atom_shard_bits
	sh := unsafe { &t.shards[s_idx] }
	pub_len := atomic_load_acq_u64(&sh.published_meta_len)
	if _unlikely_(local_idx == 0 || u64(local_idx) >= pub_len) {
		return 0
	}
	seg, off := meta_seg_coords(local_idx)
	return int(unsafe { sh.meta_segs[seg][off].len })
}

// count returns the total number of interned atoms across all shards (plus preseeded atoms).
pub fn (t &AtomTable) count() int {
	mut total := int(t.preseeded_count)
	for i in 0 .. atom_shard_count {
		total += int(atomic_load_rlx_u64(&t.shards[i].published_count))
	}
	return total
}

// free releases all unmanaged C-heap chunks, meta segments, and slot tables.
pub fn (mut t AtomTable) free() {
	for i in 0 .. atom_shard_count {
		C.kestrel_spin_lock(&t.shards[i].spin_lock)
		atomic_store_rel_u64(&t.shards[i].published_meta_len, 0)
		atomic_store_rel_u64(&t.shards[i].cur_slot_table, 0)
		atomic_store_rel_u64(&t.shards[i].published_count, 0)
		if !isnil(t.shards[i].cold) {
			mut c := t.shards[i].cold
			for ci in 0 .. c.chunk_count {
				free_noscan(c.chunks[ci])
				c.chunks[ci] = unsafe { nil }
			}
			for gi in 0 .. atom_max_slot_gens {
				tbl := c.slot_tables[gi]
				if !isnil(tbl) {
					free_noscan(tbl)
					c.slot_tables[gi] = unsafe { nil }
				}
			}
			free_noscan(c)
			t.shards[i].cold = unsafe { nil }
		}
		for si in 0 .. atom_meta_segs {
			if !isnil(t.shards[i].meta_segs[si]) {
				free_noscan(t.shards[i].meta_segs[si])
				t.shards[i].meta_segs[si] = unsafe { nil }
			}
		}
		C.kestrel_spin_unlock(&t.shards[i].spin_lock)
	}
	t.preseeded_count = 0
}

// ============================================================================
// Per-thread NameCache: 4096 short (<=16B) + 2048 long (<=32B) slots
// Backed by unmanaged C.calloc (alloc_noscan_array) with C.memcpy 8-byte loads.
// ============================================================================

pub const name_cache_l0_bits = 7
pub const name_cache_l0_slots = 1 << name_cache_l0_bits // 128 (3 KiB, L1D-resident)
pub const name_cache_l0_mask = name_cache_l0_slots - 1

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
	l0    []ShortNameSlot
	short []ShortNameSlot
	long  []LongNameSlot
}

// new_name_cache allocates a per-thread 128-L0 / 4096-short / 2048-long NameCache on C heap.
@[must_use]
pub fn new_name_cache() NameCache {
	return NameCache{
		l0:    make_unmanaged_array[ShortNameSlot](name_cache_l0_slots, name_cache_l0_slots)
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

@[direct_array_access; noinline]
pub fn load_short_words_tail(buf []u8, pos int, len int) (u64, u64) {
	mut lo := u64(0)
	mut hi := u64(0)
	if len <= 0 {
		return 0, 0
	}
	if len <= 8 {
		mut k := len - 1
		for k >= 0 {
			lo = (lo << 8) | u64(buf[pos + k])
			k--
		}
		return lo, 0
	}
	lo = load_u64_le(buf, pos)
	mut k := len - 1
	for k >= 8 {
		hi = (hi << 8) | u64(buf[pos + k])
		k--
	}
	return lo, hi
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
		if len <= 8 {
			lo &= (~u64(0)) >> u64(((8 - len) << 3) & 63)
			hi = 0
		} else {
			hi &= (~u64(0)) >> u64(((16 - len) << 3) & 63)
		}
		return lo, hi
	}
	return load_short_words_tail(buf, pos, len)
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
	if c.l0.len == 0 {
		c.l0 = make_unmanaged_array[ShortNameSlot](name_cache_l0_slots, name_cache_l0_slots)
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

// get_or_intern_very_long resolves `buf[pos..pos+len]` for identifiers > 32 bytes.
// Callers with > 32 bytes never match TypeScript keywords (max keyword length is 11).
@[direct_array_access; noinline]
pub fn (mut c NameCache) get_or_intern_very_long(mut table AtomTable, buf []u8, pos int, len int) AtomId {
	if len <= 0 {
		return empty_atom_id
	}
	if c.long.len == 0 {
		c.long = make_unmanaged_array[LongNameSlot](name_cache_long_slots, name_cache_long_slots)
	}
	ptr := unsafe { &u8(buf.data) + pos }
	h := hash_ptr_32(ptr, len)
	key := u64(h) | (u64(1) << 63)
	idx := name_cache_index(key, u64(len), name_cache_long_bits)
	slot := c.long[idx]
	if slot.len == 0xffff && slot.w0 == key && slot.w1 == u64(len) && slot.atom != empty_atom_id {
		if table.equals_ptr(slot.atom, ptr, len) {
			return slot.atom
		}
	}
	atom := table.intern_ptr_with_hash(ptr, len, h)
	c.long[idx] = LongNameSlot{
		w0:   key
		w1:   u64(len)
		w2:   0
		w3:   0
		atom: atom
		kind: 0
		len:  0xffff
	}
	return atom
}

// reset zeroes all cached L0, short, and long name slots.
pub fn (mut c NameCache) reset() {
	unsafe {
		if c.l0.len > 0 && c.l0.data != nil {
			C.memset(c.l0.data, 0, uint(c.l0.len) * uint(sizeof(ShortNameSlot)))
		}
		if c.short.len > 0 && c.short.data != nil {
			C.memset(c.short.data, 0, uint(c.short.len) * uint(sizeof(ShortNameSlot)))
		}
		if c.long.len > 0 && c.long.data != nil {
			C.memset(c.long.data, 0, uint(c.long.len) * uint(sizeof(LongNameSlot)))
		}
	}
}

// free releases the C-heap L0, short, and long slot tables.
pub fn (mut c NameCache) free() {
	free_unmanaged_array(mut c.l0)
	free_unmanaged_array(mut c.short)
	free_unmanaged_array(mut c.long)
}
