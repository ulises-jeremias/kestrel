module checker

import math.bits as mbits
import mem
import scanner
import sync
import time

$if (linux || macos) && !freestanding && !syscalls {
	#include <pthread.h>
	#include <sys/mman.h>

	fn C.mmap(addr voidptr, len uint, prot int, flags int, fd int, offset i64) voidptr
	fn C.mprotect(addr voidptr, len uint, prot int) int
	fn C.munmap(addr voidptr, len uint) int
	fn C.madvise(addr voidptr, len uint, advice int) int
	fn C.posix_memalign(memptr &voidptr, alignment uint, size uint) i32
	fn C.pthread_key_create(key &C.pthread_key_t, dtor voidptr) i32
	fn C.pthread_getspecific(key C.pthread_key_t) voidptr
	fn C.pthread_setspecific(key C.pthread_key_t, val voidptr) i32
}

$if (clang || gcc) && !tinyc {
	fn C.__atomic_load_n(ptr &u32, order int) u32
	fn C.__atomic_store_n(ptr &u32, val u32, order int)
}

$if linux && !freestanding && !syscalls {
	#include <fcntl.h>
	#include <unistd.h>

	fn C.open(&char, i32, ...int) i32
	fn C.read(int, voidptr, u32) int
	fn C.close(int) int
}

// ============================================================================
// FlatSlab[T]: Contiguous mmap virtual-reserved arena with on-demand mprotect.
// Base address is fixed for lifetime: get(id) is a single base[id] load with
// zero directory pointer chases, zero shift/mask, and contiguous view_ptr().
// ============================================================================

const flat_slab_page_bytes = u64(4096)
const flat_slab_populate_step = u64(262144)
const madv_populate_write = 23
const thp_min_free_bytes = u64(64 * 1024 * 1024)
const max_slab_tls_lanes = u32(32)
const slab_tls_batch = u32(16)

// thp_parse_selected_mode extracts the active bracketed token from sysfs THP files
// (e.g., "madvise" from "always [madvise] never").
pub fn thp_parse_selected_mode(text string) string {
	mut start := -1
	for i := 0; i < text.len; i++ {
		ch := text[i]
		if ch == `[` {
			start = i + 1
		} else if ch == `]` && start >= 0 {
			return text[start..i]
		}
	}
	return ''
}

// thp_parse_buddyinfo_free_huge_bytes sums free bytes in blocks of 2 MiB (order >= 9)
// across all zones in Linux /proc/buddyinfo without allocating.
pub fn thp_parse_buddyinfo_free_huge_bytes(text string) ?u64 {
	mut total := u64(0)
	mut saw_any := false
	mut pos := 0
	for pos < text.len {
		mut line_end := pos
		for line_end < text.len && text[line_end] != `\n` {
			line_end++
		}
		mut i := pos
		mut tok_idx := 0
		for i < line_end {
			for i < line_end && (text[i] == ` ` || text[i] == `\t` || text[i] == `\r`) {
				i++
			}
			if i >= line_end {
				break
			}
			tok_start := i
			for i < line_end && text[i] != ` ` && text[i] != `\t` && text[i] != `\r` {
				i++
			}
			if tok_idx >= 13 {
				mut count := u64(0)
				for j := tok_start; j < i; j++ {
					ch := text[j]
					if ch < `0` || ch > `9` {
						return none
					}
					count = count * 10 + u64(ch - `0`)
				}
				order := tok_idx - 4
				if order >= 52 {
					return none
				}
				total += count << (order + 12)
				saw_any = true
			}
			tok_idx++
		}
		pos = line_end + 1
	}
	if !saw_any {
		return none
	}
	return total
}

fn thp_parse_page_reporting_blocks_huge(text string) bool {
	mut i := 0
	mut end := text.len
	for i < end && (text[i] == ` ` || text[i] == `\t` || text[i] == `\n` || text[i] == `\r`) {
		i++
	}
	for end > i
		&& (text[end - 1] == ` ` || text[end - 1] == `\t` || text[end - 1] == `\n`
			|| text[end - 1] == `\r`) {
		end--
	}
	if i >= end {
		return false
	}
	if text[i] == `-` {
		return false
	}
	mut order := u32(0)
	for j := i; j < end; j++ {
		ch := text[j]
		if ch < `0` || ch > `9` {
			return false
		}
		order = order * 10 + u32(ch - `0`)
	}
	return order <= 9
}

// thp_policy_allows_hugepage decides whether advising MADV_HUGEPAGE for `req_bytes`
// is safe without risking direct-compaction stalls or VM balloon thrashing.
pub fn thp_policy_allows_hugepage(enabled_text string, defrag_text string, page_reporting_text string, free_bytes u64, req_bytes u64) bool {
	en := thp_parse_selected_mode(enabled_text)
	if en != 'madvise' && en != 'always' {
		return false
	}
	if page_reporting_text.len > 0 && thp_parse_page_reporting_blocks_huge(page_reporting_text) {
		return false
	}
	df := thp_parse_selected_mode(defrag_text)
	if df == 'always' || df == 'madvise' || df == 'defer+madvise' {
		return free_bytes >= thp_min_free_bytes && (free_bytes - thp_min_free_bytes) >= req_bytes
	}
	return true
}

fn thp_read_small_file(path string, buf &u8, cap int) int {
	$if linux && !freestanding && !syscalls {
		fd := unsafe { C.open(&char(path.str), C.O_RDONLY | C.O_CLOEXEC) }
		if fd < 0 {
			return -1
		}
		mut len := 0
		for len < cap {
			n := unsafe { C.read(fd, voidptr(buf + len), u32(cap - len)) }
			if n > 0 {
				len += n
			} else if n == 0 {
				break
			} else {
				unsafe {
					_ = C.close(fd)
				}
				return -1
			}
		}
		unsafe {
			_ = C.close(fd)
		}
		if len >= cap {
			return -1
		}
		return len
	} $else {
		return -1
	}
}

// thp_guard_allows_hugepage reads Linux sysfs THP settings and /proc/buddyinfo
// into stack buffers (zero heap allocation) before allowing MADV_HUGEPAGE.
pub fn thp_guard_allows_hugepage(req_bytes u64) bool {
	$if linux && !freestanding && !syscalls {
		mut en_buf := [128]u8{}
		en_len := thp_read_small_file('/sys/kernel/mm/transparent_hugepage/enabled', &en_buf[0],
			en_buf.len)
		if en_len <= 0 {
			return false
		}
		mut df_buf := [128]u8{}
		df_len := thp_read_small_file('/sys/kernel/mm/transparent_hugepage/defrag', &df_buf[0],
			df_buf.len)
		if df_len <= 0 {
			return false
		}
		en_str := unsafe { tos(&en_buf[0], en_len) }
		df_str := unsafe { tos(&df_buf[0], df_len) }
		mut pr_buf := [128]u8{}
		pr_len := thp_read_small_file('/sys/module/page_reporting/parameters/page_reporting_order',
			&pr_buf[0], pr_buf.len)
		pr_str := if pr_len > 0 { unsafe { tos(&pr_buf[0], pr_len) } } else { '' }
		df := thp_parse_selected_mode(df_str)
		mut free_bytes := u64(0)
		if df == 'always' || df == 'madvise' || df == 'defer+madvise' {
			mut bi_buf := [16384]u8{}
			bi_len := thp_read_small_file('/proc/buddyinfo', &bi_buf[0], bi_buf.len)
			if bi_len <= 0 {
				return false
			}
			bi_str := unsafe { tos(&bi_buf[0], bi_len) }
			free_bytes = thp_parse_buddyinfo_free_huge_bytes(bi_str) or { return false }
		}
		return thp_policy_allows_hugepage(en_str, df_str, pr_str, free_bytes, req_bytes)
	} $else {
		return false
	}
}

// thp_advise_shared_caches applies guarded MADV_HUGEPAGE strictly on the largest
// 2 MiB-aligned interior of `shared_caches_base` (100%-touched FSPC arena) without
// forcing MAP_NORESERVE, altering cache alignment, or stalling when buddyinfo < 64 MiB.
pub fn thp_advise_shared_caches(ptr voidptr, bytes u64) bool {
	$if linux && !freestanding && !syscalls {
		if !isnil(ptr) && bytes >= mem.thp_page_bytes && thp_guard_allows_hugepage(bytes) {
			return mem.madvise_hugepage_aligned2m(ptr, bytes)
		}
	}
	return false
}

struct SlabLane {
mut:
	cur u32
	end u32
	pad [14]u32 // 64-byte cache-line isolation per thread
}

struct SlabTlsState {
mut:
	init_state u64
	next_lane  u64
	key        C.pthread_key_t
}

const g_slab_tls = &SlabTlsState{}

@[noinline]
fn checker_slab_lane_id_slow() u32 {
	$if (linux || macos) && !freestanding && !syscalls {
		mut st := unsafe { g_slab_tls }
		for {
			cur := mem.atomic_load_acq_u64(&st.init_state)
			if cur == 2 {
				break
			}
			if cur == 0 && mem.atomic_cas_acq_rel_u64(&st.init_state, 0, 1) {
				rc := unsafe { C.pthread_key_create(&st.key, nil) }
				mem.atomic_store_rel_u64(&st.init_state, if rc == 0 { u64(2) } else { u64(3) })
				if rc != 0 {
					return max_slab_tls_lanes
				}
				break
			}
			if cur == 3 {
				return max_slab_tls_lanes
			}
		}
		raw := unsafe { C.pthread_getspecific(st.key) }
		if !isnil(raw) {
			return u32(uint(raw)) - 1
		}
		lane := u32(mem.atomic_fetch_add_rlx_u64(&st.next_lane, 1))
		if lane < max_slab_tls_lanes {
			unsafe {
				C.pthread_setspecific(st.key, voidptr(uint(lane + 1)))
			}
			return lane
		}
		unsafe {
			C.pthread_setspecific(st.key, voidptr(uint(max_slab_tls_lanes + 1)))
		}
		return max_slab_tls_lanes
	} $else {
		return max_slab_tls_lanes
	}
}

@[inline]
fn checker_slab_lane_id() u32 {
	$if (linux || macos) && !freestanding && !syscalls {
		st := unsafe { g_slab_tls }
		if _likely_(mem.atomic_load_acq_u64(&st.init_state) == 2) {
			raw := unsafe { C.pthread_getspecific(st.key) }
			if _likely_(!isnil(raw)) {
				return u32(uint(raw)) - 1
			}
		}
		return checker_slab_lane_id_slow()
	} $else {
		return max_slab_tls_lanes
	}
}

pub struct FlatSlab[T] {
pub:
	shared bool
pub mut:
	base            &T = unsafe { nil }
	committed_items u64
	reserve_items   u64
	reserve_bytes   u64
	committed_bytes u64
	populated_bytes u64
	step_bytes      u64
	thp_chunk_bytes u64
	lanes           &SlabLane = unsafe { nil }
	mu              sync.Mutex
	lane_batch      u32  = slab_tls_batch
	owns_mmap       bool = true
	no_mprotect     bool
	use_thp         bool
	use_populate    bool
	// Isolate hot atomic allocation cursor `len` onto its own 64B cache line
	// so `lock xadd` on `len` never invalidates `committed_items`, `mu`, or adjacent slabs.
	pad_len_pre  [4]u32
	len          u64
	pad_len_post [7]u64
}

fn checker_mmap_reserve_rw_aligned2m(reserve_bytes_in u64) (voidptr, u64, bool) {
	if reserve_bytes_in == 0 {
		return unsafe { nil }, u64(0), false
	}
	$if linux && !freestanding && !syscalls {
		reserve_bytes := ((reserve_bytes_in + mem.thp_page_bytes - 1) / mem.thp_page_bytes) * mem.thp_page_bytes
		raw_len := reserve_bytes + mem.thp_page_bytes
		raw := unsafe {
			C.mmap(nil, uint(raw_len), C.PROT_READ | C.PROT_WRITE,
				C.MAP_PRIVATE | C.MAP_ANONYMOUS | C.MAP_NORESERVE, -1, 0)
		}
		if !isnil(raw) && raw != voidptr(C.MAP_FAILED) {
			raw_addr := u64(raw)
			aligned_addr := (raw_addr + mem.thp_page_bytes - 1) & ~(mem.thp_page_bytes - 1)
			prefix := aligned_addr - raw_addr
			suffix := mem.thp_page_bytes - prefix
			if prefix > 0 {
				unsafe {
					_ = C.munmap(raw, uint(prefix))
				}
			}
			if suffix > 0 {
				unsafe {
					_ = C.munmap(voidptr(aligned_addr + reserve_bytes), uint(suffix))
				}
			}
			return voidptr(aligned_addr), reserve_bytes, true
		}
	}
	addr, bytes := mem.mmap_reserve_aligned2m(reserve_bytes_in)
	return addr, bytes, false
}

@[inline]
fn flat_slab_round_up(n u64, align u64) u64 {
	return ((n + align - 1) / align) * align
}

pub fn new_flat_slab[T](shared bool, reserve_bytes_in u64, step_bytes_in u64) FlatSlab[T] {
	return new_flat_slab_init[T](shared, reserve_bytes_in, flat_slab_page_bytes, step_bytes_in)
}

pub fn new_flat_slab_batched[T](shared bool, batch u32, align_len bool, reserve_bytes_in u64, init_bytes_in u64, step_bytes_in u64) FlatSlab[T] {
	mut s := new_flat_slab_init[T](shared, reserve_bytes_in, init_bytes_in, step_bytes_in)
	if s.shared {
		s.lane_batch = if batch > 0 { batch } else { slab_tls_batch }
		s.lanes = mem.alloc_noscan_array[SlabLane](int(max_slab_tls_lanes))
		if align_len && s.committed_items >= 128 {
			s.len = 16 // align thread batch boundaries to 64B cache lines & 16-item tp_var_bits words
		}
	}
	return s
}

@[noinline]
fn new_flat_slab_arena_batched[T](shared bool, arena_ptr voidptr, batch u32, align_len bool, reserve_bytes_in u64, init_bytes_in u64, step_bytes_in u64, no_mprotect bool) FlatSlab[T] {
	return new_flat_slab_arena_thp_batched[T](shared, arena_ptr, batch, align_len, reserve_bytes_in,
		init_bytes_in, step_bytes_in, 0, no_mprotect, false, false)
}

@[noinline]
fn new_flat_slab_arena_thp_batched[T](shared bool, arena_ptr voidptr, batch u32, align_len bool, reserve_bytes_in u64, init_bytes_in u64, step_bytes_in u64, thp_chunk_in u64, no_mprotect bool, use_thp bool, use_populate bool) FlatSlab[T] {
	mut s := new_flat_slab_arena_thp_init[T](shared, arena_ptr, reserve_bytes_in, init_bytes_in,
		step_bytes_in, thp_chunk_in, no_mprotect, use_thp, use_populate)
	if s.shared {
		s.lane_batch = if batch > 0 { batch } else { slab_tls_batch }
		s.lanes = mem.alloc_noscan_array[SlabLane](int(max_slab_tls_lanes))
		if align_len && s.committed_items >= 128 {
			s.len = 16
		}
	}
	return s
}

@[noinline]
fn new_flat_slab_arena_init[T](shared bool, arena_ptr voidptr, reserve_bytes_in u64, init_bytes_in u64, step_bytes_in u64, no_mprotect bool) FlatSlab[T] {
	return new_flat_slab_arena_thp_init[T](shared, arena_ptr, reserve_bytes_in, init_bytes_in,
		step_bytes_in, 0, no_mprotect, false, false)
}

@[noinline]
fn new_flat_slab_arena_thp_init[T](shared bool, arena_ptr voidptr, reserve_bytes_in u64, init_bytes_in u64, step_bytes_in u64, thp_chunk_in u64, no_mprotect bool, use_thp bool, use_populate bool) FlatSlab[T] {
	if isnil(arena_ptr) {
		return new_flat_slab_init[T](shared, reserve_bytes_in, init_bytes_in, step_bytes_in)
	}
	$if (linux || macos) && !freestanding && !syscalls {
		step_bytes := flat_slab_round_up(if step_bytes_in < flat_slab_page_bytes {
			flat_slab_page_bytes
		} else {
			step_bytes_in
		}, flat_slab_page_bytes)
		thp_chunk := if thp_chunk_in >= mem.thp_page_bytes
			&& (u64(arena_ptr) & (mem.thp_page_bytes - 1)) == 0 {
			flat_slab_round_up(thp_chunk_in, mem.thp_page_bytes)
		} else {
			u64(0)
		}
		eff_step := if thp_chunk > step_bytes { thp_chunk } else { step_bytes }
		reserve_bytes := flat_slab_round_up(if reserve_bytes_in < eff_step {
			eff_step
		} else {
			reserve_bytes_in
		}, eff_step)
		elem_sz := u64(sizeof(T))
		min_init := if elem_sz > init_bytes_in { elem_sz } else { init_bytes_in }
		mut init_bytes := flat_slab_round_up(if min_init < flat_slab_page_bytes {
			flat_slab_page_bytes
		} else {
			min_init
		}, if thp_chunk > 0 { thp_chunk } else { flat_slab_page_bytes })
		if init_bytes > reserve_bytes {
			init_bytes = reserve_bytes
		}
		if !no_mprotect {
			if unsafe { C.mprotect(arena_ptr, uint(init_bytes), C.PROT_READ | C.PROT_WRITE) } != 0 {
				panic('FlatSlab arena initial mprotect failed')
			}
		}
		mut eff_use_thp := use_thp && thp_chunk > 0
		if eff_use_thp {
			if thp_guard_allows_hugepage(init_bytes) {
				_ = mem.madvise_hugepage_aligned2m(arena_ptr, init_bytes)
			} else {
				eff_use_thp = false
			}
		}
		init_items := init_bytes / elem_sz
		reserve_items := reserve_bytes / elem_sz
		mut s := FlatSlab[T]{
			shared:          shared
			base:            unsafe { &T(arena_ptr) }
			reserve_items:   reserve_items
			reserve_bytes:   reserve_bytes
			committed_bytes: init_bytes
			populated_bytes: if use_populate { init_bytes } else { u64(0) }
			step_bytes:      step_bytes
			thp_chunk_bytes: thp_chunk
			owns_mmap:       false
			no_mprotect:     no_mprotect
			use_thp:         eff_use_thp
			use_populate:    use_populate
			len:             1
		}
		mem.atomic_store_rel_u64(&s.committed_items, init_items)
		return s
	} $else {
		return new_flat_slab_init[T](shared, reserve_bytes_in, init_bytes_in, step_bytes_in)
	}
}

@[noinline]
pub fn new_flat_slab_init[T](shared bool, reserve_bytes_in u64, init_bytes_in u64, step_bytes_in u64) FlatSlab[T] {
	step_bytes := flat_slab_round_up(if step_bytes_in < flat_slab_page_bytes {
		flat_slab_page_bytes
	} else {
		step_bytes_in
	}, flat_slab_page_bytes)
	reserve_bytes := flat_slab_round_up(if reserve_bytes_in < step_bytes {
		step_bytes
	} else {
		reserve_bytes_in
	}, step_bytes)
	elem_sz := u64(sizeof(T))
	min_init := if elem_sz > init_bytes_in { elem_sz } else { init_bytes_in }
	mut init_bytes := flat_slab_round_up(if min_init < flat_slab_page_bytes {
		flat_slab_page_bytes
	} else {
		min_init
	}, flat_slab_page_bytes)
	if init_bytes > reserve_bytes {
		init_bytes = reserve_bytes
	}
	mut raw := voidptr(nil)
	mut actual_reserve_bytes := reserve_bytes
	mut no_mprotect := false
	$if (linux || macos) && !freestanding && !syscalls {
		if reserve_bytes >= mem.thp_page_bytes {
			raw, actual_reserve_bytes, no_mprotect = checker_mmap_reserve_rw_aligned2m(reserve_bytes)
		}
		if isnil(raw) {
			mmap_flags := $if linux {
				C.MAP_PRIVATE | C.MAP_ANONYMOUS | C.MAP_NORESERVE
			} $else {
				C.MAP_PRIVATE | C.MAP_ANONYMOUS
			}
			prot := $if linux {
				C.PROT_READ | C.PROT_WRITE
			} $else {
				C.PROT_NONE
			}
			raw = unsafe { C.mmap(nil, uint(reserve_bytes), prot, mmap_flags, -1, 0) }
			actual_reserve_bytes = reserve_bytes
			no_mprotect = $if linux { true } $else { false }
		}
		if isnil(raw) || raw == voidptr(C.MAP_FAILED) {
			panic('FlatSlab mmap reserve failed (${reserve_bytes} bytes)')
		}
		if !no_mprotect {
			if unsafe { C.mprotect(raw, uint(init_bytes), C.PROT_READ | C.PROT_WRITE) } != 0 {
				unsafe {
					C.munmap(raw, uint(actual_reserve_bytes))
				}
				panic('FlatSlab initial mprotect failed')
			}
		}
	} $else {
		raw = unsafe { C.calloc(1, uint(reserve_bytes)) }
		if isnil(raw) {
			panic('FlatSlab calloc fallback failed (${reserve_bytes} bytes)')
		}
		no_mprotect = true
	}
	init_items := init_bytes / elem_sz
	reserve_items := actual_reserve_bytes / elem_sz
	mut s := FlatSlab[T]{
		shared:          shared
		base:            unsafe { &T(raw) }
		reserve_items:   reserve_items
		reserve_bytes:   actual_reserve_bytes
		committed_bytes: init_bytes
		step_bytes:      step_bytes
		no_mprotect:     no_mprotect
		len:             1 // index 0 reserved as nil
	}
	mem.atomic_store_rel_u64(&s.committed_items, init_items)
	return s
}

@[inline]
pub fn (s &FlatSlab[T]) get(id u32) &T {
	eff := if _unlikely_(u64(id) >= mem.atomic_load_acq_u64(&s.committed_items)) {
		u32(0)
	} else {
		id
	}
	return unsafe { &s.base[eff] }
}

@[inline]
pub fn (s &FlatSlab[T]) get_unchecked(id u32) &T {
	return unsafe { &s.base[id] }
}

@[noinline]
fn (mut s FlatSlab[T]) ensure_committed_locked(need_items u64) {
	if mem.atomic_load_acq_u64(&s.committed_items) >= need_items {
		return
	}
	elem_sz := u64(sizeof(T))
	need_bytes := need_items * elem_sz
	eff_step := if s.thp_chunk_bytes > s.step_bytes { s.thp_chunk_bytes } else { s.step_bytes }
	mut new_bytes := flat_slab_round_up(need_bytes, eff_step)
	if new_bytes > s.reserve_bytes {
		new_bytes = s.reserve_bytes
	}
	if new_bytes < need_bytes {
		panic('FlatSlab virtual reserve exhausted (${need_bytes} > ${s.reserve_bytes}, elem=${elem_sz})')
	}
	old_bytes := s.committed_bytes
	if new_bytes > old_bytes {
		$if (linux || macos) && !freestanding && !syscalls {
			if !s.no_mprotect {
				delta := new_bytes - old_bytes
				ptr := unsafe { voidptr(&u8(s.base) + old_bytes) }
				if unsafe { C.mprotect(ptr, uint(delta), C.PROT_READ | C.PROT_WRITE) } != 0 {
					panic('FlatSlab mprotect failed (${delta} bytes)')
				}
			}
			if s.use_thp {
				old_2m := old_bytes & ~(mem.thp_page_bytes - 1)
				new_2m := new_bytes & ~(mem.thp_page_bytes - 1)
				if new_2m > old_2m {
					chunk := new_2m - old_2m
					chunk_ptr := unsafe { voidptr(&u8(s.base) + old_2m) }
					if thp_guard_allows_hugepage(chunk) {
						_ = mem.madvise_hugepage_aligned2m(chunk_ptr, chunk)
					} else {
						$if linux {
							if !s.no_mprotect {
								unsafe {
									_ = C.madvise(chunk_ptr, uint(chunk), C.MADV_NOHUGEPAGE)
								}
							}
						}
						s.use_thp = false
					}
				}
			}
		}
		mem.atomic_store_rel_u64(&s.committed_bytes, new_bytes)
	}
	mem.atomic_store_rel_u64(&s.committed_items, new_bytes / elem_sz)
}

@[noinline]
fn (mut s FlatSlab[T]) populate_write_sync(need_bytes u64) {
	if !s.use_populate || !s.no_mprotect {
		return
	}
	for {
		old_pop := mem.atomic_load_acq_u64(&s.populated_bytes)
		if need_bytes <= old_pop {
			return
		}
		committed := mem.atomic_load_acq_u64(&s.committed_bytes)
		mut new_pop := flat_slab_round_up(need_bytes, flat_slab_populate_step)
		if new_pop > committed {
			new_pop = committed
		}
		if new_pop <= old_pop {
			return
		}
		if mem.atomic_cas_acq_rel_u64(&s.populated_bytes, old_pop, new_pop) {
			$if linux && !freestanding && !syscalls {
				ptr := unsafe { voidptr(&u8(s.base) + old_pop) }
				unsafe {
					_ = C.madvise(ptr, uint(new_pop - old_pop), madv_populate_write)
				}
			}
			return
		}
	}
}

@[noinline]
fn (mut s FlatSlab[T]) ensure_committed_sync(need_items u64) {
	if s.shared {
		s.mu.lock()
		s.ensure_committed_locked(need_items)
		s.mu.unlock()
		return
	}
	s.ensure_committed_locked(need_items)
}

@[direct_array_access; noinline]
fn (mut s FlatSlab[T]) alloc_slot_batched_slow(lane_id u32) u32 {
	mut l := unsafe { &s.lanes[lane_id] }
	batch := s.lane_batch
	start := u32(mem.atomic_fetch_add_rlx_u64(&s.len, u64(batch)))
	need := u64(start) + u64(batch)
	if _unlikely_(need > mem.atomic_load_acq_u64(&s.committed_items)) {
		s.ensure_committed_sync(need)
	}
	if _unlikely_(s.use_populate) {
		need_bytes := need * u64(sizeof(T))
		if need_bytes > mem.atomic_load_acq_u64(&s.populated_bytes) {
			s.populate_write_sync(need_bytes)
		}
	}
	l.cur = start + 1
	l.end = start + batch
	return start
}

@[direct_array_access; inline]
pub fn (mut s FlatSlab[T]) alloc_slot_id() u32 {
	if s.shared {
		if !isnil(s.lanes) {
			lane_id := checker_slab_lane_id()
			if _likely_(lane_id < max_slab_tls_lanes) {
				mut l := unsafe { &s.lanes[lane_id] }
				id := l.cur
				if _likely_(id < l.end) {
					l.cur = id + 1
					return id
				}
				return s.alloc_slot_batched_slow(lane_id)
			}
		}
		id := u32(mem.atomic_fetch_add_rlx_u64(&s.len, 1))
		if _unlikely_(u64(id) >= mem.atomic_load_acq_u64(&s.committed_items)) {
			s.ensure_committed_sync(u64(id) + 1)
		}
		return id
	}
	id := u32(s.len)
	if _unlikely_(u64(id) >= s.committed_items) {
		s.ensure_committed_sync(u64(id) + 1)
	}
	s.len = u64(id + 1)
	return id
}

@[direct_array_access; inline]
pub fn (mut s FlatSlab[T]) alloc_one_shared(val T) u32 {
	if !isnil(s.lanes) {
		lane_id := checker_slab_lane_id()
		if _likely_(lane_id < max_slab_tls_lanes) {
			mut l := unsafe { &s.lanes[lane_id] }
			mut id := l.cur
			if _likely_(id < l.end) {
				l.cur = id + 1
			} else {
				id = s.alloc_slot_batched_slow(lane_id)
			}
			unsafe {
				s.base[id] = val
			}
			return id
		}
	}
	id := u32(mem.atomic_fetch_add_rlx_u64(&s.len, 1))
	if _unlikely_(u64(id) >= mem.atomic_load_acq_u64(&s.committed_items)) {
		s.ensure_committed_sync(u64(id) + 1)
	}
	unsafe {
		s.base[id] = val
	}
	return id
}

@[direct_array_access; inline]
pub fn (mut s FlatSlab[T]) alloc_one(val T) u32 {
	if s.shared {
		if !isnil(s.lanes) {
			lane_id := checker_slab_lane_id()
			if _likely_(lane_id < max_slab_tls_lanes) {
				mut l := unsafe { &s.lanes[lane_id] }
				mut id := l.cur
				if _likely_(id < l.end) {
					l.cur = id + 1
				} else {
					id = s.alloc_slot_batched_slow(lane_id)
				}
				unsafe {
					s.base[id] = val
				}
				return id
			}
		}
		id := u32(mem.atomic_fetch_add_rlx_u64(&s.len, 1))
		if _unlikely_(u64(id) >= mem.atomic_load_acq_u64(&s.committed_items)) {
			s.ensure_committed_sync(u64(id) + 1)
		}
		unsafe {
			s.base[id] = val
		}
		return id
	}
	id := u32(s.len)
	if _unlikely_(u64(id) >= s.committed_items) {
		s.ensure_committed_sync(u64(id) + 1)
	}
	unsafe {
		s.base[id] = val
	}
	s.len = u64(id + 1)
	return id
}

@[direct_array_access]
pub fn (mut s FlatSlab[T]) alloc_slice(vals []T) (u32, u32) {
	if vals.len == 0 {
		return 0, 0
	}
	return s.alloc_slice_raw(unsafe { &T(vals.data) }, vals.len)
}

@[direct_array_access; noinline]
fn (mut s FlatSlab[T]) alloc_slice_unbatched_slow(count int) u32 {
	start := u32(mem.atomic_fetch_add_rlx_u64(&s.len, u64(count)))
	need := u64(start) + u64(count)
	if _unlikely_(need > mem.atomic_load_acq_u64(&s.committed_items)) {
		s.ensure_committed_sync(need)
	}
	if _unlikely_(s.use_populate) {
		need_bytes := need * u64(sizeof(T))
		if need_bytes > mem.atomic_load_acq_u64(&s.populated_bytes) {
			s.populate_write_sync(need_bytes)
		}
	}
	return start
}

@[direct_array_access; noinline]
fn (mut s FlatSlab[T]) alloc_slice_batched_slow(lane_id u32, count int) u32 {
	mut l := unsafe { &s.lanes[lane_id] }
	n := u32(count)
	batch := s.lane_batch
	// Grab a fresh lane batch when the slice fits comfortably inside it
	// (<= batch/2, or <= batch when little lane slack remains); otherwise
	// allocate directly from s.len so we do not discard usable lane slack.
	if n <= (batch >> 1) || (n <= batch && (l.end - l.cur) < (batch >> 2)) {
		start := u32(mem.atomic_fetch_add_rlx_u64(&s.len, u64(batch)))
		need := u64(start) + u64(batch)
		if _unlikely_(need > mem.atomic_load_acq_u64(&s.committed_items)) {
			s.ensure_committed_sync(need)
		}
		if _unlikely_(s.use_populate) {
			need_bytes := need * u64(sizeof(T))
			if need_bytes > mem.atomic_load_acq_u64(&s.populated_bytes) {
				s.populate_write_sync(need_bytes)
			}
		}
		l.cur = start + n
		l.end = start + batch
		return start
	}
	return s.alloc_slice_unbatched_slow(count)
}

@[direct_array_access; noinline]
pub fn (mut s FlatSlab[T]) alloc_slice_raw(ptr &T, count int) (u32, u32) {
	if count <= 0 || isnil(ptr) {
		return 0, 0
	}
	n := u32(count)
	mut start := u32(0)
	if s.shared {
		if !isnil(s.lanes) {
			lane_id := checker_slab_lane_id()
			if _likely_(lane_id < max_slab_tls_lanes) {
				mut l := unsafe { &s.lanes[lane_id] }
				cur := l.cur
				if _likely_(l.end - cur >= n) {
					l.cur = cur + n
					start = cur
				} else {
					start = s.alloc_slice_batched_slow(lane_id, count)
				}
			} else {
				start = s.alloc_slice_unbatched_slow(count)
			}
		} else {
			start = s.alloc_slice_unbatched_slow(count)
		}
	} else {
		start = u32(s.len)
		need := u64(start) + u64(n)
		if _unlikely_(need > s.committed_items) {
			s.ensure_committed_sync(need)
		}
		s.len = need
	}
	dst := unsafe { &s.base[start] }
	if count <= 4 {
		unsafe {
			dst[0] = ptr[0]
			if count >= 2 {
				dst[1] = ptr[1]
			}
			if count >= 3 {
				dst[2] = ptr[2]
			}
			if count == 4 {
				dst[3] = ptr[3]
			}
		}
		return start, n
	}
	unsafe {
		C.memcpy(dst, ptr, uint(count) * sizeof(T))
	}
	return start, n
}

@[direct_array_access; noinline]
pub fn (mut s FlatSlab[T]) alloc_zeroed(count int) u32 {
	if count <= 0 {
		return 0
	}
	if s.shared {
		start := u32(mem.atomic_fetch_add_rlx_u64(&s.len, u64(count)))
		need := u64(start) + u64(count)
		if _unlikely_(need > mem.atomic_load_acq_u64(&s.committed_items)) {
			s.ensure_committed_sync(need)
		}
		if _unlikely_(s.use_populate) {
			need_bytes := need * u64(sizeof(T))
			if need_bytes > mem.atomic_load_acq_u64(&s.populated_bytes) {
				s.populate_write_sync(need_bytes)
			}
		}
		return start
	}
	start := u32(s.len)
	need := u64(start) + u64(count)
	if _unlikely_(need > s.committed_items) {
		s.ensure_committed_sync(need)
	}
	s.len = need
	return start
}

@[inline]
pub fn (s &FlatSlab[T]) count() u32 {
	l := if s.shared { mem.atomic_load_rlx_u64(&s.len) } else { s.len }
	return if l > 0 { u32(l - 1) } else { u32(0) }
}

@[inline]
pub fn (s &FlatSlab[T]) view_ptr(start u32, len u32) &T {
	nil_ptr := unsafe { &T(nil) }
	if _unlikely_(len == 0 || start == 0) {
		return nil_ptr
	}
	committed := if s.shared {
		mem.atomic_load_acq_u64(&s.committed_items)
	} else {
		s.committed_items
	}
	if _unlikely_(u64(start) + u64(len) > committed) {
		return nil_ptr
	}
	return unsafe { &s.base[start] }
}

@[noalloc]
pub fn (s &FlatSlab[T]) alloc_bytes() u64 {
	return if s.shared {
		mem.atomic_load_acq_u64(&s.committed_bytes)
	} else {
		s.committed_bytes
	}
}

pub fn (mut s FlatSlab[T]) free() {
	if !isnil(s.base) {
		if s.owns_mmap {
			$if (linux || macos) && !freestanding && !syscalls {
				if s.reserve_bytes > 0 {
					unsafe {
						C.munmap(voidptr(s.base), uint(s.reserve_bytes))
					}
				}
			} $else {
				unsafe {
					C.free(voidptr(s.base))
				}
			}
		}
		s.base = unsafe { nil }
	}
	if !isnil(s.lanes) {
		mem.free_noscan(s.lanes)
		s.lanes = unsafe { nil }
	}
	s.committed_items = 0
	s.committed_bytes = 0
	s.populated_bytes = 0
	s.reserve_items = 0
	s.reserve_bytes = 0
	s.len = 0
}

// ============================================================================
// PageSlab[T]: Fixed-page slab (1024 items/page) with zero reallocation.
// Safe for lock-free concurrent reads when published via mem.atomic_* / SharedPairMap.
// ============================================================================

const slab_page_shift = 10
const slab_page_size = 1 << slab_page_shift // 1024
const slab_page_mask = u32(slab_page_size - 1)
const slab_init_dir_cap = 64

struct SlabPage[T] {
mut:
	items [1024]T
}

pub struct PageSlab[T] {
mut:
	shared         bool
	mu             sync.Mutex
	page_count     u64
	pages_dir_addr u64
	dir_ptr        &voidptr = unsafe { nil }
	dir_cap        int
	old_dirs       []voidptr
	pad0           [8]u64
	len            u64
	pad1           [7]u64
}

pub fn new_page_slab[T](shared bool) PageSlab[T] {
	init_cap := if shared { slab_init_dir_cap } else { 16 }
	dir := mem.alloc_noscan_array[voidptr](init_cap)
	first := mem.alloc_noscan_item[SlabPage[T]]()
	unsafe {
		dir[0] = voidptr(first)
	}
	mut s := PageSlab[T]{
		shared:  shared
		dir_ptr: dir
		dir_cap: init_cap
		len:     1 // index 0 reserved as nil
	}
	mem.atomic_store_rel_u64(&s.pages_dir_addr, u64(dir))
	mem.atomic_store_rel_u64(&s.page_count, 1)
	return s
}

@[direct_array_access; inline]
pub fn (s &PageSlab[T]) get(id u32) &T {
	p_idx := int(id >> slab_page_shift)
	l_idx := int(id & slab_page_mask)
	cnt := mem.atomic_load_acq_u64(&s.page_count)
	dir := unsafe { &voidptr(voidptr(mem.atomic_load_acq_u64(&s.pages_dir_addr))) }
	eff_p := if _unlikely_(u64(p_idx) >= cnt) { 0 } else { p_idx }
	pg := unsafe { &SlabPage[T](dir[eff_p]) }
	return unsafe { &pg.items[l_idx] }
}

@[direct_array_access; inline]
pub fn (s &PageSlab[T]) get_unchecked(id u32) &T {
	p_idx := int(id >> slab_page_shift)
	l_idx := int(id & slab_page_mask)
	dir := unsafe { &voidptr(voidptr(mem.atomic_load_acq_u64(&s.pages_dir_addr))) }
	pg := unsafe { &SlabPage[T](dir[p_idx]) }
	return unsafe { &pg.items[l_idx] }
}

@[noinline]
fn (mut s PageSlab[T]) ensure_page_locked(p_idx int) {
	mut cur_count := int(if s.shared {
		mem.atomic_load_acq_u64(&s.page_count)
	} else {
		s.page_count
	})
	if cur_count > p_idx {
		return
	}
	target_count := p_idx + 1
	for cur_count < target_count {
		np := mem.alloc_noscan_item[SlabPage[T]]()
		idx := cur_count
		if idx >= s.dir_cap {
			mut new_cap := s.dir_cap * 2
			for new_cap <= idx {
				new_cap *= 2
			}
			old_dir := s.dir_ptr
			new_dir := mem.alloc_noscan_array[voidptr](new_cap)
			for i in 0 .. idx {
				unsafe {
					new_dir[i] = old_dir[i]
				}
			}
			unsafe {
				new_dir[idx] = voidptr(np)
			}
			s.dir_ptr = new_dir
			s.dir_cap = new_cap
			if s.shared {
				mem.atomic_store_rel_u64(&s.pages_dir_addr, u64(new_dir))
				s.old_dirs << voidptr(old_dir)
			} else {
				s.pages_dir_addr = u64(new_dir)
				mem.free_noscan(old_dir)
			}
		} else {
			unsafe {
				s.dir_ptr[idx] = voidptr(np)
			}
		}
		cur_count = idx + 1
		if s.shared {
			mem.atomic_store_rel_u64(&s.page_count, u64(cur_count))
		} else {
			s.page_count = u64(cur_count)
		}
	}
}

pub fn (mut s PageSlab[T]) reserve_range(n int) u32 {
	if n <= 0 {
		return u32(s.len)
	}
	start := u32(s.len)
	end_id := start + u32(n) - 1
	s.ensure_page_locked(int(end_id >> slab_page_shift))
	s.len += u64(n)
	return start
}

@[noinline]
fn (mut s PageSlab[T]) ensure_page_sync(p_idx int) {
	if s.shared {
		s.mu.lock()
		s.ensure_page_locked(p_idx)
		s.mu.unlock()
		return
	}
	s.ensure_page_locked(p_idx)
}

@[direct_array_access]
pub fn (mut s PageSlab[T]) alloc_one(val T) u32 {
	if s.shared {
		id := u32(mem.atomic_fetch_add_rlx_u64(&s.len, 1))
		p_idx := int(id >> slab_page_shift)
		l_idx := int(id & slab_page_mask)
		if _unlikely_(u64(p_idx) >= mem.atomic_load_acq_u64(&s.page_count)) {
			s.ensure_page_sync(p_idx)
		}
		dir := unsafe { &voidptr(voidptr(mem.atomic_load_acq_u64(&s.pages_dir_addr))) }
		pg := unsafe { &SlabPage[T](dir[p_idx]) }
		unsafe {
			pg.items[l_idx] = val
		}
		return id
	}
	id := u32(s.len)
	p_idx := int(id >> slab_page_shift)
	l_idx := int(id & slab_page_mask)
	if _unlikely_(u64(p_idx) >= s.page_count) {
		s.ensure_page_sync(p_idx)
	}
	pg := unsafe { &SlabPage[T](s.dir_ptr[p_idx]) }
	unsafe {
		pg.items[l_idx] = val
	}
	s.len = u64(id + 1)
	return id
}

@[direct_array_access]
pub fn (mut s PageSlab[T]) alloc_slice(vals []T) (u32, u32) {
	if vals.len == 0 {
		return 0, 0
	}
	return s.alloc_slice_raw(unsafe { &T(vals.data) }, vals.len)
}

@[direct_array_access]
pub fn (mut s PageSlab[T]) alloc_slice_raw(ptr &T, count int) (u32, u32) {
	if count <= 0 || isnil(ptr) {
		return 0, 0
	}
	n := u32(count)
	if s.shared {
		start := u32(mem.atomic_fetch_add_rlx_u64(&s.len, u64(count)))
		p0 := int(start >> slab_page_shift)
		last_p := int((start + n - 1) >> slab_page_shift)
		if _unlikely_(u64(last_p) >= mem.atomic_load_acq_u64(&s.page_count)) {
			s.ensure_page_sync(last_p)
		}
		dir := unsafe { &voidptr(voidptr(mem.atomic_load_acq_u64(&s.pages_dir_addr))) }
		if count <= 4 && p0 == last_p {
			l0 := int(start & slab_page_mask)
			pg := unsafe { &SlabPage[T](dir[p0]) }
			unsafe {
				pg.items[l0] = ptr[0]
				if count >= 2 {
					pg.items[l0 + 1] = ptr[1]
				}
				if count >= 3 {
					pg.items[l0 + 2] = ptr[2]
				}
				if count == 4 {
					pg.items[l0 + 3] = ptr[3]
				}
			}
			return start, n
		}
		if count <= 8 && p0 == last_p {
			l0 := int(start & slab_page_mask)
			pg := unsafe { &SlabPage[T](dir[p0]) }
			for i in 0 .. count {
				unsafe {
					pg.items[l0 + i] = ptr[i]
				}
			}
			return start, n
		}
		if p0 == last_p {
			l0 := int(start & slab_page_mask)
			pg := unsafe { &SlabPage[T](dir[p0]) }
			if uint(count) * sizeof(T) <= 2048 {
				for i in 0 .. count {
					unsafe {
						pg.items[l0 + i] = ptr[i]
					}
				}
			} else {
				unsafe {
					C.memcpy(&pg.items[l0], ptr, uint(count) * sizeof(T))
				}
			}
			return start, n
		}
		mut rem := count
		mut done := 0
		mut cur := start
		for rem > 0 {
			p_idx := int(cur >> slab_page_shift)
			l_idx := int(cur & slab_page_mask)
			room := slab_page_size - l_idx
			chunk := if rem < room { rem } else { room }
			pg := unsafe { &SlabPage[T](dir[p_idx]) }
			if uint(chunk) * sizeof(T) <= 2048 {
				for i in 0 .. chunk {
					unsafe {
						pg.items[l_idx + i] = ptr[done + i]
					}
				}
			} else {
				unsafe {
					C.memcpy(&pg.items[l_idx], &T(ptr) + done, uint(chunk) * sizeof(T))
				}
			}
			cur += u32(chunk)
			done += chunk
			rem -= chunk
		}
		return start, n
	}
	start := u32(s.len)
	p0 := int(start >> slab_page_shift)
	last_p := int((start + n - 1) >> slab_page_shift)
	if _unlikely_(u64(last_p) >= s.page_count) {
		s.ensure_page_locked(last_p)
	}
	if count <= 4 && p0 == last_p {
		l0 := int(start & slab_page_mask)
		pg := unsafe { &SlabPage[T](s.dir_ptr[p0]) }
		unsafe {
			pg.items[l0] = ptr[0]
			if count >= 2 {
				pg.items[l0 + 1] = ptr[1]
			}
			if count >= 3 {
				pg.items[l0 + 2] = ptr[2]
			}
			if count == 4 {
				pg.items[l0 + 3] = ptr[3]
			}
		}
		s.len = u64(start + n)
		return start, n
	}
	if count <= 8 && p0 == last_p {
		l0 := int(start & slab_page_mask)
		pg := unsafe { &SlabPage[T](s.dir_ptr[p0]) }
		for i in 0 .. count {
			unsafe {
				pg.items[l0 + i] = ptr[i]
			}
		}
		s.len = u64(start + n)
		return start, n
	}
	if p0 == last_p {
		l0 := int(start & slab_page_mask)
		pg := unsafe { &SlabPage[T](s.dir_ptr[p0]) }
		if uint(count) * sizeof(T) <= 2048 {
			for i in 0 .. count {
				unsafe {
					pg.items[l0 + i] = ptr[i]
				}
			}
		} else {
			unsafe {
				C.memcpy(&pg.items[l0], ptr, uint(count) * sizeof(T))
			}
		}
		s.len = u64(start + n)
		return start, n
	}
	mut rem := count
	mut done := 0
	mut cur := start
	for rem > 0 {
		p_idx := int(cur >> slab_page_shift)
		l_idx := int(cur & slab_page_mask)
		room := slab_page_size - l_idx
		chunk := if rem < room { rem } else { room }
		pg := unsafe { &SlabPage[T](s.dir_ptr[p_idx]) }
		if uint(chunk) * sizeof(T) <= 2048 {
			for i in 0 .. chunk {
				unsafe {
					pg.items[l_idx + i] = ptr[done + i]
				}
			}
		} else {
			unsafe {
				C.memcpy(&pg.items[l_idx], &T(ptr) + done, uint(chunk) * sizeof(T))
			}
		}
		cur += u32(chunk)
		done += chunk
		rem -= chunk
	}
	s.len = u64(start + n)
	return start, n
}

@[direct_array_access]
pub fn (mut s PageSlab[T]) alloc_zeroed(count int) u32 {
	if count <= 0 {
		return 0
	}
	n := u32(count)
	if s.shared {
		start := u32(mem.atomic_fetch_add_rlx_u64(&s.len, u64(count)))
		last_p := int((start + n - 1) >> slab_page_shift)
		if _unlikely_(u64(last_p) >= mem.atomic_load_acq_u64(&s.page_count)) {
			s.ensure_page_sync(last_p)
		}
		return start
	}
	start := u32(s.len)
	last_p := int((start + n - 1) >> slab_page_shift)
	if _unlikely_(u64(last_p) >= s.page_count) {
		s.ensure_page_locked(last_p)
	}
	s.len = u64(start + n)
	return start
}

@[inline]
pub fn (s &PageSlab[T]) count() u32 {
	l := if s.shared { mem.atomic_load_rlx_u64(&s.len) } else { s.len }
	return if l > 0 { u32(l - 1) } else { u32(0) }
}

@[direct_array_access; inline]
pub fn (s &PageSlab[T]) view_ptr(start u32, len u32) &T {
	nil_ptr := unsafe { &T(nil) }
	if len == 0 || start == 0 {
		return nil_ptr
	}
	first_p := int(start >> slab_page_shift)
	last_p := int((start + len - 1) >> slab_page_shift)
	if first_p != last_p {
		return nil_ptr
	}
	p_cnt := int(mem.atomic_load_acq_u64(&s.page_count))
	if _unlikely_(first_p >= p_cnt) {
		return nil_ptr
	}
	dir := unsafe { &voidptr(voidptr(mem.atomic_load_acq_u64(&s.pages_dir_addr))) }
	pg := unsafe { &SlabPage[T](dir[first_p]) }
	return unsafe { &pg.items[int(start & slab_page_mask)] }
}

pub fn (s &PageSlab[T]) alloc_bytes() u64 {
	pc := if s.shared { mem.atomic_load_acq_u64(&s.page_count) } else { s.page_count }
	return pc * u64(slab_page_size) * u64(sizeof(T))
}

pub fn (s &PageSlab[T]) page_cnt() u64 {
	return if s.shared { mem.atomic_load_acq_u64(&s.page_count) } else { s.page_count }
}

pub fn (mut s PageSlab[T]) free() {
	cnt := int(s.page_count)
	if !isnil(s.dir_ptr) {
		for i in 0 .. cnt {
			mem.free_noscan(unsafe { s.dir_ptr[i] })
		}
		mem.free_noscan(s.dir_ptr)
		s.dir_ptr = unsafe { nil }
	}
	if s.shared {
		for od in s.old_dirs {
			if !isnil(od) {
				mem.free_noscan(od)
			}
		}
		unsafe {
			s.old_dirs.free()
		}
		s.pages_dir_addr = 0
	}
	s.page_count = 0
	s.dir_cap = 0
	s.len = 0
}

// ============================================================================
// TypeStore: Canonical Type, Signature, Mapper & Member Interner
// Supports both zero-sync per-checker mode and --fast shared mode.
// ============================================================================

@[inline]
fn fast_mix64(x u64) u64 {
	mut h := x
	h ^= h >> 30
	h *= u64(0xbf58476d1ce4e5b9)
	h ^= h >> 27
	h *= u64(0x94d049bb133111eb)
	h ^= h >> 31
	return h
}

// Fixed-capacity lock-free write-once 5-way cache-line-aligned atomic pair cache
// (5 x u64 keys + 5 x u32 packed values + 4B pad = 64B bucket) with optional 1-bucket spill.
// Never grows, never locks, never tears reads, and is freed in O(1).
// Values < 0xFFFF_FFFD are stored as (val + 1); 0 marks empty/unpublished,
// 0xFFFF_FFFE is reserved as publishing sentinel, and >= 0xFFFF_FFFD falls back to SharedPairMap.
const fspc_ways = 5
const fspc_val_empty = u32(0)
const fspc_val_publishing = u32(0xFFFF_FFFE)
const fspc_val_overflow = u32(0xFFFF_FFFD)

@[nocopy]
pub struct FastSharedPairCache {
mut:
	slots          &u64 = unsafe { nil }
	bucket_mask    u64
	spill_enabled  bool = true
	owns_slots     bool = true
	mmap_backed    bool
	overflow_opt   bool
	overflow_state u64
	overflow       voidptr = unsafe { nil }
}

fn alloc_aligned64_u64(count int) (&u64, bool) {
	n := if count <= 0 { 1 } else { count }
	$if (linux || macos) && !freestanding && !syscalls {
		bytes := uint(n) * uint(sizeof(u64))
		mut raw := voidptr(nil)
		if unsafe { C.posix_memalign(&raw, uint(64), bytes) } == 0 && !isnil(raw) {
			unsafe {
				C.memset(raw, 0, bytes)
			}
			return unsafe { &u64(raw) }, false
		}
	}
	return mem.alloc_noscan_array[u64](n), false
}

fn alloc_aligned64_u64_mmap(count int) (&u64, bool) {
	n := if count <= 0 { 1 } else { count }
	$if (linux || macos) && !freestanding && !syscalls {
		bytes := uint(n) * uint(sizeof(u64))
		raw := unsafe {
			C.mmap(nil, bytes, C.PROT_READ | C.PROT_WRITE, C.MAP_PRIVATE | C.MAP_ANONYMOUS,
				-1, 0)
		}
		if !isnil(raw) && raw != voidptr(C.MAP_FAILED) {
			return unsafe { &u64(raw) }, true
		}
	}
	return alloc_aligned64_u64(n)
}

pub fn new_fast_shared_pair_cache(pow2_slots int) &FastSharedPairCache {
	if pow2_slots <= 0 {
		return &FastSharedPairCache{}
	}
	eff_slots := if pow2_slots < 4 { 4 } else { pow2_slots }
	slots, mmap_backed := if eff_slots >= 4096 {
		alloc_aligned64_u64_mmap(eff_slots * 2)
	} else {
		alloc_aligned64_u64(eff_slots * 2)
	}
	return &FastSharedPairCache{
		slots:         slots
		bucket_mask:   u64((eff_slots >> 2) - 1)
		spill_enabled: true
		owns_slots:    true
		mmap_backed:   mmap_backed
	}
}

fn new_fast_shared_pair_cache_in_slice(slots voidptr, pow2_slots int, overflow_opt bool) &FastSharedPairCache {
	if pow2_slots <= 0 {
		return &FastSharedPairCache{
			overflow_opt: overflow_opt
		}
	}
	if isnil(slots) {
		return if overflow_opt {
			new_fast_shared_pair_cache_with_overflow(pow2_slots)
		} else {
			new_fast_shared_pair_cache(pow2_slots)
		}
	}
	eff_slots := if pow2_slots < 4 { 4 } else { pow2_slots }
	return &FastSharedPairCache{
		slots:         unsafe { &u64(slots) }
		bucket_mask:   u64((eff_slots >> 2) - 1)
		spill_enabled: true
		owns_slots:    false
		mmap_backed:   false
		overflow_opt:  overflow_opt
	}
}

pub fn new_fast_shared_pair_cache_with_overflow(pow2_slots int) &FastSharedPairCache {
	mut c := new_fast_shared_pair_cache(pow2_slots)
	c.overflow_opt = true
	return c
}

pub fn new_fast_shared_pair_cache_nospill(pow2_slots int) &FastSharedPairCache {
	if pow2_slots <= 0 {
		return &FastSharedPairCache{
			spill_enabled: false
		}
	}
	eff_slots := if pow2_slots < 4 { 4 } else { pow2_slots }
	slots, mmap_backed := if eff_slots >= 4096 {
		alloc_aligned64_u64_mmap(eff_slots * 2)
	} else {
		alloc_aligned64_u64(eff_slots * 2)
	}
	return &FastSharedPairCache{
		slots:         slots
		bucket_mask:   u64((eff_slots >> 2) - 1)
		spill_enabled: false
		owns_slots:    true
		mmap_backed:   mmap_backed
	}
}

@[noinline]
fn (mut c FastSharedPairCache) ensure_overflow() &mem.SharedPairMap {
	for {
		st := mem.atomic_load_acq_u64(&c.overflow_state)
		if st >= 2 {
			return unsafe { &mem.SharedPairMap(c.overflow) }
		}
		if st == 0 && mem.atomic_cas_acq_rel_u64(&c.overflow_state, 0, 1) {
			m := mem.new_shared_pair_map_with_cap(16)
			c.overflow = voidptr(m)
			mem.atomic_store_rel_u64(&c.overflow_state, 2)
			return m
		}
	}
	return unsafe { &mem.SharedPairMap(c.overflow) }
}

@[noinline]
fn (mut c FastSharedPairCache) insert_val_overflow(key u64, val u32) u32 {
	mut ov := c.ensure_overflow()
	for {
		st := mem.atomic_load_acq_u64(&c.overflow_state)
		if st == 3 {
			break
		}
		if mem.atomic_cas_acq_rel_u64(&c.overflow_state, 2, 3) {
			break
		}
	}
	return ov.insert_or_get(key, val)
}

@[noinline]
fn (c &FastSharedPairCache) get_overflow_only(key u64) ?u32 {
	if mem.atomic_load_acq_u64(&c.overflow_state) == 3 {
		return unsafe { &mem.SharedPairMap(c.overflow) }.get(key)
	}
	return none
}

@[inline]
pub fn fast_pair_hash(key u64) u64 {
	mut h := (key ^ (key >> 30)) * u64(0xbf58476d1ce4e5b9)
	h ^= h >> 27
	h *= u64(0x94d049bb133111eb)
	return h ^ (h >> 31)
}

@[inline]
pub fn (c &FastSharedPairCache) prefetch_read(key u64) {
	if !isnil(c.slots) && key != 0 {
		b_idx := fast_pair_hash(key) & c.bucket_mask
		mem.prefetch_read(unsafe { voidptr(&c.slots[b_idx * 8]) })
	}
}

@[inline]
pub fn (c &FastSharedPairCache) prefetch_read_hashed(fh u64) {
	if !isnil(c.slots) {
		b_idx := fh & c.bucket_mask
		mem.prefetch_read(unsafe { voidptr(&c.slots[b_idx * 8]) })
	}
}

@[inline]
pub fn (c &FastSharedPairCache) prefetch_write(key u64) {
	if !isnil(c.slots) && key != 0 {
		b_idx := fast_pair_hash(key) & c.bucket_mask
		mem.prefetch_write(unsafe { voidptr(&c.slots[b_idx * 8]) })
	}
}

@[inline]
pub fn (c &FastSharedPairCache) prefetch_write_hashed(fh u64) {
	if !isnil(c.slots) {
		b_idx := fh & c.bucket_mask
		mem.prefetch_write(unsafe { voidptr(&c.slots[b_idx * 8]) })
	}
}

@[inline]
fn fspc_val_ptr(s_ptr &u64, p int) &u32 {
	return unsafe { &u32(s_ptr + 5) + p }
}

@[inline]
fn fspc_val_word_and_shift(s_ptr &u64, p int) (&u64, int) {
	return unsafe { s_ptr + 5 + (p >> 1) }, (p & 1) << 5
}

@[inline]
fn fspc_load_val_acq_u32(s_ptr &u64, p int) u32 {
	$if (clang || gcc) && !tinyc {
		return unsafe { C.__atomic_load_n(fspc_val_ptr(s_ptr, p), 2) }
	} $else {
		w_ptr, shift := fspc_val_word_and_shift(s_ptr, p)
		return u32(mem.atomic_load_acq_u64(w_ptr) >> shift)
	}
}

@[inline]
fn fspc_load_val_rlx_u32(s_ptr &u64, p int) u32 {
	$if (clang || gcc) && !tinyc {
		return unsafe { C.__atomic_load_n(fspc_val_ptr(s_ptr, p), 0) }
	} $else {
		w_ptr, shift := fspc_val_word_and_shift(s_ptr, p)
		return u32(mem.atomic_load_rlx_u64(w_ptr) >> shift)
	}
}

@[noinline]
fn wait_fast_pair_slot_slow_way(s_ptr &u64, p int) u32 {
	mut v := fspc_load_val_acq_u32(s_ptr, p)
	for v == fspc_val_empty || v == fspc_val_publishing {
		mem.cpu_pause()
		v = fspc_load_val_acq_u32(s_ptr, p)
	}
	return v - 1
}

@[inline]
fn read_fast_pair_slot_way(s_ptr &u64, p int) u32 {
	v := fspc_load_val_acq_u32(s_ptr, p)
	if _likely_(v != fspc_val_empty && v != fspc_val_publishing) {
		return v - 1
	}
	return wait_fast_pair_slot_slow_way(s_ptr, p)
}

@[inline]
fn write_fast_pair_slot_way(s_ptr &u64, p int, val u32) {
	$if (clang || gcc) && !tinyc {
		unsafe {
			C.__atomic_store_n(fspc_val_ptr(s_ptr, p), val + 1, 3)
		}
	} $else {
		w_ptr, shift := fspc_val_word_and_shift(s_ptr, p)
		mask := u64(0xFFFF_FFFF) << shift
		bits := u64(val + 1) << shift
		mut cur := mem.atomic_load_rlx_u64(w_ptr)
		for !mem.atomic_cas_acq_rel_u64(w_ptr, cur, (cur & ~mask) | bits) {
			cur = mem.atomic_load_rlx_u64(w_ptr)
		}
	}
}

@[noinline]
fn (c &FastSharedPairCache) get_spill(h u64, b_idx u64, key u64) ?u32 {
	if c.bucket_mask != 0 {
		b2 := (b_idx ^ ((((h >> 32) & 63) << 1) | 1)) & c.bucket_mask
		s_ptr := unsafe { &c.slots[b2 * 8] }
		for p in 0 .. fspc_ways {
			k := mem.atomic_load_rlx_u64(unsafe { s_ptr + p })
			if k == key {
				return read_fast_pair_slot_way(s_ptr, p)
			}
			if k == 0 {
				if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
					return c.get_overflow_only(key)
				}
				return none
			}
		}
	}
	st := mem.atomic_load_acq_u64(&c.overflow_state)
	if _unlikely_(st >= 2 && (c.overflow_opt || st == 3)) {
		return unsafe { &mem.SharedPairMap(c.overflow) }.get(key)
	}
	return none
}

@[inline]
pub fn (c &FastSharedPairCache) get(key u64) ?u32 {
	if _unlikely_(isnil(c.slots) || key == 0) {
		return none
	}
	h := fast_pair_hash(key)
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	for p in 0 .. fspc_ways {
		k := mem.atomic_load_rlx_u64(unsafe { s_ptr + p })
		if k == key {
			return read_fast_pair_slot_way(s_ptr, p)
		}
		if k == 0 {
			if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
				return c.get_overflow_only(key)
			}
			return none
		}
	}
	if _unlikely_(!c.spill_enabled) {
		if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
			return c.get_overflow_only(key)
		}
		return none
	}
	return c.get_spill(h, b_idx, key)
}

@[inline]
pub fn (c &FastSharedPairCache) get_with_hash(key u64, h u64) ?u32 {
	if _unlikely_(isnil(c.slots) || key == 0) {
		return none
	}
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	for p in 0 .. fspc_ways {
		k := mem.atomic_load_rlx_u64(unsafe { s_ptr + p })
		if k == key {
			return read_fast_pair_slot_way(s_ptr, p)
		}
		if k == 0 {
			if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
				return c.get_overflow_only(key)
			}
			return none
		}
	}
	if _unlikely_(!c.spill_enabled) {
		if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
			return c.get_overflow_only(key)
		}
		return none
	}
	return c.get_spill(h, b_idx, key)
}

@[noinline]
fn (mut c FastSharedPairCache) insert_or_get_spill(h u64, b_idx u64, key u64, val u32) u32 {
	if c.bucket_mask != 0 {
		b2 := (b_idx ^ ((((h >> 32) & 63) << 1) | 1)) & c.bucket_mask
		s_ptr := unsafe { &c.slots[b2 * 8] }
		for p in 0 .. fspc_ways {
			k_ptr := unsafe { s_ptr + p }
			k := mem.atomic_load_rlx_u64(k_ptr)
			if k == 0 {
				if _likely_(mem.atomic_cas_acq_rel_u64(k_ptr, 0, key)) {
					write_fast_pair_slot_way(s_ptr, p, val)
					return val
				}
				k2 := mem.atomic_load_rlx_u64(k_ptr)
				if k2 == key {
					return read_fast_pair_slot_way(s_ptr, p)
				}
			} else if k == key {
				return read_fast_pair_slot_way(s_ptr, p)
			}
		}
	}
	if _unlikely_(c.overflow_opt) {
		mut ov := c.ensure_overflow()
		return ov.insert_or_get(key, val)
	}
	return val
}

@[noinline]
fn (mut c FastSharedPairCache) insert_or_get_slow(h u64, b_idx u64, s_ptr &u64, start_p int, key u64, val u32) u32 {
	if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
		if existing := c.get_overflow_only(key) {
			return existing
		}
	}
	for p := start_p; p < fspc_ways; p++ {
		k_ptr := unsafe { s_ptr + p }
		if p != start_p {
			k := mem.atomic_load_rlx_u64(k_ptr)
			if k == key {
				return read_fast_pair_slot_way(s_ptr, p)
			}
			if k != 0 {
				continue
			}
		}
		if _likely_(mem.atomic_cas_acq_rel_u64(k_ptr, 0, key)) {
			write_fast_pair_slot_way(s_ptr, p, val)
			return val
		}
		k2 := mem.atomic_load_rlx_u64(k_ptr)
		if k2 == key {
			return read_fast_pair_slot_way(s_ptr, p)
		}
	}
	if _unlikely_(!c.spill_enabled) {
		return val
	}
	return c.insert_or_get_spill(h, b_idx, key, val)
}

@[inline]
pub fn (c &FastSharedPairCache) get_and_hash(key u64, mut out_hash &u64) ?u32 {
	if _unlikely_(isnil(c.slots) || key == 0) {
		unsafe {
			*out_hash = 0
		}
		return none
	}
	h := fast_pair_hash(key)
	unsafe {
		*out_hash = h
	}
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	for p in 0 .. fspc_ways {
		k := mem.atomic_load_rlx_u64(unsafe { s_ptr + p })
		if k == key {
			return read_fast_pair_slot_way(s_ptr, p)
		}
		if k == 0 {
			if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
				return c.get_overflow_only(key)
			}
			return none
		}
	}
	if _unlikely_(!c.spill_enabled) {
		if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
			return c.get_overflow_only(key)
		}
		return none
	}
	return c.get_spill(h, b_idx, key)
}

@[inline]
pub fn (mut c FastSharedPairCache) insert_or_get(key u64, val u32) u32 {
	if _unlikely_(isnil(c.slots) || key == 0) {
		return val
	}
	if _unlikely_(val >= fspc_val_overflow) {
		return c.insert_val_overflow(key, val)
	}
	h := fast_pair_hash(key)
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	// Inline read-only hit probe before falling into the slow CAS publish path.
	for p in 0 .. fspc_ways {
		k := mem.atomic_load_rlx_u64(unsafe { s_ptr + p })
		if k == key {
			return read_fast_pair_slot_way(s_ptr, p)
		}
		if k == 0 {
			return c.insert_or_get_slow(h, b_idx, s_ptr, p, key, val)
		}
	}
	return c.insert_or_get_slow(h, b_idx, s_ptr, fspc_ways, key, val)
}

@[noinline]
fn (mut c FastSharedPairCache) reserve_or_get_spill(h u64, b_idx u64, key u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if c.bucket_mask != 0 {
		b2 := (b_idx ^ ((((h >> 32) & 63) << 1) | 1)) & c.bucket_mask
		s_ptr := unsafe { &c.slots[b2 * 8] }
		for p in 0 .. fspc_ways {
			k_ptr := unsafe { s_ptr + p }
			k := mem.atomic_load_rlx_u64(k_ptr)
			if k == 0 {
				if _likely_(mem.atomic_cas_acq_rel_u64(k_ptr, 0, key)) {
					val := create(ctx)
					if _unlikely_(val >= fspc_val_overflow) {
						panic('FastSharedPairCache reserve_or_get overflow value')
					}
					write_fast_pair_slot_way(s_ptr, p, val)
					return val
				}
				k2 := mem.atomic_load_rlx_u64(k_ptr)
				if k2 == key {
					return read_fast_pair_slot_way(s_ptr, p)
				}
			} else if k == key {
				return read_fast_pair_slot_way(s_ptr, p)
			}
		}
	}
	if _unlikely_(c.overflow_opt) {
		mut ov := c.ensure_overflow()
		return ov.reserve_or_get(key, ctx, create)
	}
	return create(ctx)
}

@[noinline]
pub fn (mut c FastSharedPairCache) reserve_or_get_hashed(key u64, h u64, ctx voidptr, create fn (voidptr) u32) u32 {
	if _unlikely_(isnil(c.slots) || key == 0) {
		return create(ctx)
	}
	if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
		if existing := c.get_overflow_only(key) {
			return existing
		}
	}
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	for p in 0 .. fspc_ways {
		k_ptr := unsafe { s_ptr + p }
		k := mem.atomic_load_rlx_u64(k_ptr)
		if k == 0 {
			if _likely_(mem.atomic_cas_acq_rel_u64(k_ptr, 0, key)) {
				val := create(ctx)
				if _unlikely_(val >= fspc_val_overflow) {
					panic('FastSharedPairCache reserve_or_get overflow value')
				}
				write_fast_pair_slot_way(s_ptr, p, val)
				return val
			}
			k2 := mem.atomic_load_rlx_u64(k_ptr)
			if k2 == key {
				return read_fast_pair_slot_way(s_ptr, p)
			}
		} else if k == key {
			return read_fast_pair_slot_way(s_ptr, p)
		}
	}
	if _unlikely_(!c.spill_enabled) {
		return create(ctx)
	}
	return c.reserve_or_get_spill(h, b_idx, key, ctx, create)
}

// reserve_nospill_hashed inserts a slot in the primary 5-way cache line only.
// create is invoked exclusively by the CAS winner so duplicate races and full
// buckets allocate zero slab entries and never spill into SharedPairMap.
@[noinline]
fn (mut c FastSharedPairCache) reserve_nospill_hashed(key u64, h u64, ctx voidptr, create fn (voidptr) u32) {
	if _unlikely_(isnil(c.slots) || key == 0) {
		return
	}
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	for p in 0 .. fspc_ways {
		k_ptr := unsafe { s_ptr + p }
		k := mem.atomic_load_rlx_u64(k_ptr)
		if k == key {
			return
		}
		if k == 0 {
			if _likely_(mem.atomic_cas_acq_rel_u64(k_ptr, 0, key)) {
				val := create(ctx)
				if _unlikely_(val >= fspc_val_overflow) {
					panic('FastSharedPairCache reserve_nospill overflow value')
				}
				write_fast_pair_slot_way(s_ptr, p, val)
				return
			}
			k2 := mem.atomic_load_rlx_u64(k_ptr)
			if k2 == key {
				return
			}
		}
	}
}

@[inline]
fn (c &FastSharedPairCache) get_with_hash_or_slot(key u64, h u64, mut out_start_p &int) ?u32 {
	if _unlikely_(isnil(c.slots) || key == 0) {
		unsafe {
			*out_start_p = 0
		}
		return none
	}
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	for p in 0 .. fspc_ways {
		k := mem.atomic_load_rlx_u64(unsafe { s_ptr + p })
		if k == key {
			return read_fast_pair_slot_way(s_ptr, p)
		}
		if k == 0 {
			if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
				if ov := c.get_overflow_only(key) {
					return ov
				}
			}
			unsafe {
				*out_start_p = p
			}
			return none
		}
	}
	unsafe {
		*out_start_p = fspc_ways
	}
	if _unlikely_(!c.spill_enabled) {
		if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
			return c.get_overflow_only(key)
		}
		return none
	}
	return c.get_spill(h, b_idx, key)
}

@[inline]
fn (mut c FastSharedPairCache) insert_or_get_from_slot(key u64, h u64, val u32, start_p int) u32 {
	if _unlikely_(isnil(c.slots) || key == 0) {
		return val
	}
	if _unlikely_(val >= fspc_val_overflow) {
		return c.insert_val_overflow(key, val)
	}
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	return c.insert_or_get_slow(h, b_idx, s_ptr, start_p, key, val)
}

@[inline]
pub fn (mut c FastSharedPairCache) insert_or_get_hashed(key u64, h u64, val u32) u32 {
	if _unlikely_(isnil(c.slots) || key == 0) {
		return val
	}
	if _unlikely_(val >= fspc_val_overflow) {
		return c.insert_val_overflow(key, val)
	}
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	// Inline read-only hit probe before falling into the slow CAS publish path.
	for p in 0 .. fspc_ways {
		k := mem.atomic_load_rlx_u64(unsafe { s_ptr + p })
		if k == key {
			return read_fast_pair_slot_way(s_ptr, p)
		}
		if k == 0 {
			return c.insert_or_get_slow(h, b_idx, s_ptr, p, key, val)
		}
	}
	return c.insert_or_get_slow(h, b_idx, s_ptr, fspc_ways, key, val)
}

@[noinline]
fn (mut c FastSharedPairCache) put_spill(h u64, b_idx u64, key u64, val u32) {
	if c.bucket_mask != 0 {
		b2 := (b_idx ^ ((((h >> 32) & 63) << 1) | 1)) & c.bucket_mask
		s2_ptr := unsafe { &c.slots[b2 * 8] }
		for p in 0 .. fspc_ways {
			k_ptr := unsafe { s2_ptr + p }
			k := mem.atomic_load_rlx_u64(k_ptr)
			if k == 0 {
				if _likely_(mem.atomic_cas_acq_rel_u64(k_ptr, 0, key)) {
					write_fast_pair_slot_way(s2_ptr, p, val)
					return
				}
				k2 := mem.atomic_load_rlx_u64(k_ptr)
				if k2 == key {
					return
				}
			} else if k == key {
				return
			}
		}
	}
	if _unlikely_(c.overflow_opt) {
		mut ov := c.ensure_overflow()
		_ = ov.insert_or_get(key, val)
	}
}

@[noinline]
fn (mut c FastSharedPairCache) put_hashed_slow(h u64, b_idx u64, s_ptr &u64, start_p int, key u64, val u32) {
	if _unlikely_(mem.atomic_load_rlx_u64(&c.overflow_state) == 3) {
		if _ := c.get_overflow_only(key) {
			return
		}
	}
	for p := start_p; p < fspc_ways; p++ {
		k_ptr := unsafe { s_ptr + p }
		if p != start_p {
			k := mem.atomic_load_rlx_u64(k_ptr)
			if k == key {
				return
			}
			if k != 0 {
				continue
			}
		}
		if _likely_(mem.atomic_cas_acq_rel_u64(k_ptr, 0, key)) {
			write_fast_pair_slot_way(s_ptr, p, val)
			return
		}
		k2 := mem.atomic_load_rlx_u64(k_ptr)
		if k2 == key {
			return
		}
	}
	if _unlikely_(!c.spill_enabled) {
		return
	}
	c.put_spill(h, b_idx, key, val)
}

@[inline]
pub fn (mut c FastSharedPairCache) put_hashed(key u64, h u64, val u32) {
	if _unlikely_(isnil(c.slots) || key == 0) {
		return
	}
	if _unlikely_(val >= fspc_val_overflow) {
		_ = c.insert_val_overflow(key, val)
		return
	}
	b_idx := h & c.bucket_mask
	s_ptr := unsafe { &c.slots[b_idx * 8] }
	// Inline read-only hit probe before falling into the slow CAS publish path.
	for p in 0 .. fspc_ways {
		k := mem.atomic_load_rlx_u64(unsafe { s_ptr + p })
		if k == key {
			return
		}
		if k == 0 {
			c.put_hashed_slow(h, b_idx, s_ptr, p, key, val)
			return
		}
	}
	c.put_hashed_slow(h, b_idx, s_ptr, fspc_ways, key, val)
}

pub fn (c &FastSharedPairCache) count() u64 {
	if isnil(c.slots) {
		return 0
	}
	total_buckets := c.bucket_mask + 1
	mut n := u64(0)
	for b := u64(0); b < total_buckets; b++ {
		s_ptr := unsafe { &c.slots[b * 8] }
		for p in 0 .. fspc_ways {
			v := fspc_load_val_rlx_u32(s_ptr, p)
			if v != fspc_val_empty && v != fspc_val_publishing {
				n++
			}
		}
	}
	if mem.atomic_load_acq_u64(&c.overflow_state) >= 2 && !isnil(c.overflow) {
		n += u64(unsafe { &mem.SharedPairMap(c.overflow) }.count())
	}
	return n
}

@[noalloc]
pub fn (c &FastSharedPairCache) alloc_bytes() u64 {
	if isnil(c.slots) {
		return 0
	}
	return (c.bucket_mask + 1) * 64
}

pub fn (mut c FastSharedPairCache) reclaim_retired() {
	if mem.atomic_load_acq_u64(&c.overflow_state) >= 2 && !isnil(c.overflow) {
		mut ov := unsafe { &mem.SharedPairMap(c.overflow) }
		ov.reclaim_retired()
	}
}

pub fn (mut c FastSharedPairCache) free() {
	if !isnil(c.overflow) {
		mut ov := unsafe { &mem.SharedPairMap(c.overflow) }
		ov.free()
		unsafe {
			free(c.overflow)
		}
		c.overflow = unsafe { nil }
	}
	c.overflow_state = 0
	if !isnil(c.slots) {
		if c.owns_slots {
			if c.mmap_backed {
				$if (linux || macos) && !freestanding && !syscalls {
					unsafe {
						_ = C.munmap(voidptr(c.slots), uint(c.alloc_bytes()))
					}
				} $else {
					mem.free_noscan(c.slots)
				}
			} else {
				mem.free_noscan(c.slots)
			}
		}
		c.slots = unsafe { nil }
	}
}

struct PropMapBuf {
mut:
	ptr &u8 = unsafe { nil }
}

pub struct UnionPropEntry {
pub:
	union_ty        mem.TypeId
	name_atom       mem.AtomId
	without_augment bool
	prop            PropertyInfo
}

struct StoreUnionPropCtx {
mut:
	ups             &UnionPropStore = unsafe { nil }
	union_ty        mem.TypeId
	name_atom       mem.AtomId
	without_augment bool
	prop            PropertyInfo
}

struct UnionPropStore {
mut:
	entries    FlatSlab[UnionPropEntry]
	shared_set &mem.SharedHandleSet = unsafe { nil }
	fast_cache &FastSharedPairCache = unsafe { nil }
	local_map  mem.SwissMapU64[u32]
}

fn new_union_prop_store(shared bool) &UnionPropStore {
	mb := u64(1024 * 1024)
	res := if shared { 16 * mb } else { 4 * mb }
	mut ups := &UnionPropStore{
		entries: new_flat_slab[UnionPropEntry](shared, res, 16384)
	}
	if shared {
		ups.shared_set = mem.new_shared_handle_set_with_cap(16)
		ups.fast_cache = new_fast_shared_pair_cache(16384)
	} else {
		ups.local_map = mem.new_swiss_map_u64[u32](128)
	}
	return ups
}

fn (mut ups UnionPropStore) reclaim_retired() {
	if !isnil(ups.shared_set) {
		ups.shared_set.reclaim_retired()
	}
}

fn (mut ups UnionPropStore) free() {
	ups.entries.free()
	unsafe {
		if !isnil(ups.shared_set) {
			ups.shared_set.free()
			free(ups.shared_set)
			ups.shared_set = nil
		}
		if !isnil(ups.fast_cache) {
			ups.fast_cache.free()
			free(ups.fast_cache)
			ups.fast_cache = nil
		}
	}
	ups.local_map.free()
}

@[inline]
fn hash_union_prop_key(union_ty mem.TypeId, name_atom mem.AtomId, without_augment bool) u64 {
	mut k := (u64(union_ty) << 32) | u64(name_atom)
	if without_augment {
		k ^= u64(0x9e37_79b9_7f4a_7c15)
	}
	mut h := fast_mix64(k)
	if _unlikely_(h <= 1) {
		h ^= u64(0x9e37_79b9_7f4a_7c15)
	}
	return h
}

fn eq_union_prop_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreUnionPropCtx(raw) }
	e := ctx.ups.entries.get_unchecked(id)
	return e.union_ty == ctx.union_ty && e.name_atom == ctx.name_atom
		&& e.without_augment == ctx.without_augment
}

fn alloc_union_prop_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreUnionPropCtx(raw) }
	return ctx.ups.entries.alloc_one(UnionPropEntry{
		union_ty:        ctx.union_ty
		name_atom:       ctx.name_atom
		without_augment: ctx.without_augment
		prop:            ctx.prop
	})
}

@[noinline]
fn (mut st TypeStore) ensure_union_prop_store() &UnionPropStore {
	if st.shared {
		st.types.mu.lock()
		mut ups := st.union_prop_store
		if isnil(ups) {
			ups = new_union_prop_store(true)
			mem.atomic_store_rel_u64(unsafe { &u64(&st.union_prop_store) }, u64(ups))
		}
		st.types.mu.unlock()
		return ups
	}
	if isnil(st.union_prop_store) {
		st.union_prop_store = new_union_prop_store(false)
	}
	return st.union_prop_store
}

@[inline]
pub fn (st &TypeStore) get_union_property_cached(union_ty mem.TypeId, name_atom mem.AtomId, without_augment bool) ?PropertyInfo {
	ups := if st.shared {
		unsafe { &UnionPropStore(voidptr(mem.atomic_load_acq_u64(&u64(&st.union_prop_store)))) }
	} else {
		st.union_prop_store
	}
	if isnil(ups) {
		return none
	}
	h := hash_union_prop_key(union_ty, name_atom, without_augment)
	if st.shared {
		fh := fast_pair_hash(h)
		if id := ups.fast_cache.get_with_hash(h, fh) {
			e := ups.entries.get_unchecked(id)
			if e.union_ty == union_ty && e.name_atom == name_atom
				&& e.without_augment == without_augment {
				return e.prop
			}
		}
		mut ctx := StoreUnionPropCtx{
			ups:             unsafe { ups }
			union_ty:        union_ty
			name_atom:       name_atom
			without_augment: without_augment
		}
		id := ups.shared_set.find_ctx(u32(h ^ (h >> 32)), voidptr(&ctx), eq_union_prop_cb)
		if id != 0 {
			mut fc := unsafe { ups.fast_cache }
			_ = fc.insert_or_get_hashed(h, fh, id)
			return ups.entries.get_unchecked(id).prop
		}
		return none
	}
	if id := ups.local_map.get(h) {
		e := ups.entries.get_unchecked(id)
		if e.union_ty == union_ty && e.name_atom == name_atom
			&& e.without_augment == without_augment {
			return e.prop
		}
	}
	return none
}

pub fn (mut st TypeStore) set_union_property_cached(union_ty mem.TypeId, name_atom mem.AtomId, without_augment bool, prop PropertyInfo) PropertyInfo {
	mut ups := if st.shared {
		unsafe { &UnionPropStore(voidptr(mem.atomic_load_acq_u64(&u64(&st.union_prop_store)))) }
	} else {
		st.union_prop_store
	}
	if isnil(ups) {
		ups = st.ensure_union_prop_store()
	}
	h := hash_union_prop_key(union_ty, name_atom, without_augment)
	if st.shared {
		mut ctx := StoreUnionPropCtx{
			ups:             ups
			union_ty:        union_ty
			name_atom:       name_atom
			without_augment: without_augment
			prop:            prop
		}
		id := ups.shared_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx), eq_union_prop_cb,
			alloc_union_prop_cb)
		fh := fast_pair_hash(h)
		_ = ups.fast_cache.insert_or_get_hashed(h, fh, id)
		return ups.entries.get_unchecked(id).prop
	}
	if existing := ups.local_map.get(h) {
		e := ups.entries.get_unchecked(existing)
		if e.union_ty == union_ty && e.name_atom == name_atom
			&& e.without_augment == without_augment {
			return e.prop
		}
	}
	id := ups.entries.alloc_one(UnionPropEntry{
		union_ty:        union_ty
		name_atom:       name_atom
		without_augment: without_augment
		prop:            prop
	})
	ups.local_map.set(h, id)
	return prop
}

// Shared-only lazy intersection property cache (1 MiB fixed, 5-way nospill).
// Stores exact non-zero key (u64(u32(ty)) << 32) | u64(name_atom) -> PropId (u32)
// in st.props (20B, immutable, res_big <= 26.8M entries << fspc_val_overflow,
// index 0 reserved nil). Reusing st.props avoids a separate FlatSlab reserve and
// per-entry ty/atom duplication (20B vs 28B packed4); release/acquire on the
// FastSharedPairCache value slot publishes st.props[id] and st.prop_extras.
const inter_prop_cache_slots = 65536

struct StoreInterPropCtx {
mut:
	st   &TypeStore = unsafe { nil }
	prop PropertyInfo
}

fn alloc_inter_prop_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreInterPropCtx(raw) }
	return ctx.st.props.alloc_one(ctx.prop)
}

@[noinline]
fn (mut st TypeStore) ensure_inter_prop_store() &FastSharedPairCache {
	cur := unsafe {
		&FastSharedPairCache(voidptr(mem.atomic_load_acq_u64(&u64(&st.inter_prop_store))))
	}
	if !isnil(cur) {
		return cur
	}
	mut fresh := new_fast_shared_pair_cache_nospill(inter_prop_cache_slots)
	if mem.atomic_cas_acq_rel_u64(unsafe { &u64(&st.inter_prop_store) }, 0,
		u64(voidptr(fresh))) {
		return fresh
	}
	fresh.free()
	unsafe {
		free(fresh)
	}
	return unsafe {
		&FastSharedPairCache(voidptr(mem.atomic_load_acq_u64(&u64(&st.inter_prop_store))))
	}
}

@[inline]
pub fn (st &TypeStore) get_intersection_property_cached(ty mem.TypeId, name_atom u32) (bool, PropertyInfo) {
	if !st.shared {
		return false, PropertyInfo{}
	}
	ips := unsafe {
		&FastSharedPairCache(voidptr(mem.atomic_load_acq_u64(&u64(&st.inter_prop_store))))
	}
	if _unlikely_(isnil(ips)) {
		return false, PropertyInfo{}
	}
	key := (u64(u32(ty)) << 32) | u64(name_atom)
	if _unlikely_(key == 0) {
		return false, PropertyInfo{}
	}
	fh := fast_pair_hash(key)
	if id := ips.get_with_hash(key, fh) {
		if _likely_(id != 0) {
			return true, unsafe { *st.props.get_unchecked(id) }
		}
	}
	return false, PropertyInfo{}
}

pub fn (mut st TypeStore) set_intersection_property_cached(ty mem.TypeId, name_atom u32, prop PropertyInfo) {
	if !st.shared {
		return
	}
	key := (u64(u32(ty)) << 32) | u64(name_atom)
	if _unlikely_(key == 0) {
		return
	}
	mut ips := unsafe {
		&FastSharedPairCache(voidptr(mem.atomic_load_acq_u64(&u64(&st.inter_prop_store))))
	}
	if _unlikely_(isnil(ips)) {
		ips = st.ensure_inter_prop_store()
	}
	fh := fast_pair_hash(key)
	mut ctx := StoreInterPropCtx{
		st:   st
		prop: prop
	}
	ips.reserve_nospill_hashed(key, fh, voidptr(&ctx), alloc_inter_prop_cb)
}

pub fn (st &TypeStore) inter_prop_store_allocated() bool {
	if !st.shared {
		return !isnil(st.inter_prop_store)
	}
	return !isnil(unsafe {
		voidptr(mem.atomic_load_acq_u64(&u64(&st.inter_prop_store)))
	})
}

pub fn (st &TypeStore) inter_prop_store_bytes() u64 {
	ips := if st.shared {
		unsafe {
			&FastSharedPairCache(voidptr(mem.atomic_load_acq_u64(&u64(&st.inter_prop_store))))
		}
	} else {
		st.inter_prop_store
	}
	if isnil(ips) {
		return 0
	}
	return ips.alloc_bytes()
}

pub fn (st &TypeStore) inter_prop_store_count() u64 {
	ips := if st.shared {
		unsafe {
			&FastSharedPairCache(voidptr(mem.atomic_load_acq_u64(&u64(&st.inter_prop_store))))
		}
	} else {
		st.inter_prop_store
	}
	if isnil(ips) {
		return 0
	}
	return ips.count()
}

@[inline]
pub fn (st &TypeStore) union_members_view(ty mem.TypeId) []mem.TypeId {
	if _unlikely_(ty == mem.nil_type_id) {
		return empty_view[mem.TypeId]()
	}
	d := st.types.get(u32(ty))
	if d.kind != .union || d.scalar1 == 0 || d.scalar0 == 0 || _unlikely_(isnil(st.type_lists.base)) {
		return empty_view[mem.TypeId]()
	}
	return ptr_view(unsafe { &mem.TypeId(&st.type_lists.base[d.scalar0]) }, int(d.scalar1))
}

struct UnionMergeNode {
mut:
	val mem.TypeId
	pos int
	end int
}

@[direct_array_access; inline]
fn union_heap_sift_down(heap &UnionMergeNode, heap_sz int, start_idx int, cmp fn (mem.TypeId, mem.TypeId, voidptr) int, ctx voidptr) {
	mut idx := start_idx
	mut h := unsafe { heap }
	cur := unsafe { h[idx] }
	for {
		left := idx * 2 + 1
		if left >= heap_sz {
			break
		}
		mut best_child := left
		right := left + 1
		if right < heap_sz {
			rv := unsafe { h[right].val }
			lv := unsafe { h[left].val }
			if rv != lv && cmp(rv, lv, ctx) < 0 {
				best_child = right
			}
		}
		bv := unsafe { h[best_child].val }
		if bv != cur.val && cmp(bv, cur.val, ctx) < 0 {
			unsafe {
				h[idx] = h[best_child]
			}
			idx = best_child
		} else {
			break
		}
	}
	unsafe {
		h[idx] = cur
	}
}

@[direct_array_access; noinline]
fn merge_sorted_union_runs_heap_buf(heap &UnionMergeNode, init_sz int, items []mem.TypeId, cmp fn (mem.TypeId, mem.TypeId, voidptr) int, ctx voidptr, mut out []mem.TypeId) {
	mut heap_sz := init_sz
	if heap_sz <= 0 {
		return
	}
	mut h := unsafe { heap }
	for i := (heap_sz >> 1) - 1; i >= 0; i-- {
		union_heap_sift_down(h, heap_sz, i, cmp, ctx)
	}
	mut prev := mem.nil_type_id
	mut has_prev := false
	for heap_sz > 1 {
		best_t := unsafe { h[0].val }
		if !has_prev || best_t != prev {
			out << best_t
			prev = best_t
			has_prev = true
		}
		for heap_sz > 0 && unsafe { h[0].val } == best_t {
			p := unsafe { h[0].pos } + 1
			if p < unsafe { h[0].end } {
				unsafe {
					h[0].pos = p
					h[0].val = items[p]
				}
				union_heap_sift_down(h, heap_sz, 0, cmp, ctx)
			} else {
				heap_sz--
				if heap_sz > 0 {
					unsafe {
						h[0] = h[heap_sz]
					}
					union_heap_sift_down(h, heap_sz, 0, cmp, ctx)
				}
			}
		}
	}
	if heap_sz == 1 {
		mut p := unsafe { h[0].pos }
		end := unsafe { h[0].end }
		for p < end {
			t := items[p]
			p++
			if !has_prev || t != prev {
				out << t
				prev = t
				has_prev = true
			}
		}
	}
}

@[direct_array_access; noinline]
fn merge_sorted_union_runs_heap(runs []UnionRunSpan, items []mem.TypeId, cmp fn (mem.TypeId, mem.TypeId, voidptr) int, ctx voidptr, mut out []mem.TypeId) {
	mut h_nodes := []UnionMergeNode{cap: runs.len}
	for r in runs {
		if r.len > 0 {
			st := int(r.start)
			h_nodes << UnionMergeNode{
				val: items[st]
				pos: st
				end: st + int(r.len)
			}
		}
	}
	if h_nodes.len > 0 {
		merge_sorted_union_runs_heap_buf(unsafe { &h_nodes[0] }, h_nodes.len, items, cmp,
			ctx, mut out)
	}
	unsafe {
		h_nodes.free()
	}
}

@[direct_array_access]
pub fn merge_sorted_union_runs(runs []UnionRunSpan, items []mem.TypeId, cmp fn (mem.TypeId, mem.TypeId, voidptr) int, ctx voidptr, mut out []mem.TypeId) {
	out.clear()
	if runs.len == 0 {
		return
	}
	if runs.len == 1 {
		r0 := runs[0]
		end0 := int(r0.start + r0.len)
		mut prev := mem.nil_type_id
		mut has_prev := false
		for i := int(r0.start); i < end0; i++ {
			t := items[i]
			if !has_prev || t != prev {
				out << t
				prev = t
				has_prev = true
			}
		}
		return
	}
	if runs.len == 2 {
		r0 := runs[0]
		r1 := runs[1]
		mut i0 := int(r0.start)
		end0 := i0 + int(r0.len)
		mut i1 := int(r1.start)
		end1 := i1 + int(r1.len)
		mut prev := mem.nil_type_id
		mut has_prev := false
		for i0 < end0 && i1 < end1 {
			a := items[i0]
			b := items[i1]
			c := if a == b { 0 } else { cmp(a, b, ctx) }
			mut pick := a
			if c <= 0 {
				i0++
				if c == 0 {
					i1++
				}
			} else {
				pick = b
				i1++
			}
			if !has_prev || pick != prev {
				out << pick
				prev = pick
				has_prev = true
			}
		}
		for i0 < end0 {
			pick := items[i0]
			i0++
			if !has_prev || pick != prev {
				out << pick
				prev = pick
				has_prev = true
			}
		}
		for i1 < end1 {
			pick := items[i1]
			i1++
			if !has_prev || pick != prev {
				out << pick
				prev = pick
				has_prev = true
			}
		}
		return
	}
	k := runs.len
	if k > 32 {
		merge_sorted_union_runs_heap(runs, items, cmp, ctx, mut out)
		return
	}
	if k > 6 {
		mut sh := [32]UnionMergeNode{}
		mut active := 0
		for r in 0 .. k {
			if runs[r].len > 0 {
				st := int(runs[r].start)
				sh[active] = UnionMergeNode{
					val: items[st]
					pos: st
					end: st + int(runs[r].len)
				}
				active++
			}
		}
		if active > 0 {
			merge_sorted_union_runs_heap_buf(unsafe { &sh[0] }, active, items, cmp, ctx, mut
				out)
		}
		return
	}
	mut pos := [6]int{}
	mut ends := [6]int{}
	mut active := 0
	for r in 0 .. k {
		if runs[r].len > 0 {
			st := int(runs[r].start)
			pos[active] = st
			ends[active] = st + int(runs[r].len)
			active++
		}
	}
	mut prev := mem.nil_type_id
	mut has_prev := false
	for active > 1 {
		mut best_r := 0
		mut best_t := items[pos[0]]
		for r in 1 .. active {
			t := items[pos[r]]
			if t != best_t && cmp(t, best_t, ctx) < 0 {
				best_r = r
				best_t = t
			}
		}
		if !has_prev || best_t != prev {
			out << best_t
			prev = best_t
			has_prev = true
		}
		mut r := active - 1
		for r >= best_r {
			if items[pos[r]] == best_t {
				pos[r]++
				if pos[r] >= ends[r] {
					active--
					if r < active {
						pos[r] = pos[active]
						ends[r] = ends[active]
					}
				}
			}
			r--
		}
	}
	if active == 1 {
		mut p := pos[0]
		end := ends[0]
		for p < end {
			t := items[p]
			p++
			if !has_prev || t != prev {
				out << t
				prev = t
				has_prev = true
			}
		}
	}
}

@[nocopy]
pub struct TypeStore {
pub:
	shared bool
pub mut:
	atoms          &mem.AtomTable = unsafe { nil }
	types          FlatSlab[TypeData]
	type_extras    FlatSlab[TypeExtra]
	signatures     FlatSlab[SignatureData]
	type_lists     FlatSlab[u32]
	sig_lists      FlatSlab[u32]
	tuple_elems    FlatSlab[TupleElementInfo]
	sig_params     FlatSlab[SignatureParam]
	props          FlatSlab[PropertyInfo]
	prop_extras    FlatSlab[PropWriteExtra]
	prop_map_bufs  FlatSlab[PropMapBuf]
	prop_map_bytes FlatSlab[u8]
	sig_predicates FlatSlab[TypePredicate]
	indices        FlatSlab[IndexInfo]
	members        FlatSlab[ResolvedMembers]
	mappers        FlatSlab[MapperData]
	mapper_pairs   FlatSlab[MapperPair]
	alias_insts    FlatSlab[AliasInstData]

	// Canonical intrinsic TypeIds (allocated at store init, identical across workers)
	any_type           mem.TypeId
	unknown_type       mem.TypeId
	string_type        mem.TypeId
	number_type        mem.TypeId
	boolean_type       mem.TypeId
	big_int_type       mem.TypeId
	es_symbol_type     mem.TypeId
	void_type          mem.TypeId
	undefined_type     mem.TypeId
	null_type          mem.TypeId
	never_type         mem.TypeId
	non_primitive_type mem.TypeId
	true_type          mem.TypeId
	false_type         mem.TypeId
	regular_true_type  mem.TypeId
	regular_false_type mem.TypeId
	error_type         mem.TypeId
	silent_never_type  mem.TypeId
	wildcard_type      mem.TypeId
	auto_type          mem.TypeId
	resolving_type     mem.TypeId
	empty_object_type  mem.TypeId

	// Interning caches (non-shared uses FlatMapU32/FlatMapU64; shared uses SharedHandleSet/SharedPairMap)
	str_lit_map                   mem.FlatMapU32
	shared_str_lit_map            &mem.SharedPairMap = unsafe { nil }
	fresh_str_lit_map             mem.FlatMapU32
	shared_fresh_str_lit_map      &mem.SharedPairMap = unsafe { nil }
	num_lit_map                   mem.SwissMapU64[mem.TypeId]
	shared_num_lit_map            &mem.SharedPairMap = unsafe { nil }
	fresh_num_lit_map             mem.SwissMapU64[mem.TypeId]
	shared_fresh_num_lit_map      &mem.SharedPairMap = unsafe { nil }
	bigint_lit_map                mem.SwissMapU64[mem.TypeId]
	shared_bigint_lit_map         &mem.SharedPairMap = unsafe { nil }
	index_map                     mem.SwissMapU64[mem.TypeId]
	shared_index_map              &mem.SharedPairMap = unsafe { nil }
	indexed_access_map            mem.SwissMapU64[mem.TypeId]
	shared_indexed_access         &FastSharedPairCache = unsafe { nil }
	indexed_access_ex_map         mem.SwissMapU64[mem.TypeId]
	shared_indexed_access_ex      &mem.SharedHandleSet = unsafe { nil }
	string_map_cache              mem.SwissMapU64[mem.TypeId]
	shared_string_map             &mem.SharedPairMap = unsafe { nil }
	substitution_map              mem.SwissMapU64[mem.TypeId]
	shared_substitution_map       &mem.SharedPairMap = unsafe { nil }
	instantiated_map              mem.SwissMapU64[mem.TypeId]
	shared_type_ref_set           &mem.SharedHandleSet = unsafe { nil }
	shared_single_tr_cache        &FastSharedPairCache = unsafe { nil }
	shared_pair_tr_cache          &FastSharedPairCache = unsafe { nil }
	fast_members_cache            &FastSharedPairCache = unsafe { nil }
	shared_members_set            &mem.SharedHandleSet = unsafe { nil }
	cycle_temp_cache              mem.SwissMapU64[u32]
	shared_inst_cache             &FastSharedPairCache = unsafe { nil }
	shared_sig_inst_cache         &FastSharedPairCache = unsafe { nil }
	union_set                     mem.SwissMapU64[mem.TypeId]
	shared_union_set              &mem.SharedHandleSet = unsafe { nil }
	fast_pair_union_cache         &FastSharedPairCache = unsafe { nil }
	shared_union2_cache           &FastSharedPairCache = unsafe { nil }
	intersection_set              mem.SwissMapU64[mem.TypeId]
	shared_intersection_set       &mem.SharedHandleSet = unsafe { nil }
	fast_pair_isect_cache         &FastSharedPairCache = unsafe { nil }
	shared_intersect2_cache       &FastSharedPairCache = unsafe { nil }
	tuple_set                     mem.SwissMapU64[mem.TypeId]
	shared_tuple_set              &mem.SharedHandleSet = unsafe { nil }
	members_ids                   FlatSlab[u64]
	rm_plain_layouts              FlatSlab[u64]
	plain_bit_words               FlatSlab[u64]
	lazy_members                  FlatSlab[LazyMembers]
	lazy_members_ids              FlatSlab[u64]
	lazy_prop_types               FlatSlab[u64]
	simple_mapper_map             mem.SwissMapU64[MapperId]
	fast_simple_mapper            &FastSharedPairCache = unsafe { nil }
	simple_mapper_l1              [32]&SimpleMapperL1Slot
	array_mapper_l1               &ArrayMapperL1Slot = unsafe { nil }
	merged_mapper_map             mem.SwissMapU64[MapperId]
	fast_merged_mapper            &FastSharedPairCache = unsafe { nil }
	array_mapper_map              mem.SwissMapU64[MapperId]
	shared_array_mapper           &mem.SharedHandleSet = unsafe { nil }
	fast_array_mapper             &FastSharedPairCache = unsafe { nil }
	alias_inst_map                mem.SwissMapU64[u32]
	shared_alias_inst_set         &mem.SharedHandleSet = unsafe { nil }
	shared_cond_shadow_set        &mem.SharedHandleSet = unsafe { nil }
	shared_shadow_meta_map        &FastSharedPairCache = unsafe { nil }
	cond_work                     &CondWorkTable       = unsafe { nil }
	shadow_state                  &ShadowRuntimeState  = unsafe { nil }
	disable_cond_shadow           bool
	disable_mapped_shadow         bool
	disable_cond_work             bool
	disable_selective_shared_inst bool
	disable_union2_cache          bool
	mapped_set                    mem.SwissMapU64[mem.TypeId]
	shared_mapped_set             &mem.SharedHandleSet = unsafe { nil }
	cond_set                      mem.SwissMapU64[mem.TypeId]
	shared_cond_set               &mem.SharedHandleSet = unsafe { nil }
	shared_evaluated_mapped       &FastSharedPairCache = unsafe { nil }
	shared_this_types             &FastSharedPairCache = unsafe { nil }
	fn_type_by_sig                mem.SwissMapU64[mem.TypeId]
	shared_fn_type_by_sig         &mem.SharedPairMap = unsafe { nil }
	sig_pred_map                  mem.SwissMapU64[u32]
	shared_sig_pred_map           &mem.SharedPairMap = unsafe { nil }
	sig_mat_map                   mem.SwissMapU64[mem.SignatureId]
	shared_sig_mat_map            &FastSharedPairCache = unsafe { nil }
	resolved_sym_cache            mem.FlatMapU64[u32]
	shared_resolved_sym_cache     &FastSharedPairCache = unsafe { nil }
	shared_dts_node_types         &FastSharedPairCache = unsafe { nil }
	shared_anon_obj_cache         &FastSharedPairCache = unsafe { nil }
	anon_obj_map                  mem.FlatMapU64[u32]
	union_prop_store              &UnionPropStore      = unsafe { nil }
	inter_prop_store              &FastSharedPairCache = unsafe { nil }
	fn_types_by_sig               FlatSlab[u32]
	sig_members_by_sig            FlatSlab[u64]
	tp_var_bits                   FlatSlab[u64]
	sig_tp_var_bits               FlatSlab[u64]
	tp_mask_slab                  FlatSlab[u64]
	sig_tp_mask_slab              FlatSlab[u64]
	bf_has_mod_bits               FlatSlab[u64]
	has_this_type_bits            FlatSlab[u64]
	has_this_count                u64
	has_noinfer_flag              u64

	// Cached empty ResolvedMembers + invariant builtin atoms/members/fns
	atom_length            mem.AtomId
	num_atoms              [128]mem.AtomId
	util_atom_bloom        u64
	util_atom_ids          [19]mem.AtomId
	empty_members_id       u32
	builtin_string_rm_id   u64
	builtin_number_rm_id   u64
	builtin_promise_rm_id  u64
	builtin_arr_join_fn    u64
	builtin_arr_map_fn     u64
	builtin_arr_foreach_fn u64

	// Instantiation counter & single-mmap slab / shared-cache arenas
	instantiation_count u64
	arena_base          voidptr = unsafe { nil }
	arena_reserve_bytes u64
	shared_caches_base  voidptr = unsafe { nil }
	shared_caches_bytes u64
	freed               bool
}

@[inline]
fn arena_slab_slice(base voidptr, mut off &u64, sz u64) voidptr {
	if isnil(base) {
		return unsafe { nil }
	}
	ptr := unsafe { voidptr(&u8(base) + *off) }
	unsafe {
		*off += sz
	}
	return ptr
}

pub struct AliasInstData {
pub:
	sym_id     GlobalSymbolId
	args_start u32
	args_len   u32
	result     mem.TypeId
	next       u32
}

pub struct CondShadowEntry {
pub:
	root_ty    mem.TypeId
	alias_sym  GlobalSymbolId
	flags_mode u16
	args_len   u16
	hash64     u64
	args_start u32
	result     mem.TypeId
	inst_cost  u32
	next       u32
}

pub struct ShadowRootMeta {
pub mut:
	root_ty      mem.TypeId
	eligible     u8
	outer_len    u8
	infer_len    u8
	pad0         u8
	bound_param  mem.TypeId
	outer_tps    [16]mem.TypeId
	bound_infers [8]mem.TypeId
}

pub const worker_shadow_l1_slots = 4096
pub const worker_shadow_meta_l1_slots = 1024
pub const worker_long_cmp_slots = 16384
pub const worker_long_cmp_shift = 50
pub const long_cmp_key_mask = u64(0x3fff_ffff_ffff_ffff)
pub const worker_alias_inst_l1_slots = 4096
pub const worker_resolved_idx_l1_slots = 4096
pub const worker_dist_memo_slots = 4096

pub struct ResolvedIdxL1Slot {
pub mut:
	obj mem.TypeId
	idx mem.TypeId
	acc u32
	res mem.TypeId
}

pub struct DistMemberMemoSlot {
pub mut:
	root       u32
	member     mem.TypeId
	result     mem.TypeId
	inst_delta u32
}

// 8-byte packed 2-way union comparison cache entry:
//   bits [63:62] = u64(res + 2) in {1, 2, 3} (0 marks empty slot)
//   bits [61:31] = lo_id (< 2^31), bits [30:0] = hi_id (< 2^31)
// Pairs (lidx, lidx+1) occupy 16 B inside a single 64 B cache line (offset 20480),
// keeping 16384 slots in 128.0 KiB (-16.0 KiB/worker vs SoA) with 1 load per way.
pub struct WorkerShadowCache {
pub mut:
	shadow_l1         [4096]u32
	meta_l1           [1024]u32
	long_cmp          [16384]u64
	alias_inst_l1_k   [4096]u64
	alias_inst_l1_ids [4096]u32
	resolved_idx_l1   [4096]ResolvedIdxL1Slot
	dist_memo         [4096]DistMemberMemoSlot
	non_rel_seq       u32
}

pub struct ShadowRuntimeState {
pub mut:
	bloom             [128]u64
	worker_caches     [64]&WorkerShadowCache
	cond_shadows      FlatSlab[CondShadowEntry]
	shadow_root_metas FlatSlab[ShadowRootMeta]
	cond_shadow_map   mem.SwissMapU64[u32]
	shadow_meta_map   mem.FlatMapU64[u32]
}

const simple_mapper_l1_slots = 1024
const array_mapper_l1_sets = 512
const array_mapper_l1_ways = 2
const array_mapper_l1_slots = array_mapper_l1_sets * array_mapper_l1_ways

struct SimpleMapperL1Slot {
mut:
	key u64
	mid u32
	pad u32
}

// 32-byte ST-only 2-way array mapper L1 entry: both ways of a set occupy one 64B cache line,
// and n == 2 hits verify (s0, t0, s1, t1) inline without chasing mappers/mapper_pairs slabs.
struct ArrayMapperL1Slot {
mut:
	key u64
	mid u32
	len u32
	s0  u32
	t0  u32
	s1  u32
	t1  u32
}

const cond_work_places = 16384
const cond_work_priv_slots = 16384
const cond_work_priv_mask = u64(cond_work_priv_slots - 1)
const cond_work_shards = 16
const cond_work_max_workers = 64
const cond_work_fact_mask = (u64(1) << 40) - 1
const cond_work_thread_mask = ((u64(1) << 16) - 1) << 40
const cond_work_waited_bit = u64(1) << 63
const cond_work_wait_step_ns = i64(250_000)
const cond_work_longest_wait_ms = i64(1000)

struct CondWorkShard {
mut:
	mu   C.pthread_mutex_t
	cond C.pthread_cond_t
}

@[nocopy]
pub struct CondWorkTable {
mut:
	places      &u64           = unsafe { nil }
	priv_exact  &u64           = unsafe { nil }
	shards      &CondWorkShard = unsafe { nil }
	worker_wait [64]u64
}

@[inline]
fn cond_work_swap_u64(ptr &u64, val u64) u64 {
	mut cur := mem.atomic_load_acq_u64(ptr)
	for !mem.atomic_cas_acq_rel_u64(ptr, cur, val) {
		cur = mem.atomic_load_acq_u64(ptr)
	}
	return cur
}

@[inline]
fn cond_work_fetch_or_u64(ptr &u64, bits u64) u64 {
	mut cur := mem.atomic_load_acq_u64(ptr)
	for {
		if (cur & bits) == bits {
			return cur
		}
		if mem.atomic_cas_acq_rel_u64(ptr, cur, cur | bits) {
			return cur
		}
		cur = mem.atomic_load_acq_u64(ptr)
	}
	return cur
}

pub fn new_cond_work_table() &CondWorkTable {
	mut places := mem.alloc_noscan_array[u64](cond_work_places)
	mut priv_exact := mem.alloc_noscan_array[u64](cond_work_priv_slots)
	mut shards := mem.alloc_noscan_array[CondWorkShard](cond_work_shards)
	unsafe {
		C.memset(places, 0, u64(cond_work_places) * sizeof(u64))
		C.memset(priv_exact, 0, u64(cond_work_priv_slots) * sizeof(u64))
		C.memset(shards, 0, u64(cond_work_shards) * sizeof(CondWorkShard))
		for i in 0 .. cond_work_shards {
			C.pthread_mutex_init(&shards[i].mu, nil)
			C.pthread_cond_init(&shards[i].cond, nil)
		}
	}
	return &CondWorkTable{
		places:     places
		priv_exact: priv_exact
		shards:     shards
	}
}

pub fn (mut t CondWorkTable) free() {
	if !isnil(t.shards) {
		unsafe {
			for i in 0 .. cond_work_shards {
				C.pthread_cond_destroy(&t.shards[i].cond)
				C.pthread_mutex_destroy(&t.shards[i].mu)
			}
			mem.free_noscan(t.shards)
			t.shards = nil
		}
	}
	if !isnil(t.places) {
		unsafe {
			mem.free_noscan(t.places)
			t.places = nil
		}
	}
	if !isnil(t.priv_exact) {
		unsafe {
			mem.free_noscan(t.priv_exact)
			t.priv_exact = nil
		}
	}
}

@[inline]
fn cond_work_slot_idx(fact u64) u64 {
	return ((fact * u64(0x9e3779b97f4a7c15)) >> 40) & u64(cond_work_places - 1)
}

@[inline]
fn cond_work_priv_idx(fact u64) u64 {
	return ((fact * u64(0x9e3779b97f4a7c15)) >> 40) & cond_work_priv_mask
}

@[inline]
fn (t &CondWorkTable) place_ptr_slot(slot_idx u64) &u64 {
	return unsafe { t.places + slot_idx }
}

@[inline]
fn (t &CondWorkTable) is_private(fact u64) bool {
	return mem.atomic_load_acq_u64(unsafe { t.priv_exact + cond_work_priv_idx(fact) }) == fact
}

@[direct_array_access]
fn (t &CondWorkTable) is_circle(fact u64, me u64) bool {
	mut cur_fact := fact
	for _ in 0 .. cond_work_max_workers {
		now := mem.atomic_load_acq_u64(t.place_ptr_slot(cond_work_slot_idx(cur_fact)))
		if (now & cond_work_fact_mask) != cur_fact {
			return false
		}
		holder := now & cond_work_thread_mask
		if holder == me {
			return true
		}
		hw := int(holder >> 40) - 1
		if hw < 0 || hw >= cond_work_max_workers {
			return false
		}
		next_fact := mem.atomic_load_acq_u64(unsafe { &t.worker_wait[0] + hw })
		if next_fact == 0 {
			return false
		}
		cur_fact = next_fact
	}
	return true
}

@[noinline]
fn (mut t CondWorkTable) wait(fact u64, me u64, slot_idx u64, cancel &mem.CancelToken) bool {
	w := int(me >> 40) - 1
	if w < 0 || w >= cond_work_max_workers {
		return false
	}
	place_ptr := t.place_ptr_slot(slot_idx)
	for _ in 0 .. 32 {
		now := mem.atomic_load_acq_u64(place_ptr)
		if (now & cond_work_fact_mask) != fact {
			return !t.is_private(fact)
				&& mem.atomic_cas_acq_rel_u64(place_ptr, 0, fact | me)
		}
		if !isnil(cancel) && cancel.is_cancelled() {
			return false
		}
	}
	shard := unsafe { &t.shards[slot_idx & u64(cond_work_shards - 1)] }
	ww_ptr := unsafe { &t.worker_wait[0] + w }
	start_ms := time.ticks()
	C.pthread_mutex_lock(&shard.mu)
	mem.atomic_store_rel_u64(ww_ptr, fact)
	for {
		now := mem.atomic_load_acq_u64(place_ptr)
		if (now & cond_work_fact_mask) != fact || (!isnil(cancel) && cancel.is_cancelled())
			|| (time.ticks() - start_ms) >= cond_work_longest_wait_ms
			|| t.is_circle(fact, me) {
			break
		}
		if !mem.atomic_cas_acq_rel_u64(place_ptr, now, now | cond_work_waited_bit) {
			continue
		}
		mut ts := C.timespec{}
		C.clock_gettime(C.CLOCK_REALTIME, &ts)
		add_ns := ts.tv_nsec + cond_work_wait_step_ns
		if add_ns >= 1_000_000_000 {
			ts.tv_sec += add_ns / 1_000_000_000
			ts.tv_nsec = add_ns % 1_000_000_000
		} else {
			ts.tv_nsec = add_ns
		}
		C.pthread_cond_timedwait(&shard.cond, &shard.mu, &ts)
	}
	mem.atomic_store_rel_u64(ww_ptr, 0)
	C.pthread_mutex_unlock(&shard.mu)
	return !t.is_private(fact) && mem.atomic_cas_acq_rel_u64(place_ptr, 0, fact | me)
}

pub fn (mut t CondWorkTable) begin(fact u64, worker_id int, cancel &mem.CancelToken) bool {
	if worker_id < 0 || worker_id >= cond_work_max_workers || fact == 0
		|| (fact & ~cond_work_fact_mask) != 0 || t.is_private(fact) {
		return false
	}
	me := u64(worker_id + 1) << 40
	slot_idx := cond_work_slot_idx(fact)
	place_ptr := t.place_ptr_slot(slot_idx)
	if mem.atomic_cas_acq_rel_u64(place_ptr, 0, fact | me) {
		return true
	}
	now := mem.atomic_load_acq_u64(place_ptr)
	if (now & cond_work_fact_mask) == fact && (now & cond_work_thread_mask) != me {
		return t.wait(fact, me, slot_idx, cancel)
	}
	return false
}

@[noinline]
fn (mut t CondWorkTable) tell_shard(shard_idx u64) {
	shard := unsafe { &t.shards[shard_idx & u64(cond_work_shards - 1)] }
	C.pthread_mutex_lock(&shard.mu)
	C.pthread_cond_broadcast(&shard.cond)
	C.pthread_mutex_unlock(&shard.mu)
}

pub fn (mut t CondWorkTable) end(fact u64, is_private bool) {
	if fact == 0 {
		return
	}
	if is_private {
		mem.atomic_store_rel_u64(unsafe { t.priv_exact + cond_work_priv_idx(fact) }, fact)
	}
	slot_idx := cond_work_slot_idx(fact)
	prev := cond_work_swap_u64(t.place_ptr_slot(slot_idx), 0)
	if (prev & cond_work_waited_bit) != 0 {
		t.tell_shard(slot_idx)
	}
}

pub fn new_type_store(shared bool, atoms &mem.AtomTable) &TypeStore {
	return new_type_store_sized(shared, atoms, 0)
}

@[inline]
fn slab_advise_nohuge(ptr voidptr, bytes u64, enabled bool) {
	$if linux && !freestanding && !syscalls {
		if enabled && !isnil(ptr) && bytes > 0 {
			unsafe {
				_ = C.madvise(ptr, uint(bytes), C.MADV_NOHUGEPAGE)
			}
		}
	}
}

@[noinline]
fn init_type_store_slabs_primary(mut st TypeStore, shared bool, arena_base voidptr, mut arena_off &u64, res_types u64, res_big u64, res_med u64, res_sm u64, init_active u64, step_active u64, step_big u64, step_sm u64, types_batch u32, thp_active u64, no_mprotect bool, use_thp bool, use_thp_sec bool, use_populate bool) {
	nh_sparse := no_mprotect && use_thp
	nh_sec := nh_sparse && !use_thp_sec
	st.types = new_flat_slab_arena_thp_batched[TypeData](shared, arena_slab_slice(arena_base,
		mut arena_off, res_types), types_batch, true, res_types, init_active, step_active,
		thp_active, no_mprotect, use_thp, use_populate)
	st.type_extras = new_flat_slab_arena_init[TypeExtra](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
	slab_advise_nohuge(st.type_extras.base, res_sm, nh_sparse)
	st.signatures = new_flat_slab_arena_thp_batched[SignatureData](shared, arena_slab_slice(arena_base,
		mut arena_off, res_big), 16, true, res_big, init_active, step_active, thp_active,
		no_mprotect, use_thp, use_populate)
	st.type_lists = new_flat_slab_arena_thp_init[u32](shared, arena_slab_slice(arena_base,
		mut arena_off, res_big), res_big, init_active, step_active, thp_active, no_mprotect,
		use_thp, use_populate)
	st.sig_lists = new_flat_slab_arena_batched[u32](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), 16, false, res_med, init_active, step_active, no_mprotect)
	slab_advise_nohuge(st.sig_lists.base, res_med, nh_sparse)
	st.tuple_elems = new_flat_slab_arena_init[TupleElementInfo](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_big, no_mprotect)
	slab_advise_nohuge(st.tuple_elems.base, res_med, nh_sparse)
	st.sig_params = new_flat_slab_arena_init[SignatureParam](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_big, no_mprotect)
	slab_advise_nohuge(st.sig_params.base, res_med, nh_sec)
	props_batch := if types_batch >= 256 {
		u32(256)
	} else if types_batch >= 64 {
		u32(128)
	} else {
		u32(64)
	}
	st.props = new_flat_slab_arena_thp_batched[PropertyInfo](shared, arena_slab_slice(arena_base,
		mut arena_off, res_big), props_batch, false, res_big, init_active, step_active,
		thp_active, no_mprotect, use_thp, use_populate)
	st.prop_extras = new_flat_slab_arena_init[PropWriteExtra](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
	slab_advise_nohuge(st.prop_extras.base, res_sm, nh_sparse)
	st.prop_map_bufs = new_flat_slab_arena_init[PropMapBuf](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
	slab_advise_nohuge(st.prop_map_bufs.base, res_sm, nh_sparse)
	st.prop_map_bytes = new_flat_slab_arena_init[u8](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
	slab_advise_nohuge(st.prop_map_bytes.base, res_sm, nh_sparse)
	st.sig_predicates = new_flat_slab_arena_init[TypePredicate](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_big, no_mprotect)
	slab_advise_nohuge(st.sig_predicates.base, res_sm, nh_sparse)
	st.indices = new_flat_slab_arena_init[IndexInfo](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_big, no_mprotect)
	slab_advise_nohuge(st.indices.base, res_med, nh_sparse)
}

@[noinline]
fn init_type_store_slabs_secondary(mut st TypeStore, shared bool, arena_base voidptr, mut arena_off &u64, res_types u64, res_med u64, res_sm u64, init_active u64, step_active u64, step_big u64, step_med u64, step_sm u64, thp_active u64, no_mprotect bool, use_thp bool, use_thp_sec bool, use_populate bool) {
	nh_sparse := no_mprotect && use_thp
	nh_sec := nh_sparse && !use_thp_sec
	st.members = new_flat_slab_arena_thp_batched[ResolvedMembers](shared, arena_slab_slice(arena_base,
		mut arena_off, res_types), 16, true, res_types, init_active, step_active, thp_active,
		no_mprotect, use_thp, use_populate)
	st.members_ids = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.members_ids.base, res_med, nh_sec)
	st.rm_plain_layouts = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.rm_plain_layouts.base, res_med, nh_sec)
	st.plain_bit_words = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
	slab_advise_nohuge(st.plain_bit_words.base, res_sm, nh_sparse)
	st.lazy_members = new_flat_slab_arena_init[LazyMembers](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_big, no_mprotect)
	slab_advise_nohuge(st.lazy_members.base, res_med, nh_sec)
	st.lazy_members_ids = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.lazy_members_ids.base, res_med, nh_sec)
	st.lazy_prop_types = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.lazy_prop_types.base, res_med, nh_sec)
	st.mappers = new_flat_slab_arena_batched[MapperData](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), 16, true, res_med, init_active, step_active, no_mprotect)
	slab_advise_nohuge(st.mappers.base, res_med, nh_sec)
	st.mapper_pairs = new_flat_slab_arena_init[MapperPair](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, init_active, step_active, no_mprotect)
	slab_advise_nohuge(st.mapper_pairs.base, res_med, nh_sec)
	st.alias_insts = new_flat_slab_arena_init[AliasInstData](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_big, no_mprotect)
	slab_advise_nohuge(st.alias_insts.base, res_sm, nh_sparse)
	if shared {
		mut ss := st.ensure_shadow_state()
		ss.cond_shadows = new_flat_slab_arena_init[CondShadowEntry](shared, arena_slab_slice(arena_base,
			mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_big, no_mprotect)
		slab_advise_nohuge(ss.cond_shadows.base, res_sm, nh_sparse)
		ss.shadow_root_metas = new_flat_slab_arena_init[ShadowRootMeta](shared, arena_slab_slice(arena_base,
			mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
		slab_advise_nohuge(ss.shadow_root_metas.base, res_sm, nh_sparse)
	}
	st.fn_types_by_sig = new_flat_slab_arena_init[u32](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.fn_types_by_sig.base, res_med, nh_sec)
	st.sig_members_by_sig = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
	slab_advise_nohuge(st.sig_members_by_sig.base, res_sm, nh_sparse)
	st.tp_var_bits = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.tp_var_bits.base, res_med, nh_sparse)
	st.sig_tp_var_bits = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.sig_tp_var_bits.base, res_med, nh_sparse)
	st.tp_mask_slab = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.tp_mask_slab.base, res_med, nh_sparse)
	st.sig_tp_mask_slab = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_med), res_med, flat_slab_page_bytes, step_med, no_mprotect)
	slab_advise_nohuge(st.sig_tp_mask_slab.base, res_med, nh_sparse)
	st.bf_has_mod_bits = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
	slab_advise_nohuge(st.bf_has_mod_bits.base, res_sm, nh_sparse)
	st.has_this_type_bits = new_flat_slab_arena_init[u64](shared, arena_slab_slice(arena_base,
		mut arena_off, res_sm), res_sm, flat_slab_page_bytes, step_sm, no_mprotect)
	slab_advise_nohuge(st.has_this_type_bits.base, res_sm, nh_sparse)
}

@[noinline]
fn init_type_store_shared_caches(mut st TypeStore, size_hint int, is_small bool, is_med_lo bool, is_med bool) {
	// Right-sized for 5-way 64B cache lines (+25% ways per bucket) with SharedPairMap overflow.
	// Preserves existing per-tier test contracts while removing the xl 107.14 MiB spike.
	n_tr1 := if is_small || is_med_lo || is_med {
		65536
	} else if size_hint <= 850_000 {
		131072
	} else {
		262144
	}
	n_tr2 := if is_small || is_med_lo || is_med {
		65536
	} else if size_hint <= 1_200_000 {
		65536
	} else {
		131072
	}
	n_fmc := if is_small {
		16384
	} else if is_med_lo || is_med {
		131072
	} else if size_hint <= 850_000 {
		262144
	} else {
		524288
	}
	n_inst := if is_small {
		16384
	} else if is_med_lo || is_med || size_hint <= 850_000 {
		32768
	} else {
		65536
	}
	n_sig_inst := if is_small {
		8192
	} else if is_med_lo || is_med || size_hint <= 850_000 {
		32768
	} else {
		65536
	}
	n_fpu := if is_small {
		8192
	} else if is_med_lo || is_med {
		65536
	} else if size_hint <= 850_000 {
		131072
	} else {
		262144
	}
	n_fpi := if is_small {
		32768
	} else {
		65536
	}
	n_fsmp := if is_small || is_med_lo {
		65536
	} else if is_med {
		131072
	} else {
		524288
	}
	n_fmrg := if is_small {
		16384
	} else if is_med_lo {
		32768
	} else if is_med || size_hint <= 850_000 {
		65536
	} else {
		262144
	}
	n_farr := if is_small {
		32768
	} else if is_med_lo {
		65536
	} else if is_med {
		131072
	} else if size_hint <= 850_000 {
		262144
	} else if size_hint <= 1_200_000 {
		1048576
	} else {
		262144
	}
	n_rsym := if is_small || is_med_lo {
		131072
	} else {
		262144
	}
	n_dts := if size_hint == 0 || size_hint > 32768 {
		if is_small || is_med_lo {
			131072
		} else {
			262144
		}
	} else {
		0
	}
	n_anon := if is_small || is_med_lo {
		16384
	} else if is_med {
		65536
	} else if size_hint <= 850_000 {
		131072
	} else {
		262144
	}
	n_ix := if is_small {
		1024
	} else if is_med_lo {
		4096
	} else if is_med {
		65536
	} else if size_hint <= 1_200_000 {
		262144
	} else {
		131072
	}
	n_evmap := if is_small {
		1024
	} else if is_med_lo {
		4096
	} else if is_med {
		32768
	} else if size_hint <= 850_000 {
		131072
	} else if size_hint <= 1_200_000 {
		262144
	} else {
		131072
	}
	n_this := if is_small || is_med_lo {
		256
	} else if is_med {
		512
	} else if size_hint <= 850_000 {
		1024
	} else {
		8192
	}
	n_sig_mat := if is_small || is_med_lo || is_med { 4096 } else { 32768 }
	// shared_union2_cache / shared_intersect2_cache have zero production callers; keep minimal capacity for unit tests.
	n_u2 := 256
	n_i2 := n_u2
	n_smeta := if is_small {
		1024
	} else if is_med_lo {
		2048
	} else if is_med {
		4096
	} else {
		8192
	}
	st.shared_str_lit_map = mem.new_shared_pair_map_with_cap(16)
	st.shared_num_lit_map = mem.new_shared_pair_map_with_cap(16)
	st.shared_type_ref_set = mem.new_shared_handle_set(if is_small || is_med_lo {
		256
	} else if is_med {
		512
	} else {
		2048
	})
	total_cache_bytes := (u64(n_tr1) + u64(n_tr2) + u64(n_fmc) + u64(n_inst) +
		u64(n_sig_inst) + u64(n_fpu) + u64(n_u2) + u64(n_fpi) + u64(n_i2) + u64(n_fsmp) +
		u64(n_fmrg) + u64(n_farr) + u64(n_rsym) + u64(n_dts) + u64(n_anon) + u64(n_ix) +
		u64(n_evmap) + u64(n_this) + u64(n_sig_mat) + u64(n_smeta)) * 16
	mut cache_base := voidptr(nil)
	$if (linux || macos) && !freestanding && !syscalls {
		if total_cache_bytes > 0 {
			raw := unsafe {
				C.mmap(nil, uint(total_cache_bytes), C.PROT_READ | C.PROT_WRITE,
					C.MAP_PRIVATE | C.MAP_ANONYMOUS, -1, 0)
			}
			if !isnil(raw) && raw != voidptr(C.MAP_FAILED) {
				cache_base = raw
				st.shared_caches_base = raw
				st.shared_caches_bytes = total_cache_bytes
				_ = thp_advise_shared_caches(raw, total_cache_bytes)
			}
		}
	}
	mut cache_off := u64(0)
	st.shared_single_tr_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_tr1) * 16), n_tr1, false)
	st.shared_pair_tr_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_tr2) * 16), n_tr2, false)
	st.shared_members_set = mem.new_shared_handle_set(if is_small {
		256
	} else if is_med_lo {
		512
	} else {
		2048
	})
	st.fast_members_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_fmc) * 16), n_fmc, true)
	st.shared_inst_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_inst) * 16), n_inst, true)
	st.shared_sig_inst_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_sig_inst) * 16), n_sig_inst, true)
	st.shared_union_set = mem.new_shared_handle_set(if is_small || is_med_lo {
		256
	} else if is_med {
		1024
	} else {
		2048
	})
	st.fast_pair_union_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_fpu) * 16), n_fpu, true)
	st.shared_union2_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_u2) * 16), n_u2, true)
	st.shared_intersection_set = mem.new_shared_handle_set_with_cap(if is_small || is_med_lo {
		128
	} else if is_med {
		256
	} else {
		1024
	})
	st.fast_pair_isect_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_fpi) * 16), n_fpi, false)
	st.shared_intersect2_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_i2) * 16), n_i2, true)
	st.shared_tuple_set = mem.new_shared_handle_set_with_cap(64)
	st.fast_simple_mapper = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_fsmp) * 16), n_fsmp, true)
	st.fast_merged_mapper = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_fmrg) * 16), n_fmrg, true)
	st.shared_indexed_access = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_ix) * 16), n_ix, true)
	st.fast_array_mapper = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_farr) * 16), n_farr, true)
	st.shared_alias_inst_set = mem.new_shared_handle_set_with_cap(if is_small || is_med_lo || is_med {
		128
	} else {
		2048
	})
	st.shared_mapped_set = mem.new_shared_handle_set_with_cap(512)
	st.shared_cond_set = mem.new_shared_handle_set_with_cap(if is_small || is_med_lo {
		256
	} else if is_med {
		1024
	} else {
		4096
	})
	st.shared_evaluated_mapped = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_evmap) * 16), n_evmap, true)
	st.shared_this_types = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_this) * 16), n_this, true)
	st.shared_sig_mat_map = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_sig_mat) * 16), n_sig_mat, true)
	st.shared_resolved_sym_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_rsym) * 16), n_rsym, true)
	if n_dts > 0 {
		st.shared_dts_node_types = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
			mut &cache_off, u64(n_dts) * 16), n_dts, false)
	}
	st.shared_anon_obj_cache = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_anon) * 16), n_anon, true)
	st.shared_shadow_meta_map = new_fast_shared_pair_cache_in_slice(arena_slab_slice(cache_base,
		mut &cache_off, u64(n_smeta) * 16), n_smeta, true)
	st.shared_cond_shadow_set = mem.new_shared_handle_set_with_cap(if is_small || is_med_lo {
		256
	} else if is_med {
		512
	} else {
		4096
	})
	if !is_small && !is_med_lo {
		st.cond_work = new_cond_work_table()
	}
	if !isnil(cache_base) && cache_off != total_cache_bytes {
		panic('TypeStore shared cache arena mismatch: ${cache_off} != ${total_cache_bytes}')
	}
}

@[noinline]
fn init_type_store_local_caches(mut st TypeStore) {
	st.resolved_sym_cache = mem.new_flat_map_u64[u32](1024)
	st.anon_obj_map = mem.new_flat_map_u64[u32](1024)
	st.str_lit_map = mem.new_flat_map_u32(64)
	st.fresh_str_lit_map = mem.new_flat_map_u32(64)
	st.num_lit_map = mem.new_swiss_map_u64[mem.TypeId](64)
	st.fresh_num_lit_map = mem.new_swiss_map_u64[mem.TypeId](32)
	st.bigint_lit_map = mem.new_swiss_map_u64[mem.TypeId](16)
	st.index_map = mem.new_swiss_map_u64[mem.TypeId](64)
	st.indexed_access_map = mem.new_swiss_map_u64[mem.TypeId](64)
	st.indexed_access_ex_map = mem.new_swiss_map_u64[mem.TypeId](32)
	st.string_map_cache = mem.new_swiss_map_u64[mem.TypeId](16)
	st.substitution_map = mem.new_swiss_map_u64[mem.TypeId](32)
	st.instantiated_map = mem.new_swiss_map_u64[mem.TypeId](1024)
	st.union_set = mem.new_swiss_map_u64[mem.TypeId](1024)
	st.intersection_set = mem.new_swiss_map_u64[mem.TypeId](256)
	st.tuple_set = mem.new_swiss_map_u64[mem.TypeId](128)
	st.simple_mapper_map = mem.new_swiss_map_u64[MapperId](128)
	st.merged_mapper_map = mem.new_swiss_map_u64[MapperId](128)
	st.array_mapper_map = mem.new_swiss_map_u64[MapperId](64)
	st.alias_inst_map = mem.new_swiss_map_u64[u32](128)
	st.mapped_set = mem.new_swiss_map_u64[mem.TypeId](128)
	st.cond_set = mem.new_swiss_map_u64[mem.TypeId](128)
	st.fn_type_by_sig = mem.new_swiss_map_u64[mem.TypeId](512)
	st.sig_pred_map = mem.new_swiss_map_u64[u32](32)
	st.sig_mat_map = mem.new_swiss_map_u64[mem.SignatureId](32)
	st.cycle_temp_cache = mem.new_swiss_map_u64[u32](128)
}

pub fn new_type_store_sized(shared bool, atoms &mem.AtomTable, size_hint int) &TypeStore {
	eff_atoms := if isnil(atoms) { mem.new_atom_table() } else { unsafe { atoms } }
	is_small := size_hint > 0 && size_hint <= 110_000
	is_med_lo := !is_small && size_hint > 0 && size_hint <= 185_000
	is_med := !is_small && !is_med_lo && size_hint > 0 && size_hint <= 600_000
	mb := u64(1024 * 1024)
	res_types := if is_small {
		256 * mb
	} else if shared {
		1024 * mb
	} else {
		256 * mb
	}
	res_big := if is_small {
		256 * mb
	} else if shared {
		512 * mb
	} else {
		128 * mb
	}
	res_med := if is_small {
		128 * mb
	} else if shared {
		256 * mb
	} else {
		64 * mb
	}
	res_sm := if is_small {
		64 * mb
	} else if shared {
		256 * mb
	} else {
		64 * mb
	}
	is_shared := shared
	init_active := if !is_small && is_shared { u64(65536) } else { u64(4096) }
	step_active := if !is_small && !is_med_lo && is_shared {
		u64(524288)
	} else if !is_small && is_shared {
		u64(262144)
	} else {
		u64(65536)
	}
	step_big := u64(65536)
	step_med := if !is_small && is_shared { u64(65536) } else { u64(16384) }
	step_sm := u64(16384)
	types_batch := if !is_small && size_hint > 220_000 {
		u32(256)
	} else if !is_small {
		u32(64)
	} else {
		u32(16)
	}
	use_thp_large := size_hint > 600_000
	use_thp_sec := size_hint > 900_000
	thp_active := if use_thp_large { mem.thp_page_bytes } else { u64(0) }
	use_populate := false
	mut arena_base := voidptr(nil)
	mut total_arena_bytes := u64(0)
	mut no_mprotect := false
	$if (linux || macos) && !freestanding && !syscalls {
		sm_count := if shared { u64(12) } else { u64(10) }
		total_req_bytes := u64(2) * res_types + u64(3) * res_big + u64(16) * res_med +
			sm_count * res_sm
		arena_base, total_arena_bytes, no_mprotect = checker_mmap_reserve_rw_aligned2m(total_req_bytes)
		if isnil(arena_base) {
			panic('TypeStore arena mmap reserve failed (${total_req_bytes} bytes)')
		}
		$if linux {
			if no_mprotect && total_arena_bytes > 0 && !use_thp_large {
				// Default small-repo arenas to 4 KiB pages so sparse slabs never inflate RSS.
				// Large arenas (>600K) advise MADV_NOHUGEPAGE strictly on sparse slabs below,
				// leaving dense slabs eligible for opportunistic kernel THP even when buddyinfo
				// dips below 64 MiB (avoiding 4 KiB fallback while keeping MADV_HUGEPAGE guarded).
				unsafe {
					C.madvise(arena_base, uint(total_arena_bytes), C.MADV_NOHUGEPAGE)
				}
			}
		}
	}
	mut arena_off := u64(0)
	mut st := &TypeStore{
		shared:              shared
		atoms:               eff_atoms
		arena_base:          arena_base
		arena_reserve_bytes: total_arena_bytes
	}
	init_type_store_slabs_primary(mut st, shared, arena_base, mut &arena_off, res_types,
		res_big, res_med, res_sm, init_active, step_active, step_big, step_sm, types_batch,
		thp_active, no_mprotect, use_thp_large, use_thp_sec, use_populate)
	init_type_store_slabs_secondary(mut st, shared, arena_base, mut &arena_off, res_types,
		res_med, res_sm, init_active, step_active, step_big, step_med, step_sm, thp_active,
		no_mprotect, use_thp_large, use_thp_sec, use_populate)
	if !isnil(arena_base) && arena_off != total_arena_bytes {
		panic('TypeStore arena size mismatch: ${arena_off} != ${total_arena_bytes}')
	}
	if st.prop_map_bytes.committed_items >= 16 {
		st.prop_map_bytes.len = 16
	}
	if shared {
		init_type_store_shared_caches(mut st, size_hint, is_small, is_med_lo, is_med)
	} else {
		init_type_store_local_caches(mut st)
	}
	st.init_intrinsic_types()
	return st
}

fn (mut st TypeStore) alloc_intrinsic(flags TypeFlags, ik IntrinsicKind, obj_flags ObjectFlags) mem.TypeId {
	return mem.TypeId(st.types.alloc_one(TypeData{
		flags:        flags
		object_flags: obj_flags
		kind:         .intrinsic
		intrinsic:    ik
	}))
}

fn (mut st TypeStore) init_intrinsic_types() {
	st.any_type = st.alloc_intrinsic(tf_any, .any, of_none)
	st.unknown_type = st.alloc_intrinsic(tf_unknown, .unknown, of_none)
	st.string_type = st.alloc_intrinsic(tf_string, .string, of_none)
	st.number_type = st.alloc_intrinsic(tf_number, .number, of_none)
	st.boolean_type = st.alloc_intrinsic(tf_boolean, .boolean, of_none)
	st.big_int_type = st.alloc_intrinsic(tf_big_int, .big_int, of_none)
	st.es_symbol_type = st.alloc_intrinsic(tf_es_symbol, .es_symbol, of_none)
	st.void_type = st.alloc_intrinsic(tf_void, .void, of_none)
	st.undefined_type = st.alloc_intrinsic(tf_undefined, .undefined, of_none)
	st.null_type = st.alloc_intrinsic(tf_null, .null, of_none)
	st.never_type = st.alloc_intrinsic(tf_never, .never, of_none)
	st.non_primitive_type = st.alloc_intrinsic(tf_non_primitive, .non_primitive, of_none)

	st.regular_true_type = mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_boolean_literal
		kind:         .literal
		literal_kind: .boolean
		intrinsic:    .true_lit
		scalar0:      1
	}))
	st.regular_false_type = mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_boolean_literal
		kind:         .literal
		literal_kind: .boolean
		intrinsic:    .false_lit
		scalar0:      0
	}))
	st.true_type = mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_boolean_literal
		object_flags: of_fresh_literal
		kind:         .literal
		literal_kind: .boolean
		intrinsic:    .true_lit
		scalar0:      1
		type0:        st.regular_true_type
	}))
	st.false_type = mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_boolean_literal
		object_flags: of_fresh_literal
		kind:         .literal
		literal_kind: .boolean
		intrinsic:    .false_lit
		scalar0:      0
		type0:        st.regular_false_type
	}))

	st.error_type = st.alloc_intrinsic(tf_any, .error, of_none)
	st.silent_never_type = st.alloc_intrinsic(tf_never, .silent_never, of_none)
	st.wildcard_type = st.alloc_intrinsic(tf_any, .wildcard, of_none)
	st.auto_type = st.alloc_intrinsic(tf_any, .auto, of_none)
	st.resolving_type = st.alloc_intrinsic(tf_any, .resolving, of_none)
	mut a := unsafe { st.atoms }
	st.atom_length = a.intern('length')
	for ni in 0 .. 128 {
		st.num_atoms[ni] = a.intern(ni.str())
	}
	util_names := ['Partial', 'Required', 'Readonly', 'Record', 'Pick', 'Omit', 'Exclude', 'Extract',
		'NonNullable', 'ReturnType', 'InstanceType', 'Parameters', 'ConstructorParameters', 'Awaited',
		'NoInfer', 'Uppercase', 'Lowercase', 'Capitalize', 'Uncapitalize']!
	mut util_bloom := u64(0)
	for ui, uname in util_names {
		ua := a.intern(uname)
		st.util_atom_ids[ui] = ua
		util_bloom |= u64(1) << (u32(ua) & 63)
	}
	st.util_atom_bloom = util_bloom
	_ = st.type_extras.alloc_one(TypeExtra{})
	st.empty_members_id = st.members.alloc_one(ResolvedMembers{})
	st.empty_object_type = st.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: of_anonymous | of_members_resolved
		kind:         .object
		extra_u8:     u8(5 << 4)
	})
	st.alias_members(st.empty_object_type, st.empty_members_id)
}

// ── Direct Accessors ──────────────────────────────────────────────────────────

@[inline]
pub fn (st &TypeStore) get(id mem.TypeId) &TypeData {
	return st.types.get(u32(id))
}

@[inline]
pub fn (st &TypeStore) type_extra_of(d &TypeData) &TypeExtra {
	eid := if d.has_extra() { d.symbol } else { u32(0) }
	return st.type_extras.get(eid)
}

@[inline]
pub fn (st &TypeStore) type_alias_sym_of(d &TypeData) GlobalSymbolId {
	if d.has_extra() {
		return GlobalSymbolId(st.type_extras.get(d.symbol).alias_sym)
	}
	if d.kind == .object {
		return GlobalSymbolId(d.type1)
	}
	return nil_global_symbol_id
}

pub fn (mut st TypeStore) alloc_conditional_type(check_t mem.TypeId, extends_t mem.TypeId, true_t mem.TypeId, false_t mem.TypeId, store_root u32, store_mapper u32) mem.TypeId {
	eid := st.type_extras.alloc_one(TypeExtra{
		type2: true_t
		type3: false_t
	})
	return mem.TypeId(st.types.alloc_one(TypeData{
		flags:    tf_conditional
		kind:     .conditional
		extra_u8: type_extra_flag
		symbol:   eid
		type0:    check_t
		type1:    extends_t
		scalar0:  store_root
		scalar1:  store_mapper
	}))
}

// cond_branch_raw returns the currently stored raw branch TypeId (true_type or false_type)
// on a conditional type via an acquire load, or nil_type_id if unset or non-conditional.
@[inline]
pub fn (st &TypeStore) cond_branch_raw(d &TypeData, is_true bool) mem.TypeId {
	eid := d.extra_id()
	if d.kind != .conditional || eid == 0 {
		return mem.nil_type_id
	}
	ex := st.type_extras.get(eid)
	field_ptr := if is_true { unsafe { &u32(&ex.type2) } } else { unsafe { &u32(&ex.type3) } }
	return mem.TypeId(mem.atomic_load_acq_u32(field_ptr))
}

// cond_branch_uninst_template returns (raw, nil_mapper_id) when the branch is already populated.
// Otherwise it inspects root_ty := TypeId(d.scalar0) (verifying root_ty != 0, root_ty != self,
// d.scalar1 != 0, root is .conditional, and root's branch is populated) and returns
// (root_branch, MapperId(d.scalar1)) without allocating.
pub fn (st &TypeStore) cond_branch_uninst_template(d &TypeData, is_true bool) (mem.TypeId, MapperId) {
	raw := st.cond_branch_raw(d, is_true)
	if raw != mem.nil_type_id {
		return raw, nil_mapper_id
	}
	root_ty := mem.TypeId(d.scalar0)
	if root_ty == mem.nil_type_id || d.scalar1 == 0 {
		return mem.nil_type_id, nil_mapper_id
	}
	root_d := st.get(root_ty)
	if unsafe { voidptr(root_d) == voidptr(d) } || root_d.kind != .conditional {
		return mem.nil_type_id, nil_mapper_id
	}
	root_raw := st.cond_branch_raw(root_d, is_true)
	if root_raw == mem.nil_type_id {
		return mem.nil_type_id, nil_mapper_id
	}
	return root_raw, MapperId(d.scalar1)
}

// cond_branch_cas publishes a lazily materialized branch via monotonic 0 -> val CAS
// and returns either val (if this caller won) or the existing winning TypeId.
@[inline]
pub fn (st &TypeStore) cond_branch_cas(tid mem.TypeId, is_true bool, val mem.TypeId) mem.TypeId {
	d := st.get(tid)
	eid := d.extra_id()
	if d.kind != .conditional || eid == 0 {
		return mem.nil_type_id
	}
	ex := unsafe { &TypeExtra(st.type_extras.get(eid)) }
	field_ptr := if is_true { unsafe { &u32(&ex.type2) } } else { unsafe { &u32(&ex.type3) } }
	if val == mem.nil_type_id {
		return mem.TypeId(mem.atomic_load_acq_u32(field_ptr))
	}
	if mem.atomic_cas_acq_rel_u32(field_ptr, 0, u32(val)) {
		return val
	}
	return mem.TypeId(mem.atomic_load_acq_u32(field_ptr))
}

@[inline]
pub fn (st &TypeStore) prefetch_type(id mem.TypeId) {
	if !isnil(st.types.base) && u64(id) < mem.atomic_load_rlx_u64(&st.types.committed_items) {
		mem.prefetch_read(unsafe { voidptr(&st.types.base[u32(id)]) })
	}
}

@[inline]
pub fn (st &TypeStore) may_be_builtin_utility(atom mem.AtomId) bool {
	if (st.util_atom_bloom & (u64(1) << (u32(atom) & 63))) == 0 {
		return false
	}
	for ua in st.util_atom_ids {
		if ua == atom {
			return true
		}
	}
	return false
}

@[inline]
pub fn (st &TypeStore) flags(id mem.TypeId) TypeFlags {
	if _unlikely_(id == mem.nil_type_id) {
		return tf_none
	}
	return st.types.get(u32(id)).flags
}

@[inline]
pub fn (st &TypeStore) kind(id mem.TypeId) TypeKind {
	return st.types.get(u32(id)).kind
}

@[inline]
pub fn (st &TypeStore) get_sig(id mem.SignatureId) &SignatureData {
	return st.signatures.get(u32(id))
}

pub fn (mut st TypeStore) set_signature_ret_type(id mem.SignatureId, ret mem.TypeId) {
	if id == mem.nil_signature_id {
		return
	}
	mut has_no_free_tv := false
	if st.shared {
		st.signatures.mu.lock()
	}
	mut sd := unsafe { &SignatureData(st.signatures.get(u32(id))) }
	sd.resolved_ret_type = ret
	if (sd.sig_bits & (sig_bit_lazy_shell | sig_bit_has_predicate)) == 0
		&& sd.type_params_len == 0 && ret != mem.nil_type_id && sd.params_len <= 8 {
		st.stamp_sig_no_free_tv(mut sd, false, TypePredicate{})
	} else {
		sd.sig_bits &= ~sig_bit_no_free_tv
	}
	has_no_free_tv = (sd.sig_bits & sig_bit_no_free_tv) != 0
	if st.shared {
		st.signatures.mu.unlock()
	}
	if has_no_free_tv {
		st.set_sig_tp_var_bits(id, 1)
	} else {
		st.clear_sig_tp_var_bits(id)
	}
}

@[inline]
pub fn (mut st TypeStore) alloc_type_list_raw(ptr &mem.TypeId, len int) (u32, u32) {
	if len <= 0 {
		return 0, 0
	}
	return st.type_lists.alloc_slice_raw(unsafe { &u32(ptr) }, len)
}

@[inline]
pub fn (mut st TypeStore) alloc_type_list(vals []mem.TypeId) (u32, u32) {
	if vals.len == 0 {
		return 0, 0
	}
	return st.type_lists.alloc_slice_raw(unsafe { &u32(vals.data) }, vals.len)
}

@[inline]
pub fn (mut st TypeStore) alloc_sig_list_raw(ptr &mem.SignatureId, len int) (u32, u32) {
	if len <= 0 {
		return 0, 0
	}
	return st.sig_lists.alloc_slice_raw(unsafe { &u32(ptr) }, len)
}

@[inline]
pub fn (mut st TypeStore) alloc_sig_list(vals []mem.SignatureId) (u32, u32) {
	if vals.len == 0 {
		return 0, 0
	}
	return st.sig_lists.alloc_slice_raw(unsafe { &u32(vals.data) }, vals.len)
}

@[inline]
pub fn (st &TypeStore) type_list_at(idx u32) mem.TypeId {
	return mem.TypeId(*st.type_lists.get(idx))
}

@[inline]
pub fn (st &TypeStore) type_list_slice(start u32, len u32) []mem.TypeId {
	if len == 0 {
		return empty_view[mem.TypeId]()
	}
	p := st.type_lists.view_ptr(start, len)
	if !isnil(p) {
		return unsafe {
			array{
				data:         voidptr(p)
				len:          int(len)
				cap:          int(len)
				element_size: int(sizeof(mem.TypeId))
				flags:        .noscan_data | .is_slice
			}
		}
	}
	mut out := []mem.TypeId{cap: int(len)}
	for i in 0 .. len {
		out << mem.TypeId(*st.type_lists.get(start + i))
	}
	return out
}

@[inline]
pub fn (st &TypeStore) sig_list_slice(start u32, len u32) []mem.SignatureId {
	if len == 0 {
		return empty_view[mem.SignatureId]()
	}
	p := st.sig_lists.view_ptr(start, len)
	if !isnil(p) {
		return unsafe {
			array{
				data:         voidptr(p)
				len:          int(len)
				cap:          int(len)
				element_size: int(sizeof(mem.SignatureId))
				flags:        .noscan_data | .is_slice
			}
		}
	}
	mut out := []mem.SignatureId{cap: int(len)}
	for i in 0 .. len {
		out << mem.SignatureId(*st.sig_lists.get(start + i))
	}
	return out
}

@[inline]
pub fn (st &TypeStore) tuple_elem_slice(start u32, len u32) []TupleElementInfo {
	if len == 0 {
		return empty_view[TupleElementInfo]()
	}
	p := st.tuple_elems.view_ptr(start, len)
	if !isnil(p) {
		return unsafe {
			array{
				data:         voidptr(p)
				len:          int(len)
				cap:          int(len)
				element_size: int(sizeof(TupleElementInfo))
				flags:        .noscan_data | .is_slice
			}
		}
	}
	mut out := []TupleElementInfo{cap: int(len)}
	for i in 0 .. len {
		out << *st.tuple_elems.get(start + i)
	}
	return out
}

@[inline]
pub fn (st &TypeStore) sig_param_slice(start u32, len u32) []SignatureParam {
	if len == 0 {
		return empty_view[SignatureParam]()
	}
	p := st.sig_params.view_ptr(start, len)
	if !isnil(p) {
		return unsafe {
			array{
				data:         voidptr(p)
				len:          int(len)
				cap:          int(len)
				element_size: int(sizeof(SignatureParam))
				flags:        .noscan_data | .is_slice
			}
		}
	}
	mut out := []SignatureParam{cap: int(len)}
	for i in 0 .. len {
		out << *st.sig_params.get(start + i)
	}
	return out
}

@[inline]
pub fn (st &TypeStore) prop_at(idx u32) PropertyInfo {
	return *st.props.get(idx)
}

@[inline]
pub fn (st &TypeStore) sig_list_at(idx u32) mem.SignatureId {
	return mem.SignatureId(*st.sig_lists.get(idx))
}

@[inline]
pub fn (st &TypeStore) sig_param_at(idx u32) SignatureParam {
	return *st.sig_params.get(idx)
}

@[inline]
pub fn (st &TypeStore) index_at(idx u32) IndexInfo {
	return *st.indices.get(idx)
}

@[inline]
pub fn (st &TypeStore) tuple_elem_at(idx u32) TupleElementInfo {
	return *st.tuple_elems.get(idx)
}

@[direct_array_access; inline]
pub fn (st &TypeStore) find_property(start u32, len u32, atom mem.AtomId) ?PropertyInfo {
	if _unlikely_(len == 0 || atom == mem.empty_atom_id) {
		return none
	}
	if _likely_(start != 0 && !isnil(st.props.base)) {
		p_base := unsafe { &st.props.base[start] }
		n := int(len)
		mut i := 0
		for i + 4 <= n {
			unsafe {
				if p_base[i].name_atom == atom {
					return p_base[i]
				}
				if p_base[i + 1].name_atom == atom {
					return p_base[i + 1]
				}
				if p_base[i + 2].name_atom == atom {
					return p_base[i + 2]
				}
				if p_base[i + 3].name_atom == atom {
					return p_base[i + 3]
				}
			}
			i += 4
		}
		for i < n {
			p := unsafe { &p_base[i] }
			if p.name_atom == atom {
				return *p
			}
			i++
		}
		return none
	}
	for i in 0 .. len {
		p := st.props.get(start + i)
		if p.name_atom == atom {
			return *p
		}
	}
	return none
}

@[inline]
fn hash_prop_atom(atom mem.AtomId) u64 {
	x := u64(atom)
	mut h := (x ^ (x >> 16)) * u64(0xbf58_476d_1ce4_e5b9)
	h ^= h >> 31
	return h
}

@[noinline]
fn (st &TypeStore) find_property_cold(start u32, len u32, atom mem.AtomId) ?PropertyInfo {
	return st.find_property(start, len, atom)
}

@[noinline]
fn (st &TypeStore) find_property_index_cold(start u32, len u32, atom mem.AtomId) int {
	for i in 0 .. len {
		if st.props.get_unchecked(start + i).name_atom == atom {
			return int(i)
		}
	}
	return -1
}

@[direct_array_access]
fn (st &TypeStore) build_prop_map_packed(rm &ResolvedMembers) u64 {
	mut st_mut := unsafe { st }
	mut rm_mut := unsafe { &ResolvedMembers(rm) }
	props_len := int(rm.props_len)
	p_st := rm.props_start
	props_ptr := st.props.view_ptr(p_st, rm.props_len)
	mut cap := u32(16)
	mut log2_cap := u32(4)
	target := (props_len * 4) / 3 + 1
	for int(cap) < target {
		cap <<= 1
		log2_cap++
	}
	grp_mask := (cap >> 4) - 1
	alloc_sz := (int(cap) + int(cap) * 4 + 15) & ~15
	pm_off := st_mut.prop_map_bytes.alloc_zeroed(alloc_sz)
	buf := unsafe { &st_mut.prop_map_bytes.base[pm_off] }
	if (u64(buf) >> 58) != 0 {
		return 0
	}
	if cap <= 256 {
		n_u64 := int(cap >> 3)
		wptr := unsafe { &u64(buf) }
		for wi in 0 .. n_u64 {
			unsafe {
				wptr[wi] = u64(0xffff_ffff_ffff_ffff)
			}
		}
	} else {
		unsafe {
			C.memset(buf, 0xff, uint(cap))
		}
	}
	entries := unsafe { &u32(buf + int(cap)) }
	splat_empty := mem.splat_u8x16_fast(0xff)
	for i in 0 .. props_len {
		pa := if !isnil(props_ptr) {
			unsafe { props_ptr[i] }.name_atom
		} else {
			st.props.get(p_st + u32(i)).name_atom
		}
		if pa == mem.empty_atom_id {
			continue
		}
		h := hash_prop_atom(pa)
		h2 := u8(h & 0x7f)
		splat_h2 := mem.splat_u8x16_fast(h2)
		mut grp_idx := u32(h >> 7) & grp_mask
		mut step := u32(0)
		mut dup := false
		for {
			pos := grp_idx << 4
			grp := mem.load_u8x16_ptr(unsafe { buf + pos })
			mut eq_mask := grp.eq(splat_h2).bitmask()
			for eq_mask != 0 {
				bit := mbits.trailing_zeros_16(eq_mask)
				idx := pos + u32(bit)
				entry := unsafe { entries[idx] }
				ea := if !isnil(props_ptr) {
					unsafe { props_ptr[entry - p_st] }.name_atom
				} else {
					st.props.get(entry).name_atom
				}
				if ea == pa {
					dup = true
					break
				}
				eq_mask &= eq_mask - 1
			}
			if dup {
				break
			}
			emp := grp.eq(splat_empty).bitmask()
			if emp != 0 {
				bit := mbits.trailing_zeros_16(emp)
				target_idx := pos + u32(bit)
				unsafe {
					buf[target_idx] = h2
					entries[target_idx] = p_st + u32(i)
				}
				break
			}
			step++
			grp_idx = (grp_idx + step) & grp_mask
		}
	}
	pm_start := st_mut.prop_map_bufs.alloc_one(PropMapBuf{
		ptr: unsafe { nil }
	})
	_ = pm_start
	new_packed := (u64(log2_cap) << 58) | u64(buf)
	if st.shared {
		if mem.atomic_cas_acq_rel_u64(&rm_mut.prop_map_packed, 0, new_packed) {
			return new_packed
		}
		return mem.atomic_load_acq_u64(&rm.prop_map_packed)
	}
	rm_mut.prop_map_packed = new_packed
	return new_packed
}

@[inline]
fn (st &TypeStore) ensure_prop_map_packed(rm &ResolvedMembers) u64 {
	packed := if st.shared {
		mem.atomic_load_acq_u64(&rm.prop_map_packed)
	} else {
		rm.prop_map_packed
	}
	if packed != 0 || rm.props_len < 24 {
		return packed
	}
	return st.build_prop_map_packed(rm)
}

@[direct_array_access; noinline]
fn (st &TypeStore) find_property_simd_in_members(rm &ResolvedMembers, atom mem.AtomId) ?PropertyInfo {
	mut packed := if st.shared {
		mem.atomic_load_acq_u64(&rm.prop_map_packed)
	} else {
		rm.prop_map_packed
	}
	if _unlikely_(packed == 0) {
		packed = st.build_prop_map_packed(rm)
	}
	if _likely_(packed != 0 && !isnil(st.props.base)) {
		cap := u32(1) << u32(packed >> 58)
		grp_mask := (cap >> 4) - 1
		buf := unsafe { &u8(voidptr(packed & u64(0x03ff_ffff_ffff_ffff))) }
		entries := unsafe { &u32(buf + int(cap)) }
		p_base := st.props.base
		h := hash_prop_atom(atom)
		h2 := u8(h & 0x7f)
		splat_h2 := mem.splat_u8x16_fast(h2)
		splat_empty := mem.splat_u8x16_fast(0xff)
		mut grp_idx := u32(h >> 7) & grp_mask
		mut step := u32(0)
		for {
			pos := grp_idx << 4
			mem.prefetch_read(unsafe { voidptr(entries + pos) })
			grp := mem.load_u8x16_ptr(unsafe { buf + pos })
			mut eq_mask := grp.eq(splat_h2).bitmask()
			for eq_mask != 0 {
				bit := mbits.trailing_zeros_16(eq_mask)
				entry := unsafe { entries[pos + u32(bit)] }
				p := unsafe { &p_base[entry] }
				if p.name_atom == atom {
					return *p
				}
				eq_mask &= eq_mask - 1
			}
			if grp.eq(splat_empty).bitmask() != 0 {
				return none
			}
			step++
			grp_idx = (grp_idx + step) & grp_mask
		}
	}
	return st.find_property_cold(rm.props_start, rm.props_len, atom)
}

@[direct_array_access; noinline]
fn (st &TypeStore) find_property_med_in_members(rm &ResolvedMembers, atom mem.AtomId) ?PropertyInfo {
	return st.find_property(rm.props_start, rm.props_len, atom)
}

@[direct_array_access; inline]
pub fn (st &TypeStore) find_property_in_members(rm &ResolvedMembers, atom mem.AtomId) ?PropertyInfo {
	if rm.props_len == 0 || atom == mem.empty_atom_id {
		return none
	}
	if rm.props_len == 1 {
		p := st.props.get_unchecked(rm.props_start)
		return if p.name_atom == atom { *p } else { none }
	}
	if rm.props_len >= 24 {
		return st.find_property_simd_in_members(rm, atom)
	}
	if rm.props_len >= 6 {
		bloom := rm.prop_bloom
		if bloom != 0 {
			bm := prop_bloom_mask(atom)
			if (bloom & bm) != bm {
				return none
			}
		}
		return st.find_property_med_in_members(rm, atom)
	}
	return st.find_property(rm.props_start, rm.props_len, atom)
}

@[direct_array_access; noinline]
fn (st &TypeStore) find_property_index_simd_in_members(rm &ResolvedMembers, atom mem.AtomId) int {
	mut packed := if st.shared {
		mem.atomic_load_acq_u64(&rm.prop_map_packed)
	} else {
		rm.prop_map_packed
	}
	if _unlikely_(packed == 0) {
		packed = st.build_prop_map_packed(rm)
	}
	if _likely_(packed != 0 && !isnil(st.props.base)) {
		cap := u32(1) << u32(packed >> 58)
		grp_mask := (cap >> 4) - 1
		buf := unsafe { &u8(voidptr(packed & u64(0x03ff_ffff_ffff_ffff))) }
		entries := unsafe { &u32(buf + int(cap)) }
		p_base := st.props.base
		p_st := rm.props_start
		h := hash_prop_atom(atom)
		h2 := u8(h & 0x7f)
		splat_h2 := mem.splat_u8x16_fast(h2)
		splat_empty := mem.splat_u8x16_fast(0xff)
		mut grp_idx := u32(h >> 7) & grp_mask
		mut step := u32(0)
		for {
			pos := grp_idx << 4
			mem.prefetch_read(unsafe { voidptr(entries + pos) })
			grp := mem.load_u8x16_ptr(unsafe { buf + pos })
			mut eq_mask := grp.eq(splat_h2).bitmask()
			for eq_mask != 0 {
				bit := mbits.trailing_zeros_16(eq_mask)
				entry := unsafe { entries[pos + u32(bit)] }
				if unsafe { p_base[entry].name_atom == atom } {
					return int(entry - p_st)
				}
				eq_mask &= eq_mask - 1
			}
			if grp.eq(splat_empty).bitmask() != 0 {
				return -1
			}
			step++
			grp_idx = (grp_idx + step) & grp_mask
		}
	}
	return st.find_property_index_cold(rm.props_start, rm.props_len, atom)
}

@[direct_array_access; noinline]
fn (st &TypeStore) find_property_index_med_in_members(rm &ResolvedMembers, atom mem.AtomId) int {
	if _likely_(rm.props_start != 0 && !isnil(st.props.base)) {
		p_base := unsafe { &st.props.base[rm.props_start] }
		n := int(rm.props_len)
		mut i := 0
		for i + 4 <= n {
			unsafe {
				if p_base[i].name_atom == atom {
					return i
				}
				if p_base[i + 1].name_atom == atom {
					return i + 1
				}
				if p_base[i + 2].name_atom == atom {
					return i + 2
				}
				if p_base[i + 3].name_atom == atom {
					return i + 3
				}
			}
			i += 4
		}
		for i < n {
			if unsafe { p_base[i].name_atom == atom } {
				return i
			}
			i++
		}
		return -1
	}
	return st.find_property_index_cold(rm.props_start, rm.props_len, atom)
}

@[direct_array_access; inline]
pub fn (st &TypeStore) find_property_index_in_members(rm &ResolvedMembers, atom mem.AtomId) int {
	if rm.props_len == 0 || atom == mem.empty_atom_id {
		return -1
	}
	if rm.props_len == 1 {
		return if st.props.get_unchecked(rm.props_start).name_atom == atom { 0 } else { -1 }
	}
	if rm.props_len >= 24 {
		return st.find_property_index_simd_in_members(rm, atom)
	}
	if rm.props_len >= 6 {
		bloom := rm.prop_bloom
		if bloom != 0 {
			bm := prop_bloom_mask(atom)
			if (bloom & bm) != bm {
				return -1
			}
		}
		return st.find_property_index_med_in_members(rm, atom)
	}
	if _likely_(rm.props_start != 0 && !isnil(st.props.base)) {
		p_base := unsafe { &st.props.base[rm.props_start] }
		n := int(rm.props_len)
		mut i := 0
		for i + 4 <= n {
			unsafe {
				if p_base[i].name_atom == atom {
					return i
				}
				if p_base[i + 1].name_atom == atom {
					return i + 1
				}
				if p_base[i + 2].name_atom == atom {
					return i + 2
				}
				if p_base[i + 3].name_atom == atom {
					return i + 3
				}
			}
			i += 4
		}
		for i < n {
			if unsafe { p_base[i].name_atom == atom } {
				return i
			}
			i++
		}
		return -1
	}
	for i in 0 .. rm.props_len {
		if st.props.get(rm.props_start + i).name_atom == atom {
			return int(i)
		}
	}
	return -1
}

@[inline]
pub fn (st &TypeStore) prop_slice(start u32, len u32) []PropertyInfo {
	if len == 0 {
		return empty_view[PropertyInfo]()
	}
	p := st.props.view_ptr(start, len)
	if !isnil(p) {
		return unsafe {
			array{
				data:         voidptr(p)
				len:          int(len)
				cap:          int(len)
				element_size: int(sizeof(PropertyInfo))
				flags:        .noscan_data | .is_slice
			}
		}
	}
	mut out := []PropertyInfo{cap: int(len)}
	for i in 0 .. len {
		out << *st.props.get(start + i)
	}
	return out
}

@[inline]
pub fn (st &TypeStore) index_slice(start u32, len u32) []IndexInfo {
	if len == 0 {
		return empty_view[IndexInfo]()
	}
	p := st.indices.view_ptr(start, len)
	if !isnil(p) {
		return unsafe {
			array{
				data:         voidptr(p)
				len:          int(len)
				cap:          int(len)
				element_size: int(sizeof(IndexInfo))
				flags:        .noscan_data | .is_slice
			}
		}
	}
	mut out := []IndexInfo{cap: int(len)}
	for i in 0 .. len {
		out << *st.indices.get(start + i)
	}
	return out
}

@[inline]
pub fn (st &TypeStore) get_members_id(id mem.TypeId) u32 {
	if _unlikely_(id == mem.nil_type_id) {
		return 0
	}
	word_idx := u32(id) >> 1
	if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.members_ids.committed_items)) {
		return 0
	}
	shift := (u32(id) & 1) * 32
	w := mem.atomic_load_acq_u64(unsafe { &st.members_ids.base[word_idx] })
	return u32(w >> shift)
}

@[noinline]
fn (mut st TypeStore) set_members_id_if_empty(id mem.TypeId, mid u32) u32 {
	word_idx := u32(id) >> 1
	shift := (u32(id) & 1) * 32
	val_shifted := u64(mid) << shift
	if st.shared {
		if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.members_ids.committed_items)) {
			st.members_ids.ensure_committed_sync(u64(word_idx) + 1)
		}
		ptr := unsafe { &st.members_ids.base[word_idx] }
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			existing := u32(cur >> shift)
			if _unlikely_(existing != 0) {
				return existing
			}
			if mem.atomic_cas_acq_rel_u64(ptr, cur, cur | val_shifted) {
				return mid
			}
		}
	}
	if _unlikely_(u64(word_idx) >= st.members_ids.committed_items) {
		st.members_ids.ensure_committed_sync(u64(word_idx) + 1)
	}
	cur := unsafe { st.members_ids.base[word_idx] }
	existing := u32(cur >> shift)
	if _unlikely_(existing != 0) {
		return existing
	}
	unsafe {
		st.members_ids.base[word_idx] = cur | val_shifted
	}
	return mid
}

@[inline]
pub fn (st &TypeStore) get_members(id mem.TypeId) ?&ResolvedMembers {
	mid := st.get_members_id(id)
	if mid == 0 {
		if id != mem.nil_type_id {
			d := st.types.get_unchecked(u32(id))
			if (d.object_flags & of_single_signature_type) != 0 && d.scalar0 != 0 {
				mut mst := unsafe { &TypeStore(st) }
				return mst.publish_single_call_sig_member(id, mem.SignatureId(d.scalar0))
			}
		}
		return none
	}
	return st.members.get_unchecked(mid)
}

@[inline]
pub fn (st &TypeStore) get_rm_plain_layout(rm_id u32) u64 {
	if _unlikely_(rm_id == 0) {
		return 0
	}
	if _unlikely_(u64(rm_id) >= mem.atomic_load_acq_u64(&st.rm_plain_layouts.committed_items)) {
		return 0
	}
	return mem.atomic_load_acq_u64(unsafe { &st.rm_plain_layouts.base[rm_id] })
}

@[noinline]
pub fn (mut st TypeStore) set_rm_plain_layout_if_empty(rm_id u32, packed u64) u64 {
	if _unlikely_(rm_id == 0 || packed == 0) {
		return packed
	}
	if st.shared {
		if _unlikely_(u64(rm_id) >= mem.atomic_load_acq_u64(&st.rm_plain_layouts.committed_items)) {
			st.rm_plain_layouts.ensure_committed_sync(u64(rm_id) + 1)
		}
		ptr := unsafe { &st.rm_plain_layouts.base[rm_id] }
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			if cur != 0 {
				return cur
			}
			if mem.atomic_cas_acq_rel_u64(ptr, 0, packed) {
				return packed
			}
		}
	}
	if _unlikely_(u64(rm_id) >= st.rm_plain_layouts.committed_items) {
		st.rm_plain_layouts.ensure_committed_sync(u64(rm_id) + 1)
	}
	cur := unsafe { st.rm_plain_layouts.base[rm_id] }
	if cur != 0 {
		return cur
	}
	unsafe {
		st.rm_plain_layouts.base[rm_id] = packed
	}
	return packed
}

@[inline]
pub fn (st &TypeStore) get_lazy_members_id(id mem.TypeId) u32 {
	if _unlikely_(id == mem.nil_type_id) {
		return 0
	}
	word_idx := u32(id) >> 1
	if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.lazy_members_ids.committed_items)) {
		return 0
	}
	shift := (u32(id) & 1) * 32
	w := mem.atomic_load_acq_u64(unsafe { &st.lazy_members_ids.base[word_idx] })
	return u32(w >> shift)
}

@[noinline]
pub fn (mut st TypeStore) set_lazy_members_id_if_empty(id mem.TypeId, lid u32) u32 {
	word_idx := u32(id) >> 1
	shift := (u32(id) & 1) * 32
	val_shifted := u64(lid) << shift
	if st.shared {
		if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.lazy_members_ids.committed_items)) {
			st.lazy_members_ids.ensure_committed_sync(u64(word_idx) + 1)
		}
		ptr := unsafe { &st.lazy_members_ids.base[word_idx] }
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			existing := u32(cur >> shift)
			if existing != 0 {
				return existing
			}
			if mem.atomic_cas_acq_rel_u64(ptr, cur, cur | val_shifted) {
				return lid
			}
		}
	}
	if _unlikely_(u64(word_idx) >= st.lazy_members_ids.committed_items) {
		st.lazy_members_ids.ensure_committed_sync(u64(word_idx) + 1)
	}
	cur := unsafe { st.lazy_members_ids.base[word_idx] }
	existing := u32(cur >> shift)
	if existing != 0 {
		return existing
	}
	unsafe {
		st.lazy_members_ids.base[word_idx] = cur | val_shifted
	}
	return lid
}

@[inline]
pub fn (st &TypeStore) get_lazy_prop_slot(slot_idx u32) u64 {
	if _unlikely_(u64(slot_idx) >= mem.atomic_load_acq_u64(&st.lazy_prop_types.committed_items)) {
		return 0
	}
	return mem.atomic_load_acq_u64(unsafe { &st.lazy_prop_types.base[slot_idx] })
}

@[noinline]
pub fn (mut st TypeStore) cas_lazy_prop_slot(slot_idx u32, pt mem.TypeId, wt mem.TypeId) u64 {
	packed := (u64(1) << 63) | (u64(u32(wt) & u32(0x7fff_ffff)) << 32) | u64(u32(pt))
	if st.shared {
		if _unlikely_(u64(slot_idx) >= mem.atomic_load_acq_u64(&st.lazy_prop_types.committed_items)) {
			st.lazy_prop_types.ensure_committed_sync(u64(slot_idx) + 1)
		}
		ptr := unsafe { &st.lazy_prop_types.base[slot_idx] }
		if mem.atomic_cas_acq_rel_u64(ptr, 0, packed) {
			return packed
		}
		return mem.atomic_load_acq_u64(ptr)
	}
	cur := unsafe { st.lazy_prop_types.base[slot_idx] }
	if cur != 0 {
		return cur
	}
	unsafe {
		st.lazy_prop_types.base[slot_idx] = packed
	}
	return packed
}

pub fn (mut st TypeStore) alloc_temp_members_for_cycle(props []PropertyInfo) &ResolvedMembers {
	return st.alloc_temp_members_for_cycle_full(props, empty_view[mem.SignatureId](),
		empty_view[mem.SignatureId](), empty_view[IndexInfo]())
}

pub fn (mut st TypeStore) alloc_temp_members_for_cycle_full(props []PropertyInfo, calls []mem.SignatureId, ctors []mem.SignatureId, indices []IndexInfo) &ResolvedMembers {
	p_ptr := if props.len > 0 { props.data } else { unsafe { nil } }
	c_ptr := if calls.len > 0 { calls.data } else { unsafe { nil } }
	ct_ptr := if ctors.len > 0 { ctors.data } else { unsafe { nil } }
	ix_ptr := if indices.len > 0 { indices.data } else { unsafe { nil } }
	return unsafe {
		st.alloc_temp_members_for_cycle_raw(p_ptr, u32(props.len), c_ptr, u32(calls.len),
			ct_ptr, u32(ctors.len), ix_ptr, u32(indices.len))
	}
}

@[direct_array_access; noinline; unsafe]
fn (st &TypeStore) cycle_members_match(rm &ResolvedMembers, props_ptr &PropertyInfo, props_len u32, calls_ptr &mem.SignatureId, calls_len u32, ctors_ptr &mem.SignatureId, ctors_len u32, indices_ptr &IndexInfo, indices_len u32) bool {
	if rm.props_len != props_len || rm.call_sigs_len != calls_len || rm.ctor_sigs_len != ctors_len
		|| rm.indices_len != indices_len {
		return false
	}
	if props_len == 1 && calls_len == 0 && ctors_len == 0 && indices_len == 0 {
		a := st.props.get_unchecked(rm.props_start)
		b := unsafe { &props_ptr[0] }
		return a.name_atom == b.name_atom && a.prop_type == b.prop_type
			&& a.decl_file_and_flags == b.decl_file_and_flags && a.symbol == b.symbol
			&& a.aux_id == b.aux_id
	}
	if props_len > 0 {
		p_view := st.props.view_ptr(rm.props_start, props_len)
		if !isnil(p_view) {
			if props_len <= 8 {
				mut diff := u32(0)
				for i in 0 .. int(props_len) {
					a := unsafe { &p_view[i] }
					b := unsafe { &props_ptr[i] }
					diff |= (a.name_atom ^ b.name_atom) | (a.prop_type ^ b.prop_type) | (a.decl_file_and_flags ^ b.decl_file_and_flags) | (a.symbol ^ b.symbol) | (a.aux_id ^ b.aux_id)
				}
				if diff != 0 {
					return false
				}
			} else if props_len <= 64 {
				mut i := 0
				n := int(props_len)
				p0 := unsafe { &p_view[0] }
				q0 := unsafe { &props_ptr[0] }
				pn := unsafe { &p_view[n - 1] }
				qn := unsafe { &props_ptr[n - 1] }
				if ((p0.name_atom ^ q0.name_atom) | (p0.prop_type ^ q0.prop_type) | (pn.name_atom ^ qn.name_atom) | (pn.prop_type ^ qn.prop_type)) != 0 {
					return false
				}
				for i + 8 <= n {
					mut diff := u32(0)
					for j in 0 .. 8 {
						a := unsafe { &p_view[i + j] }
						b := unsafe { &props_ptr[i + j] }
						diff |= (a.name_atom ^ b.name_atom) | (a.prop_type ^ b.prop_type) | (a.decl_file_and_flags ^ b.decl_file_and_flags) | (a.symbol ^ b.symbol) | (a.aux_id ^ b.aux_id)
					}
					if diff != 0 {
						return false
					}
					i += 8
				}
				if i < n {
					mut diff := u32(0)
					for i < n {
						a := unsafe { &p_view[i] }
						b := unsafe { &props_ptr[i] }
						diff |= (a.name_atom ^ b.name_atom) | (a.prop_type ^ b.prop_type) | (a.decl_file_and_flags ^ b.decl_file_and_flags) | (a.symbol ^ b.symbol) | (a.aux_id ^ b.aux_id)
						i++
					}
					if diff != 0 {
						return false
					}
				}
			} else {
				if unsafe { C.memcmp(p_view, props_ptr, uint(props_len) * sizeof(PropertyInfo)) } != 0 {
					return false
				}
			}
		} else {
			for i in 0 .. int(props_len) {
				a := st.props.get(rm.props_start + u32(i))
				b := unsafe { &props_ptr[i] }
				if a.name_atom != b.name_atom || a.prop_type != b.prop_type
					|| a.decl_file_and_flags != b.decl_file_and_flags || a.symbol != b.symbol
					|| a.aux_id != b.aux_id {
					return false
				}
			}
		}
	}
	if calls_len > 0 {
		c_view := st.sig_lists.view_ptr(rm.call_sigs_start, calls_len)
		for i in 0 .. int(calls_len) {
			a := if !isnil(c_view) {
				unsafe { c_view[i] }
			} else {
				u32(st.sig_list_at(rm.call_sigs_start + u32(i)))
			}
			if a != u32(unsafe { calls_ptr[i] }) {
				return false
			}
		}
	}
	if ctors_len > 0 {
		ct_view := st.sig_lists.view_ptr(rm.ctor_sigs_start, ctors_len)
		for i in 0 .. int(ctors_len) {
			a := if !isnil(ct_view) {
				unsafe { ct_view[i] }
			} else {
				u32(st.sig_list_at(rm.ctor_sigs_start + u32(i)))
			}
			if a != u32(unsafe { ctors_ptr[i] }) {
				return false
			}
		}
	}
	if indices_len > 0 {
		ix_view := st.indices.view_ptr(rm.indices_start, indices_len)
		for i in 0 .. int(indices_len) {
			a := if !isnil(ix_view) {
				unsafe { &ix_view[i] }
			} else {
				st.indices.get(rm.indices_start + u32(i))
			}
			b := unsafe { &indices_ptr[i] }
			if a.key_type != b.key_type || a.value_type != b.value_type
				|| a.is_readonly != b.is_readonly || a.decl_file != b.decl_file
				|| a.decl_node != b.decl_node {
				return false
			}
		}
	}
	return true
}

@[direct_array_access; unsafe]
fn hash_members_raw(props_ptr &PropertyInfo, props_len u32, calls_ptr &mem.SignatureId, calls_len u32, ctors_ptr &mem.SignatureId, ctors_len u32, indices_ptr &IndexInfo, indices_len u32) u64 {
	if calls_len == 0 && ctors_len == 0 && indices_len == 0 {
		if props_len == 1 {
			p := unsafe { &props_ptr[0] }
			mut h := u64(0x9e37_79b9_7f4a_7c15) ^ (u64(1) << 32)
			h ^= (u64(p.name_atom) << 32) | u64(p.prop_type)
			h *= u64(0xbf58_476d_1ce4_e5b9)
			h ^= (u64(p.decl_file_and_flags) << 32) | u64(p.aux_id)
			h ^= u64(p.symbol)
			h ^= h >> 31
			return if h <= 1 { h ^ u64(0x9e37_79b9_7f4a_7c15) } else { h }
		}
		if props_len == 2 {
			unsafe {
				p0 := &props_ptr[0]
				p1 := &props_ptr[1]
				mut h := u64(0x9e37_79b9_7f4a_7c15) ^ (u64(2) << 32)
				h = ((h ^ ((u64(p0.name_atom) << 32) | u64(p0.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p0.decl_file_and_flags) << 32) | u64(p0.aux_id)) ^ u64(p0.symbol)
				h = (h << 13) | (h >> 51)
				h = ((h ^ ((u64(p1.name_atom) << 32) | u64(p1.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p1.decl_file_and_flags) << 32) | u64(p1.aux_id)) ^ u64(p1.symbol)
				h ^= h >> 31
				return if h <= 1 { h ^ u64(0x9e37_79b9_7f4a_7c15) } else { h }
			}
		}
		if props_len == 3 {
			unsafe {
				p0 := &props_ptr[0]
				p1 := &props_ptr[1]
				p2 := &props_ptr[2]
				mut h := u64(0x9e37_79b9_7f4a_7c15) ^ (u64(3) << 32)
				h = ((h ^ ((u64(p0.name_atom) << 32) | u64(p0.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p0.decl_file_and_flags) << 32) | u64(p0.aux_id)) ^ u64(p0.symbol)
				h = (h << 13) | (h >> 51)
				h = ((h ^ ((u64(p1.name_atom) << 32) | u64(p1.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p1.decl_file_and_flags) << 32) | u64(p1.aux_id)) ^ u64(p1.symbol)
				h = (h << 13) | (h >> 51)
				h = ((h ^ ((u64(p2.name_atom) << 32) | u64(p2.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p2.decl_file_and_flags) << 32) | u64(p2.aux_id)) ^ u64(p2.symbol)
				h ^= h >> 31
				return if h <= 1 { h ^ u64(0x9e37_79b9_7f4a_7c15) } else { h }
			}
		}
		if props_len == 4 {
			unsafe {
				p0 := &props_ptr[0]
				p1 := &props_ptr[1]
				p2 := &props_ptr[2]
				p3 := &props_ptr[3]
				mut h := u64(0x9e37_79b9_7f4a_7c15) ^ (u64(4) << 32)
				h = ((h ^ ((u64(p0.name_atom) << 32) | u64(p0.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p0.decl_file_and_flags) << 32) | u64(p0.aux_id)) ^ u64(p0.symbol)
				h = (h << 13) | (h >> 51)
				h = ((h ^ ((u64(p1.name_atom) << 32) | u64(p1.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p1.decl_file_and_flags) << 32) | u64(p1.aux_id)) ^ u64(p1.symbol)
				h = (h << 13) | (h >> 51)
				h = ((h ^ ((u64(p2.name_atom) << 32) | u64(p2.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p2.decl_file_and_flags) << 32) | u64(p2.aux_id)) ^ u64(p2.symbol)
				h = (h << 13) | (h >> 51)
				h = ((h ^ ((u64(p3.name_atom) << 32) | u64(p3.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p3.decl_file_and_flags) << 32) | u64(p3.aux_id)) ^ u64(p3.symbol)
				h ^= h >> 31
				return if h <= 1 { h ^ u64(0x9e37_79b9_7f4a_7c15) } else { h }
			}
		}
	}
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ (u64(props_len) << 32) ^ (u64(calls_len) << 16) ^ (u64(ctors_len) << 8) ^ u64(indices_len)
	unsafe {
		mut pi := 0
		n := int(props_len)
		if n >= 8 {
			mut h0 := h
			mut h1 := u64(0xbf58_476d_1ce4_e5b9)
			mut h2 := u64(0x94d0_49bb_1331_11eb)
			mut h3 := u64(0x517c_c1b7_2722_0a95)
			for pi + 4 <= n {
				p0 := &props_ptr[pi]
				p1 := &props_ptr[pi + 1]
				p2 := &props_ptr[pi + 2]
				p3 := &props_ptr[pi + 3]
				h0 = ((h0 ^ ((u64(p0.name_atom) << 32) | u64(p0.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p0.decl_file_and_flags) << 32) | u64(p0.aux_id)) ^ u64(p0.symbol)
				h1 = ((h1 ^ ((u64(p1.name_atom) << 32) | u64(p1.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p1.decl_file_and_flags) << 32) | u64(p1.aux_id)) ^ u64(p1.symbol)
				h2 = ((h2 ^ ((u64(p2.name_atom) << 32) | u64(p2.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p2.decl_file_and_flags) << 32) | u64(p2.aux_id)) ^ u64(p2.symbol)
				h3 = ((h3 ^ ((u64(p3.name_atom) << 32) | u64(p3.prop_type))) * u64(0xbf58_476d_1ce4_e5b9)) ^ ((u64(p3.decl_file_and_flags) << 32) | u64(p3.aux_id)) ^ u64(p3.symbol)
				pi += 4
			}
			h = h0 ^ ((h1 << 13) | (h1 >> 51)) ^ ((h2 << 29) | (h2 >> 35)) ^ ((h3 << 43) | (h3 >> 21))
		}
		for pi < n {
			p := &props_ptr[pi]
			h ^= (u64(p.name_atom) << 32) | u64(p.prop_type)
			h *= u64(0xbf58_476d_1ce4_e5b9)
			h ^= (u64(p.decl_file_and_flags) << 32) | u64(p.aux_id)
			h ^= u64(p.symbol)
			h = (h << 13) | (h >> 51)
			pi++
		}
		for i in 0 .. int(calls_len) {
			h ^= u64(calls_ptr[i]) + 0x9e3779b97f4a7c15
			h *= u64(0x94d0_49bb_1331_11eb)
		}
		for i in 0 .. int(ctors_len) {
			h ^= u64(ctors_ptr[i]) + 0x517cc1b727220a95
			h *= u64(0x94d0_49bb_1331_11eb)
		}
		for i in 0 .. int(indices_len) {
			ix := &indices_ptr[i]
			h ^= (u64(ix.key_type) << 32) | u64(ix.value_type)
			h *= u64(0xbf58_476d_1ce4_e5b9)
			h ^= (u64(ix.decl_file) << 32) | u64(ix.decl_node) ^ u64(ix.is_readonly)
		}
	}
	h ^= h >> 31
	if h <= 1 {
		h ^= u64(0x9e37_79b9_7f4a_7c15)
	}
	return h
}

struct StoreMembersRawCtx {
mut:
	st          &TypeStore    = unsafe { nil }
	props_ptr   &PropertyInfo = unsafe { nil }
	props_len   u32
	calls_ptr   &mem.SignatureId = unsafe { nil }
	calls_len   u32
	ctors_ptr   &mem.SignatureId = unsafe { nil }
	ctors_len   u32
	indices_ptr &IndexInfo = unsafe { nil }
	indices_len u32
}

fn eq_members_raw_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreMembersRawCtx(raw) }
	rm := ctx.st.members.get_unchecked(id)
	return unsafe {
		ctx.st.cycle_members_match(rm, ctx.props_ptr, ctx.props_len, ctx.calls_ptr, ctx.calls_len,
			ctx.ctors_ptr, ctx.ctors_len, ctx.indices_ptr, ctx.indices_len)
	}
}

fn alloc_members_raw_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreMembersRawCtx(raw) }
	return unsafe {
		ctx.st.alloc_members_raw_unconditional(ctx.props_ptr, ctx.props_len, ctx.calls_ptr,
			ctx.calls_len, ctx.ctors_ptr, ctx.ctors_len, ctx.indices_ptr, ctx.indices_len)
	}
}

@[direct_array_access; noinline; unsafe]
fn (st &TypeStore) summarize_indices_for_members(indices_ptr &IndexInfo, indices_len int) (bool, mem.TypeId, bool, bool, mem.TypeId, bool) {
	mut has_str_ix := false
	mut str_ix_ty := mem.nil_type_id
	mut str_ix_ro := false
	mut has_num_ix := false
	mut num_ix_ty := mem.nil_type_id
	mut num_ix_ro := false
	unsafe {
		for i in 0 .. indices_len {
			ix := indices_ptr[i]
			kf := st.flags(ix.key_type)
			if (kf & tf_union) != 0 {
				kd := st.types.get_unchecked(u32(ix.key_type))
				for mi in 0 .. kd.scalar1 {
					mk := st.type_list_at(kd.scalar0 + mi)
					mf := st.flags(mk)
					if (mf & tf_string) != 0 {
						has_str_ix = true
						str_ix_ty = ix.value_type
						str_ix_ro = ix.is_readonly
					}
					if (mf & tf_number) != 0 {
						has_num_ix = true
						num_ix_ty = ix.value_type
						num_ix_ro = ix.is_readonly
					}
				}
			} else {
				if (kf & tf_string) != 0 {
					has_str_ix = true
					str_ix_ty = ix.value_type
					str_ix_ro = ix.is_readonly
				}
				if (kf & tf_number) != 0 {
					has_num_ix = true
					num_ix_ty = ix.value_type
					num_ix_ro = ix.is_readonly
				}
			}
		}
	}
	return has_str_ix, str_ix_ty, str_ix_ro, has_num_ix, num_ix_ty, num_ix_ro
}

@[direct_array_access; noinline; unsafe]
fn (mut st TypeStore) alloc_members_complex_raw(p_st u32, p_ln u32, has_req bool, bloom u16, calls_ptr &mem.SignatureId, calls_len u32, ctors_ptr &mem.SignatureId, ctors_len u32, indices_ptr &IndexInfo, indices_len u32) u32 {
	mut c_st := u32(0)
	mut c_ln := u32(0)
	mut ct_st := u32(0)
	mut ct_ln := u32(0)
	mut ix_st := u32(0)
	mut ix_ln := u32(0)
	mut has_str_ix := false
	mut str_ix_ty := mem.nil_type_id
	mut str_ix_ro := false
	mut has_num_ix := false
	mut num_ix_ty := mem.nil_type_id
	mut num_ix_ro := false
	if indices_len > 0 {
		has_str_ix, str_ix_ty, str_ix_ro, has_num_ix, num_ix_ty, num_ix_ro = unsafe {
			st.summarize_indices_for_members(indices_ptr, int(indices_len))
		}
	}
	unsafe {
		if calls_len > 0 {
			c_st, c_ln = st.sig_lists.alloc_slice_raw(&u32(calls_ptr), int(calls_len))
		}
		if ctors_len > 0 {
			ct_st, ct_ln = st.sig_lists.alloc_slice_raw(&u32(ctors_ptr), int(ctors_len))
		}
		if indices_len > 0 {
			ix_st, ix_ln = st.indices.alloc_slice_raw(indices_ptr, int(indices_len))
		}
	}
	mid := st.members.alloc_slot_id()
	mut rm := unsafe { &st.members.base[mid] }
	rm.props_start = p_st
	rm.props_len = p_ln
	rm.call_sigs_start = c_st
	rm.call_sigs_len = c_ln
	rm.ctor_sigs_start = ct_st
	rm.ctor_sigs_len = ct_ln
	rm.indices_start = ix_st
	rm.indices_len = ix_ln
	rm.has_string_index = has_str_ix
	rm.string_index_ty = str_ix_ty
	rm.has_number_index = has_num_ix
	rm.number_index_ty = num_ix_ty
	rm.string_readonly = str_ix_ro
	rm.number_readonly = num_ix_ro
	rm.has_required_prop = has_req
	rm.prop_bloom = bloom
	return mid
}

@[direct_array_access; noinline; unsafe]
fn (mut st TypeStore) alloc_members_raw_unconditional(props_ptr &PropertyInfo, props_len u32, calls_ptr &mem.SignatureId, calls_len u32, ctors_ptr &mem.SignatureId, ctors_len u32, indices_ptr &IndexInfo, indices_len u32) u32 {
	if calls_len == 0 && ctors_len == 0 && indices_len == 0 && props_len == 1 {
		p_st := st.props.alloc_slot_id()
		unsafe {
			st.props.base[p_st] = props_ptr[0]
		}
		has_req := unsafe { !props_ptr[0].is_optional() }
		mid := st.members.alloc_slot_id()
		mut rm := unsafe { &st.members.base[mid] }
		rm.props_start = p_st
		rm.props_len = 1
		rm.has_required_prop = has_req
		return mid
	}
	mut has_req := false
	mut bloom := u16(0)
	if props_len >= 6 && props_len < 24 {
		unsafe {
			for i in 0 .. int(props_len) {
				p := &props_ptr[i]
				if !p.is_optional() {
					has_req = true
				}
				if p.name_atom != mem.empty_atom_id {
					bloom |= prop_bloom_mask(p.name_atom)
				}
			}
		}
	} else {
		unsafe {
			for i in 0 .. int(props_len) {
				if !props_ptr[i].is_optional() {
					has_req = true
					break
				}
			}
		}
	}
	mut p_st := u32(0)
	mut p_ln := u32(0)
	if props_len > 0 {
		p_st, p_ln = unsafe { st.props.alloc_slice_raw(props_ptr, int(props_len)) }
	}
	if _unlikely_(calls_len > 0 || ctors_len > 0 || indices_len > 0) {
		return unsafe {
			st.alloc_members_complex_raw(p_st, p_ln, has_req, bloom, calls_ptr, calls_len,
				ctors_ptr, ctors_len, indices_ptr, indices_len)
		}
	}
	mid := st.members.alloc_slot_id()
	mut rm := unsafe { &st.members.base[mid] }
	rm.props_start = p_st
	rm.props_len = p_ln
	rm.has_required_prop = has_req
	rm.prop_bloom = bloom
	return mid
}

@[direct_array_access; noinline; unsafe]
fn (mut st TypeStore) find_or_alloc_members_local(h u64, props_ptr &PropertyInfo, props_len u32, calls_ptr &mem.SignatureId, calls_len u32, ctors_ptr &mem.SignatureId, ctors_len u32, indices_ptr &IndexInfo, indices_len u32) u32 {
	if cached_mid := st.cycle_temp_cache.get(h) {
		rm := st.members.get(cached_mid)
		if unsafe {
			st.cycle_members_match(rm, props_ptr, props_len, calls_ptr, calls_len,
				ctors_ptr, ctors_len, indices_ptr, indices_len)
		} {
			return cached_mid
		}
	}
	mid := unsafe {
		st.alloc_members_raw_unconditional(props_ptr, props_len, calls_ptr, calls_len,
			ctors_ptr, ctors_len, indices_ptr, indices_len)
	}
	st.cycle_temp_cache.set(h, mid)
	return mid
}

@[direct_array_access; noinline; unsafe]
fn (mut st TypeStore) find_or_alloc_members_miss_slow(h u64, fh u64, props_ptr &PropertyInfo, props_len u32, calls_ptr &mem.SignatureId, calls_len u32, ctors_ptr &mem.SignatureId, ctors_len u32, indices_ptr &IndexInfo, indices_len u32) u32 {
	cache_in_fmc := !isnil(st.fast_members_cache) && props_len <= 16 && calls_len <= 2
		&& ctors_len <= 2 && indices_len == 0
	if cache_in_fmc {
		st.fast_members_cache.prefetch_write_hashed(fh)
	}
	if !isnil(st.shared_members_set) {
		mut ctx := unsafe {
			StoreMembersRawCtx{
				st:          st
				props_ptr:   props_ptr
				props_len:   props_len
				calls_ptr:   calls_ptr
				calls_len:   calls_len
				ctors_ptr:   ctors_ptr
				ctors_len:   ctors_len
				indices_ptr: indices_ptr
				indices_len: indices_len
			}
		}
		res := st.shared_members_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
			eq_members_raw_cb, alloc_members_raw_cb)
		if cache_in_fmc {
			st.fast_members_cache.put_hashed(h, fh, res)
		}
		return res
	}
	return unsafe {
		st.alloc_members_raw_unconditional(props_ptr, props_len, calls_ptr, calls_len,
			ctors_ptr, ctors_len, indices_ptr, indices_len)
	}
}

@[direct_array_access; noinline; unsafe]
fn (mut st TypeStore) find_or_alloc_members_raw(props_ptr &PropertyInfo, props_len u32, calls_ptr &mem.SignatureId, calls_len u32, ctors_ptr &mem.SignatureId, ctors_len u32, indices_ptr &IndexInfo, indices_len u32) u32 {
	if props_len == 0 && calls_len == 0 && ctors_len == 0 && indices_len == 0 {
		return st.empty_members_id
	}
	h := unsafe {
		hash_members_raw(props_ptr, props_len, calls_ptr, calls_len, ctors_ptr, ctors_len,
			indices_ptr, indices_len)
	}
	if st.shared {
		mut fh := u64(0)
		if !isnil(st.fast_members_cache) && props_len <= 16 && calls_len <= 2 && ctors_len <= 2
			&& indices_len == 0 {
			fh = fast_pair_hash(h)
			if cached_mid := st.fast_members_cache.get_with_hash(h, fh) {
				rm := st.members.get_unchecked(cached_mid)
				if unsafe {
					st.cycle_members_match(rm, props_ptr, props_len, calls_ptr, calls_len,
						ctors_ptr, ctors_len, indices_ptr, indices_len)
				} {
					return cached_mid
				}
			}
		}
		return unsafe {
			st.find_or_alloc_members_miss_slow(h, fh, props_ptr, props_len, calls_ptr,
				calls_len, ctors_ptr, ctors_len, indices_ptr, indices_len)
		}
	}
	return unsafe {
		st.find_or_alloc_members_local(h, props_ptr, props_len, calls_ptr, calls_len,
			ctors_ptr, ctors_len, indices_ptr, indices_len)
	}
}

@[unsafe]
pub fn (mut st TypeStore) alloc_temp_members_for_cycle_raw(props_ptr &PropertyInfo, props_len u32, calls_ptr &mem.SignatureId, calls_len u32, ctors_ptr &mem.SignatureId, ctors_len u32, indices_ptr &IndexInfo, indices_len u32) &ResolvedMembers {
	mid := unsafe {
		st.find_or_alloc_members_raw(props_ptr, props_len, calls_ptr, calls_len, ctors_ptr,
			ctors_len, indices_ptr, indices_len)
	}
	return st.members.get_unchecked(mid)
}

pub fn (mut st TypeStore) set_type_parameter_bounds(id mem.TypeId, con mem.TypeId, def mem.TypeId) {
	if id == mem.nil_type_id {
		return
	}
	if st.shared {
		st.types.mu.lock()
	}
	mut td := unsafe { &TypeData(st.types.get(u32(id))) }
	td.type0 = con
	td.type1 = def
	if st.shared {
		st.types.mu.unlock()
	}
}

pub fn (mut st TypeStore) alias_members(id mem.TypeId, mid u32) &ResolvedMembers {
	if mid == 0 {
		return st.members.get_unchecked(st.empty_members_id)
	}
	if existing := st.get_members(id) {
		return existing
	}
	winner := st.set_members_id_if_empty(id, mid)
	return st.members.get_unchecked(winner)
}

pub fn (mut st TypeStore) set_type_object_flags(id mem.TypeId, bits ObjectFlags) {
	if id == mem.nil_type_id || st.shared {
		return
	}
	mut td := unsafe { &TypeData(st.types.get(u32(id))) }
	td.object_flags |= bits
}

// 4-bit per-TypeId atomic side-table (0=free_computed, 1=free_val, 2=any_computed, 3=any_val)
// Keeps TypeData immutable after publication (zero TSAN data races).
// Immutable derived types with (bits & 5) == 5 store (bits << 4) inline in TypeData.extra_u8 at allocation time.
@[inline]
pub fn (st &TypeStore) get_tp_var_bits_side(id mem.TypeId) u8 {
	word_idx := u32(id) >> 4
	if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.tp_var_bits.committed_items)) {
		return 0
	}
	w := mem.atomic_load_acq_u64(unsafe { &st.tp_var_bits.base[word_idx] })
	return u8((w >> ((u32(id) & 15) * 4)) & 0xf)
}

@[inline]
pub fn (st &TypeStore) get_tp_var_bits(id mem.TypeId) u8 {
	if _unlikely_(id == mem.nil_type_id) {
		return 0
	}
	if _likely_(u64(id) < mem.atomic_load_acq_u64(&st.types.committed_items)) {
		ib := st.types.get_unchecked(u32(id)).extra_u8 >> 4
		if ib != 0 {
			return ib
		}
	}
	return st.get_tp_var_bits_side(id)
}

@[noinline]
pub fn (mut st TypeStore) set_tp_var_bits(id mem.TypeId, bits u8) {
	if _unlikely_(id == mem.nil_type_id || bits == 0) {
		return
	}
	if _likely_(u64(id) < mem.atomic_load_acq_u64(&st.types.committed_items)) {
		ib := st.types.get_unchecked(u32(id)).extra_u8 >> 4
		if (ib & bits) == bits {
			return
		}
	}
	word_idx := u32(id) >> 4
	mask := u64(bits & 0xf) << ((u32(id) & 15) * 4)
	if st.shared {
		if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.tp_var_bits.committed_items)) {
			st.tp_var_bits.ensure_committed_sync(u64(word_idx) + 1)
		}
		ptr := unsafe { &st.tp_var_bits.base[word_idx] }
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			if (cur & mask) == mask {
				return
			}
			if mem.atomic_cas_acq_rel_u64(ptr, cur, cur | mask) {
				return
			}
		}
	}
	if _unlikely_(u64(word_idx) >= st.tp_var_bits.committed_items) {
		st.tp_var_bits.ensure_committed_sync(u64(word_idx) + 1)
	}
	unsafe {
		st.tp_var_bits.base[word_idx] |= mask
	}
}

// 2-bit per-SignatureId atomic side-table (0=outer_free_computed, 1=has_outer_free_tv)
// Distinguishes outer free type parameters from a generic signature's own bound type parameters.
@[inline]
pub fn (st &TypeStore) get_sig_tp_var_bits(id mem.SignatureId) u8 {
	if _unlikely_(id == mem.nil_signature_id) {
		return 0
	}
	word_idx := u32(id) >> 5
	if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.sig_tp_var_bits.committed_items)) {
		return 0
	}
	w := mem.atomic_load_acq_u64(unsafe { &st.sig_tp_var_bits.base[word_idx] })
	return u8((w >> ((u32(id) & 31) * 2)) & 0x3)
}

@[noinline]
pub fn (mut st TypeStore) set_sig_tp_var_bits(id mem.SignatureId, bits u8) {
	if _unlikely_(id == mem.nil_signature_id || bits == 0) {
		return
	}
	word_idx := u32(id) >> 5
	mask := u64(bits & 0x3) << ((u32(id) & 31) * 2)
	if st.shared {
		if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.sig_tp_var_bits.committed_items)) {
			st.sig_tp_var_bits.ensure_committed_sync(u64(word_idx) + 1)
		}
		ptr := unsafe { &st.sig_tp_var_bits.base[word_idx] }
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			if (cur & mask) == mask {
				return
			}
			if mem.atomic_cas_acq_rel_u64(ptr, cur, cur | mask) {
				return
			}
		}
	}
	if _unlikely_(u64(word_idx) >= st.sig_tp_var_bits.committed_items) {
		st.sig_tp_var_bits.ensure_committed_sync(u64(word_idx) + 1)
	}
	unsafe {
		st.sig_tp_var_bits.base[word_idx] |= mask
	}
}

pub fn (mut st TypeStore) clear_sig_tp_var_bits(id mem.SignatureId) {
	if _unlikely_(id == mem.nil_signature_id) {
		return
	}
	sig_idx := u64(id)
	if sig_idx < mem.atomic_load_acq_u64(&st.sig_tp_mask_slab.committed_items) {
		ptr_m := unsafe { &st.sig_tp_mask_slab.base[sig_idx] }
		if st.shared {
			mem.atomic_store_rlx_u64(ptr_m, 0)
		} else {
			unsafe {
				*ptr_m = 0
			}
		}
	}
	word_idx := u32(id) >> 5
	clear_mask := u64(0x3) << ((u32(id) & 31) * 2)
	if st.shared {
		if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.sig_tp_var_bits.committed_items)) {
			return
		}
		ptr := unsafe { &st.sig_tp_var_bits.base[word_idx] }
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			if (cur & clear_mask) == 0 {
				return
			}
			if mem.atomic_cas_acq_rel_u64(ptr, cur, cur & ~clear_mask) {
				return
			}
		}
	}
	if _unlikely_(u64(word_idx) >= st.sig_tp_var_bits.committed_items) {
		return
	}
	unsafe {
		st.sig_tp_var_bits.base[word_idx] &= ~clear_mask
	}
}

// Persistent wait-free u64 type-parameter masks per TypeId / SignatureId (0 = unset).
@[inline]
pub fn (st &TypeStore) get_tp_mask_shared(id mem.TypeId) u64 {
	if _unlikely_(id == mem.nil_type_id) {
		return 0
	}
	idx := u64(id)
	if _unlikely_(idx >= mem.atomic_load_acq_u64(&st.tp_mask_slab.committed_items)) {
		return 0
	}
	return mem.atomic_load_rlx_u64(unsafe { &st.tp_mask_slab.base[idx] })
}

@[noinline]
pub fn (mut st TypeStore) set_tp_mask_shared(id mem.TypeId, mask u64) {
	if _unlikely_(id == mem.nil_type_id || mask == 0) {
		return
	}
	idx := u64(id)
	if _unlikely_(idx >= st.tp_mask_slab.reserve_items) {
		return
	}
	if _unlikely_(idx >= mem.atomic_load_acq_u64(&st.tp_mask_slab.committed_items)) {
		st.tp_mask_slab.ensure_committed_sync(idx + 1)
	}
	ptr := unsafe { &st.tp_mask_slab.base[idx] }
	if st.shared {
		if mem.atomic_load_rlx_u64(ptr) == 0 {
			mem.atomic_store_rlx_u64(ptr, mask)
		}
		return
	}
	unsafe {
		*ptr = mask
	}
}

@[inline]
pub fn (st &TypeStore) get_sig_tp_mask_shared(id mem.SignatureId) u64 {
	if _unlikely_(id == mem.nil_signature_id) {
		return 0
	}
	idx := u64(id)
	if _unlikely_(idx >= mem.atomic_load_acq_u64(&st.sig_tp_mask_slab.committed_items)) {
		return 0
	}
	return mem.atomic_load_rlx_u64(unsafe { &st.sig_tp_mask_slab.base[idx] })
}

@[noinline]
pub fn (mut st TypeStore) set_sig_tp_mask_shared(id mem.SignatureId, mask u64) {
	if _unlikely_(id == mem.nil_signature_id || mask == 0) {
		return
	}
	idx := u64(id)
	if _unlikely_(idx >= st.sig_tp_mask_slab.reserve_items) {
		return
	}
	if _unlikely_(idx >= mem.atomic_load_acq_u64(&st.sig_tp_mask_slab.committed_items)) {
		st.sig_tp_mask_slab.ensure_committed_sync(idx + 1)
	}
	ptr := unsafe { &st.sig_tp_mask_slab.base[idx] }
	if st.shared {
		if mem.atomic_load_rlx_u64(ptr) == 0 {
			mem.atomic_store_rlx_u64(ptr, mask)
		}
		return
	}
	unsafe {
		*ptr = mask
	}
}

// 2-bit per-file_id atomic cache for compute_bf_has_mod_decls (0 = unknown, 1 = false, 2 = true).
@[inline]
pub fn (st &TypeStore) get_bf_has_mod_decls_cached(file_id u32) u8 {
	if _unlikely_(file_id == 0) {
		return 0
	}
	word_idx := u64(file_id >> 5)
	if _unlikely_(word_idx >= mem.atomic_load_acq_u64(&st.bf_has_mod_bits.committed_items)) {
		return 0
	}
	w := mem.atomic_load_rlx_u64(unsafe { &st.bf_has_mod_bits.base[word_idx] })
	return u8((w >> ((file_id & 31) << 1)) & 3)
}

@[noinline]
pub fn (mut st TypeStore) set_bf_has_mod_decls_cached(file_id u32, has_mod bool) {
	if _unlikely_(file_id == 0) {
		return
	}
	word_idx := u64(file_id >> 5)
	if _unlikely_(word_idx >= st.bf_has_mod_bits.reserve_items) {
		return
	}
	if _unlikely_(word_idx >= mem.atomic_load_acq_u64(&st.bf_has_mod_bits.committed_items)) {
		st.bf_has_mod_bits.ensure_committed_sync(word_idx + 1)
	}
	sh := (file_id & 31) << 1
	mask := u64(3) << sh
	val := u64(if has_mod { 2 } else { 1 }) << sh
	ptr := unsafe { &st.bf_has_mod_bits.base[word_idx] }
	if st.shared {
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			if (cur & mask) != 0 {
				return
			}
			if mem.atomic_cas_acq_rel_u64(ptr, cur, cur | val) {
				return
			}
		}
	}
	unsafe {
		*ptr = (*ptr & ~mask) | val
	}
}

@[inline]
pub fn (st &TypeStore) has_this_type(id mem.TypeId) bool {
	if _unlikely_(id == mem.nil_type_id) {
		return false
	}
	if mem.atomic_load_rlx_u64(&st.has_this_count) == 0 {
		return false
	}
	word_idx := u32(id) >> 6
	if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.has_this_type_bits.committed_items)) {
		return false
	}
	w := mem.atomic_load_acq_u64(unsafe { &st.has_this_type_bits.base[word_idx] })
	return (w & (u64(1) << (u32(id) & 63))) != 0
}

@[noinline]
pub fn (mut st TypeStore) set_has_this_type(id mem.TypeId) {
	if _unlikely_(id == mem.nil_type_id) {
		return
	}
	word_idx := u32(id) >> 6
	mask := u64(1) << (u32(id) & 63)
	if st.shared {
		if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.has_this_type_bits.committed_items)) {
			st.has_this_type_bits.ensure_committed_sync(u64(word_idx) + 1)
		}
		ptr := unsafe { &st.has_this_type_bits.base[word_idx] }
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			if (cur & mask) != 0 {
				return
			}
			if mem.atomic_cas_acq_rel_u64(ptr, cur, cur | mask) {
				mem.atomic_fetch_add_rlx_u64(&st.has_this_count, 1)
				return
			}
		}
	}
	if _unlikely_(u64(word_idx) >= st.has_this_type_bits.committed_items) {
		st.has_this_type_bits.ensure_committed_sync(u64(word_idx) + 1)
	}
	unsafe {
		if (st.has_this_type_bits.base[word_idx] & mask) == 0 {
			st.has_this_type_bits.base[word_idx] |= mask
			st.has_this_count++
		}
	}
}

@[inline]
fn (st &TypeStore) get_sig_member_id(sig mem.SignatureId) u32 {
	if _unlikely_(sig == mem.nil_signature_id) {
		return 0
	}
	word_idx := u32(sig) >> 1
	shift := (u32(sig) & 1) * 32
	if st.shared {
		if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.sig_members_by_sig.committed_items)) {
			return 0
		}
		w := mem.atomic_load_acq_u64(unsafe { &st.sig_members_by_sig.base[word_idx] })
		return u32(w >> shift)
	}
	if _unlikely_(u64(word_idx) >= st.sig_members_by_sig.committed_items) {
		return 0
	}
	return u32(unsafe { st.sig_members_by_sig.base[word_idx] } >> shift)
}

@[noinline]
fn (mut st TypeStore) set_sig_member_id_if_empty(sig mem.SignatureId, mid u32) u32 {
	word_idx := u32(sig) >> 1
	shift := (u32(sig) & 1) * 32
	val_shifted := u64(mid) << shift
	if st.shared {
		if _unlikely_(u64(word_idx) >= mem.atomic_load_acq_u64(&st.sig_members_by_sig.committed_items)) {
			st.sig_members_by_sig.ensure_committed_sync(u64(word_idx) + 1)
		}
		ptr := unsafe { &st.sig_members_by_sig.base[word_idx] }
		for {
			cur := mem.atomic_load_acq_u64(ptr)
			existing := u32(cur >> shift)
			if _unlikely_(existing != 0) {
				return existing
			}
			if mem.atomic_cas_acq_rel_u64(ptr, cur, cur | val_shifted) {
				return mid
			}
		}
	}
	if _unlikely_(u64(word_idx) >= st.sig_members_by_sig.committed_items) {
		st.sig_members_by_sig.ensure_committed_sync(u64(word_idx) + 1)
	}
	cur := unsafe { st.sig_members_by_sig.base[word_idx] }
	existing := u32(cur >> shift)
	if _unlikely_(existing != 0) {
		return existing
	}
	unsafe {
		st.sig_members_by_sig.base[word_idx] = cur | val_shifted
	}
	return mid
}

@[noinline]
fn (mut st TypeStore) publish_single_call_sig_member_fresh(id mem.TypeId, sig mem.SignatureId) &ResolvedMembers {
	if sig != mem.nil_signature_id {
		existing := st.get_sig_member_id(sig)
		if existing != 0 {
			winner := st.set_members_id_if_empty(id, existing)
			return st.members.get_unchecked(winner)
		}
		cs_st := st.sig_lists.alloc_one(u32(sig))
		mid := st.members.alloc_slot_id()
		mut rm := unsafe { &st.members.base[mid] }
		rm.call_sigs_start = cs_st
		rm.call_sigs_len = 1
		canon := st.set_sig_member_id_if_empty(sig, mid)
		winner := st.set_members_id_if_empty(id, canon)
		return st.members.get_unchecked(winner)
	}
	cs_st := st.sig_lists.alloc_one(u32(sig))
	mid := st.members.alloc_slot_id()
	mut rm := unsafe { &st.members.base[mid] }
	rm.call_sigs_start = cs_st
	rm.call_sigs_len = 1
	winner := st.set_members_id_if_empty(id, mid)
	return st.members.get_unchecked(winner)
}

pub fn (mut st TypeStore) publish_single_call_sig_member(id mem.TypeId, sig mem.SignatureId) &ResolvedMembers {
	mid0 := st.get_members_id(id)
	if _unlikely_(mid0 != 0) {
		return st.members.get_unchecked(mid0)
	}
	return st.publish_single_call_sig_member_fresh(id, sig)
}

@[noalloc]
pub fn (st &TypeStore) shared_members_cache_bytes() u64 {
	return if !isnil(st.fast_members_cache) { st.fast_members_cache.alloc_bytes() } else { u64(0) }
}

@[noalloc]
pub fn (st &TypeStore) fast_pair_union_cache_bytes() u64 {
	return if !isnil(st.fast_pair_union_cache) {
		st.fast_pair_union_cache.alloc_bytes()
	} else {
		u64(0)
	}
}

@[noalloc]
pub fn (st &TypeStore) fast_pair_isect_cache_bytes() u64 {
	return if !isnil(st.fast_pair_isect_cache) {
		st.fast_pair_isect_cache.alloc_bytes()
	} else {
		u64(0)
	}
}

@[direct_array_access]
pub fn (mut st TypeStore) publish_members(id mem.TypeId, props []PropertyInfo, call_sigs []mem.SignatureId, ctor_sigs []mem.SignatureId, indices []IndexInfo) &ResolvedMembers {
	props_ptr := if props.len > 0 { &props[0] } else { unsafe { &PropertyInfo(nil) } }
	calls_ptr := if call_sigs.len > 0 { &call_sigs[0] } else { unsafe { &mem.SignatureId(nil) } }
	ctors_ptr := if ctor_sigs.len > 0 { &ctor_sigs[0] } else { unsafe { &mem.SignatureId(nil) } }
	idx_ptr := if indices.len > 0 { &indices[0] } else { unsafe { &IndexInfo(nil) } }
	return st.publish_members_raw(id, props_ptr, props.len, calls_ptr, call_sigs.len,
		ctors_ptr, ctor_sigs.len, idx_ptr, indices.len)
}

@[noinline]
fn (mut st TypeStore) publish_single_prop_member_miss(id mem.TypeId, p0 &PropertyInfo, h u64, fh u64) &ResolvedMembers {
	st.fast_members_cache.prefetch_write_hashed(fh)
	p_st := st.props.alloc_slot_id()
	unsafe {
		st.props.base[p_st] = *p0
	}
	mid := st.members.alloc_slot_id()
	mut rm := unsafe { &st.members.base[mid] }
	rm.props_start = p_st
	rm.props_len = 1
	rm.has_required_prop = !p0.is_optional()
	st.fast_members_cache.put_hashed(h, fh, mid)
	winner := st.set_members_id_if_empty(id, mid)
	return st.members.get_unchecked(winner)
}

@[noinline]
fn (mut st TypeStore) publish_single_prop_member_fresh(id mem.TypeId, p0 &PropertyInfo) &ResolvedMembers {
	if st.shared && !isnil(st.fast_members_cache) {
		mut h := u64(0x9e37_79b9_7f4a_7c15) ^ (u64(1) << 32)
		h ^= (u64(p0.name_atom) << 32) | u64(p0.prop_type)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(p0.decl_file_and_flags) << 32) | u64(p0.aux_id)
		h ^= u64(p0.symbol)
		h ^= h >> 31
		if h <= 1 {
			h ^= u64(0x9e37_79b9_7f4a_7c15)
		}
		fh := fast_pair_hash(h)
		if cached_mid := st.fast_members_cache.get_with_hash(h, fh) {
			rm := st.members.get_unchecked(cached_mid)
			if rm.props_len == 1 && rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0
				&& rm.indices_len == 0 {
				a := st.props.get_unchecked(rm.props_start)
				if a.name_atom == p0.name_atom && a.prop_type == p0.prop_type
					&& a.decl_file_and_flags == p0.decl_file_and_flags
					&& a.symbol == p0.symbol && a.aux_id == p0.aux_id {
					winner := st.set_members_id_if_empty(id, cached_mid)
					return st.members.get_unchecked(winner)
				}
			}
		}
		return st.publish_single_prop_member_miss(id, p0, h, fh)
	}
	mid := unsafe {
		st.find_or_alloc_members_raw(p0, 1, unsafe { nil }, 0, unsafe { nil }, 0, unsafe { nil },
			0)
	}
	winner := st.set_members_id_if_empty(id, mid)
	return st.members.get_unchecked(winner)
}

pub fn (mut st TypeStore) publish_single_prop_member(id mem.TypeId, p0 PropertyInfo) &ResolvedMembers {
	mid0 := st.get_members_id(id)
	if _unlikely_(mid0 != 0) {
		return st.members.get_unchecked(mid0)
	}
	return st.publish_single_prop_member_fresh(id, &p0)
}

@[direct_array_access; noinline; unsafe]
fn (mut st TypeStore) publish_small_props_member_miss(id mem.TypeId, props_ptr &PropertyInfo, props_len u32, h u64, fh u64) &ResolvedMembers {
	st.fast_members_cache.prefetch_write_hashed(fh)
	mut has_req := false
	for i in 0 .. int(props_len) {
		if !unsafe { props_ptr[i].is_optional() } {
			has_req = true
			break
		}
	}
	p_st, p_ln := unsafe { st.props.alloc_slice_raw(props_ptr, int(props_len)) }
	mid := st.members.alloc_slot_id()
	mut rm := unsafe { &st.members.base[mid] }
	rm.props_start = p_st
	rm.props_len = p_ln
	rm.has_required_prop = has_req
	st.fast_members_cache.put_hashed(h, fh, mid)
	winner := st.set_members_id_if_empty(id, mid)
	return st.members.get_unchecked(winner)
}

@[direct_array_access; noinline; unsafe]
fn (mut st TypeStore) publish_small_props_member_fresh(id mem.TypeId, props_ptr &PropertyInfo, props_len u32) &ResolvedMembers {
	if st.shared && !isnil(st.fast_members_cache) {
		h := unsafe {
			hash_members_raw(props_ptr, props_len, unsafe { nil }, 0, unsafe { nil },
				0, unsafe { nil }, 0)
		}
		fh := fast_pair_hash(h)
		if cached_mid := st.fast_members_cache.get_with_hash(h, fh) {
			rm := st.members.get_unchecked(cached_mid)
			if rm.props_len == props_len && rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0
				&& rm.indices_len == 0 {
				p_view := st.props.view_ptr(rm.props_start, props_len)
				if !isnil(p_view) {
					mut diff := u32(0)
					for i in 0 .. int(props_len) {
						a := unsafe { &p_view[i] }
						b := unsafe { &props_ptr[i] }
						diff |= (a.name_atom ^ b.name_atom) | (a.prop_type ^ b.prop_type) | (a.decl_file_and_flags ^ b.decl_file_and_flags) | (a.symbol ^ b.symbol) | (a.aux_id ^ b.aux_id)
					}
					if diff == 0 {
						winner := st.set_members_id_if_empty(id, cached_mid)
						return st.members.get_unchecked(winner)
					}
				}
			}
		}
		return unsafe { st.publish_small_props_member_miss(id, props_ptr, props_len, h, fh) }
	}
	mid := unsafe {
		st.find_or_alloc_members_raw(props_ptr, props_len, unsafe { nil }, 0, unsafe { nil },
			0, unsafe { nil }, 0)
	}
	winner := st.set_members_id_if_empty(id, mid)
	return st.members.get_unchecked(winner)
}

@[direct_array_access; unsafe]
pub fn (mut st TypeStore) publish_small_props_member(id mem.TypeId, props_ptr &PropertyInfo, props_len u32) &ResolvedMembers {
	mid0 := st.get_members_id(id)
	if _unlikely_(mid0 != 0) {
		return st.members.get_unchecked(mid0)
	}
	return unsafe { st.publish_small_props_member_fresh(id, props_ptr, props_len) }
}

struct StoreAnonObjCtx {
mut:
	st        &TypeStore = unsafe { nil }
	mid       u32
	eff_flags ObjectFlags
	created   bool
}

fn create_anon_obj_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreAnonObjCtx(raw) }
	ctx.created = true
	tid := ctx.st.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: ctx.eff_flags
		kind:         .object
	})
	_ = ctx.st.set_members_id_if_empty(tid, ctx.mid)
	return u32(tid)
}

@[direct_array_access; unsafe]
pub fn (mut st TypeStore) get_or_create_anon_obj_raw(eff_flags ObjectFlags, props_ptr &PropertyInfo, props_len int, calls_ptr &mem.SignatureId, calls_len int, ctors_ptr &mem.SignatureId, ctors_len int, idx_ptr &IndexInfo, idx_len int) (mem.TypeId, bool) {
	mid := unsafe {
		st.find_or_alloc_members_raw(props_ptr, u32(props_len), calls_ptr, u32(calls_len),
			ctors_ptr, u32(ctors_len), idx_ptr, u32(idx_len))
	}
	if mid != 0 {
		key := (u64(mid) << 32) | u64(eff_flags)
		if st.shared {
			if !isnil(st.shared_anon_obj_cache) {
				fh := fast_pair_hash(key)
				mut ctx := StoreAnonObjCtx{
					st:        st
					mid:       mid
					eff_flags: eff_flags
				}
				tid := mem.TypeId(st.shared_anon_obj_cache.reserve_or_get_hashed(key, fh,
					voidptr(&ctx), create_anon_obj_cb))
				return tid, ctx.created
			}
		} else {
			if existing := st.anon_obj_map.get(key) {
				return mem.TypeId(existing), false
			}
			tid := st.alloc_raw_type(TypeData{
				flags:        tf_object
				object_flags: eff_flags
				kind:         .object
			})
			_ = st.set_members_id_if_empty(tid, mid)
			st.anon_obj_map.set(key, u32(tid))
			return tid, true
		}
	}
	tid := st.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: eff_flags
		kind:         .object
	})
	_ = st.set_members_id_if_empty(tid, mid)
	return tid, true
}

pub fn (mut st TypeStore) publish_members_raw(id mem.TypeId, props_ptr &PropertyInfo, props_len int, calls_ptr &mem.SignatureId, calls_len int, ctors_ptr &mem.SignatureId, ctors_len int, idx_ptr &IndexInfo, idx_len int) &ResolvedMembers {
	mid0 := st.get_members_id(id)
	if _unlikely_(mid0 != 0) {
		return st.members.get_unchecked(mid0)
	}
	if props_len == 0 && calls_len == 0 && ctors_len == 0 && idx_len == 0 {
		winner := st.set_members_id_if_empty(id, st.empty_members_id)
		return st.members.get_unchecked(winner)
	}
	if props_len == 0 && calls_len == 1 && ctors_len == 0 && idx_len == 0 {
		return st.publish_single_call_sig_member_fresh(id, unsafe { calls_ptr[0] })
	}
	if props_len == 1 && calls_len == 0 && ctors_len == 0 && idx_len == 0 {
		return unsafe { st.publish_single_prop_member_fresh(id, props_ptr) }
	}
	if props_len >= 2 && props_len <= 4 && calls_len == 0 && ctors_len == 0 && idx_len == 0 {
		return unsafe { st.publish_small_props_member_fresh(id, props_ptr, u32(props_len)) }
	}
	mid := unsafe {
		st.find_or_alloc_members_raw(props_ptr, u32(props_len), calls_ptr, u32(calls_len),
			ctors_ptr, u32(ctors_len), idx_ptr, u32(idx_len))
	}
	winner := st.set_members_id_if_empty(id, mid)
	return st.members.get_unchecked(winner)
}

// ── Literal Type Interning ────────────────────────────────────────────────────

pub fn (mut st TypeStore) get_string_literal_type(value string, fresh bool) mem.TypeId {
	mut a := unsafe { st.atoms }
	atom := a.intern(value)
	return st.get_string_literal_type_atom(atom, fresh)
}

struct StoreAtomLitCtx {
mut:
	st    &TypeStore = unsafe { nil }
	atom  mem.AtomId
	reg   mem.TypeId
	fresh bool
}

struct StoreNumLitCtx {
mut:
	st    &TypeStore = unsafe { nil }
	val   f64
	reg   mem.TypeId
	fresh bool
}

struct StoreU32PairCtx {
mut:
	st &TypeStore = unsafe { nil }
	a  u32
	b  u32
}

struct StoreTypeListCtx {
mut:
	st     &TypeStore = unsafe { nil }
	items  []mem.TypeId
	origin mem.TypeId
}

struct StoreMapperCtx {
mut:
	st         &TypeStore = unsafe { nil }
	sources    []mem.TypeId
	targets    []mem.TypeId
	n          int
	created_id u32
}

struct StoreTupleCtx {
mut:
	st          &TypeStore = unsafe { nil }
	elems       []TupleElementInfo
	is_readonly bool
	target      mem.TypeId
	min_len     u32
	fixed_len   u32
	combined    ElementFlags
}

fn create_str_lit_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreAtomLitCtx(raw) }
	if ctx.fresh {
		return ctx.st.types.alloc_one(TypeData{
			flags:        tf_string_literal
			object_flags: of_fresh_literal
			kind:         .literal
			literal_kind: .string
			scalar0:      u32(ctx.atom)
			type0:        ctx.reg
		})
	}
	return ctx.st.types.alloc_one(TypeData{
		flags:        tf_string_literal
		kind:         .literal
		literal_kind: .string
		scalar0:      u32(ctx.atom)
	})
}

@[noinline]
fn (mut st TypeStore) ensure_shared_pair_map_slot(slot &&mem.SharedPairMap) &mem.SharedPairMap {
	st.types.mu.lock()
	mut m := unsafe { *slot }
	if isnil(m) {
		m = mem.new_shared_pair_map_with_cap(16)
		mem.atomic_store_rel_u64(unsafe { &u64(slot) }, u64(m))
	}
	st.types.mu.unlock()
	return m
}

@[noinline]
fn (mut st TypeStore) ensure_shared_handle_set_slot(slot &&mem.SharedHandleSet) &mem.SharedHandleSet {
	st.types.mu.lock()
	mut m := unsafe { *slot }
	if isnil(m) {
		m = mem.new_shared_handle_set_with_cap(16)
		mem.atomic_store_rel_u64(unsafe { &u64(slot) }, u64(m))
	}
	st.types.mu.unlock()
	return m
}

pub fn (mut st TypeStore) get_string_literal_type_atom(atom mem.AtomId, fresh bool) mem.TypeId {
	if st.shared {
		key := u64(atom)
		if fresh {
			mut f_map := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_fresh_str_lit_map)))) }
			if _unlikely_(isnil(f_map)) {
				f_map = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_fresh_str_lit_map) })
			}
			if existing := f_map.get(key) {
				return mem.TypeId(existing)
			}
			reg := st.get_string_literal_type_atom(atom, false)
			mut ctx := StoreAtomLitCtx{
				st:    unsafe { st }
				atom:  atom
				reg:   reg
				fresh: true
			}
			return mem.TypeId(f_map.reserve_or_get(key, voidptr(&ctx), create_str_lit_cb))
		} else {
			mut ctx := StoreAtomLitCtx{
				st:    unsafe { st }
				atom:  atom
				fresh: false
			}
			return mem.TypeId(st.shared_str_lit_map.reserve_or_get(key, voidptr(&ctx),
				create_str_lit_cb))
		}
	}
	if fresh {
		if existing := st.fresh_str_lit_map.get(u32(atom)) {
			return mem.TypeId(existing)
		}
		reg := st.get_string_literal_type_atom(atom, false)
		tid := mem.TypeId(st.types.alloc_one(TypeData{
			flags:        tf_string_literal
			object_flags: of_fresh_literal
			kind:         .literal
			literal_kind: .string
			scalar0:      u32(atom)
			type0:        reg
		}))
		st.fresh_str_lit_map.set(u32(atom), u32(tid))
		return tid
	}
	if existing := st.str_lit_map.get(u32(atom)) {
		return mem.TypeId(existing)
	}
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_string_literal
		kind:         .literal
		literal_kind: .string
		scalar0:      u32(atom)
	}))
	st.str_lit_map.set(u32(atom), u32(tid))
	return tid
}

@[inline]
fn f64_key(v f64) u64 {
	// Normalize -0.0 to +0.0 per JS equality
	nv := if v == 0.0 { 0.0 } else { v }
	mut bits := u64(0)
	unsafe {
		C.memcpy(&bits, &nv, 8)
	}
	return bits
}

fn create_num_lit_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreNumLitCtx(raw) }
	bits := f64_to_bits(ctx.val)
	if ctx.fresh {
		return ctx.st.types.alloc_one(TypeData{
			flags:        tf_number_literal
			object_flags: of_fresh_literal
			kind:         .literal
			literal_kind: .number
			scalar0:      u32(bits)
			scalar1:      u32(bits >> 32)
			type0:        ctx.reg
		})
	}
	return ctx.st.types.alloc_one(TypeData{
		flags:        tf_number_literal
		kind:         .literal
		literal_kind: .number
		scalar0:      u32(bits)
		scalar1:      u32(bits >> 32)
	})
}

pub fn (mut st TypeStore) get_number_literal_type(val f64, fresh bool) mem.TypeId {
	nv := if val == 0.0 { 0.0 } else { val }
	key := f64_key(nv)
	if st.shared {
		if fresh {
			mut fn_map := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_fresh_num_lit_map)))) }
			if _unlikely_(isnil(fn_map)) {
				fn_map = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_fresh_num_lit_map) })
			}
			if existing := fn_map.get(key) {
				return mem.TypeId(existing)
			}
			reg := st.get_number_literal_type(nv, false)
			mut ctx := StoreNumLitCtx{
				st:    unsafe { st }
				val:   nv
				reg:   reg
				fresh: true
			}
			return mem.TypeId(fn_map.reserve_or_get(key, voidptr(&ctx), create_num_lit_cb))
		}
		mut ctx := StoreNumLitCtx{
			st:    unsafe { st }
			val:   nv
			fresh: false
		}
		return mem.TypeId(st.shared_num_lit_map.reserve_or_get(key, voidptr(&ctx),
			create_num_lit_cb))
	}
	bits := key
	if fresh {
		if existing := st.fresh_num_lit_map.get(key) {
			return existing
		}
		reg := st.get_number_literal_type(nv, false)
		tid := mem.TypeId(st.types.alloc_one(TypeData{
			flags:        tf_number_literal
			object_flags: of_fresh_literal
			kind:         .literal
			literal_kind: .number
			scalar0:      u32(bits)
			scalar1:      u32(bits >> 32)
			type0:        reg
		}))
		st.fresh_num_lit_map.set(key, tid)
		return tid
	}
	if existing := st.num_lit_map.get(key) {
		return existing
	}
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_number_literal
		kind:         .literal
		literal_kind: .number
		scalar0:      u32(bits)
		scalar1:      u32(bits >> 32)
	}))
	st.num_lit_map.set(key, tid)
	return tid
}

fn create_bigint_lit_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreAtomLitCtx(raw) }
	return ctx.st.types.alloc_one(TypeData{
		flags:        tf_big_int_literal
		object_flags: if ctx.fresh { of_fresh_literal } else { of_none }
		kind:         .literal
		literal_kind: .big_int
		scalar0:      u32(ctx.atom)
	})
}

pub fn (mut st TypeStore) get_big_int_literal_type(val scanner.PseudoBigInt, fresh bool) mem.TypeId {
	s := val.str()
	mut a := unsafe { st.atoms }
	atom := a.intern(s)
	key := (u64(atom) << 1) | u64(if fresh { 1 } else { 0 })
	if st.shared {
		mut bi_map := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_bigint_lit_map)))) }
		if _unlikely_(isnil(bi_map)) {
			bi_map = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_bigint_lit_map) })
		}
		if existing := bi_map.get(key) {
			return mem.TypeId(existing)
		}
		mut ctx := StoreAtomLitCtx{
			st:    unsafe { st }
			atom:  atom
			fresh: fresh
		}
		return mem.TypeId(bi_map.reserve_or_get(key, voidptr(&ctx), create_bigint_lit_cb))
	}
	if existing := st.bigint_lit_map.get(key) {
		return existing
	}
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_big_int_literal
		object_flags: if fresh { of_fresh_literal } else { of_none }
		kind:         .literal
		literal_kind: .big_int
		scalar0:      u32(atom)
	}))
	st.bigint_lit_map.set(key, tid)
	return tid
}

pub fn (mut st TypeStore) get_regular_type_of_literal_type(id mem.TypeId) mem.TypeId {
	t := st.get(id)
	if (t.object_flags & of_fresh_literal) != 0 && t.type0 != mem.nil_type_id {
		return t.type0
	}
	return id
}

pub fn (mut st TypeStore) get_fresh_type_of_literal_type(id mem.TypeId) mem.TypeId {
	t := st.get(id)
	if t.kind != .literal || (t.object_flags & of_fresh_literal) != 0 {
		return id
	}
	return match t.literal_kind {
		.string { st.get_string_literal_type_atom(mem.AtomId(t.scalar0), true) }
		.number { st.get_number_literal_type(t.f64_val(), true) }
		.boolean {
			if t.scalar0 != 0 { st.true_type } else { st.false_type }
		}
		else { id }
	}
}

pub fn (mut st TypeStore) get_widened_literal_type(id mem.TypeId) mem.TypeId {
	t := st.get(id)
	if t.kind == .literal && (t.object_flags & of_fresh_literal) != 0 {
		return match t.literal_kind {
			.string { st.string_type }
			.number { st.number_type }
			.boolean { st.boolean_type }
			.big_int { st.big_int_type }
			else { id }
		}
	}
	if t.kind == .literal && t.literal_kind == .enum_literal && t.type1 != mem.nil_type_id {
		return t.type1
	}
	return id
}

// ── Compound Type Interning ───────────────────────────────────────────────────

@[direct_array_access; inline; noalloc]
fn hash_type_list(types []mem.TypeId) u64 {
	if types.len == 1 {
		mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(1)
		h ^= u64(types[0])
		h *= u64(0xbf58_476d_1ce4_e5b9)
		return h ^ (h >> 31)
	}
	if types.len == 2 {
		mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(2)
		h ^= (u64(types[0]) << 32) | u64(types[1])
		h *= u64(0xbf58_476d_1ce4_e5b9)
		return h ^ (h >> 31)
	}
	if types.len == 3 {
		mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(3)
		h ^= (u64(types[0]) << 32) | u64(types[1])
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= u64(types[2])
		h *= u64(0x94d0_49bb_1331_11eb)
		return h ^ (h >> 31)
	}
	if types.len == 4 {
		mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(4)
		h ^= (u64(types[0]) << 32) | u64(types[1])
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(types[2]) << 32) | u64(types[3])
		h *= u64(0x94d0_49bb_1331_11eb)
		return h ^ (h >> 31)
	}
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(types.len)
	for t in types {
		h ^= u64(t) + 0x9e37_79b9_7f4a_7c15 + (h << 6) + (h >> 2)
		h *= u64(0xbf58_476d_1ce4_e5b9)
	}
	return h ^ (h >> 31)
}

@[inline; noalloc]
pub fn (st &TypeStore) has_noinfer_types() bool {
	return mem.atomic_load_rlx_u64(&st.has_noinfer_flag) != 0
}

@[inline]
pub fn (st &TypeStore) get_dts_node_type(file_id mem.FileId, node_id mem.NodeId) ?mem.TypeId {
	if isnil(st.shared_dts_node_types) || node_id == mem.nil_node_id {
		return none
	}
	if v := st.shared_dts_node_types.get((u64(file_id) << 32) | u64(node_id)) {
		return mem.TypeId(v)
	}
	return none
}

@[inline]
pub fn (mut st TypeStore) insert_dts_node_type(file_id mem.FileId, node_id mem.NodeId, ty mem.TypeId) mem.TypeId {
	if isnil(st.shared_dts_node_types) || node_id == mem.nil_node_id {
		return ty
	}
	return mem.TypeId(st.shared_dts_node_types.insert_or_get((u64(file_id) << 32) | u64(node_id),
		u32(ty)))
}

@[noalloc]
pub fn (st &TypeStore) shared_dts_node_types_bytes() u64 {
	return if !isnil(st.shared_dts_node_types) {
		st.shared_dts_node_types.alloc_bytes()
	} else {
		u64(0)
	}
}

pub fn (st &TypeStore) shared_dts_node_types_count() u64 {
	return if !isnil(st.shared_dts_node_types) {
		st.shared_dts_node_types.count()
	} else {
		u64(0)
	}
}

@[inline]
pub fn (mut st TypeStore) alloc_raw_type(td TypeData) mem.TypeId {
	if _unlikely_((td.object_flags & of_noinfer) != 0) {
		mem.atomic_store_rel_u64(&st.has_noinfer_flag, 1)
	}
	return mem.TypeId(st.types.alloc_one(td))
}

@[inline]
pub fn (st &TypeStore) is_sig_concrete_type(m mem.TypeId) bool {
	if m == mem.nil_type_id {
		return true
	}
	if m == st.resolving_type || m == st.error_type || m == st.wildcard_type || m == st.auto_type {
		return false
	}
	d := st.types.get(u32(m))
	if (d.flags & (tf_string | tf_number | tf_boolean | tf_void | tf_undefined | tf_null | tf_never | tf_unknown | tf_big_int | tf_es_symbol | tf_any | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	if d.kind == .interface || (d.object_flags & (of_class | of_alias_target)) != 0 {
		return false
	}
	ib := d.extra_u8 >> 4
	b := if ib != 0 { ib } else { st.get_tp_var_bits_side(m) }
	return (b & 0xf) == 5
}

@[direct_array_access; inline]
fn (st &TypeStore) stamp_sig_no_free_tv(mut sig SignatureData, has_pred bool, pred TypePredicate) {
	sig.sig_bits &= ~sig_bit_no_free_tv
	if sig.type_params_len == 0 && sig.resolved_ret_type != mem.nil_type_id
		&& (sig.sig_bits & sig_bit_lazy_shell) == 0 && sig.params_len <= 8
		&& st.is_sig_concrete_type(sig.resolved_ret_type)
		&& st.is_sig_concrete_type(sig.this_param_type)
		&& (!has_pred || st.is_sig_concrete_type(pred.target_type)) {
		if sig.params_len > 0 {
			p_ptr := unsafe { &st.sig_params.base[sig.params_start] }
			for i in 0 .. sig.params_len {
				pt := unsafe { p_ptr[i].param_type }
				if pt == mem.nil_type_id || !st.is_sig_concrete_type(pt) {
					return
				}
			}
		}
		sig.sig_bits |= sig_bit_no_free_tv
	}
}

pub fn (mut st TypeStore) alloc_signature(sig_in SignatureData) mem.SignatureId {
	mut sig := sig_in
	st.stamp_sig_no_free_tv(mut sig, false, TypePredicate{})
	return mem.SignatureId(st.signatures.alloc_one(sig))
}

pub fn (mut st TypeStore) alloc_signature_with_pred(sig_in SignatureData, has_pred bool, pred TypePredicate) mem.SignatureId {
	mut sig := sig_in
	if has_pred {
		sig.sig_bits |= sig_bit_has_predicate
	}
	st.stamp_sig_no_free_tv(mut sig, has_pred, pred)
	sid := mem.SignatureId(st.signatures.alloc_one(sig))
	if has_pred {
		pid := st.sig_predicates.alloc_one(pred)
		if st.shared {
			mut sp_map := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_sig_pred_map)))) }
			if _unlikely_(isnil(sp_map)) {
				sp_map = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_sig_pred_map) })
			}
			sp_map.insert_or_get(u64(sid), pid)
		} else {
			st.sig_pred_map.set(u64(sid), pid)
		}
	}
	return sid
}

@[inline]
pub fn (st &TypeStore) sig_predicate(id mem.SignatureId) TypePredicate {
	if id == mem.nil_signature_id {
		return TypePredicate{}
	}
	s := st.signatures.get(u32(id))
	if (s.sig_bits & sig_bit_has_predicate) == 0 {
		return TypePredicate{}
	}
	if st.shared {
		sp_map := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_sig_pred_map)))) }
		if !isnil(sp_map) {
			if pid := sp_map.get(u64(id)) {
				return *st.sig_predicates.get(pid)
			}
		}
	} else {
		if pid := st.sig_pred_map.get(u64(id)) {
			return *st.sig_predicates.get(pid)
		}
	}
	return TypePredicate{}
}

@[inline]
pub fn (mut st TypeStore) make_prop(name mem.AtomId, symbol GlobalSymbolId, prop_type mem.TypeId, write_type mem.TypeId, pflags u8, decl_file mem.FileId, decl_node mem.NodeId) PropertyInfo {
	if write_type == mem.nil_type_id || write_type == prop_type {
		return make_simple_prop(name, symbol, prop_type, pflags, decl_file, decl_node)
	}
	eid := st.prop_extras.alloc_one(PropWriteExtra{
		write_type: write_type
		decl_node:  decl_node
	})
	return PropertyInfo{
		name_atom:           name
		symbol:              symbol
		prop_type:           prop_type
		decl_file_and_flags: (u32(pflags | prop_flag_has_write) << 24) | (u32(decl_file) & u32(0x00ff_ffff))
		aux_id:              eid
	}
}

@[inline]
pub fn (st &TypeStore) prop_write_type(p PropertyInfo) mem.TypeId {
	if (p.decl_file_and_flags & (u32(prop_flag_has_write) << 24)) == 0 {
		return p.prop_type
	}
	return st.prop_extras.get(p.aux_id).write_type
}

@[inline]
pub fn (st &TypeStore) prop_decl_node(p PropertyInfo) mem.NodeId {
	if (p.decl_file_and_flags & (u32(prop_flag_has_write) << 24)) == 0 {
		return mem.NodeId(p.aux_id)
	}
	return st.prop_extras.get(p.aux_id).decl_node
}

@[inline]
pub fn (mut st TypeStore) with_prop_write_type(p PropertyInfo, write_type mem.TypeId) PropertyInfo {
	return st.with_prop_types(p, p.prop_type, write_type)
}

@[noinline]
fn (mut st TypeStore) with_prop_types_write_slow(p PropertyInfo, prop_type mem.TypeId, write_type mem.TypeId) PropertyInfo {
	if write_type == mem.nil_type_id || write_type == prop_type {
		dn := st.prop_decl_node(p)
		mut out := p
		out.prop_type = prop_type
		out.decl_file_and_flags &= ~(u32(prop_flag_has_write) << 24)
		out.aux_id = u32(dn)
		return out
	}
	if p.has_write() && st.prop_extras.get(p.aux_id).write_type == write_type {
		mut out := p
		out.prop_type = prop_type
		return out
	}
	dn := st.prop_decl_node(p)
	eid := st.prop_extras.alloc_one(PropWriteExtra{
		write_type: write_type
		decl_node:  dn
	})
	mut out := p
	out.prop_type = prop_type
	out.decl_file_and_flags |= u32(prop_flag_has_write) << 24
	out.aux_id = eid
	return out
}

@[inline]
pub fn (mut st TypeStore) with_prop_types(p PropertyInfo, prop_type mem.TypeId, write_type mem.TypeId) PropertyInfo {
	if _likely_((p.decl_file_and_flags & (u32(prop_flag_has_write) << 24)) == 0
		&& (write_type == mem.nil_type_id || write_type == prop_type)) {
		mut out := p
		out.prop_type = prop_type
		return out
	}
	return st.with_prop_types_write_slow(p, prop_type, write_type)
}

@[inline; noalloc]
fn tp_mask_bit(tp mem.TypeId) u64 {
	return u64(1) << (u32(tp) & 63)
}

@[inline]
pub fn (st &TypeStore) mapper_sources_mask(m MapperId) u64 {
	if _unlikely_(m == nil_mapper_id) {
		return u64(0)
	}
	return st.mappers.get_unchecked(u32(m)).sources_mask
}

pub fn (mut st TypeStore) alloc_mapper(md MapperData) MapperId {
	mut eff := md
	if eff.sources_mask == 0 {
		v0 := eff.val0()
		match eff.kind() {
			.simple {
				if v0 != 0 {
					eff.sources_mask = tp_mask_bit(mem.TypeId(v0))
				}
			}
			.array {
				if eff.val1 > 64 {
					eff.sources_mask = ~u64(0)
				} else if eff.val1 > 0 {
					mut mask := u64(0)
					for i in 0 .. eff.val1 {
						mask |= tp_mask_bit(st.mapper_pairs.get(v0 + i).source)
					}
					eff.sources_mask = mask
				}
			}
			.merged {
				eff.sources_mask = st.mapper_sources_mask(MapperId(v0)) | st.mapper_sources_mask(MapperId(eff.val1))
			}
			.function {
				eff.sources_mask = ~u64(0)
			}
		}
	}
	return MapperId(st.mappers.alloc_one(eff))
}

@[direct_array_access]
fn eq_array_mapper_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreMapperCtx(raw) }
	md := ctx.st.mappers.get(id)
	if md.kind() != .array || md.list_len() != u32(ctx.n) {
		return false
	}
	p_ptr := ctx.st.mapper_pairs.view_ptr(md.list_start(), u32(ctx.n))
	if isnil(p_ptr) {
		return false
	}
	for i in 0 .. ctx.n {
		pair := unsafe { p_ptr[i] }
		if pair.source != ctx.sources[i] || pair.target != ctx.targets[i] {
			return false
		}
	}
	return true
}

@[direct_array_access]
fn alloc_array_mapper_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreMapperCtx(raw) }
	n := ctx.n
	p_st := ctx.st.mapper_pairs.alloc_zeroed(n)
	dst := unsafe { &ctx.st.mapper_pairs.base[p_st] }
	mut mask := if n > 64 { ~u64(0) } else { u64(0) }
	if n <= 64 {
		for i in 0 .. n {
			s := ctx.sources[i]
			mask |= tp_mask_bit(s)
			unsafe {
				dst[i] = MapperPair{
					source: s
					target: ctx.targets[i]
				}
			}
		}
	} else {
		for i in 0 .. n {
			unsafe {
				dst[i] = MapperPair{
					source: ctx.sources[i]
					target: ctx.targets[i]
				}
			}
		}
	}
	return ctx.st.mappers.alloc_one(make_mapper_data(.array, p_st, u32(n), mask))
}

@[direct_array_access; noinline]
fn (st &TypeStore) compute_fn_tp_bits_slow(sig mem.SignatureId) u8 {
	s := st.signatures.get_unchecked(u32(sig))
	if (st.known_tp_var_mask(s.resolved_ret_type) & 5) != 5
		|| (st.known_tp_var_mask(s.this_param_type) & 5) != 5 {
		return 0
	}
	if s.params_len > 0 {
		p_ptr := unsafe { &st.sig_params.base[s.params_start] }
		for i in 0 .. s.params_len {
			if (st.known_tp_var_mask(unsafe { p_ptr[i].param_type }) & 5) != 5 {
				return 0
			}
		}
	}
	return 5
}

@[direct_array_access; inline]
fn (st &TypeStore) compute_fn_tp_bits(sig mem.SignatureId) u8 {
	s := st.signatures.get_unchecked(u32(sig))
	if (s.sig_bits & sig_bit_no_free_tv) != 0 {
		return 5
	}
	if s.type_params_len != 0 || (s.sig_bits & (sig_bit_lazy_shell | sig_bit_has_predicate)) != 0 {
		return 0
	}
	return st.compute_fn_tp_bits_slow(sig)
}

fn create_fn_type_by_sig_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreU32PairCtx(raw) }
	sig := mem.SignatureId(ctx.a)
	obj_flags := unsafe { ObjectFlags(ctx.b) }
	tp_bits := ctx.st.compute_fn_tp_bits(sig)
	tid := ctx.st.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: obj_flags | of_members_resolved | of_single_signature_type
		kind:         .object
		extra_u8:     u8(tp_bits << 4)
		scalar0:      u32(sig)
	})
	return u32(tid)
}

pub const fn_sig_inst_bit = u32(0x8000_0000)
pub const fn_sig_tid_mask = u32(0x7fff_ffff)

@[noinline]
fn (mut st TypeStore) create_fn_type_shared_miss(sig mem.SignatureId, eff_flags ObjectFlags, want_bit u32) mem.TypeId {
	idx := u32(sig)
	if u64(idx) < mem.atomic_load_rlx_u64(&st.fn_types_by_sig.committed_items) {
		w0 := mem.atomic_load_acq_u32(unsafe { &st.fn_types_by_sig.base[idx] })
		if w0 != 0 {
			if (w0 & fn_sig_inst_bit) == want_bit {
				return mem.TypeId(w0 & fn_sig_tid_mask)
			}
			return st.get_or_create_fn_type_ex(sig, eff_flags)
		}
		mem.prefetch_write(unsafe { voidptr(&st.fn_types_by_sig.base[idx]) })
	}
	tp_bits := st.compute_fn_tp_bits(sig)
	tid := mem.TypeId(st.types.alloc_one_shared(TypeData{
		flags:        tf_object
		object_flags: eff_flags | of_members_resolved | of_single_signature_type
		kind:         .object
		extra_u8:     u8(tp_bits << 4)
		scalar0:      u32(sig)
	}))
	if _unlikely_(u32(tid) == 0 || u32(tid) > fn_sig_tid_mask) {
		panic('fn_types_by_sig TypeId overflow: ${u32(tid)}')
	}
	if _unlikely_(u64(idx) >= mem.atomic_load_acq_u64(&st.fn_types_by_sig.committed_items)) {
		st.fn_types_by_sig.ensure_committed_sync(u64(idx) + 1)
	}
	ptr := unsafe { &st.fn_types_by_sig.base[idx] }
	encoded := u32(tid) | want_bit
	if mem.atomic_cas_acq_rel_u32(ptr, 0, encoded) {
		return tid
	}
	cur := mem.atomic_load_acq_u32(ptr)
	if (cur & fn_sig_inst_bit) == want_bit {
		return mem.TypeId(cur & fn_sig_tid_mask)
	}
	// Opposite flag variant won the single u32 slot; store our entry in the lazy dual map.
	key := (u64(sig) << 32) | u64(eff_flags)
	mut fm := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_fn_type_by_sig)))) }
	if _unlikely_(isnil(fm)) {
		fm = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_fn_type_by_sig) })
	}
	return mem.TypeId(fm.insert_or_get(key, u32(tid)))
}

@[noinline]
fn (mut st TypeStore) get_or_create_fn_type_dual_local(sig mem.SignatureId, eff_flags ObjectFlags) mem.TypeId {
	key := (u64(sig) << 32) | u64(eff_flags)
	if existing := st.fn_type_by_sig.get(key) {
		return existing
	}
	tp_bits := st.compute_fn_tp_bits(sig)
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_object
		object_flags: eff_flags | of_members_resolved | of_single_signature_type
		kind:         .object
		extra_u8:     u8(tp_bits << 4)
		scalar0:      u32(sig)
	}))
	st.fn_type_by_sig.set(key, tid)
	return tid
}

@[noinline]
fn (mut st TypeStore) get_or_create_fn_type_local(sig mem.SignatureId, eff_flags ObjectFlags, want_bit u32) mem.TypeId {
	idx := u32(sig)
	if u64(idx) < st.fn_types_by_sig.committed_items {
		w := unsafe { st.fn_types_by_sig.base[idx] }
		if w != 0 {
			if (w & fn_sig_inst_bit) == want_bit {
				return mem.TypeId(w & fn_sig_tid_mask)
			}
			return st.get_or_create_fn_type_dual_local(sig, eff_flags)
		}
	}
	tp_bits := st.compute_fn_tp_bits(sig)
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_object
		object_flags: eff_flags | of_members_resolved | of_single_signature_type
		kind:         .object
		extra_u8:     u8(tp_bits << 4)
		scalar0:      u32(sig)
	}))
	if _unlikely_(u32(tid) == 0 || u32(tid) > fn_sig_tid_mask) {
		panic('fn_types_by_sig TypeId overflow: ${u32(tid)}')
	}
	if _unlikely_(u64(idx) >= st.fn_types_by_sig.committed_items) {
		st.fn_types_by_sig.ensure_committed_sync(u64(idx) + 1)
	}
	unsafe {
		st.fn_types_by_sig.base[idx] = u32(tid) | want_bit
	}
	return tid
}

@[noinline]
fn (mut st TypeStore) get_or_create_fn_type_ex(sig mem.SignatureId, eff_flags ObjectFlags) mem.TypeId {
	key := (u64(sig) << 32) | u64(eff_flags)
	if st.shared {
		mut fm := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_fn_type_by_sig)))) }
		if _unlikely_(isnil(fm)) {
			fm = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_fn_type_by_sig) })
		}
		mut ctx := StoreU32PairCtx{
			st: unsafe { st }
			a:  u32(sig)
			b:  u32(eff_flags)
		}
		return mem.TypeId(fm.reserve_or_get(key, voidptr(&ctx), create_fn_type_by_sig_cb))
	}
	if existing := st.fn_type_by_sig.get(key) {
		return existing
	}
	tp_bits := st.compute_fn_tp_bits(sig)
	tid := st.alloc_raw_type(TypeData{
		flags:        tf_object
		object_flags: eff_flags | of_members_resolved
		kind:         .object
		extra_u8:     u8(tp_bits << 4)
	})
	st.publish_single_call_sig_member(tid, sig)
	st.fn_type_by_sig.set(key, tid)
	return tid
}

@[inline]
pub fn (mut st TypeStore) get_or_create_function_type(sig mem.SignatureId, obj_flags ObjectFlags) mem.TypeId {
	if _unlikely_(sig == mem.nil_signature_id) {
		return st.empty_object_type
	}
	eff_flags := obj_flags & (of_anonymous | of_instantiated)
	if _likely_(eff_flags == of_anonymous || eff_flags == (of_anonymous | of_instantiated)) {
		want_bit := if eff_flags == of_anonymous { u32(0) } else { fn_sig_inst_bit }
		if st.shared {
			idx := u32(sig)
			if u64(idx) < mem.atomic_load_acq_u64(&st.fn_types_by_sig.committed_items) {
				w := mem.atomic_load_acq_u32(unsafe { &st.fn_types_by_sig.base[idx] })
				if w != 0 && (w & fn_sig_inst_bit) == want_bit {
					return mem.TypeId(w & fn_sig_tid_mask)
				}
			}
			return st.create_fn_type_shared_miss(sig, eff_flags, want_bit)
		}
		return st.get_or_create_fn_type_local(sig, eff_flags, want_bit)
	}
	return st.get_or_create_fn_type_ex(sig, eff_flags)
}

@[noinline]
fn (mut st TypeStore) create_simple_type_mapper_local(src mem.TypeId, eff_tgt mem.TypeId, key u64) MapperId {
	if existing := st.simple_mapper_map.get(key) {
		return existing
	}
	mid := MapperId(st.mappers.alloc_one(make_mapper_data(.simple, u32(src), u32(eff_tgt),
		tp_mask_bit(src))))
	st.simple_mapper_map.set(key, mid)
	return mid
}

@[noinline]
fn (mut st TypeStore) create_simple_type_mapper_slow(src mem.TypeId, eff_tgt mem.TypeId, key u64, fh u64, start_p int) MapperId {
	if !st.shared {
		return st.create_simple_type_mapper_local(src, eff_tgt, key)
	}
	if !isnil(st.fast_simple_mapper) {
		st.fast_simple_mapper.prefetch_write_hashed(fh)
	}
	mid := st.mappers.alloc_one(make_mapper_data(.simple, u32(src), u32(eff_tgt),
		tp_mask_bit(src)))
	if !isnil(st.fast_simple_mapper) {
		return MapperId(st.fast_simple_mapper.insert_or_get_from_slot(key, fh, mid, start_p))
	}
	return MapperId(mid)
}

@[noinline]
fn (mut st TypeStore) ensure_simple_mapper_l1(lane u32) ?&SimpleMapperL1Slot {
	if lane >= max_slab_tls_lanes {
		return none
	}
	mut p := if st.shared {
		unsafe { &SimpleMapperL1Slot(voidptr(mem.atomic_load_acq_u64(&u64(&st.simple_mapper_l1[lane])))) }
	} else {
		st.simple_mapper_l1[lane]
	}
	if isnil(p) {
		p = mem.alloc_noscan_array[SimpleMapperL1Slot](simple_mapper_l1_slots)
		if st.shared {
			if !mem.atomic_cas_acq_rel_u64(unsafe { &u64(&st.simple_mapper_l1[lane]) },
				0, u64(voidptr(p))) {
				mem.free_noscan(p)
				return unsafe { &SimpleMapperL1Slot(voidptr(mem.atomic_load_acq_u64(&u64(&st.simple_mapper_l1[lane])))) }
			}
		} else {
			st.simple_mapper_l1[lane] = p
		}
	}
	return p
}

@[inline]
pub fn (mut st TypeStore) create_simple_type_mapper(src mem.TypeId, tgt mem.TypeId) MapperId {
	if src == mem.nil_type_id {
		return nil_mapper_id
	}
	eff_tgt := if tgt != mem.nil_type_id { tgt } else { st.any_type }
	if src == eff_tgt {
		return nil_mapper_id
	}
	key := (u64(src) << 32) | u64(eff_tgt)
	l1_idx := int((((key ^ (key >> 32)) * u64(0x9e37_79b9_7f4a_7c15)) >> 54) & u64(simple_mapper_l1_slots - 1))
	lane := checker_slab_lane_id()
	if _likely_(lane < max_slab_tls_lanes) {
		l1 := if st.shared {
			unsafe { &SimpleMapperL1Slot(voidptr(mem.atomic_load_rlx_u64(&u64(&st.simple_mapper_l1[lane])))) }
		} else {
			st.simple_mapper_l1[lane]
		}
		if _likely_(!isnil(l1)) {
			slot := unsafe { &l1[l1_idx] }
			if slot.key == key && slot.mid != 0 {
				return MapperId(slot.mid)
			}
		}
	}
	mut fh := u64(0)
	mut start_p := 0
	if st.shared && !isnil(st.fast_simple_mapper) {
		fh = fast_pair_hash(key)
		if existing := st.fast_simple_mapper.get_with_hash_or_slot(key, fh, mut &start_p) {
			if lane < max_slab_tls_lanes {
				if mut l1 := st.ensure_simple_mapper_l1(lane) {
					unsafe {
						l1[l1_idx] = SimpleMapperL1Slot{
							key: key
							mid: existing
						}
					}
				}
			}
			return MapperId(existing)
		}
	}
	mid := st.create_simple_type_mapper_slow(src, eff_tgt, key, fh, start_p)
	if mid != nil_mapper_id && lane < max_slab_tls_lanes {
		if mut l1 := st.ensure_simple_mapper_l1(lane) {
			unsafe {
				l1[l1_idx] = SimpleMapperL1Slot{
					key: key
					mid: u32(mid)
				}
			}
		}
	}
	return mid
}

@[noinline]
fn (mut st TypeStore) ensure_array_mapper_l1_local() &ArrayMapperL1Slot {
	mut p := st.array_mapper_l1
	if isnil(p) {
		p = mem.alloc_noscan_array[ArrayMapperL1Slot](array_mapper_l1_slots)
		st.array_mapper_l1 = p
	}
	return p
}

@[inline]
fn (mut st TypeStore) array_mapper_l1_put_local(l1_set int, h u64, mid MapperId, n int, s0 u32, t0 u32, s1 u32, t1 u32) {
	if mid != nil_mapper_id {
		mut l1 := st.ensure_array_mapper_l1_local()
		unsafe {
			base := l1_set << 1
			if l1[base].key != h || l1[base].mid != u32(mid) {
				l1[base + 1] = l1[base]
				l1[base] = ArrayMapperL1Slot{
					key: h
					mid: u32(mid)
					len: u32(n)
					s0:  s0
					t0:  t0
					s1:  s1
					t1:  t1
				}
			}
		}
	}
}

@[direct_array_access; inline]
fn (st &TypeStore) array_mapper_matches_pair(mid u32, s0 mem.TypeId, t0 mem.TypeId, s1 mem.TypeId, t1 mem.TypeId) bool {
	md := st.mappers.get_unchecked(mid)
	if md.kind() != .array || md.list_len() != 2 {
		return false
	}
	p_ptr := unsafe { &st.mapper_pairs.base[md.list_start()] }
	diff := unsafe {
		(u32(p_ptr[0].source) ^ u32(s0)) | (u32(p_ptr[0].target) ^ u32(t0)) | (u32(p_ptr[1].source) ^ u32(s1)) | (u32(p_ptr[1].target) ^ u32(t1))
	}
	return diff == 0
}

@[direct_array_access; noinline]
fn (mut st TypeStore) create_array_mapper_pair_local(h u64, s0 mem.TypeId, t0 mem.TypeId, s1 mem.TypeId, t1 mem.TypeId) MapperId {
	l1_set := int(h & u64(array_mapper_l1_sets - 1))
	l1 := st.array_mapper_l1
	if _likely_(!isnil(l1)) {
		base := l1_set << 1
		p0 := unsafe { &l1[base] }
		if p0.key == h && p0.len == 2 {
			diff := (p0.s0 ^ u32(s0)) | (p0.t0 ^ u32(t0)) | (p0.s1 ^ u32(s1)) | (p0.t1 ^ u32(t1))
			if diff == 0 {
				return MapperId(p0.mid)
			}
		}
		p1 := unsafe { &l1[base + 1] }
		if p1.key == h && p1.len == 2 {
			diff := (p1.s0 ^ u32(s0)) | (p1.t0 ^ u32(t0)) | (p1.s1 ^ u32(s1)) | (p1.t1 ^ u32(t1))
			if diff == 0 {
				hit_mid := p1.mid
				unsafe {
					tmp := *p0
					*p0 = *p1
					*p1 = tmp
				}
				return MapperId(hit_mid)
			}
		}
	}
	if st.array_mapper_map.count() > 0 {
		if existing := st.array_mapper_map.get(h) {
			if st.array_mapper_matches_pair(u32(existing), s0, t0, s1, t1) {
				st.array_mapper_l1_put_local(l1_set, h, existing, 2, u32(s0), u32(t0),
					u32(s1), u32(t1))
				return existing
			}
		}
	}
	p_st := st.mapper_pairs.alloc_zeroed(2)
	dst := unsafe { &st.mapper_pairs.base[p_st] }
	mask := tp_mask_bit(s0) | tp_mask_bit(s1)
	unsafe {
		dst[0] = MapperPair{
			source: s0
			target: t0
		}
		dst[1] = MapperPair{
			source: s1
			target: t1
		}
	}
	mid := MapperId(st.mappers.alloc_one(make_mapper_data(.array, p_st, 2, mask)))
	st.array_mapper_map.set(h, mid)
	st.array_mapper_l1_put_local(l1_set, h, mid, 2, u32(s0), u32(t0), u32(s1), u32(t1))
	return mid
}

@[direct_array_access; inline]
fn (st &TypeStore) array_mapper_matches_mid(mid u32, sources []mem.TypeId, targets []mem.TypeId, n int) bool {
	md := st.mappers.get_unchecked(mid)
	if md.kind() != .array || md.list_len() != u32(n) {
		return false
	}
	p_ptr := unsafe { &st.mapper_pairs.base[md.list_start()] }
	if n == 2 {
		diff := unsafe {
			(u32(p_ptr[0].source) ^ u32(sources[0])) | (u32(p_ptr[0].target) ^ u32(targets[0])) | (u32(p_ptr[1].source) ^ u32(sources[1])) | (u32(p_ptr[1].target) ^ u32(targets[1]))
		}
		return diff == 0
	}
	if n == 3 {
		diff := unsafe {
			(u32(p_ptr[0].source) ^ u32(sources[0])) | (u32(p_ptr[0].target) ^ u32(targets[0])) | (u32(p_ptr[1].source) ^ u32(sources[1])) | (u32(p_ptr[1].target) ^ u32(targets[1])) | (u32(p_ptr[2].source) ^ u32(sources[2])) | (u32(p_ptr[2].target) ^ u32(targets[2]))
		}
		return diff == 0
	}
	for i in 0 .. n {
		pair := unsafe { p_ptr[i] }
		if pair.source != sources[i] || pair.target != targets[i] {
			return false
		}
	}
	return true
}

@[direct_array_access; noinline]
fn (mut st TypeStore) create_array_mapper_local(h u64, sources []mem.TypeId, targets []mem.TypeId, n int) MapperId {
	l1_set := int(h & u64(array_mapper_l1_sets - 1))
	l1 := st.array_mapper_l1
	if _likely_(!isnil(l1)) {
		base := l1_set << 1
		s0 := unsafe { &l1[base] }
		if s0.key == h && s0.len == u32(n) && s0.mid != 0
			&& st.array_mapper_matches_mid(s0.mid, sources, targets, n) {
			return MapperId(s0.mid)
		}
		s1 := unsafe { &l1[base + 1] }
		if s1.key == h && s1.len == u32(n) && s1.mid != 0
			&& st.array_mapper_matches_mid(s1.mid, sources, targets, n) {
			hit_mid := s1.mid
			unsafe {
				tmp := *s0
				*s0 = *s1
				*s1 = tmp
			}
			return MapperId(hit_mid)
		}
	}
	f0 := if n >= 1 { u32(sources[0]) } else { u32(0) }
	g0 := if n >= 1 { u32(targets[0]) } else { u32(0) }
	f1 := if n >= 2 { u32(sources[1]) } else { u32(0) }
	g1 := if n >= 2 { u32(targets[1]) } else { u32(0) }
	if st.array_mapper_map.count() > 0 {
		if existing := st.array_mapper_map.get(h) {
			if st.array_mapper_matches_mid(u32(existing), sources, targets, n) {
				st.array_mapper_l1_put_local(l1_set, h, existing, n, f0, g0, f1, g1)
				return existing
			}
		}
	}
	p_st := st.mapper_pairs.alloc_zeroed(n)
	dst := unsafe { &st.mapper_pairs.base[p_st] }
	mut mask := if n > 64 { ~u64(0) } else { u64(0) }
	if n == 2 {
		s0 := sources[0]
		s1 := sources[1]
		mask = tp_mask_bit(s0) | tp_mask_bit(s1)
		unsafe {
			dst[0] = MapperPair{
				source: s0
				target: targets[0]
			}
			dst[1] = MapperPair{
				source: s1
				target: targets[1]
			}
		}
	} else if n <= 64 {
		for i in 0 .. n {
			s := sources[i]
			mask |= tp_mask_bit(s)
			unsafe {
				dst[i] = MapperPair{
					source: s
					target: targets[i]
				}
			}
		}
	} else {
		for i in 0 .. n {
			unsafe {
				dst[i] = MapperPair{
					source: sources[i]
					target: targets[i]
				}
			}
		}
	}
	mid := MapperId(st.mappers.alloc_one(make_mapper_data(.array, p_st, u32(n), mask)))
	st.array_mapper_map.set(h, mid)
	st.array_mapper_l1_put_local(l1_set, h, mid, n, f0, g0, f1, g1)
	return mid
}

@[direct_array_access; noinline]
fn alloc_array_mapper_shared_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreMapperCtx(raw) }
	n := ctx.n
	p_st := ctx.st.mapper_pairs.alloc_zeroed(n)
	dst := unsafe { &ctx.st.mapper_pairs.base[p_st] }
	mut mask := if n > 64 { ~u64(0) } else { u64(0) }
	if n == 2 {
		s0 := ctx.sources[0]
		s1 := ctx.sources[1]
		mask = tp_mask_bit(s0) | tp_mask_bit(s1)
		unsafe {
			dst[0] = MapperPair{
				source: s0
				target: ctx.targets[0]
			}
			dst[1] = MapperPair{
				source: s1
				target: ctx.targets[1]
			}
		}
	} else if n <= 64 {
		for i in 0 .. n {
			s := ctx.sources[i]
			mask |= tp_mask_bit(s)
			unsafe {
				dst[i] = MapperPair{
					source: s
					target: ctx.targets[i]
				}
			}
		}
	} else {
		for i in 0 .. n {
			unsafe {
				dst[i] = MapperPair{
					source: ctx.sources[i]
					target: ctx.targets[i]
				}
			}
		}
	}
	mid := ctx.st.mappers.alloc_one_shared(make_mapper_data(.array, p_st, u32(n), mask))
	ctx.created_id = mid
	return mid
}

@[noinline]
fn (mut st TypeStore) ensure_shared_array_mapper() &mem.SharedHandleSet {
	cur := unsafe { &mem.SharedHandleSet(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_array_mapper)))) }
	if !isnil(cur) {
		return cur
	}
	fresh := mem.new_shared_handle_set_with_cap(16)
	if mem.atomic_cas_acq_rel_u64(unsafe { &u64(&st.shared_array_mapper) }, 0,
		u64(voidptr(fresh))) {
		return fresh
	}
	fresh.free()
	unsafe {
		free(fresh)
	}
	return unsafe { &mem.SharedHandleSet(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_array_mapper)))) }
}

@[direct_array_access; noinline]
fn (mut st TypeStore) create_array_mapper_slow(h u64, fh u64, sources []mem.TypeId, targets []mem.TypeId, n int) MapperId {
	if !st.shared {
		return st.create_array_mapper_local(h, sources, targets, n)
	}
	mut ctx := StoreMapperCtx{
		st:      unsafe { st }
		sources: sources
		targets: targets
		n:       n
	}
	mut res := nil_mapper_id
	if !isnil(st.fast_array_mapper) {
		st.fast_array_mapper.prefetch_write_hashed(fh)
		canon := st.fast_array_mapper.reserve_or_get_hashed(h, fh, voidptr(&ctx),
			alloc_array_mapper_shared_cb)
		if _likely_(ctx.created_id == canon) {
			res = MapperId(canon)
		} else {
			md := st.mappers.get_unchecked(canon)
			mut eq := false
			if md.kind() == .array && md.list_len() == u32(n) {
				p_ptr := unsafe { &st.mapper_pairs.base[md.list_start()] }
				eq = true
				for i in 0 .. n {
					pair := unsafe { p_ptr[i] }
					if pair.source != sources[i] || pair.target != targets[i] {
						eq = false
						break
					}
				}
			}
			if eq {
				res = MapperId(canon)
			} else {
				mut sam := st.ensure_shared_array_mapper()
				res = MapperId(sam.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
					eq_array_mapper_cb, alloc_array_mapper_cb))
			}
		}
	} else {
		mut sam := st.ensure_shared_array_mapper()
		res = MapperId(sam.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
			eq_array_mapper_cb, alloc_array_mapper_cb))
	}
	return res
}

@[direct_array_access; noinline]
fn (mut st TypeStore) create_type_mapper_many(sources []mem.TypeId, targets []mem.TypeId, n int) MapperId {
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(n)
	mut diff_cnt := 0
	mut diff_idx := 0
	for i in 0 .. n {
		si := sources[i]
		ti := targets[i]
		if si != ti {
			diff_cnt++
			diff_idx = i
		}
		h ^= (u64(si) << 32) | u64(ti)
		h *= u64(0xbf58_476d_1ce4_e5b9)
	}
	if diff_cnt == 0 {
		return nil_mapper_id
	}
	if diff_cnt == 1 {
		return st.create_simple_type_mapper(sources[diff_idx], targets[diff_idx])
	}
	h ^= h >> 31
	if _unlikely_(h <= 1) {
		h ^= u64(0x9e37_79b9_7f4a_7c15)
	}
	if !st.shared {
		return st.create_array_mapper_local(h, sources, targets, n)
	}
	mut fh := u64(0)
	if !isnil(st.fast_array_mapper) {
		fh = fast_pair_hash(h)
		if existing := st.fast_array_mapper.get_with_hash(h, fh) {
			md := st.mappers.get_unchecked(existing)
			if md.kind() == .array && md.list_len() == u32(n) {
				mut match_all := true
				p_ptr := unsafe { &st.mapper_pairs.base[md.list_start()] }
				for i in 0 .. n {
					pair := unsafe { p_ptr[i] }
					if pair.source != sources[i] || pair.target != targets[i] {
						match_all = false
						break
					}
				}
				if match_all {
					return MapperId(existing)
				}
			}
		}
	}
	return st.create_array_mapper_slow(h, fh, sources, targets, n)
}

@[direct_array_access]
pub fn (mut st TypeStore) create_type_mapper(sources []mem.TypeId, targets []mem.TypeId) MapperId {
	if sources.len == 0 {
		return nil_mapper_id
	}
	if sources.len == 1 {
		tgt := if targets.len > 0 { targets[0] } else { st.any_type }
		return st.create_simple_type_mapper(sources[0], tgt)
	}
	n := if sources.len < targets.len { sources.len } else { targets.len }
	if n == 2 {
		s0 := sources[0]
		t0 := targets[0]
		s1 := sources[1]
		t1 := targets[1]
		if s0 == t0 {
			return if s1 == t1 { nil_mapper_id } else { st.create_simple_type_mapper(s1, t1) }
		}
		if s1 == t1 {
			return st.create_simple_type_mapper(s0, t0)
		}
		mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(2)
		h ^= (u64(s0) << 32) | u64(t0)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(s1) << 32) | u64(t1)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= h >> 31
		if _unlikely_(h <= 1) {
			h ^= u64(0x9e37_79b9_7f4a_7c15)
		}
		if !st.shared {
			return st.create_array_mapper_pair_local(h, s0, t0, s1, t1)
		}
		mut fh := u64(0)
		if !isnil(st.fast_array_mapper) {
			fh = fast_pair_hash(h)
			if existing := st.fast_array_mapper.get_with_hash(h, fh) {
				md := st.mappers.get_unchecked(existing)
				if md.kind() == .array && md.list_len() == 2 {
					p_ptr := unsafe { &st.mapper_pairs.base[md.list_start()] }
					diff := unsafe {
						(u32(p_ptr[0].source) ^ u32(s0)) | (u32(p_ptr[0].target) ^ u32(t0)) | (u32(p_ptr[1].source) ^ u32(s1)) | (u32(p_ptr[1].target) ^ u32(t1))
					}
					if diff == 0 {
						return MapperId(existing)
					}
				}
			}
		}
		return st.create_array_mapper_slow(h, fh, sources, targets, 2)
	}
	if n == 3 {
		s0 := sources[0]
		t0 := targets[0]
		s1 := sources[1]
		t1 := targets[1]
		s2 := sources[2]
		t2 := targets[2]
		d0 := s0 != t0
		d1 := s1 != t1
		d2 := s2 != t2
		diff_cnt := int(d0) + int(d1) + int(d2)
		if diff_cnt == 0 {
			return nil_mapper_id
		}
		if diff_cnt == 1 {
			return if d0 {
				st.create_simple_type_mapper(s0, t0)
			} else if d1 {
				st.create_simple_type_mapper(s1, t1)
			} else {
				st.create_simple_type_mapper(s2, t2)
			}
		}
		mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(3)
		h ^= (u64(s0) << 32) | u64(t0)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(s1) << 32) | u64(t1)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= (u64(s2) << 32) | u64(t2)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		h ^= h >> 31
		if _unlikely_(h <= 1) {
			h ^= u64(0x9e37_79b9_7f4a_7c15)
		}
		if !st.shared {
			return st.create_array_mapper_local(h, sources, targets, 3)
		}
		mut fh := u64(0)
		if !isnil(st.fast_array_mapper) {
			fh = fast_pair_hash(h)
			if existing := st.fast_array_mapper.get_with_hash(h, fh) {
				md := st.mappers.get_unchecked(existing)
				if md.kind() == .array && md.list_len() == 3 {
					p_ptr := unsafe { &st.mapper_pairs.base[md.list_start()] }
					diff := unsafe {
						(u32(p_ptr[0].source) ^ u32(s0)) | (u32(p_ptr[0].target) ^ u32(t0)) | (u32(p_ptr[1].source) ^ u32(s1)) | (u32(p_ptr[1].target) ^ u32(t1)) | (u32(p_ptr[2].source) ^ u32(s2)) | (u32(p_ptr[2].target) ^ u32(t2))
					}
					if diff == 0 {
						return MapperId(existing)
					}
				}
			}
		}
		return st.create_array_mapper_slow(h, fh, sources, targets, 3)
	}
	return st.create_type_mapper_many(sources, targets, n)
}

@[direct_array_access]
fn collect_flat_mapper_pairs(st &TypeStore, m MapperId, srcs &mem.TypeId, tgts &mem.TypeId, mut out_len &int, mut seen_mask &u64, depth int) bool {
	if m == nil_mapper_id {
		return true
	}
	if depth >= 8 {
		return false
	}
	md := st.mappers.get_unchecked(u32(m))
	match md.kind() {
		.simple {
			s := md.source()
			t := md.target()
			if s == t {
				return true
			}
			bit := tp_mask_bit(s)
			if (*seen_mask & bit) != 0 {
				for j in 0 .. *out_len {
					if unsafe { srcs[j] } == s {
						return true
					}
				}
			}
			if *out_len >= 8 {
				return false
			}
			unsafe {
				mut sp := &mem.TypeId(voidptr(srcs))
				mut tp := &mem.TypeId(voidptr(tgts))
				sp[*out_len] = s
				tp[*out_len] = t
				*out_len = *out_len + 1
				*seen_mask = *seen_mask | bit
			}
			return true
		}
		.array {
			ln := md.list_len()
			st_idx := md.list_start()
			if st_idx == 0 || ln == 0 {
				return true
			}
			if ln > 64 {
				return false
			}
			p_ptr := st.mapper_pairs.view_ptr(st_idx, ln)
			if isnil(p_ptr) {
				return false
			}
			mut local_id_mask := u64(0)
			for i in 0 .. ln {
				pair := unsafe { p_ptr[i] }
				s := pair.source
				t := pair.target
				bit := tp_mask_bit(s)
				if s == t {
					local_id_mask |= bit
					continue
				}
				// Guard against an identity pair earlier in the same .array shadowing a later pair.
				if (local_id_mask & bit) != 0 {
					for k in 0 .. i {
						prev := unsafe { p_ptr[k] }
						if prev.source == s && prev.target == s {
							return false
						}
					}
				}
				if (*seen_mask & bit) != 0 {
					mut dup := false
					for j in 0 .. *out_len {
						if unsafe { srcs[j] } == s {
							dup = true
							break
						}
					}
					if dup {
						continue
					}
				}
				if *out_len >= 8 {
					return false
				}
				unsafe {
					mut sp := &mem.TypeId(voidptr(srcs))
					mut tp := &mem.TypeId(voidptr(tgts))
					sp[*out_len] = s
					tp[*out_len] = t
					*out_len = *out_len + 1
					*seen_mask = *seen_mask | bit
				}
			}
			return true
		}
		.merged {
			return collect_flat_mapper_pairs(st, md.mapper1(), srcs, tgts, mut out_len,
				mut seen_mask, depth + 1)
				&& collect_flat_mapper_pairs(st, md.mapper2(), srcs, tgts, mut out_len,
					mut seen_mask, depth + 1)
		}
		.function {
			return false
		}
	}
}

@[direct_array_access; noinline]
fn (mut st TypeStore) try_flatten_combined_mapper(m1 MapperId, m2 MapperId) (MapperId, bool) {
	mut srcs := [8]mem.TypeId{}
	mut tgts := [8]mem.TypeId{}
	mut out_len := 0
	mut seen_mask := u64(0)
	if !collect_flat_mapper_pairs(st, m1, unsafe { &srcs[0] }, unsafe { &tgts[0] },
		mut &out_len, mut &seen_mask, 0) {
		return nil_mapper_id, false
	}
	n1 := out_len
	if !collect_flat_mapper_pairs(st, m2, unsafe { &srcs[0] }, unsafe { &tgts[0] },
		mut &out_len, mut &seen_mask, 0) {
		return nil_mapper_id, false
	}
	if out_len == 0 {
		return nil_mapper_id, true
	}
	if out_len == n1 {
		md1 := st.mappers.get_unchecked(u32(m1))
		if md1.kind() == .simple && n1 == 1 {
			return m1, true
		}
		if md1.kind() == .array && int(md1.list_len()) == n1 {
			return m1, true
		}
	}
	if n1 == 0 {
		md2 := st.mappers.get_unchecked(u32(m2))
		if md2.kind() == .simple && out_len == 1 {
			return m2, true
		}
		if md2.kind() == .array && int(md2.list_len()) == out_len {
			return m2, true
		}
	}
	if out_len == 1 {
		return st.create_simple_type_mapper(srcs[0], tgts[0]), true
	}
	return st.create_type_mapper(ptr_view(unsafe { &srcs[0] }, out_len),
		ptr_view(unsafe { &tgts[0] }, out_len)), true
}

@[noinline]
fn (mut st TypeStore) combine_type_mappers_local(m1 MapperId, m2 MapperId, key u64) MapperId {
	if existing := st.merged_mapper_map.get(key) {
		return existing
	}
	flat, ok := st.try_flatten_combined_mapper(m1, m2)
	mid := if ok {
		flat
	} else {
		MapperId(st.mappers.alloc_one(make_mapper_data(.merged, u32(m1), u32(m2),
			st.mapper_sources_mask(m1) | st.mapper_sources_mask(m2))))
	}
	st.merged_mapper_map.set(key, mid)
	return mid
}

@[noinline]
fn (mut st TypeStore) combine_type_mappers_slow(m1 MapperId, m2 MapperId, key u64, fh u64) MapperId {
	if !st.shared {
		return st.combine_type_mappers_local(m1, m2, key)
	}
	flat, ok := st.try_flatten_combined_mapper(m1, m2)
	if ok {
		if !isnil(st.fast_merged_mapper) {
			return MapperId(st.fast_merged_mapper.insert_or_get_hashed(key, fh, u32(flat)))
		}
		return flat
	}
	if !isnil(st.fast_merged_mapper) {
		st.fast_merged_mapper.prefetch_write_hashed(fh)
	}
	mid := st.mappers.alloc_one(make_mapper_data(.merged, u32(m1), u32(m2),
		st.mapper_sources_mask(m1) | st.mapper_sources_mask(m2)))
	if !isnil(st.fast_merged_mapper) {
		return MapperId(st.fast_merged_mapper.insert_or_get_hashed(key, fh, mid))
	}
	return MapperId(mid)
}

@[inline]
pub fn (mut st TypeStore) combine_type_mappers(m1 MapperId, m2 MapperId) MapperId {
	if m1 == nil_mapper_id {
		return m2
	}
	if m2 == nil_mapper_id {
		return m1
	}
	if m1 == m2 {
		return m1
	}
	key := (u64(m1) << 32) | u64(m2)
	fh := fast_pair_hash(key)
	if st.shared && !isnil(st.fast_merged_mapper) {
		if existing := st.fast_merged_mapper.get_with_hash(key, fh) {
			return MapperId(existing)
		}
	}
	return st.combine_type_mappers_slow(m1, m2, key, fh)
}

@[direct_array_access]
pub fn (st &TypeStore) map_type_param(mapper MapperId, tp mem.TypeId) mem.TypeId {
	if mapper == nil_mapper_id {
		return tp
	}
	tp_bit := tp_mask_bit(tp)
	mut cur := mapper
	for depth := 0; depth < 64 && cur != nil_mapper_id; depth++ {
		md := st.mappers.get_unchecked(u32(cur))
		if (md.sources_mask & tp_bit) == 0 {
			return tp
		}
		match md.kind() {
			.simple {
				if md.source() == tp {
					return md.target()
				}
				return tp
			}
			.array {
				ln := md.list_len()
				st_idx := md.list_start()
				if st_idx != 0 && ln != 0 {
					for i in 0 .. ln {
						pair := unsafe { st.mapper_pairs.base[st_idx + i] }
						if pair.source == tp {
							return pair.target
						}
					}
				}
				return tp
			}
			.merged {
				m1 := md.mapper1()
				if (st.mapper_sources_mask(m1) & tp_bit) != 0 {
					res1 := st.map_type_param(m1, tp)
					if res1 != tp {
						return res1
					}
				}
				cur = md.mapper2()
			}
			.function {
				return tp
			}
		}
	}
	return tp
}

@[inline]
fn type_ids_eq_simd4(a &u32, b &u32, n int) bool {
	// Precondition: n >= 4 (byte_len >= 16), sizeof(mem.TypeId) == sizeof(u32) == 4.
	ab := unsafe { &u8(a) }
	bb := unsafe { &u8(b) }
	if n == 4 {
		return mem.load_u8x16_ptr(ab).eq(mem.load_u8x16_ptr(bb)).all()
	}
	byte_len := n << 2
	if byte_len <= 32 {
		a0 := mem.load_u8x16_ptr(ab)
		b0 := mem.load_u8x16_ptr(bb)
		a1 := mem.load_u8x16_ptr(unsafe { ab + byte_len - 16 })
		b1 := mem.load_u8x16_ptr(unsafe { bb + byte_len - 16 })
		return a0.eq(b0).and(a1.eq(b1)).all()
	}
	mut off := 0
	for off + 16 <= byte_len {
		if !mem.load_u8x16_ptr(unsafe { ab + off }).eq(mem.load_u8x16_ptr(unsafe { bb + off })).all() {
			return false
		}
		off += 16
	}
	if off < byte_len {
		return mem.load_u8x16_ptr(unsafe { ab + byte_len - 16 }).eq(mem.load_u8x16_ptr(unsafe { bb + byte_len - 16 })).all()
	}
	return true
}

@[direct_array_access; inline]
pub fn (st &TypeStore) type_list_matches_ptr(start u32, args &mem.TypeId, n int) bool {
	if _unlikely_(start == 0 || isnil(st.type_lists.base) || n <= 0) {
		return n == 0
	}
	v := unsafe { &st.type_lists.base[start] }
	unsafe {
		if n == 1 {
			return v[0] == u32(args[0])
		}
		if n == 2 {
			return v[0] == u32(args[0]) && v[1] == u32(args[1])
		}
		if n == 3 {
			return v[0] == u32(args[0]) && v[1] == u32(args[1]) && v[2] == u32(args[2])
		}
		return type_ids_eq_simd4(v, &u32(args), n)
	}
}

@[direct_array_access; inline]
pub fn (st &TypeStore) type_list_matches(start u32, items []mem.TypeId) bool {
	if _unlikely_(start == 0 || isnil(st.type_lists.base)) {
		return false
	}
	v := unsafe { &st.type_lists.base[start] }
	n := items.len
	unsafe {
		if n <= 0 {
			return true
		}
		if n == 1 {
			return v[0] == u32(items[0])
		}
		if n == 2 {
			return v[0] == u32(items[0]) && v[1] == u32(items[1])
		}
		if n == 3 {
			return v[0] == u32(items[0]) && v[1] == u32(items[1]) && v[2] == u32(items[2])
		}
		return type_ids_eq_simd4(v, &u32(&items[0]), n)
	}
}

@[direct_array_access]
fn eq_union_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreTypeListCtx(raw) }
	et := ctx.st.types.get_unchecked(id)
	if et.kind != .union || et.scalar1 != u32(ctx.items.len) || et.type0 != ctx.origin {
		return false
	}
	return ctx.st.type_list_matches(et.scalar0, ctx.items)
}

@[inline]
fn (st &TypeStore) is_known_no_free_tv(m mem.TypeId) bool {
	if m == mem.nil_type_id {
		return true
	}
	if (st.flags(m) & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return true
	}
	return (st.get_tp_var_bits(m) & 3) == 1
}

@[inline]
pub fn (st &TypeStore) known_tp_var_mask_with_flags(m mem.TypeId, f TypeFlags) u8 {
	if m == mem.nil_type_id || (f & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return 5
	}
	b := st.get_tp_var_bits(m)
	return (if (b & 3) == 1 { u8(1) } else { u8(0) }) | (if (b & 12) == 4 { u8(4) } else { u8(0) })
}

@[inline]
fn (st &TypeStore) known_tp_var_mask_from_data(m mem.TypeId, d &TypeData) u8 {
	if m == mem.nil_type_id || (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return 5
	}
	ib := d.extra_u8 >> 4
	b := if ib != 0 { ib } else { st.get_tp_var_bits_side(m) }
	return (if (b & 3) == 1 { u8(1) } else { u8(0) }) | (if (b & 12) == 4 { u8(4) } else { u8(0) })
}

@[inline]
fn (st &TypeStore) known_tp_var_mask(m mem.TypeId) u8 {
	if m == mem.nil_type_id {
		return 5
	}
	d := st.types.get_unchecked(u32(m))
	if (d.flags & (tf_intrinsic | tf_literal | tf_unique_es_symbol)) != 0 {
		return 5
	}
	ib := d.extra_u8 >> 4
	b := if ib != 0 { ib } else { st.get_tp_var_bits_side(m) }
	return (if (b & 3) == 1 { u8(1) } else { u8(0) }) | (if (b & 12) == 4 { u8(4) } else { u8(0) })
}

@[direct_array_access]
fn alloc_union_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreTypeListCtx(raw) }
	ls, ln := ctx.st.alloc_type_list(ctx.items)
	mut obj_flags := of_none
	mut mm := tf_none
	mut tp_bits := u8(5)
	if ctx.items.len == 2 {
		m0 := ctx.items[0]
		m1 := ctx.items[1]
		d0 := ctx.st.types.get_unchecked(u32(m0))
		d1 := ctx.st.types.get_unchecked(u32(m1))
		obj_flags = (d0.object_flags | d1.object_flags) & of_propagating_flags
		mm = d0.member_mask() | d1.member_mask()
		tp_bits = ctx.st.known_tp_var_mask_from_data(m0, d0) & ctx.st.known_tp_var_mask_from_data(m1,
			d1)
	} else {
		n_it := ctx.items.len
		t_base := ctx.st.types.base
		for i in 0 .. n_it {
			if i + 2 < n_it && !isnil(t_base) {
				mem.prefetch_read(unsafe { voidptr(&t_base[u32(ctx.items[i + 2])]) })
			}
			m := ctx.items[i]
			md := ctx.st.types.get_unchecked(u32(m))
			obj_flags |= md.object_flags & of_propagating_flags
			mm |= md.member_mask()
			if tp_bits != 0 {
				tp_bits &= ctx.st.known_tp_var_mask_from_data(m, md)
			}
		}
	}
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one_shared(TypeData{
		flags:        tf_union
		object_flags: obj_flags
		kind:         .union
		extra_u8:     inline_u8
		type0:        ctx.origin
		type1:        mem.TypeId(mm)
		scalar0:      ls
		scalar1:      ln
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

@[direct_array_access]
fn eq_intersection_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreTypeListCtx(raw) }
	et := ctx.st.types.get_unchecked(id)
	if et.kind != .intersection || et.scalar1 != u32(ctx.items.len) {
		return false
	}
	return ctx.st.type_list_matches(et.scalar0, ctx.items)
}

@[direct_array_access]
fn alloc_intersection_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreTypeListCtx(raw) }
	ls, ln := ctx.st.alloc_type_list(ctx.items)
	mut mm := tf_none
	mut tp_bits := u8(5)
	if ctx.items.len == 2 {
		m0 := ctx.items[0]
		m1 := ctx.items[1]
		d0 := ctx.st.types.get_unchecked(u32(m0))
		d1 := ctx.st.types.get_unchecked(u32(m1))
		mm = d0.member_mask() | d1.member_mask()
		tp_bits = ctx.st.known_tp_var_mask_from_data(m0, d0)
		if tp_bits != 0 {
			tp_bits &= ctx.st.known_tp_var_mask_from_data(m1, d1)
		}
	} else {
		n_it := ctx.items.len
		t_base := ctx.st.types.base
		for i in 0 .. n_it {
			if i + 2 < n_it && !isnil(t_base) {
				mem.prefetch_read(unsafe { voidptr(&t_base[u32(ctx.items[i + 2])]) })
			}
			m := ctx.items[i]
			md := ctx.st.types.get_unchecked(u32(m))
			mm |= md.member_mask()
			if tp_bits != 0 {
				tp_bits &= ctx.st.known_tp_var_mask_from_data(m, md)
			}
		}
	}
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one_shared(TypeData{
		flags:    tf_intersection
		kind:     .intersection
		extra_u8: inline_u8
		type1:    mem.TypeId(mm)
		scalar0:  ls
		scalar1:  ln
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

@[noinline]
fn (mut st TypeStore) get_union_type_raw_local(members []mem.TypeId, origin mem.TypeId, h u64) mem.TypeId {
	if existing := st.union_set.get(h) {
		et := st.get(existing)
		if et.scalar1 == u32(members.len) && et.type0 == origin
			&& st.type_list_matches(et.scalar0, members) {
			return existing
		}
	}
	ls, ln := st.alloc_type_list(members)
	mut obj_flags := of_none
	mut mm := tf_none
	mut tp_bits := u8(5)
	n_mem := members.len
	t_base := st.types.base
	for i in 0 .. n_mem {
		if i + 2 < n_mem && !isnil(t_base) {
			mem.prefetch_read(unsafe { voidptr(&t_base[u32(members[i + 2])]) })
		}
		m := members[i]
		md := st.types.get_unchecked(u32(m))
		obj_flags |= md.object_flags & of_propagating_flags
		mm |= md.member_mask()
		if tp_bits != 0 {
			tp_bits &= st.known_tp_var_mask_from_data(m, md)
		}
	}
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:        tf_union
		object_flags: obj_flags
		kind:         .union
		extra_u8:     inline_u8
		type0:        origin
		type1:        mem.TypeId(mm)
		scalar0:      ls
		scalar1:      ln
	}))
	if tp_bits != 0 && inline_u8 == 0 {
		st.set_tp_var_bits(tid, tp_bits)
	}
	st.union_set.set(h, tid)
	return tid
}

@[noinline]
fn (mut st TypeStore) get_union_type_raw_slow(members []mem.TypeId, origin mem.TypeId) mem.TypeId {
	if st.shared && origin == mem.nil_type_id && !isnil(st.fast_pair_union_cache) {
		h := hash_type_list(members)
		ukey := h | (u64(1) << 63)
		fh := fast_pair_hash(ukey)
		if cached := st.fast_pair_union_cache.get_with_hash(ukey, fh) {
			et := st.types.get_unchecked(cached)
			if et.kind == .union && et.scalar1 == u32(members.len) && et.type0 == mem.nil_type_id
				&& st.type_list_matches(et.scalar0, members) {
				return mem.TypeId(cached)
			}
		}
		st.fast_pair_union_cache.prefetch_write_hashed(fh)
		mut ctx := StoreTypeListCtx{
			st:     unsafe { st }
			items:  members
			origin: origin
		}
		res := st.shared_union_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
			eq_union_cb, alloc_union_cb)
		st.fast_pair_union_cache.put_hashed(ukey, fh, res)
		return mem.TypeId(res)
	}
	h := hash_type_list(members) ^ (u64(origin) * u64(0x94d0_49bb_1331_11eb))
	if st.shared {
		mut ctx := StoreTypeListCtx{
			st:     unsafe { st }
			items:  members
			origin: origin
		}
		return mem.TypeId(st.shared_union_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
			eq_union_cb, alloc_union_cb))
	}
	return st.get_union_type_raw_local(members, origin, h)
}

struct StoreTypePairCtx {
mut:
	st &TypeStore = unsafe { nil }
	m0 mem.TypeId
	m1 mem.TypeId
}

@[direct_array_access]
fn eq_union_pair_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreTypePairCtx(raw) }
	et := ctx.st.types.get_unchecked(id)
	if et.kind != .union || et.scalar1 != 2 || et.type0 != mem.nil_type_id || et.scalar0 == 0
		|| _unlikely_(isnil(ctx.st.type_lists.base)) {
		return false
	}
	v := unsafe { &ctx.st.type_lists.base[et.scalar0] }
	return unsafe { v[0] == u32(ctx.m0) && v[1] == u32(ctx.m1) }
}

@[direct_array_access]
fn alloc_union_pair_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreTypePairCtx(raw) }
	pair_buf := [ctx.m0, ctx.m1]!
	ls, ln := ctx.st.alloc_type_list_raw(&pair_buf[0], 2)
	d0 := ctx.st.types.get_unchecked(u32(ctx.m0))
	d1 := ctx.st.types.get_unchecked(u32(ctx.m1))
	obj_flags := (d0.object_flags | d1.object_flags) & of_propagating_flags
	mm := d0.member_mask() | d1.member_mask()
	tp_bits := ctx.st.known_tp_var_mask_from_data(ctx.m0, d0) & ctx.st.known_tp_var_mask_from_data(ctx.m1,
		d1)
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one(TypeData{
		flags:        tf_union
		object_flags: obj_flags
		kind:         .union
		extra_u8:     inline_u8
		type0:        mem.nil_type_id
		type1:        mem.TypeId(mm)
		scalar0:      ls
		scalar1:      ln
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

@[direct_array_access]
fn eq_intersection_pair_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreTypePairCtx(raw) }
	et := ctx.st.types.get_unchecked(id)
	if et.kind != .intersection || et.scalar1 != 2 || et.scalar0 == 0
		|| _unlikely_(isnil(ctx.st.type_lists.base)) {
		return false
	}
	v := unsafe { &ctx.st.type_lists.base[et.scalar0] }
	return unsafe { v[0] == u32(ctx.m0) && v[1] == u32(ctx.m1) }
}

@[direct_array_access]
fn alloc_intersection_pair_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreTypePairCtx(raw) }
	pair_buf := [ctx.m0, ctx.m1]!
	ls, ln := ctx.st.alloc_type_list_raw(&pair_buf[0], 2)
	d0 := ctx.st.types.get_unchecked(u32(ctx.m0))
	d1 := ctx.st.types.get_unchecked(u32(ctx.m1))
	mm := d0.member_mask() | d1.member_mask()
	mut tp_bits := ctx.st.known_tp_var_mask_from_data(ctx.m0, d0)
	if tp_bits != 0 {
		tp_bits &= ctx.st.known_tp_var_mask_from_data(ctx.m1, d1)
	}
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one_shared(TypeData{
		flags:    tf_intersection
		kind:     .intersection
		extra_u8: inline_u8
		type1:    mem.TypeId(mm)
		scalar0:  ls
		scalar1:  ln
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

@[noinline]
fn (mut st TypeStore) get_union_pair_miss_slow(m0 mem.TypeId, m1 mem.TypeId, ukey u64, fh u64, start_p int) mem.TypeId {
	st.fast_pair_union_cache.prefetch_write_hashed(fh)
	mut ctx := StoreTypePairCtx{
		st: unsafe { st }
		m0: m0
		m1: m1
	}
	tid := alloc_union_pair_cb(voidptr(&ctx))
	return mem.TypeId(st.fast_pair_union_cache.insert_or_get_from_slot(ukey, fh, tid, start_p))
}

// get_union_type_pair interns a 2-member union (origin == nil) without constructing a []TypeId slice.
@[inline]
pub fn (mut st TypeStore) get_union_type_pair(m0 mem.TypeId, m1 mem.TypeId) mem.TypeId {
	if m0 == m1 {
		return m0
	}
	if st.shared && !isnil(st.fast_pair_union_cache) && u32(m0) < u32(0x8000_0000) {
		ukey := (u64(m0) << 32) | u64(m1)
		fh := fast_pair_hash(ukey)
		mut start_p := 0
		if cached := st.fast_pair_union_cache.get_with_hash_or_slot(ukey, fh, mut &start_p) {
			return mem.TypeId(cached)
		}
		return st.get_union_pair_miss_slow(m0, m1, ukey, fh, start_p)
	}
	pair_buf := [m0, m1]!
	h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(2) ^ ((u64(m0) << 32) | u64(m1))
	mut mixed := h * u64(0xbf58_476d_1ce4_e5b9)
	mixed ^= mixed >> 31
	if st.shared {
		mut ctx := StoreTypePairCtx{
			st: unsafe { st }
			m0: m0
			m1: m1
		}
		return mem.TypeId(st.shared_union_set.find_or_insert_ctx(u32(mixed ^ (mixed >> 32)),
			voidptr(&ctx), eq_union_pair_cb, alloc_union_pair_cb))
	}
	return st.get_union_type_raw_local(pair_buf[..], mem.nil_type_id, mixed)
}

// get_union_type_raw interns an already flattened/sorted/deduplicated union member list.
@[direct_array_access]
pub fn (mut st TypeStore) get_union_type_raw(members []mem.TypeId, origin mem.TypeId) mem.TypeId {
	if members.len == 0 {
		return st.never_type
	}
	if members.len == 1 {
		return members[0]
	}
	if _likely_(members.len == 2 && origin == mem.nil_type_id && st.shared
		&& !isnil(st.fast_pair_union_cache) && u32(members[0]) < u32(0x8000_0000)) {
		m0 := members[0]
		m1 := members[1]
		ukey := (u64(m0) << 32) | u64(m1)
		fh := fast_pair_hash(ukey)
		mut start_p := 0
		if cached := st.fast_pair_union_cache.get_with_hash_or_slot(ukey, fh, mut &start_p) {
			return mem.TypeId(cached)
		}
		return st.get_union_pair_miss_slow(m0, m1, ukey, fh, start_p)
	}
	return st.get_union_type_raw_slow(members, origin)
}

@[noinline]
fn (mut st TypeStore) get_intersection_type_raw_local(members []mem.TypeId, h u64) mem.TypeId {
	if existing := st.intersection_set.get(h) {
		et := st.get(existing)
		if et.scalar1 == u32(members.len) && st.type_list_matches(et.scalar0, members) {
			return existing
		}
	}
	ls, ln := st.alloc_type_list(members)
	mut mm := tf_none
	mut tp_bits := u8(5)
	n_mem := members.len
	t_base := st.types.base
	for i in 0 .. n_mem {
		if i + 2 < n_mem && !isnil(t_base) {
			mem.prefetch_read(unsafe { voidptr(&t_base[u32(members[i + 2])]) })
		}
		m := members[i]
		md := st.types.get_unchecked(u32(m))
		mm |= md.member_mask()
		if tp_bits != 0 {
			tp_bits &= st.known_tp_var_mask_from_data(m, md)
		}
	}
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:    tf_intersection
		kind:     .intersection
		extra_u8: inline_u8
		type1:    mem.TypeId(mm)
		scalar0:  ls
		scalar1:  ln
	}))
	if tp_bits != 0 && inline_u8 == 0 {
		st.set_tp_var_bits(tid, tp_bits)
	}
	st.intersection_set.set(h, tid)
	return tid
}

@[inline]
pub fn (st &TypeStore) member_mask(id mem.TypeId) TypeFlags {
	if _unlikely_(id == mem.nil_type_id) {
		return tf_none
	}
	return st.types.get(u32(id)).member_mask()
}

@[noinline]
fn (mut st TypeStore) get_intersection_type_raw_slow(members []mem.TypeId) mem.TypeId {
	h := hash_type_list(members)
	if !st.shared {
		return st.get_intersection_type_raw_local(members, h)
	}
	if !isnil(st.fast_pair_isect_cache) {
		ikey := h | (u64(1) << 63)
		fh := fast_pair_hash(ikey)
		if cached := st.fast_pair_isect_cache.get_with_hash(ikey, fh) {
			et := st.types.get_unchecked(cached)
			if et.kind == .intersection && et.scalar1 == u32(members.len)
				&& st.type_list_matches(et.scalar0, members) {
				return mem.TypeId(cached)
			}
		}
		st.fast_pair_isect_cache.prefetch_write_hashed(fh)
		mut ctx := StoreTypeListCtx{
			st:    unsafe { st }
			items: members
		}
		res := st.shared_intersection_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
			eq_intersection_cb, alloc_intersection_cb)
		st.fast_pair_isect_cache.put_hashed(ikey, fh, res)
		return mem.TypeId(res)
	}
	mut ctx := StoreTypeListCtx{
		st:    unsafe { st }
		items: members
	}
	return mem.TypeId(st.shared_intersection_set.find_or_insert_ctx(u32(h ^ (h >> 32)),
		voidptr(&ctx), eq_intersection_cb, alloc_intersection_cb))
}

@[noinline]
fn (mut st TypeStore) get_intersection_pair_miss_slow(m0 mem.TypeId, m1 mem.TypeId, ikey u64, fh u64) mem.TypeId {
	st.fast_pair_isect_cache.prefetch_write_hashed(fh)
	mut h := (u64(0x9e37_79b9_7f4a_7c15) ^ u64(2) ^ ikey) * u64(0xbf58_476d_1ce4_e5b9)
	h ^= h >> 31
	mut ctx := StoreTypePairCtx{
		st: unsafe { st }
		m0: m0
		m1: m1
	}
	res := st.shared_intersection_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
		eq_intersection_pair_cb, alloc_intersection_pair_cb)
	st.fast_pair_isect_cache.put_hashed(ikey, fh, res)
	return mem.TypeId(res)
}

// get_intersection_type_pair interns a 2-member intersection without constructing a []TypeId slice.
@[inline]
pub fn (mut st TypeStore) get_intersection_type_pair(m0 mem.TypeId, m1 mem.TypeId) mem.TypeId {
	if m0 == m1 {
		return m0
	}
	if st.shared && !isnil(st.fast_pair_isect_cache) && u32(m0) < u32(0x8000_0000) {
		ikey := (u64(m0) << 32) | u64(m1)
		fh := fast_pair_hash(ikey)
		if cached := st.fast_pair_isect_cache.get_with_hash(ikey, fh) {
			return mem.TypeId(cached)
		}
		return st.get_intersection_pair_miss_slow(m0, m1, ikey, fh)
	}
	pair_buf := [m0, m1]!
	h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(2) ^ ((u64(m0) << 32) | u64(m1))
	mut mixed := h * u64(0xbf58_476d_1ce4_e5b9)
	mixed ^= mixed >> 31
	if st.shared {
		mut ctx := StoreTypePairCtx{
			st: unsafe { st }
			m0: m0
			m1: m1
		}
		return mem.TypeId(st.shared_intersection_set.find_or_insert_ctx(u32(mixed ^ (mixed >> 32)),
			voidptr(&ctx), eq_intersection_pair_cb, alloc_intersection_pair_cb))
	}
	return st.get_intersection_type_raw_local(pair_buf[..], mixed)
}

// get_intersection_type_raw interns an already flattened/deduplicated intersection member list.
@[direct_array_access]
pub fn (mut st TypeStore) get_intersection_type_raw(members []mem.TypeId) mem.TypeId {
	if members.len == 0 {
		return st.unknown_type
	}
	if members.len == 1 {
		return members[0]
	}
	if _likely_(members.len == 2 && st.shared && !isnil(st.fast_pair_isect_cache)
		&& u32(members[0]) < u32(0x8000_0000)) {
		m0 := members[0]
		m1 := members[1]
		ikey := (u64(m0) << 32) | u64(m1)
		fh := fast_pair_hash(ikey)
		if cached := st.fast_pair_isect_cache.get_with_hash(ikey, fh) {
			return mem.TypeId(cached)
		}
		return st.get_intersection_pair_miss_slow(m0, m1, ikey, fh)
	}
	return st.get_intersection_type_raw_slow(members)
}

fn create_index_type_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreU32PairCtx(raw) }
	ty := mem.TypeId(ctx.a)
	tp_bits := ctx.st.known_tp_var_mask(ty) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one(TypeData{
		flags:    tf_index
		kind:     .index
		extra_u8: inline_u8
		type0:    ty
		scalar0:  IndexFlags(ctx.b)
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

pub fn (mut st TypeStore) get_index_type_raw(ty mem.TypeId, index_flags IndexFlags) mem.TypeId {
	key := (u64(ty) << 32) | u64(index_flags)
	if st.shared {
		mut ix_map := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_index_map)))) }
		if _unlikely_(isnil(ix_map)) {
			ix_map = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_index_map) })
		}
		mut ctx := StoreU32PairCtx{
			st: unsafe { st }
			a:  u32(ty)
			b:  u32(index_flags)
		}
		return mem.TypeId(ix_map.reserve_or_get(key, voidptr(&ctx), create_index_type_cb))
	}
	if existing := st.index_map.get(key) {
		return existing
	}
	tp_bits := st.known_tp_var_mask(ty) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:    tf_index
		kind:     .index
		extra_u8: inline_u8
		type0:    ty
		scalar0:  index_flags
	}))
	if tp_bits != 0 && inline_u8 == 0 {
		st.set_tp_var_bits(tid, tp_bits)
	}
	st.index_map.set(key, tid)
	return tid
}

struct StoreIndexedAccessCtx {
mut:
	st           &TypeStore = unsafe { nil }
	obj          mem.TypeId
	idx          mem.TypeId
	access_flags AccessFlags
}

fn create_indexed_access_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreIndexedAccessCtx(raw) }
	tp_bits := ctx.st.known_tp_var_mask(ctx.obj) & ctx.st.known_tp_var_mask(ctx.idx) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one(TypeData{
		flags:    tf_indexed_access
		kind:     .indexed_access
		extra_u8: inline_u8
		type0:    ctx.obj
		type1:    ctx.idx
		scalar0:  ctx.access_flags
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

fn eq_indexed_access_ex_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreIndexedAccessCtx(raw) }
	td := ctx.st.types.get_unchecked(id)
	return td.kind == .indexed_access && td.type0 == ctx.obj && td.type1 == ctx.idx
		&& td.scalar0 == u32(ctx.access_flags)
}

@[noinline]
fn (mut st TypeStore) get_indexed_access_type_ex_raw(obj mem.TypeId, idx mem.TypeId, access_flags AccessFlags) mem.TypeId {
	mut h := ((u64(obj) << 32) | u64(idx)) ^ (u64(access_flags) * u64(0x9e37_79b9_7f4a_7c15))
	h *= u64(0xbf58_476d_1ce4_e5b9)
	h ^= h >> 31
	if st.shared {
		mut ex_set := unsafe { &mem.SharedHandleSet(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_indexed_access_ex)))) }
		if _unlikely_(isnil(ex_set)) {
			ex_set = st.ensure_shared_handle_set_slot(unsafe { &&mem.SharedHandleSet(&st.shared_indexed_access_ex) })
		}
		mut ctx := StoreIndexedAccessCtx{
			st:           unsafe { st }
			obj:          obj
			idx:          idx
			access_flags: access_flags
		}
		return mem.TypeId(ex_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
			eq_indexed_access_ex_cb, create_indexed_access_cb))
	}
	if existing := st.indexed_access_ex_map.get(h) {
		td := st.types.get_unchecked(u32(existing))
		if td.type0 == obj && td.type1 == idx && td.scalar0 == u32(access_flags) {
			return existing
		}
		// Rare 64-bit hash collision: keep sound distinct TypeData
		tp_bits_col := st.known_tp_var_mask(obj) & st.known_tp_var_mask(idx) & 5
		inline_u8_col := if (tp_bits_col & 5) == 5 { tp_bits_col << 4 } else { u8(0) }
		tid_col := mem.TypeId(st.types.alloc_one(TypeData{
			flags:    tf_indexed_access
			kind:     .indexed_access
			extra_u8: inline_u8_col
			type0:    obj
			type1:    idx
			scalar0:  access_flags
		}))
		if tp_bits_col != 0 && inline_u8_col == 0 {
			st.set_tp_var_bits(tid_col, tp_bits_col)
		}
		return tid_col
	}
	tp_bits := st.known_tp_var_mask(obj) & st.known_tp_var_mask(idx) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:    tf_indexed_access
		kind:     .indexed_access
		extra_u8: inline_u8
		type0:    obj
		type1:    idx
		scalar0:  access_flags
	}))
	if tp_bits != 0 && inline_u8 == 0 {
		st.set_tp_var_bits(tid, tp_bits)
	}
	st.indexed_access_ex_map.set(h, tid)
	return tid
}

@[noinline]
fn (mut st TypeStore) get_indexed_access_miss_slow(obj mem.TypeId, idx mem.TypeId, key u64, fh u64) mem.TypeId {
	st.shared_indexed_access.prefetch_write_hashed(fh)
	tp_bits := st.known_tp_var_mask(obj) & st.known_tp_var_mask(idx) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := st.types.alloc_one_shared(TypeData{
		flags:    tf_indexed_access
		kind:     .indexed_access
		extra_u8: inline_u8
		type0:    obj
		type1:    idx
		scalar0:  0
	})
	if tp_bits != 0 && inline_u8 == 0 {
		st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return mem.TypeId(st.shared_indexed_access.insert_or_get_hashed(key, fh, tid))
}

pub fn (mut st TypeStore) get_indexed_access_type_raw(obj mem.TypeId, idx mem.TypeId, access_flags AccessFlags) mem.TypeId {
	if _unlikely_(access_flags != 0) {
		return st.get_indexed_access_type_ex_raw(obj, idx, access_flags)
	}
	key := (u64(obj) << 32) | u64(idx)
	if st.shared && !isnil(st.shared_indexed_access) {
		fh := fast_pair_hash(key)
		if cached := st.shared_indexed_access.get_with_hash(key, fh) {
			return mem.TypeId(cached)
		}
		return st.get_indexed_access_miss_slow(obj, idx, key, fh)
	}
	if existing := st.indexed_access_map.get(key) {
		return existing
	}
	tp_bits := st.known_tp_var_mask(obj) & st.known_tp_var_mask(idx) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:    tf_indexed_access
		kind:     .indexed_access
		extra_u8: inline_u8
		type0:    obj
		type1:    idx
		scalar0:  0
	}))
	if tp_bits != 0 && inline_u8 == 0 {
		st.set_tp_var_bits(tid, tp_bits)
	}
	st.indexed_access_map.set(key, tid)
	return tid
}

fn create_string_map_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreU32PairCtx(raw) }
	arg := mem.TypeId(ctx.b)
	tp_bits := ctx.st.known_tp_var_mask(arg) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one(TypeData{
		flags:    tf_string_mapping
		kind:     .string_mapping
		extra_u8: inline_u8
		type0:    arg
		scalar0:  ctx.a
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

pub fn (mut st TypeStore) get_string_mapping_type_raw(kind StringMappingKind, arg mem.TypeId) mem.TypeId {
	key := (u64(kind) << 32) | u64(arg)
	if st.shared {
		mut sm_map := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_string_map)))) }
		if _unlikely_(isnil(sm_map)) {
			sm_map = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_string_map) })
		}
		mut ctx := StoreU32PairCtx{
			st: unsafe { st }
			a:  u32(kind)
			b:  u32(arg)
		}
		return mem.TypeId(sm_map.reserve_or_get(key, voidptr(&ctx), create_string_map_cb))
	}
	if existing := st.string_map_cache.get(key) {
		return existing
	}
	tp_bits := st.known_tp_var_mask(arg) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:    tf_string_mapping
		kind:     .string_mapping
		extra_u8: inline_u8
		type0:    arg
		scalar0:  u32(kind)
	}))
	if tp_bits != 0 && inline_u8 == 0 {
		st.set_tp_var_bits(tid, tp_bits)
	}
	st.string_map_cache.set(key, tid)
	return tid
}

fn create_substitution_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreU32PairCtx(raw) }
	base := mem.TypeId(ctx.a)
	con := mem.TypeId(ctx.b)
	tp_bits := ctx.st.known_tp_var_mask(base) & ctx.st.known_tp_var_mask(con) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one(TypeData{
		flags:    tf_substitution
		kind:     .substitution
		extra_u8: inline_u8
		type0:    base
		type1:    con
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

pub fn (mut st TypeStore) get_substitution_type_raw(base mem.TypeId, constraint mem.TypeId) mem.TypeId {
	key := (u64(base) << 32) | u64(constraint)
	if st.shared {
		mut sub_map := unsafe { &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_substitution_map)))) }
		if _unlikely_(isnil(sub_map)) {
			sub_map = st.ensure_shared_pair_map_slot(unsafe { &&mem.SharedPairMap(&st.shared_substitution_map) })
		}
		mut ctx := StoreU32PairCtx{
			st: unsafe { st }
			a:  u32(base)
			b:  u32(constraint)
		}
		return mem.TypeId(sub_map.reserve_or_get(key, voidptr(&ctx), create_substitution_cb))
	}
	if existing := st.substitution_map.get(key) {
		return existing
	}
	tp_bits := st.known_tp_var_mask(base) & st.known_tp_var_mask(constraint) & 5
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := mem.TypeId(st.types.alloc_one(TypeData{
		flags:    tf_substitution
		kind:     .substitution
		extra_u8: inline_u8
		type0:    base
		type1:    constraint
	}))
	if tp_bits != 0 && inline_u8 == 0 {
		st.set_tp_var_bits(tid, tp_bits)
	}
	st.substitution_map.set(key, tid)
	return tid
}

fn eq_tuple_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreTupleCtx(raw) }
	et := ctx.st.types.get_unchecked(id)
	if et.kind != .tuple || et.type0 != ctx.target || et.scalar1 != u32(ctx.elems.len)
		|| ((et.object_flags & of_is_readonly) != 0) != ctx.is_readonly {
		return false
	}
	for i in 0 .. ctx.elems.len {
		ee := ctx.st.tuple_elems.get(et.scalar0 + u32(i))
		if ee.element_type != ctx.elems[i].element_type || ee.flags != ctx.elems[i].flags
			|| ee.is_optional != ctx.elems[i].is_optional || ee.is_rest != ctx.elems[i].is_rest {
			return false
		}
	}
	return true
}

fn alloc_tuple_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreTupleCtx(raw) }
	es, tl := ctx.st.tuple_elems.alloc_slice(ctx.elems)
	mut obj_flags := of_object_flags_mask_tuple()
	if ctx.is_readonly {
		obj_flags |= of_is_readonly
	}
	mut tp_bits := u8(5)
	for e in ctx.elems {
		tp_bits &= ctx.st.known_tp_var_mask(e.element_type)
		if tp_bits == 0 {
			break
		}
	}
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one(TypeData{
		flags:        tf_object
		object_flags: obj_flags
		kind:         .tuple
		extra_u8:     inline_u8
		type0:        ctx.target
		type1:        mem.TypeId((ctx.fixed_len << 16) | (ctx.min_len & 0xffff))
		scalar0:      es
		scalar1:      tl
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

pub fn (mut st TypeStore) create_tuple_type(elems []TupleElementInfo, is_readonly bool, target mem.TypeId) mem.TypeId {
	mut min_len := u32(0)
	mut fixed_len := u32(0)
	mut combined := ElementFlags(0)
	mut seen_var := false
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(elems.len) ^ (u64(target) * u64(0x94d0_49bb_1331_11eb))
	if is_readonly {
		h ^= u64(0x517cc1b727220a95)
	}
	for e in elems {
		combined |= e.flags
		h ^= u64(e.element_type) + u64(e.flags) * 0x100000001b3 + (h << 6) + (h >> 2)
		h *= u64(0xbf58_476d_1ce4_e5b9)
		if (e.flags & elem_required) != 0 {
			min_len++
		}
		if (e.flags & elem_variable) != 0 {
			seen_var = true
		} else if !seen_var {
			fixed_len++
		}
	}
	h ^= h >> 31
	mut ctx := StoreTupleCtx{
		st:          unsafe { st }
		elems:       elems
		is_readonly: is_readonly
		target:      target
		min_len:     min_len
		fixed_len:   fixed_len
		combined:    combined
	}
	if st.shared {
		return mem.TypeId(st.shared_tuple_set.find_or_insert_ctx(u32(h ^ (h >> 32)),
			voidptr(&ctx), eq_tuple_cb, alloc_tuple_cb))
	}
	if existing := st.tuple_set.get(h) {
		et := st.get(existing)
		if et.type0 == target && et.scalar1 == u32(elems.len)
			&& ((et.object_flags & of_is_readonly) != 0) == is_readonly {
			mut match_all := true
			for i in 0 .. elems.len {
				ee := st.tuple_elems.get(et.scalar0 + u32(i))
				if ee.element_type != elems[i].element_type || ee.flags != elems[i].flags
					|| ee.is_optional != elems[i].is_optional || ee.is_rest != elems[i].is_rest {
					match_all = false
					break
				}
			}
			if match_all {
				return existing
			}
		}
	}
	tid := mem.TypeId(alloc_tuple_cb(voidptr(&ctx)))
	st.tuple_set.set(h, tid)
	return tid
}

@[inline]
fn of_object_flags_mask_tuple() ObjectFlags {
	return of_tuple | of_reference
}

fn eq_type_ref_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreTypeListCtx(raw) }
	et := ctx.st.types.get_unchecked(id)
	if et.kind != .type_reference || et.type0 != ctx.origin || et.scalar1 != u32(ctx.items.len)
		|| et.scalar0 == 0 || _unlikely_(isnil(ctx.st.type_lists.base)) {
		return false
	}
	v := unsafe { &ctx.st.type_lists.base[et.scalar0] }
	if et.scalar1 == 1 {
		return unsafe { v[0] == u32(ctx.items[0]) }
	}
	for i in 0 .. ctx.items.len {
		if unsafe { v[i] != u32(ctx.items[i]) } {
			return false
		}
	}
	return true
}

@[direct_array_access]
fn alloc_type_ref_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreTypeListCtx(raw) }
	ls, ln := ctx.st.alloc_type_list(ctx.items)
	target_data := ctx.st.types.get_unchecked(u32(ctx.origin))
	mut tp_bits := u8(4)
	if (target_data.object_flags & of_alias_target) == 0
		&& ((target_data.kind == .interface && (target_data.object_flags & of_anonymous) == 0)
			|| (target_data.kind == .object && (target_data.object_flags & of_class) != 0))
		&& (ctx.st.get_tp_var_bits(ctx.origin) & 3) == 1 {
		tp_bits = u8(5)
	}
	for m in ctx.items {
		tp_bits &= ctx.st.known_tp_var_mask(m)
		if tp_bits == 0 {
			break
		}
	}
	inline_u8 := if (tp_bits & 5) == 5 { tp_bits << 4 } else { u8(0) }
	tid := ctx.st.types.alloc_one(TypeData{
		flags:        tf_object
		object_flags: of_reference | (target_data.object_flags & of_tuple)
		kind:         .type_reference
		extra_u8:     inline_u8
		symbol:       target_data.symbol
		type0:        ctx.origin
		scalar0:      ls
		scalar1:      ln
	})
	if tp_bits != 0 && inline_u8 == 0 {
		ctx.st.set_tp_var_bits(mem.TypeId(tid), tp_bits)
	}
	return tid
}

@[noinline]
fn (mut st TypeStore) create_type_ref_single_miss_slow(target mem.TypeId, type_args []mem.TypeId, sk u64, fh u64) mem.TypeId {
	st.shared_single_tr_cache.prefetch_write_hashed(fh)
	h := hash_type_list(type_args) ^ (u64(target) * u64(0x9e37_79b9_7f4a_7c15))
	mut ctx := StoreTypeListCtx{
		st:     unsafe { st }
		items:  type_args
		origin: target
	}
	tid := st.shared_type_ref_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
		eq_type_ref_cb, alloc_type_ref_cb)
	st.shared_single_tr_cache.put_hashed(sk, fh, tid)
	return mem.TypeId(tid)
}

@[noinline]
fn (mut st TypeStore) create_type_ref_pair_miss_slow(target mem.TypeId, type_args []mem.TypeId, h u64, pk u64, fh u64) mem.TypeId {
	st.shared_pair_tr_cache.prefetch_write_hashed(fh)
	mut ctx := StoreTypeListCtx{
		st:     unsafe { st }
		items:  type_args
		origin: target
	}
	tid := st.shared_type_ref_set.find_or_insert_ctx(u32(h ^ (h >> 32)), voidptr(&ctx),
		eq_type_ref_cb, alloc_type_ref_cb)
	st.shared_pair_tr_cache.put_hashed(pk, fh, tid)
	return mem.TypeId(tid)
}

@[direct_array_access]
pub fn (mut st TypeStore) create_type_reference(target mem.TypeId, type_args []mem.TypeId) mem.TypeId {
	if type_args.len == 0 {
		return target
	}
	if st.shared && type_args.len == 1 && !isnil(st.shared_single_tr_cache) {
		sk := (u64(target) << 32) | u64(type_args[0])
		fh := fast_pair_hash(sk)
		if cached := st.shared_single_tr_cache.get_with_hash(sk, fh) {
			return mem.TypeId(cached)
		}
		return st.create_type_ref_single_miss_slow(target, type_args, sk, fh)
	}
	h := hash_type_list(type_args) ^ (u64(target) * u64(0x9e37_79b9_7f4a_7c15))
	if st.shared && type_args.len == 2 && !isnil(st.shared_pair_tr_cache) {
		pk := if h <= 1 { h ^ u64(0x9e37_79b9_7f4a_7c15) } else { h }
		fh := fast_pair_hash(pk)
		if cached := st.shared_pair_tr_cache.get_with_hash(pk, fh) {
			et := st.types.get_unchecked(cached)
			if et.kind == .type_reference && et.type0 == target && et.scalar1 == 2
				&& st.type_list_matches(et.scalar0, type_args) {
				return mem.TypeId(cached)
			}
		}
		return st.create_type_ref_pair_miss_slow(target, type_args, h, pk, fh)
	}
	mut ctx := StoreTypeListCtx{
		st:     unsafe { st }
		items:  type_args
		origin: target
	}
	if st.shared {
		return mem.TypeId(st.shared_type_ref_set.find_or_insert_ctx(u32(h ^ (h >> 32)),
			voidptr(&ctx), eq_type_ref_cb, alloc_type_ref_cb))
	}
	if existing := st.instantiated_map.get(h) {
		et := st.get(existing)
		if et.type0 == target && et.scalar1 == u32(type_args.len)
			&& st.type_list_matches(et.scalar0, type_args) {
			return existing
		}
	}
	tid := mem.TypeId(alloc_type_ref_cb(voidptr(&ctx)))
	st.instantiated_map.set(h, tid)
	return tid
}

struct StoreAliasInstCtx {
mut:
	st     &TypeStore = unsafe { nil }
	sym_id GlobalSymbolId
	args   []mem.TypeId
	result mem.TypeId
}

fn eq_alias_inst_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreAliasInstCtx(raw) }
	ad := ctx.st.alias_insts.get(id)
	if ad.sym_id != ctx.sym_id || ad.args_len != u32(ctx.args.len) {
		return false
	}
	return ctx.st.type_list_matches(ad.args_start, ctx.args)
}

fn alloc_alias_inst_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreAliasInstCtx(raw) }
	ls, ln := ctx.st.alloc_type_list(ctx.args)
	return ctx.st.alias_insts.alloc_one(AliasInstData{
		sym_id:     ctx.sym_id
		args_start: ls
		args_len:   ln
		result:     ctx.result
	})
}

pub fn (st &TypeStore) lookup_alias_inst(key u64, sym_id GlobalSymbolId, args []mem.TypeId) ?mem.TypeId {
	mut ctx := StoreAliasInstCtx{
		st:     unsafe { st }
		sym_id: sym_id
		args:   args
	}
	if st.shared {
		id := st.shared_alias_inst_set.find_ctx(u32(key ^ (key >> 32)), voidptr(&ctx),
			eq_alias_inst_cb)
		if id != 0 {
			return st.alias_insts.get(id).result
		}
		return none
	}
	mut cur := st.alias_inst_map.get_or_default(key, 0)
	for cur != 0 {
		ad := st.alias_insts.get(cur)
		if ad.sym_id == sym_id && ad.args_len == u32(args.len)
			&& st.type_list_matches(ad.args_start, args) {
			return ad.result
		}
		cur = ad.next
	}
	return none
}

pub fn (mut st TypeStore) store_alias_inst(key u64, sym_id GlobalSymbolId, args []mem.TypeId, res mem.TypeId) mem.TypeId {
	mut ctx := StoreAliasInstCtx{
		st:     unsafe { st }
		sym_id: sym_id
		args:   args
		result: res
	}
	if st.shared {
		id := st.shared_alias_inst_set.find_or_insert_ctx(u32(key ^ (key >> 32)),
			voidptr(&ctx), eq_alias_inst_cb, alloc_alias_inst_cb)
		return st.alias_insts.get(id).result
	}
	head := st.alias_inst_map.get_or_default(key, 0)
	ls, ln := st.alloc_type_list(args)
	id := st.alias_insts.alloc_one(AliasInstData{
		sym_id:     sym_id
		args_start: ls
		args_len:   ln
		result:     res
		next:       head
	})
	st.alias_inst_map.set(key, id)
	return res
}

@[inline]
fn alias_inst_l1_slot(key u64) int {
	return int(((key * u64(0x9e37_79b9_7f4a_7c15)) >> 52) & u64(worker_alias_inst_l1_slots - 1))
}

@[inline]
pub fn (mut st TypeStore) lookup_alias_inst_worker(worker_id int, key u64, sym_id GlobalSymbolId, args []mem.TypeId) ?mem.TypeId {
	lidx := alias_inst_l1_slot(key)
	mut wc := if worker_id >= 0 && worker_id < 64 {
		unsafe { st.get_worker_cycle_cache(worker_id) }
	} else {
		unsafe { &WorkerShadowCache(nil) }
	}
	if !isnil(wc) && wc.alias_inst_l1_k[lidx] == key {
		ad_id := wc.alias_inst_l1_ids[lidx]
		if ad_id != 0 {
			ad := st.alias_insts.get(ad_id)
			if ad.sym_id == sym_id && ad.args_len == u32(args.len)
				&& st.type_list_matches(ad.args_start, args) {
				return ad.result
			}
		}
	}
	mut found_id := u32(0)
	if st.shared {
		mut ctx := StoreAliasInstCtx{
			st:     unsafe { st }
			sym_id: sym_id
			args:   args
		}
		found_id = st.shared_alias_inst_set.find_ctx(u32(key ^ (key >> 32)), voidptr(&ctx),
			eq_alias_inst_cb)
	} else {
		mut cur := st.alias_inst_map.get_or_default(key, 0)
		for cur != 0 {
			ad := st.alias_insts.get(cur)
			if ad.sym_id == sym_id && ad.args_len == u32(args.len)
				&& st.type_list_matches(ad.args_start, args) {
				found_id = cur
				break
			}
			cur = ad.next
		}
	}
	if found_id != 0 {
		if isnil(wc) && worker_id >= 0 && worker_id < 64 {
			wc = st.ensure_worker_shadow_cache(worker_id) or {
				unsafe { &WorkerShadowCache(nil) }
			}
		}
		if !isnil(wc) {
			wc.alias_inst_l1_k[lidx] = key
			wc.alias_inst_l1_ids[lidx] = found_id
		}
		return st.alias_insts.get(found_id).result
	}
	return none
}

@[inline]
pub fn (mut st TypeStore) store_alias_inst_worker(worker_id int, key u64, sym_id GlobalSymbolId, args []mem.TypeId, res mem.TypeId) mem.TypeId {
	mut id := u32(0)
	if st.shared {
		mut ctx := StoreAliasInstCtx{
			st:     unsafe { st }
			sym_id: sym_id
			args:   args
			result: res
		}
		id = st.shared_alias_inst_set.find_or_insert_ctx(u32(key ^ (key >> 32)),
			voidptr(&ctx), eq_alias_inst_cb, alloc_alias_inst_cb)
	} else {
		head := st.alias_inst_map.get_or_default(key, 0)
		ls, ln := st.alloc_type_list(args)
		id = st.alias_insts.alloc_one(AliasInstData{
			sym_id:     sym_id
			args_start: ls
			args_len:   ln
			result:     res
			next:       head
		})
		st.alias_inst_map.set(key, id)
	}
	if id != 0 && worker_id >= 0 && worker_id < 64 {
		mut wc := st.ensure_worker_shadow_cache(worker_id) or {
			unsafe { &WorkerShadowCache(nil) }
		}
		if !isnil(wc) {
			lidx := alias_inst_l1_slot(key)
			wc.alias_inst_l1_k[lidx] = key
			wc.alias_inst_l1_ids[lidx] = id
		}
	}
	return st.alias_insts.get(id).result
}

struct StoreCondShadowCtx {
mut:
	st         &TypeStore  = unsafe { nil }
	args       &mem.TypeId = unsafe { nil }
	args_len   int
	root_ty    mem.TypeId
	alias_sym  GlobalSymbolId
	flags_mode u16
	hash64     u64
	result     mem.TypeId
	inst_cost  u32
}

fn eq_cond_shadow_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreCondShadowCtx(raw) }
	ce := ctx.st.shadow_state.cond_shadows.get(id)
	if ce.hash64 != ctx.hash64 || ce.root_ty != ctx.root_ty
		|| ce.alias_sym != ctx.alias_sym || ce.flags_mode != ctx.flags_mode
		|| ce.args_len != u16(ctx.args_len) {
		return false
	}
	if ctx.args_len == 0 {
		return true
	}
	return ctx.st.type_list_matches_ptr(ce.args_start, ctx.args, ctx.args_len)
}

fn alloc_cond_shadow_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreCondShadowCtx(raw) }
	ls, ln := ctx.st.alloc_type_list_raw(ctx.args, ctx.args_len)
	return ctx.st.shadow_state.cond_shadows.alloc_one(CondShadowEntry{
		root_ty:    ctx.root_ty
		alias_sym:  ctx.alias_sym
		flags_mode: ctx.flags_mode
		args_len:   u16(ln)
		hash64:     ctx.hash64
		args_start: ls
		result:     ctx.result
		inst_cost:  ctx.inst_cost
	})
}

@[inline]
fn (st &TypeStore) get_shadow_state() &ShadowRuntimeState {
	return if st.shared {
		unsafe { &ShadowRuntimeState(voidptr(mem.atomic_load_rlx_u64(&u64(&st.shadow_state)))) }
	} else {
		st.shadow_state
	}
}

@[inline]
pub fn (st &TypeStore) get_cond_shadow(id u32) &CondShadowEntry {
	return st.get_shadow_state().cond_shadows.get(id)
}

@[inline]
pub fn (st &TypeStore) get_shadow_root_meta(id u32) &ShadowRootMeta {
	return st.get_shadow_state().shadow_root_metas.get(id)
}

@[noinline]
fn (mut st TypeStore) ensure_shadow_state() &ShadowRuntimeState {
	cur := if st.shared {
		unsafe { &ShadowRuntimeState(voidptr(mem.atomic_load_acq_u64(&u64(&st.shadow_state)))) }
	} else {
		st.shadow_state
	}
	if !isnil(cur) {
		return cur
	}
	fresh := mem.alloc_noscan_array[ShadowRuntimeState](1)
	unsafe {
		C.memset(fresh, 0, sizeof(ShadowRuntimeState))
	}
	if st.shared {
		if mem.atomic_cas_acq_rel_u64(unsafe { &u64(&st.shadow_state) }, 0, u64(voidptr(fresh))) {
			return fresh
		}
		mem.free_noscan(fresh)
		return unsafe { &ShadowRuntimeState(voidptr(mem.atomic_load_acq_u64(&u64(&st.shadow_state)))) }
	}
	st.shadow_state = fresh
	return fresh
}

@[inline]
pub fn (st &TypeStore) has_shadow_root_bit(root_ty mem.TypeId) bool {
	ss := if st.shared {
		unsafe { &ShadowRuntimeState(voidptr(mem.atomic_load_rlx_u64(&u64(&st.shadow_state)))) }
	} else {
		st.shadow_state
	}
	if isnil(ss) {
		return false
	}
	h := (u32(root_ty) * u32(0x9e37_79b1)) >> 19
	widx := int((h >> 6) & 127)
	bit := u64(1) << (h & 63)
	w := if st.shared {
		mem.atomic_load_rlx_u64(&ss.bloom[widx])
	} else {
		ss.bloom[widx]
	}
	return (w & bit) != 0
}

@[inline]
pub fn (mut st TypeStore) set_shadow_root_bit(root_ty mem.TypeId) {
	mut ss := st.ensure_shadow_state()
	h := (u32(root_ty) * u32(0x9e37_79b1)) >> 19
	widx := int((h >> 6) & 127)
	bit := u64(1) << (h & 63)
	if st.shared {
		cond_work_fetch_or_u64(unsafe { &ss.bloom[widx] }, bit)
	} else {
		ss.bloom[widx] |= bit
	}
}

@[inline]
pub fn (mut st TypeStore) ensure_worker_shadow_cache(worker_id int) ?&WorkerShadowCache {
	if worker_id < 0 || worker_id >= 64 {
		return none
	}
	mut ss := st.ensure_shadow_state()
	mut p := if st.shared {
		unsafe { &WorkerShadowCache(voidptr(mem.atomic_load_acq_u64(&u64(&ss.worker_caches[worker_id])))) }
	} else {
		ss.worker_caches[worker_id]
	}
	if isnil(p) {
		p = mem.alloc_noscan_array[WorkerShadowCache](1)
		if st.shared {
			if !mem.atomic_cas_acq_rel_u64(unsafe { &u64(&ss.worker_caches[worker_id]) },
				0, u64(voidptr(p))) {
				mem.free_noscan(p)
				return unsafe { &WorkerShadowCache(voidptr(mem.atomic_load_acq_u64(&u64(&ss.worker_caches[worker_id])))) }
			}
		} else {
			ss.worker_caches[worker_id] = p
		}
	}
	return p
}

@[inline; unsafe]
pub fn (st &TypeStore) get_worker_cycle_cache(worker_id int) &WorkerShadowCache {
	if worker_id < 0 || worker_id >= 64 {
		return unsafe { &WorkerShadowCache(nil) }
	}
	ss := st.get_shadow_state()
	if isnil(ss) {
		return unsafe { &WorkerShadowCache(nil) }
	}
	return if st.shared {
		unsafe { &WorkerShadowCache(voidptr(mem.atomic_load_rlx_u64(&u64(&ss.worker_caches[worker_id])))) }
	} else {
		ss.worker_caches[worker_id]
	}
}

pub fn (st &TypeStore) lookup_cond_shadow(hash64 u64, root_ty mem.TypeId, alias_sym GlobalSymbolId, flags_mode u16, args &mem.TypeId, args_len int) u32 {
	ss := st.get_shadow_state()
	if isnil(ss) {
		return 0
	}
	if st.shared {
		if isnil(st.shared_cond_shadow_set) {
			return 0
		}
		mut ctx := StoreCondShadowCtx{
			st:         unsafe { st }
			args:       unsafe { args }
			args_len:   args_len
			root_ty:    root_ty
			alias_sym:  alias_sym
			flags_mode: flags_mode
			hash64:     hash64
		}
		return st.shared_cond_shadow_set.find_ctx(u32(hash64 ^ (hash64 >> 32)), voidptr(&ctx),
			eq_cond_shadow_cb)
	}
	if ss.cond_shadow_map.count() == 0 {
		return 0
	}
	mut cur := ss.cond_shadow_map.get_or_default(hash64, 0)
	for cur != 0 {
		ce := ss.cond_shadows.get(cur)
		if ce.hash64 == hash64 && ce.root_ty == root_ty && ce.alias_sym == alias_sym
			&& ce.flags_mode == flags_mode && ce.args_len == u16(args_len) && (args_len == 0
			|| st.type_list_matches_ptr(ce.args_start, args, args_len)) {
			return cur
		}
		cur = ce.next
	}
	return 0
}

pub fn (mut st TypeStore) store_cond_shadow(hash64 u64, root_ty mem.TypeId, alias_sym GlobalSymbolId, flags_mode u16, args &mem.TypeId, args_len int, res mem.TypeId, inst_cost u32) u32 {
	mut ss := st.ensure_shadow_state()
	if st.shared {
		if isnil(st.shared_cond_shadow_set) {
			return 0
		}
		mut ctx := StoreCondShadowCtx{
			st:         unsafe { st }
			args:       unsafe { args }
			args_len:   args_len
			root_ty:    root_ty
			alias_sym:  alias_sym
			flags_mode: flags_mode
			hash64:     hash64
			result:     res
			inst_cost:  inst_cost
		}
		return st.shared_cond_shadow_set.find_or_insert_ctx(u32(hash64 ^ (hash64 >> 32)),
			voidptr(&ctx), eq_cond_shadow_cb, alloc_cond_shadow_cb)
	}
	head := if ss.cond_shadow_map.count() == 0 {
		u32(0)
	} else {
		ss.cond_shadow_map.get_or_default(hash64, 0)
	}
	mut cur := head
	for cur != 0 {
		ce := ss.cond_shadows.get(cur)
		if ce.hash64 == hash64 && ce.root_ty == root_ty && ce.alias_sym == alias_sym
			&& ce.flags_mode == flags_mode && ce.args_len == u16(args_len) && (args_len == 0
			|| st.type_list_matches_ptr(ce.args_start, args, args_len)) {
			return cur
		}
		cur = ce.next
	}
	if ss.cond_shadows.reserve_items == 0 {
		ss.cond_shadows = new_flat_slab_init[CondShadowEntry](false, 4 * 1024 * 1024,
			4096, 16384)
	}
	ls, ln := st.alloc_type_list_raw(args, args_len)
	id := ss.cond_shadows.alloc_one(CondShadowEntry{
		root_ty:    root_ty
		alias_sym:  alias_sym
		flags_mode: flags_mode
		args_len:   u16(ln)
		hash64:     hash64
		args_start: ls
		result:     res
		inst_cost:  inst_cost
		next:       head
	})
	ss.cond_shadow_map.set(hash64, id)
	return id
}

@[inline]
pub fn (st &TypeStore) lookup_shadow_root_meta(root_ty mem.TypeId) u32 {
	if st.shared {
		if !isnil(st.shared_shadow_meta_map) {
			return st.shared_shadow_meta_map.get(u64(root_ty)) or { u32(0) }
		}
		return 0
	}
	ss := st.get_shadow_state()
	if isnil(ss) || ss.shadow_meta_map.count() == 0 {
		return 0
	}
	return ss.shadow_meta_map.get_or_default(u64(root_ty), 0)
}

pub fn (mut st TypeStore) store_shadow_root_meta(meta ShadowRootMeta) u32 {
	existing := st.lookup_shadow_root_meta(meta.root_ty)
	if existing != 0 {
		return existing
	}
	mut ss := st.ensure_shadow_state()
	if !st.shared && ss.shadow_root_metas.reserve_items == 0 {
		ss.shadow_root_metas = new_flat_slab_init[ShadowRootMeta](false, 4 * 1024 * 1024,
			4096, 16384)
	}
	id := ss.shadow_root_metas.alloc_one(meta)
	if st.shared {
		if !isnil(st.shared_shadow_meta_map) {
			return st.shared_shadow_meta_map.insert_or_get(u64(meta.root_ty), id)
		}
		return id
	}
	ss.shadow_meta_map.set(u64(meta.root_ty), id)
	return id
}

struct StoreMappedCtx {
mut:
	st           &TypeStore = unsafe { nil }
	object_flags ObjectFlags
	alias_sym    GlobalSymbolId
	type0        mem.TypeId
	type1        mem.TypeId
	type2        mem.TypeId
	type3        mem.TypeId
	scalar0      u32
	scalar1      u32
	scalar2      u32
}

fn eq_mapped_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreMappedCtx(raw) }
	d := ctx.st.get(mem.TypeId(id))
	if d.kind != .mapped || d.object_flags != ctx.object_flags || d.type0 != ctx.type0
		|| d.type1 != ctx.type1 || d.scalar0 != ctx.scalar0 || d.scalar1 != ctx.scalar1 {
		return false
	}
	ex := ctx.st.type_extra_of(d)
	return ex.alias_sym == u32(ctx.alias_sym) && ex.type2 == ctx.type2 && ex.type3 == ctx.type3
		&& ex.scalar2 == ctx.scalar2
}

fn alloc_mapped_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreMappedCtx(raw) }
	eid := ctx.st.type_extras.alloc_one(TypeExtra{
		type2:     ctx.type2
		type3:     ctx.type3
		scalar2:   ctx.scalar2
		alias_sym: u32(ctx.alias_sym)
	})
	return ctx.st.types.alloc_one(TypeData{
		flags:        tf_object
		object_flags: ctx.object_flags
		kind:         .mapped
		extra_u8:     type_extra_flag
		symbol:       eid
		type0:        ctx.type0
		type1:        ctx.type1
		scalar0:      ctx.scalar0
		scalar1:      ctx.scalar1
	})
}

pub fn (mut st TypeStore) get_mapped_type_raw(object_flags ObjectFlags, alias_sym GlobalSymbolId, tp mem.TypeId, tmpl mem.TypeId, con mem.TypeId, name_ty mem.TypeId, mod_bits u32, node_id u32, file_id u32) mem.TypeId {
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(tp)
	h = (h ^ u64(tmpl)) * u64(0xbf58_476d_1ce4_e5b9)
	h = (h ^ u64(con)) * u64(0x94d0_49bb_1331_11eb)
	h = (h ^ ((u64(alias_sym) << 32) | u64(mod_bits))) * u64(0xbf58_476d_1ce4_e5b9)
	h = (h ^ ((u64(node_id) << 32) | u64(file_id))) ^ u64(name_ty) ^ u64(object_flags)
	h ^= h >> 31
	mut ctx := StoreMappedCtx{
		st:           unsafe { st }
		object_flags: object_flags
		alias_sym:    alias_sym
		type0:        tp
		type1:        tmpl
		type2:        con
		type3:        name_ty
		scalar0:      mod_bits
		scalar1:      node_id
		scalar2:      file_id
	}
	if st.shared {
		return mem.TypeId(st.shared_mapped_set.find_or_insert_ctx(u32(h ^ (h >> 32)),
			voidptr(&ctx), eq_mapped_cb, alloc_mapped_cb))
	}
	if existing := st.mapped_set.get(h) {
		if eq_mapped_cb(voidptr(&ctx), u32(existing)) {
			return existing
		}
	}
	tid := mem.TypeId(alloc_mapped_cb(voidptr(&ctx)))
	st.mapped_set.set(h, tid)
	return tid
}

struct StoreCondCtx {
mut:
	st           &TypeStore = unsafe { nil }
	check_t      mem.TypeId
	extends_t    mem.TypeId
	true_t       mem.TypeId
	false_t      mem.TypeId
	store_root   u32
	store_mapper u32
	is_rooted    bool
}

fn eq_cond_cb(raw voidptr, id u32) bool {
	ctx := unsafe { &StoreCondCtx(raw) }
	d := ctx.st.get(mem.TypeId(id))
	if d.kind != .conditional || d.flags != tf_conditional || d.object_flags != 0
		|| d.extra_u8 != type_extra_flag || d.type0 != ctx.check_t || d.type1 != ctx.extends_t
		|| d.scalar0 != ctx.store_root || d.scalar1 != ctx.store_mapper {
		return false
	}
	ex := ctx.st.type_extra_of(d)
	if ex.alias_sym != 0 || ex.scalar2 != 0 {
		return false
	}
	// Rooted conditionals with a non-function mapper are uniquely identified by
	// (check_t, extends_t, store_root, store_mapper); skip reading ex.type2/ex.type3
	// so concurrent lazy CAS writes cannot affect dedup or race under TSan.
	if ctx.is_rooted {
		return true
	}
	return ex.type2 == ctx.true_t && ex.type3 == ctx.false_t
}

fn alloc_cond_cb(raw voidptr) u32 {
	mut ctx := unsafe { &StoreCondCtx(raw) }
	return u32(ctx.st.alloc_conditional_type(ctx.check_t, ctx.extends_t, ctx.true_t,
		ctx.false_t, ctx.store_root, ctx.store_mapper))
}

pub fn (mut st TypeStore) get_or_alloc_conditional_type(check_t mem.TypeId, extends_t mem.TypeId, true_t mem.TypeId, false_t mem.TypeId, store_root u32, store_mapper u32) mem.TypeId {
	is_rooted := store_root != 0 && store_mapper != 0
		&& st.mappers.get(store_mapper).kind() != .function
	mut h := u64(0x9e37_79b9_7f4a_7c15) ^ u64(check_t)
	h = (h ^ u64(extends_t)) * u64(0xbf58_476d_1ce4_e5b9)
	if !is_rooted {
		h = (h ^ u64(true_t)) * u64(0x94d0_49bb_1331_11eb)
		h = (h ^ u64(false_t)) * u64(0xbf58_476d_1ce4_e5b9)
	}
	h = (h ^ ((u64(store_root) << 32) | u64(store_mapper))) * u64(0x94d0_49bb_1331_11eb)
	h ^= h >> 31
	mut ctx := StoreCondCtx{
		st:           unsafe { st }
		check_t:      check_t
		extends_t:    extends_t
		true_t:       true_t
		false_t:      false_t
		store_root:   store_root
		store_mapper: store_mapper
		is_rooted:    is_rooted
	}
	if st.shared {
		return mem.TypeId(st.shared_cond_set.find_or_insert_ctx(u32(h ^ (h >> 32)),
			voidptr(&ctx), eq_cond_cb, alloc_cond_cb))
	}
	if existing := st.cond_set.get(h) {
		if eq_cond_cb(voidptr(&ctx), u32(existing)) {
			return existing
		}
	}
	tid := mem.TypeId(alloc_cond_cb(voidptr(&ctx)))
	st.cond_set.set(h, tid)
	return tid
}

// reclaim_retired frees superseded shard buffers across all shared store tables at a quiesced safe-point.
pub fn (mut st TypeStore) reclaim_retired() {
	if !st.shared || st.freed {
		return
	}
	unsafe {
		if !isnil(st.shared_str_lit_map) {
			st.shared_str_lit_map.reclaim_retired()
		}
		mut fresh_str_map := &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_fresh_str_lit_map))))
		if !isnil(fresh_str_map) {
			fresh_str_map.reclaim_retired()
		}
		if !isnil(st.shared_num_lit_map) {
			st.shared_num_lit_map.reclaim_retired()
		}
		mut fresh_num_map := &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_fresh_num_lit_map))))
		if !isnil(fresh_num_map) {
			fresh_num_map.reclaim_retired()
		}
		mut bigint_lit_map := &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_bigint_lit_map))))
		if !isnil(bigint_lit_map) {
			bigint_lit_map.reclaim_retired()
		}
		mut index_map := &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_index_map))))
		if !isnil(index_map) {
			index_map.reclaim_retired()
		}
		if !isnil(st.shared_indexed_access) {
			st.shared_indexed_access.reclaim_retired()
		}
		mut indexed_access_ex := &mem.SharedHandleSet(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_indexed_access_ex))))
		if !isnil(indexed_access_ex) {
			indexed_access_ex.reclaim_retired()
		}
		mut string_map := &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_string_map))))
		if !isnil(string_map) {
			string_map.reclaim_retired()
		}
		mut substitution_map := &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_substitution_map))))
		if !isnil(substitution_map) {
			substitution_map.reclaim_retired()
		}
		if !isnil(st.shared_type_ref_set) {
			st.shared_type_ref_set.reclaim_retired()
		}
		if !isnil(st.shared_union_set) {
			st.shared_union_set.reclaim_retired()
		}
		if !isnil(st.shared_intersection_set) {
			st.shared_intersection_set.reclaim_retired()
		}
		if !isnil(st.shared_tuple_set) {
			st.shared_tuple_set.reclaim_retired()
		}
		if !isnil(st.shared_members_set) {
			st.shared_members_set.reclaim_retired()
		}
		if !isnil(st.shared_array_mapper) {
			st.shared_array_mapper.reclaim_retired()
		}
		if !isnil(st.shared_alias_inst_set) {
			st.shared_alias_inst_set.reclaim_retired()
		}
		if !isnil(st.shared_mapped_set) {
			st.shared_mapped_set.reclaim_retired()
		}
		if !isnil(st.shared_cond_set) {
			st.shared_cond_set.reclaim_retired()
		}
		mut sig_pred_map := &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_sig_pred_map))))
		if !isnil(sig_pred_map) {
			sig_pred_map.reclaim_retired()
		}
		if !isnil(st.shared_sig_mat_map) {
			st.shared_sig_mat_map.reclaim_retired()
		}
		if !isnil(st.shared_evaluated_mapped) {
			st.shared_evaluated_mapped.reclaim_retired()
		}
		if !isnil(st.shared_this_types) {
			st.shared_this_types.reclaim_retired()
		}
		mut fn_type_by_sig := &mem.SharedPairMap(voidptr(mem.atomic_load_acq_u64(&u64(&st.shared_fn_type_by_sig))))
		if !isnil(fn_type_by_sig) {
			fn_type_by_sig.reclaim_retired()
		}
		mut ups := &UnionPropStore(voidptr(mem.atomic_load_acq_u64(&u64(&st.union_prop_store))))
		if !isnil(ups) {
			ups.reclaim_retired()
		}
		if !isnil(st.fast_members_cache) {
			st.fast_members_cache.reclaim_retired()
		}
		if !isnil(st.shared_inst_cache) {
			st.shared_inst_cache.reclaim_retired()
		}
		if !isnil(st.shared_sig_inst_cache) {
			st.shared_sig_inst_cache.reclaim_retired()
		}
		if !isnil(st.fast_pair_union_cache) {
			st.fast_pair_union_cache.reclaim_retired()
		}
		if !isnil(st.shared_union2_cache) {
			st.shared_union2_cache.reclaim_retired()
		}
		if !isnil(st.fast_pair_isect_cache) {
			st.fast_pair_isect_cache.reclaim_retired()
		}
		if !isnil(st.shared_intersect2_cache) {
			st.shared_intersect2_cache.reclaim_retired()
		}
		if !isnil(st.shared_cond_shadow_set) {
			st.shared_cond_shadow_set.reclaim_retired()
		}
		if !isnil(st.shared_shadow_meta_map) {
			st.shared_shadow_meta_map.reclaim_retired()
		}
		if !isnil(st.fast_simple_mapper) {
			st.fast_simple_mapper.reclaim_retired()
		}
		if !isnil(st.fast_merged_mapper) {
			st.fast_merged_mapper.reclaim_retired()
		}
		if !isnil(st.shared_resolved_sym_cache) {
			st.shared_resolved_sym_cache.reclaim_retired()
		}
		if !isnil(st.shared_anon_obj_cache) {
			st.shared_anon_obj_cache.reclaim_retired()
		}
	}
}

pub fn (mut st TypeStore) free() {
	if st.freed {
		return
	}
	st.freed = true
	st.types.free()
	st.type_extras.free()
	st.signatures.free()
	st.type_lists.free()
	st.sig_lists.free()
	st.tuple_elems.free()
	st.sig_params.free()
	st.props.free()
	st.prop_extras.free()
	st.prop_map_bufs.free()
	st.prop_map_bytes.free()
	st.sig_predicates.free()
	st.indices.free()
	st.members.free()
	st.members_ids.free()
	st.rm_plain_layouts.free()
	st.plain_bit_words.free()
	st.lazy_members.free()
	st.lazy_members_ids.free()
	st.lazy_prop_types.free()
	st.mappers.free()
	st.mapper_pairs.free()
	st.alias_insts.free()
	if !isnil(st.shadow_state) {
		st.shadow_state.cond_shadows.free()
		st.shadow_state.shadow_root_metas.free()
		if !st.shared {
			st.shadow_state.cond_shadow_map.free()
			st.shadow_state.shadow_meta_map.free()
		}
		for wi in 0 .. 64 {
			if !isnil(st.shadow_state.worker_caches[wi]) {
				mem.free_noscan(st.shadow_state.worker_caches[wi])
				st.shadow_state.worker_caches[wi] = unsafe { nil }
			}
		}
		mem.free_noscan(st.shadow_state)
		st.shadow_state = unsafe { nil }
	}
	if !isnil(st.cond_work) {
		st.cond_work.free()
		unsafe {
			free(st.cond_work)
			st.cond_work = nil
		}
	}
	for li in 0 .. int(max_slab_tls_lanes) {
		if !isnil(st.simple_mapper_l1[li]) {
			mem.free_noscan(st.simple_mapper_l1[li])
			st.simple_mapper_l1[li] = unsafe { nil }
		}
	}
	if !isnil(st.array_mapper_l1) {
		mem.free_noscan(st.array_mapper_l1)
		st.array_mapper_l1 = unsafe { nil }
	}
	st.fn_types_by_sig.free()
	st.sig_members_by_sig.free()
	st.tp_var_bits.free()
	st.sig_tp_var_bits.free()
	st.tp_mask_slab.free()
	st.sig_tp_mask_slab.free()
	st.bf_has_mod_bits.free()
	st.has_this_type_bits.free()
	if !isnil(st.arena_base) {
		$if (linux || macos) && !freestanding && !syscalls {
			if st.arena_reserve_bytes > 0 {
				unsafe {
					C.munmap(st.arena_base, uint(st.arena_reserve_bytes))
				}
			}
		}
		st.arena_base = unsafe { nil }
		st.arena_reserve_bytes = 0
	}
	if !isnil(st.union_prop_store) {
		st.union_prop_store.free()
		unsafe {
			free(st.union_prop_store)
			st.union_prop_store = nil
		}
	}
	if !isnil(st.inter_prop_store) {
		st.inter_prop_store.free()
		unsafe {
			free(st.inter_prop_store)
			st.inter_prop_store = nil
		}
	}
	if st.shared {
		unsafe {
			if !isnil(st.shared_str_lit_map) {
				st.shared_str_lit_map.free()
				free(st.shared_str_lit_map)
				st.shared_str_lit_map = nil
			}
			if !isnil(st.shared_fresh_str_lit_map) {
				st.shared_fresh_str_lit_map.free()
				free(st.shared_fresh_str_lit_map)
				st.shared_fresh_str_lit_map = nil
			}
			if !isnil(st.shared_num_lit_map) {
				st.shared_num_lit_map.free()
				free(st.shared_num_lit_map)
				st.shared_num_lit_map = nil
			}
			if !isnil(st.shared_fresh_num_lit_map) {
				st.shared_fresh_num_lit_map.free()
				free(st.shared_fresh_num_lit_map)
				st.shared_fresh_num_lit_map = nil
			}
			if !isnil(st.shared_bigint_lit_map) {
				st.shared_bigint_lit_map.free()
				free(st.shared_bigint_lit_map)
				st.shared_bigint_lit_map = nil
			}
			if !isnil(st.shared_index_map) {
				st.shared_index_map.free()
				free(st.shared_index_map)
				st.shared_index_map = nil
			}
			if !isnil(st.shared_indexed_access) {
				st.shared_indexed_access.free()
				free(st.shared_indexed_access)
				st.shared_indexed_access = nil
			}
			if !isnil(st.shared_indexed_access_ex) {
				st.shared_indexed_access_ex.free()
				free(st.shared_indexed_access_ex)
				st.shared_indexed_access_ex = nil
			}
			if !isnil(st.shared_string_map) {
				st.shared_string_map.free()
				free(st.shared_string_map)
				st.shared_string_map = nil
			}
			if !isnil(st.shared_substitution_map) {
				st.shared_substitution_map.free()
				free(st.shared_substitution_map)
				st.shared_substitution_map = nil
			}
			if !isnil(st.shared_type_ref_set) {
				st.shared_type_ref_set.free()
				free(st.shared_type_ref_set)
				st.shared_type_ref_set = nil
			}
			if !isnil(st.shared_single_tr_cache) {
				st.shared_single_tr_cache.free()
				free(st.shared_single_tr_cache)
				st.shared_single_tr_cache = nil
			}
			if !isnil(st.shared_pair_tr_cache) {
				st.shared_pair_tr_cache.free()
				free(st.shared_pair_tr_cache)
				st.shared_pair_tr_cache = nil
			}
			if !isnil(st.shared_members_set) {
				st.shared_members_set.free()
				free(st.shared_members_set)
				st.shared_members_set = nil
			}
			if !isnil(st.fast_members_cache) {
				st.fast_members_cache.free()
				free(st.fast_members_cache)
				st.fast_members_cache = nil
			}
			if !isnil(st.shared_inst_cache) {
				st.shared_inst_cache.free()
				free(st.shared_inst_cache)
				st.shared_inst_cache = nil
			}
			if !isnil(st.shared_sig_inst_cache) {
				st.shared_sig_inst_cache.free()
				free(st.shared_sig_inst_cache)
				st.shared_sig_inst_cache = nil
			}
			if !isnil(st.shared_union_set) {
				st.shared_union_set.free()
				free(st.shared_union_set)
				st.shared_union_set = nil
			}
			if !isnil(st.fast_pair_union_cache) {
				st.fast_pair_union_cache.free()
				free(st.fast_pair_union_cache)
				st.fast_pair_union_cache = nil
			}
			if !isnil(st.shared_union2_cache) {
				st.shared_union2_cache.free()
				free(st.shared_union2_cache)
				st.shared_union2_cache = nil
			}
			if !isnil(st.shared_intersection_set) {
				st.shared_intersection_set.free()
				free(st.shared_intersection_set)
				st.shared_intersection_set = nil
			}
			if !isnil(st.fast_pair_isect_cache) {
				st.fast_pair_isect_cache.free()
				free(st.fast_pair_isect_cache)
				st.fast_pair_isect_cache = nil
			}
			if !isnil(st.shared_intersect2_cache) {
				st.shared_intersect2_cache.free()
				free(st.shared_intersect2_cache)
				st.shared_intersect2_cache = nil
			}
			if !isnil(st.shared_cond_shadow_set) {
				st.shared_cond_shadow_set.free()
				free(st.shared_cond_shadow_set)
				st.shared_cond_shadow_set = nil
			}
			if !isnil(st.shared_shadow_meta_map) {
				st.shared_shadow_meta_map.free()
				free(st.shared_shadow_meta_map)
				st.shared_shadow_meta_map = nil
			}
			if !isnil(st.shared_tuple_set) {
				st.shared_tuple_set.free()
				free(st.shared_tuple_set)
				st.shared_tuple_set = nil
			}
			if !isnil(st.fast_simple_mapper) {
				st.fast_simple_mapper.free()
				free(st.fast_simple_mapper)
				st.fast_simple_mapper = nil
			}
			if !isnil(st.fast_merged_mapper) {
				st.fast_merged_mapper.free()
				free(st.fast_merged_mapper)
				st.fast_merged_mapper = nil
			}
			if !isnil(st.shared_array_mapper) {
				st.shared_array_mapper.free()
				free(st.shared_array_mapper)
				st.shared_array_mapper = nil
			}
			if !isnil(st.fast_array_mapper) {
				st.fast_array_mapper.free()
				free(st.fast_array_mapper)
				st.fast_array_mapper = nil
			}
			if !isnil(st.shared_alias_inst_set) {
				st.shared_alias_inst_set.free()
				free(st.shared_alias_inst_set)
				st.shared_alias_inst_set = nil
			}
			if !isnil(st.shared_mapped_set) {
				st.shared_mapped_set.free()
				free(st.shared_mapped_set)
				st.shared_mapped_set = nil
			}
			if !isnil(st.shared_cond_set) {
				st.shared_cond_set.free()
				free(st.shared_cond_set)
				st.shared_cond_set = nil
			}
			if !isnil(st.shared_evaluated_mapped) {
				st.shared_evaluated_mapped.free()
				free(st.shared_evaluated_mapped)
				st.shared_evaluated_mapped = nil
			}
			if !isnil(st.shared_this_types) {
				st.shared_this_types.free()
				free(st.shared_this_types)
				st.shared_this_types = nil
			}
			if !isnil(st.shared_fn_type_by_sig) {
				st.shared_fn_type_by_sig.free()
				free(st.shared_fn_type_by_sig)
				st.shared_fn_type_by_sig = nil
			}
			if !isnil(st.shared_sig_pred_map) {
				st.shared_sig_pred_map.free()
				free(st.shared_sig_pred_map)
				st.shared_sig_pred_map = nil
			}
			if !isnil(st.shared_sig_mat_map) {
				st.shared_sig_mat_map.free()
				free(st.shared_sig_mat_map)
				st.shared_sig_mat_map = nil
			}
			if !isnil(st.shared_resolved_sym_cache) {
				st.shared_resolved_sym_cache.free()
				free(st.shared_resolved_sym_cache)
				st.shared_resolved_sym_cache = nil
			}
			if !isnil(st.shared_dts_node_types) {
				st.shared_dts_node_types.free()
				free(st.shared_dts_node_types)
				st.shared_dts_node_types = nil
			}
			if !isnil(st.shared_anon_obj_cache) {
				st.shared_anon_obj_cache.free()
				free(st.shared_anon_obj_cache)
				st.shared_anon_obj_cache = nil
			}
		}
		if !isnil(st.shared_caches_base) {
			$if (linux || macos) && !freestanding && !syscalls {
				if st.shared_caches_bytes > 0 {
					unsafe {
						C.munmap(st.shared_caches_base, uint(st.shared_caches_bytes))
					}
				}
			}
			st.shared_caches_base = unsafe { nil }
			st.shared_caches_bytes = 0
		}
	} else {
		st.resolved_sym_cache.free()
		st.anon_obj_map.free()
		st.str_lit_map.free()
		st.fresh_str_lit_map.free()
		st.num_lit_map.free()
		st.fresh_num_lit_map.free()
		st.bigint_lit_map.free()
		st.index_map.free()
		st.indexed_access_map.free()
		st.indexed_access_ex_map.free()
		st.string_map_cache.free()
		st.substitution_map.free()
		st.instantiated_map.free()
		st.union_set.free()
		st.intersection_set.free()
		st.tuple_set.free()
		st.simple_mapper_map.free()
		st.merged_mapper_map.free()
		st.array_mapper_map.free()
		st.alias_inst_map.free()
		st.mapped_set.free()
		st.cond_set.free()
		st.fn_type_by_sig.free()
		st.sig_pred_map.free()
		st.sig_mat_map.free()
		st.cycle_temp_cache.free()
	}
}
