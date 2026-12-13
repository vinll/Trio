# 应用音量 (VolumeMixer)

macOS 菜单栏小工具，为每个应用单独调节音量（0–150%）或静音。需要 macOS 14.2 及以上。

## 安装

### 方式一：下载安装包（推荐）

1. 在 [Releases 页面](https://github.com/vinll/VolumeMixer/releases/latest) 下载 `VolumeMixer.zip`，解压后把 `VolumeMixer.app` 拖进“应用程序”文件夹。
2. 安装包没有经过 Apple 公证，第一次打开会被系统拦下。在终端运行下面这行，解除系统的“下载自网络”标记：

   ```bash
   xattr -dr com.apple.quarantine /Applications/VolumeMixer.app
   ```

   也可以在访达里右键应用，选“打开”。

### 方式二：从源码构建

需要先装 Xcode 命令行工具（`xcode-select --install`）：

```bash
git clone https://github.com/vinll/VolumeMixer.git
cd VolumeMixer
./build.sh
ditto build/VolumeMixer.app /Applications/VolumeMixer.app
open /Applications/VolumeMixer.app
```

修改图标后，先重新生成图标文件：

```bash
swift tools/make_icon.swift /tmp/AppIcon.iconset && iconutil -c icns /tmp/AppIcon.iconset -o Resources/AppIcon.icns
```

首次调节某个应用时，系统会请求“系统音频录制”权限，必须允许，否则被调节的应用会变成无声。

诊断：`build/VolumeMixer.app/Contents/MacOS/VolumeMixer --list` 会列出检测到的音频进程，以及它们归属的应用。

## 隐私

- 应用运行在 App Sandbox（应用沙盒）中，并且没有任何网络权限（`Resources/VolumeMixer.entitlements` 里没有 `network.client` 和 `network.server`），所有联网操作都会被系统拒绝。
- 代码里也没有任何联网逻辑。音频只在内存里实时处理，不录制、不保存。
- 设置保存在沙盒目录：`~/Library/Containers/app.volumemixer.VolumeMixer/`。

## 原理

对每个被调节的应用：

1. 用 `CATapDescription` 和 `AudioHardwareCreateProcessTap` 截取它所有进程的音频，模式为 `mutedWhenTapped`：只在截取期间让原声静音，本工具退出或崩溃后原声自动恢复。
2. 创建一个私有聚合设备，把当前输出设备和这个截取源放在一起。
3. 在 IOProc 里把截取到的音频乘以增益，再写到输出设备。增益在每个缓冲区内平滑过渡，避免爆音。

辅助进程（浏览器渲染进程、WebKit GPU 进程等）通过“责任进程”归到它所属的主应用。切换输出设备时会自动重建截取。设置按 bundle id 保存，下次启动自动生效。

## 文件

- `Sources/VolumeMixer/ProcessTap.swift`：截取、聚合设备和实时渲染
- `Sources/VolumeMixer/Mixer.swift`：应用列表、设置持久化、截取的生命周期
- `Sources/VolumeMixer/AppIdentity.swift`：把进程归到对应的应用
- `Sources/VolumeMixer/MixerView.swift`：菜单栏界面
