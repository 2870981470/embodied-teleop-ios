# EmbodiedTeleop（iOS 端）

SwiftUI iOS App：横屏布局、XY 平面大左盘（±Y 对调 + 单轴 ±5° 保护区）+ 右侧固定 Z 轴、姿态盘（Yaw/Pitch）+ Roll 回中滑条、自定义布局（拖动/缩放）、末端基座坐标、独立「IMU姿态」窗口（3D 姿态可视化 + 校准 + 实时姿态控制）、IMU 发送与单按钮夹爪，通过局域网 WebSocket 连接 PC 端 `embodied-vla-platform`。

## 运行要求

- iOS 16.0+，iPhone 真机（模拟器无法验证触控与局域网体验）
- macOS + Xcode 15+，以及自己的签名 Team
- PC 与 iPhone 连接同一个 Wi-Fi / 局域网

## 实时调速

主控页和 IMU 页底部都有平移、姿态两条刻度尺。原来的精细、标准、快速、智能档控制响应曲线，刻度尺在所选档位上独立调速。初始均为 1×，调节范围默认 0.25× 到 2×。每 0.1× 有短刻度，每 0.5× 有长刻度，橙色的 1× 提供更强反馈。Z 和 Roll 杆也按刻度触发反馈，震感设置可关闭。

- 在「调速」设置刻度范围、换挡过渡时间和手机连续控制的速度上限。调节范围下端可设 0.10× 到 0.90×，上端可设 1.10× 到 4×。下端只限制刻度尺，松杆仍归零。倍率、范围、过渡时间、速度上限和 6D 基础平移比例会保存在本机。
- 操作中直接拖刻度尺，默认约 0.35 秒完成 95% 的倍率变化。摇杆按比例缩放速度，6D 按比例缩放后续平移和旋转增量。调倍率不会放大已走过的路径。倍率变化后原路返回可能无法回到起点，可用离合重新接管。做固定倍率示教时两条刻度尺都请设为 1×。
- 「满」指手机连续控制指令到达限速，实际速度可受加速度、机械臂状态、逆解和位置纠偏影响。手机上限约束连续目标生成，独立微动沿用自身步长与 PC 执行约束。会话开始后「调速」显示 PC 下发的速度上限，实际可用上限受 PC 配置 v_max、w_max 和手机限制共同约束。调高倍率可以更早达到满速，无法越过 PC 设定的上限。
- 只有姿态偏慢时，保留平移 1×，从姿态 1.25× 开始试。姿态智能档的速度增益从 0.75 起，开启串扰抑制时会进一步压低平移中的小幅旋转。动作记录 trace 增加 travel_ratio 和 turn_ratio，用于对照过渡中的实际倍率。

## 智能档与微动

摇杆和跟随分别默认使用智能档。更新后请重新生成 Xcode 工程，确认 SmartControl.swift 和 ActionEngine.swift 已加入 App 目标。首次使用建议在仿真环境验证方向、回中、失去回读和到达工作区边界时的行为。

- 主控页的档位菜单可独立锁位置或姿态，设置 50%、75%、100% 灵敏度。智能档对两个圆盘使用抖动死区和方向迟滞，5° 内吸附、8° 外退出。直出模式对摇杆速度变化做平滑处理，松手时立即取消目标。
- IMU 页的「调参 / 记录 → 跟随模式」可切换精细、标准、快速和智能。智能档以 One Euro 滤波处理相对位移与旋转向量，按增量应用速度倍率，速度越慢越适合微调。平移使用带阻尼的位置跟踪。手腕标定启用后，根据旋转幅度与拟合误差调节残余位移抑制。没有标定时仍可能出现绕手腕转动导致的位移。
- 智能档可独立切换自适应增益、平移旋转串扰抑制和短时预测。预测默认关闭，开启后取有效 RTT 的一半且最多 25 ms，限制在增益前 2 mm 或 0.012 rad 内。增益在基础倍率上连续变化，往返速度不同可能无法回到原点。固定比例采集请选择标准档，平移和旋转都设为 ×1。精细档在所选倍率上再乘 0.4。
- 主控页底部「微动」需要绝对位姿或增量动作、活动会话和有效末端回读。基座系 XYZ 与 Roll、Pitch、Yaw 分别可选 0.5、1、5 mm 或度。轻点发送单步，长按约 350 ms 后连续执行，到位后才生成下一步。松开停止连续微动，「停止」可中止单步。关面板、回读失效、单步超过 1.5 秒会停止。步长是目标变化量，实际精度依赖机械臂、标定和控制器。
- 直出时底栏提供手机控制循环频率、WebSocket 往返时间和 XYZ。位姿和增量模式还显示手机目标与当前回读误差，以及根据误差估计的继续超前余量。它不代表机器人实际速度。配置了工作空间时，距边界不足 15 mm 会提示。震感可关闭。
- 本地动作 JSONL 中的 trace 与同一条动作的 session_id、seq 关联。stick_raw 顺序为左盘水平、垂直、姿态盘水平、垂直、Z、Roll。IMU 和 6D 可含原始姿态、滤波姿态、相机位置与控制意图。observed_pose 是生成动作时最近的末端回读，后续执行效果需对照后续帧或 PC 日志。phone_mono 和 observed_mono 分属手机与 PC 时钟，不能直接相减。trace 仅写本地文件。

