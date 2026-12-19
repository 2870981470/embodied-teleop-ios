# EmbodiedTeleop（iOS 端，第一版）

SwiftUI iOS App：六扇区左摇杆（+X 朝上）、右补轴摇杆、独立姿态摇杆、单按钮夹爪，通过局域网 WebSocket 连接 PC 端 `embodied-vla-platform`。

## 运行要求

- iOS 16.0+，iPhone 真机（模拟器无法验证触控与局域网体验）
- macOS + Xcode 15+，以及自己的签名 Team
- PC 与 iPhone 连接同一个 Wi-Fi / 局域网

## 生成并打开工程

方式 A（推荐，使用 XcodeGen）：

```bash
brew install xcodegen
cd ios/EmbodiedTeleop
xcodegen generate
open EmbodiedTeleop.xcodeproj
```

方式 B（手动）：

1. Xcode → File → New → Project → iOS App（Interface: SwiftUI，Language: Swift），Product Name 取 `EmbodiedTeleop`，Minimum Deployments 选 iOS 16.0。
2. 删除模板生成的 `ContentView.swift` 与 `*App.swift`，把本目录 `EmbodiedTeleop/` 下全部 `.swift` 拖入工程（勾选 Copy items if needed）。
3. 在 Target → Info 中设置 `NSLocalNetworkUsageDescription`（或直接使用本目录的 `Info.plist` 并设置 `INFOPLIST_FILE = EmbodiedTeleop/Info.plist`、关闭 `Generate Info.plist File`）。

然后在 Xcode 的 Signing & Capabilities 中选择 Team，连接真机运行。

## 使用步骤

1. PC 端在工程根目录启动服务并监听局域网：
   ```bash
   python run.py --host 0.0.0.0 --port 8000
   ```
   Windows 防火墙需要允许专用网络访问 8000 端口。
2. 电脑端网页先连接并**使能**机械臂，状态显示 `ENABLED`。
3. App 顶栏填入电脑的局域网 IP（例如 `192.168.1.100`）和端口 `8000`，点击「连接」；首次连接会弹出“本地网络”权限，请允许。
4. 点击「开始遥操作」：PC 端会话启动后按钮变为「结束遥操作」，状态显示 `遥操作中`。
5. 操作方式：
   - 左手拖动**左盘**：6 等分圆盘，`+X` 在正上方，顺时针依次 `+X → +Z → +Y → −X → −Z → −Y`（盘面直接标出六轴）；每个扇区相邻两轴可组合，第三轴（提示文字中的“缺 X/Y/Z 轴”）由右摇杆补。
   - 右手纵向**补轴**摇杆：上推 = `+缺失轴`，下拉 = `−缺失轴`。左盘一移动就实时更新右补轴维度（右侧显示 `补轴 ±X/Y/Z`）；左盘回中沿用上次缺失轴。
   - 右手**姿态**摇杆：水平右为 `Yaw +`、左为 `Yaw −`，上为 `Pitch +`、下为 `Pitch −`，盘面带四向标识，与平移独立。
   - **夹爪**单按钮：文案是下一步动作（`张开夹爪` / `闭合夹爪`），下方显示当前回读开度；点击后变为 `运动中…` 并禁用，按实际回读到位后恢复并翻转文案。断线/急停时按钮置灰，夹爪保持当前开度。
6. 摇杆松手、App 退到后台、断线都会立即发零速并结束遥操作；每个 `teleop_twist` 还带 `deadman=true`，PC 端 0.2s 收不到新包也会把目标速度归零。
7. 结束时点「结束遥操作」，到 PC 端 `data/teleop/` 查看 CSV 并绘图（见 `docs/ios-teleop.md`）。

## 源码结构

| 文件 | 说明 |
| --- | --- |
| `EmbodiedTeleopApp.swift` | App 入口 |
| `TeleopModels.swift` | 六轴定义与摇杆输出模型 |
| `JoystickMapping.swift` | 左盘六扇区正弦插值、右补轴曲线、姿态映射、联合归一（与 PC `app/teleop/weights.py` 对齐） |
| `TeleopClient.swift` | WebSocket 客户端（`ws://host:port/ws`，回调统一派发主线程） |
| `TeleopViewModel.swift` | 连接、遥操作会话、30Hz 上行、夹爪单按钮与回读同步 |
| `JoystickViews.swift` | 圆形 2D 摇杆（左盘六扇区分隔线 + 六轴标识、姿态摇杆四向标识）、纵向补轴摇杆 |
| `ContentView.swift` | 页面布局与状态展示 |

## 注意

