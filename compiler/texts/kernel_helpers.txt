//# Keep private symbols disjoint from all legal export names even at -O0.
static inline void lm_tmp_trap(void) __asm__(LM_PREFIX "lm.trap");
static inline lm_u64 lm_tmp_div(lm_u64, lm_u64, lm_bool) __asm__(LM_PREFIX "lm.div");
static inline lm_ptr lm_tmp_addr(lm_u64) __asm__(LM_PREFIX "lm.addr");
//# GCC can implement __builtin_trap with abort on OpenRISC and SuperH.
//# Linux exports abort. Standalone freestanding builds have no such
//# symbol, so use an illegal instruction on these two targets.
static inline __attribute__((unused, noreturn, always_inline)) void lm_tmp_trap(void)
{
#if !defined(__KERNEL__) && defined(__or1k__)
	__asm__ __volatile__(".long 0xffffffff" ::: "memory");
#elif !defined(__KERNEL__) && defined(__sh__)
	__asm__ __volatile__(".short 0x0000" ::: "memory");
#else
	__builtin_trap();
#endif
	__builtin_unreachable();
}
//# Compare before converting the subscript to the target's pointer width.
static inline __attribute__((unused)) lm_ptr lm_tmp_index(lm_i64 n, lm_u64 i)
{
	if (i >= (lm_u64)n) lm_tmp_trap();
	return (lm_ptr)i;
}
#define lm_tmp_fill(V,X) do { __typeof__((V)[0]) lm_init = (X); for (lm_ptr lm_j=0; lm_j<sizeof(V)/sizeof((V)[0]); ++lm_j) (V)[lm_j]=lm_init; } while(0)
#define lm_tmp_vals(T,N,A,B) T lm_tmp_a##N = (A); T lm_tmp_b##N = (B)
#define lm_tmp_op(OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); (lm_tmp_a##N OP lm_tmp_b##N); })
#define lm_tmp_wrap(OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); (T)((lm_u64)lm_tmp_a##N OP (lm_u64)lm_tmp_b##N); })
#define lm_tmp_overflow(OP,N) __builtin_##OP##_overflow(lm_tmp_a##N, lm_tmp_b##N, &lm_tmp_v##N)
#define lm_tmp_math(OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); T lm_tmp_v##N; if (lm_tmp_overflow(OP,N) && lm_tmp_checks) lm_tmp_trap(); lm_tmp_v##N; })
#define lm_tmp_sign(T) ((lm_u64)1 << (sizeof(T) * 8 - 1))
#define lm_tmp_max(T) ((T)((T)-1 > (T)0 ? (lm_u64)-1 : lm_tmp_sign(T) - 1))
#define lm_tmp_min(T) ((T)~lm_tmp_max(T))
#define lm_tmp_low_add(N) ((lm_u64)lm_tmp_a##N >> 63)
#define lm_tmp_low_sub(N) ((lm_i64)lm_tmp_b##N > 0)
#define lm_tmp_low_mul(N) (((lm_u64)lm_tmp_a##N ^ (lm_u64)lm_tmp_b##N) >> 63)
#define lm_tmp_usub_add 0
#define lm_tmp_usub_sub 1
#define lm_tmp_usub_mul 0
#define lm_tmp_sat(OP,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); T lm_tmp_v##N; if (lm_tmp_overflow(OP,N)) lm_tmp_v##N = ((T)-1 > (T)0 ? lm_tmp_usub_##OP : lm_tmp_low_##OP(N)) ? lm_tmp_min(T) : lm_tmp_max(T); lm_tmp_v##N; })
#define lm_tmp_wide(T) lm_u64
#define lm_tmp_shift(OP,L,T,N,A,B) ({ T lm_tmp_a##N = (A); lm_u64 lm_tmp_b##N = (lm_u64)(B); if (lm_tmp_b##N >= 8 * sizeof(T)) lm_tmp_trap(); (T)((L(T))lm_tmp_a##N OP lm_tmp_b##N); })
//# No libgcc 64-bit division helpers on a 32-bit kernel. Shift one bit
//# at a time, keeping the remainder smaller than the divisor each step.
static inline __attribute__((unused)) lm_u64 lm_tmp_div(lm_u64 a, lm_u64 b, lm_bool rem)
{
	if (!b) lm_tmp_trap();
#if __SIZEOF_POINTER__ >= 8
	return rem ? a % b : a / b;
#else
	lm_u64 q = 0, r = 0;
	for (lm_u32 i = 0; i < 64; i++) {
		r = (r << 1) | (a >> 63);
		a <<= 1;
		q <<= 1;
		if (r >= b) { r -= b; q++; }
	}
	return rem ? r : q;
#endif
}
#define lm_tmp_udiv(R,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); (T)lm_tmp_div(lm_tmp_a##N, lm_tmp_b##N, R); })
#define lm_tmp_abs(X) ((X) < 0 ? -(lm_u64)(X) : (lm_u64)(X))
#define lm_tmp_sdiv(R,T,N,A,B) ({ lm_tmp_vals(T,N,A,B); lm_u64 lm_tmp_d##N; if (lm_tmp_checks && !(R) && lm_tmp_a##N == lm_tmp_min(T) && lm_tmp_b##N == -1) lm_tmp_trap(); lm_tmp_d##N = lm_tmp_div(lm_tmp_abs(lm_tmp_a##N), lm_tmp_abs(lm_tmp_b##N), R); (T)(((lm_tmp_a##N < 0) != (!(R) && lm_tmp_b##N < 0)) ? -lm_tmp_d##N : lm_tmp_d##N); })
//# Raw memory operations use native byte order, allow unaligned pointers
//# and never silently truncate a Luma address to a narrower kernel pointer.
static inline __attribute__((unused)) lm_ptr lm_tmp_addr(lm_u64 p)
{
	if ((lm_u64)(lm_ptr)p != p) lm_tmp_trap();
	return (lm_ptr)p;
}
#define lm_tmp_read(T,P) (((volatile struct __attribute__((packed, may_alias)) { T v; } *)lm_tmp_addr(P))->v)
#define lm_tmp_write(T,N,P,V) ({ lm_ptr lm_tmp_p##N = lm_tmp_addr(P); lm_tmp_read(T,lm_tmp_p##N) = (T)(V); (void)0; })