## 手机直出动作 v1

更新并重启 PC 服务，用 XcodeGen 重新生成工程后安装新版 App。主界面底部「动作」可在开始遥操作前选格式。默认绝对位姿，摇杆与 6D 共用该设置。需要旧服务时手动选择「旧版兼容」。下文的 teleop_twist 说明仅适用于旧版兼容模式。

手机用基座系实测末端作为起点，在本地生成目标。摇杆只转姿态时固定起始 XYZ，切换到纯旋转时重新取当时的位置。6D 用 ARKit 位移和姿态轨迹生成目标，仍需正常定位和校准。PC 接收动作后执行跟踪、限速、工作空间检查、逆解和关节下发。脚本或其他接收端可复用 app/teleop/action.py 的 decode_action，另需自行实现会话、反馈时效和执行保护。

通过现有 /ws 发送 teleop_begin，带 version=3、唯一 session_id 和 action_mode。收到 teleop_ack 后核对 ok、action_version=1、action_mode 和 config 中的基座系及限速。每帧回传最近一次 state 的 feedback_mono 原值，不能用手机时间替换。state 还需包含 connected、ee_pos_base、ee_quat_base 和 target_gripper。下例仅展示格式，时间和会话值为占位数据。

~~~json
{"type":"robot_action","version":1,"session_id":"demo","seq":42,"ts_ms":1700000000000,"frame":"base","mode":"eef_pose","deadman":true,"feedback_mono":1234.56,"lock_xyz":true,"position":[0.32,0.0,0.25],"quaternion":[1,0,0,0],"gripper":0.8}
~~~

| 格式 | 动作字段 | 含义 |
| --- | --- | --- |
| eef_pose | position[3], quaternion[4], gripper | 米、单位四元数 wxyz、夹爪目标 0 到 1 |
| eef_delta | reference[7], action[7] | 参考实测 XYZ + wxyz，动作是 dx dy dz（米）、旋转向量 rx ry rz（弧度）、绝对夹爪目标。目标旋转为 exp(r) 左乘参考旋转，每包独立解析 |
| eef_twist | linear[3], angular[3], gripper | 基座系 m/s、rad/s 和夹爪目标 |

约 30 Hz，seq 递增。按键另发 gripper_cmd，允许静止时单独操作。松手或离合发送 deadman=false，保留包头和模式，可省略动作和回读。回读超过 200 ms 失效，命令另受 command_timeout_s 限制。结束发送同一会话的 teleop_end。直接动作要求 vel_frame=base。

### 跟随误差与恢复

手机会根据已发目标与实际末端的差距降低继续远离实测位置的速度。位姿和增量模式从 15 mm 开始减缓平移，从 0.09 rad 开始减缓旋转。反向收回仍可操作。6D 手机移动幅度本身也受限制，大范围移动可分段按离合换握姿。

出现可恢复的目标误差、回读超时或控制帧中断时，直出模式发送 deadman=false，保留遥操作会话。摇杆请全部松开后再推。6D 和仅旋转跟随请稳住手机，点按一次离合，等新的末端回读和手机静止检测通过，重新以当前姿态接管。暂停期间的移动不会补发。定位丢失可能需要重新校准，服务端发生硬性超限、连续逆解失败或连接真正断开仍可能结束会话。

