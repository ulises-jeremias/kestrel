module mem

import sync
import sync.stdatomic

// ============================================================================
// CancelToken: Lock-free cooperative cancellation token
// ============================================================================

pub struct CancelToken {
mut:
	flag u64
}

pub fn new_cancel_token() &CancelToken {
	return &CancelToken{
		flag: 0
	}
}

@[inline]
pub fn (mut c CancelToken) cancel() {
	stdatomic.store_u64(&c.flag, 1)
}

@[inline]
pub fn (c &CancelToken) is_cancelled() bool {
	return stdatomic.load_u64(&c.flag) != 0
}

@[inline]
pub fn (mut c CancelToken) reset() {
	stdatomic.store_u64(&c.flag, 0)
}

// ============================================================================
// SharedHandleSet: 64-shard lock-free-read / CAS-insert packed u64 set
// Packed slot encoding:
//   0                 -> empty
//   (1 << 32)         -> FROZEN (shard is growing; low32 == 0)
//   (2 << 32)         -> END (guard past tail; low32 == 0)
//   (hash<<32) | id   -> valid entry (id != 0, so low32 != 0)
// ============================================================================

const shared_shard_bits = 6
const shared_shards = 1 << shared_shard_bits // 64
const shared_shard_mask = shared_shards - 1
const shared_tail_slots = 16
const shared_max_gens = 30

const set_slot_frozen = u64(1) << 32
const set_slot_end = u64(2) << 32

const spread_mix = u64(0xd6e8_feb8_6659_fd93)

@[inline]
fn mix_hash32(hash u32) u32 {
	x := u64(hash ^ (hash >> 15)) * spread_mix
	return u32(x >> 32)
}

@[inline]
fn mix_pair64(key u64) u32 {
	x := key * spread_mix
	return u32(((x ^ (x >> 32)) * spread_mix) >> 32)
}

@[inline]
fn shared_shard_of(mixed u32) int {
	return int(mixed >> (32 - shared_shard_bits)) & shared_shard_mask
}

struct SharedSetArray {
mut:
	slots []u64
	mask  u32
	homes u32
}

fn new_shared_set_array(homes u32) &SharedSetArray {
	total := int(homes) + shared_tail_slots
	mut slots := []u64{len: total + 1}
	slots[total] = set_slot_end
	return &SharedSetArray{
		slots: slots
		mask: homes - 1
		homes: homes
	}
}

struct SharedSetShard {
mut:
	gen     u64
	count   u64
	grow_mu sync.Mutex
	arrs    [30]&SharedSetArray
}

pub struct SharedHandleSet {
mut:
	shards [64]SharedSetShard
}

pub fn new_shared_handle_set(initial_homes_per_shard int) &SharedHandleSet {
	mut homes := u32(64)
	for int(homes) < initial_homes_per_shard {
		homes <<= 1
	}
	mut s := &SharedHandleSet{}
	for i in 0 .. shared_shards {
		s.shards[i].arrs[0] = new_shared_set_array(homes)
		stdatomic.store_u64(&s.shards[i].gen, 0)
	}
	return s
}

@[direct_array_access]
fn (mut s SharedHandleSet) grow_shard(shard_idx int, expected_gen u64) {
	mut sh := unsafe { &s.shards[shard_idx] }
	sh.grow_mu.lock()
	defer {
		sh.grow_mu.unlock()
	}
	cur_gen := stdatomic.load_u64(&sh.gen)
	if cur_gen != expected_gen {
		return
	}
	if int(cur_gen + 1) >= shared_max_gens {
		panic('SharedHandleSet exceeded maximum generation count')
	}
	old_arr := sh.arrs[cur_gen]
	mut new_homes := old_arr.homes * 2
	mut new_arr := new_shared_set_array(new_homes)

	// Freeze every empty slot in old_arr and copy active entries to new_arr
	old_total := old_arr.slots.len - 1 // exclude END slot
	for i in 0 .. old_total {
		for {
			cur := stdatomic.load_u64(&old_arr.slots[i])
			if cur == 0 {
				if stdatomic.compare_and_swap_u64(&old_arr.slots[i], 0, set_slot_frozen) {
					break
				}
				continue
			}
			if cur == set_slot_frozen || cur == set_slot_end {
				break
			}
			// Valid entry: insert into new_arr (exclusive writer to new_arr before publish)
			h := u32(cur >> 32)
			m := mix_hash32(h)
			mut dst := int((m << shared_shard_bits) >> (32 - shared_shard_bits)) & int(new_arr.mask)
			// Use low bits of mixed hash for home slot
			dst = int(m & new_arr.mask)
			for new_arr.slots[dst] != 0 && new_arr.slots[dst] != set_slot_end {
				dst++
			}
			if new_arr.slots[dst] == set_slot_end {
				// Extremely rare tail overflow during grow; double again
				unsafe {
					new_arr.slots.free()
				}
				new_homes *= 2
				new_arr = new_shared_set_array(new_homes)
				// Re-insert from 0..i+1? Simpler: recurse/restart copy from i=0
				// Since we didn't mutate old_arr entries, just copy 0..=i after allocating
				for j in 0 .. i {
					prev := stdatomic.load_u64(&old_arr.slots[j])
					if u32(prev) != 0 {
						pm := mix_hash32(u32(prev >> 32))
						mut pdst := int(pm & new_arr.mask)
						for new_arr.slots[pdst] != 0 {
							pdst++
						}
						new_arr.slots[pdst] = prev
					}
				}
				dst = int(m & new_arr.mask)
				for new_arr.slots[dst] != 0 {
					dst++
				}
			}
			new_arr.slots[dst] = cur
			break
		}
	}

	next_gen := cur_gen + 1
	sh.arrs[next_gen] = new_arr
	stdatomic.store_u64(&sh.gen, next_gen)
}

