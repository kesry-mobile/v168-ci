#pragma once
#include <stdint.h>
#include <stddef.h>

#ifndef UDT_API
#define UDT_API
#endif

struct udt
{
    uintptr_t reservations;
    uintptr_t reservations_end;
    uintptr_t blob;
    uintptr_t strings_table;
    uintptr_t strings_table_end;
    int flags;
};

struct udt_node
{
    struct udt* udt;
    uintptr_t pos;
    size_t depth;
};

struct udt_property
{
    struct udt* udt;
    uintptr_t pos;
};

enum
{
    UDT_CHILD = 1,
    UDT_SIBLING = 2,
};

/*
  Initializes `udt` with the provided Flattened Device Tree.

  Returns 0 on success and -1 on failure. Time complexity: O(n)
*/
UDT_API int udt_open(struct udt* udt, void* dt, size_t dt_size);

/*
  Returns the number of reserved memory entries stored in the FDT.

  Time complexity: O(1)
*/
UDT_API size_t udt_n_reservations(struct udt* udt);

/*
  Returns the reservation at index `idx` in the reservation entry table.
  
  Time complexity: O(1)
*/
UDT_API void udt_get_reservation(struct udt* udt, size_t idx, uint64_t* start, uint64_t* end);

/*
  Initializes `node` with an iterator to the FDT's root node.

  Note that the root node should contain exactly one child with name "", which is the actual root node.
  This is not validated.

  Time complexity: O(1)
*/
UDT_API void udt_begin(struct udt_node* node, struct udt* udt);

/*
  Returns the node name, or NULL if `node` is the root node.

  Time complexity: O(1)
*/
UDT_API const char* udt_node_name(struct udt_node* node);

/*
  Returns the node's nesting level. The root has a nesting level of 1, its only child has a nesting level of 2.

  Time complexity: O(1)
*/
UDT_API size_t udt_depth(struct udt_node* node);

/*
  Increments the iterator to the next eligible node.

  `which` is a bitmask of the following flags:
  * If `UDT_CHILD` is set, and the node has direct children, the first direct child will be returned.
  * Otherwise, if `UDT_SIBLING` is set, `udt_next` returns the next node after the current node (possibly at an
  outer nesting level).
  * Otherwise, an error is returned and the iterator is modified.

  Returns 0 on success and -1 on error. Time complexity: O(n) (at most O(n) if used to iterate the whole FDT).
*/
UDT_API int udt_next(struct udt_node* node, int which);

/*
  Retrieves the iterator to the parent of the current node. If the current node is the root, an error is returned
  and the iterator is unmodified.

  Returns 0 on success and -1 on error. Time complexity: O(n) (not amortized, O(n**2) if used to iterate parents).
*/
UDT_API int udt_parent(struct udt_node* node);

/*
  Retrieves the iterator to the first property of the current node.

  Returns 0 on success and -1 on error. Time complexity: O(n)
*/
UDT_API int udt_first_property(struct udt_node* node, struct udt_property* prop);

/*
  Increments the iterator to the next property of the current node.

  Returns 0 on success and -1 on error. Time complexity: O(n) (at most O(n) if used to iterate all properties).
*/
UDT_API int udt_next_property(struct udt_property* prop);

/*
  Returns the property's name.

  Time complexity: O(1)
*/
UDT_API const char* udt_property_name(struct udt_property* prop);

/*
  Returns the pointer & size of the property's data. The data can be arbitrary bytes.

  Time complexity: O(1)
*/
UDT_API size_t udt_property_data(struct udt_property* prop, void** data);

/*
  Returns the number of 32-bit integers the property holds, if reinterpreted as integers.

  Time complexity: O(1)
*/
UDT_API size_t udt_n_ints(struct udt_property* prop);

/*
  Returns the value of a big-endian 32-bit integer at index `idx`.

  Time complexity: O(1)
*/
UDT_API uint32_t udt_get_int(struct udt_property* prop, size_t idx);

/*
  Returns the value of a multi-dword big-endian integer consisting of `count` dwords at dword offset `offset`.

  Time complexity: O(count).
*/
UDT_API uintmax_t udt_get_long(struct udt_property* prop, size_t offset, size_t count);

/*
  Removes the node from the devicetree. All iterators to that node, its subnodes & their properties are invalidated.

  Time complexity: O(node size)
*/
UDT_API void udt_remove_node(struct udt_node* node);

/*
  Removes the property from the devicetree. All iterators to that property are invalidated.

  Time complexity: O(node size)
*/
UDT_API void udt_remove_property(struct udt_property* prop);
