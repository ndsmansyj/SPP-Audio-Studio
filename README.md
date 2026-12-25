<div align="center">

<img src="assets/icon/studio-101interval.png" width="144" height="144" alt="SPP Audio Studio 图标">

# SPP Audio Studio

**面向创作者的本地 AI 音频工作台**

格式转换 · 人声分离 · 声音克隆 · 达芬奇配音（macOS）

**[下载 macOS 1.0.8（131）](https://github.com/ndsmansyj/SPP-Audio-Studio/releases/download/v1.0.8/SPP-Audio-Studio-1.0.8.dmg)**　·　**[下载 Windows 1.0.4](https://github.com/ndsmansyj/SPP-Audio-Studio/releases/tag/v1.0.4)**

[Agent 接入](#agent-接入) · [达芬奇配音指南](docs/resolve-integration.md) · [项目入口](START-HERE.md) · [更新日志](CHANGELOG.md) · [反馈问题](https://github.com/ndsmansyj/SPP-Audio-Studio/issues)

</div>

---

在本机转换音频、分离人声与伴奏，用已获授权的参考音生成旁白。macOS 用户可按 ⌘6 从 DaVinci Resolve Studio 时间线取音，试听多个配音版本，再将选中的结果导入工程。原始文件默认只读，处理结果另存。

## 下载与安装

| 平台 | 版本与安装包 | 系统要求 |
| --- | --- | --- |
| **macOS** | [SPP-Audio-Studio-1.0.8.dmg](https://github.com/ndsmansyj/SPP-Audio-Studio/releases/download/v1.0.8/SPP-Audio-Studio-1.0.8.dmg) | Apple Silicon，macOS 14 或更高版本 |
| **Windows x64** | [SPPAudioStudio-1.0.4-win-x64.zip](https://github.com/ndsmansyj/SPP-Audio-Studio/releases/download/v1.0.4/SPPAudioStudio-1.0.4-win-x64.zip) | Windows 10 / 11 x64；AI 功能使用受支持的 NVIDIA GPU |

[macOS 发行说明](https://github.com/ndsmansyj/SPP-Audio-Studio/releases/tag/v1.0.8) · [DMG 的 SHA-256 校验文件](https://github.com/ndsmansyj/SPP-Audio-Studio/releases/download/v1.0.8/SPP-Audio-Studio-1.0.8.dmg.sha256) · [Windows 发行说明与校验文件](https://github.com/ndsmansyj/SPP-Audio-Studio/releases/tag/v1.0.4)

- **Windows：** 解压 ZIP 到独立文件夹，运行 `SPP Audio Studio.exe`。请勿只提取 EXE 或删除随附的 `app`、`worker`、`python-core` 文件夹。
- **macOS：** 打开 DMG，将 App 拖入“应用程序”文件夹；如果系统提示无法验证开发者，可在“系统设置 → 隐私与安全性”确认打开。
- **旧版本升级：** Windows 使用新版独立文件夹；macOS 从 1.0.7 或更早版本升级时，将同名 App 拖到原位置并选「替换」。首次启动 1.0.8 后，可推出磁盘映像并删除下载的 DMG。存放在用户数据目录的模型、模板和历史记录会保留。Windows 便携模型存储用户请保留旧目录，在「模型与环境」中链接原有模型文件夹；旧目录的 `out/` 输出也请保留。

普通用户无需自行安装系统 Python、Homebrew 或 Xcode。AI 功能首次运行时，进入软件的**「模型与环境」**安装所需的模型和运行环境。

## macOS 1.0.8（131）更新重点

- 在「SPP Audio Studio → 检查更新…」或「模型与环境 → 软件更新」检查新版本。默认每天自动检查，可关闭。确认后从 GitHub Releases 下载，验证更新清单和安装包签名，选择安装并重启后在原位置替换。更新前请保存文案。
- 达芬奇「选中片段」与「当前单片段」支持正向变速素材，按源入出点提取原速人声。播放头位于交叉淡变时会排除没有源素材的转场。I/O 范围仍需原速片段。

### Agent 功能（1.0.7 起）

- 在 Agent 接入面板，可为 Codex 或 Claude Code 启用内置 Skill。
- Agent 可以查询可用功能、模型状态、默认模板和各页输出偏好，按缺失组件获取修复建议。

## Agent 接入

将 macOS 应用拖入「应用程序」，在「模型与环境 → Agent 接入」点击对应的启用按钮，再新建 Agent 会话。可以先说「请用 SPP Audio Studio 检查这台 Mac 能否分离人声，先别下载模型」。

按钮在 `~/.agents/skills/`（Codex）或 `~/.claude/skills/`（Claude Code）创建名为 `spp-audio-studio` 的链接，保留同名已有内容。升级时沿用链接。停用时只移除该符号链接。其他支持本机命令的 Agent 可直接运行以下命令，无需开启服务。

```sh
SPP="/Applications/SPP Audio Studio.app/Contents/Resources/bin/spp"
"$SPP" capabilities
"$SPP" settings
"$SPP" doctor
```

[命令示例与权限说明](agent/spp-audio-studio/SKILL.md) · [可选 HTTP API](LOCAL_API.md) · [仓库 Agent 指南](AGENTS.md)

## macOS 配音与试听

- **达芬奇配音**　按 ⌘6 进入工作台，从时间线选中片段、当前片段或 I/O 范围取音。编辑文案后可一次生成 1–5 个候选，试听后再导入项目。切换标签会保留草稿。
- **录音与试听**　可用麦克风录制参考音，在波形上查看音频，分别试听分离后的人声和伴奏。格式转换与人声分离各自保留文件列表。
- **故障排查**　后台任务或达芬奇连接失败时，界面会提示具体原因。在「模型与环境」的「诊断与日志」中可打开日志文件夹，查看经过脱敏的错误详情。

### 首次使用

- 安装到「应用程序」后打开 Studio。首次使用声音克隆，请录制或选择已获授权的参考音。此版不附带示例录音，升级会保留已有模板。
- 点击「达芬奇」自动安装用户级脚本。把指针移到旁边的「！」查看用法。需要支持本地外部脚本的 DaVinci Resolve Studio，「选中片段」需要 21.0.4 或更高版本。
- 详见[脚本入口、权限与连接排查](docs/resolve-integration.md)。本版使用临时签名，未经 Apple 公证。

## 功能

| 模块 | 功能 |
| --- | --- |
| **格式转换** | 导入支持的音频文件并另存转换结果 |
| **人声分离** | 使用 Mel-Deux 分离人声、伴奏或同时导出 |
| **声音克隆** | 使用 Qwen3-TTS 和参考音生成语音，管理常用人声模板 |
| **Agent 接入（macOS）** | 启用 Skill，查询功能与偏好，按本机设置执行任务 |
| **达芬奇配音（macOS）** | 从时间线提取参考音、校对转写、生成候选并导入工程 |
| **试听与历史** | 在应用内预览结果、管理任务和查看处理历史 |
| **模型管理** | 下载、校验或链接已有模型，检查本机运行环境 |

## Windows v1.0.4 更新重点

- 修复 Whisper 等运行环境在目录切换时遇到 Windows 拒绝访问的问题：短暂占用自动重试，持续失败明确提示本地目录切换受阻。
- 本地切换失败不再换下载源重新安装；保留已校验的新环境，下一次修复会重新验证并优先复用。
- 切换或回滚失败时保留恢复文件，继续保护模型、声音模板与历史记录。
- 新增真实 Windows 目录占用测试，并从完整发布包验证 ASR 安装、受阻后的保留与恢复。
- 保留 1.0.3 的 WinUI 启动、FFmpeg 探测和诊断修复。

**模型与 Runtime 是两类不同数据。** Windows 的“模型存储位置”只控制模型文件，不会迁移 CUDA / PyTorch Runtime。若 C 盘空间不足，请检查 Runtime 和系统盘的实际剩余空间。macOS 使用 MLX 8-bit Qwen 权重，Windows 使用不同的 CUDA 版本模型，两者不能直接互换。

Windows 构建、最终包完整性与界面回归结果见 [Actions](https://github.com/ndsmansyj/SPP-Audio-Studio/actions)。CUDA 推理要求与运行环境说明见 [Windows 文档](windows/README.md)。

## 故障排查

打开「模型与环境」→「刷新检查／重新检查」，使用**「复制诊断报告」**或保存诊断文件，并将结果发至 [GitHub Issues](https://github.com/ndsmansyj/SPP-Audio-Studio/issues)。运行环境标为需要修复时，使用对应卡片中的修复操作。下载失败时，也可以展开模型卡片中的手动下载入口并按照目录结构保存文件。

## 开发与接口

- [Windows 开发、模型与 Runtime 说明](windows/README.md)
- [macOS 本机 API](LOCAL_API.md)
- [完整更新记录](CHANGELOG.md)

从源码构建：

```powershell
.\windows\build.ps1 -Configuration Release -Platform x64
```

```bash
./scripts/build_local.sh
```

## 许可证与第三方素材

本项目代码采用 [MIT License](LICENSE)。内置默认演示人声、图标与第三方模型遵守各自许可，详情见 [人声素材说明](VOICE_ASSET_LICENSE.md)、[品牌素材说明](BRANDING_ASSET_LICENSE.md) 和 [第三方声明](THIRD_PARTY_NOTICES.md)。

**Mel-Deux 模型采用 CC BY-NC 4.0，不适用于商业用途。**
