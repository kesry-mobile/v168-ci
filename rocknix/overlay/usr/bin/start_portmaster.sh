#!/bin/bash

# SPDX-License-Identifier: GPL-2.0-or-later
# Copyright (C) 2022-present JELOS (https://github.com/JustEnoughLinuxOS)

. /etc/profile
. /etc/os-release
set_kill set "PortMaster"

#Make sure PortMaster exists in .config/PortMaster
if [ ! -d "/storage/.config/PortMaster" ]; then
    mkdir -p "/storage/.config/PortMaster"
      cp -r "/usr/config/PortMaster" "/storage/.config/"
fi

cd /storage/.config/PortMaster

#Grab the latest control.txt & mapper.txt, then set correct permissions
cp /usr/config/PortMaster/control.txt control.txt
chmod +x /storage/.config/PortMaster/control.txt
cp /usr/config/PortMaster/mapper.txt mapper.txt
chmod +x /storage/.config/PortMaster/mapper.txt


#Use our gamecontrollerdb.txt
rm -r gamecontrollerdb.txt
ln -sf /usr/config/SDL-GameControllerDB/gamecontrollerdb.txt gamecontrollerdb.txt

#Delete old PortMaster fold first (we can probably remove this later)
if [ ! -f "/storage/roms/ports/PortMaster/pugwash" ]; then
    rm -r /storage/roms/ports/PortMaster
fi

#Make sure roms/ports/PortMaster folder exists
if [ ! -f "/storage/roms/ports/PortMaster/pugwash" ] || [ ! -f "/storage/roms/ports/PortMaster/PortMaster.sh" ]; then
    mkdir -p /storage/roms/ports
    unzip -o /usr/config/PortMaster/release/PortMaster.zip -d /storage/roms/ports/
fi
# V168：zip 解压后立刻赋执行权限（原版在 PortMaster.sh 里才 chmod，结果前面的 pmsplash 调 love.aarch64 报 Permission denied）
chmod -R a+rwX /storage/roms/ports/PortMaster 2>/dev/null
chmod +x /storage/roms/ports/PortMaster/PortMaster.sh /storage/roms/ports/PortMaster/pugwash 2>/dev/null

#We dont use tasksetter, delete it
if [ -f /storage/roms/ports/PortMaster/tasksetter ]; then
  rm -r /storage/roms/ports/PortMaster/tasksetter
fi

#Use PortMasters gptokeyb
rm gptokeyb
cp /storage/roms/ports/PortMaster/gptokeyb gptokeyb

#Copy over required files for ports
cp /storage/.config/PortMaster/control.txt /storage/roms/ports/PortMaster/control.txt
cp /storage/.config/PortMaster/mapper.txt /storage/roms/ports/PortMaster/mapper.txt
cp /storage/.config/PortMaster/gamecontrollerdb.txt /storage/roms/ports/PortMaster/gamecontrollerdb.txt
cp /usr/bin/oga_controls* /storage/roms/ports/PortMaster/

#Hide PortMaster folder in ports
if [ ! -f /storage/roms/ports/gamelist.xml ]; then
echo "<gameList>
	<folder>
		<path>./PortMaster</path>
		<name>PortMaster</name>
		<hidden>true</hidden>
	</folder>
</gameList>" > /storage/roms/ports/gamelist.xml
else
  xmlstarlet ed --inplace -d  "/gameList/folder[name='PortMaster']" /storage/roms/ports/gamelist.xml
  xmlstarlet ed --inplace -d  "/gameList/game[name='PortMaster']" /storage/roms/ports/gamelist.xml
  xmlstarlet ed --inplace --subnode "/gameList" --type elem -n folder -v "" /storage/roms/ports/gamelist.xml
  xmlstarlet ed --inplace --subnode "/gameList/folder[last()]" --type elem -n path -v "./PortMaster" /storage/roms/ports/gamelist.xml
  xmlstarlet ed --inplace --subnode "/gameList/folder[last()]" --type elem -n name -v "PortMaster" /storage/roms/ports/gamelist.xml
  xmlstarlet ed --inplace --subnode "/gameList/folder[last()]" --type elem -n hidden -v "true" /storage/roms/ports/gamelist.xml
fi

