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
