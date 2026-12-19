# EmbodiedTeleop（iOS 端）

SwiftUI iOS App：横屏布局、XY 平面大左盘（±Y 对调 + 单轴 ±5° 保护区）+ 右侧固定 Z 轴、姿态盘（Yaw/Pitch）+ Roll 回中滑条、自定义布局（拖动/缩放）、末端基座坐标、独立「IMU姿态」窗口（3D 姿态可视化 + 校准 + 实时姿态控制）、IMU 发送与单按钮夹爪，通过局域网 WebSocket 连接 PC 端 `embodied-vla-platform`。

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
   - 左手拖动**左盘**：XY 平面连续映射，第一人称视角 `+X` 向上、`−X` 向下、`−Y` 向左、`+Y` 向右；任意方向都能连续组合 `+X+Y`、`+X−Y`、`−X+Y`、`−X−Y`。距离 `±X / ±Y` 轴中心左右 `±5°` 内只输出纯单轴（另一轴严格为 0），`5°–10°` 平滑过渡到组合方向，避免想走单轴时带出另一轴。
   - 右手纵向 **Z 杆**：固定 Z 轴，上推 = `+Z`，下拉 = `−Z`；与左盘 XY 正交，可组合出任意三维平移方向。
   - 右手**姿态**摇杆：水平右为 `Yaw +`、左为 `Yaw −`，上为 `Pitch +`、下为 `Pitch −`；下方 **Roll 回中滑条**左 `Roll −`、右 `Roll +`，松手自动归零。主控页姿态盘用于手动姿态控制。
   - **IMU 姿态窗口**：点顶栏「IMU姿态」进入独立窗口，左侧实时 3D 可视化手机姿态，右侧显示 `Roll / Pitch / Yaw` 与末端目标 `q_target`。先保持手机与末端当前姿态点「姿态校准」，再点「开启实时姿态控制」，即以 30Hz 发送 `ori_mode=imu` 与 `q_target`；点击「返回主控」自动关闭姿态同步并恢复手动姿态控制。窗口内会提示是否需要先点顶栏「开始遥操作」。
   - **IMU 发送**：顶栏独立开关 30Hz 发送 `imu_sample` 到 PC 记录 CSV（`data/teleop/imu/`），仅记录观测，不直接进入控制。
   - **自定义布局**：点「编辑布局」后拖动左盘、姿态组、Z 杆、夹爪位置，选中后用 `− / +` 调缩放（70%–160%），本地保存，可「恢复默认」。
   - 顶部显示 **末端基座坐标**（读取 PC 状态 `ee_pos_base`，单位 m），不再显示世界坐标。
   - **夹爪**单按钮：文案是下一步动作（`张开夹爪` / `闭合夹爪`），按下后变为 `运动中…` 并禁用。下一步动作按最近一次命令目标（本机发送值 / 服务端 `state.target_gripper`）切换，而不是按模拟开度回读阈值判断；夹爪夹住物体到不了 0 时会在回读稳定约 0.5s 后按“夹持中”结束等待且不报错，按钮随即切换为「张开夹爪」，不会卡在闭合状态。断线/急停时按钮置灰，夹爪保持当前开度。
6. 摇杆松手、App 退到后台、断线都会立即发零速并结束遥操作；每个 `teleop_twist` 还带 `deadman=true`，PC 端 0.2s 收不到新包也会把目标速度归零。
7. 结束时点「结束遥操作」，到 PC 端 `data/teleop/` 查看 CSV 并绘图（见 `docs/ios-teleop.md`）。

## 源码结构

| 文件 | 说明 |
| --- | --- |
| `EmbodiedTeleopApp.swift` | App 入口 |
| `TeleopModels.swift` | 轴标识与摇杆输出模型 |
| `JoystickMapping.swift` | 左盘 XY 平面映射、Z 杆曲线、姿态与 Roll 合并、联合归一（与 PC `app/teleop/weights.py` 对齐） |
| `TeleopClient.swift` | WebSocket 客户端（`ws://host:port/ws`，回调统一派发主线程） |
| `TeleopViewModel.swift` | 连接、遥操作会话、30Hz 上行、夹爪、基座坐标、IMU 发送/校准/姿态同步 |
| `JoystickViews.swift` | 平面左盘、姿态摇杆、Roll 回中滑条、Z 杆 |
| `LayoutStore.swift` | 自定义布局偏移/缩放与 UserDefaults 持久化 |
| `ImuMotion.swift` | CoreMotion 100Hz 后台姿态采样与独立可视化状态 `ImuVisualState` |
| `QuatMath.swift` | 四元数运算、基座系相对旋转、IMU 姿态校准目标生成与 3D 旋转矩阵 |
| `ImuAttitudePage.swift` | 独立 IMU 姿态窗口：3D 手机姿态可视化、RPY 读数、校准与实时控制开关 |
| `ContentView.swift` | 横屏主布局、主控/IMU 窗口切换、布局编辑栏与状态展示 |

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
## IMU 跟随与回放

进入 IMU 页，在「调参 / 记录」选择增益和基座旋转向量锁定分量，可提前开始记录。稳持手机约半秒，保持机械臂静止，校准后开启遥操作与同步。先在仿真环境核对三个轴向。按住左侧离合保持目标，调整握姿并稳住后松开，右侧夹爪可独立操作。保持目标期间实际末端仍可能追赶目标。关闭同步或离开页面后重新校准。

