// SPDX-License-Identifier: GPL-2.0-only
//
// V168 WMT 用户态（Go 版）：Linux ioctl 号与内核头一致。
//
// 内核侧定义（v168-7.3.9 分支 drivers/misc/mediatek/connectivity）：
//   - /dev/wmtdetect: common_detect/wmt_detect.h   WMT_DETECT_IOC_MAGIC = 'w'
//   - /dev/stpwmt:    common_main/linux/wmt_dev.c  WMT_IOC_MAGIC = 0xa0
//   - /dev/wmtWifi:   wlan/wmt_chrdev_wifi.c       （写 '1'/'0' 控制电源）
//
// 注意：ioctl 号里的 size 字段由内核编译时的 sizeof(参数类型) 决定。内核是
// arm64（64 位），所以 char* 类 ioctl（SET_PATCH_NAME/SET_PATCH_INFO 等）的
// size 是 8，不是原厂 32 位用户态使用的 4。本文件按 64 位内核计算。
package main

import (
	"syscall"
	"unsafe"
)

const (
	dirNone  = 0
	dirWrite = 1
	dirRead  = 2
)

// ioc 拼出 Linux _IOC 号。
func ioc(dir, typ, nr, size uintptr) uintptr {
	return dir<<30 | typ<<8 | nr | size<<16
}

var ptrSize = uintptr(unsafe.Sizeof(uintptr(0)))

// /dev/wmtdetect —— WMT_DETECT_IOC_MAGIC 'w'
const wmtDetectMagic = 0x77

var (
	ioctlGetChipID     = ioc(dirRead, wmtDetectMagic, 0, 4)  // COMBO_IOCTL_GET_CHIP_ID
	ioctlSetChipID     = ioc(dirWrite, wmtDetectMagic, 1, 4) // COMBO_IOCTL_SET_CHIP_ID
	ioctlExtChipDetect = ioc(dirRead, wmtDetectMagic, 2, 4)  // COMBO_IOCTL_EXT_CHIP_DETECT
	ioctlGetSocChipID  = ioc(dirRead, wmtDetectMagic, 3, 4)  // COMBO_IOCTL_GET_SOC_CHIP_ID
	ioctlDoModuleInit  = ioc(dirRead, wmtDetectMagic, 4, 4)  // COMBO_IOCTL_DO_MODULE_INIT
	ioctlModuleCleanup = ioc(dirRead, wmtDetectMagic, 5, 4)  // COMBO_IOCTL_MODULE_CLEANUP
	ioctlExtChipPwrOn  = ioc(dirRead, wmtDetectMagic, 6, 4)  // COMBO_IOCTL_EXT_CHIP_PWR_ON
	ioctlExtChipPwrOff = ioc(dirRead, wmtDetectMagic, 7, 4)  // COMBO_IOCTL_EXT_CHIP_PWR_OFF
	ioctlDoSdioAutok   = ioc(dirRead, wmtDetectMagic, 8, 4)  // COMBO_IOCTL_DO_SDIO_AUDOK
)

// /dev/stpwmt —— WMT_IOC_MAGIC 0xa0
const stpWmtMagic = 0xa0

var (
	ioctlSetPatchName    = ioc(dirWrite, stpWmtMagic, 4, ptrSize)        // _IOW(0xa0,4,char*)
	ioctlSetStpMode      = ioc(dirWrite, stpWmtMagic, 5, 4)              // _IOW(0xa0,5,int)
	ioctlFuncOnOffCtrl   = ioc(dirWrite, stpWmtMagic, 6, 4)              // _IOW(0xa0,6,int)
	ioctlLpbkPowerCtrl   = ioc(dirWrite, stpWmtMagic, 7, 4)              // _IOW(0xa0,7,int)
	ioctlLpbkTest        = ioc(dirRead|dirWrite, stpWmtMagic, 8, ptrSize) // _IOWR(0xa0,8,char*)
	ioctlGetChipInfo     = ioc(dirRead, stpWmtMagic, 12, 4)              // _IOR(0xa0,12,int)
	ioctlSetLauncherKill = ioc(dirWrite, stpWmtMagic, 13, 4)             // _IOW(0xa0,13,int)
	ioctlSetPatchNum     = ioc(dirWrite, stpWmtMagic, 14, 4)             // _IOW(0xa0,14,int)
	ioctlSetPatchInfo    = ioc(dirWrite, stpWmtMagic, 15, ptrSize)       // _IOW(0xa0,15,char*)
	ioctlPortName        = ioc(dirRead|dirWrite, stpWmtMagic, 20, ptrSize) // _IOWR(0xa0,20,char*)
	ioctlWmtCfgName      = ioc(dirRead|dirWrite, stpWmtMagic, 21, ptrSize) // _IOWR(0xa0,21,char*)
	ioctlQueryChipID     = ioc(dirRead, stpWmtMagic, 22, 4)              // _IOR(0xa0,22,int)
	ioctlTellChipID      = ioc(dirWrite, stpWmtMagic, 23, 4)             // _IOW(0xa0,23,int)
	ioctlCoredumpCtrl    = ioc(dirWrite, stpWmtMagic, 24, 4)             // _IOW(0xa0,24,int)
)

// sTCPStep 保留：原厂 launcher 用 -m 改 stp mode；SOC 流程固定
// (STP_BTIF_FULL=3) | (WMT_FM_COMM=2)<<4 = 0x23。
const stpModeBtifFmComm = 0x23

// WMT_PATCH_INFO（core/include/wmt_lib.h）：UINT32 + UINT8[4] + UINT8[256]。
// 内核用 sizeof(WMT_PATCH_INFO) 做 copy_from_user，布局必须一致。
type wmtPatchInfo struct {
	downloadSeq uint32
	addRess     [4]byte
	patchName   [256]byte
}

// WMT_NAME_MAX 是内核 NAME_MAX（255）拷贝长度。
const wmtNameMax = 255

// ioctlRet 发起 ioctl；返回值取 r1（内核里的 retval / 查询类 ioctl 的返回值）。
func ioctlRet(fd int, req, arg uintptr) (int, syscall.Errno) {
	r, _, errno := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), req, arg)
	return int(r), errno
}

// ioctlArg 用于 arg 是立即数（int/ulong）的 ioctl。
func ioctlArg(fd int, req uintptr, arg int) (int, syscall.Errno) {
	return ioctlRet(fd, req, uintptr(int64(arg)))
}

// ioctlBuf 用于 arg 是用户态缓冲区的 ioctl。缓冲区必须是 NUL 结尾的
// 至少 len(payload)+1 字节。
func ioctlBuf(fd int, req uintptr, buf []byte) (int, syscall.Errno) {
	return ioctlRet(fd, req, uintptr(unsafe.Pointer(&buf[0])))
}
