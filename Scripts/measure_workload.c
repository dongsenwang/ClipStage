// Sample only the QA process during a synthetic workflow, including launch.
// Does not count the separate receiver, WindowServer or system service energy.
#include <libproc.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#include <time.h>
int main(int argc, char **argv) {
    if (argc != 3 || (strcmp(argv[2], "--device-check") && strcmp(argv[2], "--self-test"))) return 2;
    struct timespec start, end;
    clock_gettime(CLOCK_MONOTONIC, &start);
    pid_t pid = fork();
    if (pid < 0) return 2;
    if (!pid) {
        execl(argv[1], argv[1], argv[2], !strcmp(argv[2], "--device-check") ? "--ocr" : "--render", (char *)0);
        _exit(2);
    }
    struct rusage_info_v6 last = {0}, sample = {0};
    unsigned long long peak = 0;
    int status = 0;
    pid_t done;
    while ((done = waitpid(pid, &status, WNOHANG)) == 0) {
        if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&sample) == 0) {
            last = sample;
            if (sample.ri_phys_footprint > peak) peak = sample.ri_phys_footprint;
        }
        usleep(50000);
    }
    clock_gettime(CLOCK_MONOTONIC, &end);
    printf("workload=%s seconds=%.2f energy_nj=%llu wakeups=%llu peak_footprint=%llu\n",
        argv[2], end.tv_sec-start.tv_sec + (end.tv_nsec-start.tv_nsec)*1e-9,
        last.ri_energy_nj, last.ri_interrupt_wkups, peak);
    return done != pid || status != 0 || !peak;
}
