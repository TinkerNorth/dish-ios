// SPDX-License-Identifier: LGPL-3.0-or-later
// Copyright (C) 2026 Dish contributors.

#include "dish_simd.h"

#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread.h>

int dish_set_thread_realtime(uint32_t period_us, uint32_t computation_us, uint32_t constraint_us) {
    mach_timebase_info_data_t info;
    if (mach_timebase_info(&info) != KERN_SUCCESS || info.numer == 0U) {
        return KERN_FAILURE;
    }
    const double ticks_per_us = ((double)info.denom * 1000.0) / (double)info.numer;
    thread_time_constraint_policy_data_t policy;
    policy.period = (uint32_t)((double)period_us * ticks_per_us);
    policy.computation = (uint32_t)((double)computation_us * ticks_per_us);
    policy.constraint = (uint32_t)((double)constraint_us * ticks_per_us);
    policy.preemptible = 1;
    kern_return_t rc = thread_policy_set(
        pthread_mach_thread_np(pthread_self()),
        THREAD_TIME_CONSTRAINT_POLICY,
        (thread_policy_t)&policy,
        THREAD_TIME_CONSTRAINT_POLICY_COUNT
    );
    return (int)rc;
}
