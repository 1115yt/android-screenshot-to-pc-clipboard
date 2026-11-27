# Android Screenshot to PC Clipboard

> **零手机端 App · 零弹窗确认 · 无线/有线自适应 · 落盘后 0.5 秒进入 Windows 剪贴板**

在 Android 手机上随手截屏，无需打开任何 App、无需点击分享确认，电脑端静默拉取并直接写入系统剪贴板，听到提示音后直接 `Ctrl + V` 粘贴，同时自动在本地目录滚动留底（默认保留最近 100 张）。

---

## 一、设计思路（为什么做这个工具）

跨设备传手机截图到 Windows 电脑，现有方案各有明显痛点：

| 方案 | 实测痛点 |
| :--- | :--- |
| 厂商互联套件（如小米互联服务 2.0） | 磁盘占用 **~2.07 GB**，后台常驻服务多，且部分电脑硬件/网卡受限 |
| Google Quick Share | 国行 ROM 默认屏蔽入口，即使安装 GMS 也难以正常唤起 |
| 第三方局域网传图 App | 手机端需要安装并保活 App，每次传图仍需手动点击“分享” |
| 微信/QQ 文件传输助手 | 步骤繁琐（截屏 → 打开聊天 → 选图 → 发送 → 电脑复制），且默认压缩画质 |

**核心思路**：利用 Android 自带的 `adbd`（开启无线 TCP 5555 端口后，整夜息屏不断联、电脑重启自动重连）+ Windows 原生 PowerShell（.NET `System.Windows.Forms.Clipboard`），实现：
1. **手机端零安装**：不装任何第三方 App，仅利用系统自带 `adbd` + 一个轻量级 `sh` 循环。
2. **电脑端极简静默**：纯脚本（< 20 KB），通过 `wscript.exe` 无黑框后台运行，开机自启。
3. **直达剪贴板**：跳过“找文件 → 打开 → 复制”的步骤，截屏即 `Ctrl + V`。

---

## 二、核心技术方法与关键踩坑

### 1. 绕过 Android FUSE 的 `inotify` 失效问题
- **踩坑**：Android 11+ 的 `/storage/emulated` 通过 `/dev/fuse` 挂载，在非 Root 的 ADB shell 中使用 `inotifyd` 监听 `/sdcard/DCIM/Screenshots`，**无法收到跨进程 MediaStore 的截屏写入事件**。
- **解法**：在单条常驻 `adb shell` 会话内，以 `0.2s` 间隔对截图目录执行 **O(1) 复杂度的目录 `mtime` 检测**（`stat -c %y`）。只有目录修改时间发生变化时，才进一步查找最新文件；平时几乎零 CPU 消耗，且避免了每次轮询重新建立 ADB 进程的高额开销。

### 2. 大目录检索提速：文件名排序替代 `ls -1t`
- **踩坑**：当截图目录积累了数百张以上历史图片时，使用 `ls -1t` 按修改时间排序会让 FUSE 对目录内所有文件逐一执行 `stat()`，单次耗时可达 **~600ms**。
- **解法**：Android 截屏文件名天然按时间单调递增（`Screenshot_YYYY-MM-DD-HH-MM-SS-mmm_...` 或 `Screenshot_YYYYMMDD-HHMMSS.png`）。改用纯目录项读取 + 字典序倒排：
  ```sh
  ls -1 "$dir" | grep '^Screenshot_' | sort -r | head -n 1
  ```
  跳过逐文件 `stat()`，手机端检索耗时降至 **~15ms**。

### 3. 双目录自动兼容（MIUI/HyperOS + AOSP 原生截屏）
- 同一条常驻 shell 循环同时监听两个标准目录（可在 `config.json` 自定义）：
  - `/sdcard/DCIM/Screenshots`（MIUI / HyperOS 等定制系统）
  - `/sdcard/Pictures/Screenshots`（AOSP 原生截屏）
- 任一目录有新图立刻输出完整路径，电脑端自动拉取。

