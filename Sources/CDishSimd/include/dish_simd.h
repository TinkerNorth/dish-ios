// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#ifndef DISH_SIMD_H
#define DISH_SIMD_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Computes `dst[i] ^= gf256_mul(coeff, src[i])` over GF(2^8) with primitive
/// polynomial `x^8 + x^4 + x^3 + x^2 + 1` (0x11D), dispatched via ARM64 NEON
/// `vqtbl1q_u8` or x86-64 SSSE3/AVX2 `_mm_shuffle_epi8` with zero allocations.
void dish_gf256_muladd(uint8_t coeff, const uint8_t *src, uint8_t *dst, size_t len);

/// Computes `dst[i] = gf256_mul(factor, dst[i])` in place over GF(2^8) (0x11D).
void dish_gf256_scale(uint8_t factor, uint8_t *dst, size_t len);

/// Elevates the calling thread to Apple Mach `THREAD_TIME_CONSTRAINT_POLICY`
/// for real-time media receive / Metal presentation loops. Returns 0 on
/// success or a Mach kern_return_t error code (best-effort on Simulator).
int dish_set_thread_realtime(uint32_t period_us, uint32_t computation_us, uint32_t constraint_us);

#ifdef __cplusplus
}
#endif

#endif /* DISH_SIMD_H */
