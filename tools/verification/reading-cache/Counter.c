#include <libproc.h>
#include <stdint.h>
#include <unistd.h>

int reading_cache_process_writes(uint64_t *bytes) {
    struct rusage_info_v4 usage = {0};
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&usage) != 0)
        return -1;
    *bytes = usage.ri_diskio_byteswritten;
    return 0;
}
