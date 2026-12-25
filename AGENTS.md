# SPP Audio Studio

处理 macOS 音频任务时先读 [内置 Skill](agent/spp-audio-studio/SKILL.md)。安装 1.0.7 或更高版本后运行以下只读检查。

```sh
SPP="/Applications/SPP Audio Studio.app/Contents/Resources/bin/spp"
"$SPP" capabilities
"$SPP" settings
"$SPP" doctor
```

源素材只读，结果另存，保留已有模型、模板和历史。仅按用户要求下载、修改设置或导入项目。先检查所需模块，避免并发执行重任务。使用者的本地路径、文案和音频不得提交到仓库。

macOS 构建入口为 scripts/build_local.sh，回归测试见 tests/test_agent.py 和 scripts/test_interactions.sh。保持 worker 原有参数兼容。Windows 使用独立的 [Windows 工作流](windows/README.md)。

## 发布 macOS 更新

从 1.0.8 起，构建脚本按固定 SHA-256 获取 Sparkle。每次发行递增版本与构建号，先构建并验证 DMG，再执行 `scripts/macos_appcast.sh <DMG路径> [更新说明.html]`。签名使用 macOS 钥匙串中 com.spp.audio-studio.sparkle 对应的原有密钥。不要在新机器上用新密钥替代。更新清单由工具签名后不得手改。发布与生成清单时完全相同的 DMG，核对下载地址、字节数及签名，并将 updates/macos.xml 合入 main。旧版客户端依赖此固定路径及签名。分发自己的分支前请更换更新地址和公钥。
