// SPDX-License-Identifier: GPL-2.0-only
//
// 6620_launcher 的 Go 重写：内核 WMT 驱动的用户态代理。
//
// 协议（artifacts/wmt/REPORT.md §4.5）：
//   内核 wmt_ctrl_ul_cmd() 把命令串放进 gDevWmt.cCmd 并等待；
//   用户态 read(/dev/stpwmt) 拿到命令串，处理后 write() 回 "ok"（成功）
//   或其它（失败）。内核只认前缀 "ok"。
//
// 命令（SOC/BTIF 流程）：
//   - open_stp / close_stp / rst_stp → 握手/复位，直接回 ok
//   - baud_<rate>_<fc>               → UART 流程才用，回 ok
//   - srh_patch                      → 扫描固件目录，把 patch 元数据
//                                      （WMT_PATCH_INFO）通过 ioctl 交给内核；
//                                      内核自己 filp_open 读固件并经 STP 下发。
//
// 原厂 launcher 的 SOC 流程（§4.1）：
//   SET_PATCH_NAME(空串) → SET_STP_MODE(0x23=BTIF|FM_COMM) → coredump 配置
//   → SET_LAUNCHER_KILL(0) → poll/read 循环
package main

import (
	"fmt"
	"io"
	"os"
	"os/signal"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

// StpWmtDevPath 是 WMT 控制字符设备（major 190）。
const StpWmtDevPath = "/dev/stpwmt"

// DefaultPatchDir 是放 WMT 固件的目录（内核 WMT 驱动 wmt_conf.h 也是 /etc/firmware/
// 打开 WMT_SOC.cfg 和 WIFI_RAM_CODE_6735；patch 文件也放这里）。
const DefaultPatchDir = "/etc/firmware"

type launcherOptions struct {
	patchDir string
	chipID   int // 0 = 从内核 QUERY_CHIPID 取
	verbose  bool
}

// runLauncher 启动命令服务循环（前台阻塞，init 里会被放到后台）。
func runLauncher(opt launcherOptions) error {
	fd, err := syscall.Open(StpWmtDevPath, syscall.O_RDWR, 0)
	if err != nil {
		return fmt.Errorf("open %s: %w（WMT 驱动没初始化？先跑 wmtctl loader）", StpWmtDevPath, err)
	}
	defer syscall.Close(fd)

	// 1) SET_PATCH_NAME：SOC 流程原厂传空串；这里传空的 NUL 填充缓冲。
	if errno := setPatchName(fd, ""); errno != 0 && opt.verbose {
		logf("SET_PATCH_NAME 返回 %v（继续）", errno)
	}

	// 2) SET_STP_MODE = BTIF + FM_COMM（0x23）。
	if _, errno := ioctlArg(fd, ioctlSetStpMode, stpModeBtifFmComm); errno != 0 {
		return fmt.Errorf("WMT_IOCTL_SET_STP_MODE(0x%02x): %v", stpModeBtifFmComm, errno)
	}

	// 3) chipid：优先命令行，其次问内核，最后默认 MT6735。
	chipID := opt.chipID
	if chipID == 0 {
		if v, errno := ioctlRet(fd, ioctlQueryChipID, 0); errno == 0 {
			chipID = normalizeChipID(v)
		}
	}
	if chipID == 0 {
		chipID = 0x6735
	}
	prefix := patchPrefixForChip(chipID)

	// 4) 告诉内核 launcher 还活着（STP 关闭时序用）。
	if _, errno := ioctlArg(fd, ioctlSetLauncherKill, 0); errno != 0 && opt.verbose {
		logf("SET_LAUNCHER_KILL(0) 返回 %v（继续）", errno)
	}

	// 5) 退出时把 launcher_kill 置 1，避免内核在 STP 关闭时等超时。
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGTERM, syscall.SIGINT, syscall.SIGHUP)

	logf("launcher 就绪：chipid=0x%04x patch 前缀=%s 目录=%s", chipID, prefix, opt.patchDir)

	buf := make([]byte, 256)
	for {
		select {
		case sig := <-stop:
			_, _ = ioctlArg(fd, ioctlSetLauncherKill, 1)
			logf("收到 %v，退出 launcher", sig)
			return nil
		default:
		}

		n, err := readWithTimeout(fd, buf, 2*time.Second)
		if err != nil {
			if err == syscall.EINTR {
				continue
			}
			return fmt.Errorf("read %s: %w", StpWmtDevPath, err)
		}
		if n <= 0 {
			continue // 超时
		}
		cmd := strings.TrimRight(string(buf[:n]), "\x00 \t\r\n")
		if cmd == "" {
			continue
		}
		if opt.verbose {
			logf("cmd=%q", cmd)
		}

		switch {
		case cmd == "srh_patch":
			if err := sendPatches(fd, prefix, opt.patchDir, opt.verbose); err != nil {
				logf("srh_patch 失败：%v", err)
				writeReply(fd, "resp_err")
			} else {
				writeReply(fd, "ok")
			}
		case cmd == "open_stp", cmd == "close_stp", cmd == "rst_stp",
			strings.HasPrefix(cmd, "baud_"):
			writeReply(fd, "ok")
		default:
			// 未知命令：宽松回 ok，避免内核侧一次失败就放弃（原厂回 cmd not found）。
			logf("未知命令 %q，回 ok（宽松模式）", cmd)
			writeReply(fd, "ok")
		}
	}
}

