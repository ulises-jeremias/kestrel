#ifndef KESTREL_AST_ATOMICS_H
#define KESTREL_AST_ATOMICS_H

#include <stdbool.h>

#if defined(__clang__) || defined(__GNUC__)
static inline bool kestrel_ast_claim_tree_freed(bool* p) {
	return !__atomic_exchange_n(p, true, __ATOMIC_ACQ_REL);
}
#else
#include <stdatomic.h>
static inline bool kestrel_ast_claim_tree_freed(bool* p) {
	return !atomic_exchange_explicit((_Atomic bool*)p, true, memory_order_acq_rel);
}
#endif

#endif