在 IMU 姿态设置里开始本地记录，停止后可分别分享 CSV 和动作 JSONL。任一记录达到 6000 帧自动停止。JSONL 每行是提交给 WebSocket 的 robot_action 或 gripper_cmd，包含停止帧，未包含被覆盖的待发包。它记录手机请求，无法证明机械臂已执行。分析时按 type 和 deadman 筛选，勿直接重放过期会话。

## 连接方式与数据协议（客户端适配）

### 1. 连接与传输

- **传输层**：WebSocket over TCP，地址 `ws://<PC局域网IP>:<port>/ws`，默认端口 `8000`；无鉴权、无自定义子协议。
- **消息格式**：使用 WebSocket **文本帧**，每条消息为一个 UTF-8 JSON 对象（无二进制帧）；`type` 字段区分消息类型。
- **启动服务**：PC 端在工程根目录执行 `python run.py --host 0.0.0.0 --port 8000`，Windows 防火墙需允许 8000 端口。
- **前提状态**：先连接 PC 网页并使能机械臂，`state.fsm` 为 `ENABLED` 后才能发送 `teleop_begin`。
- **握手**：没有强制 `hello` / `ping` 握手；WebSocket 建连后即可直接发送业务消息。App 连接成功后才会启动 IMU 采样。
- **会话**：一次只能有一个遥操作会话。App 在 `teleop_begin` 生成 UUID 作为 `session_id`，后续 `teleop_twist` / `teleop_end` 必须携带同一 `session_id`；PC 对旧 `seq`（`seq <= 上次 seq`）静默丢弃，对错误 `session_id` 返回 `teleop_rejected`。
- **频率与看门狗**：`teleop_twist` 默认 30Hz，`deadman=true`；PC 默认超过 0.2s（`command_timeout_s`）未收到新包，或收到 `deadman=false` 时，按加速度限幅减速归零。App 松开摇杆时由 30Hz 周期包持续发送零速（`deadman=true`）；结束会话、退后台或断线时发送零速 `teleop_twist`（`deadman=false`）与 `teleop_end`。
- **客户端发送策略**（便于自定义客户端对齐）：`teleop_twist` 只保留最新一帧待发，若上一帧仍在途则覆盖旧待发帧；排队超过 80ms 的旧帧丢弃。`teleop_end` 与急停零速包（`urgent=true`）绕过队列立即发送。`imu_sample` 在已有 `teleop_twist` 等待或在途时直接丢弃，不做积压。
- **时间戳**：`ts_ms` 为发送方 Unix 毫秒时间戳，仅用于日志/诊断；`feedback_mono` 是 PC 状态里的 `time.perf_counter()` 单调时间戳，客户端必须原样回传，两端无需同步系统时间。PC 只接受年龄 `0~0.20s` 的 `feedback_mono`。

### 2. 通用数值约定

- 三维向量顺序为 `[x, y, z]`；`frame: "base"` 表示机械臂**基座坐标系**。
- `v_lin_norm`：归一化平移速度意图，各分量范围 `[-1, 1]` 且向量模长 `≤ 1`；PC 按 `v_lin_norm × v_max`（m/s）换算物理速度。
- `v_ang_norm`：归一化姿态角速度意图，顺序 `[roll, pitch, yaw]`（即旋转向量 `[x, y, z]` 分量），模长 `≤ 1`；PC 按 `v_ang_norm × w_max`（rad/s）换算。
- 四元数统一为 **`[w, x, y, z]`**，单位四元数；欧拉角 `rpy_deg` 为 `[roll, pitch, yaw]`，单位**度**。
- 旋转向量单位 rad，`rotation_rate` 单位 rad/s；CoreMotion 的 `gravity`、`user_accel` 保留原始 g 单位。
- 坐标系：`frame: "base"`；6D 跟随要求 PC 配置 `vel_frame: "base"`，否则校准时客户端会报“请更新 PC 服务并将 vel_frame 设置为 base”。

### 3. 客户端 → PC（上行消息）

#### 3.1 开始遥操作 `teleop_begin`

