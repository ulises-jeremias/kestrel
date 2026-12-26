module mem

import sync
import sync.stdatomic

// ============================================================================
// CancelToken: Lock-free cooperative cancellation token
// ============================================================================

@[noinit]
pub struct CancelToken {
mut:
	flag u64
}

// new_cancel_token allocates an uncancelled atomic CancelToken.
@[must_use]
pub fn new_cancel_token() &CancelToken {
	return &CancelToken{
		flag: 0
	}
}

// cancel signals cooperative cancellation to all observing workers.
@[inline]
pub fn (mut c CancelToken) cancel() {
	stdatomic.store_u64(&c.flag, 1)
}

// is_cancelled returns true if cancellation has been requested.
@[inline; must_use; noalloc]
pub fn (c &CancelToken) is_cancelled() bool {
	return _unlikely_(stdatomic.load_u64(&c.flag) != 0)
}

// reset clears the cancellation flag back to false.
@[inline]
pub fn (mut c CancelToken) reset() {
	stdatomic.store_u64(&c.flag, 0)
}

// ============================================================================
// SharedHandleSet: 64-shard lock-free-read / CAS-insert packed u64 set
// Backed by unmanaged C.calloc (alloc_noscan_array) so Boehm GC never traces slots.
// Packed slot encoding:
//   0                 -> empty
//   (1 << 32)         -> FROZEN (shard is growing/shrinking; low32 == 0)
//   (2 << 32)         -> END (guard past tail; low32 == 0)
//   (hash<<32) | id   -> valid entry (id != 0, so low32 != 0)
// Concurrency-safe mid-run reclaim_retired() via 2-epoch alternating 32-slot pins.
// ============================================================================

const shared_shard_bits = 6
const shared_shards = 1 << shared_shard_bits // 64
const shared_shard_mask = shared_shards - 1
const shared_tail_slots = 32
const shared_max_gens = 30
const shared_pin_slots = 64

const set_slot_frozen = u64(1) << 32
const set_slot_end = u64(2) << 32

const spread_mix = u64(0xd6e8_feb8_6659_fd93)

@[aligned: 64]
struct SharedPinSlot {
mut:
	active u64
}

@[ignore_overflow; inline; noalloc]
fn shared_pin_index(local_addr voidptr) int {
	a := u64(local_addr)
	x := (a >> 12) ^ (a >> 21)
	return int(((x ^ (x >> 13)) * u64(0x9e37_79b9_7f4a_7c15)) >> 58) & (shared_pin_slots - 1)
}

@[ignore_overflow; inline; noalloc]
fn mix_hash32(hash u32) u32 {
	x := u64(hash ^ (hash >> 15)) * spread_mix
	return u32(x >> 32)
}

@[ignore_overflow; inline; noalloc]
fn mix_pair64(key u64) u32 {
	h := (key ^ (key >> 27)) * u64(0x94d0_49bb_1331_11eb)
	return u32(h ^ (h >> 32))
}

@[inline; noalloc]
fn shared_shard_of(mixed u32) int {
	return int(mixed >> (32 - shared_shard_bits)) & shared_shard_mask
}

struct SharedSetArray {
mut:
	slots    &u64 = unsafe { nil }
	max_load u64
	total    int // homes + shared_tail_slots
	mask     u32
	homes    u32
}

fn new_shared_set_array(homes u32) &SharedSetArray {
	total := int(homes) + shared_tail_slots
	slots := alloc_noscan_array[u64](total + 1)
	unsafe {
		slots[total] = set_slot_end
	}
	mut arr := alloc_noscan_item[SharedSetArray]()
	arr.slots = slots
	arr.max_load = u64(homes - (homes >> 2)) // 75% load bound
	arr.total = total
	arr.mask = homes - 1
	arr.homes = homes
	return arr
}

@[aligned: 64]
struct SharedSetShard {
mut:
	gen            u64
	arrs           [30]&SharedSetArray // arrs[0..6] share cache line 0 with gen (read-only between grows)
	count          u64
	grow_mu        sync.Mutex
	retired_count  int
	retired_arrays [30]&SharedSetArray
}

@[noinit]
pub struct SharedHandleSet {
mut:
	shards     [64]SharedSetShard
	epoch      u64
	pins       [2][64]SharedPinSlot
	reclaim_mu sync.Mutex
}

// new_shared_handle_set creates a 64-shard concurrent handle set sized for `initial_homes_per_shard`.
@[must_use]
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

// new_shared_handle_set_with_cap creates a 64-shard concurrent handle set starting as small as 16 homes/shard.
@[must_use]
pub fn new_shared_handle_set_with_cap(initial_shard_cap int) &SharedHandleSet {
	mut homes := u32(16)
	for int(homes) < initial_shard_cap {
		homes <<= 1
	}
	mut s := &SharedHandleSet{}
	for i in 0 .. shared_shards {
		s.shards[i].arrs[0] = new_shared_set_array(homes)
		stdatomic.store_u64(&s.shards[i].gen, 0)
	}
	return s
}

