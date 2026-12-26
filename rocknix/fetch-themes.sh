#!/usr/bin/env bash
# 下载社区主题（每条固定一个提交 + 压缩包的 sha256），解压成 <主题目录>/<名字>/，供 build-rootfs.sh 装进镜像。
#
# 主题来源是 Batocera 官方主题列表（https://batocera.org/themes.php，ROCKNIX 的 EmulationStation 与 Batocera 同源，
# 它的 wiki 也说明可以用 Batocera 的主题）。挑哪些见 themes.list 里的注释。
#
# 用法：fetch-themes.sh <themes.list> <下载缓存目录> <输出主题目录> [--record-sha256]
#   --record-sha256  只下载并打印「sha256  名字」，用来给 themes.list 填哈希；不带这个参数时哈希不一致就失败
# themes.list 每行：名字<TAB>owner/repo<TAB>提交<TAB>sha256（# 开头是注释）
set -euo pipefail

LIST=$1
CACHE=$2
DEST=$3
MODE=${4:-}

die() { echo "[themes] 错误：$*" >&2; exit 1; }
mkdir -p "$CACHE" "$DEST"

while IFS=$'\t' read -r name repo commit sha; do
  [ -n "${name:-}" ] || continue
  case "$name" in \#*) continue ;; esac
  [ -n "${repo:-}" ] && [ -n "${commit:-}" ] || die "themes.list 里 $name 这一行不完整"
  zip="$CACHE/$name.zip"
  if [ ! -s "$zip" ]; then
    echo "[themes] 下载 $name（$repo@$commit）"
    curl -fL --retry 8 --retry-delay 5 --retry-all-errors --connect-timeout 20 --speed-limit 10240 --speed-time 60 --max-time 1200 -o "$zip" "https://github.com/${repo}/archive/${commit}.zip"
  fi
  got=$(sha256sum "$zip" | cut -d' ' -f1)
  if [ "$MODE" = "--record-sha256" ]; then
    echo "$got  $name"
    continue
  fi
  [ -n "${sha:-}" ] && [ "$sha" != "TBD" ] || die "themes.list 里 $name 还没有填 sha256"
  [ "$got" = "$sha" ] || die "$name 的压缩包 sha256 不对：期望 $sha，实际 $got"
  tmp=$(mktemp -d "$DEST/.$name.XXXXXX")
  python3 -m zipfile -e "$zip" "$tmp"
  inner=$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -1)
  [ -n "$inner" ] && [ -f "$inner/theme.xml" ] || { rm -rf "$tmp"; die "$name 解压后根目录没有 theme.xml"; }
  rm -rf "$DEST/$name"
  mv "$inner" "$DEST/$name"
  rm -rf "$tmp"
  find "$DEST/$name" -name '.DS_Store' -delete
  echo "[themes] $name：$(find "$DEST/$name" -type f | wc -l) 个文件，$(du -sh "$DEST/$name" | cut -f1)"
done < "$LIST"
