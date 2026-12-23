#include "MacProbe.h"
#include <libproc.h>
#include <mach/mach.h>
#include <netinet/in.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

int st_user_pids(pid_t *buffer, int capacity) {
    int bytes = proc_listpids(PROC_UID_ONLY, getuid(), buffer, capacity * sizeof(pid_t));
    return bytes > 0 ? bytes / (int)sizeof(pid_t) : 0;
}

bool st_read_process(pid_t pid, STProcess *out) {
    struct proc_bsdinfo bsd;
    struct rusage_info_v0 usage;
    if (pid <= 0 ||
        proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, sizeof(bsd)) != sizeof(bsd) ||
        bsd.pbi_uid != getuid() || bsd.pbi_status == SZOMB ||
        proc_pid_rusage(pid, RUSAGE_INFO_V0, (rusage_info_t *)&usage) != 0) return false;
    out->parent = bsd.pbi_ppid;
    out->start_seconds = bsd.pbi_start_tvsec;
    out->start = usage.ri_proc_start_abstime;
    out->cpu_ticks = usage.ri_user_time + usage.ri_system_time;
    out->footprint = usage.ri_phys_footprint;
    out->stopped = bsd.pbi_status == SSTOP;
    strlcpy(out->name, bsd.pbi_name[0] ? bsd.pbi_name : bsd.pbi_comm, sizeof(out->name));
    if (proc_pidpath(pid, out->executable, sizeof(out->executable)) <= 0)
        out->executable[0] = 0;
    struct proc_vnodepathinfo paths;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, sizeof(paths)) == sizeof(paths))
        strlcpy(out->cwd, paths.pvi_cdir.vip_path, sizeof(out->cwd));
    else out->cwd[0] = 0;
    return true;
}

// Passive, bounded inspection of existing TCP listeners. No traffic or connections.
int st_listeners(pid_t pid, uint16_t *ports, int capacity) {
    struct proc_fdinfo fds[1024];
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, sizeof(fds));
    int count = 0;
    for (int i = 0; i < bytes / (int)sizeof(fds[0]) && count < capacity; ++i) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo socket;
        if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO,
                           &socket, sizeof(socket)) != sizeof(socket)) continue;
        const struct tcp_sockinfo *tcp = &socket.psi.soi_proto.pri_tcp;
        if (socket.psi.soi_kind == SOCKINFO_TCP && tcp->tcpsi_state == TSI_S_LISTEN)
            ports[count++] = ntohs((uint16_t)tcp->tcpsi_ini.insi_lport);
    }
    return count;
}

uint64_t st_used_memory(void) {
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t result = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (result != KERN_SUCCESS) return 0;
    uint64_t pages = (uint64_t)vm.wire_count + vm.internal_page_count + vm.compressor_page_count;
    return pages > vm.purgeable_count ? (pages - vm.purgeable_count) * vm_kernel_page_size : 0;
}

int st_pressure(void) {
    int level = 0;
    size_t length = sizeof(level);
    return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &length, NULL, 0) == 0
        ? level : 0;
}

int st_thread_locks(pid_t pid, STThreadLock *locks, int capacity) {
    struct proc_fdinfo fds[4096];
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, sizeof(fds));
    int count = 0;
    for (int i = 0; i < bytes / (int)sizeof(fds[0]) && count < capacity; ++i) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath file;
        if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO,
                           &file, sizeof(file)) != sizeof(file)) continue;
        const char *path = file.pvip.vip_path;
        if (strstr(path, "/thread-writer-locks/") && strstr(path, ".lock"))
            strlcpy(locks[count++].path, path, sizeof(locks[0].path));
    }
    return count;
}

bool st_cpu_ticks(STCPUTicks *ticks) {
    host_cpu_load_info_data_t load;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t result = host_statistics(host, HOST_CPU_LOAD_INFO,
                                          (host_info_t)&load, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (result != KERN_SUCCESS) return false;
    ticks->user = load.cpu_ticks[CPU_STATE_USER];
    ticks->system = load.cpu_ticks[CPU_STATE_SYSTEM];
    ticks->nice = load.cpu_ticks[CPU_STATE_NICE];
    ticks->idle = load.cpu_ticks[CPU_STATE_IDLE];
    return true;
}

bool st_swap_used(uint64_t *bytes) {
    struct xsw_usage swap;
    size_t size = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &size, NULL, 0) != 0) return false;
    *bytes = swap.xsu_used;
    return true;
}

bool st_swap_traffic(uint64_t *bytes) {
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t result = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (result != KERN_SUCCESS || count < HOST_VM_INFO64_COUNT) return false;
    *bytes = (vm.swapins + vm.swapouts) * vm_kernel_page_size;
    return true;
}
