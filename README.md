# wxShot+

<p><b>轻量级 macOS 微信风格截图 & 一键原位截图翻译工具（~1.1 MB）</b><br>
专为解决<b>新版微信隐藏截图翻译按钮</b>而打造：一键恢复微信风格极速原位截图翻译，并内置聚光灯高亮、高清 Retina 标注、贴图与离线 OCR。<br>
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

- **解决新版微信截图翻译按钮被隐藏，一键极速原位翻译（In-Place Overlay Translation）**：针对新版 macOS 微信将截图工具栏翻译按钮隐藏/折叠导致翻图繁琐的痛点，`wxShot+` 在主工具栏直接提供一键「翻译」入口——按 `⌥A` 框选后单击翻译即可直接在原截图画面上覆盖译文（非独立侧栏文本对比）。新增 [OverlayTranslationService.swift](Sources/wxShot/OCR/OverlayTranslationService.swift) 与 [OverlayTranslationRenderer.swift](Sources/wxShot/OCR/OverlayTranslationRenderer.swift)，自动采样原图背景色与墨迹前景色、统一同行字号与正文色阶（满足 WCAG 对比度）、按像素级安全留白展开译文不遮挡右侧文字，常见语种整页端到端约 **0.2~1.2 秒**出图。
- **聚光灯反高亮标注（Spotlight）**：新增聚光灯工具，拖选画面重点区域即可保持选区内原图清晰高亮、自动将其余区域均匀压暗，支持同一张图绘制**多个聚光灯高亮区**并随时拖动位置、调整尺寸与撤销/重做，适合做操作指引、Bug 汇报与重点信息展示。
- **多引擎极速翻译与 14 语种离线方向路由**：默认采用**谷歌优先**（不通或慢响应超过 600ms 时自动并行竞速有道/必应备援），支持在设置页切换优先翻译源；结合框选松手静默预识别（点击翻译零等待 OCR）、纯域名跳过与品牌词防级联重试，常见语种点击后约 **0.1~1.3 秒**出结果。内置 macOS 离线 `NLLanguageRecognizer` 显式映射英/日/韩/德/法/西/意/葡/俄/阿/泰/越/荷/印尼等 14 种语种方向并按语种小批并发（有道单批限幅 ≤600B 避免长韩文页 `HTTP 413`），所有外语统一译向中文，自动无损保护中英混排中已有中文片段，纯内存短语缓存（上限 128 条且空闲自动清空）、零磁盘残留。
- **通用 UI 图标保护与像素墨团切割**：基于 `Unicode.GeneralCategory` 与与分辨率无关的像素列投影算法，自动按行高比例拆分独立控件并剥离首尾 UI 图标墨团（滑块、盾牌、操作栏、下拉箭头、进度环等），避免误将图标识别成文字并抹掉原图图标；同时完整保护单字韩文词（如 `홈`/`때`/`더`）与独立彩底徽章按钮，采用两趟绘制避免相邻行底色框互相裁切。
- **独立隔离自愈 OCR 子进程（`--ocr-worker`）**：在同一二进制内新增纯内存匿名管道通信的短生命周期 OCR 子进程（20 秒空闲自动退出释放内存、90 秒寿命上限、触发截图时后台预热），Stage 1 采用 Apple Vision Rev 2 毫秒级覆盖中/英/日/欧（永不触发 ANE 编译卡顿与 `E5RT Code 13`），韩/俄/泰/阿/越及高清 2× Retina 乱码指纹自动升级至一次性隔离 **Apple Vision Rev 3 CPU 模式**（`setComputeDevice(.cpu)` + 14 语种优先表 + 2400px OCR 限幅，不损原图 2× Retina 画质）；安装后首启静默编译一次多字号系统缓存即长期保持亚秒级原生精度识别，零第三方依赖。
- **属性测试与端到端回归测试套件**：新增 [Tests/OverlayTranslationTests/OverlayTranslationTests.swift](Tests/OverlayTranslationTests/OverlayTranslationTests.swift) 与 [scripts/run_overlay_tests.sh](scripts/run_overlay_tests.sh)，覆盖 50 项属性测试、不变量验证与真实 `--ocr-worker` 子进程端到端测试。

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
- **多引擎提速与翻译质量打磨**：
  - 必应通道加入单飞 Token 合并、切换翻译源与截图拖拽期静默预热、与 OCR 并行初始化、5 行 HTTP/2 微批并发及并发回退；谷歌断网 2.2 秒快切国内通道；
  - 跳过含驼峰/路径代码标识的中文技术句与纯指标时间戳，过滤字典回退乱码（`<e:` / `是什么意思`），修复有道竖线 `b|` 伪影及多词句末箭头 `>` 截断问题。
- **内存零长期驻留**：
  - 移除启动期全屏面板与 OCR 子进程预热，`--ocr-worker` 与全屏面板池空闲 20 秒自动销毁释放，屏幕快照 30 秒过期，关闭编辑器/贴图/放大镜/识字窗立即释放全部大图引用，日常常驻空闲物理内存稳定在 **~33 MB**。

---

## 安装与首次使用 / Install

1. 前往 [Releases](https://github.com/mycs-1/wxShot-plus/releases/latest) 下载 `wxShot+.dmg`，打开后将 `wxShot+.app` 拖入「应用程序」。
2. 由于公开版本使用本地签名（未经过 Apple 公证），若 macOS 首次提示“无法打开”或“已损坏”，在终端执行一次：
   ```bash
   xattr -cr /Applications/wxShot+.app
   ```
3. 首次打开后前往 **系统设置 → 隐私与安全性 → 录屏与系统录音** 允许 `wxShot+`（如列表中尚未出现，点左下角 `+` 添加 `/Applications/wxShot+.app`）。
4. 之后在任意界面按 `⌥A`（可在设置中自定义）即可使用。
5. **默认翻译源说明**：默认使用**谷歌翻译优先**（译文稳定、多语种质量高）；若当前网络无法直连谷歌或响应超过 600ms，会自动并行竞速有道/必应兜底备援，也可在「设置 → 翻译源」中随时手动切换国内直连。
6. 首次打开新版后会在后台低优先级自动完成一次 Apple Vision 多语种系统缓存预热（完成后立即退出不占内存），之后韩/俄/泰/阿/越等全部语种均可零依赖离线亚秒级高精度识别。

## 本地构建与测试 / Build & Test

需要 macOS 14+ 与 Swift 5.9+ 工具链：

```bash
# 运行 50 项属性测试与真实 --ocr-worker 端到端测试
./scripts/run_overlay_tests.sh

# 构建 dist/wxShot+.app（~1.1 MB）
./scripts/build.sh

# 构建带拖拽安装界面的 dist/wxShot+.dmg
./scripts/build.sh --dmg

# 使用本机固定代码签名证书构建（覆盖更新后自动继承系统录屏权限）
./scripts/build.sh --sign "你的代码签名证书名" --dmg
```

## 隐私与安全 / Privacy

- 无遥测和自动更新联网。应用不会把截图、识别文本或译文写入持久化缓存。
- 文字识别（OCR）在本机通过 Apple Vision 离线完成。点击“截图翻译”后，待译文字会发送给首选服务，竞速和故障兜底也可能将同一段文字发送给有道、必应、谷歌或 MyMemory。截图图片本身不会上传。

## 协议 / License

遵循 [MIT License](LICENSE)，保留原项目 [ntfstool/wxShot](https://github.com/ntfstool/wxShot) 的全部版权声明。
