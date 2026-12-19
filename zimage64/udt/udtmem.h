#pragma once
#include <stdint.h>
#include <stddef.h>
#include "udt.h"

#ifndef UDT_API
#define UDT_API
#endif

enum
{
    UDTMEM_NORMAL,
    UDTMEM_RESERVED,
    UDTMEM_NTYPES,
};

enum
{
    LOOKUP_IGNORE_RESERVED_MEMORY,
    LOOKUP_FRAMEBUFFER_IS_MEMORY,
};

/*
  Looks up the memory range starting at `base`.

  Returns the type of the memory (UDTMEM_NORMAL or UDTMEM_RESERVED). `size` is filled with the size of the range.

  If the range spans to the end of the memory space, `size` has the value -1.
*/
UDT_API int udtmem_lookup_range(struct udt* udt, uint64_t base, uint64_t* size, int flags);