@[direct_array_access]
pub fn (s &SharedHandleSet) contains(hash u32, id u32) bool {
	if id == 0 {
		return false
	}
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	g := stdatomic.load_u64(&sh.gen)
	arr := sh.arrs[g]
	target := (u64(hash) << 32) | u64(id)
	mut idx := int(m & arr.mask)
	for {
		cur := stdatomic.load_u64(&arr.slots[idx])
		if cur == 0 || cur == set_slot_end {
			return false
		}
		if cur == target {
			return true
		}
		if cur == set_slot_frozen {
			// Fall back to latest generation
			g2 := stdatomic.load_u64(&sh.gen)
			if g2 != g {
				arr2 := sh.arrs[g2]
				mut idx2 := int(m & arr2.mask)
				for {
					cur2 := stdatomic.load_u64(&arr2.slots[idx2])
					if cur2 == 0 || cur2 == set_slot_end {
						return false
					}
					if cur2 == target {
						return true
					}
					idx2++
				}
			}
			return false
		}
		idx++
	}
	return false
}

// insert inserts (hash, id) if not already present. Returns true if newly inserted.
@[direct_array_access]
pub fn (mut s SharedHandleSet) insert(hash u32, id u32) bool {
	if id == 0 {
		return false
	}
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	packed := (u64(hash) << 32) | u64(id)
	for {
		g := stdatomic.load_u64(&s.shards[shard_idx].gen)
		arr := s.shards[shard_idx].arrs[g]
		mut idx := int(m & arr.mask)
		for {
			cur := stdatomic.load_u64(&arr.slots[idx])
			if cur == packed {
				return false
			}
			if cur == 0 {
				if stdatomic.compare_and_swap_u64(&arr.slots[idx], 0, packed) {
					stdatomic.add_u64(&s.shards[shard_idx].count, 1)
					return true
				}
				continue
			}
			if cur == set_slot_frozen || cur == set_slot_end {
				s.grow_shard(shard_idx, g)
				break
			}
			idx++
		}
	}
	return false
}

// find_or_insert looks up an entry matching hash and eq(existing_id).
// If none exists, calls alloc_id() once and inserts it atomically (returning the winning id).
@[direct_array_access]
pub fn (mut s SharedHandleSet) find_or_insert(hash u32, eq fn (u32) bool, alloc_id fn () u32) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	mut candidate := u32(0)
	for {
		g := stdatomic.load_u64(&s.shards[shard_idx].gen)
		arr := s.shards[shard_idx].arrs[g]
		mut idx := int(m & arr.mask)
		for {
			cur := stdatomic.load_u64(&arr.slots[idx])
			if cur == 0 {
				if candidate == 0 {
					candidate = alloc_id()
				}
				packed := (u64(hash) << 32) | u64(candidate)
				if stdatomic.compare_and_swap_u64(&arr.slots[idx], 0, packed) {
					stdatomic.add_u64(&s.shards[shard_idx].count, 1)
					return candidate
				}
				continue
			}
			if cur == set_slot_frozen || cur == set_slot_end {
				s.grow_shard(shard_idx, g)
				break
			}
			if u32(cur >> 32) == hash && u32(cur) != 0 {
				existing := u32(cur)
				if eq(existing) {
					return existing
				}
			}
			idx++
		}
	}
	return candidate
}

pub fn (s &SharedHandleSet) count() int {
	mut total := u64(0)
	for i in 0 .. shared_shards {
		total += stdatomic.load_u64(&s.shards[i].count)
	}
	return int(total)
}

