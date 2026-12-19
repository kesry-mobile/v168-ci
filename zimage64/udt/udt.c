#include "udt.h"

enum
{
    FLAGS_PROPERTIES_BEFORE_NODES,
};

static inline uint32_t read_be32(uint8_t* ptr)
{
    uint32_t ans = 0;
    for(size_t i = 0; i < 4; i++)
        ans = 256 * ans + ptr[i];
    return ans;
}

static inline uint64_t read_be64(uint8_t* ptr)
{
    uint64_t ans = 0;
    for(size_t i = 0; i < 8; i++)
        ans = 256 * ans + ptr[i];
    return ans;
}

static int validate_devicetree(uintptr_t begin, uintptr_t strings, uintptr_t strings_end)
{
    uintptr_t cur = begin;
    size_t depth = 1;
    int flags = FLAGS_PROPERTIES_BEFORE_NODES;
    int had_node = 0;
    while(depth > 0)
    {
        if(strings_end - cur < 4)
            return -1;
        uint32_t kind = read_be32((uint8_t*)cur);
        cur += 4;
        if(kind == 1)
        {
            depth++;
            while(cur < strings_end && *(uint8_t*)cur)
                cur++;
            if(cur == strings_end)
                return -1;
            cur++;
            while(cur < strings_end && (cur - begin) % 4)
                cur++;
            if(cur == strings_end)
                return -1;
            had_node = 0;
        }
        else if(kind == 2 || kind == 9)
        {
            depth--;
            had_node = 1;
        }
        else if(kind == 3)
        {
            if(had_node)
                flags &= ~FLAGS_PROPERTIES_BEFORE_NODES;
            if(strings_end - cur < 8)
                return -1;
            uint32_t len = read_be32((uint8_t*)cur);
            uint32_t nameoff = read_be32((uint8_t*)(cur + 4));
            if(nameoff >= strings_end - strings)
                return -1;
            uintptr_t s = strings + nameoff;
            while(s < strings_end && *(uint8_t*)s)
                s++;
            if(s == strings_end)
                return -1;
            cur += 8;
            len = ((len - 1) | 3) + 1;
            if(strings_end - cur < len)
                return -1;
            cur += len;
        }
        else if(kind == 4)
            continue;
        else
            return -1;
    }
    return flags;
}

UDT_API int udt_open(struct udt* udt, void* dt, size_t dt_size)
{
    if(dt_size < 40) //size of header
        return -1;
    uintptr_t dt_ptr = (uintptr_t)dt;
    uint8_t* ptr = (uint8_t*)dt_ptr;
    if(read_be32(ptr) != 0xd00dfeed)
        return -1;
    size_t size = read_be32(ptr + 4);
    if(size < 40 || size > dt_size)
        return -1;
    uintptr_t dt_end = dt_ptr + size;
    uintptr_t dt_struct = dt_ptr + read_be32(ptr + 8);
    uintptr_t dt_strings = dt_ptr + read_be32(ptr + 12);
    if(dt_struct < dt_ptr || dt_struct >= dt_end || dt_strings < dt_ptr || dt_strings >= dt_end)
        return -1;
    if((udt->flags = validate_devicetree(dt_struct, dt_strings, dt_end)) < 0)
        return -1;
    udt->reservations = dt_ptr + read_be32(ptr + 16);
    if(udt->reservations < dt_ptr || udt->reservations >= dt_end)
        return -1;
    uintptr_t res_end = udt->reservations;
    while(dt_end - res_end >= 16 && (read_be64((uint8_t*)res_end) || read_be64((uint8_t*)(res_end + 8))))
        res_end += 16;
    if(dt_end - res_end < 16)
        return -1;
    udt->reservations_end = res_end;
    udt->blob = dt_struct;
    udt->strings_table = dt_strings;
    udt->strings_table_end = dt_end;
    return 0;
}

UDT_API size_t udt_n_reservations(struct udt* udt)
{
    return (udt->reservations_end - udt->reservations) / 16;
}

UDT_API void udt_get_reservation(struct udt* udt, size_t idx, uint64_t* start, uint64_t* end)
{
    *start = read_be64((uint8_t*)(udt->reservations + 16 * idx));
    *end = read_be64((uint8_t*)(udt->reservations + 16 * idx + 8));
}

UDT_API void udt_begin(struct udt_node* node, struct udt* udt)
{
    node->udt = udt;
    node->pos = udt->blob;
    node->depth = 1;
}

UDT_API const char* udt_node_name(struct udt_node* node)
{
    if(node->depth == 1)
        return 0;
    return (char*)node->pos;
}

UDT_API size_t udt_depth(struct udt_node* node)
{
    return node->depth;
}

static uintptr_t skip_property(uintptr_t ptr)
{
    return ptr + 8 + (uint32_t)(((read_be32((uint8_t*)ptr) - 1) | 3) + 1);
}

static uintptr_t skip_node(uintptr_t ptr)
{
    uintptr_t p0 = ptr;
    while(*(uint8_t*)ptr++);
    ptr += (p0 - ptr) % 4;
    size_t depth = 1;
    while(depth)
    {
        uint32_t kind = read_be32((uint8_t*)ptr);
        ptr += 4;
        if(kind == 1)
        {
            while(*(uint8_t*)ptr++);
            ptr += (p0 - ptr) % 4;
            depth++;
        }
        else if(kind == 2 || kind == 9)
            depth--;
        else if(kind == 3)
            ptr = skip_property(ptr);
    }
    return ptr;
}

