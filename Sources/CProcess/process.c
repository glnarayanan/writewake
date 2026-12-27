#include "CProcess.h"
#include <dlfcn.h>
#include <errno.h>
#include <libproc.h>
#include <pthread.h>
#include <sys/resource.h>

int writewake_pids(pid_t *pids, int capacity) {
    return proc_listallpids(pids, capacity * (int)sizeof(*pids));
}

int writewake_usage_for_pid(pid_t pid, writewake_usage *usage) {
    struct rusage_info_v2 value;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&value) != 0)
        return errno;
    *usage = (writewake_usage){
        value.ri_proc_start_abstime, value.ri_diskio_bytesread,
        value.ri_diskio_byteswritten, value.ri_resident_size, value.ri_phys_footprint,
        value.ri_pkg_idle_wkups, value.ri_interrupt_wkups
    };
    return 0;
}

int writewake_process_owner(pid_t pid, uid_t *uid) {
    struct proc_bsdshortinfo info;
    int count = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, sizeof(info));
    if (count != sizeof(info)) return -1;
    *uid = info.pbsi_uid;
    return 0;
}

int writewake_process_path(pid_t pid, char *path, uint32_t size) {
    return proc_pidpath(pid, path, size);
}

int writewake_process_name(pid_t pid, char *name, uint32_t size) {
    return proc_name(pid, name, size);
}

int writewake_process_parent(pid_t pid, pid_t *parent) {
    struct proc_bsdshortinfo info;
    int count = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, sizeof(info));
    if (count != sizeof(info)) return -1;
    *parent = (pid_t)info.pbsi_ppid;
    return 0;
}


/* PROC_PIDCOALITIONINFO. Its result starts with one identifier per coalition type;
   the first is the resource coalition. */
enum { coalition_flavor = 20, usage_words = 64, written_word = 7 };

int writewake_coalition_for_pid(pid_t pid, uint64_t *coalition) {
    uint64_t info[5] = {0};
    if (proc_pidinfo(pid, coalition_flavor, 0, info, sizeof(info)) != sizeof(info) || info[0] == 0) return -1;
    *coalition = info[0];
    return 0;
}

typedef int (*coalition_reader)(uint64_t, void *, size_t);
static coalition_reader read_usage;

static void lookup_coalition_reader(void) {
    read_usage = (coalition_reader)dlsym(RTLD_DEFAULT, "coalition_info_resource_usage");
}

int writewake_coalition_written(uint64_t coalition, uint64_t *bytes) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, lookup_coalition_reader);
    if (read_usage == NULL) return ENOTSUP;
    /* The kernel copies at most its own structure size, so later additions do not matter. */
    uint64_t usage[usage_words] = {0};
    if (read_usage(coalition, usage, sizeof(usage)) != 0) return errno;
    *bytes = usage[written_word];
    return 0;
}
