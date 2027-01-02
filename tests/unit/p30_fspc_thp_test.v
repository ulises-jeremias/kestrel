module main

import os
import src.checker
import src.mem
import strconv
import sync

$if linux && !freestanding && !syscalls {
	#include <sys/mman.h>

	fn C.mmap(addr voidptr, len uint, prot int, flags int, fd int, offset i64) voidptr
	fn C.munmap(addr voidptr, len uint) int
}

fn p30_smaps_vm_flags(addr u64) ?[]string {
	smaps := os.read_file('/proc/self/smaps') or { return none }
	lines := smaps.split_into_lines()
	mut in_range := false
	for line in lines {
		if line.len > 0 && !line[0].is_space() {
			dash := line.index('-') or { continue }
			sp := line.index(' ') or { continue }
			if sp <= dash {
				continue
			}
			lo := strconv.parse_uint(line[..dash], 16, 64) or { continue }
			hi := strconv.parse_uint(line[dash + 1..sp], 16, 64) or { continue }
			in_range = addr >= lo && addr < hi
		} else if in_range && line.starts_with('VmFlags:') {
			return line['VmFlags:'.len..].trim_space().split(' ')
		}
	}
	return none
}

fn test_p30_buddyinfo_and_thp_guard_boundaries() {
	assert checker.thp_parse_selected_mode('[always] madvise never\n') == 'always'
	assert checker.thp_parse_selected_mode('always [madvise] never\n') == 'madvise'
	assert checker.thp_parse_selected_mode('always madvise [never]\n') == 'never'
	assert checker.thp_parse_selected_mode('always madvise never') == ''

	// Order 9 = 2 MiB, order 10 = 4 MiB; orders 0..8 must be ignored.
	buddy := 'Node 0, zone      DMA      999 999 999 999 999 999 999 999 999 1 0\n' +
		'Node 0, zone    DMA32      0   0   0   0   0   0   0   0   50  31 0\n' +
		'Node 0, zone   Normal      0   0   0   0   0   0   0   0   0   0  1\n'
	free_bytes := checker.thp_parse_buddyinfo_free_huge_bytes(buddy) or {
		panic('expected valid buddyinfo')
	}
	assert free_bytes == u64((32 * 2 + 1 * 4) << 20)
	assert checker.thp_parse_buddyinfo_free_huge_bytes('') == none
	assert checker.thp_parse_buddyinfo_free_huge_bytes('Node 0, zone Normal 1 2 3 4 5\n') == none

	limit := u64(64 * 1024 * 1024)
	req := u64(14 * 1024 * 1024)
	// Exact boundary under blocking defrag modes: requires free_bytes >= 64 MiB + req.
	for df in ['always', 'madvise', 'defer+madvise'] {
		assert !checker.thp_policy_allows_hugepage('always [madvise] never\n', 'a [${df}] b\n',
			'-1\n', limit + req - 1, req)
		assert checker.thp_policy_allows_hugepage('always [madvise] never\n', 'a [${df}] b\n',
			'-1\n', limit + req, req)
	}
	// Non-blocking defrag modes allow THP regardless of free order-9 bytes (unless page_reporting<=9).
	for df in ['defer', 'never'] {
		assert checker.thp_policy_allows_hugepage('[always] madvise never\n', 'a [${df}] b\n',
			'-1\n', 0, req)
		assert !checker.thp_policy_allows_hugepage('[always] madvise never\n', 'a [${df}] b\n',
			'9\n', max_u64, req)
	}
	assert !checker.thp_policy_allows_hugepage('always madvise [never]\n', 'a [never] b\n',
		'-1\n', max_u64, req)
}

fn test_p30_thp_advise_shared_caches_and_small_arena_nohuge() {
	assert !checker.thp_advise_shared_caches(unsafe { nil }, u64(16 * 1024 * 1024))
	$if linux && !freestanding && !syscalls {
		// Sub-2 MiB allocations must never receive MADV_HUGEPAGE.
		small_len := uint(1024 * 1024)
		small_ptr := unsafe {
			C.mmap(nil, small_len, C.PROT_READ | C.PROT_WRITE, C.MAP_PRIVATE | C.MAP_ANONYMOUS,
				-1, 0)
		}
		assert !isnil(small_ptr) && small_ptr != voidptr(C.MAP_FAILED)
		assert !checker.thp_advise_shared_caches(small_ptr, u64(small_len))
		if flags := p30_smaps_vm_flags(u64(small_ptr)) {
			assert 'hg' !in flags
		}
		unsafe {
			_ = C.munmap(small_ptr, small_len)
		}

		// 6 MiB allocation guarantees at least one complete 2 MiB-aligned interior page.
		big_len := uint(6 * 1024 * 1024)
		big_ptr := unsafe {
			C.mmap(nil, big_len, C.PROT_READ | C.PROT_WRITE, C.MAP_PRIVATE | C.MAP_ANONYMOUS,
				-1, 0)
		}
		assert !isnil(big_ptr) && big_ptr != voidptr(C.MAP_FAILED)
		advised := checker.thp_advise_shared_caches(big_ptr, u64(big_len))
		interior := (u64(big_ptr) + mem.thp_page_bytes - 1) & ~(mem.thp_page_bytes - 1)
		if flags := p30_smaps_vm_flags(interior) {
			if advised {
				assert 'hg' in flags
			} else {
				assert 'hg' !in flags
			}
		}
		unsafe {
			_ = C.munmap(big_ptr, big_len)
		}
	}

	// Medium repo (<= 600K) must retain MADV_NOHUGEPAGE on sparse TypeStore arenas
	// (preventing +60 MiB RSS bloat measured in P30 bisect v2_thp_all) while keeping
	// shared_caches_base allocated cleanly.
	atoms := mem.new_atom_table()
	defer {
		atoms.free()
	}
	mut st := checker.new_type_store_sized(true, atoms, 250_000)
	defer {
		st.free()
		unsafe {
			free(st)
		}
	}
	assert !isnil(st.shared_caches_base)
	assert st.shared_caches_bytes > 10 * 1024 * 1024
	if !isnil(st.arena_base) {
		if flags := p30_smaps_vm_flags(u64(st.types.base)) {
			assert 'nh' in flags
		}
		if flags := p30_smaps_vm_flags(u64(st.type_extras.base)) {
			assert 'nh' in flags
		}
	}
}

