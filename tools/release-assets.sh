#!/usr/bin/env bash
# V168 发版资产整理：把三条线（Debian 13 + 7.0.10、Debian 13 + 7.3.9、ROCKNIX + 7.0.10）
# 的 CI 产物改成统一的 Release 文件名，生成 rootfs 的 .simg / .img；finalize 时按 GitHub
# Release 单文件 2 GiB 上限分卷，汇总 SHA256SUMS 与发布说明。
#
# 只在 CI（.github/workflows/release.yml）里调用；本地可以用假产物试跑 prepare/finalize/notes。
#
# 用法：
#   tools/release-assets.sh prepare --line <debian-7.0.10|debian-7.3.9|rocknix-7.0.10> \
#       --build-dir <解压后的 build artifact> [--rootfs-dir <解压后的 rootfs artifact>] \
#       --out <输出目录> [--source-run <run id>]
#   tools/release-assets.sh finalize --dir <输出目录> --version <YYYYMMDD-N>
#   tools/release-assets.sh notes --dir <输出目录> --version <YYYYMMDD-N> --out <release-notes.md>
#
# 依赖：bash、coreutils（stat/split/sha256sum）、gzip、simg2img（仅 ROCKNIX：simg → raw img；
#       Ubuntu/Debian 包名 android-sdk-libsparse-utils）。
#
# 命名约定（2026-12-28 与用户确认）：
#   boot-<系统>-<内核版本号>.img       系统启动镜像（Debian 13 的 boot-linux / ROCKNIX 的 boot）
#   rootfs-<系统>-<内核版本号>.simg    Android sparse，fastboot flash linux 线刷
#   rootfs-<系统>-<内核版本号>.img     raw ext4，dd 写入 linux 分区
#   rescue-boot-*.img                  不套上面的命名，单独保留（initramfs 诊断 / 串口 shell）
#   当前系统名：debian13、rocknix；当前内核版本：7.0.10、7.3.9（ROCKNIX 是 7.0.10）。
#
# GitHub Release 单附件上限 2 GiB（2,147,483,648 B）。超过 2,000,000,000 B 的资产按 1900 MiB
# 分卷为 <原名>.part01、<原名>.part02…；下载后用 `cat <原名>.part* > <原名>` 合并。

set -euo pipefail

MAX_ASSET_BYTES="${RELEASE_MAX_BYTES:-2000000000}"
SPLIT_BYTES="${RELEASE_SPLIT_BYTES:-1900M}"

die() { echo "::error::$*" >&2; exit 1; }
log() { echo "[release-assets] $*" >&2; }

usage() {
  sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'
}

find_one() {
  local dir="$1" name="$2" path
  [ -d "$dir" ] || die "目录不存在：$dir"
  path=$(find "$dir" -type f -name "$name" -print -quit)
  [ -n "$path" ] || die "在 $dir 里找不到 $name"
  printf '%s\n' "$path"
}