```json
{
  "type": "teleop_begin",
  "session_id": "b0c1f6b0-6a1d-4e2f-9f4e-8a1f2d3c4b5a",
  "client": "ios",
  "version": 2,
  "ts_ms": 1760000000000
}
```

成功回复（`teleop_ack` 必须原样返回请求的 `session_id`，否则客户端会忽略该回包）：

```json
{
  "type": "teleop_ack",
  "action": "begin",
  "ok": true,
  "session_id": "b0c1f6b0-6a1d-4e2f-9f4e-8a1f2d3c4b5a",
  "config": { "v_max": 0.06, "w_max": 0.5, "vel_frame": "base", "control_hz": 50 }
}
```

失败为 `{"type":"teleop_ack","action":"begin","ok":false,"error":"..."}`。客户端等待 3 秒未收到成功回包会断开连接。

#### 3.2 运动指令 `teleop_twist`（30Hz）

手动模式（摇杆控制）：

```json
{
  "type": "teleop_twist",
  "session_id": "b0c1f6b0-6a1d-4e2f-9f4e-8a1f2d3c4b5a",
  "seq": 128,
  "ts_ms": 1760000000128,
  "deadman": true,
  "frame": "base",
  "v_lin_norm": [0.42, 0.18, 0.0],
  "v_ang_norm": [0.0, 0.10, 0.20],
  "ori_mode": "manual"
}
```

IMU / 6D 模式（绝对姿态目标）：

```json
{
  "type": "teleop_twist",
  "session_id": "b0c1f6b0-6a1d-4e2f-9f4e-8a1f2d3c4b5a",
  "seq": 129,
  "ts_ms": 1760000000129,
  "deadman": true,
  "frame": "base",
  "v_lin_norm": [0.42, 0.18, 0.0],
  "v_ang_norm": [0.0, 0.0, 0.0],
  "ori_mode": "imu",
  "q_target": [0.9998, 0.0, 0.01, 0.015],
  "feedback_mono": 51234.567
}
```

| 字段 | 类型 | 必填 | 说明 |
| --- | --- | --- | --- |
| `session_id` | string | 是 | 与 `teleop_begin` 一致 |
| `seq` | int | 是 | 会话内单调递增，从 1 开始 |
| `ts_ms` | int | 是 | Unix 毫秒时间戳 |
| `deadman` | bool | 是 | 正常周期包为 `true`；结束/急停零速包为 `false` |
| `frame` | string | 是 | `"base"`（旧服务也支持 `"world"`） |
| `v_lin_norm` | float[3] | 是 | 归一化平移速度意图 |
| `v_ang_norm` | float[3] | 手动必填 | 手动角速度意图；`ori_mode=imu` 时填 `[0,0,0]` |
| `ori_mode` | string | 否 | `"manual"`（默认）或 `"imu"`（绝对姿态目标） |
| `q_target` | float[4] | `ori_mode=imu` 必填 | 末端目标姿态 `[w,x,y,z]`，需单位四元数；PC 按 `max_ori_step_rad` 单拍限幅后参与 IK |
| `feedback_mono` | float | 可选 | 6D 跟随时回传最近一次 `state.feedback_mono`；PC 校验回读年龄，超过 0.2s 则该指令失效并减速保持 |

补充行为：

- 手动模式下 `ori_mode="manual"`，不需要 `q_target`。
- IMU 模式下客户端输出的是经限速/限加速度滤波后的绝对姿态目标 `q_target`；PC 会再次按 `max_ori_step_rad` 限幅，不会直接跳变。
- 6D 跟随（`ori_mode="imu"` 且带 `feedback_mono`）由手机 ARKit 位移与末端回读生成 `v_lin_norm`，同时用 `q_target` 控制姿态。
- 按住离合时：位置速度置零、姿态保持上一帧目标；6D 模式下发送 `ori_mode="manual"` 与全零向量，退出姿态目标跟踪，松开并稳定后重新接管。
- 零速/结束包 `sendZeroOnce` 为 `deadman=false`、`frame="base"`、`v_lin_norm=[0,0,0]`、`v_ang_norm=[0,0,0]`、`ori_mode="manual"`，并加 `urgent=true` 立即发送。

#### 3.3 结束遥操作 `teleop_end`