// new_shared_handle_set_total creates a 64-shard concurrent handle set sized for `total_cap`
// entries across all 64 shards (dividing `total_cap` by 64, min 16 homes/shard).
@[must_use]
pub fn new_shared_handle_set_total(total_cap int) &SharedHandleSet {
	per_shard := if total_cap <= 0 {
		16
	} else {
		(total_cap + shared_shards - 1) >> shared_shard_bits
	}
	return new_shared_handle_set_with_cap(per_shard)
}

@[direct_array_access; inline]
fn (mut s SharedHandleSet) enter_pin(pin_idx int) int {
	mut e := int(stdatomic.load_u64(&s.epoch) & 1)
	for {
		stdatomic.add_u64(&s.pins[e][pin_idx].active, 1)
		e2 := int(stdatomic.load_u64(&s.epoch) & 1)
		if _likely_(e2 == e) {
			return e
		}
		stdatomic.sub_u64(&s.pins[e][pin_idx].active, 1)
		e = e2
	}
	return e
}

@[direct_array_access; inline]
fn (mut s SharedHandleSet) exit_pin(e int, pin_idx int) {
	stdatomic.sub_u64(&s.pins[e][pin_idx].active, 1)
}

fn migrate_set_shard_locked(mut sh SharedSetShard, cur_gen u64, target_homes u32) {
	if int(cur_gen + 1) >= shared_max_gens {
		panic('SharedHandleSet exceeded maximum generation count')
	}
	old_arr := sh.arrs[cur_gen]
	mut new_homes := if target_homes >= 16 { target_homes } else { old_arr.homes * 2 }
	mut new_arr := new_shared_set_array(new_homes)

	// Freeze every empty slot in old_arr and copy active entries to new_arr
	old_total := old_arr.total
	for i in 0 .. old_total {
		for {
			cur := stdatomic.load_u64(unsafe { &old_arr.slots[i] })
			if cur == 0 {
				if stdatomic.compare_and_swap_u64(unsafe { &old_arr.slots[i] }, 0, set_slot_frozen) {
					break
				}
				continue
			}
			if cur == set_slot_frozen || cur == set_slot_end {
				break
			}
			h := u32(cur >> 32)
			m := mix_hash32(h)
			mut dst := int(m & new_arr.mask)
			for unsafe { new_arr.slots[dst] } != 0 && unsafe { new_arr.slots[dst] } != set_slot_end {
				dst++
			}
			if unsafe { new_arr.slots[dst] } == set_slot_end {
				free_noscan(new_arr.slots)
				free_noscan(new_arr)
				new_homes *= 2
				new_arr = new_shared_set_array(new_homes)
				for j in 0 .. i {
					prev := stdatomic.load_u64(unsafe { &old_arr.slots[j] })
					if u32(prev) != 0 {
						pm := mix_hash32(u32(prev >> 32))
						mut pdst := int(pm & new_arr.mask)
						for unsafe { new_arr.slots[pdst] } != 0 {
							pdst++
						}
						unsafe {
							new_arr.slots[pdst] = prev
						}
					}
				}
				dst = int(m & new_arr.mask)
				for unsafe { new_arr.slots[dst] } != 0 {
					dst++
				}
			}
			unsafe {
				new_arr.slots[dst] = cur
			}
			break
		}
	}

	next_gen := cur_gen + 1
	sh.arrs[next_gen] = new_arr
	stdatomic.store_u64(&sh.gen, next_gen)
	if sh.retired_count < shared_max_gens {
		sh.retired_arrays[sh.retired_count] = old_arr
		sh.retired_count++
	}
}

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
	migrate_set_shard_locked(mut sh, cur_gen, 0)
}

// contains checks lock-free whether `(hash, id)` is present in the set.
@[direct_array_access]
pub fn (s &SharedHandleSet) contains(hash u32, id u32) bool {
	if id == 0 {
		return false
	}
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	target := (u64(hash) << 32) | u64(id)
	mut ms := unsafe { s }
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := ms.enter_pin(pin_idx)
	g = stdatomic.load_u64(&sh.gen)
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		mut idx := int(m & arr.mask)
		for {
			cur := stdatomic.load_u64(unsafe { &arr.slots[idx] })
			if _unlikely_(u32(cur) == 0) {
				if cur == set_slot_frozen {
					mut g2 := stdatomic.load_u64(&sh.gen)
					for g2 == g {
						g2 = stdatomic.load_u64(&sh.gen)
					}
					g = g2
					break
				}
				ms.exit_pin(e, pin_idx)
				return false
			}
			if cur == target {
				ms.exit_pin(e, pin_idx)
				return true
			}
			idx++
		}
	}
	ms.exit_pin(e, pin_idx)
	return false
}

// find performs a lock-free lookup matching hash and eq(existing_id). Returns 0 if absent.
pub fn (s &SharedHandleSet) find(hash u32, eq fn (u32) bool) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	mut ms := unsafe { s }
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := ms.enter_pin(pin_idx)
	g = stdatomic.load_u64(&sh.gen)
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		mut idx := int(m & arr.mask)
		for {
			cur := stdatomic.load_u64(unsafe { &arr.slots[idx] })
			existing := u32(cur)
			if _unlikely_(existing == 0) {
				if cur == set_slot_frozen {
					mut g2 := stdatomic.load_u64(&sh.gen)
					for g2 == g {
						g2 = stdatomic.load_u64(&sh.gen)
					}
					g = g2
					break
				}
				ms.exit_pin(e, pin_idx)
				return 0
			}
			if u32(cur >> 32) == hash && eq(existing) {
				ms.exit_pin(e, pin_idx)
				return existing
			}
			idx++
		}
	}
	ms.exit_pin(e, pin_idx)
	return 0
}

