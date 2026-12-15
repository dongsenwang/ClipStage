// Measure a child running the isolated configurable fixture. No system-wide sampling.
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/resource.h>
#include <sys/wait.h>
int main(int argc,char **argv) {
    if(argc<2||argc>3) return 2;
    int seconds = getenv("CLIPSTAGE_TEST_SECONDS") ? atoi(getenv("CLIPSTAGE_TEST_SECONDS")) : 8;
    if(seconds<8 || seconds>86400) return 2;
    pid_t p=fork();
    if(!p){execl(argv[1],argv[1],"--self-test","--idle",argv[2],(char*)0);_exit(2);}
    if(p<0)return 2;
    struct rusage_info_v6 start={0},end={0};
    sleep(2);
    int rc=proc_pid_rusage(p,RUSAGE_INFO_V6,(rusage_info_t *)&start);
    sleep(seconds-3);
    rc |= proc_pid_rusage(p,RUSAGE_INFO_V6,(rusage_info_t *)&end);
    int status;
    waitpid(p,&status,0);
    if(rc||status) return 1;
    printf("duration_s=%d ",seconds-3);
    printf("instructions=%llu wakeups=%llu writes=%llu ",
        end.ri_instructions-start.ri_instructions,end.ri_interrupt_wkups-start.ri_interrupt_wkups,
        end.ri_diskio_byteswritten-start.ri_diskio_byteswritten);
    printf("energy_nj=%llu rss_bytes=%llu footprint_bytes=%llu\n",
        end.ri_energy_nj-start.ri_energy_nj,end.ri_resident_size,end.ri_phys_footprint);
}