```json
{
  "type": "teleop_end",
  "session_id": "b0c1f6b0-6a1d-4e2f-9f4e-8a1f2d3c4b5a",
  "reason": "user_end"
}
```

`reason` 常见值：`user_end`、`user_disconnect`、`app_background`。回复：

```json
{ "type": "teleop_ack", "action": "end", "ok": true, "active": false, "session_id": "b0c1...", "reason": "user_end" }
```

#### 3.4 姿态校准 `teleop_imu_calib`

请求（不产生运动）：

```json
{
  "type": "teleop_imu_calib",
  "req_id": "calib-1760000000000-3",
  "ts_ms": 1760000000000
}
```

成功回复：

```json
{
  "type": "teleop_imu_calib_ack",
  "req_id": "calib-1760000000000-3",
  "ok": true,
  "ts_ms": 1760000000001,
  "quat": [0.9998, 0.0, 0.01, 0.015],
  "vel_frame": "base",
  "v_max": 0.06
}
```

- `quat` 为当前末端姿态 `[w,x,y,z]`：`vel_frame=base` 时是基座系姿态，否则为世界系姿态。
- 失败：`{"type":"teleop_imu_calib_ack","req_id":"...","ok":false,"ts_ms":...,"error":"..."}`。
- 客户端 2 秒未收到匹配 `req_id` 的回包会报校准超时；开启 6D 时要求 `vel_frame == "base"` 且 `v_max ∈ [0.005, 0.5]`。
- 客户端校准前会先等待手机静止稳定（采样锁定）再取平均姿态，保证初始目标误差为 0、不跳变。

#### 3.5 IMU 原始采样 `imu_sample`（30Hz，仅记录观测）

```json
{
  "type": "imu_sample",
  "ts_ms": 1760000000000,
  "seq": 42,
  "ref_frame": "xArbitraryZVertical",
  "quat": [0.9998, 0.0, 0.01, 0.015],
  "rpy_deg": [1.2, 0.3, -0.5],
  "rotation_rate": [0.01, -0.02, 0.03],
  "gravity": [0.0, 0.0, -1.0],
  "user_accel": [0.001, 0.002, 0.999]
}
```

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `ts_ms` | number | iOS 采集时的 Unix 毫秒时间戳 |
| `seq` | int | `imu_sample` 独立递增序号 |
| `ref_frame` | string | CoreMotion 参考系，固定 `"xArbitraryZVertical"` |
| `quat` | float[4] | 手机原始姿态四元数 `[w,x,y,z]` |
| `rpy_deg` | float[3] | `[roll, pitch, yaw]`，度 |
| `rotation_rate` | float[3] | 设备角速度 `[x,y,z]`，rad/s |
| `gravity` | float[3] | 重力加速度 `[x,y,z]`，g |
| `user_accel` | float[3] | 用户加速度 `[x,y,z]`，g |

该消息仅用于 PC 端写入 `data/teleop/imu/imu_YYYYmmdd_HHMMSS.csv` 做观测分析，不参与运动控制；只有顶栏「IMU发送」开启且已连接时才发送。

#### 3.6 夹爪 `gripper_cmd`

```json
{
  "type": "gripper_cmd",
  "req_id": "g-1760000000000-7",
  "action": "close",
  "value": 0.0,
  "ts_ms": 1760000000000
}
```

- `action`：`"open"` 或 `"close"`；PC 按配置 `gripper_open_value=1.0` / `gripper_close_value=0.0` 映射目标，`value` 仅作兼容/参考。
- 允许状态：`fsm == "ENABLED"`，或 `fsm == "RUNNING"` 且遥操作会话激活；否则返回错误。
- 回复：

```json
{
  "type": "joint_ack",
  "action": "gripper",
  "ok": true,
  "req_id": "g-1760000000000-7",
  "value": 0.0
}
```

### 4. PC → 客户端（下行消息，适配所需字段）

#### 4.1 状态快照 `state`（默认 20Hz）

```json
{
  "type": "state",
  "timestamp": 1760000000.123,
  "feedback_mono": 51234.567,
  "fsm": "RUNNING",
  "connected": true,
  "gripper": 0.23,
  "target_gripper": 0.0,
  "ee_pos_base": [0.31, 0.02, 0.45],
  "ee_quat_base": [0.9998, 0.0, 0.01, 0.015],
  "joints": [0.0, 0.1],
  "joint_vels": [0.0, 0.0],
  "target_joints": [0.0, 0.1]
}
```

