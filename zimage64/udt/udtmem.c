#include "udtmem.h"

static int do_strcmp(const char* a, const char* b)
{
    while(*a && *a == *b)
    {
        a++;
        b++;
    }
    return *a - *b;
}

struct dt_node
{
    struct udt_node node;
    size_t address_cells;
    size_t size_cells;
    unsigned int is_reserved_memory:1;
    unsigned int is_in_reserved_memory:1;
    unsigned int is_memory:1;
    unsigned int is_framebuffer:1;
    unsigned int is_ranges:1;
    unsigned int has_reg:1;
    struct udt_property reg;
    struct udt_property ranges;
};

static int find_compatible(const char* haystack, const char* haystack_end, const char* needle)
{
    while(haystack < haystack_end)
    {
        const char* p = needle;
        while(haystack < haystack_end && *haystack && *haystack == *p)
        {
            haystack++;
            p++;
        }
        if(!*p && (haystack == haystack_end || !*haystack))
            return 1;
        while(haystack < haystack_end && *haystack++);
    }
    return 0;
}

static void fill_dt_node(struct dt_node* node, struct dt_node* the_root)
{
    node->address_cells = -1;
    node->size_cells = -1;
    node->is_ranges = 0;
    node->is_memory = 0;
    node->has_reg = 0;
    node->is_reserved_memory = 0;
    if(node != the_root && udt_depth(&node->node) == udt_depth(&the_root->node) + 1)
    {
        const char* name = udt_node_name(&node->node);
        if(!do_strcmp(name, "reserved-memory"))
        {
            node->is_reserved_memory = 1;
            node->is_in_reserved_memory = 1;
        }
    }
    else if(udt_depth(&node->node) == udt_depth(&the_root->node) + 1)
        node->is_in_reserved_memory = 0;
    struct udt_property prop;
    if(!udt_first_property(&node->node, &prop))
    {
        do
        {
            const char* name = udt_property_name(&prop);
            if(!name)
                continue;
            if(!do_strcmp(name, "#address-cells"))
                node->address_cells = udt_n_ints(&prop) ? udt_get_int(&prop, 0) : 0;
            if(!do_strcmp(name, "#size-cells"))
                node->size_cells = udt_n_ints(&prop) ? udt_get_int(&prop, 0) : 0;
            if(!do_strcmp(name, "device_type"))
            {
                void* data;
                size_t sz = udt_property_data(&prop, &data);
                if(sz >= 7 && !((char*)data)[6] && !do_strcmp(data, "memory"))
                    node->is_memory = 1;
            }
            if(!do_strcmp(name, "compatible"))
            {
                void* data;
                size_t sz = udt_property_data(&prop, &data);
                if(find_compatible((char*)data, (char*)data + sz, "simple-framebuffer"))
                {
                    node->is_memory = 1;
                    node->is_framebuffer = 1;
                }
            }
            if(!do_strcmp(name, "ranges"))
            {
                node->is_ranges = 1;
                node->ranges = prop;
            }
            if(!do_strcmp(name, "reg"))
            {
                node->has_reg = 1;
                node->reg = prop;
            }
        }
        while(!udt_next_property(&prop));
    }
}

static int dt_node_parent(struct dt_node* node, struct dt_node* the_root, size_t target_depth)
{
    if(target_depth < udt_depth(&the_root->node))
        return -1;
    else if(target_depth == udt_depth(&the_root->node))
    {
        *node = *the_root;
        return 0;
    }
    else if(target_depth == udt_depth(&node->node))
        return 0;
    struct udt_node cur = the_root->node;
    while(cur.pos < node->node.pos)
    {
        if(udt_depth(&cur) == target_depth)
            node->node = cur;
        if(udt_next(&cur, UDT_CHILD|UDT_SIBLING))
            return -1;
    }
    fill_dt_node(node, the_root);
    return 0;
}

static int dt_node_next(struct dt_node* node, struct dt_node* the_root)
{
    if(udt_next(&node->node, UDT_CHILD | UDT_SIBLING) || udt_depth(&node->node) <= udt_depth(&the_root->node))
        return -1;
    fill_dt_node(node, the_root);
    return 0;
}

