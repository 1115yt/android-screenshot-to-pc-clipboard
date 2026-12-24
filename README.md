# Android Screenshot to PC Clipboard

> **零手机端 App · 零弹窗确认 · 无线/有线自适应 · 落盘后 0.5 秒进入 Windows 剪贴板 · 右键一键无线传文件到手机**

一套极简的 Windows + Android 无线 ADB 双向效率脚本：
1. **手机截屏 → 电脑剪贴板**：手机随手截屏，电脑静默拉取并直接写入系统剪贴板，听到提示音直接 `Ctrl + V` 粘贴，同时自动在本地目录滚动留底（默认保留最近 100 张）。
2. **电脑右键「发送到手机」**：右键任意文件、多选文件或整个文件夹 → **发送到** → **手机 (无线ADB)**，弹出无黑框圆角悬浮进度卡片，免手机端 App、免确认直传 `/sdcard/Download/FromPC` 并自动刷新手机相册媒体库。

<p align="center">
  <img src="./assets/send_to_phone_preview.png" alt="发送到手机悬浮进度卡片" width="370" />
</p>

---

## 一、设计思路（为什么做这个工具）

跨设备传手机截图与文件到 Windows 电脑，现有方案各有明显痛点：

| 方案 | 实测痛点 |
| :--- | :--- |
| 厂商互联套件（如小米互联服务 2.0） | 磁盘占用 **~2.07 GB**，后台常驻服务多，且部分电脑硬件/网卡受限 |
| Google Quick Share | 国行 ROM 默认屏蔽入口，即使安装 GMS 也难以正常唤起 |
| 第三方局域网传图/传文件 App | 手机端需要安装并打开 App，每次传输仍需手动点击“同意/分享” |
| 微信/QQ 文件传输助手 | 步骤繁琐，图片默认压缩画质，大文件受体积限制 |

**核心思路**：利用 Android 自带的 `adbd`（开启无线 TCP 5555 端口后，整夜息屏不断联、电脑重启自动重连）+ Windows 原生 PowerShell（.NET `Clipboard` & WPF），实现：
1. **手机端零安装**：不装任何第三方 App，仅利用系统自带 `adbd`。
2. **电脑端极简静默**：纯脚本，通过 `wscript.exe` 无黑框运行；右键传文件平时 **0 后台占用**，按需弹出、传完即退。
3. **双向无缝体验**：截屏直达剪贴板 `Ctrl + V`，电脑文件右键直达手机专属文件夹。

---

## 二、核心技术方法与关键踩坑

### 1. 绕过 Android FUSE 的 `inotify` 失效问题
- **踩坑**：Android 11+ 的 `/storage/emulated` 通过 `/dev/fuse` 挂载，在非 Root 的 ADB shell 中使用 `inotifyd` 监听 `/sdcard/DCIM/Screenshots`，**无法收到跨进程 MediaStore 的截屏写入事件**。
- **解法**：在单条常驻 `adb shell` 会话内，以 `0.2s` 间隔对截图目录执行 **O(1) 复杂度的目录 `mtime` 检测**（`stat -c %y`）。只有目录修改时间发生变化时，才进一步查找最新文件；平时几乎零 CPU 消耗。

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
- **解法**：主进程改用 **`-MTA`** 模式运行，不创建任何隐藏 WinForms/IME 窗口；仅在收到新截图时临时启动一个**短命后台 STA 线程**调用 `Clipboard.SetDataObject(bmp, true, 5, 50)`（强制刷入全局剪贴板并带冲突重试），写完立即销毁线程与窗口。

### 5. 心跳防半开僵死、设备绑定与 USB / Wi-Fi 无缝切换
- **心跳超时自愈**：手机端在同一个 `0.2s` 单循环内每 15 秒发送一次 `__HB__` 心跳（不新增进程），电脑端使用 `ReadLineAsync().Wait()` 0% CPU 挂起等待；超过 `heartbeatTimeoutSec`（默认 35 秒）未收到输出即判定为 Wi-Fi 波动导致的 TCP 半开僵死，自动结束旧管道并 `adb disconnect` 重连。
- **可选单设备绑定**：在 `config.json` 中填入 `targetUsbSerial` 后，插其他 Android 测试机不会抢占监听，也不会覆盖 `phone_ip.txt`。
- **插线预连无线**：插上目标 USB 线刷新 Wi-Fi IP 时顺手预连 `IP:5555`，拔线瞬间零等待切回无线。
- **日志自动限容**：日志文件超过 256 KB 自动截断保留最新 128 KB，长期运行不膨胀。

