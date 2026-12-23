#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <sys/types.h>

typedef struct {
    pid_t parent;
    uint64_t start, cpu_ticks, footprint, start_seconds;
    bool stopped;
    char name[64];
    char cwd[1024];
    char executable[4096];
} STProcess;

int st_user_pids(pid_t *buffer, int capacity);
bool st_read_process(pid_t pid, STProcess *out);
int st_listeners(pid_t pid, uint16_t *ports, int capacity);
uint64_t st_used_memory(void);
int st_pressure(void);

// Only session identifiers and their metadata roots leave this probe.
typedef struct { char path[1024]; } STThreadLock;
int st_thread_locks(pid_t pid, STThreadLock *locks, int capacity);

typedef struct {
    uint32_t user, system, nice, idle;
} STCPUTicks;
bool st_cpu_ticks(STCPUTicks *ticks);
bool st_swap_used(uint64_t *bytes);

bool st_swap_traffic(uint64_t *bytes);