// find_ctx performs a zero-allocation lock-free lookup using a caller context pointer.
pub fn (s &SharedHandleSet) find_ctx(hash u32, ctx voidptr, eq fn (voidptr, u32) bool) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	mut ms := unsafe { s }
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := ms.enter_pin(pin_idx)
	g = stdatomic.load_u64(&sh.gen)
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		mut idx := int(m & arr.mask)
		for {
			cur := stdatomic.load_u64(unsafe { &arr.slots[idx] })
			existing := u32(cur)
			if _unlikely_(existing == 0) {
				if cur == set_slot_frozen {
					mut g2 := stdatomic.load_u64(&sh.gen)
					for g2 == g {
						g2 = stdatomic.load_u64(&sh.gen)
					}
					g = g2
					break
				}
				ms.exit_pin(e, pin_idx)
				return 0
			}
			if u32(cur >> 32) == hash && eq(ctx, existing) {
				ms.exit_pin(e, pin_idx)
				return existing
			}
			idx++
		}
	}
	ms.exit_pin(e, pin_idx)
	return 0
}

// insert inserts (hash, id) if not already present. Returns true if newly inserted.
pub fn (mut s SharedHandleSet) insert(hash u32, id u32) bool {
	if id == 0 {
		return false
	}
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	packed := (u64(hash) << 32) | u64(id)
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := s.enter_pin(pin_idx)
	for {
		g = stdatomic.load_u64(&sh.gen)
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		max_load := arr.max_load
		mut idx := int(m & arr.mask)
		for {
			cur := stdatomic.load_u64(unsafe { &arr.slots[idx] })
			if cur == packed {
				s.exit_pin(e, pin_idx)
				return false
			}
			if _unlikely_(u32(cur) == 0) {
				if cur != 0 || stdatomic.load_u64(&sh.count) >= max_load {
					s.grow_shard(shard_idx, g)
					break
				}
				if stdatomic.compare_and_swap_u64(unsafe { &arr.slots[idx] }, 0, packed) {
					stdatomic.add_u64(&sh.count, 1)
					s.exit_pin(e, pin_idx)
					return true
				}
				continue
			}
			idx++
		}
	}
	s.exit_pin(e, pin_idx)
	return false
}

// find_or_insert looks up an entry matching hash and eq(existing_id).
// Only calls alloc_id() when hitting an empty slot (speculative-avoidance).
pub fn (mut s SharedHandleSet) find_or_insert(hash u32, eq fn (u32) bool, alloc_id fn () u32) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	mut candidate := u32(0)
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := s.enter_pin(pin_idx)
	for {
		g = stdatomic.load_u64(&sh.gen)
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		max_load := arr.max_load
		mut idx := int(m & arr.mask)
		for {
			cur := stdatomic.load_u64(unsafe { &arr.slots[idx] })
			existing := u32(cur)
			if _unlikely_(existing == 0) {
				if cur != 0 || stdatomic.load_u64(&sh.count) >= max_load {
					s.grow_shard(shard_idx, g)
					break
				}
				if candidate == 0 {
					candidate = alloc_id()
				}
				packed := (u64(hash) << 32) | u64(candidate)
				if stdatomic.compare_and_swap_u64(unsafe { &arr.slots[idx] }, 0, packed) {
					stdatomic.add_u64(&sh.count, 1)
					s.exit_pin(e, pin_idx)
					return candidate
				}
				continue
			}
			if u32(cur >> 32) == hash && eq(existing) {
				s.exit_pin(e, pin_idx)
				return existing
			}
			idx++
		}
	}
	s.exit_pin(e, pin_idx)
	return candidate
}

// find_or_insert_ctx is the zero-closure-allocation variant of find_or_insert.
@[direct_array_access]
pub fn (mut s SharedHandleSet) find_or_insert_ctx(hash u32, ctx voidptr, eq fn (voidptr, u32) bool, alloc_fn fn (voidptr) u32) u32 {
	m := mix_hash32(hash)
	shard_idx := shared_shard_of(m)
	sh := unsafe { &s.shards[shard_idx] }
	mut candidate := u32(0)
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := s.enter_pin(pin_idx)
	for {
		g = stdatomic.load_u64(&sh.gen)
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		max_load := arr.max_load
		mut idx := int(m & arr.mask)
		for {
			cur := stdatomic.load_u64(unsafe { &arr.slots[idx] })
			existing := u32(cur)
			if _unlikely_(existing == 0) {
				if cur != 0 || stdatomic.load_u64(&sh.count) >= max_load {
					s.grow_shard(shard_idx, g)
					break
				}
				if candidate == 0 {
					candidate = alloc_fn(ctx)
				}
				packed := (u64(hash) << 32) | u64(candidate)
				if stdatomic.compare_and_swap_u64(unsafe { &arr.slots[idx] }, 0, packed) {
					stdatomic.add_u64(&sh.count, 1)
					s.exit_pin(e, pin_idx)
					return candidate
				}
				continue
			}
			if u32(cur >> 32) == hash && eq(ctx, existing) {
				s.exit_pin(e, pin_idx)
				return existing
			}
			idx++
		}
	}
	s.exit_pin(e, pin_idx)
	return candidate
}