客户端实际依赖：

| 字段 | 说明 |
| --- | --- |
| `fsm` | 机械臂状态；遥操作中应为 `RUNNING` |
| `connected` | 机器人后端连接状态；6D 回读时效判断要求为 `true` |
| `gripper` | 当前夹爪回读开度 `[0,1]`；闭合夹持时可能无法到 0 |
| `target_gripper` | 最近下发的夹爪目标开度；用于决定“下一步动作”，避免按回读误判 |
| `ee_pos_base` | 末端在基座系位置 `[x,y,z]`，m；缺失或非有限值会使 6D 跟随停止 |
| `ee_quat_base` | 末端在基座系姿态 `[w,x,y,z]`；缺失时 6D 拒绝继续 |
| `feedback_mono` | 生成该状态时 PC 的 `perf_counter()`；必须随新状态单调递增，重复/倒退包客户端会忽略时效更新 |

#### 4.2 遥操作状态 `teleop_status`（控制循环周期广播）

关键字段：`active`、`session_id`、`seq`、`cmd_age_ms`、`ori_mode`、`v_cmd`、`w_cmd`、`ik_fail_count`、`motion_warning`、`last_error`。

- `active=false` 且 `session_id` 匹配当前会话时，客户端立即停止本地遥操作。
- `motion_warning` 非空（如工作空间越界、关节步长超限、逆解失败）时触发警告触觉反馈。
- PC 停止会话时可能携带 `reason` 字段，用于界面提示停止原因。

#### 4.3 错误与拒绝

- 未知类型：`{"type":"error","code":"unknown_type","message":"未知消息类型: ..."}`；PC 服务更新后需重启旧进程，否则旧进程不识别 `imu_sample` / `teleop_imu_calib`。
- 遥操作指令被拒绝：`{"type":"error","code":"teleop_rejected","message":"<原因>","req":"teleop_twist"}`；6D 跟随时会触发停止跟随并提示重新校准。

### 5. 客户端适配检查清单

1. PC 端启动的服务需包含 `teleop_begin` / `teleop_twist` / `teleop_end` / `teleop_imu_calib` / `imu_sample` / `gripper_cmd` 处理器。
2. `teleop_begin` 成功回包必须原样返回请求中的 `session_id`。
3. `state` 至少提供 `fsm`、`connected`、`gripper`、`target_gripper`、`ee_pos_base`、`ee_quat_base`、`feedback_mono`。
4. 6D 跟随需 PC 配置 `teleop.vel_frame = "base"`；校准回包需返回 `quat`、`vel_frame`、`v_max`。
5. `teleop_twist` 需 30Hz 持续发送且 `deadman=true`；超时或 `deadman=false` 时 PC 按加速度限幅减速保持。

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

采样请求 100 Hz，发送 30 Hz。常规轨迹限速 1.2 rad/s，限加速度 6 rad/s²，离合和夹爪点击时立即保持，点击暂停约 100 ms。手机相对基准旋转接近半圈时撤销同步，直出模式数据或发送间隔超过 120 ms 时暂停。参数为初始值，仍需实机整定。关闭同步后可停止记录并分享临时 CSV，最多 6000 帧。active 标记同步开关，末四列为采样时的目标快照，不代表机械臂实测姿态。

在 Mac 的 ios/EmbodiedTeleop 目录运行以下命令。第二次执行可选，使用导出的文件回放滤波器，前 100 帧用于预热。

```sh
swiftc EmbodiedTeleop/QuatMath.swift EmbodiedTeleop/ImuControl.swift EmbodiedTeleop/SpatialControl.swift EmbodiedTeleop/TeleopModels.swift EmbodiedTeleop/JoystickMapping.swift EmbodiedTeleop/ActionEngine.swift EmbodiedTeleop/SmartControl.swift EmbodiedTeleop/TeleopHaptics.swift Tests/main.swift -o /tmp/imu-check
/tmp/imu-check
/tmp/imu-check capture.csv
```

## 手机六自由度跟随

