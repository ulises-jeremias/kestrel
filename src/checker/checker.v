module checker

import ast
import binder
import diag
import mem
import sync
import sync.stdatomic
import time

pub const max_instantiation_depth = 50
pub const max_tail_recursion_depth = 1000
pub const max_instantiation_count = 100000
pub const max_union_size = 100000

struct GuardMapU64[V] {
mut:
	keys [16]u64
	vals [16]V
	len  int
	over mem.FlatMapU64[V]
}

@[inline]
fn (g &GuardMapU64[V]) get(key u64) ?V {
	for i := g.len - 1; i >= 0; i-- {
		if g.keys[i] == key {
			return g.vals[i]
		}
	}
	if g.over.count() > 0 {
		return g.over.get(key)
	}
	return none
}

@[inline]
fn (g &GuardMapU64[V]) get_or_default(key u64, def V) V {
	for i := g.len - 1; i >= 0; i-- {
		if g.keys[i] == key {
			return g.vals[i]
		}
	}
	if g.over.count() > 0 {
		return g.over.get_or_default(key, def)
	}
	return def
}

@[inline]
fn (g &GuardMapU64[V]) contains(key u64) bool {
	for i := g.len - 1; i >= 0; i-- {
		if g.keys[i] == key {
			return true
		}
	}
	if g.over.count() > 0 {
		return g.over.contains(key)
	}
	return false
}

@[inline]
fn (mut g GuardMapU64[V]) set(key u64, val V) {
	for i := g.len - 1; i >= 0; i-- {
		if g.keys[i] == key {
			g.vals[i] = val
			return
		}
	}
	if g.over.count() > 0 && g.over.contains(key) {
		g.over.set(key, val)
		return
	}
	if g.len < 16 {
		g.keys[g.len] = key
		g.vals[g.len] = val
		g.len++
		return
	}
	g.over.set(key, val)
}

@[inline]
fn (mut g GuardMapU64[V]) delete(key u64) bool {
	for i := g.len - 1; i >= 0; i-- {
		if g.keys[i] == key {
			last := g.len - 1
			if i != last {
				g.keys[i] = g.keys[last]
				g.vals[i] = g.vals[last]
			}
			g.len = last
			return true
		}
	}
	if g.over.count() > 0 && g.over.delete(key) {
		if g.over.count() == 0 {
			g.over.free()
		}
		return true
	}
	return false
}

@[inline]
fn (g &GuardMapU64[V]) count() int {
	return g.len + g.over.count()
}

@[inline]
fn (mut g GuardMapU64[V]) clear() {
	g.len = 0
	if g.over.count() > 0 {
		g.over.free()
	} else {
		g.over.free()
	}
}

fn (mut g GuardMapU64[V]) free() {
	g.over.free()
	g.len = 0
}

struct ActiveAliasFrame {
	key       u64
	sym_id    GlobalSymbolId
	arg_start u32
	arg_len   u16
	result    mem.TypeId
}

@[inline]
fn fm64_del_reset[V](mut m mem.FlatMapU64[V], k u64) {
	m.delete(k)
	if m.count() == 0 {
		m.clear()
	}
}

const empty_checker_diags = []diag.Diagnostic{}

struct FlowRefCacheEntry {
	declared_type mem.TypeId
	result_type   mem.TypeId
}

struct FlowStateCacheEntry {
	file_idx      int
	flow_id       mem.FlowId
	target_sym    GlobalSymbolId
	declared_type mem.TypeId
	initial_type  mem.TypeId
	prop_len      int
	atom0         mem.AtomId
	atom1         mem.AtomId
	result_type   mem.TypeId
}

pub struct CallArgCacheEntry {
pub:
	contextual     mem.TypeId
	res_ty         mem.TypeId
	diags          []diag.Diagnostic
	has_fn_key     bool
	suppressed_hit bool
	fn_param_types []mem.TypeId
	fn_ctx_ret     mem.TypeId
	fn_ret_ty      mem.TypeId
pub mut:
	node mem.NodeId
	gen  int
}

pub struct CallArgCache {
pub mut:
	args         []mem.NodeId
	entries      []CallArgCacheEntry
	trim_gen     int
	can_rollback bool
}

const atom_intern_cache_size = 4096
const atom_intern_cache_mask = u64(atom_intern_cache_size - 1)
const str_lit_l1_size = 512
const str_lit_l1_mask = u64(str_lit_l1_size - 1)
const str_lit_l1_max_len = 64

struct AtomInternCacheEntry {
	hash u64
	atom mem.AtomId
	text string
}

struct StrLitL1Entry {
	hash u64
	text string
mut:
	fresh_ty mem.TypeId
	reg_ty   mem.TypeId
}

pub struct InstL1Slot {
pub mut:
	k0   u64
	k1   u64
	v0   u32
	v1   u32
	turn u8
}

pub struct ResSymL1Slot {
pub mut:
	key u64
	val u32
}

struct UnionL1Slot {
mut:
	t0  u32
	t1  u32
	res u32
	hit u32
}

struct TrL1Slot {
mut:
	target u32
	a0     u32
	a1     u32
	res    u32
}

struct CondEvalL1Slot {
mut:
	ck  u32
	ext u32
	tt  u32
	ft  u32
	res u32
	hit u32
}

struct DiscTypeCacheEntry {
mut:
	type_id u32
	any_a   u8
	pad0    u8
	pad1    u16
	ua      [6]mem.TypeId
}

struct DisjointPairCacheEntry {
mut:
	key u64
	val u8
}

struct ConstAliasCacheEntry {
mut:
	file_idx  int
	expr      u32
	init_node u32
	sym       u32
}

struct DeclContCacheEntry {
mut:
	sym              GlobalSymbolId
	file_idx         int
	container        mem.NodeId
	is_destructured  bool
	maybe_def_assign bool
	meta_valid       bool
}

struct TagMemoEntry {
	root        u32
	member      mem.TypeId
	tag_arg_idx u16
	target_sym  GlobalSymbolId
	m_tag       mem.TypeId
	inst_delta  u32
	ok          bool
}

struct ResolvingTrPropSlot {
mut:
	ty    mem.TypeId
	props &PropertyInfo = unsafe { nil }
	len   int
}

pub struct Checker {
pub:
	worker_id int
	env       &ProgramEnv      = unsafe { nil }
	cancel    &mem.CancelToken = unsafe { nil }
pub mut:
	store                      &TypeStore = unsafe { nil }
	relations                  [5]RelationCache
	sf                         &ast.SourceFileData = unsafe { nil }
	bf                         &binder.BoundFile   = unsafe { nil }
	file_idx                   int
	checking_file_idx          int = -1
	diagnostics                []diag.Diagnostic
	file_diagnostics           []diag.Diagnostic
	node_types                 map[u64]mem.TypeId
	fast_node_types            mem.SwissMapU64[mem.TypeId]
	symbol_links               mem.SwissMapU64[SymbolLinks]
	node_checks                mem.FlatMapU64[NodeCheckFlags]
	contextual_type_stack      GuardMapU64[mem.TypeId]
	resolving_symbols          GuardMapU64[u8]
	active_class_ctors         GuardMapU64[mem.TypeId]
	resolving_declared_symbols GuardMapU64[u8]
	resolving_members          GuardMapU64[u8]
	resolving_tr_props         [8]ResolvingTrPropSlot
	resolving_tr_props_len     int
	retried_incomplete_members mem.FlatMapU64[u8]
	resolving_type_nodes       GuardMapU64[u8]
	resolving_mapped_types     GuardMapU64[u8]
	evaluated_mapped_types     mem.SwissMapU64[mem.TypeId]
	base_constraint_cache      mem.FlatMapU64[mem.TypeId]
	resolving_base_con         GuardMapU64[u8]
	instantiation_cache        mem.SwissMapU64[mem.TypeId]
	sig_inst_cache             mem.SwissMapU64[mem.SignatureId]
	object_has_tp_cache        mem.SwissMapU64[u8]
	object_free_tp_cache       mem.SwissMapU64[u8]
	active_instantiations      GuardMapU64[mem.TypeId]
	inst_active_keys           [8]u64
	inst_active_vals           [8]mem.TypeId
	inst_stack_len             int
	active_sig_insts           GuardMapU64[mem.SignatureId]
	active_sig_inst_ids        GuardMapU64[u8]
	sig_inst_active_keys       [8]u64
	sig_inst_active_ids        [8]u32
	sig_inst_stack_len         int
	mapped_eval_depth          int
	iterated_type_depth        int
	in_free_vars_check         bool
	active_collect_fn          mem.NodeId
	collected_rets             []mem.TypeId
	collected_yields           []mem.TypeId
	active_call_cache          &CallArgCache = unsafe { nil }
	alias_targets              mem.FlatMapU64[mem.TypeId]
	active_alias_frames        []ActiveAliasFrame
	active_alias_args          []mem.TypeId
	this_types                 mem.FlatMapU64[mem.TypeId]
	global_this_type           mem.TypeId
	jsx_ns_cache               mem.FlatMapU64[u32]
	jsx_merged_props           mem.FlatMapU64[mem.TypeId]
	jsx_intrinsic_cache        mem.FlatMapU64[mem.TypeId]
	jsx_comp_props_cache       mem.FlatMapU64[mem.TypeId]
	jsx_attr_prop_cache        mem.FlatMapU64[mem.AtomId]
	outer_tp_cache             mem.SwissMapU64[u8]
	has_tp_cache               mem.SwissMapU64[u8]
	suppress_errors            bool
	suppressed_diag_hit        bool
	in_strict_overload_pass    bool
	optional_types             mem.FlatMapU64[mem.TypeId]
	lazy_props                 []PropertyInfo
	lazy_prop_map              mem.FlatMapU64[u32]
	resolving_lazy_props       GuardMapU64[u8]
	in_progress_props          map[mem.TypeId][]PropertyInfo
	in_progress_ctors          map[mem.TypeId][]mem.SignatureId
	active_flow_refs           GuardMapU64[u8]
	active_flow_calls          GuardMapU64[u8]
	active_flow_assigns        GuardMapU64[u8]
	narrow_alias_depth         int
	active_call_exprs          GuardMapU64[u8]
	flow_ref_cache             mem.FlatMapU64[FlowRefCacheEntry]
	flow_ref_init              bool
	flow_assign_cache          mem.FlatMapU64[mem.TypeId]
	flow_state_map             mem.FlatMapU64[u32]
	flow_state_init            bool
	flow_state_entries         []FlowStateCacheEntry
	type_variances             mem.FlatMapU64[u64]
	heritage_expr_types        mem.FlatMapU64[mem.TypeId]
	heritage_clause_types      mem.FlatMapU64[mem.TypeId]
	in_variance_probe          bool
	variance_unmeasurable      bool
	var_marker_super           mem.TypeId
	var_marker_sub             mem.TypeId
	var_marker_other           mem.TypeId
	flow_depth                 int
	in_return_expr             bool
	inferring_return_syms      GuardMapU64[mem.NodeId]
	cyclic_return_hit          mem.FlatMapU64[u8]
	active_fn_expr_nodes       []u64
	cyclic_fn_expr_hit         mem.FlatMapU64[u8]
	tp_seen_scratch            mem.FlatMapU64[u8]
	union_seen_scratch         mem.FlatMapU64[u8]
	infer_seen_scratch         mem.FlatMapU64[u8]
	flow_seen_scratch          mem.FlatMapU64[u8]
	reassigned_flow_file       int = -1
	reassigned_flow_syms       mem.FlatMapU64[u64]
	js_jsdoc_spans_file        int = -1
	js_jsdoc_spans             mem.FlatMapU64[mem.NodeId]
	flow_visited_pool          [8]mem.FlatMapU64[mem.TypeId]
	flow_state_pool            [8]FlowAnalysisState
	any_index_type             mem.TypeId
	flow_skip_file             int = -1
	flow_skip_steps            int
	flow_skip_steps_file       int = -1
	flow_node_bloom            []u64
	flow_reach_bloom           []u64
	flow_node_opaque           []u8
	flow_reach_opaque          []u8
	flow_start_jump            []u32
	rel_scratch_pool           [4]RelationState
	rel_scratch_used           int
	inf_ctx_pool               [6]InferenceContext
	inf_ctx_used               int
	rel_write_count            u64
	ts2589_nil_count           int
	instantiation_depth        int
	alias_expand_depth         int
	sig_rel_depth              int
	sig_cycle_hit              bool
	infer_depth                int
	active_sig_rels            GuardMapU64[u8]
	sig_rel_cache              mem.FlatMapU64[u8]
	resolved_call_sigs         mem.FlatMapU64[mem.SignatureId]
	jsx_member_types           mem.FlatMapU64[mem.TypeId]
	jsx_atoms_init             bool
	jsx_member_atoms           [5]mem.AtomId
	global_object_ty           mem.TypeId
	global_function_ty         mem.TypeId
	augment_obj_bloom          [4]u64
	augment_fn_bloom           [4]u64
	augment_all_bloom          [4]u64
	global_function_call_sig   mem.SignatureId
	fn_prop_atoms_init         bool
	fn_prop_atoms              [7]mem.AtomId
	flow_disc_atoms_init       bool
	flow_disc_atoms            [6]mem.AtomId
	disc_type_cache            &DiscTypeCacheEntry     = unsafe { nil }
	disjoint_pair_cache        &DisjointPairCacheEntry = unsafe { nil }
	const_alias_cache          &ConstAliasCacheEntry   = unsafe { nil }
	object_prop_cache          mem.SwissMapU64[u32]
	expanded_alias_cache       mem.FlatMapU64[mem.TypeId]
	base_rel_miss_cache        mem.FlatMapU64[u8]
	no_empty_single_base       mem.FlatMapU64[u8]
	active_alias_resolving     GuardMapU64[u8]
	index_type_l1              mem.FlatMapU64[mem.TypeId]
	indexed_access_l1          mem.FlatMapU64[mem.TypeId]
	jsx_atom                   mem.AtomId
	export_eq_atom             mem.AtomId
	global_this_atom           mem.AtomId
	this_atom                  mem.AtomId
	array_atom                 mem.AtomId
	readonly_array_atom        mem.AtomId
	no_infer_atom              mem.AtomId
	extract_atom               mem.AtomId
	exclude_atom               mem.AtomId
	undefined_atom             mem.AtomId
	arguments_atom             mem.AtomId
	then_atom                  mem.AtomId
	promise_atom               mem.AtomId
	promise_like_atom          mem.AtomId
	next_atom                  mem.AtomId
	done_atom                  mem.AtomId
	value_atom                 mem.AtomId
	async_iter_atom            mem.AtomId
	iter_atom                  mem.AtomId
	gen_atom                   mem.AtomId
	async_gen_atom             mem.AtomId
	iter_obj_atom              mem.AtomId
	iter_if_atom               mem.AtomId
	async_iter_if_atom         mem.AtomId
	function_sym_gid           GlobalSymbolId
	arg_atoms                  [8]mem.AtomId
	object_prop_ready          bool
	augment_fn_ready           bool
	owns_store                 bool
	current_inst_count         int
	inst_budget_resets         int
	def_cycle_seq              u32
	local_inst_count           u64
	top_inst_start             u64
	rules                      SharedRules
	// Shared symbol declared/resolved type cache for --fast mode (indexed by GlobalSymbolId)
	shared_sym_types      &SharedSymbolCache   = unsafe { nil }
	shared_sig_decl_cache &FastSharedPairCache = unsafe { nil }
	stats                 CheckerStats
	str_lit_l1             [str_lit_l1_size]StrLitL1Entry
	empty_fresh_str_lit_ty mem.TypeId
	empty_reg_str_lit_ty   mem.TypeId
	atom_intern_cache      [atom_intern_cache_size]AtomInternCacheEntry
	inst_l1               &InstL1Slot = unsafe { nil }
	inst_l1_mask          u64
	sig_inst_l1           &InstL1Slot = unsafe { nil }
	sig_inst_l1_mask      u64
	res_sym_l1            &ResSymL1Slot = unsafe { nil }
	res_sym_l1_mask       u64
	st_cur_sym            &u32                = unsafe { nil }
	st_cur_sym_cap        u32
	st_cur_sym_len        u32
	st_cur_sym_sf         &ast.SourceFileData = unsafe { nil }
	st_cur_sym_file       int                 = -2
	decl_cont_cache       [256]DeclContCacheEntry
	err_text_cache        binder.ErrorTextCache
	flow_alias_bloom      [4]u64
	has_flow_alias_bl     bool
	tag_memo_map          mem.FlatMapU64[u32]
	tag_memo_entries      []TagMemoEntry
	// Per-file statement limit for FileParts
	part_end_pos          i32              = -1
	part_tracker          &FilePartTracker = unsafe { nil }
	is_part_worker        bool
	deferred_check_active bool
	deferred_check_items  []DeferredCheckItem
	deferred_buf_pool     [8][]DeferredCheckItem
	deferred_buf_pool_len int
	active_deferred_node  mem.NodeId
	jsx_managed_memo      &JsxManagedMemo = unsafe { nil }
	union_l1              &UnionL1Slot    = unsafe { nil }
	tr_l1                 &TrL1Slot       = unsafe { nil }
	cond_eval_l1          &CondEvalL1Slot = unsafe { nil }
	last_inst_mapper      MapperId
	last_inst_src_mask    u64
	last_inst_kind        u8
	last_inst_simple_src  u32
	last_inst_simple_dst  u32
	cur_nr                binder.NameResolver
	unused_alias_ptr      &u32 = unsafe { nil }
	unused_alias_len      u32
	unused_alias_cap      u32
	unused_seen_scratch   UnusedU64Set
	unused_st_scratch     UnusedCheckState
}

struct BuiltinTpShard {
mut:
	mu sync.RwMutex
	m  mem.SwissMapU64[u64]
}

pub struct SharedSymbolCache {
pub:
	len int
pub mut:
	buf                 &u64 = unsafe { nil } // packed [resolved_type:u32 | declared_type:u32] (8 B/sym)
	resolved_types      &u64 = unsafe { nil } // selector tag &tags[0]
	declared_types      &u64 = unsafe { nil } // selector tag &tags[1]
	this_types          &u64 = unsafe { nil } // selector tag &tags[2]
	alias_targets       &u64 = unsafe { nil } // selector tag &tags[3]
	builtin_type_params &u64 = unsafe { nil } // selector tag &tags[4]
	resolved_aliases    &u64 = unsafe { nil } // selector tag &tags[5]
	tags                [6]u64
	sparse_u32          &mem.SharedPairMap   = unsafe { nil }
	sig_decl_cache      &FastSharedPairCache = unsafe { nil }
	builtin_tp_shards   [16]BuiltinTpShard
}

pub fn new_shared_symbol_cache(num_symbols int) &SharedSymbolCache {
	n := if num_symbols < 16 { 16 } else { num_symbols + 1 }
	buf := mem.alloc_noscan_array[u64](n)
	mut s := &SharedSymbolCache{
		len:        n
		buf:        buf
		sparse_u32: mem.new_shared_pair_map_with_cap(16)
	}
	s.resolved_types = unsafe { &s.tags[0] }
	s.declared_types = unsafe { &s.tags[1] }
	s.this_types = unsafe { &s.tags[2] }
	s.alias_targets = unsafe { &s.tags[3] }
	s.builtin_type_params = unsafe { &s.tags[4] }
	s.resolved_aliases = unsafe { &s.tags[5] }
	return s
}

// reclaim_retired frees superseded sparse map buffers at a quiesced safe-point.
pub fn (mut s SharedSymbolCache) reclaim_retired() {
	if !isnil(s.sparse_u32) {
		s.sparse_u32.reclaim_retired()
	}
	if !isnil(s.sig_decl_cache) {
		s.sig_decl_cache.reclaim_retired()
	}
}

pub fn (mut s SharedSymbolCache) free() {
	if !isnil(s.buf) {
		mem.free_noscan(s.buf)
		s.buf = unsafe { nil }
	}
	if !isnil(s.sparse_u32) {
		s.sparse_u32.free()
		unsafe {
			free(s.sparse_u32)
		}
		s.sparse_u32 = unsafe { nil }
	}
	if !isnil(s.sig_decl_cache) {
		s.sig_decl_cache.free()
		unsafe {
			free(s.sig_decl_cache)
		}
		s.sig_decl_cache = unsafe { nil }
	}
	for i in 0 .. 16 {
		s.builtin_tp_shards[i].m.free()
	}
	s.resolved_types = unsafe { nil }
	s.declared_types = unsafe { nil }
	s.this_types = unsafe { nil }
	s.alias_targets = unsafe { nil }
	s.builtin_type_params = unsafe { nil }
	s.resolved_aliases = unsafe { nil }
}

@[inline]
fn (s &SharedSymbolCache) sparse_tag(arr &u64) u64 {
	if arr == unsafe { &s.tags[2] } {
		return 1
	}
	if arr == unsafe { &s.tags[3] } {
		return 2
	}
	if arr == unsafe { &s.tags[5] } {
		return 3
	}
	return 0
}

@[inline]
fn (s &SharedSymbolCache) load_slot(arr &u64, sym_id GlobalSymbolId) u64 {
	if isnil(arr) || isnil(s.buf) || int(sym_id) >= s.len {
		return 0
	}
	if arr == unsafe { &s.tags[0] } {
		return u64(u32(stdatomic.load_u64(unsafe { &s.buf[sym_id] })))
	}
	if arr == unsafe { &s.tags[1] } {
		return u64(u32(stdatomic.load_u64(unsafe { &s.buf[sym_id] }) >> 32))
	}
	tag := s.sparse_tag(arr)
	if tag != 0 && !isnil(s.sparse_u32) {
		k := (tag << 32) | u64(sym_id)
		if v := s.sparse_u32.get(k) {
			return u64(v)
		}
		return 0
	}
	if arr == unsafe { &s.tags[4] } {
		sh := int(sym_id & 15)
		mut shard := unsafe { &s.builtin_tp_shards[sh] }
		shard.mu.rlock()
		val := shard.m.get_or_default(u64(sym_id), 0)
		shard.mu.runlock()
		return val
	}
	return 0
}

@[inline]
fn (mut s SharedSymbolCache) cas_slot(arr &u64, sym_id GlobalSymbolId, val u64) u64 {
	if isnil(arr) || isnil(s.buf) || int(sym_id) >= s.len {
		return val
	}
	if arr == unsafe { &s.tags[0] } {
		mut word := stdatomic.load_u64(unsafe { &s.buf[sym_id] })
		for {
			ex := u32(word)
			if ex != 0 {
				return u64(ex)
			}
			if stdatomic.compare_and_swap_u64(unsafe { &s.buf[sym_id] }, word,
				word | u64(u32(val))) {
				return val
			}
			word = stdatomic.load_u64(unsafe { &s.buf[sym_id] })
		}
	}
	if arr == unsafe { &s.tags[1] } {
		mut word := stdatomic.load_u64(unsafe { &s.buf[sym_id] })
		for {
			ex := u32(word >> 32)
			if ex != 0 {
				return u64(ex)
			}
			if stdatomic.compare_and_swap_u64(unsafe { &s.buf[sym_id] }, word,
				word | (u64(u32(val)) << 32)) {
				return val
			}
			word = stdatomic.load_u64(unsafe { &s.buf[sym_id] })
		}
	}
	tag := s.sparse_tag(arr)
	if tag != 0 && !isnil(s.sparse_u32) {
		k := (tag << 32) | u64(sym_id)
		return u64(s.sparse_u32.insert_or_get(k, u32(val)))
	}
	if arr == unsafe { &s.tags[4] } {
		sh := int(sym_id & 15)
		s.builtin_tp_shards[sh].mu.@lock()
		if ex := s.builtin_tp_shards[sh].m.get(u64(sym_id)) {
			s.builtin_tp_shards[sh].mu.unlock()
			return ex
		}
		s.builtin_tp_shards[sh].m.set(u64(sym_id), val)
		s.builtin_tp_shards[sh].mu.unlock()
		return val
	}
	return val
}

@[noinline]
fn (mut c Checker) init_builtin_atoms(env &ProgramEnv) {
	mut atoms := unsafe { env.atoms }
	if !isnil(atoms) {
		c.jsx_atom = atoms.intern('JSX')
		c.export_eq_atom = atoms.intern('export=')
		c.global_this_atom = atoms.intern('globalThis')
		c.this_atom = atoms.intern('this')
		c.array_atom = atoms.intern('Array')
		c.readonly_array_atom = atoms.intern('ReadonlyArray')
		c.no_infer_atom = atoms.intern('NoInfer')
		c.extract_atom = atoms.intern('Extract')
		c.exclude_atom = atoms.intern('Exclude')
		c.undefined_atom = atoms.intern('undefined')
		c.arguments_atom = atoms.intern('arguments')
		c.then_atom = atoms.intern('then')
		c.promise_atom = atoms.intern('Promise')
		c.promise_like_atom = atoms.intern('PromiseLike')
		c.next_atom = atoms.intern('next')
		c.done_atom = atoms.intern('done')
		c.value_atom = atoms.intern('value')
		c.async_iter_atom = atoms.intern('[Symbol.asyncIterator]')
		c.iter_atom = atoms.intern('[Symbol.iterator]')
		c.gen_atom = atoms.intern('Generator')
		c.async_gen_atom = atoms.intern('AsyncGenerator')
		c.iter_obj_atom = atoms.intern('IteratorObject')
		c.iter_if_atom = atoms.intern('Iterator')
		c.async_iter_if_atom = atoms.intern('AsyncIterator')
		c.arg_atoms = [atoms.intern('a0'), atoms.intern('a1'), atoms.intern('a2'), atoms.intern('a3'),
			atoms.intern('a4'), atoms.intern('a5'), atoms.intern('a6'), atoms.intern('a7')]!
	}
	c.function_sym_gid = env.lookup_global('Function')
}

pub fn new_checker(env &ProgramEnv, store &TypeStore, shared_relations [5]RelationCache, shared_syms &SharedSymbolCache, mode CheckExecutionMode, alone bool, worker_id int, cancel &mem.CancelToken) &Checker {
	eff_store := if isnil(store) {
		new_type_store(false, env.atoms)
	} else {
		unsafe { store }
	}
	is_small_prog := env.files.len < 2500 && env.local_to_global_cap < 500_000
	is_tiny_prog := env.files.len < 500 && env.local_to_global_cap < 100_000
	mut rels := [5]RelationCache{}
	if mode == .fast && !alone && shared_relations[0].shared {
		rels = shared_relations
	} else {
		for i in 0 .. 5 {
			rels[i] = new_relation_cache(false)
		}
	}
	rels[0].init_l1(if is_tiny_prog {
		512
	} else if is_small_prog {
		2048
	} else {
		8192
	})
	rels[1].init_l1(if is_tiny_prog {
		128
	} else if is_small_prog {
		256
	} else {
		512
	})
	if !is_tiny_prog {
		rels[2].init_l1(if is_small_prog { 128 } else { 512 })
		rels[3].init_l1(if is_small_prog { 64 } else { 512 })
		rels[4].init_l1(if is_small_prog { 64 } else { 512 })
	}
	use_l1 := true
	inst_cap := if is_tiny_prog {
		1024
	} else if is_small_prog {
		2048
	} else {
		8192
	}
	sig_cap := if is_tiny_prog {
		512
	} else if is_small_prog {
		1024
	} else {
		4096
	}
	inst_l1_ptr := if use_l1 {
		mem.alloc_noscan_array[InstL1Slot](inst_cap)
	} else {
		unsafe { nil }
	}
	sig_l1_ptr := if use_l1 { mem.alloc_noscan_array[InstL1Slot](sig_cap) } else { unsafe { nil } }
	res_sym_l1_cap := if is_tiny_prog {
		2048
	} else if is_small_prog {
		4096
	} else {
		16384
	}
	// Keep res_sym_l1 gated on eff_store.shared until checker_types.v, checker_expr.v,
	// and flow.v remove their c.store.shared guards (and ST tests are updated together).
	use_res_sym_l1 := use_l1 && eff_store.shared
	res_sym_l1_ptr := if use_res_sym_l1 {
		mem.alloc_noscan_array[ResSymL1Slot](res_sym_l1_cap)
	} else {
		unsafe { nil }
	}
	fast_nt_cap := if is_tiny_prog {
		256
	} else if is_small_prog {
		512
	} else {
		1024
	}
	eval_mapped_cap := if use_l1 && !is_tiny_prog { 64 } else { 0 }
	mut c := unsafe { &Checker(nil) }
	$if !gcboehm ? {
		c = unsafe { &Checker(C.calloc(1, sizeof(Checker))) }
		if isnil(c) {
			panic('out of memory allocating Checker')
		}
		unsafe {
			*(&int(&c.worker_id)) = worker_id
			*(&&ProgramEnv(&c.env)) = env
			*(&&mem.CancelToken(&c.cancel)) = cancel
		}
		c.store = eff_store
		c.owns_store = isnil(store)
		c.relations = rels
		c.rules = new_shared_rules(mode, alone)
		c.shared_sym_types = unsafe { shared_syms }
		c.shared_sig_decl_cache = if !isnil(shared_syms) {
			shared_syms.sig_decl_cache
		} else {
			unsafe { nil }
		}
		c.checking_file_idx = -1
		c.reassigned_flow_file = -1
		c.flow_skip_file = -1
		c.flow_skip_steps_file = -1
		c.part_end_pos = -1
		c.part_tracker = unsafe { nil }
		c.deferred_check_items = []DeferredCheckItem{}
		c.diagnostics = []diag.Diagnostic{}
		c.file_diagnostics = []diag.Diagnostic{}
		c.node_types = map[u64]mem.TypeId{}
		c.fast_node_types = mem.new_swiss_map_u64[mem.TypeId](fast_nt_cap)
		c.evaluated_mapped_types = mem.new_swiss_map_u64[mem.TypeId](eval_mapped_cap)
		c.collected_rets = []mem.TypeId{}
		c.collected_yields = []mem.TypeId{}
		c.active_alias_frames = []ActiveAliasFrame{}
		c.active_alias_args = []mem.TypeId{}
		c.lazy_props = []PropertyInfo{}
		c.in_progress_props = map[mem.TypeId][]PropertyInfo{}
		c.in_progress_ctors = map[mem.TypeId][]mem.SignatureId{}
		c.flow_state_entries = []FlowStateCacheEntry{}
		c.active_fn_expr_nodes = []u64{}
		c.flow_node_bloom = []u64{}
		c.flow_reach_bloom = []u64{}
		c.flow_node_opaque = []u8{}
		c.flow_reach_opaque = []u8{}
		c.flow_start_jump = []u32{}
		c.tag_memo_entries = []TagMemoEntry{}
		for fi in 0 .. 8 {
			c.flow_state_pool[fi].extra_atoms = []mem.AtomId{}
		}
		for ri in 0 .. 4 {
			c.rel_scratch_pool[ri] = RelationState{}
		}
		for ii in 0 .. 6 {
			c.inf_ctx_pool[ii] = InferenceContext{}
		}
		for di in 0 .. 8 {
			c.deferred_buf_pool[di] = []DeferredCheckItem{}
		}
		c.inst_l1 = inst_l1_ptr
		c.inst_l1_mask = if use_l1 { u64(inst_cap - 1) } else { 0 }
		c.sig_inst_l1 = sig_l1_ptr
		c.sig_inst_l1_mask = if use_l1 { u64(sig_cap - 1) } else { 0 }
		c.res_sym_l1 = res_sym_l1_ptr
		c.res_sym_l1_mask = if use_res_sym_l1 { u64(res_sym_l1_cap - 1) } else { 0 }
		c.st_cur_sym_file = -2
	} $else {
		c = &Checker{
			worker_id:              worker_id
			env:                    unsafe { env }
			cancel:                 unsafe { cancel }
			store:                  eff_store
			owns_store:             isnil(store)
			relations:              rels
			rules:                  new_shared_rules(mode, alone)
			shared_sym_types:       unsafe { shared_syms }
			shared_sig_decl_cache:  if !isnil(shared_syms) {
				shared_syms.sig_decl_cache
			} else {
				unsafe { nil }
			}
			fast_node_types:        mem.new_swiss_map_u64[mem.TypeId](fast_nt_cap)
			evaluated_mapped_types: mem.new_swiss_map_u64[mem.TypeId](eval_mapped_cap)
			inst_l1:                inst_l1_ptr
			inst_l1_mask:           if use_l1 { u64(inst_cap - 1) } else { 0 }
			sig_inst_l1:            sig_l1_ptr
			sig_inst_l1_mask:       if use_l1 { u64(sig_cap - 1) } else { 0 }
			res_sym_l1:             res_sym_l1_ptr
			res_sym_l1_mask:        if use_res_sym_l1 { u64(res_sym_l1_cap - 1) } else { 0 }
			st_cur_sym_file:        -2
		}
	}
	c.init_builtin_atoms(env)
	return c
}

pub fn (mut c Checker) free() {
	if c.owns_store && !isnil(c.store) {
		c.store.free()
	}
	if c.relations[0].shared {
		for i in 0 .. 5 {
			c.relations[i].free_l1()
		}
	} else {
		for i in 0 .. 5 {
			c.relations[i].free()
		}
	}
	unsafe {
		c.node_types.free()
	}
	c.fast_node_types.free()
	c.symbol_links.free()
	c.node_checks.free()
	c.contextual_type_stack.free()
	c.resolving_symbols.free()
	c.active_class_ctors.free()
	c.resolving_declared_symbols.free()
	c.resolving_members.free()
	c.retried_incomplete_members.free()
	c.resolving_type_nodes.free()
	c.resolving_mapped_types.free()
	c.evaluated_mapped_types.free()
	c.base_constraint_cache.free()
	c.resolving_base_con.free()
	c.instantiation_cache.free()
	c.sig_inst_cache.free()
	c.object_has_tp_cache.free()
	c.object_free_tp_cache.free()
	c.active_instantiations.free()
	c.active_sig_insts.free()
	c.active_sig_inst_ids.free()
	c.alias_targets.free()
	c.this_types.free()
	c.jsx_ns_cache.free()
	c.jsx_merged_props.free()
	c.jsx_intrinsic_cache.free()
	c.jsx_comp_props_cache.free()
	c.jsx_attr_prop_cache.free()
	c.outer_tp_cache.free()
	c.has_tp_cache.free()
	c.optional_types.free()
	unsafe {
		c.lazy_props.free()
	}
	c.lazy_prop_map.free()
	c.resolving_lazy_props.free()
	c.active_flow_refs.free()
	c.active_flow_calls.free()
	c.active_flow_assigns.free()
	c.active_call_exprs.free()
	c.flow_ref_cache.free()
	c.flow_assign_cache.free()
	c.flow_state_map.free()
	unsafe {
		c.flow_state_entries.free()
	}
	c.type_variances.free()
	c.heritage_expr_types.free()
	c.heritage_clause_types.free()
	c.inferring_return_syms.free()
	c.cyclic_return_hit.free()
	c.cyclic_fn_expr_hit.free()
	c.tp_seen_scratch.free()
	c.union_seen_scratch.free()
	c.infer_seen_scratch.free()
	c.flow_seen_scratch.free()
	c.reassigned_flow_syms.free()
	c.js_jsdoc_spans.free()
	c.active_sig_rels.free()
	c.sig_rel_cache.free()
	c.resolved_call_sigs.free()
	c.jsx_member_types.free()
	c.object_prop_cache.free()
	c.expanded_alias_cache.free()
	c.base_rel_miss_cache.free()
	c.no_empty_single_base.free()
	c.active_alias_resolving.free()
	c.index_type_l1.free()
	c.indexed_access_l1.free()
	for i in 0 .. c.flow_visited_pool.len {
		c.flow_visited_pool[i].free()
		unsafe {
			c.flow_state_pool[i].extra_atoms.free()
			c.flow_state_pool[i].flow_arena.free()
		}
	}
	unsafe {
		c.flow_node_bloom.free()
		c.flow_reach_bloom.free()
		c.flow_node_opaque.free()
		c.flow_reach_opaque.free()
		c.flow_start_jump.free()
		if !isnil(c.inst_l1) {
			mem.free_noscan(c.inst_l1)
			c.inst_l1 = unsafe { nil }
		}
		if !isnil(c.sig_inst_l1) {
			mem.free_noscan(c.sig_inst_l1)
			c.sig_inst_l1 = unsafe { nil }
		}
		if !isnil(c.res_sym_l1) {
			mem.free_noscan(c.res_sym_l1)
			c.res_sym_l1 = unsafe { nil }
		}
		if !isnil(c.st_cur_sym) {
			mem.free_noscan(c.st_cur_sym)
			c.st_cur_sym = unsafe { nil }
			c.st_cur_sym_cap = 0
			c.st_cur_sym_len = 0
			c.st_cur_sym_sf = unsafe { nil }
			c.st_cur_sym_file = -2
		}
		if !isnil(c.disc_type_cache) {
			mem.free_noscan(c.disc_type_cache)
			c.disc_type_cache = unsafe { nil }
		}
		if !isnil(c.disjoint_pair_cache) {
			mem.free_noscan(c.disjoint_pair_cache)
			c.disjoint_pair_cache = unsafe { nil }
		}
		if !isnil(c.const_alias_cache) {
			mem.free_noscan(c.const_alias_cache)
			c.const_alias_cache = unsafe { nil }
		}
		if !isnil(c.jsx_managed_memo) {
			free_jsx_managed_memo(c.jsx_managed_memo)
			c.jsx_managed_memo = unsafe { nil }
		}
		if !isnil(c.union_l1) {
			mem.free_noscan(c.union_l1)
			c.union_l1 = unsafe { nil }
		}
		if !isnil(c.tr_l1) {
			mem.free_noscan(c.tr_l1)
			c.tr_l1 = unsafe { nil }
		}
		if !isnil(c.cond_eval_l1) {
			mem.free_noscan(c.cond_eval_l1)
			c.cond_eval_l1 = unsafe { nil }
		}
		c.tag_memo_entries.free()
	}
	c.tag_memo_map.free()
	for i in 0 .. c.rel_scratch_pool.len {
		unsafe {
			c.rel_scratch_pool[i].source_stack.free()
			c.rel_scratch_pool[i].target_stack.free()
			c.rel_scratch_pool[i].source_identities.free()
			c.rel_scratch_pool[i].target_identities.free()
			c.rel_scratch_pool[i].maybe_keys.free()
			c.rel_scratch_pool[i].error_args.free()
		}
		c.rel_scratch_pool[i].maybe_set.free()
	}
	for i in 0 .. c.inf_ctx_pool.len {
		c.inf_ctx_pool[i].free()
	}
	for i in 0 .. c.deferred_buf_pool_len {
		unsafe {
			c.deferred_buf_pool[i].free()
		}
	}
	c.deferred_buf_pool_len = 0
	unsafe {
		c.diagnostics.free()
		c.file_diagnostics.free()
		c.collected_rets.free()
		c.collected_yields.free()
		c.active_fn_expr_nodes.free()
		c.active_alias_frames.free()
		c.active_alias_args.free()
		c.in_progress_props.free()
		c.in_progress_ctors.free()
		c.deferred_check_items.free()
	}
	c.err_text_cache.free()
	if !isnil(c.unused_alias_ptr) {
		mem.free_noscan(c.unused_alias_ptr)
		c.unused_alias_ptr = unsafe { nil }
		c.unused_alias_len = 0
		c.unused_alias_cap = 0
	}
	c.unused_seen_scratch.free()
	c.unused_st_scratch.free()
}

// ── Strict Option Helpers ─────────────────────────────────────────────────────

@[inline; noalloc]
pub fn (c &Checker) strict_null_checks() bool {
	return c.env.options.get_strict_option_value(c.env.options.strict_null_checks)
}

@[inline; noalloc]
pub fn (c &Checker) no_implicit_any() bool {
	return c.env.options.get_strict_option_value(c.env.options.no_implicit_any)
}

@[inline; noalloc]
pub fn (c &Checker) strict_function_types() bool {
	return c.env.options.get_strict_option_value(c.env.options.strict_function_types)
}

@[inline; noalloc]
pub fn (c &Checker) strict_bind_call_apply() bool {
	return c.env.options.get_strict_option_value(c.env.options.strict_bind_call_apply)
}

@[inline; noalloc]
pub fn (c &Checker) strict_property_initialization() bool {
	return c.env.options.get_strict_option_value(c.env.options.strict_property_initialization)
}

@[inline; noalloc]
pub fn (c &Checker) use_unknown_in_catch_variables() bool {
	return c.env.options.get_strict_option_value(c.env.options.use_unknown_in_catch_variables)
}

@[inline; noalloc]
pub fn (c &Checker) no_implicit_this() bool {
	return c.env.options.get_strict_option_value(c.env.options.no_implicit_this)
}

@[inline; noalloc]
pub fn (c &Checker) exact_optional_property_types() bool {
	return c.env.options.exact_optional_property_types == .ts_true
}

@[inline; noalloc]
pub fn (c &Checker) no_unchecked_indexed_access() bool {
	return c.env.options.no_unchecked_indexed_access == .ts_true
}

@[inline; noalloc]
pub fn (c &Checker) no_implicit_override() bool {
	return c.env.options.no_implicit_override == .ts_true
}

@[inline; noalloc]
pub fn (c &Checker) no_implicit_returns() bool {
	return c.env.options.no_implicit_returns == .ts_true
}

@[inline; noalloc]
pub fn (c &Checker) isolated_declarations() bool {
	return c.env.options.isolated_declarations == .ts_true
}

@[inline; noalloc]
pub fn (c &Checker) erasable_syntax_only() bool {
	return c.env.options.erasable_syntax_only == .ts_true
}

@[inline; noalloc]
pub fn (c &Checker) verbatim_module_syntax() bool {
	return c.env.options.verbatim_module_syntax == .ts_true
}

@[inline; noalloc]
fn (c &Checker) is_cancelled() bool {
	return !isnil(c.cancel) && c.cancel.is_cancelled()
}

@[direct_array_access; ignore_overflow; noinline]
fn checker_str_hash64_long(ptr &u8, n int) u64 {
	k1 := u64(0x9e37_79b9_7f4a_7c15)
	k2 := u64(0xbf58_476d_1ce4_e5b9)
	mut h := u64(14695981039346656037) ^ (u64(n) * k1)
	if n <= 32 {
		mut a := u64(0)
		mut b := u64(0)
		mut w0 := u64(0)
		mut w1 := u64(0)
		unsafe {
			C.memcpy(&a, ptr, 8)
			C.memcpy(&w0, ptr + 8, 8)
			C.memcpy(&w1, ptr + n - 16, 8)
			C.memcpy(&b, ptr + n - 8, 8)
		}
		h ^= w0 * k1
		h = ((h << 27) | (h >> 37)) * k2
		h ^= w1 * k2
		h ^= a * k2
		h = ((h << 31) | (h >> 33)) * k1
		h ^= b * k2
		h ^= h >> 32
		h *= k2
		return h ^ (h >> 29)
	}
	mut i := 0
	for i + 8 <= n {
		mut w := u64(0)
		unsafe {
			C.memcpy(&w, ptr + i, 8)
		}
		h ^= w * k1
		h = ((h << 27) | (h >> 37)) * k2
		i += 8
	}
	if i < n {
		mut tail := u64(0)
		unsafe {
			C.memcpy(&tail, ptr + n - 8, 8)
		}
		h ^= tail * k1
		h = ((h << 27) | (h >> 37)) * k2
	}
	h ^= h >> 32
	h *= k2
	return h ^ (h >> 29)
}

@[direct_array_access; ignore_overflow; inline]
fn checker_str_hash64(s string) u64 {
	n := s.len
	if n <= 0 {
		return 0
	}
	ptr := unsafe { &u8(s.str) }
	if _unlikely_(n > 16) {
		return checker_str_hash64_long(ptr, n)
	}
	k1 := u64(0x9e37_79b9_7f4a_7c15)
	k2 := u64(0xbf58_476d_1ce4_e5b9)
	mut h := u64(14695981039346656037) ^ (u64(n) * k1)
	mut a := u64(0)
	mut b := u64(0)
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
	h ^= a * k2
	h = ((h << 31) | (h >> 33)) * k1
	h ^= b * k2
	h ^= h >> 32
	h *= k2
	return h ^ (h >> 29)
}

@[inline]
fn (mut c Checker) intern_atom_with_hash(s string, h u64) mem.AtomId {
	if s == '' {
		return mem.empty_atom_id
	}
	idx := int(h & atom_intern_cache_mask)
	if c.atom_intern_cache[idx].atom != mem.empty_atom_id
		&& c.atom_intern_cache[idx].hash == h
		&& c.atom_intern_cache[idx].text.len == s.len
		&& unsafe { C.memcmp(c.atom_intern_cache[idx].text.str, s.str, uint(s.len)) } == 0 {
		return c.atom_intern_cache[idx].atom
	}
	mut a := unsafe { c.store.atoms }
	id := a.intern(s)
	c.atom_intern_cache[idx] = AtomInternCacheEntry{
		hash: h
		atom: id
		text: a.text_view(id)
	}
	return id
}

@[inline]
fn (mut c Checker) intern_atom(s string) mem.AtomId {
	if s == '' {
		return mem.empty_atom_id
	}
	return c.intern_atom_with_hash(s, checker_str_hash64(s))
}

@[inline]
fn (c &Checker) atom_text(atom mem.AtomId) string {
	if atom == mem.empty_atom_id {
		return ''
	}
	return c.store.atoms.text_view(atom)
}

@[inline]
fn (c &Checker) symbol_name(sym_id GlobalSymbolId) string {
	return c.atom_text(c.env.get_symbol_compact(sym_id).name_atom)
}

@[inline; noalloc]
fn node_key(fid mem.FileId, nid mem.NodeId) u64 {
	return (u64(fid) << 32) | u64(nid)
}

// ── File Switching & Diagnostics ──────────────────────────────────────────────

pub fn (mut c Checker) enter_file(fid mem.FileId) (&ast.SourceFileData, &binder.BoundFile, int) {
	prev_sf := c.sf
	prev_bf := c.bf
	prev_idx := c.file_idx
	idx := c.env.file_index(fid)
	if idx >= 0 && idx < c.env.files.len {
		c.sf = c.env.files[idx]
		c.bf = c.env.bound_files[idx]
		c.file_idx = idx
	}
	return prev_sf, prev_bf, prev_idx
}

pub fn (mut c Checker) restore_file(sf &ast.SourceFileData, bf &binder.BoundFile, idx int) {
	c.sf = unsafe { sf }
	c.bf = unsafe { bf }
	c.file_idx = idx
}

@[inline]
fn (mut c Checker) can_emit_diag() bool {
	if c.suppress_errors {
		c.suppressed_diag_hit = true
		return false
	}
	return !c.is_part_worker && c.flow_depth == 0
}

pub fn (mut c Checker) error_at_node(node mem.NodeId, code u32, args ...string) {
	if c.suppress_errors {
		c.suppressed_diag_hit = true
		return
	}
	if c.is_part_worker || isnil(c.sf) || c.flow_depth > 0 {
		return
	}
	if c.checking_file_idx >= 0 && c.file_idx != c.checking_file_idx {
		return
	}
	if c.should_skip_file_diagnostics(c.sf) {
		return
	}
	if code == 2589 && node == mem.nil_node_id {
		if c.ts2589_nil_count >= 1 {
			return
		}
		c.ts2589_nil_count++
	}
	r := if node != mem.nil_node_id {
		binder.get_error_range_for_node_cached(c.sf, node, mut c.err_text_cache)
	} else {
		ast.TextRange{
			pos: 0
			end: 0
		}
	}
	len := if r.end > r.pos { r.end - r.pos } else { i32(0) }
	c.file_diagnostics << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos,
		len, code, ...args)
}

pub fn (mut c Checker) error_at_range(pos i32, end i32, code u32, args ...string) {
	if c.suppress_errors {
		c.suppressed_diag_hit = true
		return
	}
	if c.is_part_worker || isnil(c.sf) || c.flow_depth > 0 {
		return
	}
	if c.checking_file_idx >= 0 && c.file_idx != c.checking_file_idx {
		return
	}
	if c.should_skip_file_diagnostics(c.sf) {
		return
	}
	len := if end > pos { end - pos } else { i32(0) }
	c.file_diagnostics << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, pos, len,
		code, ...args)
}

fn (c &Checker) should_skip_file_diagnostics(sf &ast.SourceFileData) bool {
	if cj := sf.check_js_directive {
		if !cj.enabled {
			return true
		}
	}
	if sf.is_declaration_file && c.env.options.skip_lib_check == .ts_true {
		return true
	}
	if sf.is_declaration_file && c.env.options.skip_default_lib_check == .ts_true
		&& sf.file_name.contains('lib.') {
		return true
	}
	return false
}

// ============================================================================
// Main File Checking Entrypoint
// ============================================================================

@[direct_array_access; inline]
pub fn (c &Checker) res_sym_l1_get(key u64) ?u32 {
	if _unlikely_(isnil(c.res_sym_l1) || key == 0) {
		return none
	}
	idx := (((key ^ (key >> 29)) * u64(0x9e37_79b9_7f4a_7c15)) >> 32) & c.res_sym_l1_mask
	slot := unsafe { &c.res_sym_l1[idx] }
	if slot.key == key {
		return slot.val
	}
	return none
}

@[direct_array_access; inline]
pub fn (mut c Checker) res_sym_l1_put(key u64, val u32) {
	if _unlikely_(isnil(c.res_sym_l1) || key == 0) {
		return
	}
	idx := (((key ^ (key >> 29)) * u64(0x9e37_79b9_7f4a_7c15)) >> 32) & c.res_sym_l1_mask
	mut slot := unsafe { &c.res_sym_l1[idx] }
	slot.key = key
	slot.val = val
}

@[inline]
fn (mut c Checker) ensure_union_l1() &UnionL1Slot {
	if _unlikely_(isnil(c.union_l1)) {
		c.union_l1 = mem.alloc_noscan_array[UnionL1Slot](2048)
	}
	return c.union_l1
}

@[inline]
fn (mut c Checker) ensure_tr_l1() &TrL1Slot {
	if _unlikely_(isnil(c.tr_l1)) {
		c.tr_l1 = mem.alloc_noscan_array[TrL1Slot](2048)
	}
	return c.tr_l1
}

@[inline]
fn (mut c Checker) ensure_cond_eval_l1() &CondEvalL1Slot {
	if _unlikely_(isnil(c.cond_eval_l1)) {
		c.cond_eval_l1 = mem.alloc_noscan_array[CondEvalL1Slot](1024)
	}
	return c.cond_eval_l1
}

const st_cur_sym_max_nodes = u32(1_048_576)
const st_cur_sym_shrink_cap = u32(65_536)

@[inline]
fn (mut c Checker) reset_st_cur_sym() {
	c.st_cur_sym_sf = unsafe { nil }
	c.st_cur_sym_file = -2
	c.st_cur_sym_len = 0
}

@[direct_array_access; inline]
fn st_node_dense_idx(sf &ast.SourceFileData, node mem.NodeId) u32 {
	if node == mem.nil_node_id || u32(node) >= 0x1000_0000
		|| u32(node) + 5 >= u32(sf.tree.pool.words.len) {
		return 0
	}
	return unsafe { (&u32(sf.tree.pool.words.data))[u32(node) + 5] }
}

@[noinline]
fn (mut c Checker) prepare_st_cur_sym() bool {
	if c.store.shared || isnil(c.sf) || c.sf.is_declaration_file
		|| c.checking_file_idx < 0 || c.file_idx != c.checking_file_idx {
		return false
	}
	need := c.sf.tree.next_id
	if need <= 1 || need > st_cur_sym_max_nodes {
		c.reset_st_cur_sym()
		return false
	}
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
	} else {
		unsafe {
			C.memset(c.st_cur_sym, 0, uint(need) * sizeof(u32))
		}
	}
	c.st_cur_sym_len = need
	c.st_cur_sym_sf = c.sf
	c.st_cur_sym_file = c.checking_file_idx
	return true
}

fn (mut c Checker) reset_per_file_caches() {
	c.ts2589_nil_count = 0
	c.last_inst_mapper = nil_mapper_id
	c.reset_st_cur_sym()
	shared_mode := c.store.shared
	if c.flow_ref_cache.count() > 0 {
		big_fr := c.flow_ref_cache.count() > if shared_mode { u64(65536) } else { u64(16384) }
		c.flow_ref_cache.clear()
		if big_fr {
			c.flow_ref_cache.shrink_to_fit()
		}
	}
	if c.flow_assign_cache.count() > 0 {
		big_fa := c.flow_assign_cache.count() > if shared_mode { u64(32768) } else { u64(8192) }
		c.flow_assign_cache.clear()
		if big_fa {
			c.flow_assign_cache.shrink_to_fit()
		}
	}
	if c.flow_state_map.count() > 0 {
		big_fs := c.flow_state_map.count() > if shared_mode { u64(32768) } else { u64(4096) }
		c.flow_state_map.clear()
		if big_fs {
			c.flow_state_map.shrink_to_fit()
		}
	}
	if c.flow_state_entries.len > 0 {
		c.flow_state_entries.clear()
	}
	if c.resolved_call_sigs.count() > 0 {
		big_rc := c.resolved_call_sigs.count() > if shared_mode { u64(32768) } else { u64(8192) }
		c.resolved_call_sigs.clear()
		if big_rc {
			c.resolved_call_sigs.shrink_to_fit()
		}
	}
	if c.active_call_exprs.count() > 0 {
		c.active_call_exprs.clear()
	}
	ht_cap := if shared_mode { u64(8192) } else { u64(2048) }
	ts_cap := if shared_mode { u64(1024) } else { u64(256) }
	for k in c.inf_ctx_used .. c.inf_ctx_pool.len {
		if c.inf_ctx_pool[k].has_tp_cache.count() > ht_cap {
			c.inf_ctx_pool[k].has_tp_cache.clear()
			c.inf_ctx_pool[k].has_tp_cache.shrink_to_fit()
		}
		if c.inf_ctx_pool[k].visited_pos.count() > ht_cap {
			c.inf_ctx_pool[k].visited_pos.clear()
			c.inf_ctx_pool[k].visited_pos.shrink_to_fit()
		}
		if c.inf_ctx_pool[k].visited_neg.count() > ht_cap {
			c.inf_ctx_pool[k].visited_neg.clear()
			c.inf_ctx_pool[k].visited_neg.shrink_to_fit()
		}
		if c.inf_ctx_pool[k].tp_seen.count() > ts_cap {
			c.inf_ctx_pool[k].tp_seen.clear()
			c.inf_ctx_pool[k].tp_seen.shrink_to_fit()
		}
	}
	inst_cap := if shared_mode { u64(131072) } else { u64(65536) }
	memo_cap := u64(65536)
	if c.instantiation_cache.count() > inst_cap {
		c.instantiation_cache.clear()
		c.instantiation_cache.shrink_to_fit()
	}
	if c.sig_inst_cache.count() > memo_cap {
		c.sig_inst_cache.clear()
		c.sig_inst_cache.shrink_to_fit()
	}
	if c.sig_rel_cache.count() > memo_cap {
		c.sig_rel_cache.clear()
		c.sig_rel_cache.shrink_to_fit()
	}
	if c.object_prop_cache.count() > memo_cap {
		c.object_prop_cache.clear()
		c.object_prop_cache.shrink_to_fit()
	}
	if c.tag_memo_map.count() > memo_cap {
		c.tag_memo_map.free()
		unsafe {
			c.tag_memo_entries.free()
		}
		c.tag_memo_entries = []TagMemoEntry{}
	}
	if c.evaluated_mapped_types.count() > memo_cap {
		c.evaluated_mapped_types.clear()
		c.evaluated_mapped_types.shrink_to_fit()
	}
	if c.expanded_alias_cache.count() > memo_cap {
		c.expanded_alias_cache.clear()
		c.expanded_alias_cache.shrink_to_fit()
	}
	if c.base_rel_miss_cache.count() > memo_cap {
		c.base_rel_miss_cache.clear()
		c.base_rel_miss_cache.shrink_to_fit()
	}
	if c.no_empty_single_base.count() > memo_cap {
		c.no_empty_single_base.clear()
		c.no_empty_single_base.shrink_to_fit()
	}
	if shared_mode {
		if c.has_tp_cache.count() > 65536 {
			c.has_tp_cache.clear()
			c.has_tp_cache.shrink_to_fit()
		}
		if c.outer_tp_cache.count() > 65536 {
			c.outer_tp_cache.clear()
			c.outer_tp_cache.shrink_to_fit()
		}
		if c.object_has_tp_cache.count() > 65536 {
			c.object_has_tp_cache.clear()
			c.object_has_tp_cache.shrink_to_fit()
		}
		if c.object_free_tp_cache.count() > 65536 {
			c.object_free_tp_cache.clear()
			c.object_free_tp_cache.shrink_to_fit()
		}
		if c.index_type_l1.count() > 16384 {
			c.index_type_l1.clear()
			c.index_type_l1.shrink_to_fit()
		}
		if c.indexed_access_l1.count() > 16384 {
			c.indexed_access_l1.clear()
			c.indexed_access_l1.shrink_to_fit()
		}
		if c.lazy_props.len > 32768 {
			unsafe {
				c.lazy_props.free()
			}
			c.lazy_props = []PropertyInfo{}
			c.lazy_prop_map.free()
		}
	} else {
		if c.lazy_props.len > 8192 {
			unsafe {
				c.lazy_props.free()
			}
			c.lazy_props = []PropertyInfo{}
			c.lazy_prop_map.free()
		}
	}
	if c.flow_state_entries.len == 0 && c.flow_state_entries.cap > 4096 {
		unsafe {
			c.flow_state_entries.free()
		}
		c.flow_state_entries = []FlowStateCacheEntry{}
		c.flow_state_map.free()
	}
	if c.unused_alias_cap > 4096 {
		mem.free_noscan(c.unused_alias_ptr)
		c.unused_alias_ptr = unsafe { nil }
		c.unused_alias_len = 0
		c.unused_alias_cap = 0
	}
	if c.unused_seen_scratch.slots.len > 4096 {
		c.unused_seen_scratch.free()
	}
	c.unused_st_scratch.shrink_if_large()
}

fn (mut c Checker) shrink_scratch_pools() {
	if c.flow_depth == 0 {
		if c.flow_node_bloom.cap > 1024 {
			unsafe {
				c.flow_node_bloom.free()
			}
			c.flow_node_bloom = []u64{}
		}
		if c.flow_reach_bloom.cap > 1024 {
			unsafe {
				c.flow_reach_bloom.free()
			}
			c.flow_reach_bloom = []u64{}
		}
		if c.flow_node_opaque.cap > 4096 {
			unsafe {
				c.flow_node_opaque.free()
			}
			c.flow_node_opaque = []u8{}
		}
		if c.flow_reach_opaque.cap > 4096 {
			unsafe {
				c.flow_reach_opaque.free()
			}
			c.flow_reach_opaque = []u8{}
		}
		if c.flow_start_jump.cap > 1024 {
			unsafe {
				c.flow_start_jump.free()
			}
			c.flow_start_jump = []u32{}
		}
		if c.flow_skip_file >= 0 {
			c.flow_skip_file = -1
			c.flow_skip_steps_file = -1
		}
		for i in 2 .. c.flow_visited_pool.len {
			c.flow_visited_pool[i].free()
			unsafe {
				c.flow_state_pool[i].extra_atoms.free()
			}
			c.flow_state_pool[i].extra_atoms = []mem.AtomId{}
			c.flow_state_pool[i].flow_arena.free()
		}
		for i in 0 .. 2 {
			if c.flow_visited_pool[i].count() == 0 {
				c.flow_visited_pool[i].shrink_to_fit()
			}
			if c.flow_state_pool[i].extra_atoms.cap > 128 {
				unsafe {
					c.flow_state_pool[i].extra_atoms.free()
				}
				c.flow_state_pool[i].extra_atoms = []mem.AtomId{}
			}
			if c.flow_state_pool[i].flow_arena.capacity_bytes() > 65536 {
				c.flow_state_pool[i].flow_arena.free()
			}
		}
	}
	if c.deferred_buf_pool_len > 0 {
		mut kept := 0
		for i in 0 .. c.deferred_buf_pool_len {
			if kept < 2 && c.deferred_buf_pool[i].cap <= 256 {
				if kept != i {
					c.deferred_buf_pool[kept] = c.deferred_buf_pool[i]
					c.deferred_buf_pool[i] = []DeferredCheckItem{}
				}
				kept++
			} else {
				unsafe {
					c.deferred_buf_pool[i].free()
				}
				c.deferred_buf_pool[i] = []DeferredCheckItem{}
			}
		}
		c.deferred_buf_pool_len = kept
	}
	if c.rel_scratch_used == 0 {
		for i in 1 .. c.rel_scratch_pool.len {
			unsafe {
				c.rel_scratch_pool[i].source_stack.free()
				c.rel_scratch_pool[i].target_stack.free()
				c.rel_scratch_pool[i].source_identities.free()
				c.rel_scratch_pool[i].target_identities.free()
				c.rel_scratch_pool[i].maybe_keys.free()
				c.rel_scratch_pool[i].error_args.free()
			}
			c.rel_scratch_pool[i].source_stack = []mem.TypeId{}
			c.rel_scratch_pool[i].target_stack = []mem.TypeId{}
			c.rel_scratch_pool[i].source_identities = []u64{}
			c.rel_scratch_pool[i].target_identities = []u64{}
			c.rel_scratch_pool[i].maybe_keys = []u64{}
			c.rel_scratch_pool[i].error_args = []string{}
			c.rel_scratch_pool[i].maybe_set.free()
		}
		if c.rel_scratch_pool[0].source_stack.cap > 512 {
			unsafe {
				c.rel_scratch_pool[0].source_stack.free()
			}
			c.rel_scratch_pool[0].source_stack = []mem.TypeId{}
		}
		if c.rel_scratch_pool[0].target_stack.cap > 512 {
			unsafe {
				c.rel_scratch_pool[0].target_stack.free()
			}
			c.rel_scratch_pool[0].target_stack = []mem.TypeId{}
		}
		if c.rel_scratch_pool[0].maybe_keys.cap > 512 {
			unsafe {
				c.rel_scratch_pool[0].maybe_keys.free()
			}
			c.rel_scratch_pool[0].maybe_keys = []u64{}
		}
		if c.rel_scratch_pool[0].maybe_set.count() == 0 {
			c.rel_scratch_pool[0].maybe_set.shrink_to_fit()
		}
	}
	if c.inf_ctx_used == 0 {
		for k in 2 .. c.inf_ctx_pool.len {
			c.inf_ctx_pool[k].free()
			c.inf_ctx_pool[k] = InferenceContext{}
		}
		for k in 0 .. 2 {
			if c.inf_ctx_pool[k].has_tp_cache.count() > 2048 {
				c.inf_ctx_pool[k].has_tp_cache.clear()
				c.inf_ctx_pool[k].has_tp_cache.shrink_to_fit()
			}
			if c.inf_ctx_pool[k].visited_pos.count() > 2048 {
				c.inf_ctx_pool[k].visited_pos.clear()
				c.inf_ctx_pool[k].visited_pos.shrink_to_fit()
			}
			if c.inf_ctx_pool[k].visited_neg.count() > 2048 {
				c.inf_ctx_pool[k].visited_neg.clear()
				c.inf_ctx_pool[k].visited_neg.shrink_to_fit()
			}
			if c.inf_ctx_pool[k].tp_seen.count() > 256 {
				c.inf_ctx_pool[k].tp_seen.clear()
				c.inf_ctx_pool[k].tp_seen.shrink_to_fit()
			}
			if c.inf_ctx_pool[k].arena.capacity_bytes() > 65536 {
				c.inf_ctx_pool[k].arena.free()
			}
			if c.inf_ctx_pool[k].scratch_arena.capacity_bytes() > 65536 {
				c.inf_ctx_pool[k].scratch_arena.free()
			}
		}
	}
	if c.tp_seen_scratch.count() == 0 {
		c.tp_seen_scratch.shrink_to_fit()
	}
	if c.union_seen_scratch.count() == 0 {
		c.union_seen_scratch.shrink_to_fit()
	}
	if c.infer_seen_scratch.count() == 0 {
		c.infer_seen_scratch.shrink_to_fit()
	}
	if c.flow_seen_scratch.count() == 0 {
		c.flow_seen_scratch.shrink_to_fit()
	}
	if c.reassigned_flow_syms.count() == 0 {
		c.reassigned_flow_syms.shrink_to_fit()
	}
	if c.active_fn_expr_nodes.len == 0 && c.active_fn_expr_nodes.cap > 256 {
		unsafe {
			c.active_fn_expr_nodes.free()
		}
		c.active_fn_expr_nodes = []u64{}
	}
	if c.collected_rets.len == 0 && c.collected_rets.cap > 256 {
		unsafe {
			c.collected_rets.free()
		}
		c.collected_rets = []mem.TypeId{}
	}
	if c.collected_yields.len == 0 && c.collected_yields.cap > 256 {
		unsafe {
			c.collected_yields.free()
		}
		c.collected_yields = []mem.TypeId{}
	}
	if c.active_alias_frames.len == 0 && c.active_alias_frames.cap > 128 {
		unsafe {
			c.active_alias_frames.free()
		}
		c.active_alias_frames = []ActiveAliasFrame{}
	}
	if c.active_alias_args.len == 0 && c.active_alias_args.cap > 256 {
		unsafe {
			c.active_alias_args.free()
		}
		c.active_alias_args = []mem.TypeId{}
	}
}

pub fn (mut c Checker) check_source_file(file_idx int) []diag.Diagnostic {
	return c.check_source_file_with_tracker(file_idx, -1, unsafe { nil })
}

@[direct_array_access]
pub fn (mut c Checker) check_source_file_with_tracker(file_idx int, worker_id int, tracker &FilePartTracker) []diag.Diagnostic {
	if file_idx < 0 || file_idx >= c.env.files.len || c.is_cancelled() {
		return empty_checker_diags
	}
	t0 := time.ticks()
	c.sf = c.env.files[file_idx]
	c.inst_budget_resets = 0
	c.current_inst_count = 0
	c.top_inst_start = c.local_inst_count
	c.bf = c.env.bound_files[file_idx]
	c.file_idx = file_idx
	prev_checking := c.checking_file_idx
	c.checking_file_idx = file_idx
	if prev_checking != file_idx {
		c.reset_st_cur_sym()
	}
	c.file_diagnostics = []diag.Diagnostic{}
	c.rules.reset_for_file()
	if prev_checking < 0 && c.flow_depth == 0 {
		c.reset_per_file_caches()
	}

	// Skip JS files unless allowJs + (checkJs or @ts-check)
	if c.sf.is_js() && !c.should_check_js_file(c.sf) {
		if prev_checking != file_idx {
			c.reset_st_cur_sym()
		}
		c.checking_file_idx = prev_checking
		c.stats.files_checked++
		c.stats.check_time_ns += u64(time.ticks() - t0) * 1_000_000
		return empty_checker_diags
	}
	if c.sf.script_kind == .json || c.should_skip_file_diagnostics(c.sf) {
		if prev_checking != file_idx {
			c.reset_st_cur_sym()
		}
		c.checking_file_idx = prev_checking
		c.stats.files_checked++
		c.stats.check_time_ns += u64(time.ticks() - t0) * 1_000_000
		return empty_checker_diags
	}

	// Check each top-level statement (splitting large/medium files dynamically across idle workers)
	prev_tracker := c.part_tracker
	c.part_tracker = unsafe { tracker }
	stmts := c.sf.statement_nodes()
	tlen := if c.sf.text.len > 0 { c.sf.text.len } else { int(c.sf.text_len_cached) }
	prev_def_active := c.deferred_check_active
	prev_def_items := c.deferred_check_items
	c.deferred_check_items = c.take_deferred_buf()
	tail_or_parked := !isnil(tracker) && worker_id >= 0 && tracker.is_tail_or_parked()
	c.deferred_check_active = !isnil(tracker) && worker_id >= 0
		&& !c.suppress_errors && !c.sf.is_declaration_file
		&& (tlen >= 2048 || (tlen >= 512 && tail_or_parked))
	can_split_file := !isnil(tracker) && worker_id >= 0 && stmts.len >= 2
		&& (tlen >= 4096 || (tlen >= 2048 && tail_or_parked))
	if can_split_file {
		split_start := if !isnil(tracker) && tracker.total_workers >= 2 {
			c.find_parallel_split_start(stmts, false)
		} else {
			0
		}
		for si in 0 .. split_start {
			if c.is_cancelled() {
				break
			}
			c.check_source_element(stmts[si])
		}
		if stmts.len - split_start >= 2 && !c.is_cancelled() {
			mut mt := unsafe { tracker }
			rem_stmts := stmts[split_start..]
			rem_span := c.sf.end(rem_stmts[rem_stmts.len - 1]) - c.sf.pos(rem_stmts[0])
			if rem_span >= 2048 {
				if mut slot := mt.begin_file_stmts(worker_id, file_idx, rem_stmts) {
					for {
						if c.is_cancelled() {
							break
						}
						si := int(stdatomic.add_u64(&slot.next_stmt, 1) - 1)
						if si >= rem_stmts.len {
							break
						}
						c.check_source_element(rem_stmts[si])
					}
					extra, helper_recheck := mt.end_file_stmts(worker_id)
					for d in extra {
						c.file_diagnostics << d
					}
					unsafe {
						extra.free()
					}
					if helper_recheck {
						c.rules.needs_recheck = true
					}
				} else {
					c.check_stmts_with_byte_part(rem_stmts, file_idx, worker_id, mt)
				}
			} else if tlen >= 1024 && c.part_end_pos < 0 {
				c.check_stmts_with_byte_part(rem_stmts, file_idx, worker_id, mt)
			} else {
				for stmt in rem_stmts {
					if c.is_cancelled() {
						break
					}
					c.check_source_element(stmt)
				}
			}
		} else {
			for si in split_start .. stmts.len {
				if c.is_cancelled() {
					break
				}
				c.check_source_element(stmts[si])
			}
		}
	} else if !isnil(tracker) && worker_id >= 0 && stmts.len >= 2 && tlen >= 1024
		&& c.part_end_pos < 0 && (tail_or_parked || isnil(tracker.queue)) {
		mut mt := unsafe { tracker }
		split_start := if mt.total_workers >= 2 {
			c.find_parallel_split_start(stmts, false)
		} else {
			0
		}
		for si in 0 .. split_start {
			if c.is_cancelled() {
				break
			}
			c.check_source_element(stmts[si])
		}
		if stmts.len - split_start >= 2 && !c.is_cancelled() {
			rem_stmts := stmts[split_start..]
			c.check_stmts_with_byte_part(rem_stmts, file_idx, worker_id, mt)
		} else {
			for si in split_start .. stmts.len {
				if c.is_cancelled() {
					break
				}
				c.check_source_element(stmts[si])
			}
		}
	} else {
		for stmt in stmts {
			if c.is_cancelled() {
				break
			}
			if c.part_end_pos >= 0 && c.sf.pos(stmt) >= c.part_end_pos {
				break
			}
			c.check_source_element(stmt)
		}
	}
	if c.deferred_check_items.len > 0 {
		c.drain_deferred_check_items(file_idx, worker_id, tracker)
	}
	c.return_deferred_buf(mut c.deferred_check_items)
	c.deferred_check_items = prev_def_items
	c.deferred_check_active = prev_def_active
	c.part_tracker = prev_tracker
	unsafe {
		stmts.free()
	}

	if !c.is_part_worker && c.part_end_pos < 0 && !c.sf.is_declaration_file
		&& (c.env.options.no_unused_locals == .ts_true
			|| c.env.options.no_unused_parameters == .ts_true) {
		c.check_unused_identifiers_in_file()
	}

	// Apply comment directives (@ts-ignore / @ts-expect-error)
	filtered := c.apply_comment_directives(c.sf, c.file_diagnostics)
	c.err_text_cache.free()
	if filtered.data != c.file_diagnostics.data {
		unsafe {
			c.file_diagnostics.free()
		}
	}
	c.file_diagnostics = []diag.Diagnostic{}
	if prev_checking != file_idx {
		c.reset_st_cur_sym()
	}
	c.checking_file_idx = prev_checking
	if c.local_inst_count > 0 {
		if c.store.shared {
			stdatomic.add_u64(&c.store.instantiation_count, int(c.local_inst_count))
		} else {
			c.store.instantiation_count += c.local_inst_count
		}
		c.local_inst_count = 0
	}
	dt_ms := u64(time.ticks() - t0)
	c.stats.files_checked++
	c.stats.check_time_ns += dt_ms * 1_000_000
	return filtered
}

@[noinline]
fn (mut c Checker) check_stmts_with_byte_part(stmts []mem.NodeId, file_idx int, worker_id int, mt_in &FilePartTracker) {
	if stmts.len == 0 || c.is_cancelled() {
		return
	}
	mut mt := unsafe { mt_in }
	bp_start := c.sf.pos(stmts[0])
	bp_end := c.sf.end(stmts[stmts.len - 1])
	if c.part_end_pos < 0 && stmts.len >= 2 && bp_end - bp_start >= byte_part_steal_min_bytes
		&& mt.begin_byte_part(worker_id, file_idx, bp_start, bp_end) {
		for stmt in stmts {
			if c.is_cancelled() {
				break
			}
			if !mt.claim_file_stmt_pos(worker_id, c.sf.pos(stmt), c.sf.end(stmt)) {
				break
			}
			c.check_source_element(stmt)
		}
		_, extra, helper_recheck := mt.end_file_with_diags(worker_id)
		for d in extra {
			c.file_diagnostics << d
		}
		unsafe {
			extra.free()
		}
		if helper_recheck {
			c.rules.needs_recheck = true
		}
		return
	}
	for stmt in stmts {
		if c.is_cancelled() {
			break
		}
		if c.part_end_pos >= 0 && c.sf.pos(stmt) >= c.part_end_pos {
			break
		}
		c.check_source_element(stmt)
	}
}

@[direct_array_access; noinline]
pub fn (mut c Checker) check_source_file_stolen_part(part StolenPart, tracker &FilePartTracker) {
	file_idx := part.file_idx
	mut mt := unsafe { tracker }
	if file_idx < 0 || file_idx >= c.env.files.len || c.is_cancelled() {
		mt.finish_stolen_part(part, empty_checker_diags, false)
		return
	}
	prev_file := c.file_idx
	prev_sf := c.sf
	prev_bf := c.bf
	prev_resets := c.inst_budget_resets
	prev_inst_cnt := c.current_inst_count
	prev_top_inst := c.top_inst_start
	prev_ts2589 := c.ts2589_nil_count
	c.sf = c.env.files[file_idx]
	c.inst_budget_resets = 0
	c.current_inst_count = 0
	c.top_inst_start = c.local_inst_count
	c.ts2589_nil_count = 0
	c.bf = c.env.bound_files[file_idx]
	c.file_idx = file_idx
	c.sync_cur_nr_fast()
	prev_checking := c.checking_file_idx
	prev_tracker := c.part_tracker
	prev_def_active := c.deferred_check_active
	prev_def_items := c.deferred_check_items
	prev_in_ret_expr := c.in_return_expr
	prev_def_node := c.active_deferred_node
	prev_is_part := c.is_part_worker
	prev_part_end := c.part_end_pos
	c.deferred_check_items = c.take_deferred_buf()
	c.checking_file_idx = file_idx
	if prev_checking != file_idx {
		c.reset_st_cur_sym()
	}
	c.part_tracker = unsafe { tracker }
	c.in_return_expr = false
	c.active_deferred_node = mem.nil_node_id
	c.is_part_worker = false
	c.part_end_pos = -1
	tlen := if c.sf.text.len > 0 { c.sf.text.len } else { int(c.sf.text_len_cached) }
	c.deferred_check_active = !isnil(tracker) && c.worker_id >= 0
		&& !c.suppress_errors && !c.sf.is_declaration_file && tlen >= 2048
	c.rules.reset_for_file()
	if prev_checking < 0 && c.flow_depth == 0 {
		c.reset_per_file_caches()
	}
	c.file_diagnostics = []diag.Diagnostic{}
	stmts := c.sf.statement_nodes()
	part_start := part.start_pos
	mut lo := 0
	mut hi := stmts.len
	for lo < hi {
		mid := lo + ((hi - lo) >> 1)
		if c.sf.pos(stmts[mid]) < part_start {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	for i := lo; i < stmts.len; i++ {
		if c.is_cancelled() {
			break
		}
		stmt := stmts[i]
		if !mt.claim_stolen_part_stmt_pos(part, c.sf.pos(stmt), c.sf.end(stmt)) {
			break
		}
		c.check_source_element(stmt)
	}
	unsafe {
		stmts.free()
	}
	if c.deferred_check_items.len > 0 {
		c.drain_deferred_check_items(file_idx, c.worker_id, tracker)
	}
	if c.local_inst_count > 0 {
		if c.store.shared {
			stdatomic.add_u64(&c.store.instantiation_count, int(c.local_inst_count))
		} else {
			c.store.instantiation_count += c.local_inst_count
		}
		c.local_inst_count = 0
	}
	mt.finish_stolen_part(part, c.file_diagnostics, c.rules.needs_recheck)
	c.err_text_cache.free()
	unsafe {
		c.file_diagnostics.free()
	}
	c.file_diagnostics = []diag.Diagnostic{}
	c.return_deferred_buf(mut c.deferred_check_items)
	c.deferred_check_items = prev_def_items
	c.part_end_pos = prev_part_end
	c.is_part_worker = prev_is_part
	c.active_deferred_node = prev_def_node
	c.in_return_expr = prev_in_ret_expr
	c.deferred_check_active = prev_def_active
	c.part_tracker = prev_tracker
	if prev_checking != file_idx {
		c.reset_st_cur_sym()
	}
	c.checking_file_idx = prev_checking
	c.ts2589_nil_count = prev_ts2589
	c.top_inst_start = prev_top_inst
	c.current_inst_count = prev_inst_cnt
	c.inst_budget_resets = prev_resets
	c.sf = prev_sf
	c.bf = prev_bf
	c.file_idx = prev_file
	c.sync_cur_nr_fast()
}

@[direct_array_access]
pub fn (mut c Checker) check_source_file_stolen(file_idx int, mut slot ActivePartJob, tracker &FilePartTracker) {
	if file_idx < 0 || file_idx >= c.env.files.len || c.is_cancelled() {
		mut mt := unsafe { tracker }
		mt.finish_stolen_stmts(mut slot, empty_checker_diags, false)
		return
	}
	prev_file := c.file_idx
	prev_sf := c.sf
	prev_bf := c.bf
	prev_resets := c.inst_budget_resets
	prev_inst_cnt := c.current_inst_count
	prev_top_inst := c.top_inst_start
	prev_ts2589 := c.ts2589_nil_count
	c.sf = c.env.files[file_idx]
	c.inst_budget_resets = 0
	c.current_inst_count = 0
	c.top_inst_start = c.local_inst_count
	c.ts2589_nil_count = 0
	c.bf = c.env.bound_files[file_idx]
	c.file_idx = file_idx
	c.sync_cur_nr_fast()
	prev_checking := c.checking_file_idx
	prev_tracker := c.part_tracker
	prev_def_active := c.deferred_check_active
	prev_def_items := c.deferred_check_items
	prev_in_ret_expr := c.in_return_expr
	prev_def_node := c.active_deferred_node
	prev_is_part := c.is_part_worker
	c.deferred_check_items = c.take_deferred_buf()
	c.checking_file_idx = file_idx
	if prev_checking != file_idx {
		c.reset_st_cur_sym()
	}
	c.part_tracker = unsafe { tracker }
	c.in_return_expr = false
	c.active_deferred_node = mem.nil_node_id
	c.is_part_worker = false
	tlen := if c.sf.text.len > 0 { c.sf.text.len } else { int(c.sf.text_len_cached) }
	c.deferred_check_active = !isnil(tracker) && c.worker_id >= 0
		&& !c.suppress_errors && !c.sf.is_declaration_file && tlen >= 2048
	c.rules.reset_for_file()
	if prev_checking < 0 && c.flow_depth == 0 {
		c.reset_per_file_caches()
	}
	c.file_diagnostics = []diag.Diagnostic{}
	stmts := slot.stmts
	mut mt := unsafe { tracker }
	for {
		if c.is_cancelled() {
			break
		}
		si := int(stdatomic.add_u64(&slot.next_stmt, 1) - 1)
		if si >= stmts.len {
			break
		}
		c.check_source_element(stmts[si])
	}
	if c.deferred_check_items.len > 0 {
		c.drain_deferred_check_items(file_idx, c.worker_id, tracker)
	}
	if c.local_inst_count > 0 {
		if c.store.shared {
			stdatomic.add_u64(&c.store.instantiation_count, int(c.local_inst_count))
		} else {
			c.store.instantiation_count += c.local_inst_count
		}
		c.local_inst_count = 0
	}
	mt.finish_stolen_stmts(mut slot, c.file_diagnostics, c.rules.needs_recheck)
	c.err_text_cache.free()
	unsafe {
		c.file_diagnostics.free()
	}
	c.file_diagnostics = []diag.Diagnostic{}
	c.return_deferred_buf(mut c.deferred_check_items)
	c.deferred_check_items = prev_def_items
	c.is_part_worker = prev_is_part
	c.active_deferred_node = prev_def_node
	c.in_return_expr = prev_in_ret_expr
	c.deferred_check_active = prev_def_active
	c.part_tracker = prev_tracker
	if prev_checking != file_idx {
		c.reset_st_cur_sym()
	}
	c.checking_file_idx = prev_checking
	c.ts2589_nil_count = prev_ts2589
	c.top_inst_start = prev_top_inst
	c.current_inst_count = prev_inst_cnt
	c.inst_budget_resets = prev_resets
	c.sf = prev_sf
	c.bf = prev_bf
	c.file_idx = prev_file
	c.sync_cur_nr_fast()
}

@[direct_array_access]
pub fn (mut c Checker) check_source_file_range(file_idx int, start_pos i32, end_pos i32) {
	if file_idx < 0 || file_idx >= c.env.files.len || (end_pos >= 0 && end_pos <= start_pos)
		|| c.is_cancelled() {
		return
	}
	prev_file := c.file_idx
	c.sf = c.env.files[file_idx]
	c.inst_budget_resets = 0
	c.current_inst_count = 0
	c.top_inst_start = c.local_inst_count
	c.bf = c.env.bound_files[file_idx]
	if c.should_skip_file_diagnostics(c.sf) {
		return
	}
	c.file_idx = file_idx
	prev_checking := c.checking_file_idx
	c.checking_file_idx = file_idx
	if prev_checking != file_idx {
		c.reset_st_cur_sym()
	}
	prev_part := c.is_part_worker
	prev_sup := c.suppress_errors
	prev_def_active := c.deferred_check_active
	c.is_part_worker = true
	c.suppress_errors = true
	c.deferred_check_active = false
	c.rules.reset_for_file()
	if c.flow_depth == 0 && (prev_file != file_idx || c.flow_ref_cache.count() > 8192) {
		c.reset_per_file_caches()
	}
	c.file_diagnostics.clear()
	stmts := c.sf.statement_nodes()
	for stmt in stmts {
		if c.is_cancelled() {
			break
		}
		if c.sf.end(stmt) <= start_pos {
			continue
		}
		if end_pos >= 0 && c.sf.pos(stmt) >= end_pos {
			break
		}
		c.check_source_element(stmt)
	}
	unsafe {
		stmts.free()
	}
	c.file_diagnostics.clear()
	c.err_text_cache.free()
	c.is_part_worker = prev_part
	c.suppress_errors = prev_sup
	c.deferred_check_active = prev_def_active
	if prev_checking != file_idx {
		c.reset_st_cur_sym()
	}
	c.checking_file_idx = prev_checking
}

fn (c &Checker) should_check_js_file(sf &ast.SourceFileData) bool {
	if cj := sf.check_js_directive {
		return cj.enabled
	}
	return c.env.options.check_js == .ts_true
}

fn next_code_line_after_directive(sf &ast.SourceFileData, end_pos i32) int {
	text := sf.text
	if text.len == 0 {
		return sf.line_map.line_of_position(int(end_pos))
	}
	mut pos := int(end_pos)
	for pos < text.len && text[pos] != `\n` {
		pos++
	}
	for pos < text.len {
		ch := text[pos]
		if ch == ` ` || ch == `\t` || ch == `\r` || ch == `\n` {
			pos++
			continue
		}
		if ch == `/` && pos + 1 < text.len {
			if text[pos + 1] == `/` {
				pos += 2
				for pos < text.len && text[pos] != `\n` {
					pos++
				}
				continue
			}
			if text[pos + 1] == `*` {
				pos += 2
				for pos + 1 < text.len && !(text[pos] == `*` && text[pos + 1] == `/`) {
					pos++
				}
				if pos + 1 < text.len {
					pos += 2
				} else {
					pos = text.len
				}
				continue
			}
		}
		break
	}
	return sf.line_map.line_of_position(pos)
}

fn (mut c Checker) apply_comment_directives(sf &ast.SourceFileData, diags_in []diag.Diagnostic) []diag.Diagnostic {
	if sf.comment_directives.len == 0 {
		return diags_in
	}
	mut suppressed := []bool{len: diags_in.len}
	mut out := []diag.Diagnostic{cap: diags_in.len}
	for dir in sf.comment_directives {
		dir_line := sf.line_map.line_of_position(int(dir.loc.pos))
		target_line := next_code_line_after_directive(sf, dir.loc.end)
		mut matched_any := false
		for i, d in diags_in {
			d_line := sf.line_map.line_of_position(int(d.start))
			if d_line == dir_line + 1 || d_line == target_line {
				suppressed[i] = true
				matched_any = true
			}
		}
		if !matched_any && dir.kind == .expect_error && !c.should_skip_file_diagnostics(sf) {
			len := if dir.loc.end > dir.loc.pos { dir.loc.end - dir.loc.pos } else { i32(0) }
			out << diag.new_diagnostic_by_code(sf.file_id, sf.file_name, dir.loc.pos, len,
				2578)
		}
	}
	for i, d in diags_in {
		if !suppressed[i] {
			out << d
		}
	}
	unsafe {
		suppressed.free()
	}
	return out
}

// ============================================================================
// Statements & Declarations
// ============================================================================

fn (mut c Checker) check_source_element(node mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	if !c.sf.is_declaration_file && (c.bf.node_flags_of(node) & ast.nf_unreachable) != 0
		&& c.env.options.allow_unreachable_code == .ts_false {
		k := c.sf.kind(node)
		if k != .function_declaration && k != .interface_declaration && k != .type_alias_declaration
			&& k != .js_type_alias_declaration && k != .empty_statement {
			c.error_at_node(node, 7027)
		}
	}

	k := c.sf.kind(node)
	match k {
		.variable_statement {
			c.check_variable_statement(node)
		}
		.function_declaration {
			c.check_function_declaration(node)
		}
		.class_declaration {
			c.check_class_declaration(node)
		}
		.interface_declaration {
			c.check_interface_declaration(node)
		}
		.type_alias_declaration, .js_type_alias_declaration {
			c.check_type_alias_declaration(node)
		}
		.enum_declaration {
			c.check_enum_declaration(node)
		}
		.module_declaration {
			c.check_module_declaration(node)
		}
		.import_declaration, .import_equals_declaration {
			c.check_import_declaration(node)
		}
		.export_declaration {
			c.check_export_declaration(node)
		}
		.export_assignment {
			c.check_export_assignment(node)
		}
		.expression_statement {
			c.check_expression(c.sf.tree.expression_of(node))
		}
		.block, .module_block {
			stmts := c.sf.tree.list_slice(c.sf.tree.statements_of(node))
			if (c.sf.tree.flags(node) & ast.nf_ambient) != 0 && !c.sf.is_declaration_file {
				pk := c.sf.kind(c.sf.tree.parent(node))
				if k == .module_block || pk == .block || pk == .source_file {
					c.check_ambient_block_statements(stmts)
				}
			}
			if _unlikely_(!isnil(c.part_tracker) && c.worker_id >= 0
				&& !c.is_part_worker && !c.suppress_errors && !c.sf.is_declaration_file
				&& c.flow_depth == 0 && c.active_collect_fn == mem.nil_node_id
				&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
				&& c.resolving_type_nodes.count() == 0 && c.in_progress_props.len == 0
				&& c.active_call_exprs.count() == 0 && c.active_fn_expr_nodes.len == 0) {
				mt_ptr := unsafe { c.part_tracker }
				fast_w := mt_ptr.total_workers >= 6
				tail_mode := mt_ptr.is_tail_or_parked()
				min_stmts := if k == .module_block {
					12
				} else if tail_mode {
					6
				} else if fast_w {
					8
				} else {
					12
				}
				min_span := if k == .module_block {
					49152
				} else if tail_mode {
					8192
				} else if fast_w {
					8192
				} else {
					49152
				}
				if stmts.len >= min_stmts && (c.sf.end(node) - c.sf.pos(node)) >= min_span {
					if c.check_block_statements_parallel(node, mem.nil_node_id, stmts) {
						return
					}
				}
			}
			for st in stmts {
				c.check_source_element(st)
			}
		}
		.if_statement {
			c.check_if_statement(node)
		}
		.while_statement, .do_statement {
			cond := c.sf.tree.expression_of(node)
			body := c.sf.tree.get_node_field_row(node, &ast.slot_statement)
			if k == .do_statement {
				c.check_source_element(body)
				c.check_truthiness_of_condition(cond)
				c.check_expression(cond)
			} else {
				c.check_truthiness_of_condition(cond)
				c.check_expression(cond)
				c.check_source_element(body)
			}
		}
		.for_statement {
			c.check_for_statement(node)
		}
		.for_in_statement, .for_of_statement {
			c.check_for_in_or_of_statement(node, k == .for_of_statement)
		}
		.switch_statement {
			c.check_switch_statement(node)
		}
		.try_statement {
			c.check_try_statement(node)
		}
		.throw_statement {
			expr := c.sf.tree.expression_of(node)
			if expr != mem.nil_node_id {
				c.check_expression(expr)
			}
		}
		.return_statement {
			c.check_return_statement(node)
		}
		.labeled_statement {
			c.check_source_element(c.sf.tree.get_node_field_row(node, &ast.slot_statement))
		}
		.with_statement {
			c.check_expression(c.sf.tree.expression_of(node))
			if c.sf.parse_diagnostics.len == 0 {
				stmt := c.sf.tree.get_node_field_row(node, &ast.slot_statement)
				r := binder.get_error_range_for_node_cached(c.sf, node, mut c.err_text_cache)
				start := r.pos
				end := if stmt != mem.nil_node_id { c.sf.pos(stmt) } else { r.end }
				c.error_at_range(start, if end > start { end } else { r.end }, 2410)
			}
		}
		.empty_statement, .debugger_statement, .break_statement, .continue_statement,
		.missing_declaration, .not_emitted_statement {
			// nothing to check
		}
		else {}
	}
}

@[noinline]
fn (mut c Checker) check_variable_statement(node mem.NodeId) {
	decl_list := c.sf.tree.get_node_field_row(node, &ast.slot_declaration_list)
	if decl_list == mem.nil_node_id {
		return
	}
	decls := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(decl_list, &ast.slot_declarations))
	is_const := (c.sf.tree.flags(decl_list) & ast.nf_const) != 0
	is_using := (c.sf.tree.flags(decl_list) & ast.nf_using) != 0
	is_ambient := c.sf.is_declaration_file || binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient)
	is_exported := binder.has_syntactic_modifier(c.sf, node, ast.mf_export)

	for decl in decls {
		c.check_variable_declaration(decl, is_const, is_using, is_ambient, is_exported)
	}
}

fn (mut c Checker) check_variable_declaration(decl mem.NodeId, is_const bool, is_using bool, is_ambient bool, is_exported bool) {
	v := c.sf.tree.as_variable_decl(decl)
	if v.exclamation_token != mem.nil_node_id && v.type_node == mem.nil_node_id && !is_ambient
		&& c.can_emit_diag() {
		c.error_at_node(v.exclamation_token, 1264)
	}
	mut prev_sym_ty := mem.nil_type_id
	if !is_const && !is_using && !binder.is_binding_pattern(c.sf, v.name) {
		psym := c.get_resolved_symbol(v.name)
		if psym != nil_global_symbol_id {
			prev_sym_ty = c.symbol_links.get_or_default(u64(psym), SymbolLinks{}).resolved_type
		}
	}
	mut declared_ty := mem.nil_type_id
	mut eff_type_node := v.type_node
	if eff_type_node == mem.nil_node_id && _unlikely_(c.sf.is_js()) {
		eff_type_node = c.get_jsdoc_type_node_for_var(decl)
	}
	if eff_type_node != mem.nil_node_id {
		decl_lim0 := c.rules.limit_seq
		if v.type_node != mem.nil_node_id {
			c.check_type_node_grammar_and_params(eff_type_node)
		}
		declared_ty = c.get_type_from_type_node(eff_type_node)
		if !binder.is_binding_pattern(c.sf, v.name) {
			c.set_resolved_type_for_decl_guarded(v.name, declared_ty,
				c.rules.limit_seq == decl_lim0)
		}
	}

	if v.initializer != mem.nil_node_id {
		init_lim0 := c.rules.limit_seq
		init_unw := binder.skip_parentheses(c.sf, v.initializer)
		if c.sf.kind(init_unw) in [.as_expression, .satisfies_expression, .type_assertion_expression] {
			c.check_type_node_grammar_and_params(c.sf.tree.type_of(init_unw))
		}
		init_ty := if declared_ty != mem.nil_type_id {
			c.check_expression_with_contextual_type(v.initializer, declared_ty)
		} else {
			c.check_expression(v.initializer)
		}
		if declared_ty != mem.nil_type_id {
			init_unw_el := binder.skip_parentheses(c.sf, v.initializer)
			if c.sf.kind(init_unw_el) == .array_literal_expression
				&& !c.suppress_errors && c.can_emit_diag()
				&& c.elaborate_var_array_literal_error(init_unw_el, init_ty, declared_ty) {
				// Element-level diagnostics emitted.
			} else {
				c.check_type_assignable_to(init_ty, declared_ty, v.name)
			}
		} else {
			mut eff := if is_const {
				c.get_regular_type_of_object_literal(c.get_regular_type_of_const_init(init_ty))
			} else {
				c.get_widened_mutable_type(init_ty)
			}
			if is_const && (c.store.flags(eff) & tf_es_symbol) != 0
				&& (c.store.flags(eff) & tf_unique_es_symbol) == 0
				&& !binder.is_binding_pattern(c.sf, v.name) {
				if c.is_symbol_factory_call(v.initializer) {
					vsym := c.get_resolved_symbol(v.name)
					if vsym != nil_global_symbol_id {
						prev_rt := c.symbol_links.get_or_default(u64(vsym), SymbolLinks{}).resolved_type
						if prev_rt != mem.nil_type_id
							&& (c.store.flags(prev_rt) & tf_unique_es_symbol) != 0 {
							eff = prev_rt
						} else {
							eff = c.store.alloc_raw_type(TypeData{
								flags:   tf_unique_es_symbol
								kind:    .unique_es_symbol
								symbol:  vsym
								scalar0: u32(v.name)
							})
						}
					}
				}
			}
			// Evolving empty array `let arr = []` when `!noImplicitAny` or followed by `.push(...)`
			if !is_const && c.sf.kind(binder.skip_parentheses(c.sf, v.initializer)) == .array_literal_expression {
				arr_expr := binder.skip_parentheses(c.sf, v.initializer)
				if c.sf.tree.list_slice(c.sf.tree.elements_of(arr_expr)).len == 0
					&& (!c.no_implicit_any() || c.is_variable_evolved_by_push(decl, v.name)) {
					eff = c.create_array_type(c.store.any_type, false)
				}
			}
			c.set_resolved_type_for_decl_guarded(v.name, eff, c.rules.limit_seq == init_lim0)
		}
		if is_using {
			// Check Symbol.dispose / Symbol.asyncDispose compatibility if lib defines Disposable
			_ = is_using
		}
	} else {
		if is_const && !is_ambient {
			c.error_at_node(v.name, 1155)
		}
		if declared_ty == mem.nil_type_id {
			if is_exported && c.no_implicit_any() && !binder.is_binding_pattern(c.sf, v.name) {
				sym_id := c.get_resolved_symbol(v.name)
				sym_name := c.sf.tree.text_of(v.name)
				if sym_id == nil_global_symbol_id
					|| (c.env.get_symbol_compact(sym_id).flags & binder.sym_variable) != 0 {
					c.error_at_node(v.name, 7005, sym_name, 'any')
				}
			}
			c.set_resolved_type_for_decl(v.name, c.store.any_type)
		}
	}

	// TS2403: subsequent `var` declarations must have the same type
	if !is_const && !is_using && !binder.is_binding_pattern(c.sf, v.name) {
		c.check_subsequent_var_declaration(decl, v.name, declared_ty, prev_sym_ty)
	}

	// isolatedDeclarations: exported const/let/var without type annotation must have trivial literal/expression
	if is_exported && c.isolated_declarations() && v.type_node == mem.nil_node_id && !is_ambient {
		if v.initializer == mem.nil_node_id || !c.is_isolated_decl_trivial_expr(v.initializer) {
			c.error_at_node(v.name, 9010)
		}
	}

	// Destructuring binding pattern checks
	if binder.is_binding_pattern(c.sf, v.name) {
		rhs_ty := if declared_ty != mem.nil_type_id {
			declared_ty
		} else if v.initializer != mem.nil_node_id {
			c.check_destructuring_init_expr(v.name, v.initializer)
		} else {
			c.store.any_type
		}
		c.check_binding_pattern(v.name, rhs_ty)
	}
}

fn (mut c Checker) check_destructuring_init_expr(pattern mem.NodeId, init mem.NodeId) mem.TypeId {
	if c.sf.kind(pattern) != .array_binding_pattern {
		return c.check_expression(init)
	}
	unw := binder.skip_parentheses(c.sf, init)
	if unw == mem.nil_node_id || c.sf.kind(unw) != .array_literal_expression {
		return c.check_expression(init)
	}
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(unw))
	if elems.len == 0 {
		return c.store.create_tuple_type(empty_view[TupleElementInfo](), false, mem.nil_type_id)
	}
	p_elems := c.sf.tree.list_slice(c.sf.tree.elements_of(pattern))
	mut out_elems := []TupleElementInfo{cap: elems.len}
	for i, el in elems {
		if c.sf.kind(el) == .spread_element {
			sp_expr := c.sf.tree.expression_of(el)
			sp := c.check_expression(sp_expr)
			if c.store.kind(sp) == .tuple {
				for se in c.store.tuple_elem_slice(c.store.get(sp).scalar0, c.store.get(sp).scalar1) {
					out_elems << se
				}
			} else if c.is_array_type(sp) {
				out_elems << TupleElementInfo{
					flags:        elem_rest
					element_type: c.get_element_type_of_array_type(sp)
					is_rest:      true
				}
			} else {
				_ = c.check_spread_iterated_type_in_array(sp_expr, sp)
				out_elems << TupleElementInfo{
					flags:        elem_variadic
					element_type: sp
					is_rest:      true
				}
			}
			continue
		}
		mut child_pat := mem.nil_node_id
		if i < p_elems.len && c.sf.kind(p_elems[i]) == .binding_element {
			pe_name := c.sf.tree.name_of(p_elems[i])
			if c.sf.kind(pe_name) == .array_binding_pattern {
				child_pat = pe_name
			}
		}
		et := if child_pat != mem.nil_node_id {
			c.check_destructuring_init_expr(child_pat, el)
		} else {
			c.check_expression(el)
		}
		out_elems << TupleElementInfo{
			flags:        elem_required
			element_type: c.get_widened_type(et)
		}
	}
	res := c.store.create_tuple_type(out_elems, false, mem.nil_type_id)
	unsafe {
		out_elems.free()
	}
	return res
}

fn (c &Checker) is_symbol_factory_call(expr mem.NodeId) bool {
	unwrapped := binder.skip_parentheses(c.sf, expr)
	if c.sf.kind(unwrapped) != .call_expression {
		return false
	}
	callee := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(unwrapped))
	if c.sf.kind(callee) == .identifier {
		return c.sf.tree.identifier_text(callee) == 'Symbol'
	}
	if c.sf.kind(callee) == .property_access_expression {
		recv := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(callee))
		name := c.sf.tree.text_of(c.sf.tree.name_of(callee))
		return c.sf.kind(recv) == .identifier && c.sf.tree.identifier_text(recv) == 'Symbol'
			&& name == 'for'
	}
	return false
}

fn (c &Checker) is_variable_evolved_by_push(decl mem.NodeId, name_node mem.NodeId) bool {
	if c.sf.kind(name_node) != .identifier {
		return false
	}
	vname := c.sf.tree.identifier_text(name_node)
	if vname == '' {
		return false
	}
	mut cur := c.sf.tree.parent(decl)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if k == .block || k == .source_file || ast.is_function_like_kind(k) {
			break
		}
		cur = c.sf.tree.parent(cur)
	}
	if cur == mem.nil_node_id {
		return false
	}
	return c.subtree_has_array_push_on(cur, vname, 0)
}

fn (c &Checker) subtree_has_array_push_on(node mem.NodeId, vname string, depth int) bool {
	if node == mem.nil_node_id || depth > 24 {
		return false
	}
	k := c.sf.kind(node)
	if k == .call_expression {
		callee := c.sf.tree.expression_of(node)
		if c.sf.kind(callee) == .property_access_expression {
			recv := c.sf.tree.expression_of(callee)
			mname := c.sf.tree.name_of(callee)
			if c.sf.kind(recv) == .identifier && c.sf.tree.identifier_text(recv) == vname {
				mt := c.sf.tree.text_of(mname)
				if mt == 'push' || mt == 'unshift' {
					return true
				}
			}
		}
	}
	if k == .block || k == .source_file {
		for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
			if c.subtree_has_array_push_on(st, vname, depth + 1) {
				return true
			}
		}
	} else if k == .expression_statement {
		return c.subtree_has_array_push_on(c.sf.tree.expression_of(node), vname, depth + 1)
	} else if k == .for_in_statement || k == .for_of_statement || k == .for_statement
		|| k == .while_statement || k == .do_statement {
		return c.subtree_has_array_push_on(c.sf.tree.get_node_field_row(node, &ast.slot_statement),
			vname, depth + 1)
	} else if k == .if_statement {
		return c.subtree_has_array_push_on(c.sf.tree.get_node_field_row(node, &ast.slot_then_statement),
			vname, depth + 1)
			|| c.subtree_has_array_push_on(c.sf.tree.get_node_field_row(node, &ast.slot_else_statement),
				vname, depth + 1)
	}
	return false
}

fn (mut c Checker) check_binding_pattern(pattern mem.NodeId, parent_ty mem.TypeId) {
	pk := c.sf.kind(pattern)
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(pattern))
	if pk == .object_binding_pattern {
		for el in elems {
			if c.sf.kind(el) != .binding_element {
				continue
			}
			name := c.sf.tree.name_of(el)
			prop_name_node := c.sf.tree.get_node_field_row(el, &ast.slot_property_name)
			init := c.sf.tree.initializer_of(el)
			is_rest := c.sf.tree.get_node_field_row(el, &ast.slot_dot_dot_dot_token) != mem.nil_node_id

			mut prop_ty := c.store.any_type
			if is_rest {
				prop_ty = parent_ty
			} else {
				key_node := if prop_name_node != mem.nil_node_id { prop_name_node } else { name }
				key_txt := c.get_property_name_text(key_node)
				if key_txt != '' && (c.store.flags(parent_ty) & tf_any) == 0 {
					atom := c.intern_atom(key_txt)
					if prop := c.get_property_of_type(parent_ty, atom) {
						prop_ty = prop.prop_type
						if prop.is_optional() && c.strict_null_checks() {
							prop_ty = c.get_optional_type(prop_ty, true)
						}
					} else if idx_ty := c.get_index_type_of_type_by_kind(parent_ty, .string) {
						prop_ty = idx_ty
					} else {
						mut matched := false
						if is_numeric_index_prop_name(key_txt) {
							if nidx := c.get_index_type_of_type_by_kind(parent_ty, .number) {
								prop_ty = nidx
								matched = true
							}
						}
						if !matched {
							if (c.store.flags(parent_ty) & tf_union) != 0 {
								// Destructuring optional/partial property with default or across union branches
								members := c.get_union_members(parent_ty)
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
									prop_ty = c.get_union_type(u_parts)
								} else if init == mem.nil_node_id && c.can_emit_diag() {
									c.error_at_node(key_node, 2339, key_txt,
										c.type_to_string(parent_ty))
								}
								unsafe {
									u_parts.free()
								}
							} else if c.can_emit_diag() {
								c.error_at_node(key_node, 2339, key_txt,
									c.type_to_string(parent_ty))
							}
						}
					}
				} else if key_txt == '' && prop_name_node != mem.nil_node_id
					&& c.sf.kind(prop_name_node) == .computed_property_name {
					key_expr := c.sf.tree.expression_of(prop_name_node)
					if key_expr != mem.nil_node_id {
						prev_diags := c.file_diagnostics.len
						key_ty := c.check_expression(key_expr)
						has_new_key_err := c.file_diagnostics.len > prev_diags
						unw_k := binder.skip_parentheses(c.sf, key_expr)
						if key_ty == c.store.error_type
							|| (key_ty == c.store.any_type && has_new_key_err
								&& unw_k != mem.nil_node_id
								&& c.sf.kind(unw_k) == .call_expression) {
							if c.can_emit_diag() {
								c.error_at_node(key_expr, 2538, c.type_to_string(key_ty))
							}
						} else if (c.store.flags(parent_ty) & tf_any) == 0 {
							idx_ty := c.resolve_concrete_indexed_access(parent_ty, key_ty,
								acc_expression_position)
							if idx_ty == c.store.any_type
								&& !c.can_index_single_type_with(parent_ty, key_ty, 0) {
								if c.can_emit_diag() {
									c.error_at_node(key_expr, 2537, c.type_to_string(parent_ty),
										c.type_to_string(key_ty))
								}
							} else {
								prop_ty = idx_ty
							}
						}
					}
				}
			}
			if init != mem.nil_node_id {
				init_ty := c.check_expression_with_contextual_type(init, prop_ty)
				if (c.store.flags(prop_ty) & (tf_any | tf_unknown)) == 0
					&& prop_ty != c.store.undefined_type {
					c.check_type_assignable_to(init_ty, prop_ty, el)
				}
				prop_ty = c.get_union_type_2(c.get_non_nullable_type(prop_ty), init_ty)
			}
			if binder.is_binding_pattern(c.sf, name) {
				c.check_binding_pattern(name, prop_ty)
			} else {
				c.set_resolved_type_for_decl(name, prop_ty)
			}
		}
	} else if pk == .array_binding_pattern {
		unw_parent := c.unwrap_noinfer_type(parent_ty)
		pd := c.store.get(unw_parent)
		mut tuple_len := -1
		if pd.kind == .tuple {
			t_elems := c.store.tuple_elem_slice(pd.scalar0, pd.scalar1)
			mut has_rest := false
			for te in t_elems {
				if te.is_rest || te.flags == elem_variadic {
					has_rest = true
					break
				}
			}
			if !has_rest {
				tuple_len = t_elems.len
			}
		} else if c.is_non_iterable_for_binding_pattern(unw_parent) {
			if c.can_emit_diag() {
				c.error_at_node(pattern, 2488, c.type_to_string(parent_ty))
			}
		}
		for i, el in elems {
			if c.sf.kind(el) == .omitted_expression {
				continue
			}
			if c.sf.kind(el) != .binding_element {
				continue
			}
			name := c.sf.tree.name_of(el)
			init := c.sf.tree.initializer_of(el)
			is_rest := c.sf.tree.get_node_field_row(el, &ast.slot_dot_dot_dot_token) != mem.nil_node_id
			mut elem_ty := c.store.any_type
			if (c.store.flags(parent_ty) & tf_any) == 0 {
				if is_rest {
					elem_ty = c.create_array_type(c.get_contextual_element_type(parent_ty, i), false)
				} else if tuple_len >= 0 && i >= tuple_len {
					if init == mem.nil_node_id && c.can_emit_diag() {
						c.error_at_node(el, 2493, c.type_to_string(parent_ty), tuple_len.str(),
							i.str())
					}
					if c.strict_null_checks() {
						elem_ty = c.store.undefined_type
					}
				} else {
					et := c.get_contextual_element_type(parent_ty, i)
					if et != mem.nil_type_id {
						elem_ty = et
					}
				}
			}
			if init != mem.nil_node_id {
				init_ty := c.check_expression_with_contextual_type(init, elem_ty)
				if !binder.is_binding_pattern(c.sf, name)
					&& (c.store.flags(elem_ty) & (tf_any | tf_unknown)) == 0
					&& elem_ty != c.store.undefined_type {
					c.check_type_assignable_to(init_ty, elem_ty, el)
				}
				elem_ty = c.get_union_type_2(c.get_non_nullable_type(elem_ty), init_ty)
			}
			if binder.is_binding_pattern(c.sf, name) {
				c.check_binding_pattern(name, elem_ty)
			} else {
				c.set_resolved_type_for_decl(name, elem_ty)
			}
		}
	}
}

@[noinline]
fn (mut c Checker) check_function_declaration(node mem.NodeId) {
	fd := c.sf.tree.as_function_decl(node)
	is_ambient := c.sf.is_declaration_file || binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient)
	is_exported := binder.has_syntactic_modifier(c.sf, node, ast.mf_export)

	// Check type parameter defaults & constraints
	c.check_type_parameters(fd.type_parameters)
	c.check_parameters(fd.parameters)
	if fd.return_type != mem.nil_node_id {
		c.check_type_node_grammar_and_params(fd.return_type)
	}

	// isolatedDeclarations: exported function needs explicit return type
	if is_exported && c.isolated_declarations() && fd.return_type == mem.nil_node_id && fd.body != mem.nil_node_id && !is_ambient {
		c.error_at_node(if fd.name != mem.nil_node_id { fd.name } else { node }, 9007)
	}

	// Check overload compatibility / duplicate implementations / missing implementation
	c.check_function_overloads_and_dups(node, is_ambient)
	if binder.is_async_function(c.sf, node) && fd.return_type != mem.nil_node_id && !is_ambient
		&& c.sf.tree.get_node_field_row(node, &ast.slot_asterisk_token) == mem.nil_node_id {
		c.check_async_function_return_type(fd.return_type)
	}
	if fd.body == mem.nil_node_id && fd.return_type == mem.nil_node_id
		&& c.no_implicit_any() && !c.sf.is_declaration_file
		&& c.get_jsdoc_return_type_node(node) == mem.nil_node_id {
		fn_name := if fd.name != mem.nil_node_id { c.sf.tree.identifier_text(fd.name) } else { '' }
		if fn_name != '' {
			c.error_at_node(fd.name, 7010, fn_name, 'any')
		}
	}

	if fd.body != mem.nil_node_id {
		if c.deferred_check_active && c.flow_depth == 0
			&& !c.suppress_errors && c.file_idx == c.checking_file_idx
			&& c.active_collect_fn != node && c.part_end_pos < 0
			&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
			&& c.resolving_type_nodes.count() == 0 && c.in_progress_props.len == 0
			&& (c.sf.end(fd.body) - c.sf.pos(fd.body)) >= if fd.return_type != mem.nil_node_id {
				512
			} else {
				1024
			} {
			c.deferred_check_items << DeferredCheckItem{
				node:     node
				body:     fd.body
				ret_node: fd.return_type
				kind:     0
			}
			return
		}
		c.check_function_body(node, fd.body, fd.return_type)
	}
}

fn (mut c Checker) erase_sig_type_params_for_overload(sig_id mem.SignatureId) mem.SignatureId {
	s := c.store.get_sig(sig_id)
	if s.type_params_len == 0 {
		return sig_id
	}
	tps := c.store.type_list_slice(s.type_params_start, s.type_params_len)
	if tps.len <= 8 {
		mut s_any := [8]mem.TypeId{}
		mut s_erased := [8]mem.TypeId{}
		for i in 0 .. tps.len {
			s_any[i] = c.store.any_type
		}
		any_mapper := c.store.create_type_mapper(tps, ptr_view(unsafe { &s_any[0] }, tps.len))
		for i, tp in tps {
			con := c.get_constraint_of_type_parameter(tp)
			s_erased[i] = if con != mem.nil_type_id && con != tp {
				c.instantiate_type(con, any_mapper)
			} else {
				c.store.any_type
			}
		}
		mapper := c.store.create_type_mapper(tps, ptr_view(unsafe { &s_erased[0] }, tps.len))
		return c.instantiate_signature(sig_id, mapper)
	}
	mut any_vals := []mem.TypeId{len: tps.len, init: c.store.any_type}
	any_mapper := c.store.create_type_mapper(tps, any_vals)
	mut erased_vals := []mem.TypeId{cap: tps.len}
	for tp in tps {
		con := c.get_constraint_of_type_parameter(tp)
		if con != mem.nil_type_id && con != tp {
			erased_vals << c.instantiate_type(con, any_mapper)
		} else {
			erased_vals << c.store.any_type
		}
	}
	mapper := c.store.create_type_mapper(tps, erased_vals)
	unsafe {
		any_vals.free()
		erased_vals.free()
	}
	return c.instantiate_signature(sig_id, mapper)
}

fn (mut c Checker) is_overload_compatible_with_impl(ov_id mem.SignatureId, impl_id mem.SignatureId) bool {
	eff_ov_id := c.materialize_signature(c.erase_sig_type_params_for_overload(ov_id))
	eff_im_id := c.materialize_signature(c.erase_sig_type_params_for_overload(impl_id))
	ov := c.store.get_sig(eff_ov_id)
	im := c.store.get_sig(eff_im_id)
	ov_params := c.store.sig_param_slice(ov.params_start, ov.params_len)
	im_params := c.store.sig_param_slice(im.params_start, im.params_len)
	im_has_rest := im_params.len > 0 && im_params[im_params.len - 1].is_rest
	if int(im.min_arg_count) > ov_params.len && !im_has_rest {
		return false
	}
	mut im_rest_elem := mem.nil_type_id
	if im_has_rest {
		im_rest_elem = c.get_index_type_of_type_by_kind(im_params[im_params.len - 1].param_type,
			.number) or { c.store.any_type }
	}
	for i, op in ov_params {
		mut op_ty := op.param_type
		if op.is_rest {
			op_ty = c.get_index_type_of_type_by_kind(op_ty, .number) or { c.store.any_type }
		}
		mut ip_ty := mem.nil_type_id
		if i < im_params.len {
			ip := im_params[i]
			ip_ty = if ip.is_rest { im_rest_elem } else { ip.param_type }
		} else if im_has_rest {
			ip_ty = im_rest_elem
		}
		if ip_ty != mem.nil_type_id && !c.is_type_assignable_to(op_ty, ip_ty)
			&& !c.is_type_assignable_to(ip_ty, op_ty) {
			return false
		}
	}
	if ov.resolved_ret_type != mem.nil_type_id && im.resolved_ret_type != mem.nil_type_id {
		if (c.store.flags(ov.resolved_ret_type) & tf_void) != 0 {
			return true
		}
		return c.is_type_assignable_to(ov.resolved_ret_type, im.resolved_ret_type)
			|| c.is_type_assignable_to(im.resolved_ret_type, ov.resolved_ret_type)
	}
	return true
}

fn (mut c Checker) check_function_body(fn_node mem.NodeId, body mem.NodeId, return_type_node mem.NodeId) {
	prev_in_ret_expr := c.in_return_expr
	c.in_return_expr = false
	defer {
		c.in_return_expr = prev_in_ret_expr
	}
	mut eff_ret_node_in := return_type_node
	if eff_ret_node_in == mem.nil_node_id && _unlikely_(c.sf.is_js()) {
		eff_ret_node_in = c.get_jsdoc_return_type_node(fn_node)
	}
	if eff_ret_node_in != mem.nil_node_id && return_type_node != mem.nil_node_id
		&& c.sf.kind(fn_node) in [.arrow_function, .function_expression] {
		c.check_type_node_grammar_and_params(return_type_node)
	}
	is_async := binder.is_async_function(c.sf, fn_node)
	is_gen := c.sf.tree.get_node_field_row(fn_node, &ast.slot_asterisk_token) != mem.nil_node_id
	if c.sf.kind(body) == .block {
		stmts := c.sf.tree.list_slice(c.sf.tree.statements_of(body))
		if _unlikely_(!isnil(c.part_tracker) && c.worker_id >= 0
			&& !c.is_part_worker && !c.suppress_errors && !c.sf.is_declaration_file
			&& c.flow_depth == 0 && c.active_collect_fn == mem.nil_node_id
			&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
			&& c.resolving_type_nodes.count() == 0 && c.in_progress_props.len == 0
			&& c.active_call_exprs.count() == 0 && c.active_fn_expr_nodes.len == 0) {
			mt_ptr := unsafe { c.part_tracker }
			fast_w := mt_ptr.total_workers >= 6
			tail_mode := mt_ptr.is_tail_or_parked()
			min_stmts := if tail_mode {
				6
			} else if fast_w {
				8
			} else {
				12
			}
			min_span := if tail_mode {
				8192
			} else if fast_w {
				8192
			} else {
				16384
			}
			if stmts.len >= min_stmts && (c.sf.end(body) - c.sf.pos(body)) >= min_span {
				if c.check_block_statements_parallel(body, fn_node, stmts) {
					return
				}
			}
		}
		for st in stmts {
			c.check_source_element(st)
		}
	} else {
		// Concise arrow function expression body
		mut ctx_ret := mem.nil_type_id
		if eff_ret_node_in != mem.nil_node_id {
			ctx_ret = c.get_type_from_type_node(eff_ret_node_in)
			if is_gen {
				ctx_ret = c.unwrap_generator_return_type(ctx_ret, is_async)
			} else if is_async {
				ctx_ret = c.unwrap_awaited_type(ctx_ret)
			}
		} else {
			fn_ctx := c.get_contextual_type_for_node(fn_node)
			if fn_ctx != mem.nil_type_id {
				ctx_ret = c.get_contextual_sig_ret_for_fn(fn_ctx, fn_node)
				if ctx_ret != mem.nil_type_id {
					if is_gen {
						ctx_ret = c.unwrap_generator_return_type(ctx_ret, is_async)
					} else if is_async {
						ctx_ret = c.unwrap_awaited_type(ctx_ret)
					}
				}
			}
		}
		c.in_return_expr = true
		mut expr_ty := if ctx_ret != mem.nil_type_id {
			c.check_expression_with_contextual_type(body, ctx_ret)
		} else {
			c.check_expression(body)
		}
		c.in_return_expr = false
		if is_async {
			expr_ty = c.unwrap_awaited_type(expr_ty)
		}
		if ctx_ret != mem.nil_type_id && (c.store.flags(ctx_ret) & tf_void) == 0 {
			c.check_type_assignable_to(expr_ty, ctx_ret, body)
		}
		return
	}

	// Missing return / noImplicitReturns check
	end_flow := c.bf.end_flow_of(fn_node)
	is_ambient := c.sf.is_declaration_file || binder.has_syntactic_modifier(c.sf, fn_node, ast.mf_ambient)
	fn_k := c.sf.kind(fn_node)
	if !is_ambient && fn_k != .constructor && end_flow != mem.nil_flow_id
		&& c.is_flow_reachable(end_flow) {
		if eff_ret_node_in != mem.nil_node_id {
			is_asserts_pred := c.sf.kind(eff_ret_node_in) == .type_predicate
				&& c.sf.tree.get_node_field_row(eff_ret_node_in, &ast.slot_asserts_modifier) != mem.nil_node_id
			if !is_asserts_pred {
				mut eff_ret_node := eff_ret_node_in
				for eff_ret_node != mem.nil_node_id
					&& c.sf.kind(eff_ret_node) == .jsdoc_non_nullable_type {
					eff_ret_node = c.sf.tree.type_of(eff_ret_node)
				}
				ret_ty := c.get_type_from_type_node(if eff_ret_node != mem.nil_node_id {
					eff_ret_node
				} else {
					eff_ret_node_in
				})
				eff_ret := if is_gen {
					c.unwrap_generator_return_type(ret_ty, is_async)
				} else if is_async {
					c.unwrap_awaited_or_thenable_void(ret_ty)
				} else {
					ret_ty
				}
				err_ret_node := if return_type_node != mem.nil_node_id {
					return_type_node
				} else {
					if c.sf.tree.name_of(fn_node) != mem.nil_node_id {
						c.sf.tree.name_of(fn_node)
					} else {
						fn_node
					}
				}
				if (c.store.flags(eff_ret) & tf_never) != 0 {
					c.error_at_node(err_ret_node, 2534)
				} else if !c.type_includes_undefined_or_void(eff_ret) {
					if (c.bf.node_flags_of(fn_node) & ast.nf_has_explicit_return) == 0 {
						c.error_at_node(err_ret_node, 2355)
					} else if c.strict_null_checks() {
						c.error_at_node(err_ret_node, 2366)
					}
				}
			}
		} else if c.no_implicit_returns() && c.has_return_with_expression(body) {
			mut allow_implicit_ret := false
			if fn_k == .arrow_function || fn_k == .function_expression {
				fn_ctx := c.get_contextual_type_for_node(fn_node)
				if fn_ctx != mem.nil_type_id {
					mut ctx_ret := c.get_contextual_sig_ret_for_fn(fn_ctx, fn_node)
					if ctx_ret != mem.nil_type_id {
						if is_gen {
							ctx_ret = c.unwrap_generator_return_type(ctx_ret, is_async)
						} else if is_async {
							ctx_ret = c.unwrap_awaited_type(ctx_ret)
						}
						if c.type_includes_undefined_or_void(ctx_ret) {
							allow_implicit_ret = true
						}
					}
				}
			}
			if !allow_implicit_ret {
				err_target := if c.sf.tree.name_of(fn_node) != mem.nil_node_id {
					c.sf.tree.name_of(fn_node)
				} else {
					fn_node
				}
				c.error_at_node(err_target, 7030)
			}
		}
	}
}

fn (c &Checker) type_includes_undefined(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return true
	}
	f := c.store.flags(ty)
	if (f & (tf_undefined | tf_any | tf_unknown)) != 0 {
		return true
	}
	if (f & tf_union) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if (c.store.flags(m) & (tf_undefined | tf_any | tf_unknown)) != 0 {
				return true
			}
		}
	}
	return false
}

fn (c &Checker) type_includes_undefined_or_void(ty mem.TypeId) bool {
	if ty == mem.nil_type_id {
		return true
	}
	f := c.store.flags(ty)
	if (f & (tf_void | tf_undefined | tf_any | tf_unknown)) != 0 {
		return true
	}
	if (f & tf_union) != 0 {
		for m in c.get_union_members(ty) {
			if (c.store.flags(m) & (tf_void | tf_undefined | tf_any | tf_unknown)) != 0 {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) merge_binding_pattern_defaults_into_type(pattern mem.NodeId, base_ty mem.TypeId) mem.TypeId {
	if c.sf.kind(pattern) != .object_binding_pattern || base_ty == mem.nil_type_id
		|| (c.store.flags(base_ty) & tf_object) == 0 {
		return base_ty
	}
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(pattern))
	if elems.len == 0 {
		return base_ty
	}
	rm := c.resolve_structured_type_members(base_ty)
	mut merged := []PropertyInfo{cap: int(rm.props_len) + elems.len}
	for i in 0 .. rm.props_len {
		merged << c.store.prop_at(rm.props_start + i)
	}
	mut added := false
	for el in elems {
		if c.sf.kind(el) != .binding_element {
			continue
		}
		if c.sf.tree.get_node_field_row(el, &ast.slot_dot_dot_dot_token) != mem.nil_node_id {
			continue
		}
		name := c.sf.tree.name_of(el)
		prop_name_node := c.sf.tree.get_node_field_row(el, &ast.slot_property_name)
		init := c.sf.tree.initializer_of(el)
		key_node := if prop_name_node != mem.nil_node_id { prop_name_node } else { name }
		key_txt := c.get_property_name_text(key_node)
		if key_txt == '' {
			continue
		}
		atom := c.intern_atom(key_txt)
		mut exists := false
		for p in merged {
			if p.name_atom == atom {
				exists = true
				break
			}
		}
		if exists {
			continue
		}
		mut def_ty := mem.nil_type_id
		if init != mem.nil_node_id {
			def_ty = c.get_widened_mutable_type(c.check_expression(init))
			if binder.is_binding_pattern(c.sf, name) {
				def_ty = c.merge_binding_pattern_defaults_into_type(name, def_ty)
			}
		} else if binder.is_binding_pattern(c.sf, name) {
			empty_o := c.create_anonymous_object_type(empty_view[PropertyInfo](),
				empty_view[mem.SignatureId](), empty_view[mem.SignatureId](),
				empty_view[IndexInfo](), of_anonymous)
			sub_ty := c.merge_binding_pattern_defaults_into_type(name, empty_o)
			if sub_ty != empty_o {
				def_ty = sub_ty
			}
		}
		if def_ty != mem.nil_type_id {
			merged << make_simple_prop(atom, nil_global_symbol_id, def_ty, prop_flag_optional,
				c.sf.file_id, el)
			added = true
		}
	}
	if !added {
		unsafe {
			merged.free()
		}
		return base_ty
	}
	res := c.create_anonymous_object_type(merged, c.store.sig_list_slice(rm.call_sigs_start,
		rm.call_sigs_len), c.store.sig_list_slice(rm.ctor_sigs_start, rm.ctor_sigs_len),
		c.store.index_slice(rm.indices_start, rm.indices_len), of_anonymous)
	unsafe {
		merged.free()
	}
	return res
}

fn (mut c Checker) check_parameters(params_list mem.NodeListId) {
	params := c.sf.tree.list_slice(params_list)
	for p in params {
		if c.sf.kind(p) != .parameter {
			continue
		}
		p_parent := c.sf.tree.parent(p)
		p_grandparent := if p_parent != mem.nil_node_id {
			c.sf.tree.parent(p_parent)
		} else {
			mem.nil_node_id
		}
		c.check_grammar_decorators(p, p_parent, p_grandparent)
		pv := c.sf.tree.as_parameter_decl(p)
		mut eff_type_node := pv.type_node
		mut jsdoc_is_opt := false
		if eff_type_node == mem.nil_node_id && _unlikely_(c.sf.is_js()) {
			eff_type_node, jsdoc_is_opt = c.get_jsdoc_param_type_info(p_parent, p)
		}
		if eff_type_node != mem.nil_node_id {
			if pv.type_node != mem.nil_node_id {
				c.check_type_node_grammar_and_params(eff_type_node)
			}
			mut p_ty := c.get_type_from_type_node(eff_type_node)
			if (pv.question_token != mem.nil_node_id || jsdoc_is_opt) && c.strict_null_checks() {
				p_ty = c.get_optional_type(p_ty, true)
			}
			if pv.type_node == mem.nil_node_id && !binder.is_binding_pattern(c.sf, pv.name) {
				c.set_resolved_type_for_decl(pv.name, p_ty)
			}
			if pv.initializer != mem.nil_node_id {
				if c.sf.kind(pv.name) == .identifier {
					c.check_param_initializer_self_ref(pv.name, pv.initializer, false)
				}
				init_ty := c.check_expression_with_contextual_type(pv.initializer, p_ty)
				c.check_type_assignable_to(init_ty, p_ty, pv.name)
			}
			if binder.is_binding_pattern(c.sf, pv.name) {
				c.check_binding_pattern(pv.name, p_ty)
			}
		} else {
			if pv.initializer != mem.nil_node_id {
				if c.sf.kind(pv.name) == .identifier {
					c.check_param_initializer_self_ref(pv.name, pv.initializer,
						pv.type_node == mem.nil_node_id)
				}
				mut ctx_p_ty := mem.nil_type_id
				if !binder.is_binding_pattern(c.sf, pv.name) {
					psym := c.get_resolved_symbol(pv.name)
					if psym != nil_global_symbol_id {
						ctx_p_ty = c.symbol_links.get_or_default(u64(psym), SymbolLinks{}).resolved_type
					}
				}
				mut init_ty := if ctx_p_ty != mem.nil_type_id {
					c.check_expression_with_contextual_type(pv.initializer, ctx_p_ty)
				} else {
					c.check_expression(pv.initializer)
				}
				if ctx_p_ty != mem.nil_type_id {
					c.check_type_assignable_to(init_ty, ctx_p_ty, pv.name)
				} else if binder.is_binding_pattern(c.sf, pv.name) {
					init_ty = c.merge_binding_pattern_defaults_into_type(pv.name, init_ty)
					c.check_binding_pattern(pv.name, init_ty)
				}
			} else if c.no_implicit_any() && !c.has_contextual_parameter_type(p)
				&& !c.is_private_within_ambient(p_parent) {
				if c.sf.kind(pv.name) == .identifier {
					name_txt := c.sf.tree.identifier_text(pv.name)
					if name_txt != '' {
						if pv.dot_dot_dot_token != mem.nil_node_id {
							c.error_at_node(p, 7019, name_txt)
						} else {
							c.error_at_node(p, 7006, name_txt, 'any')
						}
					}
				} else {
					c.report_implicit_any_binding_pattern(pv.name)
				}
			}
		}
		if binder.has_syntactic_modifier(c.sf, p, ast.mf_parameter_property_modifier) {
			// erasableSyntaxOnly: parameter properties (`constructor(public x: number)`) are non-erasable
			if c.erasable_syntax_only() {
				c.error_at_node(p, 1294)
			}
			// TS2369: parameter property is only allowed in a constructor implementation
			if p_parent == mem.nil_node_id || c.sf.kind(p_parent) != .constructor
				|| c.sf.tree.body_of(p_parent) == mem.nil_node_id {
				c.error_at_node(p, 2369)
			}
		}
	}
}

fn (mut c Checker) cond_branch_has_callable_contextual_type(d &TypeData, is_true bool, depth int) bool {
	tmpl, tm := c.store.cond_branch_uninst_template(d, is_true)
	if tmpl == mem.nil_type_id {
		// Unresolved rooted lazy conditional: stay conservative to avoid false TS7006.
		return d.scalar0 != 0 && d.scalar1 != 0
	}
	if tm == nil_mapper_id {
		return c.has_callable_contextual_type(tmpl, depth)
	}
	if c.store.kind(tmpl) == .type_parameter && c.mapper_is_pure_structural(tm, 0) {
		return c.has_callable_contextual_type(c.store.map_type_param(tm, tmpl), depth)
	}
	if c.has_callable_contextual_type(tmpl, depth) {
		return true
	}
	if !c.type_contains_type_parameter(tmpl) {
		return false
	}
	mut tbuf := [16]mem.TypeId{}
	n := c.extract_mapper_targets(tm, unsafe { &tbuf[0] }, 0, 0)
	if n < 0 {
		return true
	}
	for i in 0 .. n {
		if c.has_callable_contextual_type(tbuf[i], depth) {
			return true
		}
	}
	return false
}

fn (mut c Checker) has_callable_contextual_type(ty mem.TypeId, depth int) bool {
	if ty == mem.nil_type_id || depth >= 8 {
		return false
	}
	nn := c.get_non_nullable_type(ty)
	d := c.store.get(nn)
	if (d.flags & (tf_any | tf_unknown)) != 0 {
		return false
	}
	if (d.flags & tf_union) != 0 {
		for ui in 0 .. d.scalar1 {
			if c.has_callable_contextual_type(c.store.type_list_at(d.scalar0 + ui), depth + 1) {
				return true
			}
		}
		return false
	}
	if (d.flags & tf_intersection) != 0 {
		for ii in 0 .. d.scalar1 {
			if c.has_callable_contextual_type(c.store.type_list_at(d.scalar0 + ii), depth + 1) {
				return true
			}
		}
		return false
	}
	if d.kind == .conditional {
		return c.cond_branch_has_callable_contextual_type(d, true, depth + 1)
			|| c.cond_branch_has_callable_contextual_type(d, false, depth + 1)
	}
	if (d.flags & (tf_type_parameter | tf_indexed_access | tf_substitution)) != 0 {
		con := c.get_base_constraint_of_type(nn)
		if con != mem.nil_type_id && con != nn {
			return c.has_callable_contextual_type(con, depth + 1)
		}
		return true
	}
	sigs := c.get_call_signatures_of_type(nn)
	has_sig := sigs.len > 0
	unsafe {
		sigs.free()
	}
	return has_sig
}

fn (mut c Checker) has_contextual_parameter_type(param mem.NodeId) bool {
	parent := c.sf.tree.parent(param)
	if parent == mem.nil_node_id {
		return false
	}
	pk := c.sf.kind(parent)
	if pk == .arrow_function || pk == .function_expression {
		ctx_ty := c.get_contextual_type_for_node(parent)
		if ctx_ty == mem.nil_type_id {
			return false
		}
		// Only enforce callable contextual type on direct assignment/declaration sites until
		// call-argument (strictBindCallApply/overloads) and mapped-property contextual types
		// stop passing placeholder `any`/overload-1 types from checker_expr.v/inference.v.
		gp := c.sf.tree.parent(parent)
		if gp != mem.nil_node_id
			&& c.sf.kind(gp) in [.binary_expression, .variable_declaration, .property_declaration] {
			return c.has_callable_contextual_type(ctx_ty, 0)
		}
		return true
	}
	if pk == .method_declaration {
		return c.contextual_type_stack.contains(u64(parent))
	}
	if pk == .set_accessor {
		return true
	}
	return false
}

fn (mut c Checker) check_type_parameters(tp_list mem.NodeListId) {
	tps := c.sf.tree.list_slice(tp_list)
	for tp in tps {
		con := c.sf.tree.get_node_field_row(tp, &ast.slot_constraint)
		def := c.sf.tree.get_node_field_row(tp, &ast.slot_default_type)
		mut con_ty := mem.nil_type_id
		if con != mem.nil_node_id {
			c.check_type_node_grammar_and_params(con)
			con_ty = c.get_type_from_type_node(con)
		}
		if def != mem.nil_node_id {
			c.check_type_node_grammar_and_params(def)
			def_ty := c.get_type_from_type_node(def)
			if con_ty != mem.nil_type_id {
				c.check_type_assignable_to_with_code(def_ty, con_ty, def, 2344)
			}
		}
	}
}

fn (c &Checker) class_tdz_exec_container(node mem.NodeId) mem.NodeId {
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		k := c.sf.kind(cur)
		if ast.is_function_like_kind(k) || k == .class_static_block_declaration
			|| k == .class_declaration || k == .source_file {
			return cur
		}
		cur = c.sf.tree.parent(cur)
	}
	return mem.nil_node_id
}

fn (c &Checker) same_class_tdz_scope(use_class mem.NodeId, decl_class mem.NodeId) bool {
	uc := c.class_tdz_exec_container(use_class)
	return uc != mem.nil_node_id && uc == c.class_tdz_exec_container(decl_class)
}

fn is_strict_prop_init_name(k ast.SyntaxKind) bool {
	return k in [.identifier, .private_identifier, .computed_property_name]
}

fn (mut c Checker) has_super_call_in_body(node mem.NodeId) bool {
	if node == mem.nil_node_id {
		return false
	}
	k := c.sf.kind(node)
	if k == .call_expression {
		callee := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(node))
		if callee != mem.nil_node_id && c.sf.kind(callee) == .super_keyword {
			return true
		}
	}
	if ast.is_function_like_kind(k) || k == .class_declaration || k == .class_expression {
		return false
	}
	children := ast.collect_children(c.sf.tree, node)
	mut found := false
	for child in children {
		if c.has_super_call_in_body(child) {
			found = true
			break
		}
	}
	unsafe {
		children.free()
	}
	return found
}

fn (mut c Checker) check_param_initializer_self_ref(name_node mem.NodeId, init mem.NodeId, report_implicit_any bool) {
	name_txt := c.sf.tree.identifier_text(name_node)
	if name_txt == '' || !c.can_emit_diag() {
		return
	}
	_ = c.walk_param_init_self_ref(name_node, name_txt, init, report_implicit_any, false)
}

fn (mut c Checker) walk_param_init_self_ref(name_node mem.NodeId, name_txt string, node mem.NodeId, report_implicit_any bool, emitted_7022_in bool) bool {
	if node == mem.nil_node_id {
		return emitted_7022_in
	}
	k := c.sf.kind(node)
	if ast.is_function_like_kind(k) || k == .class_declaration || k == .class_expression
		|| ast.is_type_node_kind(k) {
		return emitted_7022_in
	}
	mut emitted_7022 := emitted_7022_in
	if k == .identifier {
		if c.sf.tree.identifier_text(node) == name_txt {
			if report_implicit_any && !emitted_7022 && c.no_implicit_any() {
				c.error_at_node(name_node, 7022, name_txt)
				emitted_7022 = true
			}
			c.error_at_node(node, 2372, name_txt)
		}
		return emitted_7022
	}
	if k == .property_access_expression {
		return c.walk_param_init_self_ref(name_node, name_txt, c.sf.tree.expression_of(node),
			report_implicit_any, emitted_7022)
	}
	if k == .property_assignment {
		pname := c.sf.tree.name_of(node)
		if pname != mem.nil_node_id && c.sf.kind(pname) == .computed_property_name {
			emitted_7022 = c.walk_param_init_self_ref(name_node, name_txt,
				c.sf.tree.expression_of(pname), report_implicit_any, emitted_7022)
		}
		return c.walk_param_init_self_ref(name_node, name_txt, c.sf.tree.initializer_of(node),
			report_implicit_any, emitted_7022)
	}
	if k == .type_query || k == .type_reference {
		return emitted_7022
	}
	if k in [.as_expression, .satisfies_expression, .type_assertion_expression] {
		return c.walk_param_init_self_ref(name_node, name_txt, c.sf.tree.expression_of(node),
			report_implicit_any, emitted_7022)
	}
	children := ast.collect_children(c.sf.tree, node)
	for child in children {
		emitted_7022 = c.walk_param_init_self_ref(name_node, name_txt, child,
			report_implicit_any, emitted_7022)
	}
	unsafe {
		children.free()
	}
	return emitted_7022
}

fn (mut c Checker) check_subsequent_var_declaration(decl mem.NodeId, name_node mem.NodeId, declared_ty mem.TypeId, prev_sym_ty mem.TypeId) {
	if c.sf.is_declaration_file {
		return
	}
	vparent := c.sf.tree.parent(decl)
	if vparent == mem.nil_node_id || c.sf.kind(vparent) != .variable_declaration_list {
		return
	}
	if (c.sf.tree.flags(vparent) & (ast.nf_let | ast.nf_const | ast.nf_using)) != 0 {
		return
	}
	sym_id := c.get_resolved_symbol(name_node)
	if sym_id == nil_global_symbol_id {
		return
	}
	sym := c.env.get_symbol_compact(sym_id)
	if sym.decl_len <= 1 || (sym.flags & binder.sym_function_scoped_variable) == 0 {
		return
	}
	if sym.value_decl == mem.nil_node_id || (sym.value_file == c.sf.file_id
		&& sym.value_decl == decl) {
		return
	}
	if sym.value_file != c.sf.file_id {
		return
	}
	if c.sf.kind(sym.value_decl) != .variable_declaration {
		return
	}
	fv := c.sf.tree.as_variable_decl(sym.value_decl)
	mut first_ty := if fv.type_node != mem.nil_node_id {
		c.get_type_from_type_node(fv.type_node)
	} else {
		prev_sym_ty
	}
	if first_ty == mem.nil_type_id {
		return
	}
	mut curr_ty := declared_ty
	if curr_ty == mem.nil_type_id {
		curr_ty = c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{}).resolved_type
	}
	if curr_ty == mem.nil_type_id || first_ty == c.store.error_type
		|| curr_ty == c.store.error_type {
		return
	}
	if !c.is_type_identical_to(first_ty, curr_ty) {
		vname := c.sf.tree.text_of(name_node)
		c.error_at_node(name_node, 2403, vname, c.type_to_string(first_ty),
			c.type_to_string(curr_ty))
	}
}

@[noinline]
fn (mut c Checker) elaborate_var_array_literal_error(arr_node mem.NodeId, init_ty mem.TypeId, target_ty mem.TypeId) bool {
	if arr_node == mem.nil_node_id || init_ty == mem.nil_type_id || target_ty == mem.nil_type_id
		|| init_ty == target_ty || init_ty == c.store.error_type
		|| target_ty == c.store.error_type {
		return false
	}
	td := c.store.get(target_ty)
	if (td.flags & (tf_primitive | tf_never | tf_any | tf_unknown | tf_conditional | tf_type_parameter | tf_union)) != 0 {
		return false
	}
	if (td.flags & tf_intersection) != 0 {
		for i in 0 .. td.scalar1 {
			if (c.store.flags(c.store.type_list_at(td.scalar0 + i)) & tf_conditional) != 0 {
				return false
			}
		}
	}
	if c.is_type_assignable_to(init_ty, target_ty) {
		return false
	}
	is_tup_tgt := td.kind == .tuple
	is_arr_tgt := !is_tup_tgt && c.is_array_type(target_ty)
	if !is_tup_tgt && !is_arr_tgt {
		return false
	}
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(arr_node))
	if elems.len == 0 {
		return false
	}
	for el in elems {
		if c.sf.kind(el) == .spread_element {
			return false
		}
	}
	init_d := c.store.get(init_ty)
	init_is_tup := init_d.kind == .tuple
	mut elaborated := false
	if is_tup_tgt {
		t_elems := c.store.tuple_elem_slice(td.scalar0, td.scalar1)
		for i, el in elems {
			if c.sf.kind(el) == .omitted_expression || i >= t_elems.len {
				continue
			}
			tgt_e := t_elems[i].element_type
			mut src_e := if init_is_tup && i < int(init_d.scalar1) {
				c.store.tuple_elem_at(init_d.scalar0 + u32(i)).element_type
			} else {
				prev_sup := c.suppress_errors
				prev_hit := c.suppressed_diag_hit
				c.suppress_errors = true
				et := c.check_expression_with_contextual_type(el, tgt_e)
				c.suppress_errors = prev_sup
				c.suppressed_diag_hit = prev_hit
				et
			}
			if (c.store.flags(src_e) & tf_literal) != 0 {
				src_e = if c.is_literal_of_contextual_type(src_e, tgt_e) {
					c.store.get_regular_type_of_literal_type(src_e)
				} else {
					c.get_base_type_of_literal_type_for_diag(src_e)
				}
			}
			if !c.is_type_assignable_to(src_e, tgt_e) {
				c.check_type_assignable_to(src_e, tgt_e, el)
				elaborated = true
			}
		}
		return elaborated
	}
	elem_target := c.get_element_type_of_array_type(target_ty)
	if elem_target == mem.nil_type_id || (c.store.flags(elem_target) & (tf_any | tf_unknown)) != 0 {
		return false
	}
	for i, el in elems {
		if c.sf.kind(el) == .omitted_expression {
			continue
		}
		mut src_e := if init_is_tup && i < int(init_d.scalar1) {
			c.store.tuple_elem_at(init_d.scalar0 + u32(i)).element_type
		} else {
			prev_sup := c.suppress_errors
			prev_hit := c.suppressed_diag_hit
			c.suppress_errors = true
			et := c.check_expression_with_contextual_type(el, elem_target)
			c.suppress_errors = prev_sup
			c.suppressed_diag_hit = prev_hit
			et
		}
		if (c.store.flags(src_e) & tf_literal) != 0 {
			src_e = if c.is_literal_of_contextual_type(src_e, elem_target) {
				c.store.get_regular_type_of_literal_type(src_e)
			} else {
				c.get_base_type_of_literal_type_for_diag(src_e)
			}
		}
		if !c.is_type_assignable_to(src_e, elem_target) {
			c.check_type_assignable_to(src_e, elem_target, el)
			elaborated = true
		}
	}
	return elaborated
}

fn (mut c Checker) is_non_promise_thenable(ty mem.TypeId) bool {
	if ty == mem.nil_type_id || ty == c.store.error_type || c.then_atom == mem.empty_atom_id {
		return false
	}
	d := c.store.get(ty)
	if (d.flags & (tf_any | tf_unknown | tf_void | tf_undefined | tf_null | tf_never | tf_number | tf_string | tf_boolean | tf_big_int | tf_es_symbol | tf_literal)) != 0 {
		return false
	}
	if (d.flags & tf_union) != 0 {
		for ui in 0 .. d.scalar1 {
			if c.is_non_promise_thenable(c.store.type_list_at(d.scalar0 + ui)) {
				return true
			}
		}
		return false
	}
	if prop := c.get_property_of_type(ty, c.then_atom) {
		sigs := c.get_call_signatures_of_type(prop.prop_type)
		if sigs.len == 0 {
			return false
		}
		mut has_valid := false
		for sid in sigs {
			sig := c.store.get_sig(sid)
			if sig.params_len == 0 {
				continue
			}
			p0_ty := c.get_non_nullable_type(c.get_sig_param_type_raw(sid, 0))
			if (c.store.flags(p0_ty) & (tf_any | tf_unknown)) != 0 {
				has_valid = true
				break
			}
			osigs := c.get_call_signatures_of_type(p0_ty)
			osig_len := osigs.len
			unsafe {
				osigs.free()
			}
			if osig_len > 0 {
				has_valid = true
				break
			}
		}
		unsafe {
			sigs.free()
		}
		return !has_valid
	}
	return false
}

fn (mut c Checker) unwrap_awaited_or_thenable_void(ty mem.TypeId) mem.TypeId {
	aw := c.unwrap_awaited_type(ty)
	if aw == ty && c.is_non_promise_thenable(ty) {
		return c.store.void_type
	}
	return aw
}

fn (mut c Checker) check_async_function_return_type(ret_node mem.NodeId) {
	ret_ty := c.get_type_from_type_node(ret_node)
	if ret_ty == mem.nil_type_id || ret_ty == c.store.error_type {
		return
	}
	promise_gid := c.env.globals[c.promise_atom] or { nil_global_symbol_id }
	if promise_gid == nil_global_symbol_id {
		return
	}
	d := c.store.get(ret_ty)
	is_promise_ref := (d.kind == .type_reference && d.type0 != mem.nil_type_id
		&& c.store.get(d.type0).symbol_id() == promise_gid) || d.symbol_id() == promise_gid
	if !is_promise_ref {
		aw := c.unwrap_awaited_or_thenable_void(ret_ty)
		c.error_at_node(ret_node, 1064, c.type_to_string(aw))
	}
}

fn is_enum_disallowed_numeric_name(name string) bool {
	if name == '' || name == 'Infinity' || name == '-Infinity' || name == 'NaN' {
		return false
	}
	// Check exact canonical decimal representation matching JS ToString(ToNumber(name)) == name
	mut i := 0
	if name[i] == `-` {
		if name.len == 1 {
			return false
		}
		i++
		if name[i] == `0` && (i + 1 == name.len) {
			return false // "-0" -> ToString(-0) is "0" != "-0"
		}
	}
	if name[i] == `0` && i + 1 < name.len && name[i + 1] != `.` {
		return false
	}
	mut has_digit := false
	mut has_dot := false
	for ; i < name.len; i++ {
		ch := name[i]
		if ch >= `0` && ch <= `9` {
			has_digit = true
		} else if ch == `.` && !has_dot && has_digit && i + 1 < name.len {
			has_dot = true
		} else {
			return false
		}
	}
	if !has_digit {
		return false
	}
	if has_dot && name[name.len - 1] == `0` {
		return false
	}
	return true
}

fn (mut c Checker) emit_ts7062(node mem.NodeId) {
	if c.suppress_errors {
		c.suppressed_diag_hit = true
		return
	}
	if c.is_part_worker || isnil(c.sf) || c.flow_depth > 0 || c.should_skip_file_diagnostics(c.sf) {
		return
	}
	r := binder.get_error_range_for_node_cached(c.sf, node, mut c.err_text_cache)
	dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
	c.file_diagnostics << diag.Diagnostic{
		file_id:   c.sf.file_id
		file_name: c.sf.file_name
		start:     r.pos
		length:    dlen
		code:      7062
		category:  .error
		message:   "Index signature, which lacks type annotation, implicitly has an 'any' type."
	}
}

fn (mut c Checker) emit_decorator_not_callable(err_n mem.NodeId, top_code u32, dty mem.TypeId) {
	if c.suppress_errors {
		c.suppressed_diag_hit = true
		return
	}
	if c.is_part_worker || isnil(c.sf) || c.flow_depth > 0 || c.should_skip_file_diagnostics(c.sf) {
		return
	}
	r := binder.get_error_range_for_node_cached(c.sf, err_n, mut c.err_text_cache)
	dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
	mut leaf := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, 2757,
		c.type_to_string(dty))
	mut mid := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, 2349)
	mid.message_chain << leaf
	mut top := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, top_code)
	top.message_chain << mid
	c.file_diagnostics << top
}

fn (mut c Checker) check_class_declaration(node mem.NodeId) {
	cd := c.sf.tree.as_class_decl(node)
	c.check_grammar_decorators(node, c.sf.tree.parent(node), mem.nil_node_id)
	c.check_type_parameters(cd.type_parameters)

	class_sym := c.get_resolved_symbol(node)
	is_abstract := binder.has_syntactic_modifier(c.sf, node, ast.mf_abstract)
	mut base_type := mem.nil_type_id
	mut implemented_types := []mem.TypeId{}

	clauses := c.sf.tree.list_slice(cd.heritage_clauses)
	mut extends_null := false
	for cl in clauses {
		tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
		types := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types))
		for ht in types {
			if tok == .extends_keyword {
				hexpr := c.sf.tree.expression_of(ht)
				if hexpr != mem.nil_node_id && c.sf.kind(hexpr) == .null_keyword {
					extends_null = true
				}
				if !c.sf.is_declaration_file && c.can_emit_diag() && hexpr != mem.nil_node_id
					&& c.sf.kind(hexpr) in [.identifier, .property_access_expression] {
					base_sym := c.get_resolved_symbol(hexpr)
					if base_sym != nil_global_symbol_id && base_sym != class_sym {
						bcs := c.env.get_symbol_compact(base_sym)
						if (bcs.flags & binder.sym_class) != 0 && bcs.value_file == c.sf.file_id
							&& bcs.value_decl != mem.nil_node_id
							&& c.sf.kind(bcs.value_decl) == .class_declaration
							&& (binder.get_combined_node_flags(c.sf, bcs.value_decl) & ast.nf_ambient) == 0
							&& c.sf.tree.pos(bcs.value_decl) > c.sf.tree.pos(hexpr)
							&& c.same_class_tdz_scope(node, bcs.value_decl) {
							err_n := if c.sf.kind(hexpr) == .property_access_expression {
								c.sf.tree.name_of(hexpr)
							} else {
								hexpr
							}
							c.error_at_node(err_n, 2449, c.sf.tree.text_of(err_n))
						}
					}
				}
			}
			hty := c.get_type_from_heritage_clause_element(ht)
			if tok == .extends_keyword {
				base_type = hty
			} else if tok == .implements_keyword {
				if implemented_types.len == 0 {
					implemented_types = []mem.TypeId{cap: types.len}
				}
				implemented_types << hty
			}
		}
	}

	instance_ty := if class_sym != nil_global_symbol_id {
		c.get_declared_type_of_symbol(class_sym)
	} else {
		mem.nil_type_id
	}
	static_ty := if class_sym != nil_global_symbol_id {
		c.get_type_of_symbol(class_sym)
	} else {
		mem.nil_type_id
	}

	members := c.sf.tree.list_slice(cd.members)
	// Check `implements` clauses (member-level TS2416, fallback TS2420)
	if instance_ty != mem.nil_type_id && c.can_emit_diag() {
		for imp in implemented_types {
			if (c.store.flags(imp) & tf_any) != 0 || c.is_type_assignable_to(instance_ty, imp) {
				continue
			}
			if !c.report_implements_member_errors(members, instance_ty, imp) {
				c.check_type_assignable_to_with_code(instance_ty, imp,
					if cd.name != mem.nil_node_id { cd.name } else { node }, 2420)
			}
		}
	}
	unsafe {
		implemented_types.free()
	}

	// Check members: property initializers, methods, accessors, constructors, override, strictPropertyInitialization
	mut ctor_node := mem.nil_node_id
	mut uninitialized_props := []mem.NodeId{}
	mut did_steal_cls := false
	if !isnil(c.part_tracker) && c.worker_id >= 0 && !c.is_part_worker
		&& !c.sf.is_declaration_file {
		mut mt := unsafe { c.part_tracker }
		tail_mode := mt.is_tail_or_parked()
		min_members := if tail_mode { 4 } else { 6 }
		min_span := if tail_mode { 4096 } else { 12288 }
		if members.len >= min_members && (c.sf.end(node) - c.sf.pos(node)) >= min_span {
			if mut cslot := mt.begin_class_members(c.worker_id, c.file_idx, node, base_type,
				instance_ty, is_abstract, members) {
				did_steal_cls = true
				for m in members {
					if c.sf.kind(m) == .constructor && c.sf.tree.body_of(m) != mem.nil_node_id {
						ctor_node = m
						break
					}
				}
				for {
					if c.is_cancelled() {
						break
					}
					mi := int(stdatomic.add_u64(&cslot.next_member, 1) - 1)
					if mi >= members.len {
						break
					}
					m := members[mi]
					c.check_class_member_item(node, m, members, base_type, is_abstract)
				}
				extra, helper_recheck := mt.end_class_members(c.worker_id)
				for d in extra {
					c.file_diagnostics << d
				}
				unsafe {
					extra.free()
				}
				if helper_recheck {
					c.rules.needs_recheck = true
				}
				if c.strict_property_initialization()
					&& !binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient) {
					for m in members {
						if c.sf.kind(m) != .property_declaration {
							continue
						}
						m_mods := c.sf.tree.modifier_flags_of(m)
						if (m_mods & (ast.mf_static | ast.mf_abstract | ast.mf_ambient)) != 0 {
							continue
						}
						pv := c.sf.tree.as_property_decl(m)
						if pv.initializer == mem.nil_node_id && pv.postfix_token == mem.nil_node_id
							&& is_strict_prop_init_name(c.sf.kind(pv.name)) {
							mut p_ty := mem.nil_type_id
							if pv.type_node != mem.nil_node_id {
								p_ty = c.get_type_from_type_node(pv.type_node)
							}
							q := c.sf.tree.get_node_field_row(m, &ast.slot_question_token)
							if q == mem.nil_node_id && p_ty != mem.nil_type_id
								&& !c.type_includes_undefined_or_void(p_ty)
								&& (c.store.flags(p_ty) & (tf_any | tf_unknown)) == 0 {
								uninitialized_props << m
							}
						}
					}
				}
			}
		}
	}
	if !did_steal_cls {
		for m in members {
			mk := c.sf.kind(m)
			m_mods := c.sf.tree.modifier_flags_of(m)
			is_m_static := (m_mods & ast.mf_static) != 0
			is_m_override := (m_mods & ast.mf_override) != 0
			is_m_abstract := (m_mods & ast.mf_abstract) != 0

			if is_m_abstract && !is_abstract {
				cname := c.sf.tree.text_of(cd.name)
				c.error_at_node(m, 2515, cname, c.get_property_name_text(c.sf.tree.name_of(m)),
					cname)
			}

			if (is_m_override
				|| (c.no_implicit_override() && base_type != mem.nil_type_id && !is_m_static
					&& mk != .constructor && mk != .class_static_block_declaration
					&& mk != .index_signature && mk != .semicolon_class_element))
				&& (m_mods & ast.mf_ambient) == 0 {
				mname := c.sf.tree.name_of(m)
				if mname != mem.nil_node_id {
					m_txt := c.get_property_name_text(mname)
					if m_txt != '' {
						mut has_in_base := false
						mut base_is_abstract := false
						if base_type != mem.nil_type_id {
							if bp := c.get_property_of_type(base_type, c.intern_atom(m_txt)) {
								has_in_base = true
								base_is_abstract = bp.is_abstract()
							}
						}
						if is_m_override && !has_in_base {
							c.error_at_node(mname, 4113, c.type_to_string(base_type))
						} else if !is_m_override && has_in_base && !base_is_abstract
							&& !is_m_abstract && c.no_implicit_override() {
							c.error_at_node(mname, 4114, m_txt)
						}
					}
				}
			}

			c.check_class_member_grammar(node, m, mk, m_mods)

			match mk {
				.property_declaration {
					pv := c.sf.tree.as_property_decl(m)
					if pv.postfix_token != mem.nil_node_id && pv.type_node == mem.nil_node_id
						&& !c.sf.is_declaration_file && (m_mods & ast.mf_ambient) == 0
						&& c.sf.kind(pv.postfix_token) == .exclamation_token && c.can_emit_diag() {
						c.error_at_node(pv.postfix_token, 1264)
					}
					mut p_ty := mem.nil_type_id
					if pv.type_node != mem.nil_node_id {
						c.check_type_node_grammar_and_params(pv.type_node)
						p_ty = c.get_type_from_type_node(pv.type_node)
					}
					if pv.initializer != mem.nil_node_id {
						init_ty := if p_ty != mem.nil_type_id {
							c.check_expression_with_contextual_type(pv.initializer, p_ty)
						} else {
							c.check_expression(pv.initializer)
						}
						if p_ty != mem.nil_type_id {
							c.check_type_assignable_to(init_ty, p_ty, pv.name)
						}
					} else if !is_m_static && !is_m_abstract && !c.sf.is_declaration_file
						&& (m_mods & ast.mf_ambient) == 0 && pv.postfix_token == mem.nil_node_id
						&& is_strict_prop_init_name(c.sf.kind(pv.name)) {
						q := c.sf.tree.get_node_field_row(m, &ast.slot_question_token)
						if q == mem.nil_node_id && p_ty != mem.nil_type_id
							&& !c.type_includes_undefined_or_void(p_ty)
							&& (c.store.flags(p_ty) & (tf_any | tf_unknown)) == 0 {
							uninitialized_props << m
						}
					}
				}
				.constructor {
					c.check_parameters(c.sf.tree.parameters_of(m))
					body := c.sf.tree.body_of(m)
					if body != mem.nil_node_id {
						ctor_node = m
						if base_type != mem.nil_type_id && !extends_null
							&& (c.store.flags(base_type) & tf_null) == 0
							&& !c.sf.is_declaration_file
							&& !binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient)
							&& !c.has_super_call_in_body(body) {
							c.error_at_node(m, 2377)
						}
						c.check_function_body(m, body, mem.nil_node_id)
					}
				}
				.method_declaration, .get_accessor, .set_accessor {
					c.check_type_parameters(c.sf.tree.type_parameters_of(m))
					c.check_parameters(c.sf.tree.parameters_of(m))
					m_ret := c.sf.tree.type_of(m)
					if m_ret != mem.nil_node_id {
						c.check_type_node_grammar_and_params(m_ret)
						if mk == .method_declaration && binder.is_async_function(c.sf, m)
							&& !c.sf.is_declaration_file && (m_mods & ast.mf_ambient) == 0
							&& c.sf.tree.get_node_field_row(m, &ast.slot_asterisk_token) == mem.nil_node_id {
							c.check_async_function_return_type(m_ret)
						}
					}
					body := c.sf.tree.body_of(m)
					if body != mem.nil_node_id {
						c.check_function_body(m, body, m_ret)
					} else if mk == .method_declaration && !is_abstract && !is_m_abstract
						&& !c.sf.is_declaration_file
						&& !binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient)
						&& (m_mods & ast.mf_ambient) == 0 {
						c.check_missing_method_impl_at(m, members, is_m_static)
					}
				}
				.class_static_block_declaration {
					body := c.sf.tree.body_of(m)
					if body != mem.nil_node_id {
						c.check_source_element(body)
					}
				}
				else {}
			}
		}
	}

	// Check inherited abstract members (TS2515), override kinds (TS2423/2610/2611),
	// base compatibility (TS2415/2416/2417), and index constraints (TS2411)
	c.check_class_heritage_and_overrides(node, cd, members, base_type, instance_ty,
		static_ty, is_abstract)
	if !c.sf.is_declaration_file && instance_ty != mem.nil_type_id {
		c.check_index_constraints_for_members(instance_ty, members, false)
	}

	// Check duplicate class properties / accessors / method implementations (TS2300 / TS2717 / TS2393)
	c.check_class_duplicate_members(node, members)

	// strictPropertyInitialization (TS2564)
	if c.strict_property_initialization() && !c.sf.is_declaration_file
		&& !binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient) && uninitialized_props.len > 0 {
		for prop_decl in uninitialized_props {
			pname := c.sf.tree.name_of(prop_decl)
			init_key := c.get_property_name_text(pname)
			disp_txt := c.format_prop_init_name(pname)
			initialized := (init_key != '' && c.is_property_initialized_in_constructor(ctor_node,
				init_key))
				|| (disp_txt != '' && disp_txt != init_key
					&& c.is_property_initialized_in_constructor(ctor_node, disp_txt))
			if !initialized {
				c.error_at_node(pname, 2564, disp_txt)
			}
		}
	}
	unsafe {
		uninitialized_props.free()
	}
}

fn (c &Checker) format_prop_init_name(pname mem.NodeId) string {
	if c.sf.kind(pname) == .computed_property_name {
		expr := c.sf.tree.expression_of(pname)
		if expr != mem.nil_node_id {
			ek := c.sf.kind(expr)
			if ek == .numeric_literal {
				return '[${c.sf.tree.text_of(expr)}]'
			}
			if ek == .string_literal || ek == .no_substitution_template_literal {
				return '["${c.sf.tree.literal_text(expr)}"]'
			}
		}
		raw := binder.declaration_name_to_string(c.sf, pname)
		start := binder.skip_trivia(raw, 0)
		if start > 0 && start < raw.len {
			return raw[start..]
		}
		return raw
	}
	return binder.declaration_name_to_string(c.sf, pname)
}

@[direct_array_access]
fn (mut c Checker) check_class_member_item(node mem.NodeId, m mem.NodeId, members []mem.NodeId, base_type mem.TypeId, is_abstract bool) {
	mk := c.sf.kind(m)
	m_mods := c.sf.tree.modifier_flags_of(m)
	is_m_static := (m_mods & ast.mf_static) != 0
	is_m_override := (m_mods & ast.mf_override) != 0
	is_m_abstract := (m_mods & ast.mf_abstract) != 0

	if is_m_abstract && !is_abstract {
		cname := c.sf.tree.text_of(c.sf.tree.name_of(node))
		c.error_at_node(m, 2515, cname, c.get_property_name_text(c.sf.tree.name_of(m)),
			cname)
	}

	if (is_m_override
		|| (c.no_implicit_override() && base_type != mem.nil_type_id && !is_m_static
			&& mk != .constructor && mk != .class_static_block_declaration
			&& mk != .index_signature && mk != .semicolon_class_element))
		&& (m_mods & ast.mf_ambient) == 0 {
		mname := c.sf.tree.name_of(m)
		if mname != mem.nil_node_id {
			m_txt := c.get_property_name_text(mname)
			if m_txt != '' {
				mut has_in_base := false
				mut base_is_abstract := false
				if base_type != mem.nil_type_id {
					if bp := c.get_property_of_type(base_type, c.intern_atom(m_txt)) {
						has_in_base = true
						base_is_abstract = bp.is_abstract()
					}
				}
				if is_m_override && !has_in_base {
					c.error_at_node(mname, 4113, c.type_to_string(base_type))
				} else if !is_m_override && has_in_base && !base_is_abstract
					&& !is_m_abstract && c.no_implicit_override() {
					c.error_at_node(mname, 4114, m_txt)
				}
			}
		}
	}

	c.check_class_member_grammar(node, m, mk, m_mods)

	match mk {
		.property_declaration {
			pv := c.sf.tree.as_property_decl(m)
			if pv.postfix_token != mem.nil_node_id && pv.type_node == mem.nil_node_id
				&& !c.sf.is_declaration_file && (m_mods & ast.mf_ambient) == 0
				&& c.sf.kind(pv.postfix_token) == .exclamation_token && c.can_emit_diag() {
				c.error_at_node(pv.postfix_token, 1264)
			}
			mut p_ty := mem.nil_type_id
			if pv.type_node != mem.nil_node_id {
				c.check_type_node_grammar_and_params(pv.type_node)
				p_ty = c.get_type_from_type_node(pv.type_node)
			}
			if pv.initializer != mem.nil_node_id {
				init_ty := if p_ty != mem.nil_type_id {
					c.check_expression_with_contextual_type(pv.initializer, p_ty)
				} else {
					c.check_expression(pv.initializer)
				}
				if p_ty != mem.nil_type_id {
					c.check_type_assignable_to(init_ty, p_ty, pv.name)
				}
			}
		}
		.constructor {
			c.check_parameters(c.sf.tree.parameters_of(m))
			body := c.sf.tree.body_of(m)
			if body != mem.nil_node_id {
				if base_type != mem.nil_type_id && (c.store.flags(base_type) & tf_null) == 0
					&& !c.sf.is_declaration_file
					&& !binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient)
					&& !c.has_super_call_in_body(body) {
					c.error_at_node(m, 2377)
				}
				c.check_function_body(m, body, mem.nil_node_id)
			}
		}
		.method_declaration, .get_accessor, .set_accessor {
			c.check_type_parameters(c.sf.tree.type_parameters_of(m))
			c.check_parameters(c.sf.tree.parameters_of(m))
			m_ret := c.sf.tree.type_of(m)
			if m_ret != mem.nil_node_id {
				c.check_type_node_grammar_and_params(m_ret)
				if mk == .method_declaration && binder.is_async_function(c.sf, m)
					&& !c.sf.is_declaration_file && (m_mods & ast.mf_ambient) == 0
					&& c.sf.tree.get_node_field_row(m, &ast.slot_asterisk_token) == mem.nil_node_id {
					c.check_async_function_return_type(m_ret)
				}
			}
			body := c.sf.tree.body_of(m)
			if body != mem.nil_node_id {
				if c.deferred_check_active && c.flow_depth == 0
					&& !c.suppress_errors && c.file_idx == c.checking_file_idx
					&& c.active_collect_fn != m && c.part_end_pos < 0
					&& c.resolving_members.count() == 0 && c.resolving_symbols.count() == 0
					&& c.resolving_type_nodes.count() == 0 && c.in_progress_props.len == 0
					&& (m_ret != mem.nil_node_id || mk == .method_declaration)
					&& (c.sf.end(body) - c.sf.pos(body)) >= 512 && !c.has_unannotated_param(m) {
					c.deferred_check_items << DeferredCheckItem{
						node:     m
						body:     body
						ret_node: m_ret
						kind:     0
					}
				} else {
					c.check_function_body(m, body, m_ret)
				}
			} else if mk == .method_declaration && !is_abstract && !is_m_abstract
				&& !c.sf.is_declaration_file
				&& !binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient)
				&& (m_mods & ast.mf_ambient) == 0 {
				c.check_missing_method_impl_at(m, members, is_m_static)
			}
		}
		.class_static_block_declaration {
			body := c.sf.tree.body_of(m)
			if body != mem.nil_node_id {
				c.check_source_element(body)
			}
		}
		else {}
	}
}

@[inline]
fn (mut c Checker) take_deferred_buf() []DeferredCheckItem {
	if c.deferred_buf_pool_len > 0 {
		c.deferred_buf_pool_len--
		buf := c.deferred_buf_pool[c.deferred_buf_pool_len]
		c.deferred_buf_pool[c.deferred_buf_pool_len] = []DeferredCheckItem{}
		return buf
	}
	return []DeferredCheckItem{}
}

@[inline]
fn (mut c Checker) return_deferred_buf(mut buf []DeferredCheckItem) {
	buf.clear()
	if c.deferred_buf_pool_len < 8 {
		c.deferred_buf_pool[c.deferred_buf_pool_len] = buf
		c.deferred_buf_pool_len++
	} else {
		unsafe {
			buf.free()
		}
	}
}

@[direct_array_access]
fn (c &Checker) is_independent_stmt_for_split(stmt mem.NodeId) bool {
	k := c.sf.kind(stmt)
	if k == .expression_statement || k == .function_declaration || k == .class_declaration
		|| k == .interface_declaration || k == .type_alias_declaration
		|| k == .js_type_alias_declaration
		|| k == .enum_declaration || k == .import_declaration
		|| k == .import_equals_declaration || k == .export_declaration {
		return true
	}
	if k == .variable_statement {
		decl_list := c.sf.tree.get_node_field_row(stmt, &ast.slot_declaration_list)
		if decl_list == mem.nil_node_id {
			return false
		}
		if (c.sf.tree.flags(decl_list) & ast.nf_const) == 0 {
			return false
		}
		decls := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(decl_list, &ast.slot_declarations))
		if decls.len == 0 {
			return false
		}
		for d in decls {
			if c.sf.tree.type_of(d) == mem.nil_node_id
				|| binder.is_binding_pattern(c.sf, c.sf.tree.name_of(d)) {
				return false
			}
		}
		return true
	}
	return false
}

@[direct_array_access]
fn (c &Checker) find_parallel_split_start(stmts []mem.NodeId, block_mode bool) int {
	if block_mode {
		for s in stmts {
			if c.sf.kind(s) == .variable_statement {
				decl_list := c.sf.tree.get_node_field_row(s, &ast.slot_declaration_list)
				if decl_list != mem.nil_node_id && (c.sf.tree.flags(decl_list) & ast.nf_const) == 0 {
					return stmts.len
				}
			}
		}
	}
	mut prefix := 0
	for prefix < stmts.len && !c.is_independent_stmt_for_split(stmts[prefix]) {
		prefix++
	}
	return prefix
}

@[direct_array_access]
pub fn (mut c Checker) check_class_members_stolen(mut cjob StolenClassJob, tracker &FilePartTracker) {
	if cjob.file_idx < 0 || cjob.file_idx >= c.env.files.len || isnil(cjob.slot) {
		return
	}
	prev_file := c.file_idx
	prev_sf := c.sf
	prev_bf := c.bf
	prev_checking := c.checking_file_idx
	prev_tracker := c.part_tracker
	prev_def_active := c.deferred_check_active
	prev_def_items := c.deferred_check_items
	isolate_inst := !isnil(tracker) && tracker.total_workers >= 2
	prev_resets := c.inst_budget_resets
	prev_inst_cnt := c.current_inst_count
	prev_top_inst := c.top_inst_start
	prev_ts2589 := c.ts2589_nil_count
	prev_in_ret := c.in_return_expr
	prev_def_node := c.active_deferred_node
	prev_is_part := c.is_part_worker
	c.deferred_check_items = c.take_deferred_buf()
	c.file_idx = cjob.file_idx
	c.checking_file_idx = cjob.file_idx
	if prev_checking != cjob.file_idx {
		c.reset_st_cur_sym()
	}
	c.sf = c.env.files[cjob.file_idx]
	c.bf = c.env.bound_files[cjob.file_idx]
	c.sync_cur_nr_fast()
	c.part_tracker = unsafe { tracker }
	if isolate_inst {
		c.inst_budget_resets = 0
		c.current_inst_count = 0
		c.top_inst_start = c.local_inst_count
		c.ts2589_nil_count = 0
	}
	c.in_return_expr = false
	c.active_deferred_node = mem.nil_node_id
	c.is_part_worker = false
	tlen := if c.sf.text.len > 0 { c.sf.text.len } else { int(c.sf.text_len_cached) }
	c.deferred_check_active = !isnil(tracker) && c.worker_id >= 0 && !c.suppress_errors
		&& !c.sf.is_declaration_file && tlen >= 2048
	if c.flow_depth == 0 && (prev_file != cjob.file_idx || c.flow_ref_cache.count() > 8192) {
		c.reset_per_file_caches()
	}
	prev_diags := c.file_diagnostics
	c.file_diagnostics = []diag.Diagnostic{}
	c.rules.reset_for_file()
	mut mt := unsafe { tracker }
	for {
		if c.is_cancelled() {
			break
		}
		mi := int(stdatomic.add_u64(&cjob.slot.next_member, 1) - 1)
		if mi >= cjob.members.len {
			break
		}
		m := cjob.members[mi]
		c.check_class_member_item(cjob.class_node, m, cjob.members, cjob.base_type, cjob.is_abstract)
	}
	if c.deferred_check_items.len > 0 {
		c.drain_deferred_check_items(cjob.file_idx, c.worker_id, tracker)
	}
	mt.finish_stolen_class_members(mut cjob.slot, c.file_diagnostics, c.rules.needs_recheck)
	unsafe {
		c.file_diagnostics.free()
	}
	c.file_diagnostics = prev_diags
	c.err_text_cache.free()
	c.return_deferred_buf(mut c.deferred_check_items)
	c.deferred_check_items = prev_def_items
	c.is_part_worker = prev_is_part
	c.active_deferred_node = prev_def_node
	c.in_return_expr = prev_in_ret
	if isolate_inst {
		c.ts2589_nil_count = prev_ts2589
		c.top_inst_start = prev_top_inst
		c.current_inst_count = prev_inst_cnt
		c.inst_budget_resets = prev_resets
	}
	c.deferred_check_active = prev_def_active
	c.part_tracker = prev_tracker
	c.sf = prev_sf
	c.bf = prev_bf
	c.file_idx = prev_file
	if prev_checking != cjob.file_idx {
		c.reset_st_cur_sym()
	}
	c.checking_file_idx = prev_checking
	c.sync_cur_nr_fast()
}

@[inline]
fn (c &Checker) has_unannotated_param(fn_node mem.NodeId) bool {
	plist := c.sf.tree.parameters_of(fn_node)
	if plist == mem.nil_node_list_id || plist == mem.empty_node_list_id {
		return false
	}
	n := c.sf.tree.list_len(plist)
	for i in 0 .. n {
		pn := c.sf.tree.list_at(plist, i)
		if c.sf.tree.type_of(pn) == mem.nil_node_id {
			return true
		}
	}
	return false
}

@[inline]
fn (mut c Checker) run_deferred_check_item(item DeferredCheckItem) {
	if item.kind == 0 {
		if item.ctx_ty != mem.nil_type_id {
			c.contextual_type_stack.set(u64(item.node), item.ctx_ty)
		}
		c.check_function_body(item.node, item.body, item.ret_node)
		if item.ctx_ty != mem.nil_type_id {
			c.contextual_type_stack.delete(u64(item.node))
		}
	} else if item.kind == 2 {
		prev_def_node := c.active_deferred_node
		c.active_deferred_node = item.node
		res := c.check_expression_with_contextual_type(item.node, item.ctx_ty)
		if item.ctx_ty != mem.nil_type_id {
			c.check_type_assignable_to(res, item.ctx_ty, item.node)
		}
		c.active_deferred_node = prev_def_node
	} else {
		prev_def_node := c.active_deferred_node
		c.active_deferred_node = item.node
		if item.ctx_ty != mem.nil_type_id {
			c.check_expression_with_contextual_type(item.node, item.ctx_ty)
		} else {
			c.check_expression(item.node)
		}
		c.active_deferred_node = prev_def_node
	}
}

@[noinline]
fn (mut c Checker) drain_deferred_check_items(file_idx int, worker_id int, tracker &FilePartTracker) {
	mut mt := unsafe { tracker }
	for c.deferred_check_items.len > 0 {
		mut items := unsafe { c.deferred_check_items }
		c.deferred_check_items = c.take_deferred_buf()
		if !isnil(tracker) && worker_id >= 0 && items.len >= 2
			&& (mt.total_workers >= 6 || items.len >= 8 || mt.has_parked_helpers()) {
			if mut dslot := mt.begin_deferred_nodes(worker_id, file_idx, items) {
				for {
					if c.is_cancelled() {
						break
					}
					di := int(stdatomic.add_u64(&dslot.next_idx, 1) - 1)
					if di >= items.len {
						break
					}
					c.run_deferred_check_item(items[di])
				}
				extra_d, d_recheck := mt.end_deferred_nodes(worker_id)
				for d in extra_d {
					c.file_diagnostics << d
				}
				unsafe {
					extra_d.free()
				}
				if d_recheck {
					c.rules.needs_recheck = true
				}
			} else {
				for it in items {
					if c.is_cancelled() {
						break
					}
					c.run_deferred_check_item(it)
				}
			}
		} else {
			for it in items {
				if c.is_cancelled() {
					break
				}
				c.run_deferred_check_item(it)
			}
		}
		c.return_deferred_buf(mut items)
	}
}

@[direct_array_access; noinline]
pub fn (mut c Checker) check_deferred_nodes_stolen(mut djob StolenDeferredJob, tracker &FilePartTracker) {
	if djob.file_idx < 0 || djob.file_idx >= c.env.files.len || isnil(djob.slot) {
		return
	}
	prev_file := c.file_idx
	prev_sf := c.sf
	prev_bf := c.bf
	prev_checking := c.checking_file_idx
	prev_tracker := c.part_tracker
	prev_def_active := c.deferred_check_active
	prev_def_items := c.deferred_check_items
	prev_is_part := c.is_part_worker
	prev_in_ret := c.in_return_expr
	prev_def_node := c.active_deferred_node
	c.deferred_check_items = c.take_deferred_buf()
	c.file_idx = djob.file_idx
	c.checking_file_idx = djob.file_idx
	if prev_checking != djob.file_idx {
		c.reset_st_cur_sym()
	}
	c.sf = c.env.files[djob.file_idx]
	c.bf = c.env.bound_files[djob.file_idx]
	c.sync_cur_nr_fast()
	c.part_tracker = unsafe { tracker }
	c.in_return_expr = false
	c.active_deferred_node = mem.nil_node_id
	tlen := if c.sf.text.len > 0 { c.sf.text.len } else { int(c.sf.text_len_cached) }
	c.deferred_check_active = !isnil(tracker) && c.worker_id >= 0 && !c.suppress_errors
		&& !c.sf.is_declaration_file && tlen >= 2048
	c.is_part_worker = false
	if c.flow_depth == 0 && (prev_file != djob.file_idx || c.flow_ref_cache.count() > 8192) {
		c.reset_per_file_caches()
	}
	prev_diags := c.file_diagnostics
	c.file_diagnostics = []diag.Diagnostic{}
	c.rules.reset_for_file()
	for {
		if c.is_cancelled() {
			break
		}
		di := int(stdatomic.add_u64(&djob.slot.next_idx, 1) - 1)
		if di >= djob.items.len {
			break
		}
		c.run_deferred_check_item(djob.items[di])
	}
	if c.deferred_check_items.len > 0 {
		c.drain_deferred_check_items(djob.file_idx, c.worker_id, tracker)
	}
	mut mt := unsafe { tracker }
	mt.finish_stolen_deferred_nodes(mut djob.slot, c.file_diagnostics, c.rules.needs_recheck)
	unsafe {
		c.file_diagnostics.free()
	}
	c.file_diagnostics = prev_diags
	c.err_text_cache.free()
	c.return_deferred_buf(mut c.deferred_check_items)
	c.deferred_check_items = prev_def_items
	c.active_deferred_node = prev_def_node
	c.in_return_expr = prev_in_ret
	c.is_part_worker = prev_is_part
	c.deferred_check_active = prev_def_active
	c.part_tracker = prev_tracker
	c.sf = prev_sf
	c.bf = prev_bf
	c.file_idx = prev_file
	if prev_checking != djob.file_idx {
		c.reset_st_cur_sym()
	}
	c.checking_file_idx = prev_checking
	c.sync_cur_nr_fast()
}

@[noinline]
fn (mut c Checker) check_block_statements_parallel(block_node mem.NodeId, fn_hint mem.NodeId, stmts []mem.NodeId) bool {
	if c.active_collect_fn != mem.nil_node_id {
		return false
	}
	split_start := if !isnil(c.part_tracker) && unsafe { c.part_tracker }.total_workers >= 2 {
		c.find_parallel_split_start(stmts, true)
	} else {
		0
	}
	if stmts.len - split_start < 2 {
		return false
	}
	rem_stmts := stmts[split_start..]
	rem_span := c.sf.end(rem_stmts[rem_stmts.len - 1]) - c.sf.pos(rem_stmts[0])
	if rem_span < 1024 {
		return false
	}
	for si in 0 .. split_start {
		if c.is_cancelled() {
			return true
		}
		c.check_source_element(stmts[si])
	}
	ctx_fn := if fn_hint != mem.nil_node_id {
		fn_hint
	} else {
		c.get_containing_function(block_node)
	}
	ctx_ty := if ctx_fn != mem.nil_node_id {
		c.contextual_type_stack.get_or_default(u64(ctx_fn), mem.nil_type_id)
	} else {
		mem.nil_type_id
	}
	mut mt := unsafe { c.part_tracker }
	if mut bslot := mt.begin_block_stmts(c.worker_id, c.file_idx, ctx_fn, ctx_ty, rem_stmts) {
		for {
			if c.is_cancelled() {
				break
			}
			si := int(stdatomic.add_u64(&bslot.next_stmt, 1) - 1)
			if si >= rem_stmts.len {
				break
			}
			c.check_source_element(rem_stmts[si])
		}
		extra, helper_recheck := mt.end_block_stmts(c.worker_id)
		for d in extra {
			c.file_diagnostics << d
		}
		unsafe {
			extra.free()
		}
		if helper_recheck {
			c.rules.needs_recheck = true
		}
		return true
	}
	for st in rem_stmts {
		if c.is_cancelled() {
			break
		}
		c.check_source_element(st)
	}
	return true
}

@[direct_array_access; noinline]
pub fn (mut c Checker) check_block_stmts_stolen(mut bjob StolenBlockJob, tracker &FilePartTracker) {
	if isnil(bjob.slot) {
		return
	}
	if bjob.file_idx < 0 || bjob.file_idx >= c.env.files.len || c.is_cancelled() {
		mut mt := unsafe { tracker }
		mt.finish_stolen_block_stmts(mut bjob.slot, empty_checker_diags, false)
		return
	}
	prev_file := c.file_idx
	prev_sf := c.sf
	prev_bf := c.bf
	prev_checking := c.checking_file_idx
	prev_tracker := c.part_tracker
	prev_def_active := c.deferred_check_active
	prev_def_items := c.deferred_check_items
	prev_in_ret_expr := c.in_return_expr
	prev_def_node := c.active_deferred_node
	prev_is_part := c.is_part_worker
	c.deferred_check_items = c.take_deferred_buf()
	c.file_idx = bjob.file_idx
	c.checking_file_idx = bjob.file_idx
	if prev_checking != bjob.file_idx {
		c.reset_st_cur_sym()
	}
	c.sf = c.env.files[bjob.file_idx]
	c.bf = c.env.bound_files[bjob.file_idx]
	c.sync_cur_nr_fast()
	c.part_tracker = unsafe { tracker }
	c.active_deferred_node = mem.nil_node_id
	c.is_part_worker = false
	tlen := if c.sf.text.len > 0 { c.sf.text.len } else { int(c.sf.text_len_cached) }
	c.deferred_check_active = !isnil(tracker) && c.worker_id >= 0 && !c.suppress_errors
		&& !c.sf.is_declaration_file && tlen >= 2048
	c.in_return_expr = false
	if c.flow_depth == 0 && (prev_file != bjob.file_idx || c.flow_ref_cache.count() > 8192) {
		c.reset_per_file_caches()
	}
	mut pushed_ctx := false
	mut had_prev_ctx := false
	mut prev_ctx_ty := mem.nil_type_id
	if bjob.ctx_fn_node != mem.nil_node_id && bjob.ctx_fn_ty != mem.nil_type_id {
		if old_ty := c.contextual_type_stack.get(u64(bjob.ctx_fn_node)) {
			had_prev_ctx = true
			prev_ctx_ty = old_ty
		}
		c.contextual_type_stack.set(u64(bjob.ctx_fn_node), bjob.ctx_fn_ty)
		pushed_ctx = true
	}
	prev_diags := c.file_diagnostics
	c.file_diagnostics = []diag.Diagnostic{}
	c.rules.reset_for_file()
	mut mt := unsafe { tracker }
	for {
		if c.is_cancelled() {
			break
		}
		si := int(stdatomic.add_u64(&bjob.slot.next_stmt, 1) - 1)
		if si >= bjob.stmts.len {
			break
		}
		c.check_source_element(bjob.stmts[si])
	}
	if c.deferred_check_items.len > 0 {
		c.drain_deferred_check_items(bjob.file_idx, c.worker_id, tracker)
	}
	c.deferred_check_active = prev_def_active
	if c.local_inst_count > 0 {
		if c.store.shared {
			stdatomic.add_u64(&c.store.instantiation_count, int(c.local_inst_count))
		} else {
			c.store.instantiation_count += c.local_inst_count
		}
		c.local_inst_count = 0
	}
	mt.finish_stolen_block_stmts(mut bjob.slot, c.file_diagnostics, c.rules.needs_recheck)
	unsafe {
		c.file_diagnostics.free()
	}
	if pushed_ctx {
		if had_prev_ctx {
			c.contextual_type_stack.set(u64(bjob.ctx_fn_node), prev_ctx_ty)
		} else {
			c.contextual_type_stack.delete(u64(bjob.ctx_fn_node))
		}
	}
	c.file_diagnostics = prev_diags
	c.err_text_cache.free()
	c.return_deferred_buf(mut c.deferred_check_items)
	c.deferred_check_items = prev_def_items
	c.is_part_worker = prev_is_part
	c.active_deferred_node = prev_def_node
	c.in_return_expr = prev_in_ret_expr
	c.part_tracker = prev_tracker
	c.sf = prev_sf
	c.bf = prev_bf
	c.file_idx = prev_file
	if prev_checking != bjob.file_idx {
		c.reset_st_cur_sym()
	}
	c.checking_file_idx = prev_checking
	c.sync_cur_nr_fast()
}

fn (c &Checker) is_property_initialized_in_constructor(ctor_node mem.NodeId, prop_name string) bool {
	if ctor_node == mem.nil_node_id {
		return false
	}
	// Check parameter properties
	for p in c.sf.tree.list_slice(c.sf.tree.parameters_of(ctor_node)) {
		if binder.has_syntactic_modifier(c.sf, p, ast.mf_parameter_property_modifier) {
			if c.sf.tree.text_of(c.sf.tree.name_of(p)) == prop_name {
				return true
			}
		}
	}
	body := c.sf.tree.body_of(ctor_node)
	if body == mem.nil_node_id {
		return false
	}
	return c.block_contains_this_property_assignment(body, prop_name)
}

fn (c &Checker) block_contains_this_property_assignment(node mem.NodeId, prop_name string) bool {
	if node == mem.nil_node_id {
		return false
	}
	k := c.sf.kind(node)
	if k == .binary_expression {
		op := c.sf.kind(c.sf.tree.get_node_field_row(node, &ast.slot_operator_token))
		if op == .equals_token {
			left := c.sf.tree.get_node_field_row(node, &ast.slot_left)
			if c.sf.kind(left) == .property_access_expression {
				recv := c.sf.tree.expression_of(left)
				if c.sf.kind(recv) == .this_keyword
					&& c.sf.tree.text_of(c.sf.tree.name_of(left)) == prop_name {
					return true
				}
			} else if c.sf.kind(left) == .element_access_expression {
				recv := c.sf.tree.expression_of(left)
				if c.sf.kind(recv) == .this_keyword {
					arg := binder.skip_parentheses(c.sf, c.sf.tree.get_node_field_row(left,
						&ast.slot_argument_expression))
					if arg != mem.nil_node_id && '[${c.sf.tree.text_of(arg)}]' == prop_name {
						return true
					}
				}
			}
		}
	}
	if k == .block {
		for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
			if c.block_contains_this_property_assignment(st, prop_name) {
				return true
			}
		}
	} else if k == .expression_statement || k == .parenthesized_expression {
		return c.block_contains_this_property_assignment(c.sf.tree.expression_of(node), prop_name)
	} else if k == .if_statement {
		then_st := c.sf.tree.get_node_field_row(node, &ast.slot_then_statement)
		else_st := c.sf.tree.get_node_field_row(node, &ast.slot_else_statement)
		if else_st != mem.nil_node_id {
			return c.block_contains_this_property_assignment(then_st, prop_name)
				&& c.block_contains_this_property_assignment(else_st, prop_name)
		}
	} else if k == .try_statement {
		tb := c.sf.tree.get_node_field_row(node, &ast.slot_try_block)
		fb := c.sf.tree.get_node_field_row(node, &ast.slot_finally_block)
		return c.block_contains_this_property_assignment(tb, prop_name)
			|| c.block_contains_this_property_assignment(fb, prop_name)
	}
	return false
}

@[noinline]
fn (mut c Checker) is_non_iterable_for_binding_pattern(ty mem.TypeId) bool {
	if ty == mem.nil_type_id || ty == c.store.error_type {
		return false
	}
	f := c.store.flags(ty)
	if (f & (tf_any | tf_never | tf_unknown | tf_type_parameter | tf_union | tf_conditional | tf_indexed_access)) != 0 {
		return false
	}
	if (f & (tf_undefined | tf_null | tf_void | tf_boolean_like | tf_number_like | tf_big_int_like | tf_es_symbol_like)) != 0 {
		return true
	}
	d := c.store.get(ty)
	if d.kind in [.conditional, .indexed_access, .mapped, .substitution] {
		return false
	}
	if d.kind == .type_reference && ((d.object_flags & of_alias_target) != 0
		|| (d.type0 != mem.nil_type_id && (c.store.get(d.type0).object_flags & of_alias_target) != 0)) {
		return false
	}
	if d.kind == .object || d.kind == .interface {
		rm := c.resolve_structured_type_members(ty)
		if rm.props_len == 0 && !rm.has_string_index && !rm.has_number_index
			&& rm.call_sigs_len == 0 && rm.ctor_sigs_len == 0 {
			return false
		}
		_, ok := c.try_get_iterated_type_in_array(ty, 0)
		return !ok
	}
	return false
}

@[noinline]
fn (mut c Checker) check_interface_declaration(node mem.NodeId) {
	id := c.sf.tree.as_interface_decl(node)
	c.check_type_parameters(id.type_parameters)
	mut base_types := []mem.TypeId{}
	mut base_nodes := []mem.NodeId{}
	if id.heritage_clauses > mem.empty_node_list_id {
		for cl in c.sf.tree.list_slice(id.heritage_clauses) {
			for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
				bty := c.get_type_from_heritage_clause_element(ht)
				if bty != mem.nil_type_id {
					base_types << bty
					base_nodes << ht
				}
			}
		}
	}
	members := c.sf.tree.list_slice(id.members)
	for m in members {
		t_node := c.sf.tree.type_of(m)
		if t_node != mem.nil_node_id {
			c.check_type_node_grammar_and_params(t_node)
			c.get_type_from_type_node(t_node)
		} else if c.sf.kind(m) == .index_signature && c.no_implicit_any()
			&& !c.sf.is_declaration_file {
			c.emit_ts7062(m)
		} else if c.sf.kind(m) == .construct_signature && c.no_implicit_any()
			&& !c.sf.is_declaration_file {
			c.maybe_report_implicit_any_construct_sig(m)
		}
		c.check_type_parameters(c.sf.tree.type_parameters_of(m))
		c.check_parameters(c.sf.tree.parameters_of(m))
	}
	c.check_interface_duplicate_members(members)
	if !c.sf.is_declaration_file && (base_types.len > 0 || members.len > 0) {
		mut has_idx := false
		for m in members {
			if c.sf.kind(m) == .index_signature {
				has_idx = true
				break
			}
		}
		iface_sym := c.get_resolved_symbol(node)
		is_merged_iface := iface_sym != nil_global_symbol_id
			&& c.env.get_symbol_compact(iface_sym).decl_len > 1
		if base_types.len > 0 || has_idx || is_merged_iface {
			iface_ty := if iface_sym != nil_global_symbol_id {
				c.get_declared_type_of_symbol(iface_sym)
			} else {
				mem.nil_type_id
			}
			if iface_ty != mem.nil_type_id {
				err_n := if id.name != mem.nil_node_id { id.name } else { node }
				for bi, bty in base_types {
					if (c.store.flags(bty) & tf_any) == 0 && bty != c.store.error_type {
						if c.is_invalid_generic_remapped_base(bty) {
							c.error_at_node(base_nodes[bi], 2312)
							continue
						}
						if !c.is_type_assignable_to(iface_ty, bty) {
							if base_types.len > 1 && members.len == 0 {
								irm := c.resolve_structured_type_members(iface_ty)
								brm := c.resolve_structured_type_members(bty)
								if brm.props_len == 0 && !brm.has_string_index
									&& brm.call_sigs_len == 0 && brm.ctor_sigs_len == 0
									&& brm.has_number_index
									&& (!irm.has_number_index
										|| c.is_type_assignable_to(irm.number_index_ty,
											brm.number_index_ty)) {
									continue
								}
							}
							c.emit_heritage_assignability_error(err_n, 2430, iface_ty, bty,
								c.type_to_string(iface_ty), c.type_to_string(bty))
						}
					}
				}
				if base_types.len > 0 || has_idx {
					c.check_interface_number_string_index(iface_ty, base_types, members, err_n)
				}
				c.check_index_constraints_for_members(iface_ty, members, true)
			}
		}
	}
	unsafe {
		base_types.free()
		base_nodes.free()
	}
}

@[noinline]
fn (mut c Checker) is_invalid_generic_remapped_base(bty mem.TypeId) bool {
	mut eff := bty
	d0 := c.store.get(bty)
	if d0.kind == .type_reference && d0.type0 != mem.nil_type_id
		&& (c.store.get(d0.type0).object_flags & of_alias_target) != 0 {
		exp := c.expand_deferred_alias_type_ref(bty)
		if exp != mem.nil_type_id && exp != bty {
			eff = exp
		}
	}
	ed := c.store.get(eff)
	if ed.kind != .mapped {
		return false
	}
	ex := c.store.type_extra_of(ed)
	return ex.type3 != mem.nil_type_id && c.type_contains_type_parameter(ex.type3)
}

@[noinline]
fn (mut c Checker) check_type_alias_declaration(node mem.NodeId) {
	ta := c.sf.tree.as_type_alias_decl(node)
	c.check_type_parameters(ta.type_parameters)
	if ta.type_node != mem.nil_node_id {
		c.check_type_node_grammar_and_params(ta.type_node)
	}
	sym_id := c.get_resolved_symbol(node)
	if sym_id != nil_global_symbol_id {
		c.get_declared_type_of_symbol(sym_id)
	} else if ta.type_node != mem.nil_node_id {
		c.get_type_from_type_node(ta.type_node)
	}
}

@[noinline]
fn (mut c Checker) check_enum_declaration(node mem.NodeId) {
	ed := c.sf.tree.as_enum_decl(node)
	is_ambient := c.sf.is_declaration_file || binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient)
	if c.erasable_syntax_only() && !is_ambient {
		c.error_at_node(if ed.name != mem.nil_node_id { ed.name } else { node }, 1294)
	}
	for m in c.sf.tree.list_slice(ed.members) {
		mn := c.sf.tree.name_of(m)
		if mn != mem.nil_node_id {
			mk := c.sf.kind(mn)
			if mk == .private_identifier {
				c.error_at_node(mn, 18024)
			} else if mk == .big_int_literal {
				c.error_at_node(mn, 2452)
			} else if mk in [.numeric_literal, .string_literal, .no_substitution_template_literal] {
				if is_enum_disallowed_numeric_name(c.sf.tree.literal_text(mn)) {
					c.error_at_node(mn, 2452)
				}
			} else if mk == .computed_property_name {
				expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(mn))
				ek := c.sf.kind(expr)
				if ek in [.numeric_literal, .string_literal, .no_substitution_template_literal] {
					if is_enum_disallowed_numeric_name(c.sf.tree.literal_text(expr)) {
						c.error_at_node(mn, 2452)
					}
				}
			}
		}
		init := c.sf.tree.initializer_of(m)
		if init != mem.nil_node_id {
			c.check_expression(init)
		}
	}
}

@[noinline]
fn (mut c Checker) check_module_declaration(node mem.NodeId) {
	is_ambient := c.sf.is_declaration_file || binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient)
	in_ambient_ctx := is_ambient || (c.sf.tree.flags(node) & ast.nf_ambient) != 0
	name := c.sf.tree.name_of(node)
	if name != mem.nil_node_id && c.sf.kind(name) == .string_literal {
		if !in_ambient_ctx {
			c.error_at_node(name, 1035)
		} else {
			parent := c.sf.tree.parent(node)
			if parent != mem.nil_node_id && c.sf.kind(parent) == .source_file
				&& !c.bf.is_external_module() {
				mod_name := strip_quotes(c.sf.tree.literal_text(name))
				if is_external_module_name_relative(mod_name) {
					c.error_at_node(name, 2436)
				}
			}
		}
	}
	if !in_ambient_ctx && binder.get_module_instance_state(c.sf, node) == .instantiated {
		if c.erasable_syntax_only() {
			c.error_at_node(name, 1294)
		}
		c.check_merged_namespace_order(node, name)
	}
	body := c.sf.tree.body_of(node)
	if body != mem.nil_node_id {
		c.check_source_element(body)
	}
}

@[noinline]
fn (mut c Checker) check_import_declaration(node mem.NodeId) {
	k := c.sf.kind(node)
	if k == .import_equals_declaration {
		if c.erasable_syntax_only() && !c.sf.tree.has_bit(node, ast.nb_is_type_only) {
			c.error_at_node(node, 1294)
		}
		if c.env.options.get_isolated_modules() && !c.sf.tree.has_bit(node, ast.nb_is_type_only)
			&& (c.sf.tree.flags(node) & ast.nf_ambient) == 0
			&& binder.has_syntactic_modifier(c.sf, node, ast.mf_export) {
			sym_id := c.get_resolved_symbol(node)
			if sym_id != nil_global_symbol_id {
				rsym := c.resolve_alias(sym_id)
				if rsym != nil_global_symbol_id {
					sflags := c.env.symbol_flags(rsym)
					if (sflags & binder.sym_alias) == 0 && (sflags & binder.sym_value) == 0 {
						flag_name := if c.verbatim_module_syntax() {
							'verbatimModuleSyntax'
						} else {
							'isolatedModules'
						}
						c.error_at_node(node, 1269, flag_name)
					}
				}
			}
		}
		mref := c.sf.tree.get_node_field_row(node, &ast.slot_module_reference)
		if mref != mem.nil_node_id && c.sf.kind(mref) == .external_module_reference {
			mod_spec := c.sf.tree.expression_of(mref)
			if mod_spec != mem.nil_node_id {
				spec := strip_quotes(c.sf.tree.literal_text(mod_spec))
				if spec != '' {
					target_fid := c.env.resolve_import_node(c.sf.file_id, mod_spec, spec)
					if target_fid == mem.nil_file_id
						&& c.env.lookup_ambient_module(spec) == nil_global_symbol_id {
						c.error_at_node(mod_spec, 2307, spec)
					} else if target_fid != mem.nil_file_id {
						sym_id := c.get_resolved_symbol(node)
						if c.is_circular_import_export_alias(sym_id) {
							nm := c.sf.tree.name_of(node)
							c.error_at_node(node, 2303, c.sf.tree.text_of(nm))
						}
					}
				}
			}
		} else if mref != mem.nil_node_id {
			sym_id := c.get_resolved_symbol(node)
			if sym_id != nil_global_symbol_id {
				rsym := c.resolve_alias(sym_id)
				if rsym != nil_global_symbol_id && (c.env.symbol_flags(rsym) & binder.sym_value) != 0 {
					mut first_id := mref
					for first_id != mem.nil_node_id && c.sf.kind(first_id) == .qualified_name {
						first_id = c.sf.tree.get_node_field_row(first_id, &ast.slot_left)
					}
					if first_id != mem.nil_node_id && c.sf.kind(first_id) == .identifier {
						fname := c.sf.tree.identifier_text(first_id)
						found := c.resolve_name(first_id, fname, binder.sym_value | binder.sym_namespace)
						if found != nil_global_symbol_id
							&& (c.env.symbol_flags(found) & binder.sym_namespace) == 0 {
							c.error_at_node(first_id, 2437, fname)
						}
					}
				}
			}
		}
		return
	}
	mod_spec := c.sf.tree.get_node_field_row(node, &ast.slot_module_specifier)
	ic := c.sf.tree.get_node_field_row(node, &ast.slot_import_clause)
	mut target_fid := mem.nil_file_id
	mut spec := ''
	if mod_spec != mem.nil_node_id {
		spec = strip_quotes(c.sf.tree.literal_text(mod_spec))
		if spec != '' {
			target_fid = c.env.resolve_import_node(c.sf.file_id, mod_spec, spec)
			if target_fid == mem.nil_file_id
				&& c.env.lookup_ambient_module(spec) == nil_global_symbol_id {
				is_side_effect := ic == mem.nil_node_id
				if !is_side_effect || c.env.options.get_no_unchecked_side_effect_imports() {
					if is_side_effect {
						c.error_at_node(mod_spec, 2882, spec)
					} else {
						c.error_at_node(mod_spec, 2307, spec)
					}
				}
			}
		}
	}
	if ic == mem.nil_node_id {
		return
	}
	iv := c.sf.tree.as_import_clause(ic)
	is_clause_type_only := iv.phase_modifier == .type_keyword
	if iv.named_bindings != mem.nil_node_id && c.sf.kind(iv.named_bindings) == .named_imports {
		specs := c.sf.tree.list_slice(c.sf.tree.elements_of(iv.named_bindings))
		mut can_check_exports := false
		if !c.sf.is_declaration_file && target_fid != mem.nil_file_id && spec != '' {
			tsf := c.env.source_file(target_fid)
			tbf := c.env.bound_file(target_fid)
			t_idx := c.env.file_index(target_fid)
			t_mod := if t_idx >= 0 { c.env.module_symbols[t_idx] } else { nil_global_symbol_id }
			if !isnil(tsf) && !isnil(tbf) && tbf.is_external_module()
				&& t_mod != nil_global_symbol_id
				&& c.env.get_export(t_mod, c.export_eq_atom) == none {
				fname := tsf.file_name
				if !fname.ends_with('.json') && !fname.ends_with('.js')
					&& !fname.ends_with('.jsx') && !fname.ends_with('.mjs')
					&& !fname.ends_with('.cjs') {
					am := c.env.lookup_ambient_module(spec)
					if am == nil_global_symbol_id
						|| c.env.get_export(am, c.export_eq_atom) == none {
						can_check_exports = true
					}
				}
			}
		}
		for sp in specs {
			is_spec_type_only := is_clause_type_only || c.sf.tree.has_bit(sp, ast.nb_is_type_only)
			prop_name := c.sf.tree.get_node_field_row(sp, &ast.slot_property_name)
			local_name := c.sf.tree.name_of(sp)
			exp_node := if prop_name != mem.nil_node_id { prop_name } else { local_name }
			exp_name := c.sf.tree.text_of(exp_node)
			// verbatimModuleSyntax: importing a type-only symbol without `type` modifier (TS1484)
			if c.verbatim_module_syntax() && !is_spec_type_only && target_fid != mem.nil_file_id {
				t_idx := c.env.file_index(target_fid)
				if t_idx >= 0 {
					mod_gid := c.env.module_symbols[t_idx]
					if mod_gid != nil_global_symbol_id {
						if exp_sym := c.env.get_export(mod_gid, c.intern_atom(exp_name)) {
							sflags := c.env.get_symbol_compact(exp_sym).flags
							if (sflags & binder.sym_value) == 0 && (sflags & binder.sym_type) != 0 {
								c.error_at_node(sp, 1484, exp_name)
							}
						}
					}
				}
			}
			if can_check_exports && exp_name != '' && exp_name != 'default' {
				mut found_exp := c.lookup_module_export(target_fid, spec, exp_name)
				if found_exp == nil_global_symbol_id {
					am := c.env.lookup_ambient_module(spec)
					if am != nil_global_symbol_id {
						found_exp = c.lookup_symbol_module_export(am, exp_name, 0)
					}
				}
				if found_exp == nil_global_symbol_id {
					c.error_at_node(exp_node, 2305, '"${spec}"', exp_name)
				}
			}
		}
	}
}

@[noinline]
fn (mut c Checker) check_export_declaration(node mem.NodeId) {
	ev := c.sf.tree.as_export_decl(node)
	if c.sf.kind(c.sf.tree.parent(node)) == .module_block
		&& (c.sf.tree.flags(node) & ast.nf_ambient) == 0 && !c.sf.is_declaration_file {
		c.error_at_node(node, 1194)
	}
	if ev.module_specifier != mem.nil_node_id {
		spec := strip_quotes(c.sf.tree.literal_text(ev.module_specifier))
		if spec != '' {
			target_fid := c.env.resolve_import_node(c.sf.file_id, ev.module_specifier, spec)
			if target_fid == mem.nil_file_id
				&& c.env.lookup_ambient_module(spec) == nil_global_symbol_id {
				c.error_at_node(ev.module_specifier, 2307, spec)
			} else if target_fid != mem.nil_file_id {
				target_bf := c.env.bound_file(target_fid)
				target_sf := c.env.source_file(target_fid)
				if !isnil(target_bf) && !isnil(target_sf) && !target_bf.is_external_module()
					&& !target_sf.file_name.ends_with('.json') {
					c.error_at_node(ev.module_specifier, 2306, target_sf.file_name)
				}
			}
		}
	}
	if ev.export_clause != mem.nil_node_id && c.sf.kind(ev.export_clause) == .named_exports {
		for sp in c.sf.tree.list_slice(c.sf.tree.elements_of(ev.export_clause)) {
			is_type_only := ev.is_type_only || c.sf.tree.has_bit(sp, ast.nb_is_type_only)
			prop_name := c.sf.tree.get_node_field_row(sp, &ast.slot_property_name)
			local_name := c.sf.tree.name_of(sp)
			target_name := c.sf.tree.text_of(if prop_name != mem.nil_node_id {
				prop_name
			} else {
				local_name
			})
			if ev.module_specifier == mem.nil_node_id && target_name != '' {
				sym_id := c.resolve_name(sp, target_name, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
				if sym_id == nil_global_symbol_id {
					c.error_at_node(sp, 2304, target_name)
				} else if c.verbatim_module_syntax() && !is_type_only {
					rsym := c.resolve_alias(sym_id)
					sflags := c.env.get_symbol_compact(if rsym != nil_global_symbol_id {
						rsym
					} else {
						sym_id
					}).flags
					if (sflags & binder.sym_value) == 0 && (sflags & binder.sym_type) != 0 {
						c.error_at_node(sp, 1484, target_name)
					}
				}
			}
		}
	}
}

fn (mut c Checker) is_circular_import_export_alias(start_sym GlobalSymbolId) bool {
	if start_sym == nil_global_symbol_id {
		return false
	}
	mut visited := [32]GlobalSymbolId{}
	mut vlen := 0
	mut cur := start_sym
	prev_sf := c.sf
	prev_bf := c.bf
	prev_idx := c.file_idx
	defer {
		c.sf = prev_sf
		c.bf = prev_bf
		c.file_idx = prev_idx
		c.sync_cur_nr_fast()
	}
	for vlen < 32 && cur != nil_global_symbol_id {
		for i in 0 .. vlen {
			if visited[i] == cur {
				return cur == start_sym
			}
		}
		visited[vlen] = cur
		vlen++
		d0 := c.env.symbol_decl_first(cur) or { return false }
		dsf := c.env.source_file(d0.file_id)
		if isnil(dsf) || dsf.kind(d0.node) != .import_equals_declaration {
			return false
		}
		mref := dsf.tree.get_node_field_row(d0.node, &ast.slot_module_reference)
		if mref == mem.nil_node_id || dsf.kind(mref) != .external_module_reference {
			return false
		}
		ms := dsf.tree.expression_of(mref)
		if ms == mem.nil_node_id {
			return false
		}
		sp := strip_quotes(dsf.tree.literal_text(ms))
		tfid := c.env.resolve_import_node(dsf.file_id, ms, sp)
		if tfid == mem.nil_file_id {
			return false
		}
		t_idx := c.env.file_index(tfid)
		if t_idx < 0 || t_idx >= c.env.module_symbols.len {
			return false
		}
		mod_gid := c.env.module_symbols[t_idx]
		if mod_gid == nil_global_symbol_id {
			return false
		}
		eq_sym := c.env.get_export(mod_gid, c.intern_atom(binder.internal_symbol_name_export_equals)) or {
			return false
		}
		eq_d0 := c.env.symbol_decl_first(eq_sym) or { return false }
		eq_sf := c.env.source_file(eq_d0.file_id)
		if isnil(eq_sf) || eq_sf.kind(eq_d0.node) != .export_assignment {
			return false
		}
		eq_expr := binder.skip_parentheses(eq_sf, eq_sf.tree.expression_of(eq_d0.node))
		if eq_expr == mem.nil_node_id || eq_sf.kind(eq_expr) != .identifier {
			return false
		}
		eq_idx := c.env.file_index(eq_d0.file_id)
		if eq_idx < 0 {
			return false
		}
		c.file_idx = eq_idx
		c.sf = eq_sf
		c.bf = c.env.bound_files[eq_idx]
		c.sync_cur_nr_fast()
		cur = c.resolve_name(eq_expr, eq_sf.tree.identifier_text(eq_expr),
			binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
	}
	return false
}

@[noinline]
fn (mut c Checker) check_export_assignment(node mem.NodeId) {
	expr := c.sf.tree.expression_of(node)
	if expr == mem.nil_node_id {
		return
	}
	unwrapped := binder.skip_parentheses(c.sf, expr)
	if c.sf.kind(unwrapped) == .identifier {
		name := c.sf.tree.identifier_text(unwrapped)
		val_sym := c.resolve_name(unwrapped, name, binder.sym_value | binder.sym_namespace | binder.sym_alias)
		if val_sym != nil_global_symbol_id {
			if (c.env.symbol_flags(val_sym) & binder.sym_alias) != 0
				&& c.is_circular_import_export_alias(val_sym) {
				c.error_at_node(node, 2303, name)
				return
			}
			c.get_type_of_symbol(val_sym)
			return
		}
		type_sym := c.resolve_name(unwrapped, name, binder.sym_type)
		if type_sym != nil_global_symbol_id {
			// `export = InterfaceName;` or `export default InterfaceName;` is valid type-only export
			c.get_declared_type_of_symbol(type_sym)
			return
		}
	}
	c.check_expression(expr)
}

@[noinline]
fn (mut c Checker) check_if_statement(node mem.NodeId) {
	cond := c.sf.tree.expression_of(node)
	c.check_truthiness_of_condition(cond)
	c.check_expression(cond)
	then_s := c.sf.tree.get_node_field_row(node, &ast.slot_then_statement)
	else_s := c.sf.tree.get_node_field_row(node, &ast.slot_else_statement)
	c.check_source_element(then_s)
	if else_s != mem.nil_node_id {
		c.check_source_element(else_s)
	}
}

@[noinline]
fn (mut c Checker) check_for_statement(node mem.NodeId) {
	init := c.sf.tree.initializer_of(node)
	if init != mem.nil_node_id {
		if c.sf.kind(init) == .variable_declaration_list {
			for decl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(init, &ast.slot_declarations)) {
				c.check_variable_declaration(decl, false, false, false, false)
			}
		} else {
			c.check_expression(init)
		}
	}
	cond := c.sf.tree.get_node_field_row(node, &ast.slot_condition)
	if cond != mem.nil_node_id {
		c.check_truthiness_of_condition(cond)
		c.check_expression(cond)
	}
	incr := c.sf.tree.get_node_field_row(node, &ast.slot_incrementor)
	if incr != mem.nil_node_id {
		c.check_expression(incr)
	}
	c.check_source_element(c.sf.tree.get_node_field_row(node, &ast.slot_statement))
}

@[noinline]
fn (mut c Checker) check_for_of_iterator_arity(expr mem.NodeId, rhs_ty mem.TypeId, is_async bool) {
	if expr == mem.nil_node_id || rhs_ty == mem.nil_type_id || rhs_ty == c.store.error_type
		|| c.flow_depth != 0 || c.is_part_worker || c.suppress_errors || !c.can_emit_diag() {
		return
	}
	iter_sym_atom := if is_async { c.async_iter_atom } else { c.iter_atom }
	if iter_sym_atom == mem.empty_atom_id {
		return
	}
	if prop := c.get_property_of_type(rhs_ty, iter_sym_atom) {
		if (c.store.flags(prop.prop_type) & tf_any) != 0 {
			return
		}
		csigs := c.get_call_signatures_of_type(prop.prop_type)
		if csigs.len == 0 {
			return
		}
		mut has_zero := false
		for s in csigs {
			if c.store.get_sig(s).min_arg_count == 0 {
				has_zero = true
				break
			}
		}
		unsafe {
			csigs.free()
		}
		if !has_zero {
			code := if is_async { u32(2504) } else { u32(2488) }
			c.error_at_node(expr, code, c.type_to_string(rhs_ty))
		}
	}
}

@[noinline]
fn (mut c Checker) check_for_in_or_of_statement(node mem.NodeId, is_for_of bool) {
	init := c.sf.tree.initializer_of(node)
	expr := c.sf.tree.expression_of(node)
	rhs_ty := c.check_expression(expr)
	mut elem_ty := c.store.any_type
	if is_for_of {
		if (c.store.flags(rhs_ty) & tf_any) == 0 {
			is_await := c.sf.tree.get_node_field_row(node, &ast.slot_await_modifier) != mem.nil_node_id
			c.check_for_of_iterator_arity(expr, rhs_ty, is_await)
			elem_ty = c.get_iterated_type(rhs_ty)
			if is_await {
				elem_ty = c.unwrap_awaited_type(elem_ty)
				elem_ty = c.wrap_for_await_awaited_type(elem_ty)
			}
		}
	} else {
		elem_ty = c.store.string_type
	}
	if init != mem.nil_node_id {
		if c.sf.kind(init) == .variable_declaration_list {
			decls := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(init, &ast.slot_declarations))
			for di, decl in decls {
				name := c.sf.tree.name_of(decl)
				t_node := c.sf.tree.type_of(decl)
				if t_node != mem.nil_node_id {
					c.check_type_node_grammar_and_params(t_node)
					if di == 0 {
						c.error_at_node(decl, if is_for_of { u32(2483) } else { u32(2404) })
						continue
					}
					dt := c.get_type_from_type_node(t_node)
					c.check_type_assignable_to(elem_ty, dt, name)
				} else if binder.is_binding_pattern(c.sf, name) {
					c.check_binding_pattern(name, elem_ty)
				} else {
					c.set_resolved_type_for_decl(name, elem_ty)
				}
			}
		} else {
			unw_init := binder.skip_parentheses(c.sf, init)
			lhs_ty := if c.sf.kind(unw_init) == .identifier {
				sym := c.get_resolved_symbol(unw_init)
				if sym != nil_global_symbol_id {
					c.get_type_of_symbol(sym)
				} else {
					c.check_expression(init)
				}
			} else {
				c.check_expression(init)
			}
			c.check_type_assignable_to(elem_ty, lhs_ty, init)
		}
	}
	c.check_source_element(c.sf.tree.get_node_field_row(node, &ast.slot_statement))
}

@[noinline]
fn (mut c Checker) check_switch_statement(node mem.NodeId) {
	expr := c.sf.tree.expression_of(node)
	sw_ty := c.check_expression(expr)
	case_block := c.sf.tree.get_node_field_row(node, &ast.slot_case_block)
	if case_block == mem.nil_node_id {
		return
	}
	clauses := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(case_block, &ast.slot_clauses))
	for i, cl in clauses {
		if c.sf.kind(cl) == .case_clause {
			c_expr := c.sf.tree.expression_of(cl)
			if c_expr != mem.nil_node_id {
				c_ty := c.check_expression(c_expr)
				if !c.is_type_comparable_to(c_ty, sw_ty) && c.can_emit_diag() {
					c.error_at_node(c_expr, 2678, c.type_to_string(c_ty), c.type_to_string(sw_ty))
				}
			}
		}
		stmts := c.sf.tree.list_slice(c.sf.tree.statements_of(cl))
		for st in stmts {
			c.check_source_element(st)
		}
		// noFallthroughCasesInSwitch (TS7029)
		if c.env.options.no_fallthrough_cases_in_switch == .ts_true && stmts.len > 0
			&& i + 1 < clauses.len {
			fall_flow := c.bf.fallthrough_flow_of(cl)
			if fall_flow != mem.nil_flow_id
				&& (c.bf.get_flow(fall_flow).flags & binder.flow_unreachable) == 0 {
				c.error_at_node(cl, 7029)
			}
		}
	}
}

@[noinline]
fn (mut c Checker) check_try_statement(node mem.NodeId) {
	try_blk := c.sf.tree.get_node_field_row(node, &ast.slot_try_block)
	if try_blk != mem.nil_node_id {
		c.check_source_element(try_blk)
	}
	cc := c.sf.tree.get_node_field_row(node, &ast.slot_catch_clause)
	if cc != mem.nil_node_id {
		var_decl := c.sf.tree.get_node_field_row(cc, &ast.slot_variable_declaration)
		if var_decl != mem.nil_node_id {
			t_node := c.sf.tree.type_of(var_decl)
			name := c.sf.tree.name_of(var_decl)
			if t_node != mem.nil_node_id {
				ct := c.get_type_from_type_node(t_node)
				if (c.store.flags(ct) & (tf_any | tf_unknown)) == 0 {
					c.error_at_node(t_node, 1196)
				}
			} else {
				catch_ty := if c.use_unknown_in_catch_variables() {
					c.store.unknown_type
				} else {
					c.store.any_type
				}
				c.set_resolved_type_for_decl(name, catch_ty)
			}
		}
		blk := c.sf.tree.get_node_field_row(cc, &ast.slot_block)
		if blk != mem.nil_node_id {
			c.check_source_element(blk)
		}
	}
	fin := c.sf.tree.get_node_field_row(node, &ast.slot_finally_block)
	if fin != mem.nil_node_id {
		c.check_source_element(fin)
	}
}

@[noinline]
fn (mut c Checker) check_return_statement(node mem.NodeId) {
	expr := c.sf.tree.expression_of(node)
	fn_node := c.get_containing_function(node)
	mut expected_ret := mem.nil_type_id
	is_async := fn_node != mem.nil_node_id && binder.is_async_function(c.sf, fn_node)
	is_gen := fn_node != mem.nil_node_id
		&& c.sf.tree.get_node_field_row(fn_node, &ast.slot_asterisk_token) != mem.nil_node_id
	mut eff_ret_node := mem.nil_node_id
	if fn_node != mem.nil_node_id {
		ret_node := c.sf.tree.type_of(fn_node)
		eff_ret_node = if ret_node != mem.nil_node_id {
			ret_node
		} else if _unlikely_(c.sf.is_js()) {
			c.get_jsdoc_return_type_node(fn_node)
		} else {
			mem.nil_node_id
		}
		if eff_ret_node != mem.nil_node_id {
			expected_ret = c.get_type_from_type_node(eff_ret_node)
			if is_gen {
				expected_ret = c.unwrap_generator_return_type(expected_ret, is_async)
			} else if is_async {
				expected_ret = c.unwrap_awaited_type(expected_ret)
			}
		} else {
			fn_ctx := c.get_contextual_type_for_node(fn_node)
			if fn_ctx != mem.nil_type_id {
				expected_ret = c.get_contextual_sig_ret_for_fn(fn_ctx, fn_node)
				if expected_ret != mem.nil_type_id {
					if is_gen {
						expected_ret = c.unwrap_generator_return_type(expected_ret, is_async)
					} else if is_async {
						expected_ret = c.unwrap_awaited_type(expected_ret)
					}
				}
			}
		}
	}
	skip_inner_assign_check := fn_node != mem.nil_node_id
		&& eff_ret_node == mem.nil_node_id
		&& c.is_fn_rhs_of_assignment(fn_node)
	if expr != mem.nil_node_id {
		prev_ret_expr := c.in_return_expr
		c.in_return_expr = true
		mut ret_ty := if expected_ret != mem.nil_type_id {
			c.check_expression_with_contextual_type(expr, expected_ret)
		} else {
			c.check_expression(expr)
		}
		c.in_return_expr = prev_ret_expr
		if is_async {
			if c.is_non_promise_thenable(ret_ty) {
				err_fn := if fn_node != mem.nil_node_id
					&& c.sf.tree.name_of(fn_node) != mem.nil_node_id {
					c.sf.tree.name_of(fn_node)
				} else {
					node
				}
				c.error_at_node(err_fn, 1058)
			}
			ret_ty = c.unwrap_awaited_type(ret_ty)
		}
		if c.active_collect_fn != mem.nil_node_id && c.active_collect_fn == fn_node {
			c.collected_rets << if expected_ret != mem.nil_type_id {
				c.store.get_regular_type_of_literal_type(ret_ty)
			} else {
				c.get_widened_type(ret_ty)
			}
		}
		if expected_ret != mem.nil_type_id && (c.store.flags(expected_ret) & tf_void) == 0
			&& !skip_inner_assign_check {
			c.check_type_assignable_to(ret_ty, expected_ret, node)
		}
	} else {
		if c.active_collect_fn != mem.nil_node_id && c.active_collect_fn == fn_node {
			c.collected_rets << c.store.undefined_type
		}
		if expected_ret != mem.nil_type_id && !c.type_allows_empty_return(expected_ret)
			&& !skip_inner_assign_check {
			c.error_at_node(node, 2355)
		}
	}
}

fn (mut c Checker) is_fn_rhs_of_assignment(fn_node mem.NodeId) bool {
	if fn_node == mem.nil_node_id {
		return false
	}
	fk := c.sf.kind(fn_node)
	if fk != .function_expression && fk != .arrow_function {
		return false
	}
	mut cur := fn_node
	mut parent := c.sf.tree.parent(cur)
	for parent != mem.nil_node_id && c.sf.kind(parent) == .parenthesized_expression {
		cur = parent
		parent = c.sf.tree.parent(cur)
	}
	if parent == mem.nil_node_id || c.sf.kind(parent) != .binary_expression {
		return false
	}
	op := c.sf.kind(c.sf.tree.get_node_field_row(parent, &ast.slot_operator_token))
	if op != .equals_token || c.sf.tree.get_node_field_row(parent, &ast.slot_right) != cur {
		return false
	}
	left := c.sf.tree.get_node_field_row(parent, &ast.slot_left)
	return left != mem.nil_node_id && !c.is_evolving_variable_ident(left)
}

fn (mut c Checker) get_contextual_sig_ret_for_fn(fn_ctx mem.TypeId, fn_node mem.NodeId) mem.TypeId {
	sigs := c.get_call_signatures_of_type(fn_ctx)
	if sigs.len == 0 {
		return mem.nil_type_id
	}
	mut eff_sig_id := sigs[0]
	raw_sig := c.store.get_sig(eff_sig_id)
	if raw_sig.type_params_len > 0 {
		impl_tps := c.get_type_parameters_of_declaration(fn_node)
		if impl_tps.len == int(raw_sig.type_params_len) {
			ctx_tps := c.store.type_list_slice(raw_sig.type_params_start, raw_sig.type_params_len)
			eff_sig_id = c.instantiate_signature(eff_sig_id, c.store.create_type_mapper(ctx_tps,
				impl_tps))
		}
	}
	return c.get_sig_ret_type(eff_sig_id)
}

fn (c &Checker) type_allows_empty_return(ty mem.TypeId) bool {
	if (c.store.flags(ty) & (tf_void | tf_undefined | tf_any | tf_unknown)) != 0 {
		return true
	}
	if (c.store.flags(ty) & tf_union) != 0 {
		d := c.store.get(ty)
		for i in 0 .. d.scalar1 {
			m := c.store.type_list_at(d.scalar0 + i)
			if c.type_allows_empty_return(m) {
				return true
			}
		}
	}
	return false
}

fn (mut c Checker) report_implicit_any_binding_pattern(pattern mem.NodeId) {
	if pattern == mem.nil_node_id {
		return
	}
	pk := c.sf.kind(pattern)
	if pk == .object_binding_pattern || pk == .array_binding_pattern {
		for el in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(pattern, &ast.slot_elements)) {
			if c.sf.kind(el) == .binding_element {
				nm := c.sf.tree.name_of(el)
				if c.sf.kind(nm) == .identifier {
					txt := c.sf.tree.identifier_text(nm)
					if txt != '' {
						c.error_at_node(el, 7031, txt, 'any')
					}
				} else {
					c.report_implicit_any_binding_pattern(nm)
				}
			}
		}
	}
}

fn (c &Checker) has_return_with_expression(node mem.NodeId) bool {
	if node == mem.nil_node_id {
		return false
	}
	k := c.sf.kind(node)
	if k == .return_statement {
		return c.sf.tree.expression_of(node) != mem.nil_node_id
	}
	if ast.is_function_like_kind(k) {
		return false
	}
	if k == .block {
		for st in c.sf.tree.list_slice(c.sf.tree.statements_of(node)) {
			if c.has_return_with_expression(st) {
				return true
			}
		}
	} else if k == .if_statement {
		return c.has_return_with_expression(c.sf.tree.get_node_field_row(node, &ast.slot_then_statement))
			|| c.has_return_with_expression(c.sf.tree.get_node_field_row(node, &ast.slot_else_statement))
	} else if k == .try_statement {
		if c.has_return_with_expression(c.sf.tree.get_node_field_row(node, &ast.slot_try_block)) {
			return true
		}
		cc := c.sf.tree.get_node_field_row(node, &ast.slot_catch_clause)
		if cc != mem.nil_node_id
			&& c.has_return_with_expression(c.sf.tree.get_node_field_row(cc, &ast.slot_block)) {
			return true
		}
		return c.has_return_with_expression(c.sf.tree.get_node_field_row(node, &ast.slot_finally_block))
	} else if k == .for_statement || k == .for_in_statement || k == .for_of_statement
		|| k == .while_statement || k == .do_statement || k == .labeled_statement {
		return c.has_return_with_expression(c.sf.tree.get_node_field_row(node, &ast.slot_statement))
	} else if k == .switch_statement {
		cb := c.sf.tree.get_node_field_row(node, &ast.slot_case_block)
		if cb != mem.nil_node_id {
			for cl in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cb, &ast.slot_clauses)) {
				for st in c.sf.tree.list_slice(c.sf.tree.statements_of(cl)) {
					if c.has_return_with_expression(st) {
						return true
					}
				}
			}
		}
	}
	return false
}

// ── Shared helpers ────────────────────────────────────────────────────────────

fn (c &Checker) get_containing_function(node_in mem.NodeId) mem.NodeId {
	mut cur := c.sf.tree.parent(node_in)
	for cur != mem.nil_node_id {
		if ast.is_function_like_kind(c.sf.kind(cur)) {
			return cur
		}
		cur = c.sf.tree.parent(cur)
	}
	return mem.nil_node_id
}

fn (mut c Checker) get_property_name_text(name_node mem.NodeId) string {
	if name_node == mem.nil_node_id {
		return ''
	}
	k := c.sf.kind(name_node)
	if k == .identifier || k == .private_identifier {
		return c.sf.tree.identifier_text(name_node)
	}
	if k == .string_literal || k == .no_substitution_template_literal || k == .numeric_literal {
		return c.sf.tree.literal_text(name_node)
	}
	if k == .computed_property_name {
		expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(name_node))
		ek := c.sf.kind(expr)
		if ek == .string_literal || ek == .no_substitution_template_literal || ek == .numeric_literal {
			return c.sf.tree.literal_text(expr)
		}
		if ek == .property_access_expression {
			pv := c.sf.tree.as_property_access_expr(expr)
			if c.sf.kind(pv.expression) == .identifier
				&& c.sf.tree.identifier_text(pv.expression) == 'Symbol' {
				return '[Symbol.${c.sf.tree.text_of(pv.name)}]'
			}
		}
		if ek == .identifier || ek == .property_access_expression {
			sym_id := c.get_resolved_symbol(expr)
			if sym_id != nil_global_symbol_id {
				rsym := c.resolve_alias(sym_id)
				if rsym != nil_global_symbol_id {
					sym := c.env.get_symbol_compact(rsym)
					if sym.value_decl != mem.nil_node_id {
						dsf := c.env.source_file(sym.value_file)
						if !isnil(dsf) && dsf.kind(sym.value_decl) == .enum_member {
							et := c.get_declared_type_of_symbol(rsym)
							ed := c.store.get(et)
							if (ed.flags & tf_string_literal) != 0 {
								atom := if ed.scalar0 != 0 {
									mem.AtomId(ed.scalar0)
								} else if ed.type0 != mem.nil_type_id {
									mem.AtomId(c.store.get(ed.type0).scalar0)
								} else {
									mem.empty_atom_id
								}
								if atom != mem.empty_atom_id {
									return c.atom_text(atom)
								}
							}
							if (ed.flags & tf_number_literal) != 0 {
								base_ed := if ed.type0 != mem.nil_type_id {
									c.store.get(ed.type0)
								} else {
									ed
								}
								if base_ed.literal_kind == .number {
									nv := base_ed.f64_val()
									ni := int(nv)
									return if f64(ni) == nv {
										ni.str()
									} else {
										'${nv}'
									}
								}
							}
						}
						if !isnil(dsf) && dsf.kind(sym.value_decl) == .variable_declaration {
							vd := sym.value_decl
							vparent := dsf.tree.parent(vd)
							is_const := vparent != mem.nil_node_id
								&& (dsf.tree.flags(vparent) & ast.nf_const) != 0
							if is_const {
								init := dsf.tree.initializer_of(vd)
								if init != mem.nil_node_id {
									ik := dsf.kind(init)
									if ik == .string_literal || ik == .no_substitution_template_literal
										|| ik == .numeric_literal {
										return dsf.tree.literal_text(init)
									}
								}
								tn := dsf.tree.type_of(vd)
								if tn != mem.nil_node_id {
									tk := dsf.kind(tn)
									if tk == .literal_type {
										lit := dsf.tree.get_node_field_row(tn, &ast.slot_literal)
										if lit != mem.nil_node_id {
											lk := dsf.kind(lit)
											if lk == .string_literal
												|| lk == .no_substitution_template_literal
												|| lk == .numeric_literal {
												return dsf.tree.literal_text(lit)
											}
										}
									} else if tk == .type_operator {
										op := unsafe { ast.SyntaxKind(u16(dsf.tree.get_field_row(tn, &ast.slot_operator))) }
										if op == .unique_keyword {
											return '__usym_${rsym}'
										}
									}
								}
							}
						}
					}
				}
			}
		}
	}
	return ''
}

fn (c &Checker) is_isolated_decl_trivial_expr(expr mem.NodeId) bool {
	k := c.sf.kind(expr)
	return k == .string_literal || k == .numeric_literal || k == .big_int_literal
		|| k == .true_keyword || k == .false_keyword || k == .no_substitution_template_literal
		|| k == .as_expression || k == .satisfies_expression
}

fn (mut c Checker) set_resolved_type_for_decl(name_node mem.NodeId, ty mem.TypeId) {
	c.set_resolved_type_for_decl_guarded(name_node, ty, true)
}

fn (mut c Checker) set_resolved_type_for_decl_guarded(name_node mem.NodeId, ty mem.TypeId, allow_shared bool) {
	if name_node == mem.nil_node_id || ty == mem.nil_type_id {
		return
	}
	cyc0 := c.rules.cycle_seq
	dseq0 := c.def_cycle_seq
	lim0 := c.rules.limit_seq
	sym_id := c.get_resolved_symbol(name_node)
	if sym_id != nil_global_symbol_id {
		mut eff_ty := ty
		sym := c.env.get_symbol_compact(sym_id)
		if !c.resolving_symbols.contains(u64(sym_id))
			&& (c.store.flags(eff_ty) & (tf_object | tf_union)) == tf_object
			&& (sym.flags & binder.sym_variable) != 0 && sym.value_file == c.sf.file_id
			&& sym.value_decl != mem.nil_node_id
			&& c.sf.kind(sym.value_decl) == .variable_declaration
			&& c.sf.tree.type_of(sym.value_decl) == mem.nil_node_id {
			init_n := c.sf.tree.initializer_of(sym.value_decl)
			unw_init := if init_n != mem.nil_node_id {
				binder.skip_parentheses(c.sf, init_n)
			} else {
				mem.nil_node_id
			}
			mut init_sym_id := nil_global_symbol_id
			if unw_init != mem.nil_node_id {
				uk := c.sf.kind(unw_init)
				if uk == .arrow_function || uk == .function_expression
					|| uk == .object_literal_expression {
					init_sym_id = c.get_resolved_symbol(unw_init)
				}
			}
			if sym.first_export != 0
				|| (init_sym_id != nil_global_symbol_id && init_sym_id != sym_id
					&& c.env.get_symbol_compact(init_sym_id).first_export != 0) {
				c.resolving_symbols.set(u64(sym_id), u8(if c.active_fn_expr_nodes.len > 255 {
					255
				} else {
					c.active_fn_expr_nodes.len
				}))
				eff_ty = c.merge_expando_props_into_type(eff_ty, sym_id, init_sym_id)
				c.resolving_symbols.delete(u64(sym_id))
			}
		}
		mut links := c.symbol_links.get_or_default(u64(sym_id), SymbolLinks{})
		links.resolved_type = eff_ty
		c.symbol_links.set(u64(sym_id), links)
		if allow_shared && !isnil(c.shared_sym_types) && !c.is_part_worker
			&& !c.suppress_errors && !c.in_variance_probe
			&& int(sym_id) < c.shared_sym_types.len
			&& eff_ty != c.store.error_type && eff_ty != c.store.any_type
			&& eff_ty != c.store.resolving_type
			&& c.rules.cycle_seq == cyc0 && c.def_cycle_seq == dseq0
			&& c.rules.limit_seq == lim0
			&& c.resolving_symbols.count() == 0 && c.resolving_declared_symbols.count() == 0
			&& c.resolving_members.count() == 0 && sym.decl_len <= 1 {
			c.shared_sym_types.cas_slot(c.shared_sym_types.resolved_types, sym_id, u64(eff_ty))
		}
	}
}

@[noinline]
fn (mut c Checker) check_function_overloads_and_dups(node mem.NodeId, is_ambient bool) {
	fd := c.sf.tree.as_function_decl(node)
	if fd.name == mem.nil_node_id {
		return
	}
	sym_id := c.get_resolved_symbol(node)
	fn_name := c.sf.tree.identifier_text(fd.name)
	in_ambient := is_ambient || (binder.get_combined_node_flags(c.sf, node) & ast.nf_ambient) != 0
	if !in_ambient && fd.body == mem.nil_node_id && !c.sf.is_declaration_file {
		mut has_next_overload := false
		parent := c.sf.tree.parent(node)
		if parent != mem.nil_node_id {
			stmts := c.sf.tree.list_slice(c.sf.tree.statements_of(parent))
			for si, st in stmts {
				if st == node {
					if si + 1 < stmts.len && c.sf.kind(stmts[si + 1]) == .function_declaration {
						nf := c.sf.tree.as_function_decl(stmts[si + 1])
						if nf.name != mem.nil_node_id
							&& c.sf.tree.identifier_text(nf.name) == fn_name {
							has_next_overload = true
						}
					}
					break
				}
			}
		}
		if !has_next_overload {
			c.error_at_node(fd.name, 2391)
		}
	}
	if sym_id == nil_global_symbol_id {
		return
	}
	decl_cnt := c.env.symbol_decl_count(sym_id)
	if decl_cnt <= 1 {
		return
	}
	mut first_fn_in_file := mem.nil_node_id
	mut first_fn_pos := i32(0x7fffffff)
	mut body_count := 0
	mut first_body_node := mem.nil_node_id
	mut first_body_file := mem.nil_file_id
	for di in 0 .. decl_cnt {
		d := c.env.symbol_decl_at(sym_id, di) or { continue }
		dsf := c.env.source_file(d.file_id)
		if isnil(dsf) || dsf.kind(d.node) != .function_declaration {
			continue
		}
		if d.file_id == c.sf.file_id {
			dp := c.sf.pos(d.node)
			if first_fn_in_file == mem.nil_node_id || dp < first_fn_pos {
				first_fn_in_file = d.node
				first_fn_pos = dp
			}
		}
		if dsf.tree.body_of(d.node) != mem.nil_node_id {
			body_count++
			if first_body_node == mem.nil_node_id {
				first_body_node = d.node
				first_body_file = d.file_id
			}
		}
	}
	if node != first_fn_in_file {
		return
	}
	c.check_function_overload_ambient_agreement(sym_id, decl_cnt, first_fn_in_file, first_body_node,
		first_body_file)
	if body_count > 1 {
		for di in 0 .. decl_cnt {
			d := c.env.symbol_decl_at(sym_id, di) or { continue }
			if d.file_id == c.sf.file_id && c.sf.kind(d.node) == .function_declaration {
				dn := c.sf.tree.name_of(d.node)
				c.error_at_node(if dn != mem.nil_node_id { dn } else { d.node }, 2393)
			}
		}
		return
	}
	if body_count == 1 && first_body_file == c.sf.file_id && first_body_node != mem.nil_node_id {
		impl_sig := c.get_signature_from_declaration(first_body_node)
		for di in 0 .. decl_cnt {
			d := c.env.symbol_decl_at(sym_id, di) or { continue }
			if d.file_id == c.sf.file_id && d.node != first_body_node
				&& c.sf.kind(d.node) == .function_declaration {
				if c.sf.tree.body_of(d.node) == mem.nil_node_id {
					ov_sig := c.get_signature_from_declaration(d.node)
					if !c.is_overload_compatible_with_impl(ov_sig, impl_sig) {
						c.error_at_node(d.node, 2394)
						break
					}
				}
			}
		}
	}
}

@[noinline]
fn (mut c Checker) check_missing_method_impl_at(m mem.NodeId, members []mem.NodeId, is_m_static bool) {
	mn := c.sf.tree.name_of(m)
	m_name := c.get_property_name_text(mn)
	if m_name == '' {
		return
	}
	mut has_next := false
	for mi, cur in members {
		if cur == m {
			if mi + 1 < members.len {
				nxt := members[mi + 1]
				if c.sf.kind(nxt) == .method_declaration {
					nxt_static := (c.sf.tree.modifier_flags_of(nxt) & ast.mf_static) != 0
					if nxt_static == is_m_static
						&& c.get_property_name_text(c.sf.tree.name_of(nxt)) == m_name {
						has_next = true
					}
				}
			}
			break
		}
	}
	if !has_next {
		err_node := if mn != mem.nil_node_id { mn } else { m }
		c.error_at_node(err_node, 2391)
	}
}

fn (mut c Checker) report_dup_class_prop_errors(members []mem.NodeId, target_name string, is_static bool) {
	for m in members {
		mk := c.sf.kind(m)
		if mk == .constructor {
			if !is_static {
				for p in c.sf.tree.list_slice(c.sf.tree.parameters_of(m)) {
					p_mods := c.sf.tree.modifier_flags_of(p)
					if (p_mods & (ast.mf_public | ast.mf_private | ast.mf_protected | ast.mf_readonly)) != 0 {
						pn := c.sf.tree.name_of(p)
						if pn != mem.nil_node_id && !binder.is_binding_pattern(c.sf, pn)
							&& c.get_property_name_text(pn) == target_name {
							c.error_at_node(pn, 2300, target_name)
						}
					}
				}
			}
			continue
		}
		if (c.sf.tree.modifier_flags_of(m) & ast.mf_static) != 0 != is_static {
			continue
		}
		if mk in [.property_declaration, .get_accessor, .set_accessor] {
			mn := c.sf.tree.name_of(m)
			if mn != mem.nil_node_id && c.get_property_name_text(mn) == target_name {
				c.error_at_node(mn, 2300, target_name)
			}
		}
	}
}

@[noinline]
fn (mut c Checker) check_class_duplicate_members(node mem.NodeId, members []mem.NodeId) {
	if members.len == 0 {
		return
	}
	if members.len == 1 && c.sf.kind(members[0]) != .constructor {
		return
	}
	mut inst_state := map[string]u8{}
	mut stat_state := map[string]u8{}
	mut first_inst_ty := map[string]mem.TypeId{}
	mut first_stat_ty := map[string]mem.TypeId{}
	mut inst_method_bodies := map[string]int{}
	mut stat_method_bodies := map[string]int{}

	for m in members {
		mk := c.sf.kind(m)
		is_static := (c.sf.tree.modifier_flags_of(m) & ast.mf_static) != 0
		if mk == .constructor {
			for p in c.sf.tree.list_slice(c.sf.tree.parameters_of(m)) {
				p_mods := c.sf.tree.modifier_flags_of(p)
				if (p_mods & (ast.mf_public | ast.mf_private | ast.mf_protected | ast.mf_readonly)) != 0 {
					pn := c.sf.tree.name_of(p)
					if pn != mem.nil_node_id && !binder.is_binding_pattern(c.sf, pn) {
						pname := c.get_property_name_text(pn)
						if pname != '' {
							st := inst_state[pname]
							if st == 0 {
								inst_state[pname] = 1
								ptn := c.sf.tree.type_of(p)
								first_inst_ty[pname] = if ptn != mem.nil_node_id {
									c.get_type_from_type_node(ptn)
								} else {
									c.store.any_type
								}
							} else if st == 1 || st == 2 {
								c.report_dup_class_prop_errors(members, pname, false)
								inst_state[pname] = 3
							}
						}
					}
				}
			}
			continue
		}
		if mk == .method_declaration {
			if c.sf.tree.body_of(m) != mem.nil_node_id {
				mn := c.sf.tree.name_of(m)
				mname := c.get_property_name_text(mn)
				if mname != '' {
					if is_static {
						stat_method_bodies[mname] = stat_method_bodies[mname] + 1
					} else {
						inst_method_bodies[mname] = inst_method_bodies[mname] + 1
					}
				}
			}
			continue
		}
		mut prop_or_acc := u8(0)
		if mk == .property_declaration {
			prop_or_acc = 1
		} else if mk == .get_accessor || mk == .set_accessor {
			prop_or_acc = 2
		}
		if prop_or_acc == 0 {
			continue
		}
		mn := c.sf.tree.name_of(m)
		pname := c.get_property_name_text(mn)
		if pname == '' {
			continue
		}
		mut st := if is_static { stat_state[pname] } else { inst_state[pname] }
		if st == 0 {
			if is_static {
				stat_state[pname] = prop_or_acc
				first_stat_ty[pname] = c.get_member_declared_or_inferred_type(m)
			} else {
				inst_state[pname] = prop_or_acc
				first_inst_ty[pname] = c.get_member_declared_or_inferred_type(m)
			}
		} else {
			if st == 1 || (st == 2 && prop_or_acc != 2) {
				c.report_dup_class_prop_errors(members, pname, is_static)
				if is_static {
					stat_state[pname] = 3
				} else {
					inst_state[pname] = 3
				}
			}
			if mk == .property_declaration {
				fty := if is_static { first_stat_ty[pname] } else { first_inst_ty[pname] }
				sty := c.get_member_declared_or_inferred_type(m)
				if fty != mem.nil_type_id && sty != mem.nil_type_id && fty != c.store.error_type
					&& sty != c.store.error_type && !c.is_type_identical_to(fty, sty) {
					c.error_at_node(mn, 2717, pname, c.type_to_string(fty), c.type_to_string(sty))
				}
			} else if st == 2 && prop_or_acc == 2 {
				c.check_class_accessor_pair_visibility(members, m, pname, is_static)
			}
		}
	}
	for m in members {
		if c.sf.kind(m) == .method_declaration {
			is_static := (c.sf.tree.modifier_flags_of(m) & ast.mf_static) != 0
			mn := c.sf.tree.name_of(m)
			mname := c.get_property_name_text(mn)
			if mname != '' {
				cnt := if is_static { stat_method_bodies[mname] } else { inst_method_bodies[mname] }
				if cnt > 1 {
					c.error_at_node(if mn != mem.nil_node_id { mn } else { m }, 2393)
				}
			}
		}
	}
	_ = node
	unsafe {
		inst_state.free()
		stat_state.free()
		first_inst_ty.free()
		first_stat_ty.free()
		inst_method_bodies.free()
		stat_method_bodies.free()
	}
}

fn (mut c Checker) get_member_declared_or_inferred_type(m mem.NodeId) mem.TypeId {
	ty := c.get_type_of_property_or_accessor_decl(m)
	if ty != mem.nil_type_id {
		return ty
	}
	return c.store.any_type
}

@[noinline]
fn (mut c Checker) check_interface_duplicate_members(members []mem.NodeId) {
	if members.len <= 1 {
		return
	}
	mut prop_cnt := 0
	for m in members {
		if c.sf.kind(m) == .property_signature {
			prop_cnt++
			if prop_cnt >= 2 {
				break
			}
		}
	}
	if prop_cnt < 2 {
		return
	}
	mut seen := map[string]int{}
	for m in members {
		if c.sf.kind(m) == .property_signature {
			pname := c.get_property_name_text(c.sf.tree.name_of(m))
			if pname != '' {
				seen[pname] = seen[pname] + 1
			}
		}
	}
	for m in members {
		if c.sf.kind(m) == .property_signature {
			mn := c.sf.tree.name_of(m)
			pname := c.get_property_name_text(mn)
			if pname != '' && seen[pname] > 1 {
				c.error_at_node(mn, 2300, pname)
			}
		}
	}
	unsafe {
		seen.free()
	}
}

@[noinline]
fn (mut c Checker) report_member_assignability_error(mn mem.NodeId, mtxt string, derived_name string, base_name string, src_ty mem.TypeId, tgt_ty mem.TypeId) {
	if !c.can_emit_diag() {
		return
	}
	prev_diags := c.file_diagnostics.len
	c.check_type_assignable_to(src_ty, tgt_ty, mn)
	if c.file_diagnostics.len > prev_diags {
		mut sub_chain := []diag.Diagnostic{cap: c.file_diagnostics.len - prev_diags}
		for di in prev_diags .. c.file_diagnostics.len {
			sub_chain << c.file_diagnostics[di]
		}
		unsafe {
			c.file_diagnostics.len = prev_diags
		}
		r := binder.get_error_range_for_node_cached(c.sf, mn, mut c.err_text_cache)
		dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
		mut top := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, 2416,
			mtxt, derived_name, base_name)
		top.message_chain = sub_chain
		c.file_diagnostics << top
	} else {
		c.error_at_node(mn, 2416, mtxt, derived_name, base_name)
	}
}

fn (mut c Checker) get_implements_this_mapper(imp_ty mem.TypeId, instance_ty mem.TypeId) (mem.TypeId, mem.TypeId, MapperId) {
	imp_d := c.store.types.get_unchecked(u32(imp_ty))
	if imp_d.kind == .type_reference && imp_d.type0 != mem.nil_type_id {
		if base_this := c.get_this_type_if_present(imp_d.type0) {
			if base_this != instance_ty {
				tp_list := c.get_type_parameters_of_type(imp_d.type0)
				raw_args := c.store.type_list_slice(imp_d.scalar0, imp_d.scalar1)
				base_raw := if raw_args.len > tp_list.len {
					raw_args[..tp_list.len]
				} else {
					raw_args
				}
				eff_args := c.pad_type_arguments_with_defaults(tp_list, base_raw)
				mut tps := []mem.TypeId{cap: tp_list.len + 1}
				mut args := []mem.TypeId{cap: tp_list.len + 1}
				for i in 0 .. tp_list.len {
					tps << tp_list[i]
					args << eff_args[i]
				}
				tps << base_this
				args << instance_ty
				mapper := c.store.create_type_mapper(tps, args)
				unsafe {
					if eff_args.data != base_raw.data {
						eff_args.free()
					}
					tps.free()
					args.free()
				}
				return imp_d.type0, base_this, mapper
			}
		}
	}
	return mem.nil_type_id, mem.nil_type_id, nil_mapper_id
}

fn (mut c Checker) report_implements_member_errors(members []mem.NodeId, instance_ty mem.TypeId, imp_ty mem.TypeId) bool {
	if c.sf.is_declaration_file {
		return false
	}
	mut base_this := mem.nil_type_id
	if t := c.get_this_type_if_present(imp_ty) {
		base_this = t
	}
	bp_this_target := if base_this != mem.nil_type_id && base_this != instance_ty {
		instance_ty
	} else {
		mem.nil_type_id
	}
	mut this_mapper := nil_mapper_id
	mut ref_mapper_init := false
	mut ref_decl := mem.nil_type_id
	mut ref_base_this := mem.nil_type_id
	mut ref_mapper := nil_mapper_id
	mut derived_name := ''
	mut base_name := ''
	mut issued := false
	for m in members {
		mk := c.sf.kind(m)
		m_mods := c.sf.tree.modifier_flags_of(m)
		if (m_mods & ast.mf_static) != 0 || mk == .constructor
			|| mk == .class_static_block_declaration || mk == .index_signature
			|| mk == .semicolon_class_element {
			continue
		}
		mn := c.sf.tree.name_of(m)
		if mn == mem.nil_node_id || c.sf.kind(mn) == .private_identifier {
			continue
		}
		mtxt := c.get_property_name_text(mn)
		if mtxt == '' {
			continue
		}
		atom := c.intern_atom(mtxt)
		if bp := c.get_property_of_type_ex(imp_ty, atom, bp_this_target) {
			if dp := c.get_property_of_type(instance_ty, atom) {
				if !bp.is_private() && !dp.is_private() && bp.is_protected() == dp.is_protected() {
					if !ref_mapper_init {
						ref_mapper_init = true
						ref_decl, ref_base_this, ref_mapper = c.get_implements_this_mapper(imp_ty,
							instance_ty)
					}
					mut bp_ty := bp.prop_type
					if ref_mapper != nil_mapper_id {
						if raw_bp := c.get_property_of_type_ex(ref_decl, atom, ref_base_this) {
							bp_ty = c.instantiate_type(raw_bp.prop_type, ref_mapper)
						}
					} else if bp_this_target != mem.nil_type_id
						&& (c.in_progress_props.len > 0 || c.resolving_tr_props_len > 0)
						&& (c.store.get_tp_var_bits(bp.prop_type) & 3) != 1 {
						if this_mapper == nil_mapper_id {
							this_mapper = c.store.create_simple_type_mapper(base_this,
								instance_ty)
						}
						bp_ty = c.instantiate_type(bp.prop_type, this_mapper)
					}
					if !c.is_type_assignable_to(dp.prop_type, bp_ty) {
						if derived_name == '' {
							derived_name = c.type_to_string(instance_ty)
							base_name = c.type_to_string(imp_ty)
						}
						c.report_member_assignability_error(mn, mtxt, derived_name, base_name,
							dp.prop_type, bp_ty)
						issued = true
					}
				}
			}
		}
	}
	return issued
}

fn (mut c Checker) check_class_heritage_and_overrides(node mem.NodeId, cd ast.ClassDeclView, members []mem.NodeId, base_type mem.TypeId, instance_ty mem.TypeId, static_ty mem.TypeId, is_abstract bool) {
	if base_type == mem.nil_type_id
		|| (c.store.flags(base_type) & (tf_any | tf_null | tf_undefined | tf_void | tf_never | tf_unknown | tf_string_like | tf_number_like | tf_big_int_like | tf_boolean_like | tf_es_symbol_like)) != 0 {
		return
	}
	brm := c.resolve_structured_type_members(base_type)
	mut base_name := ''
	mut has_base_name := false
	derived_name := if cd.name != mem.nil_node_id {
		c.sf.tree.text_of(cd.name)
	} else {
		'class'
	}
	if !is_abstract && !c.sf.is_declaration_file
		&& !binder.has_syntactic_modifier(c.sf, node, ast.mf_ambient) {
		for bpi in 0 .. brm.props_len {
			bp := c.store.prop_at(brm.props_start + bpi)
			if !bp.is_abstract() {
				continue
			}
			pname := c.atom_text(bp.name_atom)
			mut implemented := false
			for m in members {
				if (c.sf.tree.modifier_flags_of(m) & ast.mf_static) != 0 {
					continue
				}
				if c.sf.kind(m) == .method_declaration && c.sf.tree.body_of(m) == mem.nil_node_id {
					continue
				}
				mn := c.sf.tree.name_of(m)
				if mn != mem.nil_node_id && c.get_property_name_text(mn) == pname {
					implemented = true
					break
				}
			}
			if !implemented {
				if !has_base_name {
					base_name = c.type_to_string(base_type)
					has_base_name = true
				}
				err_n := if cd.name != mem.nil_node_id { cd.name } else { node }
				c.error_at_node(err_n, 2515, derived_name, pname, base_name)
			}
		}
	}
	if instance_ty == mem.nil_type_id || c.sf.is_declaration_file {
		return
	}
	mut issued_member_error := false
	for m in members {
		mk := c.sf.kind(m)
		m_mods := c.sf.tree.modifier_flags_of(m)
		if (m_mods & ast.mf_static) != 0 || mk == .constructor
			|| mk == .class_static_block_declaration || mk == .index_signature
			|| mk == .semicolon_class_element {
			continue
		}
		mn := c.sf.tree.name_of(m)
		if mn == mem.nil_node_id || c.sf.kind(mn) == .private_identifier {
			continue
		}
		mtxt := c.get_property_name_text(mn)
		if mtxt == '' {
			continue
		}
		atom := c.intern_atom(mtxt)
		if bp := c.get_property_of_type(base_type, atom) {
			if dp := c.get_property_of_type(instance_ty, atom) {
				if !bp.is_private() && !dp.is_private() && bp.is_protected() == dp.is_protected() {
					if !c.is_type_assignable_to(dp.prop_type, bp.prop_type) {
						if !has_base_name {
							base_name = c.type_to_string(base_type)
							has_base_name = true
						}
						c.report_member_assignability_error(mn, mtxt, derived_name, base_name,
							dp.prop_type, bp.prop_type)
						issued_member_error = true
					}
				}
				// Check kind override incompatibilities (TS2423 / TS2610 / TS2611)
				if !bp.is_private() && !dp.is_private() && !bp.is_abstract() {
					mut skip_dup_set := false
					if mk == .set_accessor {
						for m2 in members {
							if m2 != m && c.sf.kind(m2) == .get_accessor
								&& (c.sf.tree.modifier_flags_of(m2) & ast.mf_static) == 0
								&& c.get_property_name_text(c.sf.tree.name_of(m2)) == mtxt {
								skip_dup_set = true
								break
							}
						}
					}
					if !skip_dup_set {
						base_kind := c.find_base_class_member_kind(base_type, mtxt)
						if base_kind == ast.SyntaxKind.method_declaration
							&& (mk == .get_accessor || mk == .set_accessor) {
							if !has_base_name {
								base_name = c.type_to_string(base_type)
								has_base_name = true
							}
							c.error_at_node(mn, 2423, base_name, mtxt, derived_name)
						} else if (base_kind == ast.SyntaxKind.get_accessor
							|| base_kind == ast.SyntaxKind.set_accessor)
							&& mk == .property_declaration {
							if !has_base_name {
								base_name = c.type_to_string(base_type)
								has_base_name = true
							}
							c.error_at_node(mn, 2610, mtxt, base_name, derived_name)
						} else if base_kind == ast.SyntaxKind.property_declaration
							&& (mk == .get_accessor || mk == .set_accessor) {
							if !has_base_name {
								base_name = c.type_to_string(base_type)
								has_base_name = true
							}
							c.error_at_node(mn, 2611, mtxt, base_name, derived_name)
						}
					}
				}
			}
		}
	}
	err_n := if cd.name != mem.nil_node_id { cd.name } else { node }
	mut instance_ok := !issued_member_error
	if !issued_member_error && (c.store.flags(instance_ty) & tf_any) == 0
		&& instance_ty != c.store.error_type && base_type != c.store.error_type {
		if c.has_incompatible_class_member_visibility(members, base_type, instance_ty) {
			instance_ok = false
			if !has_base_name {
				base_name = c.type_to_string(base_type)
				has_base_name = true
			}
			c.emit_class_visibility_error(err_n, members, base_type, instance_ty,
				derived_name, base_name)
		} else if !c.is_instance_assignable_to_base_with_this(instance_ty, base_type) {
			// Skip false-positive TS2415 when derived only widens protected -> public
			if !c.only_widened_protected_to_public(members, base_type, instance_ty) {
				instance_ok = false
				if !has_base_name {
					base_name = c.type_to_string(base_type)
					has_base_name = true
				}
				c.emit_heritage_assignability_error(err_n, 2415, instance_ty, base_type,
					derived_name, base_name)
			}
		}
	}
	if instance_ok && static_ty != mem.nil_type_id {
		base_sym := c.store.get(base_type).symbol
		derived_sym := c.get_resolved_symbol(node)
		if base_sym != nil_global_symbol_id {
			static_base_ty := c.get_type_of_symbol(base_sym)
			if static_base_ty != mem.nil_type_id && static_base_ty != c.store.error_type
				&& (c.store.flags(static_base_ty) & tf_any) == 0 {
				c.check_class_static_side(static_ty, static_base_ty, derived_sym, base_sym,
					members, derived_name, err_n)
			}
		}
	}
}

fn (mut c Checker) is_instance_assignable_to_base_with_this(instance_ty mem.TypeId, base_type mem.TypeId) bool {
	bd := c.store.get(base_type)
	if (bd.flags & tf_intersection) != 0 && bd.symbol == nil_global_symbol_id {
		return true
	}
	if c.is_type_assignable_to(instance_ty, base_type) {
		return true
	}
	if b_this := c.get_this_type_if_present(base_type) {
		b_with_this := c.instantiate_type(base_type, c.store.create_simple_type_mapper(b_this,
			instance_ty))
		if b_with_this != mem.nil_type_id && c.is_type_assignable_to(instance_ty, b_with_this) {
			return true
		}
	}
	return false
}

fn (mut c Checker) find_base_class_member_kind(base_type mem.TypeId, mtxt string) ast.SyntaxKind {
	mut cur_sym := c.store.get(base_type).symbol
	for depth := 0; depth < 16 && cur_sym != nil_global_symbol_id; depth++ {
		decl_cnt := c.env.symbol_decl_count(cur_sym)
		mut next_base_sym := nil_global_symbol_id
		for di in 0 .. decl_cnt {
			d := c.env.symbol_decl_at(cur_sym, di) or { continue }
			dsf := c.env.source_file(d.file_id)
			if isnil(dsf) || dsf.kind(d.node) !in [.class_declaration, .class_expression] {
				continue
			}
			prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
			dcd := c.sf.tree.as_class_decl(d.node)
			dmembers := c.sf.tree.list_slice(dcd.members)
			for bm in dmembers {
				bmk := c.sf.kind(bm)
				if (c.sf.tree.modifier_flags_of(bm) & ast.mf_static) != 0 || bmk == .constructor
					|| bmk == .class_static_block_declaration || bmk == .index_signature
					|| bmk == .semicolon_class_element {
					continue
				}
				bmn := c.sf.tree.name_of(bm)
				if bmn != mem.nil_node_id && c.get_property_name_text(bmn) == mtxt {
					c.restore_file(prev_sf, prev_bf, prev_idx)
					return bmk
				}
			}
			for cl in c.sf.tree.list_slice(dcd.heritage_clauses) {
				tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
				if tok == .extends_keyword {
					for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
						bty := c.get_type_from_heritage_clause_element(ht)
						if bty != mem.nil_type_id {
							next_base_sym = c.store.get(bty).symbol
							break
						}
					}
				}
			}
			c.restore_file(prev_sf, prev_bf, prev_idx)
		}
		cur_sym = next_base_sym
	}
	return ast.SyntaxKind.unknown
}

fn (mut c Checker) has_base_private_computed_member(base_type mem.TypeId, expr_sym GlobalSymbolId) bool {
	if expr_sym == nil_global_symbol_id {
		return false
	}
	mut cur_sym := c.store.get(base_type).symbol
	for depth := 0; depth < 16 && cur_sym != nil_global_symbol_id; depth++ {
		decl_cnt := c.env.symbol_decl_count(cur_sym)
		mut next_base_sym := nil_global_symbol_id
		for di in 0 .. decl_cnt {
			d := c.env.symbol_decl_at(cur_sym, di) or { continue }
			dsf := c.env.source_file(d.file_id)
			if isnil(dsf) || dsf.kind(d.node) !in [.class_declaration, .class_expression] {
				continue
			}
			prev_sf, prev_bf, prev_idx := c.enter_file(d.file_id)
			dcd := c.sf.tree.as_class_decl(d.node)
			dmembers := c.sf.tree.list_slice(dcd.members)
			for bm in dmembers {
				b_mods := c.sf.tree.modifier_flags_of(bm)
				if (b_mods & ast.mf_static) == 0 && (b_mods & ast.mf_private) != 0 {
					bmn := c.sf.tree.name_of(bm)
					if bmn != mem.nil_node_id && c.sf.kind(bmn) == .computed_property_name {
						bexpr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(bmn))
						bsym := c.resolve_alias(c.get_resolved_symbol(bexpr))
						if bsym == expr_sym {
							c.restore_file(prev_sf, prev_bf, prev_idx)
							return true
						}
					}
				}
			}
			for cl in c.sf.tree.list_slice(dcd.heritage_clauses) {
				tok := unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(cl, &ast.slot_token))) }
				if tok == .extends_keyword {
					for ht in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(cl, &ast.slot_types)) {
						bty := c.get_type_from_heritage_clause_element(ht)
						if bty != mem.nil_type_id {
							next_base_sym = c.store.get(bty).symbol
							break
						}
					}
				}
			}
			c.restore_file(prev_sf, prev_bf, prev_idx)
		}
		cur_sym = next_base_sym
	}
	return false
}

fn (mut c Checker) has_incompatible_class_member_visibility(members []mem.NodeId, base_type mem.TypeId, instance_ty mem.TypeId) bool {
	for m in members {
		mk := c.sf.kind(m)
		m_mods := c.sf.tree.modifier_flags_of(m)
		if (m_mods & ast.mf_static) != 0 || mk == .constructor
			|| mk == .class_static_block_declaration || mk == .index_signature
			|| mk == .semicolon_class_element {
			continue
		}
		mn := c.sf.tree.name_of(m)
		if mn == mem.nil_node_id || c.sf.kind(mn) == .private_identifier {
			continue
		}
		if (m_mods & ast.mf_private) != 0 && c.sf.kind(mn) == .computed_property_name {
			expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(mn))
			esym := c.resolve_alias(c.get_resolved_symbol(expr))
			if c.has_base_private_computed_member(base_type, esym) {
				return true
			}
		}
		mtxt := c.get_property_name_text(mn)
		if mtxt == '' {
			continue
		}
		atom := c.intern_atom(mtxt)
		if bp := c.get_property_of_type(base_type, atom) {
			if dp := c.get_property_of_type(instance_ty, atom) {
				if dp.is_private() {
					return true
				}
				if dp.is_protected() && !bp.is_protected() && !bp.is_private() {
					return true
				}
				if bp.is_private() {
					return true
				}
			}
		}
	}
	return false
}

fn (mut c Checker) only_widened_protected_to_public(members []mem.NodeId, base_type mem.TypeId, instance_ty mem.TypeId) bool {
	mut saw_widened := false
	for m in members {
		mk := c.sf.kind(m)
		m_mods := c.sf.tree.modifier_flags_of(m)
		if (m_mods & ast.mf_static) != 0 || mk == .constructor
			|| mk == .class_static_block_declaration || mk == .index_signature
			|| mk == .semicolon_class_element {
			continue
		}
		mn := c.sf.tree.name_of(m)
		if mn == mem.nil_node_id || c.sf.kind(mn) == .private_identifier {
			continue
		}
		mtxt := c.get_property_name_text(mn)
		if mtxt == '' {
			continue
		}
		atom := c.intern_atom(mtxt)
		if bp := c.get_property_of_type(base_type, atom) {
			if dp := c.get_property_of_type(instance_ty, atom) {
				if bp.is_protected() && !dp.is_protected() && !dp.is_private() {
					if !c.is_type_assignable_to(dp.prop_type, bp.prop_type) {
						return false
					}
					saw_widened = true
				}
			}
		}
	}
	if !saw_widened {
		return false
	}
	brm := c.resolve_structured_type_members(base_type)
	for bpi in 0 .. brm.props_len {
		bp := c.store.prop_at(brm.props_start + bpi)
		if dp := c.get_property_of_type(instance_ty, bp.name_atom) {
			if bp.is_protected() && !dp.is_protected() && !dp.is_private() {
				if !c.is_type_assignable_to(dp.prop_type, bp.prop_type) {
					return false
				}
				continue
			}
			if bp.is_private() || dp.is_private() || bp.is_protected() != dp.is_protected() {
				return false
			}
			if !c.is_type_assignable_to(dp.prop_type, bp.prop_type) {
				return false
			}
		} else if !bp.is_optional() {
			return false
		}
	}
	return true
}

@[noinline]
fn (mut c Checker) check_class_static_side(static_ty mem.TypeId, static_base_ty mem.TypeId, derived_sym GlobalSymbolId, base_sym GlobalSymbolId, members []mem.NodeId, derived_name string, err_n mem.NodeId) {
	bname := if base_sym != nil_global_symbol_id {
		c.atom_text(c.env.get_symbol_compact(base_sym).name_atom)
	} else {
		''
	}
	src_str := 'typeof ${derived_name}'
	tgt_str := if bname != '' { 'typeof ${bname}' } else { c.type_to_string(static_base_ty) }
	sbm := c.resolve_structured_type_members(static_base_ty)
	for bpi in 0 .. sbm.props_len {
		bp := c.store.prop_at(sbm.props_start + bpi)
		pname := c.atom_text(bp.name_atom)
		if pname == 'prototype' {
			continue
		}
		dn := c.store.prop_decl_node(bp)
		if dn != mem.nil_node_id && pname.starts_with('#') {
			df := bp.decl_file()
			dsf := if df == c.sf.file_id { c.sf } else { c.env.source_file(df) }
			if !isnil(dsf) && binder.is_private_identifier_class_element_declaration(dsf, dn) {
				continue
			}
		}
		mut has_derived_static := false
		for m in members {
			if (c.sf.tree.modifier_flags_of(m) & ast.mf_static) != 0 {
				mn := c.sf.tree.name_of(m)
				if mn != mem.nil_node_id && c.get_property_name_text(mn) == pname {
					has_derived_static = true
					break
				}
			}
		}
		if !has_derived_static {
			continue
		}
		if dp := c.get_property_of_type(static_ty, bp.name_atom) {
			if bp.is_private() && dp.is_private() && (bp.decl_file() != dp.decl_file()
				|| c.store.prop_decl_node(bp) != c.store.prop_decl_node(dp)) {
				c.emit_chained_diag(err_n, 2417, [src_str, tgt_str], 2442, [pname])
				return
			}
			if bp.is_private() != dp.is_private() {
				if dp.is_private() {
					c.emit_chained_diag(err_n, 2417, [src_str, tgt_str], 2325, [pname, src_str,
						tgt_str])
				} else {
					c.emit_chained_diag(err_n, 2417, [src_str, tgt_str], 2325, [pname, tgt_str,
						src_str])
				}
				return
			}
			if bp.is_protected() != dp.is_protected() {
				if dp.is_protected() {
					c.emit_chained_diag(err_n, 2417, [src_str, tgt_str], 2444, [pname, src_str,
						tgt_str])
				}
				return
			}
			if !c.is_type_assignable_to(dp.prop_type, bp.prop_type) {
				c.emit_prop_incompat_chain(err_n, 2417, src_str, tgt_str, pname, dp.prop_type,
					bp.prop_type)
				return
			}
		} else if !bp.is_optional() {
			c.emit_chained_diag(err_n, 2417, [src_str, tgt_str], 2741, [pname, src_str, tgt_str])
			return
		}
	}
	if base_sym != nil_global_symbol_id && derived_sym != nil_global_symbol_id {
		mut eid := c.env.symbols[base_sym].first_export
		for eid != 0 {
			edge := unsafe { c.env.child_edges.get(eid) }
			if (c.env.symbol_flags(edge.target) & binder.sym_value_module) == 0 {
				eid = edge.next
				continue
			}
			pname := c.atom_text(edge.name_atom)
			if dexp := c.env.get_export(derived_sym, edge.name_atom) {
				bexp_ty := c.get_type_of_symbol(edge.target)
				dexp_ty := c.get_type_of_symbol(dexp)
				if !c.is_type_assignable_to(dexp_ty, bexp_ty) {
					s_disp := 'typeof ${derived_name}.${pname}'
					t_disp := if bname != '' {
						'typeof ${bname}.${pname}'
					} else {
						c.type_to_string(bexp_ty)
					}
					c.emit_prop_incompat_chain_ex(err_n, 2417, src_str, tgt_str, pname,
						dexp_ty, bexp_ty, s_disp, t_disp)
					return
				}
			} else {
				c.emit_chained_diag(err_n, 2417, [src_str, tgt_str], 2741, [pname, src_str, tgt_str])
				return
			}
			eid = edge.next
		}
	}
	sdm := c.resolve_structured_type_members(static_ty)
	if sbm.has_string_index && (!sdm.has_string_index
		|| !c.is_type_assignable_to(sdm.string_index_ty, sbm.string_index_ty)) {
		c.emit_heritage_assignability_error(err_n, 2417, static_ty, static_base_ty, src_str,
			tgt_str)
	} else if sbm.has_number_index && (!sdm.has_number_index
		|| !c.is_type_assignable_to(sdm.number_index_ty, sbm.number_index_ty)) {
		c.emit_heritage_assignability_error(err_n, 2417, static_ty, static_base_ty, src_str,
			tgt_str)
	}
}

fn (mut c Checker) emit_chained_diag(err_n mem.NodeId, top_code u32, top_args []string, child_code u32, child_args []string) {
	if c.suppress_errors {
		c.suppressed_diag_hit = true
		return
	}
	if c.is_part_worker || isnil(c.sf) || c.flow_depth > 0 || c.should_skip_file_diagnostics(c.sf) {
		return
	}
	r := binder.get_error_range_for_node_cached(c.sf, err_n, mut c.err_text_cache)
	dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
	mut top := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, top_code,
		...top_args)
	top.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen,
		child_code, ...child_args)
	c.file_diagnostics << top
}

@[noinline]
fn (mut c Checker) emit_prop_incompat_chain(err_n mem.NodeId, top_code u32, src_str string, tgt_str string, pname string, s_prop_ty mem.TypeId, t_prop_ty mem.TypeId) {
	c.emit_prop_incompat_chain_ex(err_n, top_code, src_str, tgt_str, pname, s_prop_ty,
		t_prop_ty, c.type_to_string(s_prop_ty), c.type_to_string(t_prop_ty))
}

@[noinline]
fn (mut c Checker) emit_prop_incompat_chain_ex(err_n mem.NodeId, top_code u32, src_str string, tgt_str string, pname string, s_prop_ty mem.TypeId, t_prop_ty mem.TypeId, s_disp string, t_disp string) {
	if c.suppress_errors {
		c.suppressed_diag_hit = true
		return
	}
	if c.is_part_worker || isnil(c.sf) || c.flow_depth > 0 || c.should_skip_file_diagnostics(c.sf) {
		return
	}
	r := binder.get_error_range_for_node_cached(c.sf, err_n, mut c.err_text_cache)
	dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
	mut top := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, top_code,
		src_str, tgt_str)
	mut sub := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, 2326,
		pname)
	// Check if a missing property inside s_prop_ty vs t_prop_ty explains the mismatch
	t_rm := c.resolve_structured_type_members(t_prop_ty)
	mut added_missing := false
	if t_rm.props_len > 0 {
		for pi in 0 .. t_rm.props_len {
			tp := c.store.prop_at(t_rm.props_start + pi)
			if tp.is_optional() {
				continue
			}
			if _ := c.get_property_of_type(s_prop_ty, tp.name_atom) {
			} else {
				sub.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name,
					r.pos, dlen, 2741, c.atom_text(tp.name_atom), s_disp, t_disp)
				added_missing = true
				break
			}
		}
	}
	if !added_missing {
		mut leaf := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, 2322,
			s_disp, t_disp)
		s_rm := c.resolve_structured_type_members(s_prop_ty)
		if s_rm.call_sigs_len == 1 && t_rm.call_sigs_len == 1 {
			ss_id := c.store.sig_list_at(s_rm.call_sigs_start)
			ts_id := c.store.sig_list_at(t_rm.call_sigs_start)
			ss := c.store.get_sig(ss_id)
			ts := c.store.get_sig(ts_id)
			t_eff_len, _, t_unbounded_rest := c.sig_eff_param_shape(ts_id)
			s_min_args := c.get_sig_min_arg_count(ss_id)
			if s_min_args > t_eff_len && !t_unbounded_rest {
				leaf.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name,
					r.pos, dlen, 2849, '${s_min_args}', '${t_eff_len}')
			} else if !t_unbounded_rest && ts.params_len > 0
				&& c.store.sig_param_at(ts.params_start + ts.params_len - 1).is_rest
				&& s_min_args > c.sig_min_eff_param_len(ts_id) {
				t_min_eff := c.sig_min_eff_param_len(ts_id)
				leaf.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name,
					r.pos, dlen, 2849, '${s_min_args}', '${t_min_eff}')
			} else {
				sp_cnt := int(ss.params_len)
				tp_cnt := int(ts.params_len)
				min_p := if sp_cnt < tp_cnt { sp_cnt } else { tp_cnt }
				for pi in 0 .. min_p {
					sparam := c.store.sig_param_at(ss.params_start + u32(pi))
					tparam := c.store.sig_param_at(ts.params_start + u32(pi))
					if !c.is_type_assignable_to(tparam.param_type, sparam.param_type) {
						mut psub := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name,
							r.pos, dlen, 2328, c.atom_text(sparam.name_atom),
							c.atom_text(tparam.name_atom))
						psub.message_chain << diag.new_diagnostic_by_code(c.sf.file_id,
							c.sf.file_name, r.pos, dlen, 2322,
							c.type_to_string(tparam.param_type),
							c.type_to_string(sparam.param_type))
						leaf.message_chain << psub
						break
					}
				}
			}
		}
		sub.message_chain << leaf
	}
	top.message_chain << sub
	c.file_diagnostics << top
}

@[noinline]
fn (mut c Checker) check_interface_number_string_index(iface_ty mem.TypeId, base_types []mem.TypeId, members []mem.NodeId, err_n mem.NodeId) {
	irm := c.resolve_structured_type_members(iface_ty)
	mut str_ty := if irm.has_string_index { irm.string_index_ty } else { mem.nil_type_id }
	mut num_ty := if irm.has_number_index { irm.number_index_ty } else { mem.nil_type_id }
	if str_ty == mem.nil_type_id || num_ty == mem.nil_type_id {
		for bty in base_types {
			brm := c.resolve_structured_type_members(bty)
			if str_ty == mem.nil_type_id && brm.has_string_index {
				str_ty = brm.string_index_ty
			}
			if num_ty == mem.nil_type_id && brm.has_number_index {
				num_ty = brm.number_index_ty
			}
		}
	}
	if str_ty != mem.nil_type_id && num_ty != mem.nil_type_id
		&& !c.is_type_assignable_to(num_ty, str_ty) {
		mut sig_err_n := err_n
		for m in members {
			if c.sf.kind(m) == .index_signature {
				sig_err_n = m
				break
			}
		}
		c.error_at_node(sig_err_n, 2413, 'number', c.type_to_string(num_ty), 'string',
			c.type_to_string(str_ty))
	}
}

@[noinline]
fn (mut c Checker) emit_class_visibility_error(err_n mem.NodeId, members []mem.NodeId, base_type mem.TypeId, instance_ty mem.TypeId, derived_name string, base_name string) {
	for m in members {
		mk := c.sf.kind(m)
		m_mods := c.sf.tree.modifier_flags_of(m)
		if (m_mods & ast.mf_static) != 0 || mk == .constructor
			|| mk == .class_static_block_declaration || mk == .index_signature
			|| mk == .semicolon_class_element {
			continue
		}
		mn := c.sf.tree.name_of(m)
		if mn == mem.nil_node_id || c.sf.kind(mn) == .private_identifier {
			continue
		}
		if (m_mods & ast.mf_private) != 0 && c.sf.kind(mn) == .computed_property_name {
			expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(mn))
			esym := c.resolve_alias(c.get_resolved_symbol(expr))
			if c.has_base_private_computed_member(base_type, esym) {
				pname := '[${c.sf.tree.text_of(expr)}]'
				c.emit_chained_diag(err_n, 2415, [derived_name, base_name], 2442, [pname])
				return
			}
		}
		mtxt := c.get_property_name_text(mn)
		if mtxt == '' {
			continue
		}
		atom := c.intern_atom(mtxt)
		if bp := c.get_property_of_type(base_type, atom) {
			if dp := c.get_property_of_type(instance_ty, atom) {
				if bp.is_private() && dp.is_private() {
					c.emit_chained_diag(err_n, 2415, [derived_name, base_name], 2442, [mtxt])
					return
				}
				if dp.is_private() {
					c.emit_chained_diag(err_n, 2415, [derived_name, base_name], 2325, [
						mtxt,
						derived_name,
						base_name,
					])
					return
				}
				if bp.is_private() {
					c.emit_chained_diag(err_n, 2415, [derived_name, base_name], 2325, [
						mtxt,
						base_name,
						derived_name,
					])
					return
				}
				if dp.is_protected() && !bp.is_protected() && !bp.is_private() {
					c.emit_chained_diag(err_n, 2415, [derived_name, base_name], 2444, [
						mtxt,
						derived_name,
						base_name,
					])
					return
				}
			}
		}
	}
	c.error_at_node(err_n, 2415, derived_name, base_name)
}

@[noinline]
fn (mut c Checker) emit_heritage_assignability_error(err_n mem.NodeId, top_code u32, src_ty mem.TypeId, tgt_ty mem.TypeId, src_str string, tgt_str string) {
	if c.suppress_errors {
		c.suppressed_diag_hit = true
		return
	}
	if c.is_part_worker || isnil(c.sf) || c.flow_depth > 0 || c.should_skip_file_diagnostics(c.sf) {
		return
	}
	s_rm := c.resolve_structured_type_members(src_ty)
	t_rm := c.resolve_structured_type_members(tgt_ty)
	r := binder.get_error_range_for_node_cached(c.sf, err_n, mut c.err_text_cache)
	dlen := if r.end > r.pos { r.end - r.pos } else { i32(0) }
	if t_rm.has_string_index && s_rm.has_string_index
		&& !c.is_type_assignable_to(s_rm.string_index_ty, t_rm.string_index_ty) {
		mut top := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen,
			top_code, src_str, tgt_str)
		mut sub := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, 2634,
			'string')
		sub.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos,
			dlen, 2322, c.type_to_string(s_rm.string_index_ty), c.type_to_string(t_rm.string_index_ty))
		top.message_chain << sub
		c.file_diagnostics << top
		return
	}
	if t_rm.has_number_index && s_rm.has_number_index
		&& !c.is_type_assignable_to(s_rm.number_index_ty, t_rm.number_index_ty) {
		mut top := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen,
			top_code, src_str, tgt_str)
		mut sub := diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos, dlen, 2634,
			'number')
		sub.message_chain << diag.new_diagnostic_by_code(c.sf.file_id, c.sf.file_name, r.pos,
			dlen, 2322, c.type_to_string(s_rm.number_index_ty), c.type_to_string(t_rm.number_index_ty))
		top.message_chain << sub
		c.file_diagnostics << top
		return
	}
	for tpi in 0 .. t_rm.props_len {
		tp := c.store.prop_at(t_rm.props_start + tpi)
		pname := c.atom_text(tp.name_atom)
		if dp := c.get_property_of_type(src_ty, tp.name_atom) {
			if !c.is_type_assignable_to(dp.prop_type, tp.prop_type) {
				c.emit_prop_incompat_chain(err_n, top_code, src_str, tgt_str, pname,
					dp.prop_type, tp.prop_type)
				return
			}
		} else if !tp.is_optional() {
			c.emit_chained_diag(err_n, top_code, [src_str, tgt_str], 2741, [pname, src_str, tgt_str])
			return
		}
	}
	c.check_type_assignable_to_with_code(src_ty, tgt_ty, err_n, top_code)
}

fn is_numeric_index_prop_name(name string) bool {
	if name == '' {
		return false
	}
	mut has_digit := false
	for ch in name {
		if ch >= `0` && ch <= `9` {
			has_digit = true
		} else {
			return false
		}
	}
	return has_digit
}

@[noinline]
fn (mut c Checker) check_index_constraints_for_members(ty mem.TypeId, members []mem.NodeId, is_interface bool) {
	rm := c.resolve_structured_type_members(ty)
	mut has_str_idx := rm.has_string_index
	mut str_idx_ty := rm.string_index_ty
	mut has_num_idx := rm.has_number_index
	mut num_idx_ty := rm.number_index_ty
	mut has_implicit_idx := false
	if !is_interface && (!has_str_idx || !has_num_idx) {
		for m in members {
			mk := c.sf.kind(m)
			if (c.sf.tree.modifier_flags_of(m) & ast.mf_static) != 0 {
				continue
			}
			if mk !in [.property_declaration, .method_declaration, .get_accessor] {
				continue
			}
			mn := c.sf.tree.name_of(m)
			if mn == mem.nil_node_id || c.sf.kind(mn) != .computed_property_name {
				continue
			}
			if c.get_property_name_text(mn) != '' {
				continue
			}
			expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(mn))
			if expr == mem.nil_node_id || c.sf.kind(expr) != .identifier {
				continue
			}
			prev_sup := c.suppress_errors
			prev_hit := c.suppressed_diag_hit
			c.suppress_errors = true
			key_ty := c.check_expression(expr)
			c.suppress_errors = prev_sup
			c.suppressed_diag_hit = prev_hit
			kf := c.store.flags(key_ty)
			if (kf & (tf_any | tf_union | tf_intersection | tf_string_literal | tf_number_literal)) != 0 {
				continue
			}
			if (kf & tf_string) != 0 && !has_str_idx {
				mt := c.get_member_declared_or_inferred_type(m)
				if mt != mem.nil_type_id && mt != c.store.error_type {
					has_str_idx = true
					str_idx_ty = mt
					has_implicit_idx = true
				}
			} else if (kf & tf_number) != 0 && !has_num_idx {
				mt := c.get_member_declared_or_inferred_type(m)
				if mt != mem.nil_type_id && mt != c.store.error_type {
					has_num_idx = true
					num_idx_ty = mt
					has_implicit_idx = true
				}
			}
		}
	}
	if !has_str_idx && !has_num_idx {
		return
	}
	for m in members {
		mk := c.sf.kind(m)
		if (c.sf.tree.modifier_flags_of(m) & ast.mf_static) != 0 {
			continue
		}
		if mk !in [.property_declaration, .property_signature, .method_declaration, .method_signature,
			.get_accessor] {
			continue
		}
		mn := c.sf.tree.name_of(m)
		if mn == mem.nil_node_id || c.sf.kind(mn) == .private_identifier {
			continue
		}
		pname := c.get_property_name_text(mn)
		is_computed := c.sf.kind(mn) == .computed_property_name
		if has_implicit_idx && !rm.has_string_index && !rm.has_number_index && !is_computed {
			continue
		}
		mut prop_ty := mem.nil_type_id
		if pname != '' {
			if p := c.get_property_of_type(ty, c.intern_atom(pname)) {
				prop_ty = p.prop_type
			}
		}
		if prop_ty == mem.nil_type_id && mk in [.property_declaration, .property_signature,
			.get_accessor] {
			prop_ty = c.get_member_declared_or_inferred_type(m)
		}
		if prop_ty == mem.nil_type_id || prop_ty == c.store.error_type {
			continue
		}
		mut is_num_prop := is_numeric_index_prop_name(pname)
		mut is_sym_prop := pname.starts_with('__usym_') || pname.starts_with('[Symbol.')
		if is_computed && pname == '' {
			expr := binder.skip_parentheses(c.sf, c.sf.tree.expression_of(mn))
			if expr != mem.nil_node_id {
				prev_sup := c.suppress_errors
				prev_hit := c.suppressed_diag_hit
				c.suppress_errors = true
				key_ty := c.check_expression(expr)
				c.suppress_errors = prev_sup
				c.suppressed_diag_hit = prev_hit
				kf := c.store.flags(key_ty)
				if has_implicit_idx && !rm.has_string_index && !rm.has_number_index
					&& c.sf.kind(expr) == .identifier && (kf & tf_any) == 0 {
					continue
				}
				if (kf & tf_union) == 0 && (kf & (tf_es_symbol | tf_unique_es_symbol)) != 0 {
					is_sym_prop = true
				} else if (kf & (tf_number | tf_number_literal)) != 0 {
					is_num_prop = true
				}
			}
		} else if has_implicit_idx && !rm.has_string_index && !rm.has_number_index {
			// Literal computed property names like [0] or ["foo"] are not checked against
			// implicit class index signatures from [s] / [n].
			continue
		}
		disp_name := if is_computed {
			c.format_prop_init_name(mn)
		} else {
			pname
		}
		if has_num_idx && is_num_prop && !c.is_type_assignable_to(prop_ty, num_idx_ty) {
			c.error_at_node(mn, 2411, disp_name, c.type_to_string(prop_ty), 'number',
				c.type_to_string(num_idx_ty))
		}
		if has_str_idx && !is_sym_prop && !c.is_type_assignable_to(prop_ty, str_idx_ty) {
			c.error_at_node(mn, 2411, disp_name, c.type_to_string(prop_ty), 'string',
				c.type_to_string(str_idx_ty))
		}
	}
}

// ============================================================================
// Unused Locals & Parameters (TS6133 / TS6196) — strictly gated on compiler options
// ============================================================================

struct UnusedAtomSet {
mut:
	slots []u32
	mask  u32
	len   int
	grow  int
}

@[direct_array_access]
fn (mut s UnusedAtomSet) rehash(new_cap int) {
	mut old := unsafe { s.slots }
	mut next := mem.make_unmanaged_array[u32](new_cap, new_cap)
	s.slots = next
	s.mask = u32(new_cap - 1)
	s.grow = new_cap >> 1
	s.len = 0
	for i in 0 .. old.len {
		v := old[i]
		if v != 0 {
			mut idx := (v * u32(0x9e3779b1)) & s.mask
			for s.slots[idx] != 0 {
				idx = (idx + 1) & s.mask
			}
			s.slots[idx] = v
			s.len++
		}
	}
	if old.cap > 0 {
		mem.free_unmanaged_array(mut old)
	}
}

@[direct_array_access; inline]
fn (mut s UnusedAtomSet) add(atom mem.AtomId) {
	v := u32(atom)
	if v == 0 {
		return
	}
	if s.slots.len == 0 {
		s.rehash(32)
	} else if s.len >= s.grow {
		s.rehash(s.slots.len << 1)
	}
	mut idx := (v * u32(0x9e3779b1)) & s.mask
	for {
		cur := s.slots[idx]
		if cur == v {
			return
		}
		if cur == 0 {
			s.slots[idx] = v
			s.len++
			return
		}
		idx = (idx + 1) & s.mask
	}
}

@[direct_array_access; inline; noalloc]
fn (s &UnusedAtomSet) has(atom mem.AtomId) bool {
	if s.len == 0 {
		return false
	}
	v := u32(atom)
	if v == 0 {
		return false
	}
	mut idx := (v * u32(0x9e3779b1)) & s.mask
	for {
		cur := s.slots[idx]
		if cur == v {
			return true
		}
		if cur == 0 {
			return false
		}
		idx = (idx + 1) & s.mask
	}
	return false
}

@[inline]
fn (mut s UnusedAtomSet) clear() {
	if s.len > 0 && s.slots.len > 0 {
		unsafe {
			C.memset(s.slots.data, 0, uint(s.slots.len) * sizeof(u32))
		}
		s.len = 0
	}
}

fn (mut s UnusedAtomSet) free() {
	if s.slots.cap > 0 {
		mem.free_unmanaged_array(mut s.slots)
	}
	s.mask = 0
	s.len = 0
	s.grow = 0
}

const unused_rem_pinned = u32(0x8000_0000)
const unused_sym_used = u8(1)
const unused_sym_tracked = u8(2)

struct UnusedCandSlot {
mut:
	atom u32
	rem  u32
}

struct UnusedCandMap {
mut:
	slots        []UnusedCandSlot
	mask         u32
	len          int
	grow         int
	active_atoms int
}

@[direct_array_access]
fn (mut m UnusedCandMap) rehash(new_cap int) {
	mut old := unsafe { m.slots }
	mut next := mem.make_unmanaged_array[UnusedCandSlot](new_cap, new_cap)
	m.slots = next
	m.mask = u32(new_cap - 1)
	m.grow = new_cap >> 1
	m.len = 0
	for i in 0 .. old.len {
		s := old[i]
		if s.atom != 0 {
			mut idx := (s.atom * u32(0x9e3779b1)) & m.mask
			for m.slots[idx].atom != 0 {
				idx = (idx + 1) & m.mask
			}
			m.slots[idx] = s
			m.len++
		}
	}
	if old.cap > 0 {
		mem.free_unmanaged_array(mut old)
	}
}

@[direct_array_access; inline]
fn (mut m UnusedCandMap) inc_rem(atom mem.AtomId) {
	v := u32(atom)
	if v == 0 {
		return
	}
	if m.slots.len == 0 {
		m.rehash(32)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len << 1)
	}
	mut idx := (v * u32(0x9e3779b1)) & m.mask
	for {
		cur := m.slots[idx].atom
		if cur == v {
			rem := m.slots[idx].rem
			if rem == unused_rem_pinned {
				return
			}
			if rem == 0 {
				m.active_atoms++
			}
			m.slots[idx].rem = rem + 1
			return
		}
		if cur == 0 {
			m.slots[idx] = UnusedCandSlot{
				atom: v
				rem:  1
			}
			m.len++
			m.active_atoms++
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access; inline]
fn (mut m UnusedCandMap) pin(atom mem.AtomId) {
	v := u32(atom)
	if v == 0 {
		return
	}
	if m.slots.len == 0 {
		m.rehash(32)
	} else if m.len >= m.grow {
		m.rehash(m.slots.len << 1)
	}
	mut idx := (v * u32(0x9e3779b1)) & m.mask
	for {
		cur := m.slots[idx].atom
		if cur == v {
			if m.slots[idx].rem == 0 {
				m.active_atoms++
			}
			m.slots[idx].rem = unused_rem_pinned
			return
		}
		if cur == 0 {
			m.slots[idx] = UnusedCandSlot{
				atom: v
				rem:  unused_rem_pinned
			}
			m.len++
			m.active_atoms++
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access; inline]
fn (mut m UnusedCandMap) dec_rem(atom mem.AtomId) {
	if m.active_atoms == 0 {
		return
	}
	v := u32(atom)
	if v == 0 {
		return
	}
	mut idx := (v * u32(0x9e3779b1)) & m.mask
	for {
		cur := m.slots[idx].atom
		if cur == v {
			rem := m.slots[idx].rem
			if rem != 0 && rem != unused_rem_pinned {
				next_rem := rem - 1
				m.slots[idx].rem = next_rem
				if next_rem == 0 {
					m.active_atoms--
				}
			}
			return
		}
		if cur == 0 {
			return
		}
		idx = (idx + 1) & m.mask
	}
}

@[direct_array_access; inline; noalloc]
fn (m &UnusedCandMap) has_active(atom mem.AtomId) bool {
	if m.active_atoms == 0 {
		return false
	}
	v := u32(atom)
	if v == 0 {
		return false
	}
	mut idx := (v * u32(0x9e3779b1)) & m.mask
	for {
		cur := m.slots[idx].atom
		if cur == v {
			return m.slots[idx].rem != 0
		}
		if cur == 0 {
			return false
		}
		idx = (idx + 1) & m.mask
	}
	return false
}

@[inline]
fn (mut m UnusedCandMap) clear() {
	if m.len > 0 && m.slots.len > 0 {
		unsafe {
			C.memset(m.slots.data, 0, uint(m.slots.len) * sizeof(UnusedCandSlot))
		}
		m.len = 0
	}
	m.active_atoms = 0
}

fn (mut m UnusedCandMap) free() {
	if m.slots.cap > 0 {
		mem.free_unmanaged_array(mut m.slots)
	}
	m.mask = 0
	m.len = 0
	m.grow = 0
	m.active_atoms = 0
}

struct UnusedU64Set {
mut:
	slots []u64
	mask  u32
	len   int
	grow  int
}

@[direct_array_access]
fn (mut s UnusedU64Set) rehash(new_cap int) {
	mut old := unsafe { s.slots }
	mut next := mem.make_unmanaged_array[u64](new_cap, new_cap)
	s.slots = next
	s.mask = u32(new_cap - 1)
	s.grow = new_cap >> 1
	s.len = 0
	for i in 0 .. old.len {
		v := old[i]
		if v != 0 {
			mut h := v ^ (v >> 33)
			h *= u64(0xff51afd7ed558ccd)
			mut idx := u32(h ^ (h >> 33)) & s.mask
			for s.slots[idx] != 0 {
				idx = (idx + 1) & s.mask
			}
			s.slots[idx] = v
			s.len++
		}
	}
	if old.cap > 0 {
		mem.free_unmanaged_array(mut old)
	}
}

@[direct_array_access; inline]
fn (mut s UnusedU64Set) add(v u64) {
	if v == 0 {
		return
	}
	if s.slots.len == 0 {
		s.rehash(16)
	} else if s.len >= s.grow {
		s.rehash(s.slots.len << 1)
	}
	mut h := v ^ (v >> 33)
	h *= u64(0xff51afd7ed558ccd)
	mut idx := u32(h ^ (h >> 33)) & s.mask
	for {
		cur := s.slots[idx]
		if cur == v {
			return
		}
		if cur == 0 {
			s.slots[idx] = v
			s.len++
			return
		}
		idx = (idx + 1) & s.mask
	}
}

@[direct_array_access; inline]
fn (mut s UnusedU64Set) add_new(v u64) bool {
	if v == 0 {
		return false
	}
	if s.slots.len == 0 {
		s.rehash(16)
	} else if s.len >= s.grow {
		s.rehash(s.slots.len << 1)
	}
	mut h := v ^ (v >> 33)
	h *= u64(0xff51afd7ed558ccd)
	mut idx := u32(h ^ (h >> 33)) & s.mask
	for {
		cur := s.slots[idx]
		if cur == v {
			return false
		}
		if cur == 0 {
			s.slots[idx] = v
			s.len++
			return true
		}
		idx = (idx + 1) & s.mask
	}
	return false
}

@[direct_array_access; inline; noalloc]
fn (s &UnusedU64Set) has(v u64) bool {
	if s.len == 0 || v == 0 {
		return false
	}
	mut h := v ^ (v >> 33)
	h *= u64(0xff51afd7ed558ccd)
	mut idx := u32(h ^ (h >> 33)) & s.mask
	for {
		cur := s.slots[idx]
		if cur == v {
			return true
		}
		if cur == 0 {
			return false
		}
		idx = (idx + 1) & s.mask
	}
	return false
}

@[inline]
fn (mut s UnusedU64Set) clear() {
	if s.len > 0 && s.slots.len > 0 {
		unsafe {
			C.memset(s.slots.data, 0, uint(s.slots.len) * sizeof(u64))
		}
		s.len = 0
	}
}

fn (mut s UnusedU64Set) free() {
	if s.slots.cap > 0 {
		mem.free_unmanaged_array(mut s.slots)
	}
	s.mask = 0
	s.len = 0
	s.grow = 0
}

struct UnusedCheckState {
mut:
	sym_base           u32
	sym_len            u32
	sym_flags_ptr      &u8 = unsafe { nil }
	sym_flags_cap      u32
	sym_flags_ready    bool
	used_ext           UnusedU64Set
	cand_map           UnusedCandMap
	priv_atoms         UnusedAtomSet
	priv_keys          UnusedU64Set
	used_priv_keys     UnusedU64Set
	priv_non_ident     map[string]bool
	used_priv_str      map[string]bool
	check_nodes_ptr    &u32 = unsafe { nil }
	check_nodes_len    u32
	check_nodes_cap    u32
	priv_rem           int
	has_cand_decls     bool
	has_priv_names     bool
	has_non_ident_priv bool
	check_locals       bool
	check_params       bool
}

@[direct_array_access; inline]
fn (mut st UnusedCheckState) ensure_sym_flags() &u8 {
	if st.sym_flags_ready {
		return st.sym_flags_ptr
	}
	need := st.sym_len
	if isnil(st.sym_flags_ptr) || st.sym_flags_cap < need {
		mut new_cap := u32(64)
		for new_cap < need {
			new_cap <<= 1
		}
		if !isnil(st.sym_flags_ptr) {
			mem.free_noscan(st.sym_flags_ptr)
		}
		st.sym_flags_ptr = mem.alloc_noscan_array[u8](int(new_cap))
		st.sym_flags_cap = new_cap
	} else {
		unsafe {
			C.memset(st.sym_flags_ptr, 0, uint(need))
		}
	}
	st.sym_flags_ready = true
	return st.sym_flags_ptr
}

@[inline]
fn (mut st UnusedCheckState) reset_for_file(sym_base u32, sym_len u32, check_locals bool, check_params bool) {
	st.sym_base = sym_base
	st.sym_len = sym_len
	st.sym_flags_ready = false
	st.used_ext.clear()
	st.cand_map.clear()
	st.priv_atoms.clear()
	st.priv_keys.clear()
	st.used_priv_keys.clear()
	st.check_nodes_len = 0
	st.priv_rem = 0
	st.has_cand_decls = false
	st.has_priv_names = false
	st.has_non_ident_priv = false
	st.check_locals = check_locals
	st.check_params = check_params
}

@[inline]
fn (mut st UnusedCheckState) finish_non_ident_maps() {
	if st.has_non_ident_priv {
		unsafe {
			st.priv_non_ident.free()
			st.used_priv_str.free()
		}
		st.priv_non_ident = map[string]bool{}
		st.used_priv_str = map[string]bool{}
		st.has_non_ident_priv = false
	}
}

fn (mut st UnusedCheckState) shrink_if_large() {
	if st.sym_flags_cap > 4096 {
		mem.free_noscan(st.sym_flags_ptr)
		st.sym_flags_ptr = unsafe { nil }
		st.sym_flags_cap = 0
		st.sym_flags_ready = false
	}
	if st.check_nodes_cap > 1024 {
		mem.free_noscan(st.check_nodes_ptr)
		st.check_nodes_ptr = unsafe { nil }
		st.check_nodes_len = 0
		st.check_nodes_cap = 0
	}
	if st.used_ext.slots.len > 1024 {
		st.used_ext.free()
	}
	if st.cand_map.slots.len > 1024 {
		st.cand_map.free()
	}
	if st.priv_atoms.slots.len > 1024 {
		st.priv_atoms.free()
	}
	if st.priv_keys.slots.len > 1024 {
		st.priv_keys.free()
	}
	if st.used_priv_keys.slots.len > 1024 {
		st.used_priv_keys.free()
	}
}

@[direct_array_access; inline]
fn (mut st UnusedCheckState) track_sym(gid GlobalSymbolId, atom mem.AtomId, cs_name_atom mem.AtomId) {
	if gid == nil_global_symbol_id || atom == mem.empty_atom_id {
		return
	}
	st.has_cand_decls = true
	if cs_name_atom != atom {
		st.cand_map.pin(atom)
		return
	}
	id := u32(gid)
	if st.sym_len > 0 && id >= st.sym_base {
		rel := id - st.sym_base
		if rel < st.sym_len {
			mut sf_ptr := st.ensure_sym_flags()
			f := unsafe { sf_ptr[rel] }
			if (f & unused_sym_tracked) != 0 {
				return
			}
			unsafe {
				sf_ptr[rel] = f | unused_sym_tracked
			}
			st.cand_map.inc_rem(atom)
			return
		}
	}
	st.cand_map.pin(atom)
}

@[direct_array_access; inline]
fn (mut st UnusedCheckState) mark_sym_used_and_dec(gid GlobalSymbolId, cs_name_atom mem.AtomId) {
	if gid == nil_global_symbol_id {
		return
	}
	id := u32(gid)
	if st.sym_len > 0 && id >= st.sym_base {
		rel := id - st.sym_base
		if rel < st.sym_len {
			mut sf_ptr := st.ensure_sym_flags()
			f := unsafe { sf_ptr[rel] }
			if (f & unused_sym_used) != 0 {
				return
			}
			unsafe {
				sf_ptr[rel] = f | unused_sym_used
			}
			if (f & unused_sym_tracked) != 0 && cs_name_atom != mem.empty_atom_id {
				st.cand_map.dec_rem(cs_name_atom)
			}
			return
		}
	}
	st.used_ext.add(u64(id))
}

@[direct_array_access; inline; noalloc]
fn (st &UnusedCheckState) is_sym_used(sym_id GlobalSymbolId) bool {
	if sym_id == nil_global_symbol_id {
		return false
	}
	id := u32(sym_id)
	if st.sym_len > 0 && id >= st.sym_base {
		rel := id - st.sym_base
		if rel < st.sym_len {
			if !st.sym_flags_ready {
				return false
			}
			return (unsafe { st.sym_flags_ptr[rel] } & unused_sym_used) != 0
		}
	}
	return st.used_ext.has(u64(id))
}

@[noinline]
fn grow_u32_buf(old_ptr &u32, old_cap u32, need u32) (&u32, u32) {
	mut new_cap := if old_cap == 0 { u32(32) } else { old_cap << 1 }
	for new_cap < need {
		new_cap <<= 1
	}
	next := mem.alloc_noscan_array[u32](int(new_cap))
	if !isnil(old_ptr) {
		if old_cap > 0 {
			unsafe {
				C.memcpy(next, old_ptr, uint(old_cap) * sizeof(u32))
			}
		}
		mem.free_noscan(old_ptr)
	}
	return next, new_cap
}

@[inline]
fn (mut st UnusedCheckState) push_check_node(node mem.NodeId, in_local_scope bool) {
	if node == mem.nil_node_id || u32(node) >= 0x8000_0000 {
		return
	}
	entry := u32(node) | if in_local_scope { u32(0x8000_0000) } else { u32(0) }
	if st.check_nodes_len >= st.check_nodes_cap {
		np, nc := grow_u32_buf(st.check_nodes_ptr, st.check_nodes_cap, st.check_nodes_len + 1)
		st.check_nodes_ptr = np
		st.check_nodes_cap = nc
	}
	unsafe {
		st.check_nodes_ptr[st.check_nodes_len] = entry
	}
	st.check_nodes_len++
}

@[inline]
fn (mut c Checker) add_cand_decl_node(decl_node mem.NodeId, nm mem.NodeId, mut st UnusedCheckState) bool {
	if nm == mem.nil_node_id || c.sf.kind(nm) != .identifier {
		return false
	}
	atom := c.sf.tree.identifier_atom(nm)
	if atom == mem.empty_atom_id {
		return false
	}
	gid := c.get_resolved_symbol(decl_node)
	if gid == nil_global_symbol_id {
		return false
	}
	cs := c.env.get_symbol_compact(gid)
	if cs.export_symbol != nil_global_symbol_id {
		return false
	}
	st.track_sym(gid, atom, cs.name_atom)
	return true
}

fn (mut st UnusedCheckState) free() {
	if !isnil(st.sym_flags_ptr) {
		mem.free_noscan(st.sym_flags_ptr)
		st.sym_flags_ptr = unsafe { nil }
		st.sym_flags_cap = 0
		st.sym_flags_ready = false
	}
	if !isnil(st.check_nodes_ptr) {
		mem.free_noscan(st.check_nodes_ptr)
		st.check_nodes_ptr = unsafe { nil }
		st.check_nodes_len = 0
		st.check_nodes_cap = 0
	}
	st.used_ext.free()
	st.cand_map.free()
	st.priv_atoms.free()
	st.priv_keys.free()
	st.used_priv_keys.free()
	st.finish_non_ident_maps()
}

@[noinline]
fn (mut c Checker) check_unused_identifiers_in_file() {
	if c.sf.root == mem.nil_node_id || isnil(c.bf) {
		return
	}
	mut sym_base := u32(0)
	mut sym_len := u32(0)
	if c.file_idx >= 0 && c.file_idx < c.env.files.len
		&& voidptr(c.env.files[c.file_idx]) == voidptr(c.sf)
		&& c.file_idx < c.env.file_sym_base.len && c.file_idx < c.env.file_sym_len.len {
		sym_base = c.env.file_sym_base[c.file_idx]
		sym_len = c.env.file_sym_len[c.file_idx]
	}
	check_locals := c.env.options.no_unused_locals == .ts_true
	check_params := c.env.options.no_unused_parameters == .ts_true
	if !check_locals && !check_params {
		return
	}
	mut st := unsafe { &c.unused_st_scratch }
	st.reset_for_file(sym_base, sym_len, check_locals, check_params)
	c.unused_alias_len = 0
	mut seen := unsafe { &c.unused_seen_scratch }
	seen.clear()
	in_ext_mod := binder.is_external_module(c.sf)
	c.collect_unused_decls_from_symbols(in_ext_mod, mut st, mut seen)
	if st.has_cand_decls || st.has_priv_names {
		if st.has_cand_decls {
			// Include every local alias symbol name so referencing an exported alias still
			// marks its resolved target symbol as used via mark_unused_sym_used.
			alen := c.unused_alias_len
			for ai := u32(0); ai < alen; ai++ {
				sid := unsafe { c.unused_alias_ptr[ai] }
				sym := unsafe { &c.bf.symbols.items[sid] }
				gid := c.current_global_id(mem.SymbolId(sid))
				if gid != nil_global_symbol_id {
					cs := c.env.get_symbol_compact(gid)
					st.track_sym(gid, sym.name_atom, cs.name_atom)
				}
			}
		}
		if st.cand_map.active_atoms > 0 || st.has_priv_names {
			c.collect_unused_refs_in_node(c.sf.root, mut st)
		}
		if st.check_nodes_len > 1 {
			c.sort_unused_check_nodes_raw(st.check_nodes_ptr, int(st.check_nodes_len))
		}
		cn_len := int(st.check_nodes_len)
		for ci := 0; ci < cn_len; ci++ {
			entry := unsafe { st.check_nodes_ptr[ci] }
			c.check_unused_entry(mem.NodeId(entry & 0x7fff_ffff), (entry & 0x8000_0000) != 0, mut st)
		}
	}
	st.finish_non_ident_maps()
}

fn (mut c Checker) collect_unused_binding_atoms(pat mem.NodeId, allow_underscore bool, mut st UnusedCheckState) bool {
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(pat))
	is_obj_pat := c.sf.kind(pat) == .object_binding_pattern
	has_rest_last := is_obj_pat && elems.len > 1
		&& c.sf.tree.get_node_field_row(elems[elems.len - 1], &ast.slot_dot_dot_dot_token) != mem.nil_node_id
	mut added := false
	for ei, el in elems {
		nm := c.sf.tree.name_of(el)
		if nm == mem.nil_node_id {
			continue
		}
		if has_rest_last && ei < elems.len - 1 {
			continue
		}
		if binder.is_binding_pattern(c.sf, nm) {
			if c.collect_unused_binding_atoms(nm, allow_underscore, mut st) {
				added = true
			}
			continue
		}
		prop_n := c.sf.tree.get_node_field_row(el, &ast.slot_property_name)
		el_allow_under := allow_underscore || !is_obj_pat || prop_n != mem.nil_node_id
		if el_allow_under && c.is_unused_underscore_name(nm) {
			continue
		}
		if c.add_cand_decl_node(el, nm, mut st) {
			added = true
		}
	}
	return added
}

fn (mut c Checker) collect_unused_decl_list_atoms(decl_list mem.NodeId, allow_under bool, mut st UnusedCheckState) bool {
	if decl_list == mem.nil_node_id {
		return false
	}
	mut added := false
	for d in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(decl_list, &ast.slot_declarations)) {
		nm := c.sf.tree.name_of(d)
		if nm == mem.nil_node_id {
			continue
		}
		if binder.is_binding_pattern(c.sf, nm) {
			if c.collect_unused_binding_atoms(nm, allow_under, mut st) {
				added = true
			}
		} else if !allow_under || !c.is_unused_underscore_name(nm) {
			if c.add_cand_decl_node(d, nm, mut st) {
				added = true
			}
		}
	}
	return added
}

fn (mut c Checker) collect_unused_tparams_atoms(tparams_list mem.NodeListId, mut st UnusedCheckState) bool {
	if !st.check_params || tparams_list <= mem.empty_node_list_id {
		return false
	}
	mut added := false
	for tp in c.sf.tree.list_slice(tparams_list) {
		nm := c.sf.tree.name_of(tp)
		if !c.is_unused_underscore_name(nm) && c.add_cand_decl_node(tp, nm, mut st) {
			added = true
		}
	}
	return added
}

fn (mut c Checker) collect_unused_params_atoms(params_list mem.NodeListId, mut st UnusedCheckState) bool {
	if !st.check_params || params_list <= mem.empty_node_list_id {
		return false
	}
	mut added := false
	for p in c.sf.tree.list_slice(params_list) {
		p_mods := c.sf.tree.modifier_flags_of(p)
		if (p_mods & (ast.mf_public | ast.mf_private | ast.mf_protected | ast.mf_readonly)) != 0 {
			continue
		}
		nm := c.sf.tree.name_of(p)
		if nm == mem.nil_node_id {
			continue
		}
		if binder.is_binding_pattern(c.sf, nm) {
			if c.collect_unused_binding_atoms(nm, true, mut st) {
				added = true
			}
			continue
		}
		if c.is_unused_underscore_name(nm) {
			continue
		}
		if c.sf.kind(nm) == .this_keyword
			|| (c.sf.kind(nm) == .identifier && c.sf.tree.identifier_text(nm) == 'this') {
			continue
		}
		if c.add_cand_decl_node(p, nm, mut st) {
			added = true
		}
	}
	return added
}

fn (mut c Checker) record_priv_member_name(cls_node mem.NodeId, mn mem.NodeId, mut st UnusedCheckState) {
	if mn == mem.nil_node_id {
		return
	}
	mk := c.sf.kind(mn)
	if mk == .identifier || mk == .private_identifier {
		atom := c.sf.tree.identifier_atom(mn)
		if atom != mem.empty_atom_id {
			st.priv_atoms.add(atom)
			key := (u64(cls_node) << 32) | u64(atom)
			if st.priv_keys.add_new(key) {
				st.priv_rem++
			}
			st.has_priv_names = true
		}
		return
	}
	pname := c.get_property_name_text(mn)
	if pname != '' {
		st.priv_non_ident[pname] = true
		st.has_non_ident_priv = true
		st.has_priv_names = true
	}
}

@[inline]
fn is_unused_pure_type_or_sig_kind(k ast.SyntaxKind) bool {
	ku := u32(k)
	if ku >= u32(ast.SyntaxKind.type_predicate) && ku <= u32(ast.SyntaxKind.import_type) {
		return true
	}
	return k in [.property_signature, .method_signature, .call_signature, .construct_signature,
		.index_signature]
}

@[direct_array_access]
fn (c &Checker) unused_decl_ancestors_ok(node mem.NodeId, in_ext_mod bool, check_params bool) (bool, bool) {
	if (c.sf.tree.flags(node) & ast.nf_ambient) != 0 {
		return false, false
	}
	if !check_params && is_unused_pure_type_or_sig_kind(c.sf.kind(node)) {
		return false, false
	}
	mut in_local := in_ext_mod
	mut prev := node
	mut cur := c.sf.tree.parent(node)
	for cur != mem.nil_node_id {
		if (c.sf.tree.flags(cur) & ast.nf_ambient) != 0 {
			return false, false
		}
		ck := c.sf.kind(cur)
		if !check_params && is_unused_pure_type_or_sig_kind(ck) {
			return false, false
		}
		match ck {
			.import_declaration, .import_equals_declaration, .enum_declaration, .infer_type {
				return false, false
			}
			.module_declaration {
				if prev != c.sf.tree.body_of(cur) {
					return false, false
				}
				in_local = true
			}
			.function_declaration, .function_expression, .arrow_function, .method_declaration,
			.get_accessor, .set_accessor, .constructor {
				if prev != c.sf.tree.body_of(cur) {
					return false, false
				}
				in_local = true
			}
			.class_declaration, .class_expression {
				pk := c.sf.kind(prev)
				if pk !in [.property_declaration, .method_declaration, .get_accessor, .set_accessor,
					.constructor, .class_static_block_declaration, .index_signature,
					.semicolon_class_element] {
					return false, false
				}
				in_local = true
			}
			.interface_declaration {
				if !check_params {
					return false, false
				}
				pk := c.sf.kind(prev)
				if pk !in [.property_signature, .method_signature, .call_signature,
					.construct_signature, .index_signature] {
					return false, false
				}
				in_local = true
			}
			.type_alias_declaration, .js_type_alias_declaration {
				if !check_params {
					return false, false
				}
				ta := c.sf.tree.as_type_alias_decl(cur)
				if prev != ta.type_node {
					return false, false
				}
				in_local = true
			}
			.property_declaration {
				if !check_params {
					nm := c.sf.tree.name_of(cur)
					is_comp_nm := nm != mem.nil_node_id && prev == nm
						&& c.sf.kind(nm) == .computed_property_name
					if !is_comp_nm && prev != c.sf.tree.initializer_of(cur) {
						return false, false
					}
				}
			}
			.variable_declaration {
				if !check_params {
					nm := c.sf.tree.name_of(cur)
					is_pat_nm := nm != mem.nil_node_id && prev == nm
						&& binder.is_binding_pattern(c.sf, nm)
					if !is_pat_nm && prev != c.sf.tree.initializer_of(cur) {
						return false, false
					}
				}
			}
			.for_statement, .for_in_statement, .for_of_statement, .catch_clause, .block,
			.module_block, .case_block {
				in_local = true
			}
			else {}
		}
		prev = cur
		cur = c.sf.tree.parent(cur)
	}
	return true, in_local
}

@[direct_array_access]
fn (mut c Checker) collect_unused_fn_like(node mem.NodeId, k ast.SyntaxKind, in_ext_mod bool, mut st UnusedCheckState, mut seen UnusedU64Set) {
	if !seen.add_new(u64(node) + 1) {
		return
	}
	ok, in_local := c.unused_decl_ancestors_ok(node, in_ext_mod, st.check_params)
	if !ok {
		return
	}
	mut need_check := false
	if k == .function_declaration && in_local && st.check_locals
		&& (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
		if c.add_cand_decl_node(node, c.sf.tree.name_of(node), mut st) {
			need_check = true
		}
	}
	if st.check_params && c.collect_unused_tparams_atoms(c.sf.tree.type_parameters_of(node), mut
		st) {
		need_check = true
	}
	if c.sf.tree.body_of(node) != mem.nil_node_id && st.check_params
		&& c.collect_unused_params_atoms(c.sf.tree.parameters_of(node), mut st) {
		need_check = true
	}
	if need_check {
		st.push_check_node(node, in_local)
	}
}

@[direct_array_access]
fn (mut c Checker) collect_unused_class_like(node mem.NodeId, k ast.SyntaxKind, in_ext_mod bool, mut st UnusedCheckState, mut seen UnusedU64Set) {
	if !seen.add_new(u64(node) + 1) {
		return
	}
	ok, in_local := c.unused_decl_ancestors_ok(node, in_ext_mod, st.check_params)
	if !ok {
		return
	}
	mut need_check := false
	if k == .class_declaration && in_local && st.check_locals
		&& (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
		if c.add_cand_decl_node(node, c.sf.tree.name_of(node), mut st) {
			need_check = true
		}
	}
	cd := c.sf.tree.as_class_decl(node)
	if st.check_params && c.collect_unused_tparams_atoms(cd.type_parameters, mut st) {
		need_check = true
	}
	if st.check_locals {
		for m in c.sf.tree.list_slice(cd.members) {
			mk := c.sf.kind(m)
			if mk == .constructor {
				for p in c.sf.tree.list_slice(c.sf.tree.parameters_of(m)) {
					if (c.sf.tree.modifier_flags_of(p) & ast.mf_private) != 0 {
						c.record_priv_member_name(node, c.sf.tree.name_of(p), mut st)
						need_check = true
					}
				}
			} else if mk in [.property_declaration, .method_declaration, .get_accessor,
				.set_accessor] {
				if (binder.get_combined_node_flags(c.sf, m) & ast.nf_ambient) != 0 {
					continue
				}
				mn := c.sf.tree.name_of(m)
				if mn != mem.nil_node_id
					&& ((c.sf.tree.modifier_flags_of(m) & ast.mf_private) != 0
						|| c.sf.kind(mn) == .private_identifier) {
					c.record_priv_member_name(node, mn, mut st)
					need_check = true
				}
			}
		}
	}
	if need_check {
		st.push_check_node(node, in_local)
	}
}

@[direct_array_access]
fn (mut c Checker) collect_unused_type_decl(node mem.NodeId, k ast.SyntaxKind, in_ext_mod bool, mut st UnusedCheckState, mut seen UnusedU64Set) {
	if !seen.add_new(u64(node) + 1) {
		return
	}
	ok, in_local := c.unused_decl_ancestors_ok(node, in_ext_mod, st.check_params)
	if !ok {
		return
	}
	mut need_check := false
	if in_local && st.check_locals && (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
		if c.add_cand_decl_node(node, c.sf.tree.name_of(node), mut st) {
			need_check = true
		}
	}
	if k != .enum_declaration && st.check_params
		&& c.collect_unused_tparams_atoms(c.sf.tree.type_parameters_of(node), mut st) {
		need_check = true
	}
	if need_check {
		st.push_check_node(node, in_local)
	}
}

@[direct_array_access]
fn (mut c Checker) collect_unused_decl_node(decl_in mem.NodeId, in_ext_mod bool, mut st UnusedCheckState, mut seen UnusedU64Set) {
	mut decl := decl_in
	mut k := c.sf.kind(decl)
	if k == .binding_element {
		mut cur := c.sf.tree.parent(decl)
		for cur != mem.nil_node_id {
			ck := c.sf.kind(cur)
			if ck == .variable_declaration || ck == .parameter {
				decl = cur
				k = ck
				break
			}
			if ck != .binding_element && ck != .object_binding_pattern
				&& ck != .array_binding_pattern {
				return
			}
			cur = c.sf.tree.parent(cur)
		}
		if cur == mem.nil_node_id {
			return
		}
	}
	match k {
		.import_clause, .namespace_import, .import_specifier {
			if !st.check_locals {
				return
			}
			mut cur := c.sf.tree.parent(decl)
			if k == .import_specifier {
				if cur == mem.nil_node_id || c.sf.kind(cur) != .named_imports {
					return
				}
				cur = c.sf.tree.parent(cur)
				if cur == mem.nil_node_id || c.sf.kind(cur) != .import_clause {
					return
				}
				cur = c.sf.tree.parent(cur)
			} else if k == .namespace_import {
				if cur == mem.nil_node_id || c.sf.kind(cur) != .import_clause {
					return
				}
				cur = c.sf.tree.parent(cur)
			}
			if cur == mem.nil_node_id || c.sf.kind(cur) != .import_declaration {
				return
			}
			if !seen.add_new(u64(cur) + 1) {
				return
			}
			ok, in_local := c.unused_decl_ancestors_ok(cur, in_ext_mod, st.check_params)
			if !ok {
				return
			}
			ic := c.sf.tree.get_node_field_row(cur, &ast.slot_import_clause)
			if ic == mem.nil_node_id {
				return
			}
			iv := c.sf.tree.as_import_clause(ic)
			mut added := false
			if iv.name != mem.nil_node_id && !c.is_unused_underscore_name(iv.name) {
				if c.add_cand_decl_node(ic, iv.name, mut st) {
					added = true
				}
			}
			if iv.named_bindings != mem.nil_node_id {
				nbk := c.sf.kind(iv.named_bindings)
				if nbk == .namespace_import {
					nm := c.sf.tree.name_of(iv.named_bindings)
					if !c.is_unused_underscore_name(nm)
						&& c.add_cand_decl_node(iv.named_bindings, nm, mut st) {
						added = true
					}
				} else if nbk == .named_imports {
					for sp in c.sf.tree.list_slice(c.sf.tree.elements_of(iv.named_bindings)) {
						nm := c.sf.tree.name_of(sp)
						if !c.is_unused_underscore_name(nm)
							&& c.add_cand_decl_node(sp, nm, mut st) {
							added = true
						}
					}
				}
			}
			if added {
				st.push_check_node(cur, in_local)
			}
		}
		.import_equals_declaration {
			if !st.check_locals || (c.sf.tree.modifier_flags_of(decl) & ast.mf_export) != 0 {
				return
			}
			if !seen.add_new(u64(decl) + 1) {
				return
			}
			ok, in_local := c.unused_decl_ancestors_ok(decl, in_ext_mod, st.check_params)
			if !ok {
				return
			}
			nm := c.sf.tree.name_of(decl)
			if nm != mem.nil_node_id && !c.is_unused_underscore_name(nm)
				&& c.add_cand_decl_node(decl, nm, mut st) {
				st.push_check_node(decl, in_local)
			}
		}
		.variable_declaration {
			if !st.check_locals {
				return
			}
			dl := c.sf.tree.parent(decl)
			if dl == mem.nil_node_id || c.sf.kind(dl) != .variable_declaration_list {
				return
			}
			stmt := c.sf.tree.parent(dl)
			if stmt == mem.nil_node_id {
				return
			}
			sk := c.sf.kind(stmt)
			if sk == .variable_statement {
				if (c.sf.tree.modifier_flags_of(stmt) & ast.mf_export) != 0 {
					return
				}
				if !seen.add_new(u64(stmt) + 1) {
					return
				}
				ok, in_local := c.unused_decl_ancestors_ok(stmt, in_ext_mod, st.check_params)
				if !ok || !in_local {
					return
				}
				is_using := (c.sf.tree.flags(dl) & ast.nf_using) != 0
				if c.collect_unused_decl_list_atoms(dl, is_using, mut st) {
					st.push_check_node(stmt, true)
				}
			} else if sk == .for_statement || sk == .for_in_statement || sk == .for_of_statement {
				if c.sf.tree.initializer_of(stmt) != dl {
					return
				}
				if !seen.add_new(u64(stmt) + 1) {
					return
				}
				ok, _ := c.unused_decl_ancestors_ok(stmt, in_ext_mod, st.check_params)
				if !ok {
					return
				}
				is_using := (c.sf.tree.flags(dl) & ast.nf_using) != 0
				if c.collect_unused_decl_list_atoms(dl, sk != .for_statement || is_using, mut st) {
					st.push_check_node(stmt, true)
				}
			}
		}
		.parameter {
			if !st.check_params {
				return
			}
			owner := c.sf.tree.parent(decl)
			if owner == mem.nil_node_id || c.sf.tree.body_of(owner) == mem.nil_node_id {
				return
			}
			ok := c.sf.kind(owner)
			if ok in [.function_declaration, .function_expression, .arrow_function,
				.method_declaration, .get_accessor, .set_accessor, .constructor] {
				c.collect_unused_fn_like(owner, ok, in_ext_mod, mut st, mut seen)
			}
		}
		.type_parameter {
			if !st.check_params {
				return
			}
			owner := c.sf.tree.parent(decl)
			if owner == mem.nil_node_id {
				return
			}
			ok := c.sf.kind(owner)
			match ok {
				.function_declaration, .function_expression, .arrow_function, .method_declaration,
				.get_accessor, .set_accessor, .constructor {
					c.collect_unused_fn_like(owner, ok, in_ext_mod, mut st, mut seen)
				}
				.class_declaration, .class_expression {
					c.collect_unused_class_like(owner, ok, in_ext_mod, mut st, mut seen)
				}
				.interface_declaration, .type_alias_declaration, .js_type_alias_declaration {
					c.collect_unused_type_decl(owner, ok, in_ext_mod, mut st, mut seen)
				}
				.method_signature, .call_signature, .construct_signature, .function_type,
				.constructor_type {
					if !seen.add_new(u64(owner) + 1) {
						return
					}
					anc_ok, in_local := c.unused_decl_ancestors_ok(owner, in_ext_mod,
						st.check_params)
					if anc_ok
						&& c.collect_unused_tparams_atoms(c.sf.tree.type_parameters_of(owner), mut
						st) {
						st.push_check_node(owner, in_local)
					}
				}
				.infer_type {
					if !seen.add_new(u64(owner) + 1) {
						return
					}
					anc_ok, in_local := c.unused_decl_ancestors_ok(owner, in_ext_mod,
						st.check_params)
					if anc_ok {
						tp := c.sf.tree.get_node_field_row(owner, &ast.slot_type_parameter)
						if tp != mem.nil_node_id {
							nm := c.sf.tree.name_of(tp)
							if !c.is_unused_underscore_name(nm)
								&& c.add_cand_decl_node(tp, nm, mut st) {
								st.push_check_node(owner, in_local)
							}
						}
					}
				}
				else {}
			}
		}
		.module_declaration {
			if !st.check_locals || (c.sf.tree.modifier_flags_of(decl) & ast.mf_export) != 0 {
				return
			}
			if !seen.add_new(u64(decl) + 1) {
				return
			}
			ok, in_local := c.unused_decl_ancestors_ok(decl, in_ext_mod, st.check_params)
			if !ok || !in_local {
				return
			}
			nm := c.sf.tree.name_of(decl)
			if nm != mem.nil_node_id && c.sf.kind(nm) == .identifier
				&& c.add_cand_decl_node(decl, nm, mut st) {
				st.push_check_node(decl, true)
			}
		}
		.function_declaration {
			c.collect_unused_fn_like(decl, k, in_ext_mod, mut st, mut seen)
		}
		.class_declaration, .class_expression {
			c.collect_unused_class_like(decl, k, in_ext_mod, mut st, mut seen)
		}
		.interface_declaration, .type_alias_declaration, .js_type_alias_declaration,
		.enum_declaration {
			c.collect_unused_type_decl(decl, k, in_ext_mod, mut st, mut seen)
		}
		else {}
	}
}

@[direct_array_access]
fn (mut c Checker) collect_unused_decls_from_symbols(in_ext_mod bool, mut st UnusedCheckState, mut seen UnusedU64Set) {
	mut want_flags := binder.SymbolFlags(0)
	if st.check_locals {
		want_flags |= binder.sym_alias | binder.sym_variable | binder.sym_function | binder.sym_class
			| binder.sym_interface | binder.sym_type_alias | binder.sym_enum | binder.sym_module
	}
	if st.check_params {
		want_flags |= binder.sym_variable | binder.sym_type_parameter
	}
	n := c.bf.symbols.items.len
	for i in 1 .. n {
		sym := unsafe { &c.bf.symbols.items[i] }
		sf_flags := sym.flags
		if (sf_flags & binder.sym_alias) != 0 && sym.name_atom != mem.empty_atom_id {
			if c.unused_alias_len >= c.unused_alias_cap {
				ap, ac := grow_u32_buf(c.unused_alias_ptr, c.unused_alias_cap, c.unused_alias_len + 1)
				c.unused_alias_ptr = ap
				c.unused_alias_cap = ac
			}
			unsafe {
				c.unused_alias_ptr[c.unused_alias_len] = u32(i)
			}
			c.unused_alias_len++
		}
		if (sf_flags & want_flags) == 0 || sym.decl_len == 0 {
			continue
		}
		dlen := int(sym.decl_len)
		for di := 0; di < dlen; di++ {
			decl := if dlen == 1 {
				mem.NodeId(sym.decl_start)
			} else {
				c.bf.decl_at(mem.SymbolId(i), di)
			}
			if decl == mem.nil_node_id {
				continue
			}
			c.collect_unused_decl_node(decl, in_ext_mod, mut st, mut seen)
		}
	}
}

@[direct_array_access]
fn (c &Checker) sort_unused_check_nodes_raw(nodes &u32, n int) {
	mut gap := n >> 1
	for gap > 0 {
		for i := gap; i < n; i++ {
			val := unsafe { nodes[i] }
			val_id := val & 0x7fff_ffff
			val_pos := c.sf.pos(mem.NodeId(val_id))
			mut j := i
			for j >= gap {
				prev := unsafe { nodes[j - gap] }
				prev_id := prev & 0x7fff_ffff
				prev_pos := c.sf.pos(mem.NodeId(prev_id))
				if prev_pos < val_pos || (prev_pos == val_pos && prev_id <= val_id) {
					break
				}
				unsafe {
					nodes[j] = prev
				}
				j -= gap
			}
			unsafe {
				nodes[j] = val
			}
		}
		gap >>= 1
	}
}

@[inline]
fn (mut c Checker) mark_unused_sym_used(sym_id GlobalSymbolId, mut st UnusedCheckState) {
	if sym_id == nil_global_symbol_id || st.is_sym_used(sym_id) {
		return
	}
	cs := c.env.get_symbol_compact(sym_id)
	st.mark_sym_used_and_dec(sym_id, cs.name_atom)
	if (cs.flags & binder.sym_alias) != 0 {
		resolved := c.resolve_alias(sym_id)
		if resolved != nil_global_symbol_id && !st.is_sym_used(resolved) {
			rcs := c.env.get_symbol_compact(resolved)
			st.mark_sym_used_and_dec(resolved, rcs.name_atom)
		}
	}
}

@[inline]
fn (mut c Checker) resolve_unused_ident_ref(node mem.NodeId, atom mem.AtomId, meaning binder.SymbolFlags, pref_tag u64, mut st UnusedCheckState) {
	if !st.cand_map.has_active(atom) {
		return
	}
	if u32(c.sf.file_id) > 0 && u32(c.sf.file_id) < 65536 && u32(node) > 0
		&& u32(node) < 0x1000_0000 {
		rkey := (u64(u32(c.sf.file_id)) << 32) | (u64(u32(node)) << 4) | pref_tag
		if c.store.shared {
			if cached := c.res_sym_l1_get(rkey) {
				if cached > 1 {
					c.mark_unused_sym_used(GlobalSymbolId(cached - 1), mut st)
					return
				}
			} else if cached := c.res_sym_l2_get(rkey) {
				if cached > 1 {
					c.mark_unused_sym_used(GlobalSymbolId(cached - 1), mut st)
					return
				}
			}
		} else if pref_tag == 1 && c.checking_file_idx >= 0 && c.file_idx == c.checking_file_idx
			&& voidptr(c.st_cur_sym_sf) == voidptr(c.sf) && c.st_cur_sym_file == c.checking_file_idx {
			dnid := st_node_dense_idx(c.sf, node)
			if dnid > 0 && dnid < c.st_cur_sym_len {
				cached := unsafe { c.st_cur_sym[dnid] }
				if cached > 1 {
					c.mark_unused_sym_used(GlobalSymbolId(cached - 1), mut st)
					return
				}
			}
		} else if cached := c.store.resolved_sym_cache.get(rkey) {
			if cached > 1 {
				c.mark_unused_sym_used(GlobalSymbolId(cached - 1), mut st)
				return
			}
		}
	}
	mut sym_id := c.resolve_name_atom(node, atom, if pref_tag == 0 {
		binder.sym_value | binder.sym_alias
	} else {
		meaning
	})
	if sym_id == nil_global_symbol_id && pref_tag == 0 {
		sym_id = c.resolve_name_atom(node, atom, meaning)
	}
	c.mark_unused_sym_used(sym_id, mut st)
}

@[inline]
fn (mut st UnusedCheckState) mark_priv_key_used(key u64) {
	if st.used_priv_keys.add_new(key) && st.priv_keys.has(key) && st.priv_rem > 0 {
		st.priv_rem--
		if st.priv_rem == 0 && !st.has_non_ident_priv {
			st.has_priv_names = false
		}
	}
}

fn (mut c Checker) mark_priv_member_access(expr_node mem.NodeId, name_node mem.NodeId, mut st UnusedCheckState) {
	if name_node == mem.nil_node_id || !st.has_priv_names {
		return
	}
	nk := c.sf.kind(name_node)
	is_priv_id := nk == .private_identifier
	if nk == .identifier || is_priv_id {
		atom := c.sf.tree.identifier_atom(name_node)
		if atom == mem.empty_atom_id {
			return
		}
		if !st.priv_atoms.has(atom) {
			return
		}
		unw := binder.skip_parentheses(c.sf, expr_node)
		if unw != mem.nil_node_id && c.sf.kind(unw) in [.this_keyword, .super_keyword] {
			mut cls := binder.get_containing_class(c.sf, expr_node)
			if is_priv_id {
				for cls != mem.nil_node_id {
					st.mark_priv_key_used((u64(cls) << 32) | u64(atom))
					cls = binder.get_containing_class(c.sf, c.sf.tree.parent(cls))
				}
			} else if cls != mem.nil_node_id {
				st.mark_priv_key_used((u64(cls) << 32) | u64(atom))
			}
			return
		}
		prev_sup := c.suppress_errors
		prev_hit := c.suppressed_diag_hit
		c.suppress_errors = true
		lhs_ty := c.check_expression(expr_node)
		c.suppress_errors = prev_sup
		c.suppressed_diag_hit = prev_hit || c.suppressed_diag_hit
		if lhs_ty != mem.nil_type_id {
			lsym := c.store.get(lhs_ty).symbol_id()
			if lsym != nil_global_symbol_id {
				cs := c.env.get_symbol_compact(lsym)
				if cs.value_file == c.sf.file_id && cs.value_decl != mem.nil_node_id {
					st.mark_priv_key_used((u64(cs.value_decl) << 32) | u64(atom))
				}
			}
		}
		return
	}
	if !st.has_non_ident_priv {
		return
	}
	pname := c.get_property_name_text(name_node)
	if pname == '' || !st.priv_non_ident[pname] {
		return
	}
	unw := binder.skip_parentheses(c.sf, expr_node)
	if unw != mem.nil_node_id && c.sf.kind(unw) in [.this_keyword, .super_keyword] {
		cls := binder.get_containing_class(c.sf, expr_node)
		if cls != mem.nil_node_id {
			st.used_priv_str['${cls}:${pname}'] = true
		}
		return
	}
	prev_sup := c.suppress_errors
	prev_hit := c.suppressed_diag_hit
	c.suppress_errors = true
	lhs_ty := c.check_expression(expr_node)
	c.suppress_errors = prev_sup
	c.suppressed_diag_hit = prev_hit || c.suppressed_diag_hit
	if lhs_ty != mem.nil_type_id {
		lsym := c.store.get(lhs_ty).symbol_id()
		if lsym != nil_global_symbol_id {
			cs := c.env.get_symbol_compact(lsym)
			if cs.value_file == c.sf.file_id && cs.value_decl != mem.nil_node_id {
				st.used_priv_str['${cs.value_decl}:${pname}'] = true
			}
		}
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) collect_unused_refs_in_node(node mem.NodeId, mut st UnusedCheckState) {
	if node == mem.nil_node_id || (st.cand_map.active_atoms == 0 && !st.has_priv_names) {
		return
	}
	k := c.sf.kind(node)
	if st.cand_map.active_atoms == 0
		&& (is_unused_pure_type_or_sig_kind(k)
			|| k in [.interface_declaration, .type_alias_declaration, .js_type_alias_declaration,
				.enum_declaration, .export_declaration]) {
		return
	}
	mut skip_name := mem.nil_node_id
	match k {
		.identifier {
			if st.cand_map.active_atoms > 0 {
				atom := c.sf.tree.identifier_atom(node)
				if atom != mem.empty_atom_id {
					c.resolve_unused_ident_ref(node, atom, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias,
						0, mut st)
				}
			}
			return
		}
		.binary_expression {
			be := c.sf.tree.as_binary_expr(node)
			if be.operator_token != mem.nil_node_id && c.sf.kind(be.operator_token) == .equals_token {
				c.collect_unused_refs_in_node(be.right, mut st)
				lhs := binder.skip_parentheses(c.sf, be.left)
				if lhs != mem.nil_node_id {
					lk := c.sf.kind(lhs)
					if lk == .identifier {
						return
					}
					if lk == .property_access_expression {
						pa := c.sf.tree.as_property_access_expr(lhs)
						c.collect_unused_refs_in_node(pa.expression, mut st)
						return
					}
					c.collect_unused_refs_in_node(be.left, mut st)
				}
				return
			}
		}
		.property_access_expression {
			pa := c.sf.tree.as_property_access_expr(node)
			c.collect_unused_refs_in_node(pa.expression, mut st)
			if st.has_priv_names {
				c.mark_priv_member_access(pa.expression, pa.name, mut st)
			}
			return
		}
		.qualified_name {
			left := c.sf.tree.get_node_field_row(node, &ast.slot_left)
			c.collect_unused_refs_in_node(left, mut st)
			return
		}
		.expression_with_type_arguments {
			expr := c.sf.tree.expression_of(node)
			if expr != mem.nil_node_id {
				parent := c.sf.tree.parent(node)
				is_type_heritage := parent != mem.nil_node_id
					&& c.sf.kind(parent) == .heritage_clause
					&& (unsafe { ast.SyntaxKind(u16(c.sf.tree.get_field_row(parent, &ast.slot_token))) } == .implements_keyword
						|| (c.sf.tree.parent(parent) != mem.nil_node_id
							&& c.sf.kind(c.sf.tree.parent(parent)) == .interface_declaration))
				if is_type_heritage && c.sf.kind(expr) == .identifier {
					atom := c.sf.tree.identifier_atom(expr)
					if atom != mem.empty_atom_id {
						c.resolve_unused_ident_ref(expr, atom, binder.sym_type | binder.sym_namespace | binder.sym_alias,
							2, mut st)
					}
				} else {
					c.collect_unused_refs_in_node(expr, mut st)
				}
			}
			for ta in c.sf.tree.list_slice(c.sf.tree.type_arguments_of(node)) {
				c.collect_unused_refs_in_node(ta, mut st)
			}
			return
		}
		.type_reference {
			tr := c.sf.tree.as_type_reference(node)
			if tr.type_name != mem.nil_node_id {
				if c.sf.kind(tr.type_name) == .identifier {
					atom := c.sf.tree.identifier_atom(tr.type_name)
					if atom != mem.empty_atom_id {
						c.resolve_unused_ident_ref(tr.type_name, atom, binder.sym_type | binder.sym_namespace | binder.sym_alias,
							2, mut st)
					}
				} else {
					c.collect_unused_refs_in_node(tr.type_name, mut st)
				}
			}
			targs := c.sf.tree.list_slice(tr.type_arguments)
			for ta in targs {
				c.collect_unused_refs_in_node(ta, mut st)
			}
			return
		}
		.type_query {
			en := c.sf.tree.get_node_field_row(node, &ast.slot_expr_name)
			if en != mem.nil_node_id {
				if c.sf.kind(en) == .identifier {
					atom := c.sf.tree.identifier_atom(en)
					if atom != mem.empty_atom_id {
						c.resolve_unused_ident_ref(en, atom, binder.sym_value | binder.sym_namespace | binder.sym_alias,
							3, mut st)
					}
				} else {
					c.collect_unused_refs_in_node(en, mut st)
				}
			}
			for ta in c.sf.tree.list_slice(c.sf.tree.type_arguments_of(node)) {
				c.collect_unused_refs_in_node(ta, mut st)
			}
			return
		}
		.shorthand_property_assignment {
			if st.cand_map.active_atoms > 0 {
				nm := c.sf.tree.name_of(node)
				if nm != mem.nil_node_id && c.sf.kind(nm) == .identifier {
					atom := c.sf.tree.identifier_atom(nm)
					if atom != mem.empty_atom_id {
						c.resolve_unused_ident_ref(nm, atom, binder.sym_value | binder.sym_alias,
							0, mut st)
					}
				}
			}
			return
		}
		.property_assignment {
			nm := c.sf.tree.name_of(node)
			if nm != mem.nil_node_id && c.sf.kind(nm) == .computed_property_name {
				c.collect_unused_refs_in_node(c.sf.tree.expression_of(nm), mut st)
			}
			c.collect_unused_refs_in_node(c.sf.tree.initializer_of(node), mut st)
			return
		}
		.import_declaration {
			return
		}
		.import_equals_declaration {
			mref := c.sf.tree.get_node_field_row(node, &ast.slot_module_reference)
			if mref != mem.nil_node_id && c.sf.kind(mref) != .external_module_reference {
				c.collect_unused_refs_in_node(mref, mut st)
			}
			return
		}
		.export_declaration {
			ev := c.sf.tree.as_export_decl(node)
			if ev.module_specifier == mem.nil_node_id && ev.export_clause != mem.nil_node_id
				&& c.sf.kind(ev.export_clause) == .named_exports {
				for sp in c.sf.tree.list_slice(c.sf.tree.elements_of(ev.export_clause)) {
					prop_name := c.sf.tree.get_node_field_row(sp, &ast.slot_property_name)
					local_name := c.sf.tree.name_of(sp)
					t_node := if prop_name != mem.nil_node_id { prop_name } else { local_name }
					if t_node != mem.nil_node_id {
						mut sym_id := nil_global_symbol_id
						if c.sf.kind(t_node) == .identifier {
							atom := c.sf.tree.identifier_atom(t_node)
							if atom != mem.empty_atom_id && st.cand_map.has_active(atom) {
								sym_id = c.resolve_name_atom(sp, atom, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
							}
						} else {
							tname := c.sf.tree.text_of(t_node)
							if tname != '' {
								sym_id = c.resolve_name(sp, tname, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias)
							}
						}
						if sym_id != nil_global_symbol_id {
							c.mark_unused_sym_used(sym_id, mut st)
						}
					}
				}
			}
			return
		}
		.variable_declaration, .parameter, .binding_element, .type_parameter, .enum_member,
		.property_declaration, .property_signature, .method_signature, .function_declaration,
		.function_expression, .arrow_function, .method_declaration, .get_accessor, .set_accessor,
		.constructor, .class_declaration, .class_expression, .interface_declaration,
		.type_alias_declaration, .js_type_alias_declaration, .enum_declaration, .module_declaration, .labeled_statement {
			skip_name = c.sf.tree.name_of(node)
		}
		else {}
	}
	cls := c.sf.tree.class(node)
	mut walk := ast.class_walk[cls]
	if walk == 0 {
		return
	}
	mut slot_idx := 0
	for walk != 0 {
		if st.cand_map.active_atoms == 0 && !st.has_priv_names {
			return
		}
		code := u8(walk & 0xf)
		if code != ast.walk_token {
			val := c.sf.tree.slot(node, slot_idx)
			if val != 0 {
				if code == ast.walk_node_list || code == ast.walk_modifier_list
					|| code == ast.walk_parameters || code == ast.walk_top_level_statements {
					list_id := mem.NodeListId(val)
					if list_id > mem.empty_node_list_id {
						meta := c.sf.tree.list_meta(list_id)
						start := int(meta.start)
						end := start + int(meta.len)
						for li in start .. end {
							ch := c.sf.tree.list_nodes[li]
							if ch == mem.nil_node_id {
								continue
							}
							if skip_name != mem.nil_node_id && ch == skip_name {
								if c.sf.kind(ch) == .computed_property_name {
									c.collect_unused_refs_in_node(c.sf.tree.expression_of(ch), mut
										st)
								} else if binder.is_binding_pattern(c.sf, ch) {
									c.collect_unused_refs_in_node(ch, mut st)
								}
								continue
							}
							if ast.class_walk[c.sf.tree.class(ch)] == 0 {
								if st.cand_map.active_atoms > 0 && c.sf.kind(ch) == .identifier {
									atom := c.sf.tree.identifier_atom(ch)
									if atom != mem.empty_atom_id {
										c.resolve_unused_ident_ref(ch, atom, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias,
											0, mut st)
									}
								}
								continue
							}
							c.collect_unused_refs_in_node(ch, mut st)
						}
					}
				} else if code != ast.walk_stop {
					ch := mem.NodeId(val)
					if skip_name != mem.nil_node_id && ch == skip_name {
						if c.sf.kind(ch) == .computed_property_name {
							c.collect_unused_refs_in_node(c.sf.tree.expression_of(ch), mut st)
						} else if binder.is_binding_pattern(c.sf, ch) {
							c.collect_unused_refs_in_node(ch, mut st)
						}
					} else if ast.class_walk[c.sf.tree.class(ch)] == 0 {
						if st.cand_map.active_atoms > 0 && c.sf.kind(ch) == .identifier {
							atom := c.sf.tree.identifier_atom(ch)
							if atom != mem.empty_atom_id {
								c.resolve_unused_ident_ref(ch, atom, binder.sym_value | binder.sym_type | binder.sym_namespace | binder.sym_alias,
									0, mut st)
							}
						}
					} else {
						c.collect_unused_refs_in_node(ch, mut st)
					}
				}
			}
		}
		walk >>= 4
		slot_idx++
	}
}

fn (c &Checker) is_unused_underscore_name(name_node mem.NodeId) bool {
	if name_node == mem.nil_node_id || c.sf.kind(name_node) != .identifier {
		return false
	}
	txt := c.sf.tree.identifier_text(name_node)
	return txt.len > 0 && txt[0] == `_`
}

fn (mut c Checker) is_symbol_unused(decl_node mem.NodeId, st &UnusedCheckState) bool {
	sym_id := c.get_resolved_symbol(decl_node)
	if sym_id == nil_global_symbol_id {
		return false
	}
	if st.is_sym_used(sym_id) {
		return false
	}
	cs := c.env.get_symbol_compact(sym_id)
	if cs.export_symbol != nil_global_symbol_id {
		return false
	}
	return true
}

fn (mut c Checker) is_priv_member_used(cls_node mem.NodeId, name_node mem.NodeId, pname string, st &UnusedCheckState) bool {
	nk := c.sf.kind(name_node)
	if nk == .identifier || nk == .private_identifier {
		atom := c.sf.tree.identifier_atom(name_node)
		return st.used_priv_keys.has((u64(cls_node) << 32) | u64(atom))
	}
	return st.has_non_ident_priv && st.used_priv_str['${cls_node}:${pname}']
}

fn (mut c Checker) check_unused_type_params(tparams_list mem.NodeListId, mut st UnusedCheckState) {
	if !st.check_params || tparams_list <= mem.empty_node_list_id {
		return
	}
	tparams := c.sf.tree.list_slice(tparams_list)
	if tparams.len == 0 {
		return
	}
	mut unused_list := []mem.NodeId{}
	for tp in tparams {
		nm := c.sf.tree.name_of(tp)
		if !c.is_unused_underscore_name(nm) && c.is_symbol_unused(tp, &st) {
			unused_list << tp
		}
	}
	if unused_list.len == 0 {
		return
	}
	if tparams.len > 1 && unused_list.len == tparams.len {
		start_pos := c.sf.pos(tparams[0])
		end_pos := c.sf.end(tparams[tparams.len - 1])
		c.error_at_range(start_pos, end_pos, 6205)
	} else {
		for tp in unused_list {
			nm := c.sf.tree.name_of(tp)
			c.error_at_node(tp, 6196, c.sf.tree.identifier_text(nm))
		}
	}
	unsafe {
		unused_list.free()
	}
}

fn (mut c Checker) check_unused_binding_pattern(pat mem.NodeId, allow_underscore bool, mut st UnusedCheckState) {
	elems := c.sf.tree.list_slice(c.sf.tree.elements_of(pat))
	if elems.len == 0 {
		return
	}
	is_obj_pat := c.sf.kind(pat) == .object_binding_pattern
	has_rest_last := is_obj_pat && elems.len > 1
		&& c.sf.tree.get_node_field_row(elems[elems.len - 1], &ast.slot_dot_dot_dot_token) != mem.nil_node_id
	mut unused := []mem.NodeId{}
	mut checked_cnt := 0
	for ei, el in elems {
		nm := c.sf.tree.name_of(el)
		if nm == mem.nil_node_id {
			continue
		}
		if has_rest_last && ei < elems.len - 1 {
			continue
		}
		checked_cnt++
		if binder.is_binding_pattern(c.sf, nm) {
			c.check_unused_binding_pattern(nm, allow_underscore, mut st)
			continue
		}
		prop_n := c.sf.tree.get_node_field_row(el, &ast.slot_property_name)
		el_allow_under := allow_underscore || !is_obj_pat || prop_n != mem.nil_node_id
		if el_allow_under && c.is_unused_underscore_name(nm) {
			continue
		}
		if c.is_symbol_unused(el, &st) {
			unused << el
		}
	}
	if unused.len == 0 {
		return
	}
	if checked_cnt > 1 && unused.len == checked_cnt && unused.len == elems.len {
		c.error_at_node(pat, 6198)
	} else {
		for el in unused {
			nm := c.sf.tree.name_of(el)
			c.error_at_node(nm, 6133, c.sf.tree.identifier_text(nm))
		}
	}
	unsafe {
		unused.free()
	}
}

fn (mut c Checker) check_unused_var_decl_list(decl_list mem.NodeId, is_for_in_of bool, is_using bool, mut st UnusedCheckState) {
	if !st.check_locals || decl_list == mem.nil_node_id {
		return
	}
	decls := c.sf.tree.list_slice(c.sf.tree.get_list_field_row(decl_list, &ast.slot_declarations))
	if decls.len == 0 {
		return
	}
	allow_under := is_for_in_of || is_using
	mut all_unused := decls.len > 1
	mut unused := []mem.NodeId{}
	for d in decls {
		nm := c.sf.tree.name_of(d)
		if nm == mem.nil_node_id {
			all_unused = false
			continue
		}
		if binder.is_binding_pattern(c.sf, nm) {
			all_unused = false
			c.check_unused_binding_pattern(nm, allow_under, mut st)
			continue
		}
		if allow_under && c.is_unused_underscore_name(nm) {
			all_unused = false
			continue
		}
		if c.is_symbol_unused(d, &st) {
			unused << d
		} else {
			all_unused = false
		}
	}
	if unused.len == 0 {
		return
	}
	if decls.len > 1 && all_unused && unused.len == decls.len {
		c.error_at_node(decl_list, 6199)
	} else {
		for d in unused {
			nm := c.sf.tree.name_of(d)
			c.error_at_node(nm, 6133, c.sf.tree.identifier_text(nm))
		}
	}
	unsafe {
		unused.free()
	}
}

fn (mut c Checker) check_unused_params(params_list mem.NodeListId, mut st UnusedCheckState) {
	if !st.check_params || params_list <= mem.empty_node_list_id {
		return
	}
	params := c.sf.tree.list_slice(params_list)
	for p in params {
		p_mods := c.sf.tree.modifier_flags_of(p)
		if (p_mods & (ast.mf_public | ast.mf_private | ast.mf_protected | ast.mf_readonly)) != 0 {
			continue
		}
		nm := c.sf.tree.name_of(p)
		if nm == mem.nil_node_id {
			continue
		}
		if c.sf.kind(nm) == .this_keyword
			|| (c.sf.kind(nm) == .identifier && c.sf.tree.identifier_text(nm) == 'this') {
			continue
		}
		if binder.is_binding_pattern(c.sf, nm) {
			c.check_unused_binding_pattern(nm, true, mut st)
			continue
		}
		if c.is_unused_underscore_name(nm) {
			continue
		}
		if c.is_symbol_unused(p, &st) {
			c.error_at_node(nm, 6133, c.sf.tree.identifier_text(nm))
		}
	}
}

fn (mut c Checker) check_unused_class_members(cls_node mem.NodeId, members []mem.NodeId, mut st UnusedCheckState) {
	if !st.check_locals || !st.has_priv_names {
		return
	}
	for m in members {
		mk := c.sf.kind(m)
		if mk == .constructor {
			for p in c.sf.tree.list_slice(c.sf.tree.parameters_of(m)) {
				if (c.sf.tree.modifier_flags_of(p) & ast.mf_private) != 0 {
					pn := c.sf.tree.name_of(p)
					if pn != mem.nil_node_id && !binder.is_binding_pattern(c.sf, pn) {
						pname := c.get_property_name_text(pn)
						if pname != '' && !c.is_priv_member_used(cls_node, pn, pname, &st) {
							c.error_at_node(pn, 6133, pname)
						}
					}
				}
			}
			continue
		}
		if mk !in [.property_declaration, .method_declaration, .get_accessor, .set_accessor] {
			continue
		}
		if (binder.get_combined_node_flags(c.sf, m) & ast.nf_ambient) != 0 {
			continue
		}
		mn := c.sf.tree.name_of(m)
		if mn == mem.nil_node_id {
			continue
		}
		is_priv := (c.sf.tree.modifier_flags_of(m) & ast.mf_private) != 0
			|| c.sf.kind(mn) == .private_identifier
		if !is_priv {
			continue
		}
		pname := c.get_property_name_text(mn)
		if pname == '' {
			continue
		}
		if mk == .set_accessor {
			mut has_getter := false
			for m2 in members {
				if m2 != m && c.sf.kind(m2) == .get_accessor
					&& (c.sf.tree.modifier_flags_of(m2) & ast.mf_static) == (c.sf.tree.modifier_flags_of(m) & ast.mf_static)
					&& c.get_property_name_text(c.sf.tree.name_of(m2)) == pname {
					has_getter = true
					break
				}
			}
			if has_getter {
				continue
			}
		}
		if !c.is_priv_member_used(cls_node, mn, pname, &st) {
			c.error_at_node(mn, 6133, pname)
		}
	}
}

fn (mut c Checker) check_unused_import_decl(node mem.NodeId, mut st UnusedCheckState) {
	if !st.check_locals {
		return
	}
	ic := c.sf.tree.get_node_field_row(node, &ast.slot_import_clause)
	if ic == mem.nil_node_id {
		return
	}
	iv := c.sf.tree.as_import_clause(ic)
	mut decl_cnt := 0
	mut unused := []mem.NodeId{}
	if iv.name != mem.nil_node_id {
		decl_cnt++
		if !c.is_unused_underscore_name(iv.name) && c.is_symbol_unused(ic, &st) {
			unused << iv.name
		}
	}
	if iv.named_bindings != mem.nil_node_id {
		nbk := c.sf.kind(iv.named_bindings)
		if nbk == .namespace_import {
			decl_cnt++
			nm := c.sf.tree.name_of(iv.named_bindings)
			if !c.is_unused_underscore_name(nm) && c.is_symbol_unused(iv.named_bindings, &st) {
				unused << nm
			}
		} else if nbk == .named_imports {
			specs := c.sf.tree.list_slice(c.sf.tree.elements_of(iv.named_bindings))
			for sp in specs {
				decl_cnt++
				nm := c.sf.tree.name_of(sp)
				if !c.is_unused_underscore_name(nm) && c.is_symbol_unused(sp, &st) {
					unused << nm
				}
			}
		}
	}
	if unused.len == 0 {
		return
	}
	if decl_cnt > 1 && unused.len == decl_cnt {
		c.error_at_node(node, 6192)
	} else {
		for nm in unused {
			c.error_at_node(nm, 6133, c.sf.tree.identifier_text(nm))
		}
	}
	unsafe {
		unused.free()
	}
}

@[direct_array_access; noinline]
fn (mut c Checker) check_unused_entry(node mem.NodeId, in_local_scope bool, mut st UnusedCheckState) {
	if node == mem.nil_node_id {
		return
	}
	k := c.sf.kind(node)
	match k {
		.import_declaration {
			c.check_unused_import_decl(node, mut st)
		}
		.import_equals_declaration {
			if st.check_locals && (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
				nm := c.sf.tree.name_of(node)
				if nm != mem.nil_node_id && !c.is_unused_underscore_name(nm)
					&& c.is_symbol_unused(node, &st) {
					c.error_at_node(nm, 6133, c.sf.tree.identifier_text(nm))
				}
			}
		}
		.variable_statement {
			if in_local_scope && (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
				dl := c.sf.tree.get_node_field_row(node, &ast.slot_declaration_list)
				is_using := dl != mem.nil_node_id && (c.sf.tree.flags(dl) & ast.nf_using) != 0
				c.check_unused_var_decl_list(dl, false, is_using, mut st)
			}
		}
		.for_statement, .for_in_statement, .for_of_statement {
			init_n := c.sf.tree.initializer_of(node)
			if init_n != mem.nil_node_id && c.sf.kind(init_n) == .variable_declaration_list {
				is_using := (c.sf.tree.flags(init_n) & ast.nf_using) != 0
				c.check_unused_var_decl_list(init_n, k != .for_statement, is_using, mut st)
			}
		}
		.module_declaration {
			if in_local_scope && st.check_locals
				&& (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
				nm := c.sf.tree.name_of(node)
				if nm != mem.nil_node_id && c.sf.kind(nm) == .identifier
					&& c.is_symbol_unused(node, &st) {
					c.error_at_node(nm, 6133, c.sf.tree.identifier_text(nm))
				}
			}
		}
		.function_declaration, .function_expression, .arrow_function, .method_declaration,
		.get_accessor, .set_accessor, .constructor {
			if k == .function_declaration && in_local_scope && st.check_locals
				&& (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
				nm := c.sf.tree.name_of(node)
				if nm != mem.nil_node_id && c.is_symbol_unused(node, &st) {
					sym_id := c.get_resolved_symbol(node)
					mut is_first := true
					if sym_id != nil_global_symbol_id {
						if d0 := c.env.symbol_decl_at(sym_id, 0) {
							is_first = d0.file_id == c.sf.file_id && d0.node == node
						}
					}
					if is_first {
						c.error_at_node(nm, 6133, c.sf.tree.identifier_text(nm))
					}
				}
			}
			if st.check_params {
				c.check_unused_type_params(c.sf.tree.type_parameters_of(node), mut st)
				if c.sf.tree.body_of(node) != mem.nil_node_id {
					c.check_unused_params(c.sf.tree.parameters_of(node), mut st)
				}
			}
		}
		.class_declaration, .class_expression {
			if k == .class_declaration && in_local_scope && st.check_locals
				&& (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
				nm := c.sf.tree.name_of(node)
				if nm != mem.nil_node_id && c.is_symbol_unused(node, &st) {
					c.error_at_node(nm, 6196, c.sf.tree.identifier_text(nm))
				}
			}
			cd := c.sf.tree.as_class_decl(node)
			if st.check_params {
				c.check_unused_type_params(cd.type_parameters, mut st)
			}
			if st.check_locals {
				members := c.sf.tree.list_slice(cd.members)
				c.check_unused_class_members(node, members, mut st)
			}
		}
		.interface_declaration, .type_alias_declaration, .js_type_alias_declaration, .enum_declaration {
			if in_local_scope && st.check_locals
				&& (c.sf.tree.modifier_flags_of(node) & ast.mf_export) == 0 {
				nm := c.sf.tree.name_of(node)
				if nm != mem.nil_node_id && c.is_symbol_unused(node, &st) {
					sym_id := c.get_resolved_symbol(node)
					mut is_first := true
					if sym_id != nil_global_symbol_id {
						if d0 := c.env.symbol_decl_at(sym_id, 0) {
							is_first = d0.file_id == c.sf.file_id && d0.node == node
						}
					}
					if is_first {
						c.error_at_node(nm, 6196, c.sf.tree.identifier_text(nm))
					}
				}
			}
			if k != .enum_declaration && st.check_params {
				c.check_unused_type_params(c.sf.tree.type_parameters_of(node), mut st)
			}
		}
		.method_signature, .call_signature, .construct_signature, .function_type,
		.constructor_type {
			if st.check_params {
				c.check_unused_type_params(c.sf.tree.type_parameters_of(node), mut st)
			}
		}
		.infer_type {
			if st.check_params {
				tp := c.sf.tree.get_node_field_row(node, &ast.slot_type_parameter)
				if tp != mem.nil_node_id {
					nm := c.sf.tree.name_of(tp)
					if !c.is_unused_underscore_name(nm) && c.is_symbol_unused(tp, &st) {
						c.error_at_node(nm, 6196, c.sf.tree.identifier_text(nm))
					}
				}
			}
		}
		else {}
	}
}

fn is_external_module_name_relative(module_name string) bool {
	if module_name == '.' || module_name == '..' || module_name.starts_with('./')
		|| module_name.starts_with('../') || module_name.starts_with('.\\')
		|| module_name.starts_with('..\\') || module_name.starts_with('/')
		|| module_name.starts_with('\\') {
		return true
	}
	if module_name.len >= 3 && module_name[1] == `:`
		&& (module_name[2] == `/` || module_name[2] == `\\`) {
		ch := module_name[0]
		return (ch >= `a` && ch <= `z`) || (ch >= `A` && ch <= `Z`)
	}
	return false
}

fn (c &Checker) is_private_within_ambient(node mem.NodeId) bool {
	if node == mem.nil_node_id {
		return false
	}
	is_amb := c.sf.is_declaration_file || (c.sf.tree.flags(node) & ast.nf_ambient) != 0
	if !is_amb {
		return false
	}
	if (c.sf.tree.modifier_flags_of(node) & ast.mf_private) != 0 {
		return true
	}
	nm := c.sf.tree.name_of(node)
	return nm != mem.nil_node_id && c.sf.kind(nm) == .private_identifier
}

@[noinline]
fn (mut c Checker) check_ambient_block_statements(stmts []mem.NodeId) {
	for st in stmts {
		sk := c.sf.kind(st)
		match sk {
			.empty_statement, .expression_statement, .if_statement, .do_statement,
			.while_statement,
			.for_statement, .for_in_statement, .for_of_statement, .continue_statement,
			.break_statement, .return_statement, .with_statement, .switch_statement,
			.labeled_statement, .throw_statement, .try_statement, .debugger_statement {
				c.error_at_node(st, 1036)
				return
			}
			else {}
		}
	}
}

fn (c &Checker) node_can_be_decorated(legacy bool, node mem.NodeId, parent mem.NodeId, grandparent mem.NodeId) bool {
	nm := c.sf.tree.name_of(node)
	if legacy && nm != mem.nil_node_id && c.sf.kind(nm) == .private_identifier {
		return false
	}
	k := c.sf.kind(node)
	match k {
		.class_declaration {
			return true
		}
		.class_expression {
			return !legacy
		}
		.property_declaration {
			if parent == mem.nil_node_id {
				return false
			}
			pk := c.sf.kind(parent)
			if legacy {
				return pk == .class_declaration
			}
			mflags := c.sf.tree.modifier_flags_of(node)
			return (pk == .class_declaration || pk == .class_expression)
				&& (mflags & (ast.mf_abstract | ast.mf_ambient)) == 0 && !c.sf.is_declaration_file
		}
		.get_accessor, .set_accessor, .method_declaration {
			if parent == mem.nil_node_id || c.sf.tree.body_of(node) == mem.nil_node_id {
				return false
			}
			pk := c.sf.kind(parent)
			return if legacy {
				pk == .class_declaration
			} else {
				pk == .class_declaration || pk == .class_expression
			}
		}
		.parameter {
			if !legacy || parent == mem.nil_node_id || grandparent == mem.nil_node_id {
				return false
			}
			if c.sf.kind(grandparent) != .class_declaration || c.sf.tree.body_of(parent) == mem.nil_node_id {
				return false
			}
			pk := c.sf.kind(parent)
			if pk != .constructor && pk != .method_declaration && pk != .set_accessor {
				return false
			}
			return nm == mem.nil_node_id || c.sf.tree.text_of(nm) != 'this'
		}
		else {
			return false
		}
	}
}

@[noinline]
fn (mut c Checker) check_grammar_decorators(node mem.NodeId, parent mem.NodeId, grandparent mem.NodeId) bool {
	if c.sf.is_js() {
		return false
	}
	mods_list := c.sf.tree.get_list_field_row(node, &ast.slot_modifiers)
	if mods_list == mem.nil_node_list_id {
		return false
	}
	mods := c.sf.tree.list_slice(mods_list)
	if mods.len == 0 {
		return false
	}
	mut has_dec := false
	for m in mods {
		if c.sf.kind(m) == .decorator {
			has_dec = true
			break
		}
	}
	if !has_dec {
		return false
	}
	legacy := c.env.options.experimental_decorators.is_true()
	mut flags := ast.ModifierFlags(0)
	for m in mods {
		mk := c.sf.kind(m)
		if mk == .decorator {
			if !c.node_can_be_decorated(legacy, node, parent, grandparent) {
				if c.sf.kind(node) == .method_declaration
					&& c.sf.tree.body_of(node) == mem.nil_node_id
					&& parent != mem.nil_node_id
					&& c.sf.kind(parent) in [.class_declaration, .class_expression] {
					c.error_at_node(m, 1249)
				} else {
					c.error_at_node(m, 1206)
				}
				return true
			}
			if (flags & ~(ast.mf_export | ast.mf_default | ast.mf_decorator)) != 0 {
				c.error_at_node(m, 1206)
				return true
			}
			flags |= ast.mf_decorator
		} else {
			flags |= ast.modifier_to_flag(mk)
		}
	}
	for m in mods {
		if c.sf.kind(m) == .decorator {
			dexpr := c.sf.tree.expression_of(m)
			if dexpr != mem.nil_node_id {
				outer_async := c.is_decorator_outer_async(m)
				c.check_decorator_await(dexpr, outer_async)
				unw := binder.skip_parentheses(c.sf, dexpr)
				if legacy && c.sf.kind(node) in [.class_declaration, .class_expression]
					&& c.sf.kind(unw) != .call_expression {
					dty := c.check_expression(dexpr)
					if dty != mem.nil_type_id && dty != c.store.error_type
						&& (c.store.flags(dty) & (tf_any | tf_unknown)) == 0 {
						sigs := c.get_call_signatures_of_type(dty)
						if sigs.len == 0 {
							c.emit_decorator_not_callable(dexpr, 1238, dty)
						} else {
							unsafe {
								sigs.free()
							}
						}
					}
				}
			}
		}
	}
	return false
}

fn (c &Checker) is_decorator_outer_async(dec_node mem.NodeId) bool {
	mut cur := c.sf.tree.parent(dec_node)
	for cur != mem.nil_node_id && c.sf.kind(cur) in [.parameter, .method_declaration,
		.property_declaration, .get_accessor, .set_accessor, .class_declaration,
		.class_expression] {
		cur = c.sf.tree.parent(cur)
	}
	for cur != mem.nil_node_id {
		ck := c.sf.kind(cur)
		if ast.is_function_like_kind(ck) {
			return (c.sf.tree.modifier_flags_of(cur) & ast.mf_async) != 0
		}
		if ck == .source_file {
			return c.sf.external_module_indicator != mem.nil_node_id
		}
		cur = c.sf.tree.parent(cur)
	}
	return false
}

fn (mut c Checker) check_decorator_await(node mem.NodeId, outer_async bool) {
	if node == mem.nil_node_id || outer_async {
		return
	}
	k := c.sf.kind(node)
	if ast.is_function_like_kind(k) || k == .class_declaration || k == .class_expression
		|| ast.is_type_node_kind(k) {
		return
	}
	if k == .await_expression {
		c.error_at_node(node, 1308)
	}
	children := ast.collect_children(c.sf.tree, node)
	for child in children {
		c.check_decorator_await(child, outer_async)
	}
	unsafe {
		children.free()
	}
}

fn (c &Checker) is_entity_name_expression_node(expr mem.NodeId) bool {
	if expr == mem.nil_node_id {
		return false
	}
	k := c.sf.kind(expr)
	if k == .identifier {
		return true
	}
	if k == .property_access_expression {
		nm := c.sf.tree.name_of(expr)
		return nm != mem.nil_node_id && c.sf.kind(nm) == .identifier
			&& c.is_entity_name_expression_node(c.sf.tree.expression_of(expr))
	}
	return false
}

@[noinline]
fn (mut c Checker) check_grammar_for_invalid_dynamic_name(name mem.NodeId, code u32) bool {
	if name == mem.nil_node_id || !binder.is_dynamic_name(c.sf, name) {
		return false
	}
	expr := if c.sf.kind(name) == .computed_property_name {
		c.sf.tree.expression_of(name)
	} else {
		binder.skip_parentheses(c.sf, c.sf.tree.get_node_field_row(name, &ast.slot_argument_expression))
	}
	if !c.is_entity_name_expression_node(expr) {
		c.error_at_node(name, code)
		return true
	}
	return false
}

@[noinline]
fn (mut c Checker) check_class_member_grammar(cls_node mem.NodeId, m mem.NodeId, mk ast.SyntaxKind, m_mods ast.ModifierFlags) {
	if c.check_grammar_decorators(m, cls_node, mem.nil_node_id) {
		return
	}
	if mk == .property_declaration {
		_ = c.check_grammar_for_invalid_dynamic_name(c.sf.tree.name_of(m), 1166)
	} else if mk == .index_signature {
		if c.sf.tree.type_of(m) == mem.nil_node_id && c.no_implicit_any()
			&& !c.sf.is_declaration_file {
			c.emit_ts7062(m)
		}
	} else if mk == .method_declaration
		&& (c.sf.is_declaration_file || (m_mods & ast.mf_ambient) != 0
			|| (c.sf.tree.flags(m) & ast.nf_ambient) != 0) {
		_ = c.check_grammar_for_invalid_dynamic_name(c.sf.tree.name_of(m), 1165)
	}
}

@[noinline]
fn (mut c Checker) check_signature_type_params_grammar(sig_node mem.NodeId) {
	tps := c.sf.tree.list_slice(c.sf.tree.type_parameters_of(sig_node))
	for tp in tps {
		con := c.sf.tree.get_node_field_row(tp, &ast.slot_constraint)
		def := c.sf.tree.get_node_field_row(tp, &ast.slot_default_type)
		if con != mem.nil_node_id {
			c.check_type_node_grammar_and_params(con)
		}
		if def != mem.nil_node_id {
			c.check_type_node_grammar_and_params(def)
		}
	}
	params := c.sf.tree.list_slice(c.sf.tree.parameters_of(sig_node))
	for p in params {
		if c.sf.kind(p) != .parameter {
			continue
		}
		pv := c.sf.tree.as_parameter_decl(p)
		if pv.type_node != mem.nil_node_id {
			c.check_type_node_grammar_and_params(pv.type_node)
		} else if pv.initializer == mem.nil_node_id && c.no_implicit_any() {
			if c.sf.kind(pv.name) == .identifier {
				name_txt := c.sf.tree.identifier_text(pv.name)
				if name_txt != '' {
					if pv.dot_dot_dot_token != mem.nil_node_id {
						c.error_at_node(p, 7019, name_txt)
					} else {
						c.error_at_node(p, 7006, name_txt, 'any')
					}
				}
			} else {
				c.report_implicit_any_binding_pattern(pv.name)
			}
		}
	}
}

@[noinline]
fn (mut c Checker) check_type_node_grammar_and_params(node mem.NodeId) {
	if node == mem.nil_node_id {
		return
	}
	k := c.sf.kind(node)
	match k {
		.number_keyword, .string_keyword, .boolean_keyword, .any_keyword, .void_keyword,
		.unknown_keyword, .never_keyword, .object_keyword, .symbol_keyword, .big_int_keyword,
		.undefined_keyword, .null_keyword, .this_type, .literal_type, .identifier,
		.qualified_name {
			return
		}
		.jsdoc_non_nullable_type, .jsdoc_nullable_type {
			inner := c.sf.tree.type_of(node)
			if !c.sf.is_js() && inner != mem.nil_node_id {
				tok := if k == .jsdoc_non_nullable_type { '!' } else { '?' }
				postfix := c.sf.pos(node) == c.sf.pos(inner)
				t := c.get_type_from_type_node(inner)
				c.error_at_node(node, if postfix { u32(17019) } else { u32(17020) }, tok,
					c.type_to_string(t))
			}
			if inner != mem.nil_node_id {
				c.check_type_node_grammar_and_params(inner)
			}
		}
		.function_type, .constructor_type, .call_signature, .construct_signature,
		.method_signature {
			c.check_signature_type_params_grammar(node)
			ret := c.sf.tree.type_of(node)
			if ret != mem.nil_node_id {
				c.check_type_node_grammar_and_params(ret)
			}
		}
		.type_literal {
			for m in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_members)) {
				c.check_type_node_grammar_and_params(m)
			}
		}
		.property_signature, .index_signature {
			if k == .index_signature {
				c.check_signature_type_params_grammar(node)
				if c.sf.tree.type_of(node) == mem.nil_node_id && c.no_implicit_any()
					&& !c.sf.is_declaration_file {
					c.emit_ts7062(node)
				}
			}
			tn := c.sf.tree.type_of(node)
			if tn != mem.nil_node_id {
				c.check_type_node_grammar_and_params(tn)
			}
		}
		.array_type {
			c.check_type_node_grammar_and_params(c.sf.tree.get_node_field_row(node, &ast.slot_element_type))
		}
		.parenthesized_type, .optional_type, .rest_type, .type_operator, .named_tuple_member,
		.type_predicate {
			c.check_type_node_grammar_and_params(c.sf.tree.type_of(node))
		}
		.union_type, .intersection_type {
			for t in c.sf.tree.list_slice(c.sf.tree.get_list_field_row(node, &ast.slot_types)) {
				c.check_type_node_grammar_and_params(t)
			}
		}
		.tuple_type {
			for t in c.sf.tree.list_slice(c.sf.tree.elements_of(node)) {
				c.check_type_node_grammar_and_params(t)
			}
		}
		.type_reference, .expression_with_type_arguments, .import_type, .type_query {
			targs := c.sf.tree.get_list_field_row(node, &ast.slot_type_arguments)
			if targs > mem.empty_node_list_id {
				for ta in c.sf.tree.list_slice(targs) {
					c.check_type_node_grammar_and_params(ta)
				}
			}
		}
		.indexed_access_type {
			c.check_type_node_grammar_and_params(c.sf.tree.get_node_field_row(node, &ast.slot_object_type))
			c.check_type_node_grammar_and_params(c.sf.tree.get_node_field_row(node, &ast.slot_index_type))
		}
		.conditional_type {
			c.check_type_node_grammar_and_params(c.sf.tree.get_node_field_row(node, &ast.slot_check_type))
			c.check_type_node_grammar_and_params(c.sf.tree.get_node_field_row(node, &ast.slot_extends_type))
			c.check_type_node_grammar_and_params(c.sf.tree.get_node_field_row(node, &ast.slot_true_type))
			c.check_type_node_grammar_and_params(c.sf.tree.get_node_field_row(node, &ast.slot_false_type))
		}
		.mapped_type {
			tp := c.sf.tree.get_node_field_row(node, &ast.slot_type_parameter)
			if tp != mem.nil_node_id {
				con := c.sf.tree.get_node_field_row(tp, &ast.slot_constraint)
				if con != mem.nil_node_id {
					c.check_type_node_grammar_and_params(con)
				}
			}
			tn := c.sf.tree.type_of(node)
			if tn != mem.nil_node_id {
				c.check_type_node_grammar_and_params(tn)
			}
		}
		else {}
	}
}

@[noinline]
fn (mut c Checker) check_function_overload_ambient_agreement(sym_id GlobalSymbolId, decl_cnt int, first_fn_in_file mem.NodeId, first_body_node mem.NodeId, first_body_file mem.FileId) {
	if first_fn_in_file == mem.nil_node_id {
		return
	}
	canonical := if first_body_file == c.sf.file_id && first_body_node != mem.nil_node_id
		&& c.sf.tree.parent(first_body_node) == c.sf.tree.parent(first_fn_in_file) {
		first_body_node
	} else {
		first_fn_in_file
	}
	canonical_ambient := c.sf.is_declaration_file
		|| (c.sf.tree.flags(canonical) & ast.nf_ambient) != 0
	for di in 0 .. decl_cnt {
		d := c.env.symbol_decl_at(sym_id, di) or { continue }
		if d.file_id != c.sf.file_id || c.sf.kind(d.node) != .function_declaration {
			continue
		}
		d_ambient := c.sf.is_declaration_file || (c.sf.tree.flags(d.node) & ast.nf_ambient) != 0
		if d_ambient != canonical_ambient {
			dn := c.sf.tree.name_of(d.node)
			c.error_at_node(if dn != mem.nil_node_id { dn } else { d.node }, 2384)
		}
	}
}

@[noinline]
fn (mut c Checker) check_class_accessor_pair_visibility(members []mem.NodeId, cur_m mem.NodeId, pname string, is_static bool) {
	cur_k := c.sf.kind(cur_m)
	mut first_get := mem.nil_node_id
	mut first_set := mem.nil_node_id
	mut seen_cur_kind := 0
	mut seen_other_kind := 0
	for m in members {
		mk := c.sf.kind(m)
		if mk != .get_accessor && mk != .set_accessor {
			continue
		}
		if ((c.sf.tree.modifier_flags_of(m) & ast.mf_static) != 0) != is_static {
			continue
		}
		if c.get_property_name_text(c.sf.tree.name_of(m)) != pname {
			continue
		}
		if mk == .get_accessor && first_get == mem.nil_node_id {
			first_get = m
		} else if mk == .set_accessor && first_set == mem.nil_node_id {
			first_set = m
		}
		if m == cur_m {
			break
		}
		if mk == cur_k {
			seen_cur_kind++
		} else {
			seen_other_kind++
		}
	}
	// Report once when the first matching peer completes a getter+setter pair
	if seen_cur_kind != 0 || seen_other_kind == 0 || first_get == mem.nil_node_id
		|| first_set == mem.nil_node_id {
		return
	}
	gm := c.sf.tree.modifier_flags_of(first_get)
	sm := c.sf.tree.modifier_flags_of(first_set)
	if ((gm & ast.mf_protected) != 0 && (sm & (ast.mf_protected | ast.mf_private)) == 0)
		|| ((gm & ast.mf_private) != 0 && (sm & ast.mf_private) == 0) {
		gn := c.sf.tree.name_of(first_get)
		sn := c.sf.tree.name_of(first_set)
		c.error_at_node(if gn != mem.nil_node_id { gn } else { first_get }, 2808)
		c.error_at_node(if sn != mem.nil_node_id { sn } else { first_set }, 2808)
	}
}

@[noinline]
fn (mut c Checker) check_merged_namespace_order(node mem.NodeId, name mem.NodeId) {
	sym_id := c.get_resolved_symbol(node)
	if sym_id == nil_global_symbol_id {
		return
	}
	decl_cnt := c.env.symbol_decl_count(sym_id)
	if decl_cnt <= 1 {
		return
	}
	mut first_node := mem.nil_node_id
	mut first_fid := mem.nil_file_id
	mut first_pos := i32(0x7fffffff)
	for di in 0 .. decl_cnt {
		d := c.env.symbol_decl_at(sym_id, di) or { continue }
		dsf := c.env.source_file(d.file_id)
		if isnil(dsf) || dsf.is_declaration_file
			|| (dsf.tree.flags(d.node) & ast.nf_ambient) != 0 {
			continue
		}
		dk := dsf.kind(d.node)
		if dk != .class_declaration && dk != .function_declaration {
			continue
		}
		dp := dsf.pos(d.node)
		if first_node == mem.nil_node_id || (d.file_id == first_fid && dp < first_pos) {
			first_node = d.node
			first_fid = d.file_id
			first_pos = dp
		}
	}
	if first_node == mem.nil_node_id {
		return
	}
	err_target := if name != mem.nil_node_id { name } else { node }
	if first_fid != c.sf.file_id {
		c.error_at_node(err_target, 2433)
	} else if c.sf.pos(node) < c.sf.pos(first_node) {
		c.error_at_node(err_target, 2434)
	}
}