// count returns total active entries across all 64 shards.
pub fn (s &SharedHandleSet) count() int {
	mut total := u64(0)
	for i in 0 .. shared_shards {
		total += stdatomic.load_u64(&s.shards[i].count)
	}
	return int(total)
}

// total_homes returns total primary home slots allocated across all 64 shards.
pub fn (s &SharedHandleSet) total_homes() int {
	mut total := 0
	mut ms := unsafe { s }
	mut dummy := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&dummy) })
	e := ms.enter_pin(pin_idx)
	for i in 0 .. shared_shards {
		g := stdatomic.load_u64(&s.shards[i].gen)
		arr := s.shards[i].arrs[g]
		if unsafe { arr != nil } {
			total += int(arr.homes)
		}
	}
	ms.exit_pin(e, pin_idx)
	return total
}

// shrink compacts over-provisioned shards (>= 64 homes/shard and < 25% load) and reclaims old buffers.
pub fn (mut s SharedHandleSet) shrink() {
	for i in 0 .. shared_shards {
		mut sh := unsafe { &s.shards[i] }
		sh.grow_mu.lock()
		cur_gen := stdatomic.load_u64(&sh.gen)
		old_arr := sh.arrs[cur_gen]
		if unsafe { old_arr != nil } && old_arr.homes >= 64 {
			cnt := int(stdatomic.load_u64(&sh.count))
			if cnt * 4 < int(old_arr.homes) {
				mut target := u32(16)
				need := cnt * 2
				for int(target) < need {
					target <<= 1
				}
				if target < old_arr.homes {
					migrate_set_shard_locked(mut sh, cur_gen, target)
				}
			}
		}
		sh.grow_mu.unlock()
	}
	s.reclaim_retired()
}

// reclaim_retired safely frees superseded shard generation buffers even while concurrent
// readers and writers are active (2-epoch flip guarantees bounded, starvation-free drain).
pub fn (mut s SharedHandleSet) reclaim_retired() {
	s.reclaim_mu.lock()
	defer {
		s.reclaim_mu.unlock()
	}
	cur_e := int(stdatomic.load_u64(&s.epoch) & 1)
	other_e := cur_e ^ 1
	// Ensure no stale readers linger in the inactive epoch before collecting and flipping.
	for p in 0 .. shared_pin_slots {
		for stdatomic.load_u64(&s.pins[other_e][p].active) != 0 {
		}
	}

	mut to_free := new_unmanaged_buf[&SharedSetArray](64)
	mut max_gens := [64]int{}
	for i in 0 .. shared_shards {
		s.shards[i].grow_mu.lock()
		max_gens[i] = int(stdatomic.load_u64(&s.shards[i].gen))
		for ri in 0 .. s.shards[i].retired_count {
			arr := s.shards[i].retired_arrays[ri]
			if unsafe { arr != nil } {
				to_free.push(arr)
				s.shards[i].retired_arrays[ri] = unsafe { nil }
			}
		}
		s.shards[i].retired_count = 0
		s.shards[i].grow_mu.unlock()
	}
	if to_free.len == 0 {
		to_free.free()
		return
	}
	// Flip epoch so all new operations enter `other_e`, making `cur_e` strictly drain to 0.
	stdatomic.store_u64(&s.epoch, u64(other_e))
	for p in 0 .. shared_pin_slots {
		for stdatomic.load_u64(&s.pins[cur_e][p].active) != 0 {
		}
	}
	for i in 0 .. shared_shards {
		s.shards[i].grow_mu.lock()
		for g in 0 .. max_gens[i] {
			s.shards[i].arrs[g] = unsafe { nil }
		}
		s.shards[i].grow_mu.unlock()
	}
	for ri in 0 .. to_free.len {
		arr := to_free.get(ri)
		free_noscan(arr.slots)
		free_noscan(arr)
	}
	to_free.free()
}

// free releases all active and retired shard backing buffers.
pub fn (mut s SharedHandleSet) free() {
	s.reclaim_mu.lock()
	for i in 0 .. shared_shards {
		s.shards[i].grow_mu.lock()
		for ri in 0 .. s.shards[i].retired_count {
			rarr := s.shards[i].retired_arrays[ri]
			if unsafe { rarr != nil } {
				for g in 0 .. shared_max_gens {
					if s.shards[i].arrs[g] == rarr {
						s.shards[i].arrs[g] = unsafe { nil }
					}
				}
				free_noscan(rarr.slots)
				free_noscan(rarr)
				s.shards[i].retired_arrays[ri] = unsafe { nil }
			}
		}
		s.shards[i].retired_count = 0
		max_g := int(stdatomic.load_u64(&s.shards[i].gen))
		for g in 0 .. max_g + 1 {
			arr := s.shards[i].arrs[g]
			if unsafe { arr != nil } {
				free_noscan(arr.slots)
				free_noscan(arr)
				s.shards[i].arrs[g] = unsafe { nil }
			}
		}
		stdatomic.store_u64(&s.shards[i].gen, 0)
		stdatomic.store_u64(&s.shards[i].count, 0)
		s.shards[i].grow_mu.unlock()
	}
	s.reclaim_mu.unlock()
}

