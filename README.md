# wxShot+

<p><b>轻量级 macOS 微信风格截图 & 原位截图翻译工具（~1.1 MB）</b><br>
A lightweight (~1.1 MB), pure-AppKit macOS screenshot & in-place image translation tool forked from <a href="https://github.com/ntfstool/wxShot">ntfstool/wxShot</a> (v0.1.4).</p>

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-555)
![License MIT](https://img.shields.io/badge/license-MIT-2FB36C)
![Size ~1.1MB](https://img.shields.io/badge/App%20Size-~1.1%20MB-2FB36C)

<p>
  <a href="https://github.com/mycs-1/wxShot-plus/releases/latest"><b>前往 Releases 下载 wxShot+.dmg</b></a>
</p>

## 基于哪个项目 / Upstream Base

本项目基于开源项目 **[ntfstool/wxShot](https://github.com/ntfstool/wxShot)（v0.1.4，MIT License）** 进行二次开发与深度优化，完整保留原作者版权声明与 MIT 开源协议。

---

## 增加了什么 / What Was Added

- **原位截图翻译（In-Place Overlay Translation）**：新增 [OverlayTranslationService.swift](Sources/wxShot/OCR/OverlayTranslationService.swift) 与 [OverlayTranslationRenderer.swift](Sources/wxShot/OCR/OverlayTranslationRenderer.swift)，点击翻译后直接在原截图画面上覆盖译文（非独立侧栏文本对比），自动采样原图背景色与墨迹前景色、统一同行字号与正文色阶（满足 WCAG 对比度）、按像素级安全留白展开译文不遮挡右侧文字。
- **多引擎极速翻译与自动备援**：内置**有道**、**微软必应**、**谷歌**（clients5 / gtx）及 MyMemory 多通道备援，支持在设置页切换优先翻译源；所有外语统一译向中文，自动无损保护中英混排中已有中文片段，纯内存短语缓存、零磁盘残留。
- **通用 UI 图标保护与像素墨团切割**：基于 `Unicode.GeneralCategory` 与与分辨率无关的像素列投影算法，自动按行高比例拆分独立控件并剥离首尾 UI 图标墨团（滑块、盾牌、操作栏、下拉箭头、进度环等），避免误将图标识别成文字并抹掉原图图标。
- **独立隔离自愈 OCR 子进程（`--ocr-worker`）**：在同一二进制内新增纯内存匿名管道通信的短生命周期 OCR 子进程（20 秒空闲自动退出释放内存、90 秒寿命上限、触发截图时后台预热），遇到 macOS 27 `aneuserd` 模型缓存回收引发的 `E5RT Error Code: 13` 时自动销毁并重建子进程重试；主路径采用 Apple Vision Rev 2 毫秒级覆盖中/英/日/德/法/西/意/葡，韩/俄/泰/阿/越自动升级至 **Apple Vision Rev 3 CPU 模式**（纯苹果原生 33 语种、零第三方依赖、安装后首启静默编译系统缓存一次即长期保持 ~0.2–0.6 秒高精度识别）。
- **属性测试与端到端回归测试套件**：新增 [Tests/OverlayTranslationTests/OverlayTranslationTests.swift](Tests/OverlayTranslationTests/OverlayTranslationTests.swift) 与 [scripts/run_overlay_tests.sh](scripts/run_overlay_tests.sh)，覆盖 47 项属性测试、不变量验证与真实 `--ocr-worker` 子进程端到端测试。

---

## 修改了什么 / What Was Modified & Optimized

- **应用重命名与打包精简（体积减少 ~75%，代码精简 60%+）**：
  - 应用显示名与产物更新为 `wxShot+`（`wxShot+.app` / `wxShot+.dmg`），保留原绿底取景器图标与 `⌥A` 快捷键体验。
  - [scripts/build.sh](scripts/build.sh) 改为单模块全量 WMO `-Osize` + 符号/元数据精简构建，`.app` 体积压缩至 **~1.1 MB**；移除遥测上报（`SurvivalReporter`）、自动更新检查（`UpdateChecker`）、第三方 `PermissionFlow` 依赖以及冗余多语言资源，纯 AppKit 实现。
- **全链路 Retina 无损画质修复**：
  - 修复 `ScreenCapturer`、`ScreenSnapshotProvider`、`EditCanvasView`、`ImageOutputEncoder`、`OverlayTranslationRenderer` 中多处 1× CTM 降采样与 DPI 丢失问题，全程保留 2× Retina 原生像素与 144 DPI PNG/TIFF 元数据，截图不再发糊。
- **文字标注与表情体验优化**：
  - 文字标注改为 **iShot 风格**：默认细体苹方（`PingFangSC-Regular`），输入态立即呈现白底圆角红框（收窄尾部留白、文末光标右移 2.5pt 避免贴字且兼容中文输入法），确认后转为黑底红字圆角标签（深色字自动切换白底保证可读）。
  - 表情默认落点尺寸缩小 25%+（由 44×44pt 调整为 32×32pt）。
- **工具栏布局精简**：
  - 主工具栏去掉末尾的“设置”图标（收进“更多”下拉菜单末尾），并将“更多（`···`）”按钮移至最左侧配分隔线。
- **消除多余系统录屏弹窗**：
  - 移除引导页点击跳转系统设置时重复触发 `CGRequestScreenCaptureAccess()`，并在 `AppDelegate`、`ScreenSnapshotProvider`、`ScreenCapturer` 全链路补齐 `AppPermissions.screenRecordingGranted` 硬守卫，防止打开系统设置时后台触发 `SCShareableContent` 弹出多余的系统模态框。
- **必应翻译提速与翻译质量打磨**：
  - 必应通道加入单飞 Token 合并、切换翻译源与截图拖拽期静默预热、与 OCR 并行初始化、3 行 HTTP/2 微批并发及并发回退（避免错行时退化为逐行串行）；
  - 跳过含驼峰/路径代码标识的中文技术句与纯指标时间戳，修复有道竖线 `b|` 伪影及多词句末箭头 `>` 截断问题。

---

## 安装与首次使用 / Install

1. 前往 [Releases](https://github.com/mycs-1/wxShot-plus/releases/latest) 下载 `wxShot+.dmg`，打开后将 `wxShot+.app` 拖入「应用程序」。
2. 由于公开版本使用本地签名（未经过 Apple 公证），若 macOS 首次提示“无法打开”或“已损坏”，在终端执行一次：
   ```bash
   xattr -cr /Applications/wxShot+.app
   ```
3. 首次打开后前往 **系统设置 → 隐私与安全性 → 录屏与系统录音** 允许 `wxShot+`（如列表中尚未出现，点左下角 `+` 添加 `/Applications/wxShot+.app`）。
4. 之后在任意界面按 `⌥A`（可在设置中自定义）即可使用。
5. 首次打开新版后会在后台低优先级自动完成一次 Apple Vision 多语种系统缓存预热（完成后立即退出不占内存），之后韩/俄/泰/阿/越等全部语种均可零依赖离线毫秒级高精度识别。

## 本地构建与测试 / Build & Test

需要 macOS 14+ 与 Swift 5.9+ 工具链：

```bash
# 运行 42 项属性测试与真实 --ocr-worker 端到端测试
./scripts/run_overlay_tests.sh

# 构建 dist/wxShot+.app（~1.1 MB）
./scripts/build.sh

# 构建带拖拽安装界面的 dist/wxShot+.dmg
./scripts/build.sh --dmg

# 使用本机固定代码签名证书构建（覆盖更新后自动继承系统录屏权限）
./scripts/build.sh --sign "你的代码签名证书名" --dmg
```

## 隐私与安全 / Privacy

- 无遥测、无自动更新联网、无持久化缓存文件。
- 文字识别（OCR）全部在本机离线通过 Apple Vision 完成；仅在主动点击“截图翻译”时将识别出的待译外语文本发送至你所选的翻译源（有道 / 必应 / 谷歌），不上传截图图片本身。

## 协议 / License

遵循 [MIT License](LICENSE)，保留原项目 [ntfstool/wxShot](https://github.com/ntfstool/wxShot) 的全部版权声明。
