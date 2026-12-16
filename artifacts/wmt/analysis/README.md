# analysis/ — 复现本报告逆向结论的脚本

这些脚本是本次分析实际用到的工具（放在 `temp/wmt-userspace-b/` 的副本），依赖
`/workspace/default/.tools/python/bin/python3` + `pip install capstone pyelftools`。
路径按工作区 `/workspace/default/v168` 硬编码，换位置需改脚本顶部的 `IMG`/`ROOT`。

| 脚本 | 作用 |
| --- | --- |
| `walk.py` | 用 `debugfs` 递归遍历 `android/system.img` 全树，输出 `tree.json`（553 目录 / 3715 条目） |
| `extract.py` | 按清单从 `system.img` `debugfs dump` 到 `artifacts/wmt/`，并记录 size/sha256（`extracted.json`） |
| `elfinfo.py` | 解析 ELF：架构、NEEDED、动态符号表，输出 `syms_*.txt` |
| `strings.py` | 提取 ASCII 字符串及偏移 |
| `disasm.py` | 用 `.ARM.exidx` 恢复函数边界 + Capstone 反汇编（Thumb-2/ARM），把 `bl` 解析到 PLT 符号、把 `ldr [pc]`/`add rX,pc` 解析到字符串/GOT；输出 `dis_*.txt` |
| `d2.py` | 对指定地址区间反汇编（用于带内联跳转表/literal pool、线性扫描会中断的函数，如 launcher main 0x1144、func_2740） |

用法示例（在 `temp/wmt-userspace-b/` 下）：

```bash
P=/workspace/default/.tools/python/bin/python3
$P walk.py
$P extract.py
$P elfinfo.py ../../v168-ci/artifacts/wmt/bin/wmt_loader
$P disasm.py ../../v168-ci/artifacts/wmt/bin/wmt_loader dis_wmt_loader.txt
$P disasm.py ../../v168-ci/artifacts/wmt/bin/6620_launcher dis_6620_launcher.txt
$P d2.py ../../v168-ci/artifacts/wmt/bin/6620_launcher 1144 1f6c
```

注意：`disasm.py` 的字符串标注是启发式的。MTK 的 libunwind/`__cxa_demangle` 代码会用
「`pc + 大常数 + 负偏移`」的地址算法（如 `ldr r0,[pc]` 取 0x2a58 再加 `add rX,pc` 和 r1），
标注器可能把 libunwind 的寄存器名/内部字符串误标成相邻的 app 字符串（如 wmt_loader 里
`func_21ec` 一带）。报告中引用的关键字符串/常量均已对照原始 `strings` 偏移与指令序列人工核对。

本次未安装 `objdump`/`llvm-objdump`/`gdb`（PATH 中只有 `debugfs`），因此用 Capstone 5.0.7 反汇编；
ELF 解析用 pyelftools 0.32。
