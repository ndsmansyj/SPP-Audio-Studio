# 101interval 声音图形

Mac 版使用本目录的 `interval-wave.cjs`，可独立构建。

每个画布创建一次 `const frame = makeIntervalWave()`。每帧调用 `frame(seconds, low, mid, high, count)`，时间以秒为单位。三个频段传线性 RMS，分界为 180 和 2400 Hz。静音时继续传入三个零，短线回落后缓慢呼吸。每侧 count 根短线，至少两根，Mac 默认 31 根。

默认唱片的结果数组前三个数为能量、橙点角度（弧度）、橙点半径与唱片半径之比。之后左、右各 count 个数，分别从内向外表示短线半高与唱片半径之比。短线横坐标固定，以水平中线为轴绘制。低频控制内侧，高频控制外侧。橙点沿半径 0.905 倍的轨道连续转动。网页首页已有实体唱片，只画两侧短线。

Mac 上点击图形依次切换唱片、交叠圆环、指针波形，所有页面共用偏好 interval.visualStyle。切换时复用同一个 frame 和音频输入。第六个参数 style 默认为 record。另两种布局以 455 × 148 的中心为原点。rings 返回能量、橙点的 x、y、半径，随后 24 组椭圆的中心 x、横半径、纵半径、旋转弧度和不透明度。track 返回能量、指针 x、橙点半径和 96 根柱子的半高。指针是图形元素，不表示实际播放进度。

桌面端绘制见 app/IntervalWave.swift，网页见 website/app/interval-wave.tsx。网页复用播放器的 AnalyserNode。Mac 端在窗口出现时启动 Core Audio tap。无法获取系统音频时自动读取试听电平。窗口关闭或启用减少动态效果时释放。可视化不写入音频，参考录音单独使用麦克风。

在 Mac 工程根运行 ./scripts/test_interactions.sh 验证频段和包络。在有本地试听快照的 website 目录运行 node tests/interval-wave.mjs 验证网页。