- 当前仓库在 Windows 上编写，未在本地编译 iOS 工程；若 Xcode 报编译问题请把完整报错发回修正。
- 第一版为明文 `ws://`，仅面向可信局域网，未做鉴权/加密。
- 参数（死区 12%、30Hz 上行、姿态映射方向、夹爪阈值 0.5）集中在 `JoystickMapping.swift` 与 `TeleopViewModel.swift`，PC 端速度/加速度/超时在 `app/teleop/config.py`。

## 无 Mac：GitHub Actions 构建未签名 IPA + Windows Sideloadly 签名

本目录已包含 `.github/workflows/build-ios-unsigned.yml`，推送到 GitHub 后会自动在 `macos-15` runner 上执行：

`xcodegen generate` → `xcodebuild`（关闭签名）→ 打包 `EmbodiedTeleop-unsigned.ipa` → 作为 Artifact 上传。

### 1. 只推送本目录（不要把整个 embodied-vla-platform 推上去）

> `embodied-vla-platform/config/system.json` 里有 API key 等敏感配置，**不要**把平台根目录推到 GitHub。只把本目录 `ios/EmbodiedTeleop` 作为独立仓库推送即可。

1. 在 GitHub 新建一个空仓库，例如 `embodied-teleop-ios`（不要勾选 README / .gitignore / License，避免首次推送冲突）。
2. 在 Windows PowerShell 执行（把 `<用户名>/<仓库名>` 换成你的）：

```powershell
cd E:\Project\软著\embodied-vla-platform\ios\EmbodiedTeleop
git init
git add .
git commit -m "feat: iOS teleop first version + unsigned IPA workflow"
git branch -M main
git remote add origin https://github.com/<用户名>/<仓库名>.git
git push -u origin main
```

首次使用 Git 若提示未配置身份：

```powershell
git config --global user.name "你的名字"
git config --global user.email "你的邮箱"
```

推送时 Git Credential Manager 会弹出浏览器登录 GitHub。若仓库是 Public，GitHub Actions 免费；Private 仓库会消耗免费配额（macOS runner 按 10 倍时长计）。

### 2. 下载未签名 IPA

1. 打开 GitHub 仓库页面 → **Actions** → 选择 `Build unsigned iOS IPA` 最新一次运行。
2. 等运行变绿（约 2–5 分钟）→ 页面底部 **Artifacts** → 下载 `EmbodiedTeleop-unsigned-ipa`（zip 包）。
3. 解压得到 `EmbodiedTeleop-unsigned.ipa`。
4. 如果运行失败：下载 `xcodebuild-log` artifact，或把失败步骤的日志发给我修正 Swift 编译问题。

### 3. Windows 上用 Sideloadly 签名安装

1. 安装 Windows 的 Apple 驱动：Microsoft Store 搜 **Apple Devices**（或安装 iTunes），保证资源管理器能识别 iPhone。
2. iPhone 用数据线连电脑，手机上点“信任此电脑”。
3. iPhone 开启开发者模式：设置 → 隐私与安全性 → 开发者模式 → 打开并重启（若没看到该入口，先连接电脑/开始一次 Sideloadly 尝试后再看）。
4. 从官网 `https://sideloadly.io` 下载并安装 **Sideloadly**（注意不要点到搜索广告里的仿冒站）。
5. 打开 Sideloadly：
   - 顶部应识别到你的 iPhone
   - IPA 选择 `EmbodiedTeleop-unsigned.ipa`
   - Apple ID 填你的 Apple ID（免费个人账号即可）
   - 点 **Start**；按提示输入 Apple ID 密码和双重认证验证码
   - 等待显示 Done / Complete
6. 首次打开 App 若提示未受信任：手机 设置 → 通用 → VPN与设备管理 → 开发者 App → 信任你的 Apple ID。
7. 打开 App，允许“本地网络”，填 PC 的局域网 IP（例如 `192.168.3.168`）和端口 `8000`。

### 4. 注意事项

- 免费 Apple ID 签名 **7 天后失效**，到期用 Sideloadly 重新签一次同一个 IPA 即可；免费账号每周有 App 数量/签名次数限制。
- 若 Sideloadly 报 bundle id 冲突或无法注册：在 Sideloadly 高级选项里把 Bundle ID 改成 `com.你的拼音.embodiedteleop`；或修改本目录 `project.yml` 的 `PRODUCT_BUNDLE_IDENTIFIER` 后重新推送构建。
- iOS 必须为 16.0 或更高；App 显示名为“具身遥操作”。
- 如果 GitHub Actions 提示 `macos-15` 不可用，把 workflow 里的 `runs-on: macos-15` 改成 `macos-14` 再推送。