### 6. 右键「发送到手机」：现代 WPF 浮层 + 绕过 Windows `adb push` 中文截断坑
- **原生现代卡片 UI**：通过 `send_to_phone.vbs` 隐藏启动 WPF 悬浮小卡片，屏幕右下角弹出、支持拖动与随时取消，传完变绿并 2.5 秒后自动关闭；平时 **0 后台常驻**。
- **单文件/多选/嵌套文件夹**：无单文件大小限制（流式传输，仅受手机剩余空间限制）。
- **规避 Windows `adb push` 中文+空格截断 Bug**：Windows 上 `adb push <local> <remoteDir/>` 仅传目标目录时，含中文和空格的文件名偶发被截断；脚本对每个文件均显式构造完整远端文件路径，确保中文、空格与嵌套子目录 100% 完整送达。
- **自动刷新媒体库**：传输完成后调用 `content call --uri content://media --method scan_file`，图片/视频立刻出现在手机相册中。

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
| **电脑磁盘占用** | **< 40 KB**（纯脚本） | ~2 GB |
| **电脑内存占用** | 截图监听 ~25–30 MB（工作集修剪后）；右键传文件平时 **0 MB** | 数百 MB |
| **手机内存占用** | **~6–7 MB**（系统自带 `adbd` ~5 MB + `sh` ~1–2 MB） | 独立常驻 App |

---

## 四、快速上手

### 前置条件
1. Windows 10 / 11
2. 安装 [Android Platform-Tools (`adb`)](https://developer.android.com/tools/releases/platform-tools)（加入系统 `PATH`，或在 `config.json` 中指定 `adbPath`）
3. 手机开启「开发者选项 → USB 调试」并完成一次授权

### 使用步骤
1. **克隆或下载本仓库**（或下载 Release 压缩包）到任意目录。
2. **（可选）编辑 `config.json`**：
   ```json
   {
     "saveDir": ".\\screenshots",
     "maxKeep": 100,
     "adbPath": "",
     "soundFile": "",
     "pollIntervalSec": 0.2,
     "heartbeatTimeoutSec": 35,
     "targetUsbSerial": "",
     "sendToRemoteDir": "/sdcard/Download/FromPC",
     "sendToShortcutName": "手机 (无线ADB)",
     "watchDirs": [
       "/sdcard/DCIM/Screenshots",
       "/sdcard/Pictures/Screenshots"
     ]
   }
   ```
   - `soundFile` 留空则使用 Windows 自带提示音，也可填任意 `.wav` 文件路径。
   - `targetUsbSerial` 留空则自动匹配任意设备；填入 `adb devices` 中的 USB 序列号可锁定只监听/发送给这台手机。
   - `sendToRemoteDir` 为右键发送到手机的默认保存文件夹（默认 `/sdcard/Download/FromPC`）。
3. **开启无线 ADB**：手机插上 USB 线，双击运行 `enable_wireless.bat`，提示完成后拔线即可。
4. **启动截图监听**：双击 `start_watcher.vbs`（完全静默，无黑框）。
5. **（可选）安装右键「发送到手机」**：双击 `install_sendto.bat`，之后右键任意文件/文件夹 → **发送到** → **手机 (无线ADB)** 即可传图/传文件；卸载请运行 `uninstall_sendto.bat`。
6. **（可选）电脑开机自启监听**：双击 `install_startup.bat`；停止监听请双击 `stop_watcher.bat`。

### （可选 · Root 进阶）手机重启自动开启无线 ADB
默认情况下手机重启后无线 ADB（5555 端口）会关闭。如果你的手机已安装 **KernelSU / Magisk**，可将仓库中的 `android/auto_adb_tcpip.sh` 推送至 `/data/adb/service.d/` 实现重启自动开启：

```sh
adb push android/auto_adb_tcpip.sh /data/local/tmp/
adb shell "su -c 'mv /data/local/tmp/auto_adb_tcpip.sh /data/adb/service.d/auto_adb_tcpip.sh && chown root:root /data/adb/service.d/auto_adb_tcpip.sh && chmod 0755 /data/adb/service.d/auto_adb_tcpip.sh'"
```
- 仅在手机「USB 调试」处于开启状态时生效，且受 ADB RSA 公钥认证保护（未授权电脑无法直接连入）。
- 如需取消，删除 `/data/adb/service.d/auto_adb_tcpip.sh` 或关闭手机“USB 调试”即可。

---

## 五、常见问题（FAQ）

- **电脑重启会断联吗？**  
  不会。截图监听开机自启后约 5–7 秒自动读取 `phone_ip.txt` 重连无线 ADB；右键发送文件也会在未连接时自动重连。
- **手机重启会断联吗？**  
  非 Root 手机重启后需重新插一次线运行 `enable_wireless.bat`；已部署上方 Root `service.d` 脚本的手机重启后几秒自动恢复无线 ADB。
- **右键发送文件有大小限制吗？**  
  单文件无大小限制（仅受手机剩余存储空间限制）。若一次要发几百个零碎文件，建议放进一个文件夹后直接右键发送整个文件夹。
- **为什么小米/HyperOS 自带截屏要等 3 秒多才响铃？一定要 Root 才能低延迟吗？**  
  是的。HyperOS 自带截屏会把截图先存在应用私有缓存，等右上角悬浮缩略图倒计时结束（约 3.5 秒）才移入相册目录。**不 Root 无法跳过这一行为**（只能手动划掉悬浮小图触发立刻落盘）；**只有 Root 后配合 LSPosed + HyperCeiler 开启「使用原生截屏」**，才能实现落盘即秒传。
- **支持其他品牌 Android 手机吗？**  
  本工具**目前仅在小米（HyperOS）上实测过**。只要手机开启 USB 调试且截图保存在 `config.json` 配置的目录下，理论上其他品牌也可直接适配。

---

## License

[MIT](./LICENSE)
