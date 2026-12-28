# 架构与数据格式

## 分层

| 模块 | 职责 | 依赖 |
|---|---|---|
| `JiffyCore` | 模型、时间线、GIF 编码、合成、导出、工程存储。不依赖界面，可测试 | 系统框架 |
| `JiffyCapture` | ScreenCaptureKit 录制、指针和按键记录 | Core |
| `Jiffy` | 菜单栏应用：选区、录制控制、缩略图、编辑器、设置 | Core、Capture |
| `JiffyCLI` | 命令行 `jiffy-cli` | Core、Capture |

## 一次录制的流程

1. `ScreenRecorder` 只写有变化的画面（可变帧率 HEVC），画面里**不含**指针。第一帧时间固定为 0，否则系统会在开头补黑帧。
2. `InputTracker` 以 60 Hz 记录指针位置和形状，另记点击和快捷键。和画面共用一个可暂停的 `RecordingClock`。
3. `RecordingSession.stop` 写出工程包。
4. 导出：`Timeline` 算出每个输出帧对应的源时间 → `VideoSource` 取画面 → `Compositor` 叠指针、点击、按键 → 编码。

时间线的处理顺序：裁剪 → 去掉等待 → 变速 → 按帧率取样 → 循环方式。

视频写入时标注 BT.709 色域、sRGB 传输曲线，读取时按视频自带的标注还原，导出的颜色才和屏幕一致。

## GIF 编码

- 第一遍：比较相邻帧，相同的合并，不同的只取变化的矩形；同时统计颜色。
- 第二遍：中位切分加 k-means 生成调色板；纯色不抖动，渐变用 Floyd–Steinberg；没变的像素写成透明。逐帧并行压缩。
- 目标大小：依次降帧率、尺寸、画质，最多试 7 次。

## 工程包

位置：`~/Library/Application Support/Jiffy/Recordings/<uuid>.jiffy/`

```text
project.json     # 来源、编辑状态、导出设置
capture.mov      # 原始画面；导入的视频保留原扩展名
input.json       # 指针、点击、按键；导入的视频没有
cursors/*.png    # 指针形状，按内容去重
thumb.png
exports/         # 缩略图面板生成的 GIF
```

`project.json` 带 `schemaVersion`（目前为 1）。缺少的字段用默认值，所以旧工程总能打开；`metadata` 留给以后扩展。所有写入都是原子的，时间为带毫秒的 ISO 8601。坐标单位是点，原点在录制区域左上角。

`input.json`：

| 字段 | 内容 |
|---|---|
| `cursor[]` | `t` 秒、`x`、`y`、`b` 按下的键、`c` 形状 ID |
| `shapes[]` | `id`、`width`、`height`、`hotX`、`hotY` |
| `clicks[]` | `t`、`x`、`y`、`button` |
| `keys[]` | `t`、`text` |

## 修改工程

所有修改都是一个 `EditPatch`：只写要改的字段，超范围的值自动收回。界面的撤销和命令行的 `--patch` 用的是同一套：

```bash
jiffy-cli edit 516C700A --patch '{"speed":1.5,"loop":"pingpong"}'
```

## 构建与发布

```bash
swift test
```

```bash
VERSION=0.1.0 scripts/build-app.sh release
```

设置 `NOTARY_PROFILE`（`notarytool` 的钥匙串配置名）后，同一条命令会完成公证并生成 DMG。

## 应用内更新

- 界面层用 Sparkle 2（`AppUpdater`），Core 和命令行不依赖它。打包时只保留 arm64 和中英文，去掉沙盒才需要的 XPC 服务。
- 更新信息在 `https://woodui.com/jiffy/appcast.xml`，安装包在 `https://dl.woodui.com/jiffy/`（Cloudflare R2）。
- 更新包要通过两道校验：`Resources/update-public-key.txt` 对应的 EdDSA 签名，以及同一个 Developer ID 签名。私钥只在钥匙串里（账户名 `com.woodui.jiffy`），丢了就没法再给老版本推送更新，要备份。
- `CFBundleVersion` 和版本号相同，Sparkle 靠它比较新旧。
- 自动检查到新版本时只在菜单里提示，不弹窗：用户可能正在录屏。
- 发版：先在 `docs/CHANGELOG.md` 写好说明，`build-app.sh` 打包公证，跑 `publish-update.sh` 上传安装包并生成更新信息，再发 GitHub Release、更新 Homebrew，最后部署官网。