# V168：提前解压 pylibs，把默认写死的 DejaVuSans（无中文字形，按钮显示方框）换成自带的 NotoSansSC；默认语言中文
python3 - <<'PYPM' 2>/dev/null || true
import hashlib, json, os, shutil, tarfile, zipfile
pm = "/storage/roms/ports/PortMaster"
pylibs = os.path.join(pm, "pylibs")
zpath = os.path.join(pm, "pylibs.zip")
if os.path.isfile(zpath):
    if os.path.isdir(pylibs):
        shutil.rmtree(pylibs)
    with zipfile.ZipFile(zpath) as zf:
        zf.extractall(pm)
    h = hashlib.md5(open(zpath, "rb").read()).hexdigest()
    open(os.path.join(pm, "pylibs.zip.md5"), "w").write(h)
    os.unlink(zpath)
res = os.path.join(pylibs, "resources")
ntar = os.path.join(res, "NotoSans.tar.xz")
if os.path.isfile(ntar) and not os.path.isfile(os.path.join(res, "NotoSansTC-Regular.ttf")):
    with tarfile.open(ntar, "r:xz") as tf:
        tf.extractall(res)
djv = os.path.join(res, "DejaVuSans.ttf")
nsc = os.path.join(res, "NotoSansSC-Regular.ttf")
if os.path.isfile(nsc) and os.path.isfile(djv) and os.path.getsize(djv) < 1000000:
    orig = os.path.join(res, "DejaVuSans.orig.ttf")
    if not os.path.isfile(orig):
        shutil.copy2(djv, orig)
    shutil.copy2(nsc, djv)
cfgp = os.path.join(pm, "config", "config.json")
os.makedirs(os.path.dirname(cfgp), exist_ok=True)
try:
    d = json.load(open(cfgp, encoding="utf-8"))
except Exception:
    d = {}
if not d.get("language"):
    d["language"] = "zh_CN"
    json.dump(d, open(cfgp, "w", encoding="utf-8"), indent=4)
# 右上角“设备”默认因分辨率兜底显示成 x55（Powkiddy X55），固定为 v168
hwf = os.path.join(pylibs, "harbourmaster", "hardware.py")
if os.path.isfile(hwf):
    h = open(hwf, encoding="utf-8").read()
    a1 = "    info = new_device_info()\n"
    if "    info = new_device_info()\n    info['device'] = 'v168'\n" not in h and a1 in h:
        h = h.replace(a1, "    info = new_device_info()\n    info['device'] = 'v168'\n")
    a2 = "    pattern_to_device = (\n"
    if "('v168*'" not in h and a2 in h:
        h = h.replace(a2, a2 + "        ('v168*',         'v168'),\n")
    a3 = '    "x55":          {"resolution": (1280, 720), "analogsticks": 2, "cpu": "rk3566", "capabilities": ["power"], "ram": 2048},'
    if '"v168":' not in h and a3 in h:
        h = h.replace(a3, a3 + '\n    "v168":         {"resolution": (1280, 720), "analogsticks": 2, "cpu": "unknown", "capabilities": ["opengl", "power", "armhf", "aarch64"], "ram": 2048},')
    open(hwf, "w", encoding="utf-8").write(h)
PYPM

# V168：系统内置的 Mono 运行库自动铺到 PortMaster libs/（原子拷贝，libs 里已有就不重复拷）
SYS_MONO=/usr/share/portmaster-runtimes/mono-6.12.0.122-aarch64.squashfs
DST_LIBS=/storage/roms/ports/PortMaster/libs
if [ -f "$SYS_MONO" ]; then
  mkdir -p "$DST_LIBS"
  if [ ! -f "$DST_LIBS/mono-6.12.0.122-aarch64.squashfs" ]; then
    cp "$SYS_MONO" "$DST_LIBS/.mono.tmp" && mv "$DST_LIBS/.mono.tmp" "$DST_LIBS/mono-6.12.0.122-aarch64.squashfs" && chmod 755 "$DST_LIBS/mono-6.12.0.122-aarch64.squashfs"
  fi
fi

#Start PortMaster（V168：加 --no-check，跳过启动时的版本更新检查和 PortMaster-Info 元数据/图片联网下载，开箱直接进界面）
cd /storage/roms/ports/PortMaster
chmod -R a+rwX runtimes libs utils 2>/dev/null
export PORTMASTER_CMDS="--no-check"
./PortMaster.sh 2>/dev/null
