// SPDX-License-Identifier: GPL-2.0-only
//
// wmtctl —— V168 的 WMT/WiFi/BT/GPS 用户态（用 Go 重写原厂 bionic 程序）。
//
// 原厂用户态 wmt_loader/6620_launcher 是 32 位 Android bionic 程序，在
// musl initramfs 里不能执行；这里按 artifacts/wmt/REPORT.md 的逆向结果
// 重新实现同样的内核接口：
//
//   wmtctl loader    wmt_loader 等价：/dev/wmtdetect 上设 chipid + 初始化驱动
//   wmtctl launcher  6620_launcher 等价：/dev/stpwmt 命令服务 + patch 元数据
//   wmtctl wifi on|off  /dev/wmtWifi 写 '1'/'0'
//   wmtctl all       loader 后接 launcher（init 里用这个）
package main

import (
	"flag"
	"fmt"
	"os"
	"strings"
)

const version = "wmtctl 0.1.0 (Go) for V168 / MT6737T consys"

// logf 统一日志前缀，输出到串口（initramfs 里 stdout 是 /dev/console）。
func logf(format string, args ...any) {
	fmt.Printf("[wmtctl] "+format+"\n", args...)
}

func usage() {
	fmt.Fprintf(os.Stderr, `%s

用法：
  wmtctl loader [-v]                     wmt_loader 的等价实现（设 chipid + 初始化驱动）
  wmtctl launcher [-p DIR] [-chipid N] [-v]
                                         6620_launcher 的等价实现（/dev/stpwmt 命令服务）
  wmtctl wifi on|off                    /dev/wmtWifi 写 '1'/'0' 控制 WLAN 电源
  wmtctl all [-p DIR] [-v]              loader + launcher（init 用）
  wmtctl version

说明：固件目录默认 %s（含 WMT_SOC.cfg / ROMv2_lm_patch_*.bin / WIFI_RAM_CODE_6735）。
`, version, DefaultPatchDir)
}

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(2)
	}

	switch os.Args[1] {
	case "loader":
		os.Exit(cmdLoader(os.Args[2:]))
	case "launcher":
		os.Exit(cmdLauncher(os.Args[2:]))
	case "wifi":
		os.Exit(cmdWifi(os.Args[2:]))
	case "all":
		os.Exit(cmdAll(os.Args[2:]))
	case "version", "-version", "--version":
		fmt.Println(version)
	case "-h", "--help", "help":
		usage()
	default:
		fmt.Fprintf(os.Stderr, "未知子命令：%s\n\n", os.Args[1])
		usage()
		os.Exit(2)
	}
}

func cmdLoader(args []string) int {
	fs := flag.NewFlagSet("loader", flag.ExitOnError)
	verbose := fs.Bool("v", false, "详细日志")
	_ = fs.Parse(args)

	if _, err := runLoader(*verbose); err != nil {
		logf("loader 失败：%v", err)
		return 1
	}
	return 0
}

func cmdLauncher(args []string) int {
	opt := launcherOptions{patchDir: DefaultPatchDir}
	fs := flag.NewFlagSet("launcher", flag.ExitOnError)
	fs.StringVar(&opt.patchDir, "p", DefaultPatchDir, "固件/patch 目录")
	fs.IntVar(&opt.chipID, "chipid", 0, "芯片 id（默认从内核 QUERY_CHIPID 取）")
	fs.BoolVar(&opt.verbose, "v", false, "详细日志")
	_ = fs.Parse(args)

	if err := runLauncher(opt); err != nil {
		logf("launcher 失败：%v", err)
		return 1
	}
	return 0
}

func cmdWifi(args []string) int {
	if len(args) != 1 {
		fmt.Fprintln(os.Stderr, "用法：wmtctl wifi on|off")
		return 2
	}
	var on bool
	switch strings.ToLower(args[0]) {
	case "on", "1", "up":
		on = true
	case "off", "0", "down":
		on = false
	default:
		fmt.Fprintf(os.Stderr, "未知参数：%s（要 on 或 off）\n", args[0])
		return 2
	}
	if err := setWifiPower(on); err != nil {
		logf("wifi %s 失败：%v", args[0], err)
		return 1
	}
	return 0
}

func cmdAll(args []string) int {
	opt := launcherOptions{patchDir: DefaultPatchDir}
	fs := flag.NewFlagSet("all", flag.ExitOnError)
	fs.StringVar(&opt.patchDir, "p", DefaultPatchDir, "固件/patch 目录")
	fs.BoolVar(&opt.verbose, "v", false, "详细日志")
	_ = fs.Parse(args)

	chipID, err := runLoader(opt.verbose)
	if err != nil {
		logf("loader 失败：%v", err)
		return 1
	}
	if opt.chipID == 0 {
		opt.chipID = chipID
	}

	// launcher 是常驻命令服务；runLauncher 内部处理 SIGTERM/SIGINT。
	if err := runLauncher(opt); err != nil {
		logf("launcher 失败：%v", err)
		return 1
	}
	return 0
}