### 4. 防剪贴板/粘贴卡顿：MTA 主线程 + 短命 STA 线程写入
- **踩坑**：若 PowerShell 后台进程以 `-STA` 模式启动并在长期阻塞的主线程中调用 `System.Windows.Forms.Clipboard`，.NET 会创建隐藏顶层窗口（`.NET-BroadcastEventWindow`、`IME`）；由于主线程阻塞在 `ReadLine()` 无消息泵，这些窗口会进入假死状态（`SendMessageTimeout` 实测超时），导致其他应用（尤其是 Electron/IDE）执行 `Ctrl + V` 或触发系统广播消息时卡顿。
- **解法**：主进程改用 **`-MTA`** 模式运行，不创建任何隐藏 WinForms/IME 窗口；仅在收到新截图时临时启动一个**短命后台 STA 线程**调用 `Clipboard.SetDataObject(bmp, true, 5, 50)`（强制刷入全局剪贴板并带冲突重试），写完立即销毁线程与窗口。同时通过 `MemoryStream` 读入图片并立刻释放句柄，避免占用本地留底文件。
- 每次同步后自动将留底目录裁剪至最新 `maxKeep` 张（默认 100 张），启动时通过 `SoundPlayer.Load()` 预加载 `.wav` 提示音。

### 5. USB / Wi-Fi 无缝切换与断线自愈
- **单实例互斥锁**：`System.Threading.Mutex` 防止重复启动。
- **USB 优先 + IP 自动刷新**：插线时优先走 USB 并自动抓取手机当前 `wlan0` IP 写入 `phone_ip.txt`；拔线后自动回落到无线 `IP:5555`。
- **僵尸连接清理**：检测到 `offline` 状态自动 `adb disconnect` 后重连；电脑重启或休眠唤醒后 5–7 秒自动恢复监听。

---

## 三、实测证据与性能数据

> **实测范围声明**：本工具**仅在小米（HyperOS）手机 + Windows 11 + Wi-Fi 6 局域网环境下实测通过**（其他 Android 品牌原理相通，但未实测）。  
> **低延迟前提**：在 HyperOS 上，**必须已 Root（配合 LSPosed + HyperCeiler 模块开启「使用原生截屏」）才能跳过系统自带截屏的 ~3.5 秒悬浮窗等待**；非 Root 设备仍可正常使用本工具，但无法跳过 HyperOS 自带截屏的落盘延迟（需等约 3.5 秒，或手动划掉右上角悬浮缩略图）。

### 1. 无线 ADB 单步耗时基准
通过 `Stopwatch` 实测无线局域网下的单次检索与拉图耗时（样本：约 600 KB 截图）：
- 远程目录检索（`ls -1 | grep | sort -r | head -n 1`，含 ADB shell 往返）：**`~150 ms`**
- 无线拉图（`adb pull`）：**`~106 ms`**
- 电脑端解码写剪贴板 + 响铃：**`~50–150 ms`**
- **合计端到端传输延迟（手机落盘 → 电脑剪贴板就绪）**：**`0.3 – 0.5 秒`**

### 2. 为什么 HyperOS 默认截屏有 3.5 秒延迟？（毫秒级排查实证）
通过对比手机文件 `mtime`、目录 `mtime` 与电脑日志时间戳（已校正两端时钟差）：

| 截屏方式 | 按下截屏 | 图片写完 (`file mtime`) | 目录可见 (`dir mtime`) | 电脑剪贴板就绪 | 瓶颈定位 |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **HyperOS 自带截屏** *(非 Root 默认)* | `T + 0.00s` | `T + 0.06s` | `T + 3.61s` (**+3.55s**) | `T + 3.8s` (**+0.2s**) | 自带截屏先存私有缓存，等右上角悬浮缩略图倒计时结束才移入相册；非 Root 无法绕过（手动划掉悬浮窗可立刻落盘） |
| **AOSP 原生截屏** *(Root + HyperCeiler「使用原生截屏」)* | `T + 0.0s` | `T + 1.70s` | `T + 1.71s` (**+0.01s**) | `T + 2.2s` (**+0.5s**) | 通过 HyperCeiler 重定向至原生截屏后，无悬浮窗等待，PNG 落盘即秒传 |

### 3. 资源占用实测
| 维度 | 本工具 | 传统官方互联套件（参考） |
| :--- | :--- | :--- |
| **电脑磁盘占用** | **< 20 KB**（纯脚本） | ~2 GB |
| **电脑内存占用** | `powershell.exe` ~70 MB + `adb.exe` ~28 MB（工作集修剪后 **~25–30 MB**） | 数百 MB |
| **手机内存占用** | **~6–7 MB**（系统自带 `adbd` ~5 MB + `sh` ~1–2 MB） | 独立常驻 App |

