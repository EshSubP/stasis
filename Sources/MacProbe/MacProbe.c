#include "MacProbe.h"
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#include <libproc.h>
#include <mach/mach.h>
#include <netinet/in.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

// Activity Monitor groups by this. It has no public header, so it is looked up by name and may be missing.
pid_t st_responsible(pid_t pid) {
    static int (*lookup)(pid_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lookup = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid"); });
    int owner = lookup ? lookup(pid) : 0;
    return owner > 0 ? owner : 0;
}

// The kernel's per-task memory accounts, the source of the footprint itself. They have no public header, so
// the call is looked up by name, and the accounts are found by name, since their order changes between releases.
struct st_ledger_name { char name[32], group[32], units[32]; };
struct st_ledger_entry { int64_t balance, credit, debit; uint64_t limit, refill_period, last_refill; };
#define ST_LEDGER_ENTRIES 160

static bool st_compressed(pid_t pid, uint64_t footprint, uint64_t *out) {
    static int (*ledger)(int, caddr_t, caddr_t, caddr_t);
    static int added[7], added_count, removed = -1, needed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int (*call)(int, caddr_t, caddr_t, caddr_t) = dlsym(RTLD_DEFAULT, "ledger");
        static struct st_ledger_name names[ST_LEDGER_ENTRIES];
        int64_t count = ST_LEDGER_ENTRIES;
        if (!call || call(2, (caddr_t)names, (caddr_t)&count, NULL) != 0) return;
        // The compressed parts that count towards the footprint. Names are cut to 31 characters.
        const char *parts[] = {"internal_compressed", "purgeable_nonvolatile_compress", "tagged_footprint_compressed",
                               "network_nonvolatile_compressed", "media_footprint_compressed",
                               "graphics_footprint_compressed", "neural_footprint_compressed"};
        for (int i = 0; i < count && i < ST_LEDGER_ENTRIES; ++i) {
            for (int part = 0; part < 7; ++part)
                if (strncmp(names[i].name, parts[part], strlen(parts[part])) == 0) { added[added_count++] = i; needed = i + 1; break; }
            if (strncmp(names[i].name, "alternate_accounting_compress", 29) == 0) { removed = i; if (i >= needed) needed = i + 1; }
        }
        // Without the main account the figure would be wrong, so it counts as unavailable.
        bool main = false;
        for (int i = 0; i < added_count; ++i) main = main || strcmp(names[added[i]].name, "internal_compressed") == 0;
        if (main) ledger = call;
    });
    if (!ledger) return false;
    struct st_ledger_entry entries[ST_LEDGER_ENTRIES];
    int64_t count = ST_LEDGER_ENTRIES;
    if (ledger(1, (caddr_t)(intptr_t)pid, (caddr_t)entries, (caddr_t)&count) != 0 || count < needed) return false;
    int64_t total = 0;
    for (int i = 0; i < added_count; ++i) total += entries[added[i]].balance;
    if (removed >= 0) total -= entries[removed].balance;
    *out = total <= 0 ? 0 : (uint64_t)total > footprint ? footprint : (uint64_t)total;
    return true;
}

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
    out->measured = st_compressed(pid, out->footprint, &out->compressed);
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

bool st_compressor(uint64_t *occupied, uint64_t *holds) {
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t result = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (result != KERN_SUCCESS) return false;
    *occupied = (uint64_t)vm.compressor_page_count * vm_kernel_page_size;
    *holds = vm.total_uncompressed_pages_in_compressor * vm_kernel_page_size;
    return true;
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