static int dt_node_lookup_range(struct dt_node* node, struct dt_node* the_root, uint64_t target_addr, uint64_t* target_size, int flags)
{
    *target_size = -1;
    size_t depth = udt_depth(&node->node);
    size_t address_cells = -1;
    size_t size_cells = -1;
    int success = 0;
    for(size_t i = udt_depth(&the_root->node); i < depth; i++)
    {
        struct dt_node parent = *node;
        if(dt_node_parent(&parent, the_root, i))
            return 1;
        size_t parent_address_cells = address_cells;
        if(~parent.address_cells)
            address_cells = parent.address_cells;
        if(~parent.size_cells)
            size_cells = parent.size_cells;
        if(parent.is_reserved_memory && !(flags & LOOKUP_IGNORE_RESERVED_MEMORY))
            success = 2;
        if(!parent.is_ranges)
        {
            if(parent.is_reserved_memory || i == udt_depth(&the_root->node))
                continue;
            return 1;
        }
        if(!~address_cells || !~size_cells || !~parent_address_cells)
            return 1;
        size_t stride = address_cells + parent_address_cells + size_cells;
        size_t slots = udt_n_ints(&parent.ranges) / stride;
        if(!slots)
            continue;
        for(size_t i = 0; i < slots; i++)
        {
            uint64_t child_addr = udt_get_long(&parent.ranges, i * stride, address_cells);
            uint64_t parent_addr = udt_get_long(&parent.ranges, i * stride + address_cells, parent_address_cells);
            uint64_t size = udt_get_long(&parent.ranges, i * stride + address_cells + parent_address_cells, size_cells);
            if(target_addr >= parent_addr && target_addr - parent_addr < size)
            {
                size_t remaining = size - (target_addr - parent_addr);
                if(*target_size > remaining)
                    *target_size = remaining;
                target_addr += child_addr - parent_addr;
                goto ok;
            }
        }
        return 1;
    ok:;
    }
    if(!~address_cells || !~size_cells || !node->has_reg)
        return 1;
    if(!node->is_memory && success != 2)
        return 1;
    size_t stride = address_cells + size_cells;
    size_t slots = udt_n_ints(&node->reg) / stride;
    for(size_t i = 0; i < slots; i++)
    {
        uint64_t addr = udt_get_long(&node->reg, i * stride, address_cells);
        uint64_t size = udt_get_long(&node->reg, i * stride + address_cells, size_cells);
        if(target_addr >= addr && target_addr - addr < size)
        {
            size_t remaining = size - (target_addr - addr);
            if(*target_size > remaining)
                *target_size = remaining;
            return success;
        }
    }
    for(size_t i = 0; i < slots; i++)
    {
        uint64_t addr = udt_get_long(&node->reg, i * stride, address_cells);
        uint64_t size = udt_get_long(&node->reg, i * stride + address_cells, size_cells);
        if(addr > target_addr && addr - target_addr < *target_size)
            *target_size = addr - target_addr;
    }
    return 1;
}

static void add_reserved_range(uint64_t* mapped_size, uint64_t* reserved_size, uint64_t target_addr, uint64_t addr, uint64_t size)
{
    if(addr > target_addr && addr - target_addr < *mapped_size)
        *mapped_size = addr - target_addr;
    if(target_addr >= addr && target_addr - addr < size)
    {
        size_t remaining = target_addr + size - addr;
        if(remaining > *reserved_size)
            *reserved_size = remaining;
    }
}

static int do_lookup_range(struct dt_node* the_root, uint64_t target_addr, uint64_t* target_size, int flags)
{
    uint64_t mapped_size = 0;
    uint64_t reserved_size = 0;
    uint64_t unmapped_size = -1;
    uint64_t framebuffer_size = 0;
    struct dt_node node = *the_root;
    do
    {
        if(node.is_memory || node.is_in_reserved_memory)
        {
            int status = dt_node_lookup_range(&node, the_root, target_addr, target_size, flags);
            if(!status && *target_size > mapped_size)
                mapped_size = *target_size;
            if(status != 1 && node.is_framebuffer && *target_size > framebuffer_size)
                framebuffer_size = *target_size;
            if(status == 1 && *target_size < unmapped_size)
                unmapped_size = *target_size;
            if(status == 2 && *target_size > reserved_size)
                reserved_size = *target_size;
        }
    }
    while(!dt_node_next(&node, the_root));
    if(!(flags & LOOKUP_IGNORE_RESERVED_MEMORY))
    {
        size_t n_reserved = udt_n_reservations(the_root->node.udt);
        for(size_t i = 0; i < n_reserved; i++)
        {
            uint64_t addr, size;
            udt_get_reservation(the_root->node.udt, i, &addr, &size);
            add_reserved_range(&mapped_size, &reserved_size, target_addr, addr, size);
        }
    }
    if((flags & LOOKUP_FRAMEBUFFER_IS_MEMORY) && framebuffer_size)
    {
        //treat framebuffer as memory, even if it's otherwise reserved
        *target_size = framebuffer_size;
        return UDTMEM_NORMAL;
    }
    else if(reserved_size)
    {
        *target_size = reserved_size;
        return UDTMEM_RESERVED;
    }
    else if(mapped_size)
    {
        *target_size = mapped_size;
        return UDTMEM_NORMAL;
    }
    else
    {
        *target_size = unmapped_size;
        return UDTMEM_RESERVED;
    }
}

UDT_API int udtmem_lookup_range(struct udt* udt, uint64_t base, uint64_t* size, int flags)
{
    struct dt_node the_root = {};
    udt_begin(&the_root.node, udt);
    struct udt_node tmp = the_root.node;
    if(!udt_next(&tmp, UDT_CHILD) && !*udt_node_name(&tmp) && udt_next(&tmp, UDT_SIBLING))
        the_root.node = tmp;
    fill_dt_node(&the_root, &the_root);
    int kind = do_lookup_range(&the_root, base, size, flags);
    uint64_t end = base + *size;
    while(end > base)
    {
        int kind2 = do_lookup_range(&the_root, end, size, flags);
        if(kind != kind2)
        {
            *size = end - base;
            break;
        }
        if(end + *size < end)
            break;
        end += *size;
    }
    return kind;
}
