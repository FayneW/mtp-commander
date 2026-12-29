# MTP Commander

A native macOS file manager built with SwiftUI and AppKit. Work across one to four panes, compare folders, edit archives and transfer files between your Mac, remote storage and mobile devices.

## 快速开始

使用 Xcode 或包含 Swift 5.9 及以上版本的命令行工具。源码最低目标为 macOS 14，实际最低系统版本还取决于构建使用的本机库。

    brew install autoconf automake libtool gettext pkg-config libusb libarchive
    brew install libimobiledevice libplist rclone
    ./build_app.sh
    open "dist/MTP Commander.app"

第二行是可选依赖。构建时检测到 libimobiledevice 和 libplist 才会打包 iOS 文件共享功能。远程连接需要在运行时安装 rclone，并使用 rclone config 添加存储。首次构建会下载固定版本的 libmtp 并检查 SHA-256。构建产物使用本机临时签名，未公证。

## 日常操作

| 操作 | 入口 |
| --- | --- |
| 切换单栏至四栏 | ⌘1 至 ⌘4。拖动分隔线调整比例 |
| 最大化或还原窗口 | 双击窗口标题、点击右上角的箭头，或按 ⌃⌘M。绿色窗口按钮仍可进入全屏 |
| 切换活动栏和标签 | Tab、⇧Tab。⌘T 新建标签，⌘W 关闭 |
| 输入路径、筛选、递归查找 | ⌘L、⌘F、⇧⌘F |
| 显示隐藏文件、刷新 | ⇧⌘.、⌘R |
| 预览、重命名 | 空格、F2。多选后支持批量重命名 |
| 复制、移动、新建目录 | F5、F6、F7 |
| 移到废纸篓 | F8 或 ⌘⌫。设备上的删除没有本地废纸篓 |
| 收藏和保存工作区 | ⌘D、⇧⌘S |
| 网络卷 | ⌘K 由 macOS 连接服务器 |

- 在压缩包的右键菜单打开浏览器。ZIP、7z、TAR 和 TAR.GZ、TAR.BZ2、TAR.XZ 支持添加、替换、移除文件以及编辑不超过 4 MiB 的 UTF-8 文本。回写时保留原包的 .bak 备份。重建可能改变压缩方式或附加元数据。
- “工具 → 文件夹同步”可对本地或挂载目录做单向更新、双向合并。预览默认仅勾选新增项，支持按内容比较。同路径覆盖前会把旧版本保留到目标的 .mtp-sync-backups 子目录。删除不会同步到另一侧。
- 点击侧栏容量条查看目录占用、大文件、长期未改文件、缓存和重复副本。占用按已分配块估算，硬链接只计一次。查重按需读取同大小文件，可能触发云端占位文件下载。清理只将确认选择的文件移入废纸篓。快照和克隆会影响实际可释放空间。
- “工具 → 云端加密保险库”使用 [rclone crypt](https://rclone.org/crypt/)。为新库指定尚不存在的子目录，备份好口令和可选第二口令。仅保存连接名和库位置等元数据，解锁期间 rclone 子进程环境中含可逆编码的凭据。下载的文件为明文。锁定后已启动的进程可能继续执行。

## 断点续传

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

### 分块存储互操作

文管通过 [rclone chunker](https://rclone.org/chunker/) 将分块显示为单个文件。实际存储由同名索引和带 .mtp_chunk. 后缀的分块组成。其他客户端直接读取原始存储时看见的是索引和分块。请勿单独移动、重命名或删除它们。要在 rclone 中读取，可添加下列连接，将 storage 改为已有连接名。

    [commander]
    type = chunker
    remote = storage:
    chunk_size = 8Mi
    name_format = *.mtp_chunk.###
    transactions = norename
    hash_type = none

恢复时优先比较后端 SHA-256。若存储不提供该校验值，应用会读回已上传分块进行比对，可能产生下载流量。未完成的索引不会作为完整文件发布。

## 资源使用

文件夹变化由系统事件触发。只监听可见目录，筛选复用排序结果。同步、查重和设备文件共享按需启动，低电量模式下暂停新缩略图请求并减少进度更新。应用不运行常驻的云端同步服务。

## 许可

应用源码采用 [MIT](LICENSE)。第三方库及工具保留各自的许可证，详见 [第三方组件](THIRD_PARTY.md)。
