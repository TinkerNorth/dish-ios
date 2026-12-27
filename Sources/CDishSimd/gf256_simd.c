// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#include "dish_simd.h"

#include <pthread.h>
#include <string.h>

#if defined(__ARM_NEON) || defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__SSSE3__)
#include <tmmintrin.h>
#endif

#define DISH_GF256_POLY 0x11DU

/// Split-nibble 16-byte lookup tables for every GF(2^8) factor (4 KB each,
/// L1D cache-resident vs 64 KB random-access LUT).
static uint8_t g_lo_tables[256][16] __attribute__((aligned(64)));
static uint8_t g_hi_tables[256][16] __attribute__((aligned(64)));
static pthread_once_t g_tables_once = PTHREAD_ONCE_INIT;

static uint8_t gf256_mul_scalar(uint8_t a, uint8_t b) {
    uint8_t acc = 0;
    uint8_t cur = a;
    uint8_t rhs = b;
    for (int bit = 0; bit < 8; ++bit) {
        if ((rhs & 1U) != 0U) {
            acc ^= cur;
        }
        uint8_t hi = (uint8_t)(cur & 0x80U);
        cur <<= 1;
        if (hi != 0U) {
            cur ^= (uint8_t)(DISH_GF256_POLY & 0xFFU);
        }
        rhs >>= 1;
    }
    return acc;
}

static void init_nibble_tables(void) {
    for (unsigned int factor = 0; factor < 256U; ++factor) {
        for (unsigned int nib = 0; nib < 16U; ++nib) {
            g_lo_tables[factor][nib] = gf256_mul_scalar((uint8_t)factor, (uint8_t)nib);
            g_hi_tables[factor][nib] = gf256_mul_scalar((uint8_t)factor, (uint8_t)(nib << 4));
        }
    }
}

static inline void ensure_tables(void) {
    pthread_once(&g_tables_once, init_nibble_tables);
}

static void xor_bytes(const uint8_t *src, uint8_t *dst, size_t len) {
    size_t i = 0;
#if defined(__ARM_NEON) || defined(__aarch64__)
    while (i + 64U <= len) {
        uint8x16_t s0 = vld1q_u8(src + i);
        uint8x16_t s1 = vld1q_u8(src + i + 16U);
        uint8x16_t s2 = vld1q_u8(src + i + 32U);
        uint8x16_t s3 = vld1q_u8(src + i + 48U);
        uint8x16_t d0 = vld1q_u8(dst + i);
        uint8x16_t d1 = vld1q_u8(dst + i + 16U);
        uint8x16_t d2 = vld1q_u8(dst + i + 32U);
        uint8x16_t d3 = vld1q_u8(dst + i + 48U);
        vst1q_u8(dst + i, veorq_u8(d0, s0));
        vst1q_u8(dst + i + 16U, veorq_u8(d1, s1));
        vst1q_u8(dst + i + 32U, veorq_u8(d2, s2));
        vst1q_u8(dst + i + 48U, veorq_u8(d3, s3));
        i += 64U;
    }
    while (i + 16U <= len) {
        vst1q_u8(dst + i, veorq_u8(vld1q_u8(dst + i), vld1q_u8(src + i)));
        i += 16U;
    }
#elif defined(__SSSE3__)
    while (i + 16U <= len) {
        __m128i s = _mm_loadu_si128((const __m128i *)(src + i));
        __m128i d = _mm_loadu_si128((const __m128i *)(dst + i));
        _mm_storeu_si128((__m128i *)(dst + i), _mm_xor_si128(d, s));
        i += 16U;
    }
#endif
    while (i < len) {
        dst[i] ^= src[i];
        ++i;
    }
}

void dish_gf256_muladd(uint8_t coeff, const uint8_t *src, uint8_t *dst, size_t len) {
    if (coeff == 0U || len == 0U || src == NULL || dst == NULL) {
        return;
    }
    if (coeff == 1U) {
        xor_bytes(src, dst, len);
        return;
    }
    ensure_tables();
    const uint8_t *lo = g_lo_tables[coeff];
    const uint8_t *hi = g_hi_tables[coeff];
    size_t i = 0;

#if defined(__ARM_NEON) || defined(__aarch64__)
    const uint8x16_t t_lo = vld1q_u8(lo);
    const uint8x16_t t_hi = vld1q_u8(hi);
    const uint8x16_t mask = vdupq_n_u8(0x0FU);
    while (i + 64U <= len) {
        uint8x16_t s0 = vld1q_u8(src + i);
        uint8x16_t s1 = vld1q_u8(src + i + 16U);
        uint8x16_t s2 = vld1q_u8(src + i + 32U);
        uint8x16_t s3 = vld1q_u8(src + i + 48U);

        uint8x16_t p0 = veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(s0, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(s0, 4)));
        uint8x16_t p1 = veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(s1, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(s1, 4)));
        uint8x16_t p2 = veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(s2, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(s2, 4)));
        uint8x16_t p3 = veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(s3, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(s3, 4)));

        vst1q_u8(dst + i, veorq_u8(vld1q_u8(dst + i), p0));
        vst1q_u8(dst + i + 16U, veorq_u8(vld1q_u8(dst + i + 16U), p1));
        vst1q_u8(dst + i + 32U, veorq_u8(vld1q_u8(dst + i + 32U), p2));
        vst1q_u8(dst + i + 48U, veorq_u8(vld1q_u8(dst + i + 48U), p3));
        i += 64U;
    }
    while (i + 16U <= len) {
        uint8x16_t s = vld1q_u8(src + i);
        uint8x16_t prod = veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(s, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(s, 4)));
        vst1q_u8(dst + i, veorq_u8(vld1q_u8(dst + i), prod));
        i += 16U;
    }
