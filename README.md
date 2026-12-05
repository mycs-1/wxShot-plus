# wxShot+

<p><b>轻量级 macOS 微信风格截图 & 原位截图翻译工具（~1.1 MB）</b><br>
A lightweight (~1.1 MB), pure-AppKit macOS screenshot & in-place image translation tool forked from <a href="https://github.com/ntfstool/wxShot">ntfstool/wxShot</a>.</p>

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-555)
![License MIT](https://img.shields.io/badge/license-MIT-2FB36C)
![Size ~1.1MB](https://img.shields.io/badge/App%20Size-~1.1%20MB-2FB36C)

## 相比原版 wxShot 的核心增强 / What's New in wxShot+

- **原位截图翻译（In-Place Overlay Translation）**：直接在截图画面上替换译文，自动采样底色与墨迹前景色、统一同级字号与正文色阶、按像素列避开 UI 图标防止误覆盖，所有外语默认准确译向中文。
- **多引擎极速翻译**：内置有道、微软必应（支持单飞 Token 预热与 3 行 HTTP/2 微批并发）、谷歌多通道自动备援；纯内存缓存，零磁盘残留。
- **独立隔离 OCR 子进程（`--ocr-worker`）**：纯内存匿名管道通信、45 秒空闲自动退出释放内存、遇 macOS ANE/E5RT 缓存回收错误（Code 13）自动重启子进程自愈，彻底解决常驻进程长期运行后“第二次识字失效”的问题。
- **原生 Retina 无损画质**：全链路保留 2× Retina 原始像素与 144 DPI 元数据，杜绝导出与合成发糊。
- **iShot 风格文字标注**：默认细体苹方（PingFang SC Regular），输入态白底圆角红框、确认态黑底红字圆角标签（深色字自动切白底），光标与尾边距精调。
- **极致轻量化构建（~1.1 MB）**：单模块 WMO `-Osize` 纯 AppKit 编译，移除遥测与冗余依赖，零第三方 SDK，仅需“屏幕录制”权限且不重复弹出系统申请框。

## 安装与首次使用 / Install

1. 前往本仓库 **Releases** 下载 `wxShot+.dmg`，打开后将 `wxShot+.app` 拖入「应用程序」。
2. 由于本开源版本使用本地签名（未经过 Apple 公证），若 macOS 首次提示“无法打开”或“已损坏”，在终端执行一次：
   ```bash
   xattr -cr /Applications/wxShot+.app
   ```
3. 首次打开后按引导前往 **系统设置 → 隐私与安全性 → 录屏与系统录音** 允许 `wxShot+`（如列表中尚未出现，点左下角 `+` 添加 `/Applications/wxShot+.app`）。
4. 之后在任意界面按 `⌥A`（可在设置中自定义）即可截图、标注、长截图、文字识别或原位翻译。

## 本地构建与测试 / Build & Test

需要 macOS 14+ 与 Xcode / Swift 5.9+ 工具链：

```bash
# 运行 42 项属性测试、单元测试与真实 --ocr-worker 端到端测试
./scripts/run_overlay_tests.sh

# 构建 dist/wxShot+.app（~1.1 MB）
./scripts/build.sh

# 构建带拖拽安装界面的 dist/wxShot+.dmg
./scripts/build.sh --dmg

# 使用本机固定代码签名证书构建（更新覆盖后自动继承系统录屏权限）
./scripts/build.sh --sign "你的代码签名证书名" --dmg
```

## 隐私与安全 / Privacy

- 无遥测、无自动上报、无持久化缓存文件。
- 文字识别（OCR）全部在本机离线通过 Apple Vision 完成；仅在主动点击“截图翻译”时将识别出的待译外语文本发送至你所选的翻译源（有道 / 必应 / 谷歌），不上传截图图片本身。

## 致谢与协议 / Credits & License

本项目基于 [ntfstool/wxShot](https://github.com/ntfstool/wxShot) 二次开发，继续遵循 [MIT License](LICENSE) 开源协议。
