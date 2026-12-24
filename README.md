<p align="center">
  <img src="./Resources/AppIcon.png" alt="关灯 LightsOut" width="128" height="128" />
</p>

<h1 align="center">关灯（LightsOut）</h1>

<p align="center">
  一款简洁、免费、无广告的原生 macOS 影视海报墙与网盘播放器，专为 Apple Silicon Mac 打造。
</p>

<p align="center">
  <a href="https://github.com/limoest/LightsOut/releases/latest">
    <img src="https://img.shields.io/github/v/release/limoest/LightsOut?color=F59E0B&label=Release" alt="Latest Release" />
  </a>
  <img src="https://img.shields.io/badge/macOS-26%2B%20Apple%20Silicon-111827" alt="macOS 26+" />
  <img src="https://img.shields.io/badge/Swift-6.2-F05138" alt="Swift 6.2" />
  <a href="./LICENSE">
    <img src="https://img.shields.io/github/license/limoest/LightsOut?color=3B82F6" alt="MIT License" />
  </a>
</p>

<p align="center">
  <a href="https://github.com/limoest/LightsOut/releases/download/v1.5.0/LightsOut-v1.5.0-arm64.dmg"><strong>下载最新 DMG（v1.5.0）</strong></a>
  &nbsp;·&nbsp;
  <a href="https://github.com/limoest/LightsOut/releases">所有版本</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/limoest/LightsOut/issues">问题反馈</a>
</p>

---

## 特性一览

- **沉浸式海报墙**：全屏通透大海报轮播、免登录「豆瓣热门（电影 / 剧集）」与可选 TMDB 超清榜单，支持中英双语标题；加载时有骨架屏占位，海报会预加载下一屏，滚动更顺滑。
- **原生液态玻璃交互**：无侧边栏的底部悬浮玻璃胶囊导航（不透明度可实时调节），支持深色 / 浅色与「跟随系统」实时切换，浅色模式文字对比度专门调校过；主题强调色可在 5 种颜色中选择。
- **我的网盘与追剧**：支持夸克网盘文件浏览、搜索、原画直链播放与临时转存自动清理；支持切换主流网盘并同步豆瓣「想看 / 在看 / 看过」与头像。
- **可插拔聚合搜索**：聚焦式搜索框（`⌘K`），支持一键粘贴导入第三方网盘聚合接口或通用 CMS JSON，多源并发搜片并可随时切换来源；也支持直接粘贴夸克分享链接解析选集。结果可用键盘 `↑` / `↓` 选择、`Enter` 打开；最近搜索可单条删除，搜索失败可一键重试；设置里可查看各搜索源的健康度并测速，慢源不会拖住整次搜索。
- **继续观看真的续上**：「继续观看」会回到上次看到的那一集和位置，看完的集数自动归零；选集格子带已看标记与进度条，一眼看清追到哪了。
- **内置播放器 + 弹幕 + 字幕**：支持倍速、选集连播（下一集会提前预解析，切集少等）、60fps 流畅弹幕渲染、本地拖入 `.srt / .ass / .vtt` 字幕与 `.xml / .json` 弹幕，并支持一键「用第三方打开」调用本机其他播放器。画中画（`P`）、键盘媒体键、双击暂停、滚轮调音量、上一集都支持；音量、倍速、弹幕 / 字幕开关和清晰度偏好都会记住，下次打开不用重设。弹幕可设置屏蔽词；字幕样式可调描边、背景、加粗与位置。注意：画中画小窗只显示视频本身，弹幕和字幕不会跟进 PiP。
- **本地视频与右键菜单**：视频文件可直接拖进窗口，也可在 Finder 里用「打开方式」选关灯打开；`⌘O` 可多选本地剧集按顺序连播。海报、历史、网盘文件、搜索结果都有右键菜单；收藏与观看历史支持批量操作。
- **零账号门槛 iCloud 同步**：通过系统 iCloud 云盘自动合并观看进度、追剧收藏、接口配置与登录凭证 / 密钥，换一台 Mac 登录同一 iCloud 即可恢复全部配置，不用重新登录各网盘。本机副本保存在 `~/Library/Application Support/LightsOut/secrets.json`（`0600` 仅当前用户可读）；同步文件包含你的登录凭证，请勿分享给他人。
- **数据与维护**：设置里可导出诊断日志（已脱敏）、导出 / 导入数据备份、清理图片缓存；有新版本时会出现更新横幅，可选择跳过该版本。

## 快捷键

| 快捷键 | 功能 |
| --- | --- |
| `⌘K` | 弹出聚焦搜索 / 粘贴分享链接 |
| `⌘O` | 打开本地视频文件（可多选连播） |
| `⌘1` – `⌘4` | 切换 首页 / 我的网盘 / 追剧 / 我的 |
| `⌘,` | 打开设置 |
| `↑` / `↓` + `Enter` | 搜索结果上下选择 / 打开选中项 |
| `Space` | 播放 / 暂停（双击画面也可暂停） |
| `←` / `→` 或 `J` / `L` | 快退 / 快进 10 秒 |
| `↑` / `↓` | 调节音量（滚轮也可调） |
| `[` / `]` | 调整播放倍速（`0.75×` – `3×`） |
| `D` / `S` | 开关弹幕 / 开关字幕 |
| `M` | 静音 / 取消静音 |
| `F` | 切换全屏 |
| `P` | 画中画（弹幕 / 字幕不进 PiP 小窗） |
| `?` | 播放器快捷键一览 |
| `Esc` | 关闭浮层或退出播放 |

## 从源码构建

需要 macOS 26+ 与 Swift 6.2+ 工具链（无需完整 Xcode，安装 Command Line Tools 即可）：

```bash
# 运行单元测试
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk swift test

# 编译并打包 dist/关灯.app
./scripts/build_app.sh

# 打包可分发的 DMG 安装镜像（dist/LightsOut-v1.5.0-arm64.dmg）
./scripts/build_dmg.sh
```

> 说明：如在其他 Mac 上首次打开未公证的自签名安装包，请右键应用点击「打开」，或在「系统设置 → 隐私与安全性」中点击「仍要打开」。

## 隐私与免责声明

- 本项目为纯客户端播放器与元数据展示工具，**不内置、不提供、不传播任何第三方影视资源或搜索源**。
- 所有搜索接口、网盘账号、元数据密钥均由用户自行配置，保存在本地设备，并同步到用户自己的 iCloud 云盘（用于多设备恢复配置与登录态）；不向开发者或无关第三方上传任何数据。iCloud 同步文件包含登录凭证，请勿分享给他人。
- 请仅将本软件用于合法合规的个人影音管理与学习用途。

## License

[MIT](./LICENSE)