同步更新 PC 服务与 iOS 应用。PC 使用基座系 vel_frame=base，校准回包提供 vel_frame 和 v_max。旧服务可继续使用纯姿态模式。用 XcodeGen 重新生成工程以纳入新增 Swift 文件。需要支持 ARKit 世界跟踪的真机和相机权限。

1. 在 IMU 页选择「6D 平移＋旋转」，允许使用后置相机。保持环境明亮、纹理清晰，缓慢扫视至定位正常。相机图像仅由本机 ARKit 使用。
2. 让后置相机水平朝向机械臂基座 +X，左侧对应 +Y，向上对应 +Z。在「调参 / 记录」选择平移比例，默认 0.5。平移和旋转可以分别锁定 X、Y、Z。平移锁定会将该轴速度指令置零，旋转锁定作用于相对旋转向量。
3. 点「姿态校准」后稳住手机约半秒，最多等待 5 秒。校准时不要求 ARKit 已定位。校准完成后按提示确认定位正常和 PC 回读可用，开始遥操作，再点「开始六自由度跟随」。启用时以当前位姿为起点。先在仿真中以小幅慢动作逐轴验证。手机根据 ARKit 相机位移和末端回读生成 v_lin_norm，同时发送 CoreMotion 姿态目标 q_target。PC 继续执行速度限制、IK 和工作空间检查。
4. 按住离合退出姿态追踪并发送零速度，等待末端停稳后调整握姿。松开后保持手机稳定，至少等待 150 ms 和新回读，再以实际末端位姿重建基准。超过 2 秒仍未接管会退出同步。夹爪按钮仍可使用。点击夹爪时暂停平移约 100 ms，随后继续追踪位置。返回主控或进入后台关闭相机。

标准档平移误差超过 2.5 mm 开始修正，低于 1.5 mm 进入减速保持，智能档对应基础阈值为 0.75 mm 和 0.35 mm，速度上限取 0.06 m/s 与 PC 配置中较小值，常规加速度上限 0.35 m/s²。跟踪受限、相机数据超过 120 ms、末端位置回包超过 200 ms、未锁定方向的位置误差达 10 cm、姿态目标与回读偏差超过约 30°、目标偏移超过 20 cm 或手机偏移达 45 cm 时会停止或暂停跟随，按界面提示接管或重新校准。速度限制会引起跟随延迟，手机停下后末端可能继续追赶目标。未标定旋转中心时，ARKit 使用相机位置，绕手腕转动也可能引入位移。

### 回读时效与验证

六自由度要求控制器在读取机器人状态后生成 feedback_mono。手机原样带回该值，PC 在接收和执行时均检查回读年龄，超过 200 ms 不再追踪该目标并按加速度约束减速。双方不需要同步系统时间。重复状态包不会刷新手机的回读计时。界面误差是滤波后的位置目标与当前末端在未锁定方向上的距离。

在安装 Xcode 的 Mac 上进入 ios/EmbodiedTeleop，运行 `bash Tests/verify.sh` 执行算法测试和 iOS 模拟器 SDK 类型检查，可附加 CSV 文件路径。模拟器无法验证实际相机定位。先连接仿真机械臂，逐轴检查正负方向、锁定、离合和夹爪，在停止跟随后检查重新校准。测试相机遮挡或断网时应确认目标停止更新，恢复连接后需要手动重新开启跟随。

## 手动摇杆

松开所有摇杆后点左盘旁的档位菜单选择精细、标准、快速或智能。默认智能档。快速档提升中段响应，50% 有效推力对应 68% 输出，满杆保持 100%。精细档分别对合成后的平移和旋转速度向量做非线性缩放，最大值均为标准档的 35%。屏幕百分比表示相对 PC 速度上限的指令比例，实际运动仍受 PC 加速度约束。档位不影响 IMU 或 6D 跟随。

两个圆盘共用径向 12% 死区和 ±5° 单轴保护，5° 到 10° 平滑过渡。XY 盘保留上 +X、右 +Y，姿态盘上 +Pitch、右 +Yaw。Z 和 Roll 独立回中。松开或取消手势时立即发送剩余输入，最后一根杆松开时发零速度。开始会话后需重新触摸摇杆。

## 触觉反馈

