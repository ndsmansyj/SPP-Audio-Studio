# 本机 API

API 仅在你手动启动时运行，只监听 `127.0.0.1`。它调用与 App 相同的本机模型和任务流程。

## 启动

```bash
"/Applications/SPP Audio Studio.app/Contents/Resources/runtime/python/bin/python3.11" \
  "/Applications/SPP Audio Studio.app/Contents/Resources/worker/local_api.py"
```

终端会显示地址和一次性 Token。保持终端开启，按 `Control-C` 停止。可用 `--port 8765` 指定端口，或用 `--token <自选密钥>` 固定 Token。请勿把 Token 放进公开仓库。

## 调用

请求头均需 `Authorization: Bearer <Token>`；POST 另需 `Content-Type: application/json`。路径均为本机绝对路径。

```bash
curl -H 'Authorization: Bearer <Token>' http://127.0.0.1:8765/v1/status

curl -X POST http://127.0.0.1:8765/v1/convert \
  -H 'Authorization: Bearer <Token>' -H 'Content-Type: application/json' \
  -d '{"input":"/绝对路径/待转换文件","output_dir":"/绝对路径/输出"}'

curl -X POST http://127.0.0.1:8765/v1/separate \
  -H 'Authorization: Bearer <Token>' -H 'Content-Type: application/json' \
  -d '{"input":"/绝对路径/歌曲.mp3","keep":"both","format":"WAV"}'

curl -X POST http://127.0.0.1:8765/v1/clone \
  -H 'Authorization: Bearer <Token>' -H 'Content-Type: application/json' \
  -d '{"ref_audio":"/绝对路径/参考.wav","ref_text":"参考音原话","text":"要生成的话","output_dir":"/绝对路径/输出"}'
```

`ref_text` 可省略；需要已安装 Whisper 模型及运行环境。`keep` 可为 `instrumental`、`vocals` 或 `both`；`format` 可为 `MP3`、`WAV` 或 `FLAC`。成功返回 `{"ok":true,...}`；输入错误返回 400，任务失败返回 422。请求会等待任务完成，最长一小时。macOS 1.0 的本机 API 会串行执行处理任务，避免同时争用本地 AI 运行环境。

## macOS 1.0.7 起的 Agent 查询

沿用相同的 Bearer Token。以下 GET 请求不启动音频任务，不自动安装模型。

| 路径 | 返回内容 |
| --- | --- |
| `/v1/capabilities` | 应用版本、CLI 命令、参数类型、选项、依赖与缺项 |
| `/v1/settings` | 下载源、模型及运行环境路径、默认模板 ID、各页导出偏好 |
| `/v1/doctor` | 组件检查及按缺项生成的修复建议 |

功能清单描述本机 CLI。HTTP 处理仍只开放上面的三个 POST 端点，默认值保持兼容。需要沿用界面设置时使用 [Agent CLI](agent/spp-audio-studio/SKILL.md)。设置与诊断可能包含私人目录，不要公开原始响应。
