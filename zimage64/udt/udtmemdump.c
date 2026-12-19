#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>
#include "udt-static.h"
#include "udtmem.c"

int main(int argc, const char** argv)
{
    int print_offsets = 0;
    if(argc != 2 || argv[1][0] == '-')
    {
        fprintf(stderr, "usage: %s <dtb>\n", argv[0]);
        return 1;
    }
    int fd = open(argv[1], O_RDONLY);
    if(fd < 0)
    {
        perror("open");
        return 1;
    }
    off_t sz = lseek(fd, 0, SEEK_END);
    if(sz < 0)
    {
        perror("lseek");
        close(fd);
        return 1;
    }
    void* blob = mmap(0, sz, PROT_READ, MAP_PRIVATE, fd, 0);
    if(blob == MAP_FAILED)
    {
        perror("mmap");
        close(fd);
        return 1;
    }
    close(fd);
    struct udt u;
    if(udt_open(&u, blob, sz))
    {
        fprintf(stderr, "Invalid FDT format\n");
        return 1;
    }
    uint64_t addr = 0;
    for(;;)
    {
        size_t sz1, sz2;
        int k1 = udtmem_lookup_range(&u, addr, &sz1, 0);
        int k2 = udtmem_lookup_range(&u, addr, &sz2, LOOKUP_IGNORE_RESERVED_MEMORY);
        if(sz1 > sz2)
            sz1 = sz2;
        else
            sz2 = sz1;
        if(addr + sz1 < addr)
            break;
        const char* type = "unknown";
        if(k1 == UDTMEM_NORMAL && k2 == UDTMEM_NORMAL)
            type = "normal";
        else if(k1 == UDTMEM_RESERVED && k2 == UDTMEM_NORMAL)
            type = "reserved";
        else if(k1 == UDTMEM_RESERVED && k2 == UDTMEM_RESERVED)
            type = "device";
        printf("%016llx-%016llx %s\n", (unsigned long long)addr, (unsigned long long)(addr + sz1), type);
        addr += sz1;
    }
    return 0;
}
