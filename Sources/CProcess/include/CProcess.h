#ifndef WRITEWAKE_CPROCESS_H
#define WRITEWAKE_CPROCESS_H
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
} writewake_usage;

int writewake_pids(pid_t *pids, int capacity);
int writewake_usage_for_pid(pid_t pid, writewake_usage *usage);
int writewake_process_parent(pid_t pid, pid_t *parent);
int writewake_process_owner(pid_t pid, uid_t *uid);
int writewake_process_path(pid_t pid, char *path, uint32_t size);
int writewake_process_name(pid_t pid, char *name, uint32_t size);
/* Coalition accounting. macOS keeps disk I/O totals for each app or service together with
   the helpers it launched, including helpers that already exited. The reader is not in the
   public SDK, so it is looked up at run time and its absence is an ordinary result. */
int writewake_coalition_for_pid(pid_t pid, uint64_t *coalition);
int writewake_coalition_written(uint64_t coalition, uint64_t *bytes);

#endif