// ============================================================================
// SharedPairMap: 64-shard lock-free-read / CAS-insert u64 -> u32 map
// Backed by unmanaged C.calloc (alloc_noscan_array) so Boehm GC never traces slots.
// Each slot is 2 u64 words:
//   words[2*i]     = key (0 = empty, pair_frozen_key = frozen, pair_end_key = end)
//   words[2*i + 1] = cell (pair_present | u64(val), or 0 while reserved)
// Keys 0, pair_frozen_key, pair_end_key are handled via dedicated atomic cells
// so all 2^64 u64 keys are valid.
// Concurrency-safe mid-run reclaim_retired() via 2-epoch alternating 32-slot pins.
// ============================================================================

const pair_present = u64(1) << 32
const pair_reserving = u64(1) << 33
const pair_frozen_key = u64(0xffff_ffff_ffff_fffe)
const pair_end_key = u64(0xffff_ffff_ffff_ffff)

struct SharedPairArray {
mut:
	words    &u64 = unsafe { nil } // 2 * (homes + shared_tail_slots + 1)
	max_load u64
	total    int // homes + shared_tail_slots
	mask     u32
	homes    u32
}

fn new_shared_pair_array(homes u32) &SharedPairArray {
	total := int(homes) + shared_tail_slots
	words := alloc_noscan_array[u64]((total + 1) * 2)
	unsafe {
		words[total * 2] = pair_end_key
	}
	mut arr := alloc_noscan_item[SharedPairArray]()
	arr.words = words
	arr.max_load = u64(homes - (homes >> 2)) // 75% load bound
	arr.total = total
	arr.mask = homes - 1
	arr.homes = homes
	return arr
}

@[aligned: 64]
struct SharedPairShard {
mut:
	gen            u64
	arrs           [30]&SharedPairArray // arrs[0..6] share cache line 0 with gen (read-only between grows)
	count          u64
	grow_mu        sync.Mutex
	retired_count  int
	retired_arrays [30]&SharedPairArray
}

@[noinit]
pub struct SharedPairMap {
mut:
	shards          [64]SharedPairShard
	epoch           u64
	pins            [2][64]SharedPinSlot
	reclaim_mu      sync.Mutex
	zero_cell       u64
	frozen_key_cell u64
	end_key_cell    u64
}

// new_shared_pair_map creates a 64-shard concurrent u64 -> u32 map sized for `initial_homes_per_shard`.
@[must_use]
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

// new_shared_pair_map_with_cap creates a 64-shard concurrent u64 -> u32 map starting as small as 16 homes/shard.
@[must_use]
pub fn new_shared_pair_map_with_cap(initial_shard_cap int) &SharedPairMap {
	mut homes := u32(16)
	for int(homes) < initial_shard_cap {
		homes <<= 1
	}
	mut m := &SharedPairMap{}
	for i in 0 .. shared_shards {
		m.shards[i].arrs[0] = new_shared_pair_array(homes)
		stdatomic.store_u64(&m.shards[i].gen, 0)
	}
	return m
}

// new_shared_pair_map_total creates a 64-shard concurrent u64 -> u32 map sized for `total_cap`
// entries across all 64 shards (dividing `total_cap` by 64, min 16 homes/shard).
@[must_use]
pub fn new_shared_pair_map_total(total_cap int) &SharedPairMap {
	per_shard := if total_cap <= 0 {
		16
	} else {
		(total_cap + shared_shards - 1) >> shared_shard_bits
	}
	return new_shared_pair_map_with_cap(per_shard)
}

@[direct_array_access; inline]
fn (mut m SharedPairMap) enter_pin(pin_idx int) int {
	mut e := int(stdatomic.load_u64(&m.epoch) & 1)
	for {
		stdatomic.add_u64(&m.pins[e][pin_idx].active, 1)
		e2 := int(stdatomic.load_u64(&m.epoch) & 1)
		if _likely_(e2 == e) {
			return e
		}
		stdatomic.sub_u64(&m.pins[e][pin_idx].active, 1)
		e = e2
	}
	return e
}

@[direct_array_access; inline]
fn (mut m SharedPairMap) exit_pin(e int, pin_idx int) {
	stdatomic.sub_u64(&m.pins[e][pin_idx].active, 1)
}

@[inline; noalloc]
fn (m &SharedPairMap) special_cell_raw(key u64) ?&u64 {
	if key == 0 {
		return unsafe { &m.zero_cell }
	}
	if key == pair_frozen_key {
		return unsafe { &m.frozen_key_cell }
	}
	if key == pair_end_key {
		return unsafe { &m.end_key_cell }
	}
	return none
}