底部「震感」可选关闭、轻柔、标准、强烈，默认标准并记住选择。松开所有摇杆、停止实时跟随后可调。摇杆按下、推出死区、进入单轴区、推到边缘和回中时提供触觉提示。相邻普通提示间隔至少 55 ms，警告间隔至少 800 ms。持续推杆不会连续震动。

夹爪到达目标开度及校准成功时提示。IMU / 6D 实时跟随期间仅保留警告，降低震动干扰。PC 的 motion_warning 字段报告工作空间越界、关节步长超限或逆解失败，需同步更新 PC 服务。触觉反馈取决于设备硬件和系统设置。

### 排查 XYZ 跟随

「仅旋转」不会发送手机平移。选择「6D 平移＋旋转」并开启跟随后，左侧显示手机相对位移（mm，未乘增益）和本机生成的速度（mm/s）。手机位移变化但指令持续为零时先检查平移轴锁和死区。PC 遥测 flags 中 spatial 表示收到携带回读时间的 6D 指令，orientation_only 表示普通姿态包。旧日志仅含 imu_ori 时无法区分。

空间平移使用相机帧速度前馈、位置反馈和剩余距离刹车。PC 在 IMU 模式以当前关节为逆解参考，位置残差超过 4 mm 时拒绝该步。平移速度归零后固定位置基准，漂移超过 15 mm 时结束遥操作。重新接管前请检查姿态和工作空间。

### 启动时校准消失

先校准后启动遥操作或先启动后校准均可。正常启动保留校准，点「开始六自由度跟随」时再以最新手机姿态、相机位置及末端回读建立基准。启动后若日志显示 fsm_ENABLED 且 ticks 为 0，请确认 PC 服务已重启加载新版控制器。跟随前显示的回读时间是手机距上次收到新状态的间隔，不代表网络往返时延。

### 手腕旋转中心补偿

1. 结束遥操作，进入「6D 平移＋旋转」，等待定位正常。打开「调参 / 记录」里的「手腕旋转中心」。标定与预览不向机械臂发送动作。
2. 手腕靠在固定支点上，保持握姿，点「开始标定 · 8 秒」。先等 1 秒，再按倒计时分别左右转动、上下俯仰约 ±25°。只沿一轴转动无法确定中心。
3. 成功后，回到舒适姿势，点「预览归零」。观察原地转动时的补偿后位移，再试小幅平移。若原地转动时数值仍明显增大，请重新标定或关闭补偿。预览归零只改变显示参考点。
4. 关闭设置，完成姿态校准、开始遥操作和跟随。补偿 XYZ 是按旋转中心修正后的基座系位移，单位 mm。离合恢复时重新建立相对基准。换手或握姿改变时需重标。退出 6D、断开连接或进入后台会清除补偿，重新标定失败也不会沿用旧结果。

算法使用同一 ARFrame 的相机位置和旋转矩阵，拟合相机局部坐标下的固定偏移。若样本不足、多轴运动不足、偏移超过 32 cm、均方根误差超过 6 mm 或单帧残差达到 18 mm，会拒绝结果。以旋转为主且剩余位移较小时，额外增加最多 2 mm 的平移死区。手腕并非理想刚性支点，真实平移与转动仍可能相互影响。

### 6D 快速档

停止跟随后打开「调参 / 记录 → 跟随模式」，选择「快速」。它缩短平移滤波时间并提高速度前馈与位置反馈，保留原有移动比例、刹车、速度与加速度限制。默认智能档。6D 快速档和手动摇杆档位相互独立；噪声明显或网络延迟较大时建议使用标准档。

### 手动旋转时的位置保持

仅操作 Pitch、Yaw 或 Roll 时，PC 自动记录平移停止时的末端 XYZ，旋转过程中持续使用这个基准。主动推 XY 或 Z 时释放位置锁，平移减速至零且仍有旋转输入时在新位置重新锁定。全部回中并完成减速后不再追踪旧位置。遥测中的 xyz_hold 表示位置锁生效，position_recovery 表示偏移超过 2 mm，正在减慢旋转。偏移达到 7 mm 时暂停旋转并优先纠偏，超过 15 mm 时结束会话。锁定点是机器人模型配置的末端参考点，夹爪尖端若与参考点不重合仍会随转动划弧。
