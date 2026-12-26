#!/bin/sh
# V168 USB 角色守护：micro-B 连接器 id-gpios（DT flags=0 高有效）在普通充电线下读到高电平，
# 导致连接器驱动误判为 OTG 主机而把 USB 切到 host 角色；host 模式切断 NCP1854 的 VIN 输入，
# 充电芯片进入电池供电态报 VBUSUV/忽略配置写入，出现“插着充电器越充越少”。
# 此守护保证 USB 控制器角色始终为 device（充电与 RNDIS 兼容）。如需临时用 OTG 主机模式，先停本服务。
while true; do
    for rp in /sys/class/usb_role/*/role; do
        [ -f "$rp" ] || continue
        cur=$(cat "$rp" 2>/dev/null)
        if [ -n "$cur" ] && [ "$cur" != "device" ]; then
            echo device > "$rp" 2>/dev/null || true
        fi
    done
    sleep 3
done