fn migrate_pair_shard_locked(mut sh SharedPairShard, cur_gen u64, target_homes u32) {
	if int(cur_gen + 1) >= shared_max_gens {
		panic('SharedPairMap exceeded maximum generation count')
	}
	old_arr := sh.arrs[cur_gen]
	mut new_homes := if target_homes >= 16 { target_homes } else { old_arr.homes * 2 }
	mut new_arr := new_shared_pair_array(new_homes)

	old_total := old_arr.total
	for i in 0 .. old_total {
		for {
			k := stdatomic.load_u64(unsafe { &old_arr.words[i * 2] })
			if k == 0 {
				if stdatomic.compare_and_swap_u64(unsafe { &old_arr.words[i * 2] }, 0,
					pair_frozen_key) {
					break
				}
				continue
			}
			if k == pair_frozen_key || k == pair_end_key {
				break
			}
			// Wait for cell to be published by the winning writer
			mut cell := stdatomic.load_u64(unsafe { &old_arr.words[i * 2 + 1] })
			for (cell & pair_present) == 0 {
				cell = stdatomic.load_u64(unsafe { &old_arr.words[i * 2 + 1] })
			}
			pm := mix_pair64(k)
			mut dst := int(pm & new_arr.mask)
			for unsafe { new_arr.words[dst * 2] } != 0
				&& unsafe { new_arr.words[dst * 2] } != pair_end_key {
				dst++
			}
			if unsafe { new_arr.words[dst * 2] } == pair_end_key {
				free_noscan(new_arr.words)
				free_noscan(new_arr)
				new_homes *= 2
				new_arr = new_shared_pair_array(new_homes)
				for j in 0 .. i {
					pk := stdatomic.load_u64(unsafe { &old_arr.words[j * 2] })
					if pk != 0 && pk != pair_frozen_key && pk != pair_end_key {
						pcell := stdatomic.load_u64(unsafe { &old_arr.words[j * 2 + 1] })
						ppm := mix_pair64(pk)
						mut pdst := int(ppm & new_arr.mask)
						for unsafe { new_arr.words[pdst * 2] } != 0 {
							pdst++
						}
						unsafe {
							new_arr.words[pdst * 2] = pk
							new_arr.words[pdst * 2 + 1] = pcell
						}
					}
				}
				dst = int(pm & new_arr.mask)
				for unsafe { new_arr.words[dst * 2] } != 0 {
					dst++
				}
			}
			unsafe {
				new_arr.words[dst * 2] = k
				new_arr.words[dst * 2 + 1] = cell
			}
			break
		}
	}

	next_gen := cur_gen + 1
	sh.arrs[next_gen] = new_arr
	stdatomic.store_u64(&sh.gen, next_gen)
	if sh.retired_count < shared_max_gens {
		sh.retired_arrays[sh.retired_count] = old_arr
		sh.retired_count++
	}
}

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
	migrate_pair_shard_locked(mut sh, cur_gen, 0)
}

// get performs a lock-free lookup for `key`, returning none if absent.
@[direct_array_access]
pub fn (m &SharedPairMap) get(key u64) ?u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		if cell_ptr := m.special_cell_raw(key) {
			mut cell := stdatomic.load_u64(cell_ptr)
			for cell == pair_reserving {
				cell = stdatomic.load_u64(cell_ptr)
			}
			if (cell & pair_present) != 0 {
				return u32(cell)
			}
			return none
		}
	}
	pm := mix_pair64(key)
	shard_idx := shared_shard_of(pm)
	sh := unsafe { &m.shards[shard_idx] }
	mut mm := unsafe { m }
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := mm.enter_pin(pin_idx)
	g = stdatomic.load_u64(&sh.gen)
	for {
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		mut idx := int(pm & arr.mask)
		for {
			k := stdatomic.load_u64(unsafe { &arr.words[idx * 2] })
			if k == 0 || k == pair_end_key {
				mm.exit_pin(e, pin_idx)
				return none
			}
			if k == key {
				mut cell := stdatomic.load_u64(unsafe { &arr.words[idx * 2 + 1] })
				for (cell & pair_present) == 0 {
					cell = stdatomic.load_u64(unsafe { &arr.words[idx * 2 + 1] })
				}
				mm.exit_pin(e, pin_idx)
				return u32(cell)
			}
			if _unlikely_(k == pair_frozen_key) {
				mut g2 := stdatomic.load_u64(&sh.gen)
				for g2 == g {
					g2 = stdatomic.load_u64(&sh.gen)
				}
				g = g2
				break
			}
			idx++
		}
	}
	mm.exit_pin(e, pin_idx)
	return none
}

