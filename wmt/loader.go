// SPDX-License-Identifier: GPL-2.0-only
//
// wmt_loader 的 Go 重写：把 SoC 内建 consys（MT6735/MT6737T）的 chipid
// 告诉内核 WMT detect 驱动，并初始化 connectivity 驱动。
//
// 原厂流程（artifacts/wmt/REPORT.md §3.1）：
//   1) open("/dev/wmtdetect")
//   2) GET_SOC_CHIP_ID → 读到 SOC 原始 chipid（MT6735 = 0x0321）
//   3) SET_CHIP_ID(原始 chipid)  → 内核 gConnectivityChipId
//   4) 归一化：0x321/0x335/0x337 → 0x6735；0x326 → 0x6755；0x279 → 0x6797
//   5) MODULE_CLEANUP → DO_MODULE_INIT(归一化 chipid)
//      （内核 connectivity/Makefile 定义了 MTK_WCN_REMOVE_KERNEL_MODULE，
//        所以 DO_MODULE_INIT 会真正执行 do_connectivity_driver_init()：
//        设置 chip_type=SOC 并初始化 WMT/BT/GPS/WLAN 驱动）
//
// 原厂还会写 Android property、unlink /dev/wmtWifi、chown /proc 节点；
// 这些在 initramfs 里不需要（devtmpfs 会自动创建 /dev/wmtWifi）。
package main

import (
	"fmt"
	"syscall"
)

// DetectDevPath 是 WMT detect 字符设备（major 154）。
const DetectDevPath = "/dev/wmtdetect"

// normalizeChipID 复刻原厂 wmt_loader 的 chipid 归一化。
func normalizeChipID(id int) int {
	switch {
	case id == 0x0321 || id == 0x0335 || id == 0x0337:
		return 0x6735 // denali（MT6735/MT6737T）
	case id == 0x0326:
		return 0x6755 // jade
	case id == 0x0279:
		return 0x6797
	}
	return id
}

// runLoader 执行 wmt_loader 的等价流程。
func runLoader(verbose bool) (int, error) {
	fd, err := syscall.Open(DetectDevPath, syscall.O_RDWR, 0)
	if err != nil {
		return 0, fmt.Errorf("open %s: %w（WMT detect 驱动没起来？）", DetectDevPath, err)
	}
	defer syscall.Close(fd)

	// 1) 取 SOC chipid。这个 ioctl 的返回值就是 chipid。
	socID, errno := ioctlRet(fd, ioctlGetSocChipID, 0)
	if errno != 0 {
		return 0, fmt.Errorf("COMBO_IOCTL_GET_SOC_CHIP_ID: %v", errno)
	}
	if verbose {
		logf("SOC chipid = 0x%04x", socID)
	}
	if socID <= 0 {
		return 0, fmt.Errorf("SOC chipid 非法（0x%x）", socID)
	}

	// 2) 把原始 chipid 写进内核（gConnectivityChipId）。
	if _, errno := ioctlArg(fd, ioctlSetChipID, socID); errno != 0 {
		return 0, fmt.Errorf("COMBO_IOCTL_SET_CHIP_ID(0x%04x): %v", socID, errno)
	}

	// 3) 归一化成最终 chipid（0x0321 → 0x6735）。
	chipID := normalizeChipID(socID)
	if verbose {
		logf("归一化 chipid = 0x%04x", chipID)
	}

	// 4) 模块清理 + 初始化。原厂在内核 built-in 时这两步也可能返回 0。
	if _, errno := ioctlArg(fd, ioctlModuleCleanup, chipID); errno != 0 && verbose {
		logf("COMBO_IOCTL_MODULE_CLEANUP 返回 %v（可继续）", errno)
	}
	initRet, errno := ioctlArg(fd, ioctlDoModuleInit, chipID)
	if errno != 0 {
		return chipID, fmt.Errorf("COMBO_IOCTL_DO_MODULE_INIT(0x%04x): %v", chipID, errno)
	}
	if initRet != 0 {
		// do_connectivity_driver_init() 会把各子模块 init 的返回值累加，
		// 个别子模块失败时仍可能继续，这里只告警。
		logf("do_connectivity_driver_init 返回 %d（个别子模块可能没初始化成功）", initRet)
	}

	logf("loader 完成：chipid=0x%04x", chipID)
	return chipID, nil
}