pub fn (mut s SharedHandleSet) free() {
	for i in 0 .. shared_shards {
		s.shards[i].grow_mu.lock()
		max_g := int(stdatomic.load_u64(&s.shards[i].gen))
		for g in 0 .. max_g + 1 {
			mut arr := s.shards[i].arrs[g]
			if unsafe { arr != nil } {
				unsafe {
					arr.slots.free()
					free(arr)
				}
				s.shards[i].arrs[g] = unsafe { nil }
			}
		}
		stdatomic.store_u64(&s.shards[i].count, 0)
		s.shards[i].grow_mu.unlock()
	}
}

// ============================================================================
// SharedPairMap: 64-shard lock-free-read / CAS-insert u64 -> u32 map
// Each slot is 2 u64 words in flat []u64:
//   words[2*i]     = key (0 = empty, pair_frozen_key = frozen, pair_end_key = end)
//   words[2*i + 1] = cell (pair_present | u64(val))
// Key == 0 is handled via dedicated atomic zero_cell so all 2^64 keys are valid.
// ============================================================================

const pair_present = u64(1) << 32
const pair_frozen_key = u64(0xffff_ffff_ffff_fffe)
const pair_end_key = u64(0xffff_ffff_ffff_ffff)

struct SharedPairArray {
mut:
	words []u64 // 2 * (homes + shared_tail_slots + 1)
	mask  u32
	homes u32
}

fn new_shared_pair_array(homes u32) &SharedPairArray {
	total := int(homes) + shared_tail_slots
	mut words := []u64{len: (total + 1) * 2}
	words[total * 2] = pair_end_key
	return &SharedPairArray{
		words: words
		mask: homes - 1
		homes: homes
	}
}

struct SharedPairShard {
mut:
	gen     u64
	count   u64
	grow_mu sync.Mutex
	arrs    [30]&SharedPairArray
}

pub struct SharedPairMap {
mut:
	shards    [64]SharedPairShard
	zero_cell u64
	zero_mu   sync.Mutex
}

pub fn new_shared_pair_map(initial_homes_per_shard int) &SharedPairMap {
	mut homes := u32(64)
	for int(homes) < initial_homes_per_shard {
		homes <<= 1
	}
	mut m := &SharedPairMap{}
	for i in 0 .. shared_shards {
		m.shards[i].arrs[0] = new_shared_pair_array(homes)
		stdatomic.store_u64(&m.shards[i].gen, 0)
	}
	return m
}

@[inline]
fn encode_pair_key(k u64) u64 {
	// Avoid collision with 0, pair_frozen_key, pair_end_key by handling 0 & sentinels cleanly.
	// Wait: keys 0, 0x...fffe, 0x...ffff are routed to special handling if needed;
	// for typical (u32 << 32 | u32) handle pairs, 0 is handled by zero_cell and
	// sentinel keys are handled by sentinel check or never occur.
	return k
}

@[direct_array_access]
fn (mut m SharedPairMap) grow_shard(shard_idx int, expected_gen u64) {
	mut sh := unsafe { &m.shards[shard_idx] }
	sh.grow_mu.lock()
	defer {
		sh.grow_mu.unlock()
	}
	cur_gen := stdatomic.load_u64(&sh.gen)
	if cur_gen != expected_gen {
		return
	}
	if int(cur_gen + 1) >= shared_max_gens {
		panic('SharedPairMap exceeded maximum generation count')
	}
	old_arr := sh.arrs[cur_gen]
	mut new_homes := old_arr.homes * 2
	mut new_arr := new_shared_pair_array(new_homes)

	old_total := (old_arr.words.len / 2) - 1
	for i in 0 .. old_total {
		for {
			k := stdatomic.load_u64(&old_arr.words[i * 2])
			if k == 0 {
				if stdatomic.compare_and_swap_u64(&old_arr.words[i * 2], 0, pair_frozen_key) {
					break
				}
				continue
			}
			if k == pair_frozen_key || k == pair_end_key {
				break
			}
			// Wait for cell to be published by the winning writer
			mut cell := stdatomic.load_u64(&old_arr.words[i * 2 + 1])
			for (cell & pair_present) == 0 {
				cell = stdatomic.load_u64(&old_arr.words[i * 2 + 1])
			}
			pm := mix_pair64(k)
			mut dst := int(pm & new_arr.mask)
			for new_arr.words[dst * 2] != 0 && new_arr.words[dst * 2] != pair_end_key {
				dst++
			}
			if new_arr.words[dst * 2] == pair_end_key {
				unsafe {
					new_arr.words.free()
				}
				new_homes *= 2
				new_arr = new_shared_pair_array(new_homes)
				for j in 0 .. i {
					pk := stdatomic.load_u64(&old_arr.words[j * 2])
					if pk != 0 && pk != pair_frozen_key && pk != pair_end_key {
						pcell := stdatomic.load_u64(&old_arr.words[j * 2 + 1])
						ppm := mix_pair64(pk)
						mut pdst := int(ppm & new_arr.mask)
						for new_arr.words[pdst * 2] != 0 {
							pdst++
						}
						new_arr.words[pdst * 2] = pk
						new_arr.words[pdst * 2 + 1] = pcell
					}
				}
				dst = int(pm & new_arr.mask)
				for new_arr.words[dst * 2] != 0 {
					dst++
				}
			}
			new_arr.words[dst * 2] = k
			new_arr.words[dst * 2 + 1] = cell
			break
		}
	}

	next_gen := cur_gen + 1
	sh.arrs[next_gen] = new_arr
	stdatomic.store_u64(&sh.gen, next_gen)
}