// insert_or_get inserts (key -> val) if absent, returning the winning value.
@[direct_array_access]
pub fn (mut m SharedPairMap) insert_or_get(key u64, val u32) u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		if cell_ptr := m.special_cell_raw(key) {
			for {
				cur := stdatomic.load_u64(cell_ptr)
				if (cur & pair_present) != 0 {
					return u32(cur)
				}
				if cur == 0 && stdatomic.compare_and_swap_u64(cell_ptr, 0, pair_present | u64(val)) {
					return val
				}
			}
		}
	}
	pm := mix_pair64(key)
	shard_idx := shared_shard_of(pm)
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := m.enter_pin(pin_idx)
	sh := unsafe { &m.shards[shard_idx] }
	for {
		g = stdatomic.load_u64(&sh.gen)
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		max_load := arr.max_load
		mut idx := int(pm & arr.mask)
		for {
			k := stdatomic.load_u64(unsafe { &arr.words[idx * 2] })
			if k == 0 {
				if stdatomic.load_u64(&sh.count) >= max_load {
					m.grow_shard(shard_idx, g)
					break
				}
				if stdatomic.compare_and_swap_u64(unsafe { &arr.words[idx * 2] }, 0, key) {
					stdatomic.store_u64(unsafe { &arr.words[idx * 2 + 1] }, pair_present | u64(val))
					stdatomic.add_u64(&sh.count, 1)
					m.exit_pin(e, pin_idx)
					return val
				}
				continue
			}
			if k == key {
				mut cell := stdatomic.load_u64(unsafe { &arr.words[idx * 2 + 1] })
				for (cell & pair_present) == 0 {
					cell = stdatomic.load_u64(unsafe { &arr.words[idx * 2 + 1] })
				}
				m.exit_pin(e, pin_idx)
				return u32(cell)
			}
			if _unlikely_(k >= pair_frozen_key) {
				m.grow_shard(shard_idx, g)
				break
			}
			idx++
		}
	}
	m.exit_pin(e, pin_idx)
	return val
}

// get_or_insert checks the map lock-free before invoking create().
// Safe when create() is re-entrant on the same SharedPairMap.
pub fn (mut m SharedPairMap) get_or_insert(key u64, create fn () u32) u32 {
	if existing := m.get(key) {
		return existing
	}
	val := create()
	return m.insert_or_get(key, val)
}

// get_or_insert_ctx is the zero-closure-allocation variant of get_or_insert.
pub fn (mut m SharedPairMap) get_or_insert_ctx(key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if existing := m.get(key) {
		return existing
	}
	val := create(ctx)
	return m.insert_or_get(key, val)
}

// reserve_or_get atomically reserves the slot BEFORE calling create(ctx),
// guaranteeing create(ctx) runs at most once per key across all threads.
// Precondition: create(ctx) MUST NOT re-entrantly access this same SharedPairMap.
@[direct_array_access]
pub fn (mut m SharedPairMap) reserve_or_get(key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if _unlikely_(key == 0 || key >= pair_frozen_key) {
		if cell_ptr := m.special_cell_raw(key) {
			for {
				cur := stdatomic.load_u64(cell_ptr)
				if (cur & pair_present) != 0 {
					return u32(cur)
				}
				if cur == 0 && stdatomic.compare_and_swap_u64(cell_ptr, 0, pair_reserving) {
					val := create(ctx)
					stdatomic.store_u64(cell_ptr, pair_present | u64(val))
					return val
				}
			}
		}
	}
	pm := mix_pair64(key)
	shard_idx := shared_shard_of(pm)
	mut g := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&g) })
	e := m.enter_pin(pin_idx)
	sh := unsafe { &m.shards[shard_idx] }
	for {
		g = stdatomic.load_u64(&sh.gen)
		arr := unsafe { *(&sh.arrs[0] + int(g)) }
		max_load := arr.max_load
		mut idx := int(pm & arr.mask)
		for {
			k := stdatomic.load_u64(unsafe { &arr.words[idx * 2] })
			if k == 0 {
				if stdatomic.load_u64(&sh.count) >= max_load {
					m.grow_shard(shard_idx, g)
					break
				}
				if stdatomic.compare_and_swap_u64(unsafe { &arr.words[idx * 2] }, 0, key) {
					val := create(ctx)
					stdatomic.store_u64(unsafe { &arr.words[idx * 2 + 1] }, pair_present | u64(val))
					stdatomic.add_u64(&sh.count, 1)
					m.exit_pin(e, pin_idx)
					return val
				}
				continue
			}
			if k == key {
				mut cell := stdatomic.load_u64(unsafe { &arr.words[idx * 2 + 1] })
				for (cell & pair_present) == 0 {
					cell = stdatomic.load_u64(unsafe { &arr.words[idx * 2 + 1] })
				}
				m.exit_pin(e, pin_idx)
				return u32(cell)
			}
			if _unlikely_(k >= pair_frozen_key) {
				m.grow_shard(shard_idx, g)
				break
			}
			idx++
		}
	}
	m.exit_pin(e, pin_idx)
	return 0
}

// count returns total active entries across all shards and special cells.
pub fn (m &SharedPairMap) count() int {
	mut total := u64(0)
	if (stdatomic.load_u64(&m.zero_cell) & pair_present) != 0 {
		total++
	}
	if (stdatomic.load_u64(&m.frozen_key_cell) & pair_present) != 0 {
		total++
	}
	if (stdatomic.load_u64(&m.end_key_cell) & pair_present) != 0 {
		total++
	}
	for i in 0 .. shared_shards {
		total += stdatomic.load_u64(&m.shards[i].count)
	}
	return int(total)
}