get_kv() {
  local file="$1" key="$2" val
  [ -f "$file" ] || die "找不到 $file"
  val=$(awk -v k="$key" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$file")
  [ -n "$val" ] || die "$file 里没有 $key="
  printf '%s\n' "$val"
}

split_if_large() {
  local f="$1" size
  [ -f "$f" ] || return 0
  size=$(stat -c%s "$f")
  if [ "$size" -le "$MAX_ASSET_BYTES" ]; then
    log "保留 $(basename "$f")（$size B）"
    return 0
  fi
  log "$(basename "$f")（$size B）超过 GitHub Release 单文件上限，按 $SPLIT_BYTES 分卷"
  rm -f "$f".part*
  split -b "$SPLIT_BYTES" -d -a 2 --numeric-suffixes=1 "$f" "$f.part"
  local parts=("$f".part*)
  [ "${#parts[@]}" -ge 2 ] || die "分卷失败：$(basename "$f")"
  local total=0 p
  for p in "${parts[@]}"; do total=$(( total + $(stat -c%s "$p") )); done
  [ "$total" -eq "$size" ] || die "分卷大小不一致：$(basename "$f") 原 $size B，分卷合计 $total B"
  rm -f "$f"
  log "  -> $(basename "${parts[0]}") … 共 ${#parts[@]} 卷"
}

cmd_prepare() {
  local line="" build_dir="" rootfs_dir="" out="" source_run=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --line) line="$2"; shift 2 ;;
      --build-dir) build_dir="$2"; shift 2 ;;
      --rootfs-dir) rootfs_dir="$2"; shift 2 ;;
      --out) out="$2"; shift 2 ;;
      --source-run) source_run="$2"; shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) die "prepare 未知参数：$1" ;;
    esac
  done
  [ -n "$line" ] && [ -n "$build_dir" ] && [ -n "$out" ] || die "prepare 需要 --line --build-dir --out"
  mkdir -p "$out"

  local system="" kver="" boot_src="" rescue_src="" boot_name="" rescue_name=""
  local simg_src="" gz_src="" simg_name="" img_name=""
  local expected_branch="" expected_kver=""
  case "$line" in
    debian-7.0.10)
      system=debian13; kver=7.0.10
      boot_src=boot-linux-v168.img; rescue_src=rescue-boot-v168.img
      simg_src=v168-debian13-rootfs.simg; gz_src=v168-debian13-rootfs.img.gz
      expected_branch=v168-7.0.10; expected_kver=7.0.10+
      ;;
    debian-7.3.9)
      system=debian13; kver=7.3.9
      boot_src=boot-linux-v168-7.3.9.img; rescue_src=rescue-boot-v168-7.3.9.img
      simg_src=v168-debian13-rootfs.simg; gz_src=v168-debian13-rootfs.img.gz
      expected_branch=v168-7.3.9; expected_kver=7.3.9+
      ;;
    rocknix-7.0.10)
      system=rocknix; kver=7.0.10
      boot_src=boot-rocknix-v168.img; rescue_src=""
      simg_src=v168-rocknix-rootfs.simg
      expected_branch=v168-rocknix-7.0.10; expected_kver=7.0.10+
      ;;
    *) die "未知 --line：$line（支持 debian-7.0.10 / debian-7.3.9 / rocknix-7.0.10）" ;;
  esac

  boot_name="boot-${system}-${kver}.img"
  simg_name="rootfs-${system}-${kver}.simg"
  img_name="rootfs-${system}-${kver}.img"
  [ -n "$rescue_src" ] && rescue_name="$rescue_src"

  local branch="" commit="" build_info="" rootfs_info="" modules="" extra=""
  if [ "$system" = "debian13" ]; then
    [ -n "$rootfs_dir" ] || die "$line 需要 --rootfs-dir"
    build_info=$(find_one "$build_dir" build-info.txt)
    branch=$(get_kv "$build_info" kernel_branch)
    commit=$(get_kv "$build_info" kernel_commit)
    [ "$branch" = "$expected_branch" ] || die "$line 的 build-info 内核分支是 $branch，期望 $expected_branch"

    cp "$(find_one "$build_dir" "$boot_src")" "$out/$boot_name"
    cp "$(find_one "$build_dir" "$rescue_src")" "$out/$rescue_name"

    rootfs_info=$(find_one "$rootfs_dir" rootfs-info.txt)
    modules=$(get_kv "$rootfs_info" modules)
    local mod_kver
    mod_kver=$(get_kv "$rootfs_info" kernel_version_for_modules)
    [ "$mod_kver" = "$expected_kver" ] || die "$line 的 rootfs 模块内核是 $mod_kver，期望 $expected_kver（产物混用了？）"

    cp "$(find_one "$rootfs_dir" "$simg_src")" "$out/$simg_name"
    gzip -dc "$(find_one "$rootfs_dir" "$gz_src")" > "$out/$img_name"
    [ -s "$out/$img_name" ] || die "gunzip 后 $img_name 为空"
    local img_mb actual_mb
    img_mb=$(get_kv "$rootfs_info" image_size_mb)
    actual_mb=$(( $(stat -c%s "$out/$img_name") / 1024 / 1024 ))
    [ "$actual_mb" -eq "$img_mb" ] || die "解压后 $img_name 是 ${actual_mb} MiB，rootfs-info 写的是 ${img_mb} MiB"
  else
    build_info=$(find_one "$build_dir" rocknix-info.txt)
    branch=$(get_kv "$build_info" kernel_branch)
    commit=$(get_kv "$build_info" kernel_commit)
    [ "$branch" = "$expected_branch" ] || die "$line 的 rocknix-info 内核分支是 $branch，期望 $expected_branch"
    local krel
    krel=$(get_kv "$build_info" kernel_release)
    [ "$krel" = "$expected_kver" ] || die "$line 的内核 release 是 $krel，期望 $expected_kver"

    cp "$(find_one "$build_dir" "$boot_src")" "$out/$boot_name"
    cp "$(find_one "$build_dir" "$simg_src")" "$out/$simg_name"
    command -v simg2img >/dev/null 2>&1 || die "需要 simg2img（apt install android-sdk-libsparse-utils）"
    rm -f "$out/$img_name"
    simg2img "$out/$simg_name" "$out/$img_name"
    [ -s "$out/$img_name" ] || die "simg2img 后 $img_name 为空"

    rootfs_info=$(find_one "$build_dir" rocknix-rootfs-info.txt)
    modules=$(get_kv "$rootfs_info" modules)
    # rocknix-rootfs-info.txt 里这一行是 `SYSTEM size=<字节> sha256=<hex>`（空格，不是 key=value）
    extra=$(awk '$1 == "SYSTEM" && $2 ~ /^size=/ { sub(/^size=/, "", $2); print $2; exit }' "$rootfs_info")
    [ -n "$extra" ] || die "$rootfs_info 里没有 SYSTEM size="
    extra="system_size=$extra"
  fi

  local logical=("$boot_name" "$simg_name" "$img_name")
  [ -n "$rescue_name" ] && logical+=("$rescue_name")
  local a
  for a in "${logical[@]}"; do
    [ -s "$out/$a" ] || die "缺少产物：$out/$a"
  done

  {
    echo "line=$line"
    echo "system=$system"
    echo "kernel_version=$kver"
    echo "kernel_branch=$branch"
    echo "kernel_commit=$commit"
    [ -n "$source_run" ] && echo "source_run=$source_run"
    [ -n "$source_run" ] && [ -n "${GITHUB_REPOSITORY:-}" ] && echo "source_run_url=https://github.com/${GITHUB_REPOSITORY}/actions/runs/${source_run}"
    echo "modules=$modules"
    [ -n "$extra" ] && echo "$extra"
    echo "assets=${logical[*]}"
  } > "$out/info-${line}.txt"
  log "$line 整理完成：${logical[*]}"
}

