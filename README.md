# Trio

macOS 菜单栏小工具，需要 macOS 14.2 及以上，安装包适用于 Apple 芯片。三个功能合在一个图标里：

- **系统监控**：处理器、图形、内存、温度与风扇、能耗、硬盘、网络，附两分钟曲线和占用最多的应用
- **应用音量**：为每个应用单独调节音量（0–150%）或静音；点设备名可以切换播放声音的设备
- **WeSnap 截图**：按 `⌃⌘A` 截屏，支持窗口吸附、标注、马赛克、文字识别、钉在屏幕上

左键点图标打开面板（默认是应用音量），右键点图标打开快捷菜单。快捷菜单里的“延时截屏”会倒数几秒再截屏，适合截菜单等一点就消失的内容。

界面支持简体中文和英文，默认跟随系统，可以在设置里固定。

内部标识仍是 `app.volumemixer.VolumeMixer`，改名前的设置和权限因此继续有效。

## 安装

### 方式一：下载安装包（推荐）

1. 在 [Releases 页面](https://github.com/vinll/VolumeMixer/releases/latest) 下载 `Trio.zip`，解压后把 `Trio.app` 拖进“应用程序”文件夹。
2. 安装包没有经过 Apple 公证，第一次打开会被系统拦下。在终端运行下面这行，解除系统的“下载自网络”标记：

   ```bash
   xattr -dr com.apple.quarantine /Applications/Trio.app
   ```

   也可以在访达里右键应用，选“打开”。

### 方式二：从源码构建

需要先装 Xcode 命令行工具（`xcode-select --install`）：

```bash
git clone https://github.com/vinll/VolumeMixer.git
cd VolumeMixer
./build.sh
ditto build/Trio.app /Applications/Trio.app
open /Applications/Trio.app
```

## 权限

- **系统音频录制**：第一次调节某个应用的音量时请求。不允许的话，被调节的应用会变成无声。
- **录屏**：第一次截图时请求，允许后需要重启本应用。
- 权限和签名绑定。`build.sh` 会使用登录钥匙串里名为 `VolumeMixer Local Signing` 的自签名代码签名证书，更新后权限继续有效。没有这个证书时改用临时签名，每次更新后都要重新授权。
- 如果设置里已经打开录屏却仍然不能用，说明授权还绑在旧签名上，关掉再打开没有用。运行 `tccutil reset ScreenCapture app.volumemixer.VolumeMixer`，再重新截图并允许。

## 隐私

- 应用运行在 App Sandbox（应用沙盒）中，并且没有任何网络权限（`Resources/VolumeMixer.entitlements` 里没有 `network.client` 和 `network.server`），所有联网操作都会被系统拒绝。
- 截图和文字识别只在本机处理。截图只写到剪贴板或你选的文件夹；不选的话是“下载”文件夹。
- 音频只在内存里实时处理，不录制、不保存。沙盒同时禁止使用麦克风和摄像头。
- 设置和性能日志保存在沙盒目录：`~/Library/Containers/app.volumemixer.VolumeMixer/`。

## 监控数据的限制

- 不使用管理员权限，所以“占用最多的应用”不含系统自己的进程；总占用率是包含的。
- 应用的处理器占用按整台机器的百分比显示（活动监视器按单个核心算，数字会更大）。
- 按应用统计网络流量需要网络权限，因此只显示整机网速。
- 部分芯片和系统版本不提供处理器单独的功耗，这时不显示这一项。

## 诊断命令

在 `build/Trio.app/Contents/MacOS/Trio` 后面加：

- `--stats`：打印一次全部监控数据
- `--list`：列出音频进程和它们归属的应用
- `--test-output`：列出播放设备；没有应用在播放时，切换到另一个设备再切回来
- `--test-output-menu`：模拟在别的应用处于前台时点击设备名，检查菜单会不会自己关掉
- `--test-menubar`、`--test-popup`、`--test-first-drag`、`--test-ocr`：检查菜单栏读数宽度、弹窗大小、截图第一次拖动、文字识别
- `--snapshot 输出.png [--tab monitor|volume|settings] [--expand cpu] [--dark] [--en|--zh]`：把界面渲染成图片（只能写到沙盒目录或“下载”文件夹）

## 音量调节的原理

对每个被调节的应用：

1. 用 `CATapDescription` 和 `AudioHardwareCreateProcessTap` 截取它所有进程的音频，模式为 `mutedWhenTapped`：只在截取期间让原声静音，本工具退出或崩溃后原声自动恢复。
2. 创建一个私有聚合设备，把当前输出设备和这个截取源放在一起。
3. 在 IOProc 里把截取到的音频乘以增益，再写到输出设备。增益在每个缓冲区内平滑过渡，避免爆音。

辅助进程（浏览器渲染进程、WebKit GPU 进程等）通过“责任进程”归到它所属的主应用。切换输出设备时会自动重建截取。设置按 bundle id 保存，下次启动自动生效。

## 图标

图标源文件是 `design/AppIcon.icon`，用 Xcode 自带的 Icon Composer 编辑，然后运行 `tools/make_icon.sh`。

## 代码结构

- `Sources/VolumeMixer/App`：入口、菜单栏图标、面板、设置、诊断命令
- `Sources/VolumeMixer/Volume`：音量调节
- `Sources/VolumeMixer/Monitor`：系统监控
- `Sources/VolumeMixer/Snap`：截图
