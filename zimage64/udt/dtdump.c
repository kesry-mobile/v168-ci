#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>
#include "udt-static.h"

void print_node_head(struct udt_node* node, int print_offsets, uintptr_t dt_base)
{
    size_t depth = udt_depth(node);
    for(size_t i = 1; i < depth; i++)
        printf("    ");
    const char* name = udt_node_name(node);
    if(!name)
        name = "/";
    if(print_offsets)
        printf("/* 0x%zx */ ", (size_t)(node->pos - dt_base));
    printf("%s {\n", name);
    struct udt_property prop;
    if(udt_first_property(node, &prop))
        return;
    do
    {
        for(size_t i = 0; i < depth; i++)
            printf("    ");
        printf("%s = ", udt_property_name(&prop));
        void* data;
        size_t sz = udt_property_data(&prop, &data);
        if(sz % 4)
        {
            printf("\"");
            const uint8_t* p = data;
            for(size_t i = 0; i < sz; i++)
                if(p[i] >= 32 && p[i] < 127 && p[i] != '"' && p[i] != '\\')
                    printf("%c", p[i]);
                else
                    printf("\\%03hho", p[i]);
            printf("\";\n");
        }
        else
        {
            size_t ints = udt_n_ints(&prop);
            printf("<");
            if(ints)
                printf("0x%08x", udt_get_int(&prop, 0));
            for(size_t i = 1; i < ints; i++)
                printf(" 0x%08x", udt_get_int(&prop, i));
            printf(">;\n");
        }
    }
    while(!udt_next_property(&prop));
    printf("\n");
}

int main(int argc, const char** argv)
{
    int print_offsets = 0;
    if(argc >= 2 && !strcmp(argv[1], "--print-offsets"))
    {
        argc--;
        argv++;
        print_offsets = 1;
    }
    if(argc != 2 || argv[1][0] == '-')
    {
        fprintf(stderr, "usage: %s [--print-offsets] <dtb>\n", argv[0]);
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
    struct udt_node node;
    udt_begin(&node, &u);
    print_node_head(&node, print_offsets, (uintptr_t)blob);
    for(;;)
    {
        size_t depth = udt_depth(&node);
        size_t new_depth = 0;
        if(!udt_next(&node, UDT_CHILD | UDT_SIBLING))
            new_depth = udt_depth(&node);
        while(depth && new_depth <= depth)
        {
            for(size_t i = 1; i < depth; i++)
                printf("    ");
            printf("};\n\n");
            depth--;
        }
        if(!new_depth)
            break;
        print_node_head(&node, print_offsets, (uintptr_t)blob);
    }
}
