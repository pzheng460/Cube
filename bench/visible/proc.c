#include <libproc.h>
#include <sys/resource.h>
#include <mach/mach_time.h>
#include <time.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc,char **argv) {
    if(argc!=2) return 2;
    int pid=atoi(argv[1]);
    mach_timebase_info_data_t base; mach_timebase_info(&base);
    printf("ns,phys,rss,lifetime_max,cpu_ns,energy_nj,instructions,cycles\n");
    for(uint64_t birth=0;;usleep(50000)) {
        struct rusage_info_v6 r;
        if(proc_pid_rusage(pid,RUSAGE_INFO_V6,(rusage_info_t *)&r)) { if(!birth) perror("proc"); break; }
        if (birth && birth!=r.ri_proc_start_abstime) break;
        birth=r.ri_proc_start_abstime;
        unsigned long long cpu=(r.ri_user_time+r.ri_system_time)*base.numer/base.denom;
        printf("%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu\n",clock_gettime_nsec_np(CLOCK_UPTIME_RAW),
          r.ri_phys_footprint,r.ri_resident_size,r.ri_lifetime_max_phys_footprint,
          cpu,r.ri_energy_nj,r.ri_instructions,r.ri_cycles);
        fflush(stdout);
    }
    return 0;
}
