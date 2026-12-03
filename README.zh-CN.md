<p align="center"><img src="docs/images/filetile.png" width="80" height="80" alt=""></p>
<h1 align="center">Filetile · 文件格</h1>
<p align="center"><strong>免费开源的 macOS 多窗格文件管理器，使用 SwiftUI 和 AppKit 构建。</strong><br>把要整理的文件放在左边，把目标文件夹放在右边。</p>
<p align="center"><strong><a href="https://github.com/Doithoo/Filetile/releases/latest/download/Filetile-arm64.dmg">下载 Mac 版（DMG）</a></strong> · <a href="https://doithoo.github.io/Filetile/zh/">产品主页</a> · <a href="docs/GUIDE.zh-CN.md">使用指南</a> · <a href="README.md">English</a></p>
<p align="center"><sub>macOS 26+ · Apple silicon · MIT</sub></p>

![Filetile 中文界面：左侧窗格的 Field Guide 标签页展开了 Manuscript 文件夹，右侧窗格独立显示 Delivery 目录。](docs/images/workspace-zh-Hans.png)

## 在一个窗口里整理文件

- **并排对照。** 把当前窗格向左、右或上、下分割，每个窗格都可以保留自己的标签页。一个窗口最多 16 个窗格，下次打开时会恢复布局。
- **原地展开。** 点击文件夹旁的小三角就能看到下一层；选中文件夹或 ZIP 后按空格即可预览。
- **从挑选到交付。** 在两个目录之间拖放文件，成批重命名照片，或在同步前先比较两个文件夹。

[完整操作和支持格式](docs/GUIDE.zh-CN.md) · [版本记录](https://github.com/Doithoo/Filetile/releases)

## 安装与更新

发布版适用于搭载 **Apple 芯片**、运行 **macOS 26 或更高版本**的 Mac，目前不提供 Intel 安装包。应用界面和内置帮助均支持简体中文和英文。

1. [下载 DMG 安装包](https://github.com/Doithoo/Filetile/releases/latest/download/Filetile-arm64.dmg)，双击后会在 Finder 中打开。
2. 将 **Filetile** 拖到同一窗口里的 **Applications（应用程序）**。复制完成后推出磁盘映像，再从“应用程序”打开 Filetile。
3. 首次打开时，如果 macOS 提示无法验证开发者，且你确认下载自本项目并信任它，请到**系统设置 → 隐私与安全性 → 安全性 → 仍要打开**，再按提示确认。能直接打开就跳过这一步。

应用默认跟随系统语言；若要切换，进入**设置 → 通用 → 界面语言**，选择后退出并重新打开应用。

如果你已安装早期版本，直接在旧版中选择**检查更新…** 即可升级到 Filetile 并保留设置。

以后可从 **Filetile → 检查更新…** 手动升级，也可在**设置 → 更新**中开启**自动检查并安装更新**。Sparkle 会验证更新清单和安装包的签名。自动更新在退出应用时安装，无需手动覆盖旧版。

[首次打开、隐私与文件夹权限](docs/GUIDE.zh-CN.md#首次打开与文件夹权限)

## 从源码构建

在安装了 Python 3 并已选择 Xcode 26 或更新版本作为开发工具目录（含 Swift 工具链、macOS SDK 和图标编译器） 的 Mac 上运行：

```sh
git clone https://github.com/Doithoo/Filetile.git
cd Filetile
FILETILE_ADHOC_BUILD=1 python3 scripts/build.py
open ".build/pro/Filetile.app"
```

首次构建会下载固定版本的 Sparkle 并校验完整性。上述命令对开发副本进行本地临时签名，不需要维护者的证书。开发副本与已安装的发布版共用偏好设置；若只想用临时测试文件运行回归检查，可执行 `python3 scripts/build.py --test`。

SDK 选择和 Xcode 操作请见[开发与验证指南](docs/DEVELOPMENT.md)；签名与发布步骤见[发布指南（英文）](docs/UPDATES.md)。性能实测、当前限制及 1.0 验收条件见[稳定性评估](docs/STABILITY.md)。

## 参与项目与许可证

欢迎在[本仓库的 Issues](https://github.com/Doithoo/Filetile/issues) 报告可复现的问题或提出功能建议。反馈问题时，请附上应用和 macOS 版本、复现步骤，以及你期望看到的结果。提交代码改动时，请以 **Doithoo/Filetile** 为目标仓库，并说明验证方式。

Filetile 由 **Doithoo** 独立维护，基于 **David Praznik** 的 [Filetor](https://github.com/davidpraznik/Filetor) 开发，上游原图标也出自 David Praznik。Filetile 使用自己的新图标。项目采用 [MIT 许可证](LICENSE)；Sparkle 和可选的 libwebp 保留各自的许可证。

加密副本使用内置的独立 7-Zip 程序（作者 Igor Pavlov）。[许可证声明](Filetile/SevenZip.bundle/Contents/Resources/LICENSE.txt) · [对应版本源码](https://github.com/ip7z/7zip/releases/tag/26.06)。
