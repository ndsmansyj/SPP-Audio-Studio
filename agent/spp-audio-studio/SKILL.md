---
name: spp-audio-studio
description: 用 macOS SPP Audio Studio 1.0.7+ 进行本地音频处理、格式转换、人声或伴奏分离、声音克隆、旁白生成、模板管理、模型安装与诊断，以及 DaVinci Resolve 时间线配音。Use for SPP Audio Studio, local audio separation, voice cloning and Resolve voiceover.
---

在终端使用应用自带的 CLI。无需启动 GUI 或 HTTP 服务。每个新 shell 先设置变量，应用移动后按实际位置修改。

```sh
SPP="/Applications/SPP Audio Studio.app/Contents/Resources/bin/spp"
"$SPP" capabilities
"$SPP" settings
```

- 先看目标命令的 ready、missing、parameters，再按需运行 `"$SPP" doctor`。ready 只表示本机依赖检查通过，输入、磁盘空间和模板仍需核对。不要因其他模块未安装而阻止可用任务。检查缺项后再按用户意图下载，诊断不会自动安装。不要把路径、模板、参考音或文案发到外部。
- `"$SPP" separate "/绝对路径/素材.mov" --keep vocals --format WAV` 提取人声。伴奏用 instrumental，两者用 both。未指定时沿用「人声分离」页选项。Mel-Deux 限非商业用途。convert 仅接受 .ncm。原素材只读，保留已有输出。
- `"$SPP" voice-list` 查看模板。只使用已授权的声音。用实际模板 ID 执行 `"$SPP" voice-clone "模板ID" --text "文案"`。临时参考用 `"$SPP" clone --ref-audio "/绝对路径/参考.wav" --ref-text "参考原话" --text "文案"`。省略原话需要 Whisper 与 FFmpeg。
- 输出沿用对应页面的设置，指定 --output-dir 可覆盖。只在明确要求时更改设置、保存或删除模板。重任务串行，检查退出码和最后一行 JSON，核对输出文件。超时先检查已有结果。
- 达芬奇任务先运行 `"$SPP" resolve status`，核对工程 UID、时间线和目录。需要 Resolve Studio 打开目标工程并启用本地外部脚本。其余操作加 --project UID。用 resolve --help 查看参数，仅在要求时导入媒体池，不改时间线。详细操作见应用 Contents/Resources/agent/resolve.md，将其中 python3 scripts/spp.py 替换为 "$SPP" resolve。