// total_homes returns total primary home slots allocated across all 64 shards.
pub fn (m &SharedPairMap) total_homes() int {
	mut total := 0
	mut mm := unsafe { m }
	mut dummy := u64(0)
	pin_idx := shared_pin_index(unsafe { voidptr(&dummy) })
	e := mm.enter_pin(pin_idx)
	for i in 0 .. shared_shards {
		g := stdatomic.load_u64(&m.shards[i].gen)
		arr := m.shards[i].arrs[g]
		if unsafe { arr != nil } {
			total += int(arr.homes)
		}
	}
	mm.exit_pin(e, pin_idx)
	return total
}

// shrink compacts over-provisioned shards (>= 64 homes/shard and < 25% load) and reclaims old buffers.
pub fn (mut m SharedPairMap) shrink() {
	for i in 0 .. shared_shards {
		mut sh := unsafe { &m.shards[i] }
		sh.grow_mu.lock()
		cur_gen := stdatomic.load_u64(&sh.gen)
		old_arr := sh.arrs[cur_gen]
		if unsafe { old_arr != nil } && old_arr.homes >= 64 {
			cnt := int(stdatomic.load_u64(&sh.count))
			if cnt * 4 < int(old_arr.homes) {
				mut target := u32(16)
				need := cnt * 2
				for int(target) < need {
					target <<= 1
				}
				if target < old_arr.homes {
					migrate_pair_shard_locked(mut sh, cur_gen, target)
				}
			}
		}
		sh.grow_mu.unlock()
	}
	m.reclaim_retired()
}

// reclaim_retired safely frees superseded shard generation buffers even while concurrent
// readers and writers are active (2-epoch flip guarantees bounded, starvation-free drain).
pub fn (mut m SharedPairMap) reclaim_retired() {
	m.reclaim_mu.lock()
	defer {
		m.reclaim_mu.unlock()
	}
	cur_e := int(stdatomic.load_u64(&m.epoch) & 1)
	other_e := cur_e ^ 1
	// Ensure no stale readers linger in the inactive epoch before collecting and flipping.
	for p in 0 .. shared_pin_slots {
		for stdatomic.load_u64(&m.pins[other_e][p].active) != 0 {
		}
	}

	mut to_free := new_unmanaged_buf[&SharedPairArray](64)
	mut max_gens := [64]int{}
	for i in 0 .. shared_shards {
		m.shards[i].grow_mu.lock()
		max_gens[i] = int(stdatomic.load_u64(&m.shards[i].gen))
		for ri in 0 .. m.shards[i].retired_count {
			arr := m.shards[i].retired_arrays[ri]
			if unsafe { arr != nil } {
				to_free.push(arr)
				m.shards[i].retired_arrays[ri] = unsafe { nil }
			}
		}
		m.shards[i].retired_count = 0
		m.shards[i].grow_mu.unlock()
	}
	if to_free.len == 0 {
		to_free.free()
		return
	}
	// Flip epoch so all new operations enter `other_e`, making `cur_e` strictly drain to 0.
	stdatomic.store_u64(&m.epoch, u64(other_e))
	for p in 0 .. shared_pin_slots {
		for stdatomic.load_u64(&m.pins[cur_e][p].active) != 0 {
		}
	}
	for i in 0 .. shared_shards {
		m.shards[i].grow_mu.lock()
		for g in 0 .. max_gens[i] {
			m.shards[i].arrs[g] = unsafe { nil }
		}
		m.shards[i].grow_mu.unlock()
	}
	for ri in 0 .. to_free.len {
		arr := to_free.get(ri)
		free_noscan(arr.words)
		free_noscan(arr)
	}
	to_free.free()
}

// free releases all active and retired shard buffers.
pub fn (mut m SharedPairMap) free() {
	m.reclaim_mu.lock()
	for i in 0 .. shared_shards {
		m.shards[i].grow_mu.lock()
		for ri in 0 .. m.shards[i].retired_count {
			rarr := m.shards[i].retired_arrays[ri]
			if unsafe { rarr != nil } {
				for g in 0 .. shared_max_gens {
					if m.shards[i].arrs[g] == rarr {
						m.shards[i].arrs[g] = unsafe { nil }
					}
				}
				free_noscan(rarr.words)
				free_noscan(rarr)
				m.shards[i].retired_arrays[ri] = unsafe { nil }
			}
		}
		m.shards[i].retired_count = 0
		max_g := int(stdatomic.load_u64(&m.shards[i].gen))
		for g in 0 .. max_g + 1 {
			arr := m.shards[i].arrs[g]
			if unsafe { arr != nil } {
				free_noscan(arr.words)
				free_noscan(arr)
				m.shards[i].arrs[g] = unsafe { nil }
			}
		}
		stdatomic.store_u64(&m.shards[i].gen, 0)
		stdatomic.store_u64(&m.shards[i].count, 0)
		m.shards[i].grow_mu.unlock()
	}
	stdatomic.store_u64(&m.zero_cell, 0)
	stdatomic.store_u64(&m.frozen_key_cell, 0)
	stdatomic.store_u64(&m.end_key_cell, 0)
	m.reclaim_mu.unlock()
}
