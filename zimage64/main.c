/*
 * zimage64 shim —— V168 定制版（2026-12-19）
 *
 * 上游：https://gitlab.com/sleirsgoevy/zimage64（Sonya Sireneva，GPL-2.0）
 * 本文件在上游 main.c 基础上按 v168-linux-port 的实测方案（见 v168-ci docs/7-*.md）改了 3 处：
 *   1) 用镜像自带的 DTB（mkzimage64 回填在镜像头 0x2c 的 dtb_off），忽略 LK 传进来的 dt；
 *   2) 跳转前把 TOPRGU 看门狗 arm 成 120 s（基址 0x10212000），内核没接管时能自愈；
 *   3) 解压完把 _start 区和解压区都 disable_mmu（清 cache），避免从旧 DRAM 取指。
 * 帧缓冲 beacon（原方案的 0xbf330000 色块）这里没加。
 */
#include "uzlib/src/uzlib.h"
#include "dt.h"
#include "mmu.h"

#define TOPRGU_BASE     0x10212000UL
#define WDT_ARM_SECONDS 120

static volatile uint32_t* const wdt = (volatile uint32_t*)TOPRGU_BASE;

/* 看门狗（v2 顺序）：先清状态、先关再设，否则残留状态会让第一次 arm 在数秒内误复位 */
static void wdt_arm(uint32_t seconds)
{
    wdt[0x0c / 4] = 0x3;                           /* WDT_STATUS: 清残留 irq/reset 状态 */
    wdt[0x00 / 4] = 0x22000000;                    /* WDT_MODE: KEY | EN=0，先关 */
    wdt[0x04 / 4] = ((seconds * 64) << 5) | 0x8;   /* WDT_LENGTH: 1/64 s 单位，key 0x8 */
    wdt[0x08 / 4] = 0x1971;                        /* WDT_RST: 喂一次 */
    wdt[0x00 / 4] = 0x22000000 | 1;                /* WDT_MODE: KEY | EN */
}

static void unpack_kernel(const void* src, size_t src_sz, void* dst, size_t dst_sz)
{
    uzlib_init();
    struct uzlib_uncomp uncomp = {
        .source = src,
        .source_limit = (uint8_t*)src + src_sz,
        .dest_start = dst,
        .dest = dst,
        .dest_limit = (uint8_t*)dst + dst_sz,
    };
    uzlib_uncompress_init(&uncomp, 0, 0);
    uzlib_zlib_parse_header(&uncomp);
    uzlib_uncompress_chksum(&uncomp);
}

static void* the_dt;

static unsigned __int128 resolve_dt_node(const char* path)
{
    size_t size = 0;
    void* data = resolve_property(the_dt, path, &size);
    return ((unsigned __int128)size << 64) | (uint64_t)data;
}

static uintptr_t call_payloads(uintptr_t p)
{
    size_t sz;
    while((sz = *(uintptr_t*)p))
    {
        p += 8;
        ((void(*)(unsigned __int128(*)(const char*)))p)(resolve_dt_node);
        p += sz;
    }
    return p + 8;
}

extern const uint64_t compressed_size;
extern const uint64_t uncompressed_size;
extern const uint64_t image_size;
extern const char _start[];
extern const char _end[];

unsigned __int128 main(void* dt)
{
    /* 1) 用 mkzimage64 追加的自带 DTB（镜像头 0x2c 处回填的 dtb_off），不用 LK 传的 */
    uint32_t dtb_off = *(const volatile uint32_t*)(_start + 0x2c);
    if(dtb_off)
        dt = (void*)(_start + dtb_off);

    the_dt = dt;
    maybe_replace_cmdline(dt);
    /* 2) 跳转前把看门狗 arm 成 120 s（此时 MMU 还关着，0x10212000 是物理地址） */
    wdt_arm(WDT_ARM_SECONDS);

    uintptr_t src = call_payloads((uintptr_t)_end);
    enable_mmu((uintptr_t)_start, (uintptr_t)_start + image_size);
    uint64_t kernel_header[8];
    unpack_kernel((void*)src, compressed_size, kernel_header, sizeof(kernel_header));
    uintptr_t dst = (uintptr_t)(src + compressed_size);
    dst -= kernel_header[1];
    dst = (dst + 0x1fffff) & -0x200000;
    dst += kernel_header[1];
    unpack_kernel((void*)src, compressed_size, (void*)dst, uncompressed_size);
    /* 3) 两个区都清 cache 再关 MMU */
    disable_mmu((uintptr_t)_start, (uintptr_t)_start + image_size);
    disable_mmu(dst, dst + uncompressed_size);
    return ((unsigned __int128)dst << 64) | (uint64_t)dt;
}
