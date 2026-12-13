# Archive Desk

从访达打开 ZIP、7z 和 RAR，直接浏览包内文件。常用压缩和解压操作在访达右键菜单中完成。

## 本机试用

1. 将 Archive Desk 放入用户的「应用程序」文件夹并启动。在「系统设置 → 通用 → 登录项与扩展」中启用 Archive Desk 的访达扩展。
2. 在「桌面」或「下载」及其子文件夹中，右键压缩包选择「用 Archive Desk 打开」「解压到当前位置」或「解压到同名文件夹」。
3. 右键普通文件或文件夹可选「用 Archive Desk 压缩为 ZIP」，也可以多选后一起压缩。
4. 其他目录可通过访达的「打开方式 → Archive Desk」或「服务」使用。打开后可以双击进入包内文件夹，或选中文件后点击「解压所选」。

从访达快速压缩和解压时，应用在后台运行。归档浏览窗口打开时显示 Dock 图标，关闭窗口后回到后台。

同名输出会提示换目录或移走已有文件。本版支持读取和解压普通 ZIP、7z、RAR，以及创建 ZIP。应用包使用本机临时签名。

## 构建

你可以在自己的 Mac 上从源码构建并使用 Archive Desk。需要 Rust stable 和 macOS Command Line Tools。

```sh
git clone https://github.com/woaidachengzi/archive-desk.git
cd archive-desk
./scripts/build-macos.sh
```

应用包生成在 `dist/Archive Desk.app`。构建脚本也接受一个可选的输出路径。

Rust 核心位于 `src/`，通过系统 libarchive 读包、用 Rust 的 zip 库创建 ZIP。原生窗口与服务位于 `macos/`，Finder Sync 扩展位于 `macos/FinderExtension/`。扩展把选区通过系统服务交给主应用，归档读写由主应用启动的 Rust 核心执行。
