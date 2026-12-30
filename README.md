# MTP Commander

**English** · [简体中文](#简体中文)

MTP Commander is a native macOS file manager built with SwiftUI and AppKit. Work in one to four panes, compare folders, edit archives, and transfer files between your Mac, remote storage, and mobile devices.

[Quick start](#quick-start) · [Shortcuts](#everyday-tasks) · [Resumable transfers](#resumable-transfers) · [License](#license)

## Quick start

Use Xcode or the Command Line Tools with Swift 5.9 or later. The source targets macOS 14 or later. The native libraries on your build machine may raise the minimum macOS version for the resulting app.

Run these commands from the repository root. The second line installs optional dependencies.

```sh
brew install autoconf automake libtool gettext pkg-config libusb libarchive
brew install libimobiledevice libplist rclone
./build_app.sh
open "dist/MTP Commander.app"
```

- **iOS File Sharing** requires both `libimobiledevice` and `libplist` at build time.
- **Remote storage** requires `rclone` at runtime. Run `rclone config` to set up a remote.

The first build downloads a pinned revision of `libmtp` and verifies its SHA-256 checksum. The build script signs the app locally with an ad hoc signature. The app is not notarized.

## Everyday tasks

The app interface is currently in Simplified Chinese. This guide translates the menu and button names into English.

| Task | How to do it |
| --- | --- |
| Change the layout | Press ⌘1 through ⌘4 to choose the number of panes. Drag a divider to resize the panes. |
| Resize columns | Drag a header divider or double-click it to fit the column on its right. Right-click the header to fit or reset column widths. Each pane remembers its widths, and saved workspaces include them. |
| Sort files | Click a column header to sort by that column. Click again to reverse the order. Right-click a local header for more sort options. In Details view you can also hide the date and size columns. |
| Resize the sidebar | Drag its right edge. Double-click the edge to restore the default width. |
| Maximize or restore | Double-click the window title, click the arrows in the top right, or press ⌃⌘M. The green window button still enters full screen. |
| Switch panes and manage tabs | Tab and ⇧Tab move between panes. ⌘T opens a tab and ⌘W closes it. |
| Navigate and search | ⌘L edits the path, ⌘F filters the current pane, and ⇧⌘F searches subfolders. |
| Show hidden files and refresh | Hidden files are visible by default. Press ⇧⌘. to toggle them in the current tab or ⌘R to refresh. |
| Preview and rename | Press Space to preview or F2 to rename. Select multiple items for batch renaming. |
| Copy, move, or create a folder | F5 copies, F6 moves, and F7 creates a folder. |
| Move to Trash | Press F8 or ⌘⌫. Files deleted on a mobile device bypass the Mac’s Trash. |
| Save favorites and workspaces | ⌘D toggles a favorite. ⇧⌘S saves the workspace. |
| Close and reopen | The red close button leaves the app and background file jobs running. Click the Dock icon or press ⇧⌘O to reopen the main window. Press ⌘Q to quit. |
| Connect to a server | Press ⌘K to connect to a network volume through macOS. |

### Views and preferences

The sidebar, directory tree, and path bar show folder names as they appear on disk. Each tab remembers its view, sort order, folders-first setting, hidden-file visibility, and search options. New tabs inherit these preferences from the current tab. Each layout remembers its divider positions.

By default, the app saves open local paths, the selected tab, the active pane, and expanded directory branches on your Mac. Turn off **Restore tabs at startup** in the **Layout** menu to clear automatically saved paths while keeping view preferences and manually saved workspaces. Search text and file selections clear when you quit. Remote panes reopen at the connection list, and you must unlock vaults again.

Folder sync and disk analysis each remember their own settings and exclude hidden items by default. Toggling hidden files in the browser leaves the scope of sync and cleanup unchanged.

### Files and devices

- **Edit archives.** Right-click an archive and open the archive browser. ZIP, 7z, TAR, TAR.GZ, TAR.BZ2, and TAR.XZ support adding, replacing, and removing files, as well as editing UTF-8 text files up to 4 MiB. Saving keeps the original archive as a `.bak` backup. Rebuilding may change compression or extra metadata.
- **Sync folders.** Open **Tools → Folder Sync** for one-way updates or two-way merges between local or mounted folders. The preview selects only new items by default. You can compare files by content. Before overwriting a file, the app saves the previous version under `.mtp-sync-backups` at the destination. Deletions do not propagate.
- **Analyze disk usage.** Click the storage bar in the sidebar to find large files, old files, caches, and duplicates. Estimates use allocated blocks and count hard links once. Duplicate detection reads files of matching sizes and may trigger downloads of cloud placeholders. Cleanup moves only the files you select and confirm to Trash. Snapshots and clones can affect how much space you recover.
- **Manage encrypted storage.** Open **Tools → Encrypted Cloud Vault** to use [rclone crypt](https://rclone.org/crypt/). Choose a new subdirectory that does not yet exist and back up your passphrase and optional second passphrase. The app saves only metadata such as the remote name and vault location. While unlocked, the rclone subprocess environment contains reversibly encoded credentials. Downloads are plaintext. Processes already running may continue after you lock the vault.

## Resumable transfers

Open the **Task Queue** in the bottom right to pause, resume, or discard a transfer. After an interruption, reopen the app, reconnect the original storage, and resume manually. Keep the temporary files for unfinished transfers. The app checks file state before resuming and stores local paths, remote locations, and required device identifiers in your local Application Support directory.

| Transfer | Requirements and behavior |
| --- | --- |
| Local copy | Files of 32 MiB or more can resume. The app prefers fast clones on the same volume. Press F5 to turn off that preference. |
| Standard remote download | Resuming is available for files of 32 MiB or more when the remote supports range reads and provides stable file metadata. |
| Standard remote upload | Stores a single, complete file that native cloud clients can read. |
| Resumable remote upload | Choose **Upload → Chunked Upload** for regular files larger than 8 MiB. Transfers pause at the end of an 8 MiB chunk. See [Reading chunked files](#reading-chunked-files) for other clients. |
| Android and MTP | Select regular files of at least 32 MiB directly. Resuming requires a stable device identifier. Downloads need partial reads. Uploads also need partial writes and editing support. The app falls back to standard transfers when needed. |
| iPhone and iPad | Connect by cable, unlock the device, and trust the Mac. In **Photos and Videos → Resumable Import**, keep the panel open and use media that supports range reads. **File Sharing** supports resuming in both directions for apps that expose shared documents. |

The iOS developer-app browser uses Xcode’s `devicectl` and requires Developer Mode and container access. Byte-level resume is unavailable for this browser, standard media imports, whole folders, moves, and transfers through the built-in vault. USB support varies by device. Verify a copy before changing or removing the original.

### Reading chunked files

MTP Commander uses [rclone chunker](https://rclone.org/chunker/) to present the chunks as one file. Clients that access the underlying storage directly see an index with the original filename and separate parts whose names include `.mtp_chunk.`. Keep these objects together. Moving, renaming, or deleting individual parts can make the file unreadable.

To read the files through rclone, add the following remote to your rclone configuration. Replace `storage` with the name of your existing remote.

```ini
[commander]
type = chunker
remote = storage:
chunk_size = 8Mi
name_format = *.mtp_chunk.###
transactions = norename
hash_type = none
```

When resuming, the app compares SHA-256 checksums from the storage backend if available. Otherwise, it reads the uploaded chunks back for comparison, which uses download bandwidth. The app publishes the index only after all chunks are complete.

## Resource usage

The app watches visible folders through system events and reuses sorted results when filtering. Sync, duplicate detection, and device file sharing run on demand. Low Power Mode pauses new thumbnail requests and reduces progress updates. No cloud sync service runs continuously in the background.

## License

The app source is available under the [MIT License](LICENSE). Third-party libraries and tools retain their own licenses. See [Third-party notices](THIRD_PARTY.md).

[Back to top](#mtp-commander) · [简体中文](#简体中文)

---

## 简体中文

[English](#mtp-commander) · **简体中文**

MTP Commander 是一款使用 SwiftUI 和 AppKit 构建的原生 macOS 文件管理器。支持一至四栏布局、文件夹对比、压缩包编辑，以及 Mac、远程存储和移动设备之间的文件传输。

[快速开始](#快速开始) · [日常操作](#日常操作) · [断点续传](#断点续传) · [许可](#许可)

### 快速开始

使用 Xcode 或包含 Swift 5.9 及以上版本的命令行工具。源码最低目标为 macOS 14，实际最低系统版本还取决于构建使用的本机库。

```sh
brew install autoconf automake libtool gettext pkg-config libusb libarchive
brew install libimobiledevice libplist rclone
./build_app.sh
open "dist/MTP Commander.app"
```

第二行是可选依赖。构建时检测到 libimobiledevice 和 libplist 才会打包 iOS 文件共享功能。远程连接需要在运行时安装 rclone，并使用 rclone config 添加存储。首次构建会下载固定版本的 libmtp 并检查 SHA-256。构建产物使用本机临时签名，未公证。

### 日常操作

| 操作 | 入口 |
| --- | --- |
| 切换单栏至四栏 | ⌘1 至 ⌘4。拖动分隔线调整比例 |
| 调整列宽 | 拖动表头分隔线，双击适配右侧列。右键表头可自动调整或重置列宽。每个窗格独立记忆，保存工作区也会记录 |
| 列表排序 | 单击列头任意位置切换升降序。右键本地表头可设置排序方式，详细视图还可隐藏日期和大小列 |
| 侧边栏宽度 | 拖动侧边栏右边缘，双击恢复默认宽度 |
| 最大化或还原窗口 | 双击窗口标题、点击右上角的箭头，或按 ⌃⌘M。绿色窗口按钮仍可进入全屏 |
| 切换活动栏和标签 | Tab、⇧Tab。⌘T 新建标签，⌘W 关闭 |
| 输入路径、筛选、递归查找 | ⌘L、⌘F、⇧⌘F |
| 显示隐藏文件、刷新 | 默认显示隐藏文件。⇧⌘. 切换当前标签，⌘R 刷新 |
| 预览、重命名 | 空格、F2。多选后支持批量重命名 |
| 复制、移动、新建目录 | F5、F6、F7 |
| 移到废纸篓 | F8 或 ⌘⌫。设备上的删除没有本地废纸篓 |
| 收藏和保存工作区 | ⌘D、⇧⌘S |
| 关闭与重开 | 点击红色关闭按钮时应用继续运行，后台文件任务会继续。点 Dock 图标或按 ⇧⌘O 重开主窗口，⌘Q 退出 |
| 网络卷 | ⌘K 由 macOS 连接服务器 |

#### 视图与偏好

侧边栏、目录树和路径栏显示磁盘上的目录原名。每个标签分别记住视图、排序、文件夹优先、隐藏文件和搜索方式。新标签继承当前标签的设置。每种布局分别保存分隔线的位置。

默认在本机记住打开的本地路径、当前标签、活动窗格和目录树展开状态。在“布局”菜单关闭“启动时恢复标签页”会清除自动记录的路径，保留视图偏好和手动保存的工作区。退出后，搜索词和文件选择不会恢复。远程窗格重新打开时显示连接列表，保险库需重新解锁。

同步与磁盘分析分别记住“含隐藏项”等选项，首次使用默认不包含隐藏项。浏览器里的显示开关不改变同步或清理范围。

#### 文件与设备

- 在压缩包的右键菜单打开浏览器。ZIP、7z、TAR 和 TAR.GZ、TAR.BZ2、TAR.XZ 支持添加、替换、移除文件以及编辑不超过 4 MiB 的 UTF-8 文本。回写时保留原包的 `.bak` 备份。重建可能改变压缩方式或附加元数据。
- “工具 → 文件夹同步”可对本地或挂载目录做单向更新、双向合并。预览默认仅勾选新增项，支持按内容比较。同路径覆盖前会把旧版本保留到目标的 `.mtp-sync-backups` 子目录。删除不会同步到另一侧。
- 点击侧栏容量条查看目录占用、大文件、长期未改文件、缓存和重复副本。占用按已分配块估算，硬链接只计一次。查重按需读取同大小文件，可能触发云端占位文件下载。清理只将确认选择的文件移入废纸篓。快照和克隆会影响实际可释放空间。
- “工具 → 云端加密保险库”使用 [rclone crypt](https://rclone.org/crypt/)。为新库指定尚不存在的子目录，备份好口令和可选第二口令。仅保存连接名和库位置等元数据，解锁期间 rclone 子进程环境中含可逆编码的凭据。下载的文件为明文。锁定后已启动的进程可能继续执行。

### 断点续传

右下角“任务队列”提供暂停、继续和丢弃。中断后重启应用，连接原存储并手动继续。记录包含本地路径、远程位置和必要的设备标识，保存在本机应用支持目录中。续传时会验证文件状态。请保留未完成任务的暂存文件。

| 路径 | 行为 |
| --- | --- |
| 本地复制 | 32 MiB 起。默认优先使用同卷快速克隆，F5 可以取消优先克隆 |
| 普通远程下载 | 32 MiB 起，需后端支持范围读取和稳定的文件元数据 |
| 普通远程上传 | 存储为独立的完整文件，兼容原生云盘客户端 |
| 可续传远程上传 | “上传 → 分块上传”，仅限大于 8 MiB 的普通文件。按 8 MiB 分块，在完整块边界暂停。下文列出其他客户端的读取方式 |
| Android / MTP | 直接选择 32 MiB 及以上普通文件。需要稳定设备标识，下载使用局部读取，上传还需局部写入和编辑能力。能力不足时使用普通传输 |
| iPhone 和 iPad | 数据线连接、解锁并信任电脑。“照片与视频 → 续传导入”支持设备允许范围读取的媒体，使用期间保持面板打开。“文件共享”使用已启用共享的应用文档，支持双向续传 |

iOS 开发应用入口使用 Xcode 的 devicectl，受开发者模式和容器授权限制。该入口、普通媒体导入、整目录、移动和内置保险库传输不支持按字节续传。不同手机的 USB 接口行为有差异，首次使用建议先验证副本再处理原件。

#### 分块存储互操作

文管通过 [rclone chunker](https://rclone.org/chunker/) 将分块显示为单个文件。实际存储由同名索引和带 `.mtp_chunk.` 后缀的分块组成。其他客户端直接读取原始存储时看见的是索引和分块。请勿单独移动、重命名或删除它们。要在 rclone 中读取，可添加下列连接，将 storage 改为已有连接名。

```ini
[commander]
type = chunker
remote = storage:
chunk_size = 8Mi
name_format = *.mtp_chunk.###
transactions = norename
hash_type = none
```

恢复时优先比较后端 SHA-256。若存储不提供该校验值，应用会读回已上传分块进行比对，可能产生下载流量。未完成的索引不会作为完整文件发布。

### 资源使用

文件夹变化由系统事件触发。只监听可见目录，筛选复用排序结果。同步、查重和设备文件共享按需启动，低电量模式下暂停新缩略图请求并减少进度更新。应用不运行常驻的云端同步服务。

### 许可

应用源码采用 [MIT](LICENSE)。第三方库及工具保留各自的许可证，详见 [第三方组件](THIRD_PARTY.md)。

[English](#mtp-commander) · [返回中文版顶部](#简体中文)