### 4. 跨夜与重启稳定性日志（示例）
经连续多日实机运行（含整夜息屏、多次电脑重启），开机 **5–7 秒**自动重连无线 ADB，零报错：

```text
# 次日电脑重启后（手机整夜息屏未重启，约 7 秒自动重连无线 ADB）
YYYY-MM-DD 09:35:29 Watcher started (PID 12345, dirs=2, keep=100)
YYYY-MM-DD 09:35:36 Listening on [192.168.x.x:5555]
YYYY-MM-DD 09:36:53 Copied [192.168.x.x:5555] Screenshot_YYYY-MM-DD-09-36-48-xxx.jpg

# 拔掉 USB 后自动无缝切回无线，秒传原生 PNG 截图
YYYY-MM-DD 20:08:08 Watcher started (PID 23456, dirs=2, keep=100)
YYYY-MM-DD 20:08:13 Listening on [192.168.x.x:5555]
YYYY-MM-DD 20:08:30 Copied [192.168.x.x:5555] Screenshot_YYYYMMDD-200828.png
```

---

## 四、快速上手

### 前置条件
1. Windows 10 / 11
2. 安装 [Android Platform-Tools (`adb`)](https://developer.android.com/tools/releases/platform-tools)（加入系统 `PATH`，或在 `config.json` 中指定 `adbPath`）
3. 手机开启「开发者选项 → USB 调试」并完成一次授权

### 使用步骤
1. **克隆或下载本仓库**到任意目录。
2. **（可选）编辑 `config.json`**：
   ```json
   {
     "saveDir": ".\\screenshots",
     "maxKeep": 100,
     "adbPath": "",
     "soundFile": "",
     "pollIntervalSec": 0.2,
     "watchDirs": [
       "/sdcard/DCIM/Screenshots",
       "/sdcard/Pictures/Screenshots"
     ]
   }
   ```
   - `soundFile` 留空则使用 Windows 自带提示音，也可填任意 `.wav` 文件路径。
3. **开启无线 ADB**：手机插上 USB 线，双击运行 `enable_wireless.bat`，提示完成后拔线即可。
4. **启动后台监听**：双击 `start_watcher.vbs`（完全静默，无黑框）。
5. **（可选）开机自启**：双击 `install_startup.bat`，会在 Windows 启动目录创建快捷方式。
6. **停止监听**：双击 `stop_watcher.bat`。

---

## 五、常见问题（FAQ）

- **电脑重启会断联吗？**  
  不会。开机自启后约 5–7 秒自动读取 `phone_ip.txt` 重连无线 ADB。
- **手机整夜息屏会断联吗？**  
  只要手机未重启且 Wi-Fi 保持连接，无线 ADB 5555 端口不会失效；如果手机重启，重新插一次线运行 `enable_wireless.bat` 即可恢复。
- **内存优化工具定期清理内存会把它杀掉吗？**  
  不会。这类工具通常调用工作集修剪（`EmptyWorkingSet`），只会把不活跃内存换出到页面文件，不会终止进程。
- **为什么小米/HyperOS 自带截屏要等 3 秒多才响铃？一定要 Root 才能低延迟吗？**  
  是的。如实测数据所述，HyperOS 自带截屏会把截图先存在应用私有缓存，等右上角悬浮缩略图倒计时结束（约 3.5 秒）才移入相册目录。**不 Root 无法跳过这一行为**（只能每次截屏后手动把悬浮小图往右一划触发立刻落盘）；**只有 Root 后配合 LSPosed + HyperCeiler 开启「使用原生截屏」**，才能彻底跳过 HyperOS 自带截屏，实现落盘即秒传。
- **支持其他品牌 Android 手机吗？**  
  本工具**目前仅在小米（HyperOS）上实测过**。只要手机开启 USB 调试且截图保存在 `config.json` 配置的目录下（默认已包含 `/sdcard/DCIM/Screenshots` 和 `/sdcard/Pictures/Screenshots`），理论上其他品牌也可直接适配。

---

## License

[MIT](./LICENSE)
