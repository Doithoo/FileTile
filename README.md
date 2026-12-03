<img src="docs/images/filetile.png" width="72" height="72" alt="">

# Filetile

**English** · [简体中文](README.zh-CN.md)

Filetile is a native macOS file manager for working in several folders at once. Keep source files in one pane and a destination in another, expand a folder without losing your place, and press Space to see what’s inside a file or ZIP archive. The interface is built with SwiftUI and AppKit.

**[Download for Mac (Apple silicon · DMG)](https://github.com/Doithoo/Filetile/releases/latest/download/Filetile-arm64.dmg)** · [Release notes](https://github.com/Doithoo/Filetile/releases) · [Report an issue](https://github.com/Doithoo/Filetile/issues)

![Filetile with two panes: the Field Guide tab shows an expanded Manuscript folder beside a separate Delivery folder.](docs/images/workspace-en.png)

## Install on macOS

The published app requires **macOS 26 or later** and a **Mac with Apple silicon**. There is no Intel download. The interface and built-in help are available in English and Simplified Chinese.

1. [Download the disk image (DMG)](https://github.com/Doithoo/Filetile/releases/latest/download/Filetile-arm64.dmg) and double-click it to open it in Finder.
2. Drag **Filetile** onto **Applications** in the same window. After the copy finishes, eject the disk image and open Filetile from Applications.
3. If macOS cannot verify the developer on first launch and you trust the copy downloaded from this project, go to **System Settings → Privacy & Security → Security → Open Anyway**, then confirm. Skip this step if Filetile opens normally.

To change the interface language, open **Settings → General → Interface language**, choose a language, then quit and reopen the app.

Already using an earlier version? Use **Check for Updates…** in your existing app to move to Filetile with your settings intact.

For subsequent releases, choose **Filetile → Check for Updates…**, or enable **Settings → Updates → Automatically check for and install updates**. Sparkle verifies the signed update feed and download. Automatic updates install when you quit; you don’t have to replace the app by hand.

## Try a two-pane workflow

| What you want to do | How to do it |
| --- | --- |
| See a folder and its contents together | In **List View**, click the triangle beside a folder. Use **View → Expand All Folders** to open the tree in the active pane. |
| Put another folder alongside it | Right-click empty space and choose **Split Vertically (Left / Right)**. Choose **Split Horizontally (Top / Bottom)** to stack panes instead. Each pane has its own tabs. |
| Rearrange your workspace | Drag the grip at the start of a tab bar. Drop in another pane’s center to swap, or at its edge to move there. Closing a pane’s last tab closes that pane. |
| Go to a path or find a file | Click the blank area of the path bar to edit the full path; Tab completes a suggestion. The magnifying glass searches by name, kind, extension, date and size, optionally including subfolders. |
| Inspect an item without opening it | Select it and press **Space**. Press Space again to close. For details that stay visible as you browse, use the information panel button at the right edge of the toolbar. |

A window supports up to 16 panes. Tabs, folder locations and split proportions restore across launches. Open a separate window with **⌘N** or another tab in the current pane with **⌘T**.

## File operations and format support

| Tool | What it does |
| --- | --- |
| Drag files into folders | Drag within the same volume to move, or onto a different volume to copy. Hold Option to copy or Command to move when the source allows it. |
| Organize files | Copy, cut, paste, move to a chosen folder, batch rename or create a text file from the context menu. Right-click an item or empty space and choose **Undo** to reverse the window’s last undoable file operation. Click **Recents** in the sidebar to browse recently opened files and folders in the active pane, in list or icon view. The sidebar also provides favorites, mounted volumes and Trash. Choose **New Tag…** to create a named tag without selecting a file. **All Tags** lists the seven standard tags and named tags created or encountered in Filetile, including tags hidden from the sidebar. It also discovers tags on files indexed locally by Spotlight. |
| Encrypted copies | Right-click files or folders and choose **Create Encrypted Copy…**. The portable 7z archive protects contents and internal names; its own name is public. Double-click inside Filetile to decrypt beside it, or choose another folder. Existing files are kept. For daily editing or full Mac metadata, use a vault instead. |
| Encrypted vaults | Choose **File → New Vault…** to create a password-protected sparse bundle on a local or external disk. Open it from the sidebar and lock it across all windows from the path bar. Lost passwords cannot be recovered. |
| Network shares | Choose **Shared → Connect to Server**. Mount SMB, WebDAV (HTTPS or HTTP), NFS or read-only FTP, then browse the share in the current pane or under **Devices**. Paste a full address or choose a type and enter a host and path. SFTP opens a registered external client; it does not mount a volume. |
| Batch rename | Select multiple items and choose **Rename…**. Use **+** to combine the original name, parent folder, date or counter; optionally apply find and replace and change letter case. For example, use `Photo-[C]`, keep `[E]` and set the counter to three digits to preview names such as `Photo-001.jpg`. Undo restores the entire batch. |
| Add to an existing archive | In list or icon view, drop files and folders onto a ZIP, 7z, TAR.GZ, TAR.XZ or TAR to add them at the archive root. Originals remain in place. A name conflict stops the whole batch. A successful drop plays the file transfer sound once. |
| Remove from an archive | After a mistaken drop, press **⌘Z** to undo the whole batch. To remove specific files or folders instead, right-click one supported archive, choose **Manage Archive Contents…**, select entries and choose **Remove from Archive…**. Removal can also be undone during the session. |
| Compare and synchronize | Compare visible regular files by relative path, size and modification date. Review the proposed copy direction before syncing; a two-way sync is one undo step. Hidden files, package contents and empty folders are excluded. This is not a content-verified backup. |
| Crop and resize | Right-click one image and choose **Crop and Resize…**. Drag the corners, choose an aspect ratio or set the output dimensions. **Save Copy** writes a sibling file and keeps the original. |
| Convert images | Right-click images and choose **Convert To → format** to save copies beside the originals. Output formats include PNG, JPEG, HEIC, WebP, AVIF, TIFF, GIF and BMP when their encoders are available. Animated and multipage inputs export as a single still. |
| Preview | Built-in previews cover folders, ZIP listings, common text and source files, Markdown, JSON and property lists. Images, PDFs and other supported media use macOS Quick Look. A ZIP preview lists entries without extracting them. |
| Compress and extract | Choose **Compress To → ZIP, 7z, TAR.GZ, TAR.XZ or TAR** to create one archive beside the selected items, including rows inside an expanded folder. If items come from different folders, choose where to save it. Choose **Extract → Extract Here** to unpack directly beside each archive, or **Extract to Folder…** to pick one destination. Internal folders are preserved; colliding items receive a numbered name. Extract these formats, bzip2-compressed TARs and individual gzip or bzip2 files. For other encrypted formats, RAR or split archives, use **Open With** to choose a compatible installed app, or **Other…** to select one manually. |

For more tools, including duplicate detection, saved searches and image conversion, open **Help → Filetile Help**. The guide and keyboard shortcut reference work offline.

## First launch and folder access

**Why might macOS block the first launch?** Filetile uses the maintainer’s signing certificate and is not Developer ID signed or notarized by Apple. The **Open Anyway** exception applies to this app and appears after you try to open it. If the alert says the app is damaged or will damage your computer, do not override it. See [Apple’s guidance](https://support.apple.com/en-us/102445).

**Trash or a protected folder won’t open.** In **Filetile → Settings → Folder Access**, use **Reveal Current App** to identify the installed copy. If the location requires Full Disk Access, add that copy in **System Settings → Privacy & Security → Full Disk Access**, then quit and reopen Filetile. macOS controls these permissions.

File operations run locally. Update checks contact GitHub; the updater does not upload file contents or send a system profile. **Help → Report an Issue…** opens an editable GitHub draft with app and macOS versions. Nothing is submitted until you send it.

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
