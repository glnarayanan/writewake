#!/bin/bash
# Exercise concurrent first use without invoking the private system reader.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -f "$work/test"; rmdir "$work"' EXIT
clang -I Sources/CProcess/include -I Sources/CProcess -Wall -Wextra -Werror -x c -o "$work/test" - <<'C'
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <stdio.h>

static atomic_int lookups;
static dispatch_semaphore_t started, contending;
static void wait_for(dispatch_semaphore_t event) {
    if (dispatch_semaphore_wait(event, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)))
        exit(2);
}
// Keep the lookup open until the main thread reaches the once gate or attempts a second lookup.
static void *missing(void) {
    atomic_fetch_add(&lookups, 1);
    if (pthread_main_np()) {
        dispatch_semaphore_signal(contending);
    } else {
        dispatch_semaphore_signal(started);
        wait_for(contending);
    }
    return NULL;
}
int observed_once(pthread_once_t *token, void (*initialize)(void)) {
    if (pthread_main_np()) dispatch_semaphore_signal(contending);
    return pthread_once(token, initialize);
}
#define pthread_once observed_once
#define dlsym(handle, name) missing()
#include "process.c"

static void *sample(void *context) {
    uint64_t bytes = 0;
    *(int *)context = writewake_coalition_written(1, &bytes);
    return NULL;
}
int main(void) {
    started = dispatch_semaphore_create(0);
    contending = dispatch_semaphore_create(0);
    int first, second;
    pthread_t worker;
    if (pthread_create(&worker, NULL, sample, &first)) return 2;
    wait_for(started);
    sample(&second);
    if (pthread_join(worker, NULL)) return 2;
    if (first != ENOTSUP || second != ENOTSUP) return 1;
    printf("Coalition reader lookups: %d\n", atomic_load(&lookups));
    return atomic_load(&lookups) != 1;
}
C
"$work/test"