cmd_finalize() {
  local dir="" version=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --dir) dir="$2"; shift 2 ;;
      --version) version="$2"; shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) die "finalize 未知参数：$1" ;;
    esac
  done
  [ -n "$dir" ] && [ -n "$version" ] || die "finalize 需要 --dir --version"
  [ -d "$dir" ] || die "目录不存在：$dir"

  local info="$dir/release-info.txt"
  {
    echo "# V168 release $version"
    echo "version=$version"
    echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "date_cst=$(TZ=Asia/Shanghai date +%Y-%m-%dT%H:%M:%S%z)"
    echo
    local f
    for f in "$dir"/info-*.txt; do
      [ -f "$f" ] || continue
      cat "$f"
      echo
    done
  } > "$info"
  rm -f "$dir"/info-*.txt

  # 超过 GitHub Release 单文件上限的资产在这里分卷（prepare 阶段不做，先删掉下载目录省磁盘）
  local f
  for f in "$dir"/*; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in
      SHA256SUMS|release-info.txt|release-notes.md|*.part[0-9][0-9]) continue ;;
    esac
    split_if_large "$f"
  done

  local parts
  parts=$(cd "$dir" && ls -1 *.part[0-9][0-9] 2>/dev/null || true)
  if [ -n "$parts" ]; then
    {
      echo "# 分卷（超过 GitHub Release 单文件 2 GiB 上限）"
      echo "# 合并：cat <逻辑文件名>.part* > <逻辑文件名>"
      local p
      for p in $parts; do
        echo "part=$p"
      done
    } >> "$info"
  fi

  ( cd "$dir" && rm -f SHA256SUMS && \
    find . -maxdepth 1 -type f ! -name SHA256SUMS ! -name release-notes.md -printf '%f\n' | sort | \
    xargs -r sha256sum > SHA256SUMS )
  log "finalize 完成：$(basename "$info")、SHA256SUMS（$(wc -l < "$dir/SHA256SUMS") 个文件）"
}

cmd_notes() {
  local dir="" version="" out=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --dir) dir="$2"; shift 2 ;;
      --version) version="$2"; shift 2 ;;
      --out) out="$2"; shift 2 ;;
      -h|--help) usage; exit 0 ;;
      *) die "notes 未知参数：$1" ;;
    esac
  done
  [ -n "$dir" ] && [ -n "$version" ] && [ -n "$out" ] || die "notes 需要 --dir --version --out"
  [ -f "$dir/release-info.txt" ] || die "找不到 $dir/release-info.txt（先跑 finalize）"

  local split_bases=""
  split_bases=$(cd "$dir" && ls -1 *.part[0-9][0-9] 2>/dev/null | sed 's/\.part[0-9][0-9]$//' | sort -u || true)

  {
    cat <<EOF
# V168 发版 ${version}

版本号规则：\`YYYYMMDD-N\`（北京时间当天第 N 次发版），例如 \`20261228-1\`。
本版聚合三条线的最近一次成功构建：Debian 13 + 7.0.10、Debian 13 + 7.3.9、ROCKNIX + 7.0.10。
**EDK2 暂不入发版**（UEFI 镜像仍由 \`edk2.yml\` 的 \`v168-uefi-release\` 产物单独提供）。

## 镜像一览

| 系统 | 内核 | boot 镜像 | rootfs（fastboot 线刷） | rootfs（raw / dd） |
| --- | --- | --- | --- | --- |
| Debian 13 | 7.0.10 | \`boot-debian13-7.0.10.img\` | \`rootfs-debian13-7.0.10.simg\` | \`rootfs-debian13-7.0.10.img\` |
| Debian 13 | 7.3.9 | \`boot-debian13-7.3.9.img\` | \`rootfs-debian13-7.3.9.simg\` | \`rootfs-debian13-7.3.9.img\` |
| ROCKNIX | 7.0.10 | \`boot-rocknix-7.0.10.img\` | \`rootfs-rocknix-7.0.10.simg\` | \`rootfs-rocknix-7.0.10.img\` |

rescue boot 不套上面的命名，单独保留：

- \`rescue-boot-v168.img\`（内核 7.0.10）
- \`rescue-boot-v168-7.3.9.img\`（内核 7.3.9）

它们带 initramfs，只进诊断 / USB 串口 shell，不挂任何分区、不 switch_root。

EOF
    if [ -n "$split_bases" ]; then
      cat <<'EOF'
## 分卷资产（超过 GitHub Release 单文件 2 GiB 上限）

单个文件超过 GitHub Release 的 2 GiB 上限（ROCKNIX 的 rootfs 约 2.25 GB / 2.57 GB，后者 2.39 GiB）
已按 1900 MiB 分卷。下载全部分卷后合并，再校验：

```bash
EOF
      local base
      for base in $split_bases; do
        echo "cat ${base}.part* > ${base}"
      done
      cat <<'EOF'
sha256sum -c SHA256SUMS
```

`SHA256SUMS` 里列的是分卷文件的哈希；合并后的逻辑文件哈希可用 `sha256sum <文件>` 自查。

EOF
    fi
    cat <<'EOF'
## 刷机

### Debian 13（7.0.10 或 7.3.9 选一条）

```bash
# 先把 rootfs 刷进 linux 分区（sparse 镜像，原厂 LK 只认这种；会覆盖原 linux 分区内容）
fastboot flash linux rootfs-debian13-7.3.9.simg
# 再刷 boot 分区（或 fastboot boot 只内存启动一次）
fastboot flash boot boot-debian13-7.3.9.img

# 不用 fastboot 时，把 raw ext4 写到 linux 分区（设备上执行）
dd if=rootfs-debian13-7.3.9.img of=/dev/block/by-name/linux bs=4M
```

### ROCKNIX（7.0.10）

```bash
# 注意：会覆盖 linux 分区上的 Debian
fastboot flash linux rootfs-rocknix-7.0.10.simg
fastboot flash boot boot-rocknix-7.0.10.img
```

### rescue（诊断 / 串口 shell）

```bash
fastboot boot rescue-boot-v168.img
```

## 校验

```bash
sha256sum -c SHA256SUMS
```

`SHA256SUMS` 覆盖本 Release 的全部附件（含分卷）；`release-info.txt` 记录每条线的来源 run、
内核提交、模块数量与逻辑文件名。

## 构建来源

```
EOF
    cat "$dir/release-info.txt"
    cat <<'EOF'
```
EOF
  } > "$out"
  log "发布说明：$out"
}

cmd_usage() { usage; }

sub="${1:-}"
[ -n "$sub" ] || { usage; exit 2; }
shift
case "$sub" in
  prepare) cmd_prepare "$@" ;;
  finalize) cmd_finalize "$@" ;;
  notes) cmd_notes "$@" ;;
  -h|--help|help) cmd_usage ;;
  *) die "未知子命令：$sub（prepare / finalize / notes）" ;;
esac
