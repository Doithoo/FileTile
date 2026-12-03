<p align="center"><img src="docs/images/filetile.png" width="80" height="80" alt=""></p>
<h1 align="center">Filetile</h1>
<p align="center"><strong>A free, open-source multi-pane file manager for macOS, built with SwiftUI and AppKit.</strong><br>Keep the files you’re sorting on the left and their destination on the right.</p>
<p align="center"><strong><a href="https://github.com/Doithoo/Filetile/releases/latest/download/Filetile-arm64.dmg">Download for Mac (DMG)</a></strong> · <a href="https://doithoo.github.io/Filetile/">Website</a> · <a href="docs/GUIDE.md">User guide</a> · <a href="README.zh-CN.md">简体中文</a></p>
<p align="center"><sub>macOS 26+ · Apple silicon · MIT</sub></p>

![Filetile with two panes: the Field Guide tab shows an expanded Manuscript folder beside a separate Delivery folder.](docs/images/workspace-en.png)

## Work across folders in one window

- **Keep both ends in view.** Split a pane horizontally or vertically and give each pane its own tabs. A window supports up to 16 panes and restores your layout next time.
- **Look inside without leaving.** Expand a folder inline, or press Space on a folder or ZIP archive to preview its contents.
- **Finish a batch in place.** Drag files between folders, rename a set of photos, or compare two directories before syncing them.

[All file operations and supported formats](docs/GUIDE.md) · [Release notes](https://github.com/Doithoo/Filetile/releases)

## Install on macOS

The published app requires **macOS 26 or later** and a **Mac with Apple silicon**. There is no Intel download. The interface and built-in help are available in English and Simplified Chinese.

1. [Download the disk image (DMG)](https://github.com/Doithoo/Filetile/releases/latest/download/Filetile-arm64.dmg) and double-click it to open it in Finder.
2. Drag **Filetile** onto **Applications** in the same window. After the copy finishes, eject the disk image and open Filetile from Applications.
3. If macOS cannot verify the developer on first launch and you trust the copy downloaded from this project, go to **System Settings → Privacy & Security → Security → Open Anyway**, then confirm. Skip this step if Filetile opens normally.

To change the interface language, open **Settings → General → Interface language**, choose a language, then quit and reopen the app.

Already using an earlier version? Use **Check for Updates…** in your existing app to move to Filetile with your settings intact.

For subsequent releases, choose **Filetile → Check for Updates…**, or enable **Settings → Updates → Automatically check for and install updates**. Sparkle verifies the signed update feed and download. Automatic updates install when you quit; you don’t have to replace the app by hand.

[First launch, privacy and folder access](docs/GUIDE.md#first-launch-and-folder-access)

## Build from source

On a Mac with Python 3 and Xcode 26 or later selected as the active developer directory (including the Swift toolchain, macOS SDK and icon compiler), run:

```sh
git clone https://github.com/Doithoo/Filetile.git
cd Filetile
FILETILE_ADHOC_BUILD=1 python3 scripts/build.py
open ".build/pro/Filetile.app"
```

The build script downloads and verifies a pinned Sparkle dependency on its first run. The command above signs a development copy locally; it does not require the maintainer’s certificate. The development app uses the same preferences domain as the installed release. To run the regression suite with temporary fixtures instead, use `python3 scripts/build.py --test`.

See the [development guide (Chinese)](docs/DEVELOPMENT.md) for SDK selection and Xcode instructions, or the [release guide (English)](docs/UPDATES.md) for signing and distribution. See the [stability assessment and release criteria](docs/STABILITY.md) for performance measurements and remaining validation.

## Contributing and license

[Open an issue](https://github.com/Doithoo/Filetile/issues) for a reproducible bug or a feature proposal. For a bug, include the app and macOS versions, steps to reproduce, and what you expected. For a code change, target **Doithoo/Filetile** and describe how you tested it.

Filetile is independently maintained by **Doithoo**, based on [Filetor](https://github.com/davidpraznik/Filetor) by **David Praznik**, creator of the upstream project and its original icon. Filetile uses its own icon. Filetile is distributed under the [MIT License](LICENSE). Sparkle and optional libwebp retain their own licenses.

Filetile bundles the standalone 7-Zip executable by Igor Pavlov for encrypted copies. [License notices](Filetile/SevenZip.bundle/Contents/Resources/LICENSE.txt) · [Matching upstream source](https://github.com/ip7z/7zip/releases/tag/26.06).