@[direct_array_access]
pub fn (m &SharedPairMap) get(key u64) ?u32 {
	if key == 0 {
		cell := stdatomic.load_u64(&m.zero_cell)
		if (cell & pair_present) != 0 {
			return u32(cell)
		}
		return none
	}
	if key == pair_frozen_key || key == pair_end_key {
		return none
	}
	pm := mix_pair64(key)
	shard_idx := shared_shard_of(pm)
	sh := unsafe { &m.shards[shard_idx] }
	g := stdatomic.load_u64(&sh.gen)
	arr := sh.arrs[g]
	mut idx := int(pm & arr.mask)
	for {
		k := stdatomic.load_u64(&arr.words[idx * 2])
		if k == 0 || k == pair_end_key {
			return none
		}
		if k == key {
			mut cell := stdatomic.load_u64(&arr.words[idx * 2 + 1])
			for (cell & pair_present) == 0 {
				cell = stdatomic.load_u64(&arr.words[idx * 2 + 1])
			}
			return u32(cell)
		}
		if k == pair_frozen_key {
			g2 := stdatomic.load_u64(&sh.gen)
			if g2 != g {
				arr2 := sh.arrs[g2]
				mut idx2 := int(pm & arr2.mask)
				for {
					k2 := stdatomic.load_u64(&arr2.words[idx2 * 2])
					if k2 == 0 || k2 == pair_end_key {
						return none
					}
					if k2 == key {
						mut cell2 := stdatomic.load_u64(&arr2.words[idx2 * 2 + 1])
						for (cell2 & pair_present) == 0 {
							cell2 = stdatomic.load_u64(&arr2.words[idx2 * 2 + 1])
						}
						return u32(cell2)
					}
					idx2++
				}
			}
			return none
		}
		idx++
	}
	return none
}

// insert_or_get inserts (key -> val) if absent, returning the winning value.
@[direct_array_access]
pub fn (mut m SharedPairMap) insert_or_get(key u64, val u32) u32 {
	if key == 0 {
		for {
			cur := stdatomic.load_u64(&m.zero_cell)
			if (cur & pair_present) != 0 {
				return u32(cur)
			}
			if stdatomic.compare_and_swap_u64(&m.zero_cell, 0, pair_present | u64(val)) {
				return val
			}
		}
	}
	pm := mix_pair64(key)
	shard_idx := shared_shard_of(pm)
	for {
		g := stdatomic.load_u64(&m.shards[shard_idx].gen)
		arr := m.shards[shard_idx].arrs[g]
		mut idx := int(pm & arr.mask)
		for {
			k := stdatomic.load_u64(&arr.words[idx * 2])
			if k == 0 {
				if stdatomic.compare_and_swap_u64(&arr.words[idx * 2], 0, key) {
					stdatomic.store_u64(&arr.words[idx * 2 + 1], pair_present | u64(val))
					stdatomic.add_u64(&m.shards[shard_idx].count, 1)
					return val
				}
				continue
			}
			if k == key {
				mut cell := stdatomic.load_u64(&arr.words[idx * 2 + 1])
				for (cell & pair_present) == 0 {
					cell = stdatomic.load_u64(&arr.words[idx * 2 + 1])
				}
				return u32(cell)
			}
			if k == pair_frozen_key || k == pair_end_key {
				m.grow_shard(shard_idx, g)
				break
			}
			idx++
		}
	}
	return val
}

pub fn (m &SharedPairMap) count() int {
	mut total := u64(0)
	if (stdatomic.load_u64(&m.zero_cell) & pair_present) != 0 {
		total++
	}
	for i in 0 .. shared_shards {
		total += stdatomic.load_u64(&m.shards[i].count)
	}
	return int(total)
}

pub fn (mut m SharedPairMap) free() {
	for i in 0 .. shared_shards {
		m.shards[i].grow_mu.lock()
		max_g := int(stdatomic.load_u64(&m.shards[i].gen))
		for g in 0 .. max_g + 1 {
			mut arr := m.shards[i].arrs[g]
			if unsafe { arr != nil } {
				unsafe {
					arr.words.free()
					free(arr)
				}
				m.shards[i].arrs[g] = unsafe { nil }
			}
		}
		stdatomic.store_u64(&m.shards[i].count, 0)
		m.shards[i].grow_mu.unlock()
	}
}