struct P30ReserveCtx {
mut:
	calls u64
	val   u32
}

fn p30_create_cb(raw voidptr) u32 {
	mut ctx := unsafe { &P30ReserveCtx(raw) }
	mem.atomic_fetch_add_rlx_u64(&ctx.calls, 1)
	return ctx.val
}

struct P30RaceCtx {
	keys []u64
mut:
	cache &checker.FastSharedPairCache = unsafe { nil }
	ok    u64
}

fn p30_race_worker(ctx &P30RaceCtx, wid u32, mut wg sync.WaitGroup) {
	defer {
		wg.done()
	}
	mut c := unsafe { ctx }
	mut local_ok := true
	for idx, k in c.keys {
		h := checker.fast_pair_hash(k)
		v := (wid << 16) | u32(idx + 1)
		w := c.cache.insert_or_get_hashed(k, h, v)
		if g := c.cache.get_with_hash(k, h) {
			if g != w {
				local_ok = false
			}
		}
		c.cache.put_hashed(k, h, v ^ u32(0x55aa))
		if g2 := c.cache.get_with_hash(k, h) {
			if g2 != w {
				local_ok = false
			}
		}
	}
	if local_ok {
		mem.atomic_fetch_add_rlx_u64(&c.ok, 1)
	}
}

fn test_p30_fspc_no_overflow_opt_saturation_and_sentinel() {
	// 8 slots = 2 buckets * 5 ways = 10 fast slots total, overflow_opt == false.
	mut c := checker.new_fast_shared_pair_cache(8)
	defer {
		c.free()
		unsafe {
			free(c)
		}
	}
	mut stored := 0
	for i in 0 .. 40 {
		k := u64(i + 1)
		val := u32(100 + i)
		got := c.insert_or_get(k, val)
		assert got == val
		if _ := c.get(k) {
			stored++
		}
	}
	// Overflow map must NOT be allocated when saturating with normal values and overflow_opt==false.
	assert stored <= 10
	assert c.count() == u64(stored)

	// reserve_or_get_hashed on full cache with overflow_opt==false calls create and returns value.
	mut rctx := P30ReserveCtx{
		val: 4242
	}
	miss_k := u64(99999)
	assert c.reserve_or_get_hashed(miss_k, checker.fast_pair_hash(miss_k), voidptr(&rctx),
		p30_create_cb) == 4242
	assert rctx.calls == 1
	assert c.get(miss_k) == none

	// Sentinel values (>= 0xFFFF_FFFD) must still fall back safely even with overflow_opt==false.
	assert c.insert_or_get(7777, u32(0xFFFF_FFFD)) == u32(0xFFFF_FFFD)
	assert c.get(7777) or { panic('missing sentinel') } == u32(0xFFFF_FFFD)
	assert c.insert_or_get(7777, u32(55)) == u32(0xFFFF_FFFD)

	// Concurrent 8-worker race on overflow_opt == false cache with heavy saturation.
	mut rc := checker.new_fast_shared_pair_cache(8)
	defer {
		rc.free()
		unsafe {
			free(rc)
		}
	}
	mut keys := []u64{cap: 32}
	for i in 0 .. 32 {
		keys << u64(500 + i)
	}
	ctx := &P30RaceCtx{
		keys:  keys
		cache: rc
	}
	mut wg := sync.new_waitgroup()
	workers := 8
	wg.add(workers)
	for w in 0 .. workers {
		spawn p30_race_worker(ctx, u32(w + 1), mut wg)
	}
	wg.wait()
	unsafe {
		free(wg)
		keys.free()
	}
	assert mem.atomic_load_acq_u64(&ctx.ok) == u64(workers)
	assert rc.count() <= 10
}
