#ifndef SSD_SENTINEL_CPROCESS_H
#define SSD_SENTINEL_CPROCESS_H
#include <stdint.h>
#include <sys/types.h>

typedef struct {
    uint64_t start;
    uint64_t read_bytes;
    uint64_t written_bytes;
    uint64_t resident;
    uint64_t footprint;
    uint64_t package_wakeups;
    uint64_t interrupt_wakeups;
} sentinel_usage;

int sentinel_pids(pid_t *pids, int capacity);
int sentinel_usage_for_pid(pid_t pid, sentinel_usage *usage);
int sentinel_process_parent(pid_t pid, pid_t *parent);
int sentinel_process_owner(pid_t pid, uid_t *uid);
int sentinel_process_path(pid_t pid, char *path, uint32_t size);
int sentinel_process_name(pid_t pid, char *name, uint32_t size);
#endif
