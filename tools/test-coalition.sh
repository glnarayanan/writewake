#!/bin/bash
# Exercise concurrent first use without invoking the private system reader.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work/test"; rmdir "$work"' EXIT
clang -I Sources/CProcess/include -I Sources/CProcess -Wall -Wextra -Werror -x c -o "$work/test" - <<'C'
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <unistd.h>
#include <stdio.h>

static atomic_int lookups;
static void *missing(void) {
    atomic_fetch_add(&lookups, 1);
    usleep(50000); // Allow another caller to enter while lookup is in flight.
    return NULL;
}
#define dlsym(handle, name) missing()
#include "process.c"

static void sample(void *context, size_t id) {
    uint64_t bytes = 0;
    ((int *)context)[id] = writewake_coalition_written(id, &bytes);
}
int main(void) {
    int results[16] = {0};
    dispatch_apply_f(16, DISPATCH_APPLY_AUTO, results, sample);
    for (int i = 0; i < 16; i++)
        if (results[i] != ENOTSUP) return 1;
    printf("Coalition reader lookups: %d\n", atomic_load(&lookups));
    return atomic_load(&lookups) != 1;
}
C
"$work/test"
