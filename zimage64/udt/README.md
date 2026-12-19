# udt

This is yet another embeddable library for reading Flattened Device Trees (FDTs). It does so without relying on memory allocations and external APIs (all functions are O(1) on memory).

## Usage

`#include "udt.h"`, and add `udt.c` to your build system.

Or `#include "udt-static.h"` to use as a header-only library, in case you want to benefit from inlining without enabling LTO globally in the project.

## License

The library is licensed under the 2-clause BSD license. See [LICENSE](LICENSE) for details.
