# SPP Audio Studio · Resolve Tools

### 从工作台进入

1. 将 Studio 拖入「应用程序」后再打开。请在 DaVinci Resolve Studio 的「偏好设置 → 系统 → 常规」里把「外部脚本」设为「本地」，打开工程和时间线。点击 Studio 导航栏的「达芬奇」或按 ⌘6。首次使用会安装用户级菜单脚本。悬停或点击旁边的「！」可查看简要步骤。
2. 在达芬奇中也可从「工作区 → 脚本 → Resolve Tools」直接进入。新菜单可能需要重启达芬奇才会显示。重复点击会复用当前窗口。
3. 左侧取音和编辑文案，右侧试听候选、切换模板或导入项目。点击其他标签会停止当前试听、解除置顶并保留草稿、筛选和后台任务。窗口大小和位置保持不变。
4. 若显示未连接，检查工程、时间线和本地脚本权限，点「刷新项目」。工程目录无法推断时用文件夹按钮指定根目录。

### 使用条件

- 在「模型与环境」安装 Whisper 转写运行环境或人声分离运行环境即可提供 FFmpeg。自动转写需 Whisper 模型，生成口播需声音克隆模型与运行环境。
- 「选中片段」需要 Resolve Studio 21.0.4 或更高版本。如果旧版缺少这个接口，可尝试「当前单片段」。免费版或没有本地外部脚本权限的安装无法使用外部桥接。
- 未显示菜单时请重启 Resolve，查看 Studio 达芬奇页是否报告脚本冲突。遇到同名自定义脚本请自行确认并改名保留，随后重新进入达芬奇页。

### 部署位置与升级

| 项目 | 位置 |
| --- | --- |
| 内置桥接与菜单源文件 | Studio 的 `Contents/Resources/resolve/` |
| 达芬奇菜单 | `~/Library/Application Support/Blackmagic Design/DaVinci Resolve/Fusion/Scripts/Utility/Resolve Tools.py` |
| 工作台位置 | `~/Library/Application Support/SPP Resolve Audio/studio-path.txt` |

移动 Studio 后从新位置点一次入口。旧版官方脚本会迁移，自定义脚本保留。菜单通过 `spp-audio-studio://resolve` 唤起 Studio。原独立应用不再需要，升级时可等任务结束再退出并移走。沿用原偏好设置以及素材目录，无需迁移模型。

## 当前已经能做什么

剪辑师用时间线里的人声作参考，输入新文案，从多个候选里挑选适合的旁白。生成结果留在项目里。只有勾选导入或手动拖入的片段进入达芬奇，插件不自动替换原声。

| 环节 | 使用方式 |
| --- | --- |
| 启动与取音 | 从达芬奇「工作区 → 脚本 → Resolve Tools」切换到「达芬奇」页。选中片段和当前单片段按源入出点提取原速音频，正向变速时参考音时长可能与时间线不同。I/O 范围仅支持原速片段。 |
| 参考音 | 拖选波形、调整两端、松手自动转写。可校对、还原。人声分离默认关闭，启用后只处理选区。 |
| 声音模板 | 与工作台共用本机模板库。支持试听、套用，以及从参考音或生成结果另存模板。 |
| 生成和挑选 | 每批 1–5 段，后台串行生成 48 kHz、24 bit WAV。按批次分组，可追加一段、波形试听、收藏、筛选和对照 I/O 时长差。 |
| 项目与媒体池 | 硬盘目录为工程素材根下的 `SPP AUDIO/`，索引和参考音在 `_assets/`。媒体夹为 `Master/SPPAUDIO`。勾选导入会回读，拖入时间线后依据新增片段尝试归档。 |
| Agent | 可选的 [spp-audio Skill](../resolve_audio/spp-audio/SKILL.md) 与达芬奇页共用生成队列和素材库。草稿和音轨选择按工程 UID 保留，素材索引按目录共享。 |

[操作与测试说明](../resolve_audio/README.md) · [达芬奇页](../resolve_audio/Audio.swift) · [达芬奇桥接](../resolve_audio/bridge.py) · [参考音处理](../resolve_audio/reference.py)

## 构建和验证

- 从仓库根执行 `zsh scripts/build_local.sh`。macOS 14+，Apple Silicon。安装包沿用本地临时签名，尚未公证发布。
- `bash scripts/test_resolve_widget.sh` 验证单应用打包、首次安装、旧菜单迁移、重复打开、脚本修复和冲突保护。可传入已构建的 Studio 路径。
- `zsh scripts/test_interactions.sh` 检查 Studio 交互。在 resolve_audio 目录运行 `python3 -B test_bridge.py` 和 `python3 -B verify_panel.py` 检查桥接和达芬奇页布局。
