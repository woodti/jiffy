<p align="center">
  <img src="docs/icon.png" width="128" alt="吉菲动图图标">
</p>

<h1 align="center">吉菲动图 · Jiffy</h1>

<p align="center">按一下快捷键，框一块屏幕，就得到一张又小又清楚的 GIF。<br>免费，没有水印，不限时长。</p>

<p align="center"><a href="https://woodui.com/jiffy/"><b>官网</b></a> · <a href="https://woodui.com/jiffy/download/latest.dmg"><b>下载 Mac 版</b></a></p>

![在待办应用里勾选两件事，再新建一件](docs/demo.gif)

跟同事说清楚一个操作、给软件报个问题、写篇教程，很多时候一张动图就够了。录完把右下角的缩略图拖进聊天窗口，对方马上就能看到你是怎么点的。

- **鼠标晃了不用重录**。录完还能放大指针、去掉手抖、加上点击效果，或者干脆藏起来。
- **等加载的那几秒自动剪掉**。看的人不用陪你等。
- **想要多大就多大**。告诉它不超过 10 MB，它会自己调到合适的清晰度。
- **现成的视频也能转**。裁剪、变速、倒放，再存成 GIF、MP4 或 APNG。
- **内容不离开你的 Mac**。不用注册，也不会上传。

![编辑器：左边预览和裁剪，右边调大小和指针](docs/editor.png)

## 安装

[下载 DMG](https://woodui.com/jiffy/download/latest.dmg)，打开后把吉菲动图拖进「应用程序」。需要 macOS 26 及以上、Apple 芯片。

用 Homebrew 的话，一条命令就能装好：

```bash
brew install --cask woodti/tap/jiffy
```

第一次录制时，系统会问你是否允许录制屏幕。在「系统设置 › 隐私与安全性」里打开吉菲动图，再重新打开应用就好。

## 怎么用

1. 按 `⌃⇧G`，拖出要录的区域。想录整个窗口就按一下空格。
2. 按 `↩` 开始，再按一次 `⌃⇧G` 停止。
3. 把右下角的缩略图拖到要用的地方，或点它继续编辑。

要转换视频，点菜单栏图标，选「从视频创建…」。

| 按键 | 作用 |
|---|---|
| `⌃⇧G` | 开始 / 停止录制 |
| `⌃⇧R` | 重录上次的区域 |
| 方向键 | 选区时微调位置，加 `⌥` 改大小 |
| `Esc` | 取消选区 |
| 空格、`←` `→` | 编辑时播放、逐帧查看 |
| `⌘[` `⌘]` | 从当前位置设为开头、结尾 |
| `⌘C` / `⌘E` | 复制 GIF / 导出 |

两个录制快捷键可以在设置里改。

用 Homebrew 装的，还能在终端里直接转换：

```bash
jiffy-cli convert demo.mov --max-size 5MB -o demo.gif
```

## 反馈

遇到问题或想要什么功能，[在这里告诉我](https://github.com/woodti/jiffy/issues)。

## 许可证

[AGPL-3.0](LICENSE)
