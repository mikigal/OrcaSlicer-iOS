// Replaces the macOS header, which iOS does not have. The engine asks only for its own name (utils.cpp).
#pragma once

#include <mach-o/dyld.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

#define PROC_PIDPATHINFO_MAXSIZE (4 * 1024)

static inline int proc_pidpath(int pid, void *buffer, uint32_t size)
{
    if (pid != getpid() || _NSGetExecutablePath((char *) buffer, &size) != 0)
        return 0;
    return (int) strlen((const char *) buffer);
}