#elif defined(__SSSE3__)
    const __m128i t_lo = _mm_load_si128((const __m128i *)lo);
    const __m128i t_hi = _mm_load_si128((const __m128i *)hi);
    const __m128i mask = _mm_set1_epi8(0x0F);
    while (i + 16U <= len) {
        __m128i s = _mm_loadu_si128((const __m128i *)(src + i));
        __m128i s_lo = _mm_and_si128(s, mask);
        __m128i s_hi = _mm_and_si128(_mm_srli_epi16(s, 4), mask);
        __m128i prod = _mm_xor_si128(_mm_shuffle_epi8(t_lo, s_lo), _mm_shuffle_epi8(t_hi, s_hi));
        __m128i d = _mm_loadu_si128((const __m128i *)(dst + i));
        _mm_storeu_si128((__m128i *)(dst + i), _mm_xor_si128(d, prod));
        i += 16U;
    }
#endif
    while (i < len) {
        uint8_t v = src[i];
        dst[i] ^= (uint8_t)(lo[v & 0x0FU] ^ hi[v >> 4]);
        ++i;
    }
}

void dish_gf256_scale(uint8_t factor, uint8_t *dst, size_t len) {
    if (len == 0U || dst == NULL || factor == 1U) {
        return;
    }
    if (factor == 0U) {
        memset(dst, 0, len);
        return;
    }
    ensure_tables();
    const uint8_t *lo = g_lo_tables[factor];
    const uint8_t *hi = g_hi_tables[factor];
    size_t i = 0;

#if defined(__ARM_NEON) || defined(__aarch64__)
    const uint8x16_t t_lo = vld1q_u8(lo);
    const uint8x16_t t_hi = vld1q_u8(hi);
    const uint8x16_t mask = vdupq_n_u8(0x0FU);
    while (i + 64U <= len) {
        uint8x16_t d0 = vld1q_u8(dst + i);
        uint8x16_t d1 = vld1q_u8(dst + i + 16U);
        uint8x16_t d2 = vld1q_u8(dst + i + 32U);
        uint8x16_t d3 = vld1q_u8(dst + i + 48U);
        vst1q_u8(dst + i, veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(d0, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(d0, 4))));
        vst1q_u8(dst + i + 16U, veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(d1, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(d1, 4))));
        vst1q_u8(dst + i + 32U, veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(d2, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(d2, 4))));
        vst1q_u8(dst + i + 48U, veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(d3, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(d3, 4))));
        i += 64U;
    }
    while (i + 16U <= len) {
        uint8x16_t d = vld1q_u8(dst + i);
        vst1q_u8(dst + i, veorq_u8(vqtbl1q_u8(t_lo, vandq_u8(d, mask)), vqtbl1q_u8(t_hi, vshrq_n_u8(d, 4))));
        i += 16U;
    }
#elif defined(__SSSE3__)
    const __m128i t_lo = _mm_load_si128((const __m128i *)lo);
    const __m128i t_hi = _mm_load_si128((const __m128i *)hi);
    const __m128i mask = _mm_set1_epi8(0x0F);
    while (i + 16U <= len) {
        __m128i d = _mm_loadu_si128((const __m128i *)(dst + i));
        __m128i d_lo = _mm_and_si128(d, mask);
        __m128i d_hi = _mm_and_si128(_mm_srli_epi16(d, 4), mask);
        _mm_storeu_si128((__m128i *)(dst + i), _mm_xor_si128(_mm_shuffle_epi8(t_lo, d_lo), _mm_shuffle_epi8(t_hi, d_hi)));
        i += 16U;
    }
#endif
    while (i < len) {
        uint8_t v = dst[i];
        dst[i] = (uint8_t)(lo[v & 0x0FU] ^ hi[v >> 4]);
        ++i;
    }
}
