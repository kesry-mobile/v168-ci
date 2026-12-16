# artifacts/boot — 原机 boot.img 解包产物

来源：工作区 `android/boot.img`（V168 原机 boot 分区备份，16 MiB 分区镜像）。
解包工具：[`tools/bootimg.py`](../../tools/bootimg.py)、反编译：[`tools/dtb2dts.py`](../../tools/dtb2dts.py)。
分析文档：[`docs/2-bootimg-analysis.md`](../../docs/2-bootimg-analysis.md)。

## 文件

| 文件 | 内容 |
| --- | --- |
| `header.json` | Android boot image v0 头解析结果（各段大小/地址、cmdline、page_size 等） |
| `unpack.json` | 解包报告：段偏移、bootopt 解析、内核压缩方式与偏移、追加 dtb、解压尺寸、内核版本字符串 |
| `cmdline.txt` | 内核 cmdline（`bootopt=64S3,32N2,32N2`） |
| `kernel.zImage` | 内核段原始数据（ARM 32 位 zImage，末尾追加 dtb） |
| `dtb/dtb0.dtb` | 从内核末尾提取的 device tree blob（69560 字节，FDT v17） |
| `dtb/dtb0.dts` | dtb 反编译出的 DTS 文本（纯 Python 反编译，风格接近 dtc） |
| `ramdisk.bin` | ramdisk 段原始数据（gzip） |
| `ramdisk-files.txt` | ramdisk 解压后 cpio（newc）中的文件清单 |
| `ramdisk-fstab.mt6735.txt` | 从 ramdisk 抽出的 `fstab.mt6735`（分区挂载表） |

未入库的中间产物：把 `kernel.zImage` 里的 gzip 流解压得到的 arm32 `Image`（约 14 MB）。需要时用
`tools/bootimg.py unpack android/boot.img <outdir> --decompress` 重新生成。

## 复现

```bash
# 本机 python3 不在 PATH 时用 /workspace/default/.tools/python/bin/python3
python3 tools/bootimg.py unpack android/boot.img out/boot --decompress
python3 tools/dtb2dts.py out/boot/dtb/dtb0.dtb -o out/boot/dtb/dtb0.dts
# 校验打包一致性（应与原 boot.img 前 7688192 字节完全相同）
python3 tools/bootimg.py pack out/boot out/boot.repack.img
cmp -n 7688192 out/boot.repack.img android/boot.img

# ramdisk 文件清单与 fstab（cpio newc，先 gunzip 再逐条解析）
python3 - <<'EOF'
import gzip
raw = gzip.decompress(open("out/boot/ramdisk.bin","rb").read()); off = 0
while True:
    h = lambda i: int(raw[off+6+8*i: off+6+8*(i+1)], 16)
    size, namesize = h(6), h(11)
    name = raw[off+110: off+110+namesize-1].decode("utf-8","replace")
    data_off = (off + 110 + namesize + 3) & ~3
    print(name)
    if name == "TRAILER!!!": break
    off = (data_off + size + 3) & ~3
EOF
```
