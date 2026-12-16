// SPDX-License-Identifier: GPL-2.0-only
//
// /dev/wmtWifi 电源/模式控制：
//   写 '1' → mtk_wcn_wmt_func_on(WMTDRV_TYPE_WIFI)（给 connsys 上电 + 拉 wlan0）
//   写 '0' → mtk_wcn_wmt_func_off(WMTDRV_TYPE_WIFI)
// 原机由 libhardware_legacy.so 的 wifi_change_driver_state() 负责（REPORT §5）。
package main

import (
	"fmt"
	"syscall"
)

// WifiDevPath 是 WLAN 电源控制节点（major 153）。
const WifiDevPath = "/dev/wmtWifi"

// setWifiPower 打开/关闭 WLAN（写单个字符 '1'/'0'）。
func setWifiPower(on bool) error {
	fd, err := syscall.Open(WifiDevPath, syscall.O_RDWR, 0)
	if err != nil {
		return fmt.Errorf("open %s: %w（WLAN 驱动没起来？）", WifiDevPath, err)
	}
	defer syscall.Close(fd)

	token := "0"
	if on {
		token = "1"
	}
	if _, err := syscall.Write(fd, []byte(token)); err != nil {
		return fmt.Errorf("write %q: %w", token, err)
	}
	logf("WLAN 电源 %s 已下发", map[bool]string{true: "on", false: "off"}[on])
	return nil
}
