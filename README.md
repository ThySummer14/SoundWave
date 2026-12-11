# SoundWave

<p align="center">
  <img src="assets/icon_1024.png" width="110" alt="SoundWave Icon" />
</p>

<p align="center">
  <strong>轻量、零虚拟声卡驱动的 macOS 分应用音量控制与自然物理动效调音台</strong><br/>
  基于 Go + <a href="https://github.com/egoist/mygo">MyGo</a> + macOS 原生 Core Audio Process Tap API 构建
</p>

---

## 界面预览

<p align="center">
  <img src="assets/preview.png" width="380" alt="SoundWave UI Preview" />
</p>

## 核心特性

- **按应用独立调节音量（0% – 150%）**：无需安装虚拟声卡驱动（如 BlackHole / HAL 插件），直接基于 macOS 14.2+ 官方 `AudioHardwareCreateProcessTap` 实现，应用退出或停止控制后目标软件立即恢复原生直出，崩溃安全。
- **平滑增益与防爆音保护**：C/Objective-C 零分配实时 `IOProc` 回调，内置单极平滑斜坡防咔哒声（click/pop），超过 100% 增益时自动启用 `tanh` 软限幅（Soft Limiter）防止削波失真。
- **简约浅色原生风格 + 自然交互动效**：
  - 音量条内嵌 1D 浅水波动物理仿真，随真实音频实时起伏，拖动时产生自然惯性晃动、水珠微粒与弹簧滑块拉伸。
  - 经过 100% 刻度带轻微磁吸、扩散涟漪与触控板 Haptic 触觉反馈；超过 100% 渐变为暖橙超载脉冲。
  - 点击静音触发柔和的淡蓝冰霜凝结与涟漪动效；双击滑块一键恢复 100%；一键重置全部应用呈多米诺涟漪回弹。
- **菜单栏常驻 + 可固定悬浮窗**：默认常驻顶部菜单栏，支持一键切换“置顶悬浮窗”与“失焦自动收起”，同时支持系统主音量调节与输出设备快速切换。

## 系统要求

- **macOS 14.2 (Sonoma) 及以上**（需支持 `AudioHardwareCreateProcessTap`）
- 构建依赖：Go 1.24+、Xcode Command Line Tools（`clang`、`sips`、`iconutil`）

## 快速构建与安装

```bash
# 1. 克隆仓库
git clone https://github.com/ThySummer14/SoundWave.git
cd SoundWave

# 2. 编译并打包为 SoundWave.app
./build.sh

# 3. 编译并直接安装到 /Applications/SoundWave.app
./build.sh --install
```

## 权限说明

首次调节单个应用的音量或开启实时波形监听时，macOS 会弹出 **“系统音频录制”** 授权提示（由 `Info.plist` 中的 `NSAudioCaptureUsageDescription` 触发），点击 **允许** 即可生效。

如果错过弹窗，可前往：
`系统设置 → 隐私与安全性 → 录屏与系统录音 → 仅系统音频录制`，勾选 **SoundWave** 后重新打开应用。

## 项目结构

```text
├── audio/
│   ├── engine_darwin.h    # Core Audio Process Tap C 接口定义
│   ├── engine_darwin.m    # Objective-C / C 实时混音、平滑增益、软限幅与 8 频段频谱分析
│   ├── engine.go          # CGo 封装与图标缓存
│   └── engine_test.go     # 实机设备与应用枚举测试
├── web/
│   ├── index.html         # 调音台结构
│   ├── style.css          # 简约浅色毛玻璃视觉样式
│   ├── effects.js         # 统一自然物理 Canvas 动效引擎
│   └── app.js             # MyGo IPC 绑定与交互逻辑
├── scripts/
│   └── gen_icon.go        # 1024x1024 macOS 应用图标生成器
├── main.go                # MyGo 窗口、托盘、触觉反馈与实时遥测推送
├── tray_icon.go           # 菜单栏 Retina 模板图标生成
└── build.sh               # 一键编译、生成 .icns、签名并安装到 /Applications
```

## 致谢与参考

感谢以下优秀开源项目提供的 Core Audio Process Tap 思路参考：
- [egoist/mygo](https://github.com/egoist/mygo)
- [insidegui/AudioCap](https://github.com/insidegui/AudioCap)
- [ronitsingh10/FineTune](https://github.com/ronitsingh10/FineTune)
- [molanocortes/macOS-volume-controller](https://github.com/molanocortes/macOS-volume-controller)

## License

[MIT](./LICENSE)