// setPatchName 把补丁文件名（或目录）交给内核；内核按 NAME_MAX 拷贝。
func setPatchName(fd int, name string) syscall.Errno {
	buf := make([]byte, wmtNameMax+1)
	copy(buf, name)
	_, errno := ioctlBuf(fd, ioctlSetPatchName, buf)
	return errno
}

// patchPrefixForChip 复刻原厂由 chipid 决定的 patch 文件名前缀。
func patchPrefixForChip(chipID int) string {
	switch chipID {
	case 0x6735, 0x6752, 0x6755, 0x8163, 0x6580, 0x6582:
		return "ROMv2_lm_patch"
	case 0x6620, 0x6628, 0x6630:
		return "ROMv2_patch"
	case 0x6592, 0x6571, 0x6572, 0x8127:
		return "ROMv1_patch"
	}
	return "ROMv2_lm_patch"
}

// sendPatches 扫描 patch 目录，把每个 patch 的元数据交给内核。
//
// 原厂逻辑（§4.3）：
//   offset 0x16: 2 字节大端 = 固件版本（可选校验）
//   offset 0x18: 4 字节 patchInfo
//     byte0 高半字节 = patch 总数，低半字节 = 下载序号
//     后 3 字节进 WMT_PATCH_INFO.addRess（原厂把 addRess[0] 清零）
func sendPatches(fd int, prefix, dir string, verbose bool) error {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return fmt.Errorf("读 patch 目录 %s: %w", dir, err)
	}

	var files []string
	for _, ent := range entries {
		if ent.IsDir() {
			continue
		}
		if strings.HasPrefix(ent.Name(), prefix) {
			files = append(files, filepath.Join(dir, ent.Name()))
		}
	}
	if len(files) == 0 {
		return fmt.Errorf("在 %s 找不到 %s* 固件", dir, prefix)
	}
	sort.Strings(files)

	patchNum := 0
	sent := 0
	for _, path := range files {
		info, err := readPatchInfo(path)
		if err != nil {
			return err
		}
		num := int(info[0] >> 4)
		seq := int(info[0] & 0x0f)
		if seq <= 0 {
			if verbose {
				logf("跳过 %s：patchInfo[0]=0x%02x 序号非法", path, info[0])
			}
			continue
		}
		if patchNum == 0 {
			patchNum = num
			if patchNum <= 0 || patchNum > 2 {
				return fmt.Errorf("%s 的 patch 总数非法（%d）", path, patchNum)
			}
			if _, errno := ioctlArg(fd, ioctlSetPatchNum, patchNum); errno != 0 {
				return fmt.Errorf("SET_PATCH_NUM(%d): %v", patchNum, errno)
			}
			if verbose {
				logf("patch 总数 = %d", patchNum)
			}
		}

		var pi wmtPatchInfo
		pi.downloadSeq = uint32(seq)
		// 原厂把 addRess[0] 清零，随后 3 字节来自文件 0x19..0x1b。
		pi.addRess = [4]byte{0, info[1], info[2], info[3]}
		copy(pi.patchName[:], path)

		buf := unsafe.Slice((*byte)(unsafe.Pointer(&pi)), int(unsafe.Sizeof(pi)))
		if _, errno := ioctlBuf(fd, ioctlSetPatchInfo, buf); errno != 0 {
			return fmt.Errorf("SET_PATCH_INFO(%s): %v", path, errno)
		}
		sent++
		if verbose {
			logf("patch seq=%d name=%s addr=%02x %02x %02x %02x",
				seq, path, pi.addRess[0], pi.addRess[1], pi.addRess[2], pi.addRess[3])
		}
	}
	if patchNum != 0 && sent != patchNum {
		return fmt.Errorf("patch 数量不匹配：文件头写 %d，实际发送 %d", patchNum, sent)
	}
	logf("已把 %d 个 patch 元数据交给内核（前缀 %s）", sent, prefix)
	return nil
}

// readPatchInfo 读 patch 文件 offset 0x18 的 4 字节 patchInfo。
func readPatchInfo(path string) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, fmt.Errorf("打开 %s: %w", path, err)
	}
	defer f.Close()

	if _, err := f.Seek(0x18, 0); err != nil {
		return nil, fmt.Errorf("seek %s: %w", path, err)
	}
	info := make([]byte, 4)
	if _, err := io.ReadFull(f, info); err != nil {
		return nil, fmt.Errorf("读 %s 的 patchInfo: %w", path, err)
	}
	return info, nil
}

// readWithTimeout 用 select 等 /dev/stpwmt 可读；超时返回 (0, nil)。
func readWithTimeout(fd int, buf []byte, timeout time.Duration) (int, error) {
	if fd < 0 || fd >= len(syscall.FdSet{}.Bits)*64 {
		return 0, fmt.Errorf("fd %d 超出 FdSet 范围", fd)
	}
	var rfds syscall.FdSet
	rfds.Bits[fd/64] |= int64(1) << (uint(fd) % 64)
	tv := syscall.NsecToTimeval(timeout.Nanoseconds())
	n, err := syscall.Select(fd+1, &rfds, nil, nil, &tv)
	if err != nil {
		return 0, err
	}
	if n == 0 {
		return 0, nil
	}
	return syscall.Read(fd, buf)
}

// writeReply 回内核；内核只认 "ok" 前缀。
func writeReply(fd int, reply string) {
	if _, err := syscall.Write(fd, []byte(reply)); err != nil {
		logf("写回 %q 失败：%v", reply, err)
	}
}