采样请求 100 Hz，发送 30 Hz。常规轨迹限速 1.2 rad/s，限加速度 6 rad/s²，离合和夹爪点击时立即保持，点击暂停约 100 ms。手机相对基准旋转接近半圈、数据或发送间隔超过 120 ms 时撤销同步。参数为初始值，仍需实机整定。关闭同步后可停止记录并分享临时 CSV，最多 6000 帧。active 标记同步开关，末四列为采样时的目标快照，不代表机械臂实测姿态。

在 Mac 的 ios/EmbodiedTeleop 目录运行以下命令。第二次执行可选，使用导出的文件回放滤波器，前 100 帧用于预热。

```sh
swiftc EmbodiedTeleop/QuatMath.swift EmbodiedTeleop/ImuControl.swift EmbodiedTeleop/SpatialControl.swift EmbodiedTeleop/TeleopModels.swift EmbodiedTeleop/JoystickMapping.swift EmbodiedTeleop/TeleopHaptics.swift Tests/main.swift -o /tmp/imu-check
/tmp/imu-check
/tmp/imu-check capture.csv
```

## 手机六自由度跟随

同步更新 PC 服务与 iOS 应用。PC 使用基座系 vel_frame=base，校准回包提供 vel_frame 和 v_max。旧服务可继续使用纯姿态模式。用 XcodeGen 重新生成工程以纳入新增 Swift 文件。需要支持 ARKit 世界跟踪的真机和相机权限。

1. 在 IMU 页点「开启 6D」，允许使用后置相机。保持环境明亮、纹理清晰，缓慢扫视至定位正常。相机图像仅由本机 ARKit 使用。
2. 让后置相机水平朝向机械臂基座 +X，左侧对应 +Y，向上对应 +Z。在「调参 / 记录」选择平移比例，默认 0.5。平移和旋转可以分别锁定 X、Y、Z。平移锁定会将该轴速度指令置零，旋转锁定作用于相对旋转向量。
3. 稳住手机并校准，开始遥操作，再点「开始六自由度跟随」。启用时以当前位姿为起点。先在仿真中以小幅慢动作逐轴验证。手机根据 ARKit 相机位移和末端回读生成 v_lin_norm，同时发送 CoreMotion 姿态目标 q_target。PC 继续执行速度限制、IK 和工作空间检查。
4. 按住离合退出姿态追踪并发送零速度，等待末端停稳后调整握姿。松开后保持手机稳定，至少等待 150 ms 和新回读，再以实际末端位姿重建基准。超过 2 秒仍未接管会退出同步。夹爪按钮仍可使用。点击夹爪时暂停平移约 100 ms，随后继续追踪位置。返回主控或进入后台关闭相机。

平移误差超过 2.5 mm 开始修正，低于 1.5 mm 进入减速保持，速度上限取 0.06 m/s 与 PC 配置中较小值，常规加速度上限 0.35 m/s²。跟踪受限、相机数据超过 120 ms、末端位置回包超过 200 ms、未锁定方向的位置误差达 10 cm、姿态目标与回读偏差超过约 30°、目标偏移超过 20 cm 或手机偏移达 45 cm 时退出同步，需重新校准。速度限制会引起跟随延迟，手机停下后末端可能继续追赶目标。ARKit 估计的是相机位置，绕手腕转动也可能引入位移。

### 回读时效与验证

六自由度要求控制器在读取机器人状态后生成 feedback_mono。手机原样带回该值，PC 在接收和执行时均检查回读年龄，超过 200 ms 不再追踪该目标并按加速度约束减速。双方不需要同步系统时间。重复状态包不会刷新手机的回读计时。界面误差是滤波后的位置目标与当前末端在未锁定方向上的距离。

在安装 Xcode 的 Mac 上进入 ios/EmbodiedTeleop，运行 `bash Tests/verify.sh` 执行算法测试和 iOS 模拟器 SDK 类型检查，可附加 CSV 文件路径。模拟器无法验证实际相机定位。先连接仿真机械臂，逐轴检查正负方向、锁定、离合和夹爪，在停止跟随后检查重新校准。测试相机遮挡或断网时应确认目标停止更新，恢复连接后需要手动重新开启跟随。

## 手动摇杆

松开所有摇杆后点左盘旁的「标准 / 精细」切换。默认标准档。精细档分别对合成后的平移和旋转速度向量做非线性缩放，最大值均为标准档的 35%。屏幕百分比表示相对 PC 速度上限的指令比例，实际运动仍受 PC 加速度约束。档位不影响 IMU 或 6D 跟随。

两个圆盘共用径向 12% 死区和 ±5° 单轴保护，5° 到 10° 平滑过渡。XY 盘保留上 +X、右 +Y，姿态盘上 +Pitch、右 +Yaw。Z 和 Roll 独立回中。松开或取消手势时立即发送剩余输入，最后一根杆松开时发零速度。开始会话后需重新触摸摇杆。

## 触觉反馈

底部「震感」可选关闭、轻柔、标准、强烈，默认标准并记住选择。松开所有摇杆、停止实时跟随后可调。摇杆按下、推出死区、进入单轴区、推到边缘和回中时提供触觉提示。相邻普通提示间隔至少 55 ms，警告间隔至少 800 ms。持续推杆不会连续震动。

夹爪到达目标开度及校准成功时提示。IMU / 6D 实时跟随期间仅保留警告，降低震动干扰。PC 的 motion_warning 字段报告工作空间越界、关节步长超限或逆解失败，需同步更新 PC 服务。触觉反馈取决于设备硬件和系统设置。
