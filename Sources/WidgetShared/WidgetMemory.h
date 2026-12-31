// Copyright (c) 2026 KaizenTrick. SPDX-License-Identifier: MIT
#pragma once
#include <fcntl.h>
#include <sys/mman.h>

// Darwin's variadic shm_open isn't exposed directly to Swift.
static inline int OruviOpenWidgetMemory(const char *name, int flags) {
    return shm_open(name, flags, 0600);
}
