# Gnoix 小说解析插件（NovelParserPlugin）

面向 **Gnoix (iOS 16+)** 的 `.gnoixplugin` 原生动态插件源码，支持：

1. **输入网址打开网页**：内置 `WKWebView` 浏览器，支持前进/后退/刷新。
2. **三步手动定位 + 自动抓取**：
   - **1. 详情页**：开启「点击定位」，点选**书名 / 作者 / 简介**，点击 **抓取简介**。
   - **2. 目录页**：手动翻到目录页，开启「点击定位」，点击任意**一章标题链接**，脚本会自动泛化出覆盖整页同类章节的 CSS 选择器并高亮显示，点击 **抓取全部标题**。
   - **3. 正文页**：手动打开任意一章正文页，开启「点击定位」，点击**正文区域**（可选「下一页」），可先 **预览当前页**，再点击 **批量抓取正文**（后台隐藏 `WKWebView` 队列抓取，兼容 JS 渲染页面）。
3. **规则按域名自动记忆**：同一小说网站下次打开自动回填选择器，也可以手动微调 CSS 选择器。
4. **阅读与导出**：内置章节预览阅读器，支持导出 **TXT** / **JSON**。

## 无需 Mac：用 GitHub Actions 一键编译 `.gnoixplugin`

1. 在 GitHub 上新建一个空仓库（例如 `Gnoix-NovelParserPlugin`）。
2. 将本压缩包解压后的**全部文件**（注意包含隐藏目录 `.github/workflows/build-plugin.yml`）上传/推送到该仓库。
3. 打开仓库的 **Actions** 页面 → 选择 **Build Gnoix Plugin (.gnoixplugin)** → 运行完成。
4. 在运行结果底部的 **Artifacts** 中下载 `NovelParserPlugin.gnoixplugin`，解压即可得到直接导入 Gnoix 的 `.gnoixplugin` 文件。

## 导入前提示

本工程基于 `Gnoix` 仓库开源协议与 `RelocPlugin.gnoixplugin` 的 `apiVersion: 1` 接口（`GnoixModuleRegistrar` / `GnoixModule` / `ModuleRegistry`）编写。如果上游 `GnoixPluginKit` 在后续版本调整了 `GnoixModule` 协议签名或 `PluginKit/` 工程路径，请按 Actions 编译日志中的提示微调 `NovelParserPluginEntry.swift` 或 `build-plugin.yml`。