UDT_API int udt_next(struct udt_node* node, int which)
{
    if(!(which & (UDT_CHILD|UDT_SIBLING)))
        return -1;
    uintptr_t ptr = node->pos;
    size_t depth = node->depth;
    if((which & UDT_CHILD))
    {
        if(node->depth != 1)
        {
            while(*(uint8_t*)ptr++);
            ptr += (node->pos - ptr) % 4;
        }
        for(;;)
        {
            uint32_t kind = read_be32((uint8_t*)ptr);
            ptr += 4;
            if(kind == 1)
            {
                node->pos = ptr;
                node->depth = depth + 1;
                return 0;
            }
            else if(kind == 2 || kind == 9)
                break;
            else if(kind == 3)
                ptr = skip_property(ptr);
        }
    }
    else if(node->depth == 1)
        return -1;
    else
        ptr = skip_node(ptr);
    if(!(which & UDT_SIBLING))
        return -1;
    depth--;
    while(depth > 0)
    {
        uint32_t kind = read_be32((uint8_t*)ptr);
        ptr += 4;
        if(kind == 1)
        {
            node->pos = ptr;
            node->depth = depth + 1;
            return 0;
        }
        else if(kind == 2 || kind == 9)
            depth--;
        else if(kind == 3)
            ptr = skip_property(ptr);
    }
    return -1;
}

UDT_API int udt_parent(struct udt_node* node)
{
    struct udt_node i, ans = {};
    udt_begin(&i, node->udt);
    while(i.pos < node->pos)
    {
        if(i.depth == node->depth - 1)
            ans = i;
        if(udt_next(&i, UDT_CHILD | UDT_SIBLING))
            break;
    }
    if(ans.udt)
    {
        *node = ans;
        return 9;
    }
    return -1;
}

static uintptr_t udt_do_next_property(uintptr_t ptr, int flags)
{
    uintptr_t base_ptr = ptr;
    for(;;)
    {
        uint32_t kind = read_be32((uint8_t*)ptr);
        ptr += 4;
        if(kind == 1)
        {
            if((flags & FLAGS_PROPERTIES_BEFORE_NODES))
                return 0;
            ptr = skip_node(ptr);
        }
        else if(kind == 2 || kind == 9)
            return 0;
        else if(kind == 3)
            return ptr;
    }
    return 0;
}

UDT_API int udt_first_property(struct udt_node* node, struct udt_property* prop)
{
    uintptr_t p = node->pos;
    if(node->depth != 1)
    {
        while(*(uint8_t*)p)
            p++;
        p += (node->pos - p) % 4;
    }
    p = udt_do_next_property(p, node->udt->flags);
    if(p)
    {
        prop->udt = node->udt;
        prop->pos = p;
        return 0;
    }
    return -1;
}

UDT_API int udt_next_property(struct udt_property* prop)
{
    uintptr_t p = udt_do_next_property(skip_property(prop->pos), prop->udt->flags);
    if(p)
    {
        prop->pos = p;
        return 0;
    }
    return -1;
}

UDT_API const char* udt_property_name(struct udt_property* prop)
{
    return (const char*)(prop->udt->strings_table + read_be32((uint8_t*)(prop->pos + 4)));
}

UDT_API size_t udt_property_data(struct udt_property* prop, void** data)
{
    if(data)
        *data = (void*)(prop->pos + 8);
    return read_be32((uint8_t*)prop->pos);
}

UDT_API size_t udt_n_ints(struct udt_property* prop)
{
    return udt_property_data(prop, 0) / 4;
}

UDT_API uint32_t udt_get_int(struct udt_property* prop, size_t idx)
{
    void* p;
    udt_property_data(prop, &p);
    return read_be32((uint8_t*)p + 4 * idx);
}

UDT_API uintmax_t udt_get_long(struct udt_property* prop, size_t offset, size_t count)
{
    if(!count)
        return 0;
    if(sizeof(uintmax_t) <= 4)
        return udt_get_int(prop, offset + count - 1);
    uintmax_t ans = 0;
    for(size_t i = 0; i < count; i++)
        ans = (ans << 32) | udt_get_int(prop, offset + i);
    return ans;
}

UDT_API void udt_remove_node(struct udt_node* node)
{
    uintptr_t p0 = node->pos - 4;
    uintptr_t p = skip_node(node->pos);
    while(p0 < p)
    {
        *(uint8_t*)p0++ = 0;
        *(uint8_t*)p0++ = 0;
        *(uint8_t*)p0++ = 0;
        *(uint8_t*)p0++ = 4;
    }
}

UDT_API void udt_remove_property(struct udt_property* prop)
{
    uintptr_t p0 = prop->pos - 4;
    uintptr_t p = skip_property(prop->pos);
    while(p0 < p)
    {
        *(uint8_t*)p0++ = 0;
        *(uint8_t*)p0++ = 0;
        *(uint8_t*)p0++ = 0;
        *(uint8_t*)p0++ = 4;
    }
}
