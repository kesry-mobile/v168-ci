import subprocess, hashlib, os, json, sys
IMG="/workspace/default/v168/android/system.img"
OUT="/workspace/default/v168/v168-ci/artifacts/wmt"
# (image path, dest relative, note)
files = [
 ("/etc/firmware/WMT_SOC.cfg","firmware/WMT_SOC.cfg","WMT 配置：内核 wmt_conf_read_file 读 /system/etc/firmware/WMT_SOC.cfg（SOC 流程）；launcher 的 WMT.cfg 不是它"),
 ("/etc/firmware/WIFI_RAM_CODE_6735","firmware/WIFI_RAM_CODE_6735","WLAN gen2 固件：内核 gl_kal 打开 /etc/firmware/WIFI_RAM_CODE_6735"),
 ("/etc/firmware/mt6627/mt6627_fm_v1_coeff.bin","firmware/mt6627/mt6627_fm_v1_coeff.bin","FM 系数"),
 ("/etc/firmware/mt6627/mt6627_fm_v1_patch.bin","firmware/mt6627/mt6627_fm_v1_patch.bin","FM patch"),
 ("/etc/firmware/mt6627/mt6627_fm_v2_coeff.bin","firmware/mt6627/mt6627_fm_v2_coeff.bin","FM 系数（2 字节占位）"),
 ("/etc/firmware/mt6627/mt6627_fm_v2_patch.bin","firmware/mt6627/mt6627_fm_v2_patch.bin","FM patch（空占位）"),
 ("/etc/firmware/mt6627/mt6627_fm_v3_coeff.bin","firmware/mt6627/mt6627_fm_v3_coeff.bin","FM 系数（空占位）"),
 ("/etc/firmware/mt6627/mt6627_fm_v3_patch.bin","firmware/mt6627/mt6627_fm_v3_patch.bin","FM patch（空占位）"),
 ("/etc/firmware/mt6627/mt6627_fm_v4_coeff.bin","firmware/mt6627/mt6627_fm_v4_coeff.bin","FM 系数（空占位）"),
 ("/etc/firmware/mt6627/mt6627_fm_v4_patch.bin","firmware/mt6627/mt6627_fm_v4_patch.bin","FM patch（空占位）"),
 ("/etc/firmware/mt6627/mt6627_fm_v5_coeff.bin","firmware/mt6627/mt6627_fm_v5_coeff.bin","FM 系数（空占位）"),
 ("/etc/firmware/mt6627/mt6627_fm_v5_patch.bin","firmware/mt6627/mt6627_fm_v5_patch.bin","FM patch（空占位）"),
 ("/etc/fmr/mt6627_fm_cust.cfg","etc/mt6627_fm_cust.cfg","FM 客户配置"),
 ("/etc/wifi/wpa_supplicant.conf","etc/wifi/wpa_supplicant.conf","wpa_supplicant 主配置"),
 ("/etc/wifi/wpa_supplicant_overlay.conf","etc/wifi/wpa_supplicant_overlay.conf","wpa_supplicant overlay"),
 ("/etc/wifi/p2p_supplicant_overlay.conf","etc/wifi/p2p_supplicant_overlay.conf","P2P overlay"),
 ("/etc/bluetooth/auto_pair_devlist.conf","etc/bluetooth/auto_pair_devlist.conf","BT 自动配对设备列表"),
 ("/etc/bluetooth/bt_did.conf","etc/bluetooth/bt_did.conf","BT DID"),
 ("/etc/bluetooth/bt_stack.conf","etc/bluetooth/bt_stack.conf","BT 协议栈配置"),
 ("/etc/bluetooth/bt_stack.conf.debug","etc/bluetooth/bt_stack.conf.debug","BT 协议栈配置（debug）"),
 ("/etc/bluetooth/bt_stack.conf.sqc","etc/bluetooth/bt_stack.conf.sqc","BT 协议栈配置（sqc）"),
 ("/etc/agps_profiles_conf2.xml","etc/agps_profiles_conf2.xml","AGPS 配置"),
 ("/etc/firmware/ROMv2_lm_patch_1_0_hdr.bin","firmware/ROMv2_lm_patch_1_0_hdr.bin","WMT 固件 patch（consys/BT/GPS/FM；launcher 按 ROMv2_lm_patch* 匹配，内核经 STP 下发）"),
 ("/etc/firmware/ROMv2_lm_patch_1_1_hdr.bin","firmware/ROMv2_lm_patch_1_1_hdr.bin","WMT 固件 patch（同上；patchInfo=0x21 → 序号 1，1_0 为序号 2）"),
 ("/lib/libbluetooth_mtk.so","lib/libbluetooth_mtk.so","MTK BT vendor 库：打开 /dev/stpbt，经 STP BT 通道收发 HCI"),
 ("/lib/libbluetooth_mtk_pure.so","lib/libbluetooth_mtk_pure.so","MTK BT vendor 库（pure 版）：同样打开 /dev/stpbt"),
 ("/lib/libbluetooth_hw_test.so","lib/libbluetooth_hw_test.so","BT 硬件测试库（autobt 依赖）"),
 ("/lib/libbluetooth_relayer.so","lib/libbluetooth_relayer.so","BT relayer：VCOM/ttyMT 透传"),
 ("/lib/libhardware_legacy.so","lib/libhardware_legacy.so","legacy WiFi HAL：wifi_change_driver_state 写 /dev/wmtWifi（1/0）"),
 ("/lib/hw/bluetooth.default.so","lib/bluetooth.default.so","AOSP BT 协议栈 HAL（加载 libbt-vendor.so）"),
 ("/bin/wmt_loader","bin/wmt_loader","WMT loader（开机加载固件）"),
 ("/bin/6620_launcher","bin/6620_launcher","conn_launcher：WMT 固件下发/STP 启动"),
 ("/bin/6620_wmt_concurrency","bin/6620_wmt_concurrency","WMT 并发测试/控制工具"),
 ("/bin/6620_wmt_lpbk","bin/6620_wmt_lpbk","WMT 回环测试工具"),
 ("/bin/stp_dump3","bin/stp_dump3","STP 调试/抓取工具"),
 ("/bin/mtk_agpsd","bin/mtk_agpsd","AGPS 守护进程"),
 ("/bin/wifi2agps","bin/wifi2agps","WiFi→AGPS 桥接"),
 ("/bin/wpa_supplicant","bin/wpa_supplicant","WiFi supplicant"),
 ("/bin/wpa_cli","bin/wpa_cli","wpa_supplicant 控制客户端"),
 ("/bin/autobt","bin/autobt","BT 自动测试/初始化工具"),
 ("/bin/hostapd","bin/hostapd","WiFi 热点守护进程"),
 ("/bin/hostapd_cli","bin/hostapd_cli","hostapd 控制客户端"),
 ("/xbin/mnld","bin/mnld","MTK GPS MNL 守护进程"),
 ("/lib/hw/gps.mt6737t.so","lib/gps.mt6737t.so","GPS HAL"),
 ("/lib/libbt-vendor.so","lib/libbt-vendor.so","BT vendor 库（bluetoothd 加载）"),
 ("/lib/libwpa_client.so","lib/libwpa_client.so","wpa 控制客户端库"),
 ("/lib/libwifi-service.so","lib/libwifi-service.so","framework wifi-service 本地库"),
 ("/lib/libwifitest.so","lib/libwifitest.so","WiFi 测试库"),
 ("/lib/libfmcust.so","lib/libfmcust.so","FM 客户参数库"),
 ("/lib/libviagpsrpc.so","lib/libviagpsrpc.so","ViaGPS RPC（GPS 相关）"),
 ("/lib/libem_bt_jni.so","lib/libem_bt_jni.so","工程模式 BT JNI"),
 ("/lib/libem_wifi_jni.so","lib/libem_wifi_jni.so","工程模式 WiFi JNI"),
]
rows=[]
for src,dst,note in files:
    dest=os.path.join(OUT,dst)
    os.makedirs(os.path.dirname(dest),exist_ok=True)
    r=subprocess.run(["debugfs","-R",f"dump {src} {dest}",IMG],capture_output=True,text=True)
    if r.returncode!=0 or not os.path.exists(dest):
        print("FAIL",src,r.stderr.strip()); continue
    data=open(dest,'rb').read()
    rows.append(dict(src=src,dst=dst,size=len(data),sha256=hashlib.sha256(data).hexdigest(),note=note))
json.dump(rows,open('/workspace/default/v168/temp/wmt-userspace-b/extracted.json','w'),ensure_ascii=False,indent=1)
print(len(rows),"files",sum(r['size'] for r in rows),"bytes")
