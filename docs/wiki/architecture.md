---
title: AeroSim 運行時架構
aliases:
  - AeroSim runtime architecture
status: maintained
sources:
  - project.godot
  - levels/smoke/smoke.tscn
  - src/native/register_types.cpp
  - common/flight/flight_runtime.gd
  - common/flight/time_trial.gd
  - common/flight/hardware_config.gd
  - common/flight/camera_profile.gd
  - common/flight/drone_visual_loader.gd
  - common/rpc/airsim_coordinate_contract.gd
  - common/rpc/airsim_session.gd
  - common/rpc/airsim_sensor_suite.gd
  - common/gsp/gsp_launcher.gd
  - common/gsp/gsp_panel.html
  - README.md
  - docs/dataset_recording.md
  - levels/free_flight/terrain3d_range.tscn
  - assets/third_party/terrain3d/asset_notes.md
  - scripts/check_third_party_terrain_integrity.py
  - .github/workflows/ci.yml
  - tests/gut/test_flight_runtime_load.gd
  - tests/headless/gsp_launch_contract.gd
last_verified: 2026-12-23
---

# AeroSim 運行時架構

Godot 擁有場景、Jolt 碰撞與呈現；原生 C++ 核心擁有確定性飛行、控制、感測器與重播。
兩者由 GDExtension 與 `FlightRuntime` 連接；`FlightRuntime` 是 composition root，不是純 UI。

```mermaid
flowchart TD
    Project[project.godot] --> Scene[Godot scene / RigidBody3D / Jolt]
    Scene --> Runtime[FlightRuntime]
    Runtime --> Native[AeroSimNative GDExtension]
    Native --> Core[C++ deterministic simulation\nflight control / aero / IMU / collision / replay]
    Config[drone JSON + schema] --> HardwareConfig[HardwareConfig]
    HardwareConfig --> Runtime
    HardwareConfig --> Native
    Runtime --> AirSim[AirSim msgpack RPC\nLab Mode]
    Runtime --> PX4[PX4 MAVLink / HIL bridge]
    Runtime --> Dataset[Dataset Recording]
    Runtime -. debug-session local service .-> GSP[Ground Station Panel\nindependent local file client]
    GSP -. later loopback channel .-> Runtime
    PX4 --> Native
    Runtime --> Evidence[headless smoke / GUT]
    Core --> Evidence
```

## 擁有權與資料流

| 層 | 擁有什麼 | 不應擁有什麼 |
| --- | --- | --- |
| Godot scene / Jolt | Node3D、RigidBody3D、collision contact、camera、UI、reference environment 的呈現。 | 對外座標約定與 deterministic flight truth。 |
| FlightRuntime | 組合 Godot、native、input、config、AirSim、PX4 與 replay 的時序。 | 把 flight core 複製成 GDScript。 |
| AeroSimNative | simulation integration、flight controller、aerodynamics、IMU、collision authority handoff、telemetry、replay。 | Godot scene graph 與 UI。 |
| HardwareConfig + drone JSON | 機體物理與硬體參數的來源與驗證。 | 任意 runtime hard-coded airframe constants。 |
| AirSim / PX4 adapters | 把 external command、sensor payload、actuator output 轉進同一 runtime/vehicle context。 | 繞過 public coordinate contract 直接操作 Godot axes。 |
| Ground Station Panel (GSP) | 在 debug build 的 session 內，以獨立、自包含的本機 `file://` panel bundle 補充開發調參與後續 telemetry/replay 工作。 | 不取代 Godot 內的 Operations Dashboard，也不在 release build 啟動。 |

### GSP 與 Operations Dashboard 的邊界

Operations Dashboard 是 Godot 內的 operator-facing UI：它跟著 Player/Lab Mode、同一個
simulation session 與 native authority，負責 vehicle、telemetry、sensor、recording 與
environment 的狀態操作。GSP 是 development-only 的第二個 native Wayland client，供 paused、
post-flight 或 second-screen tuning 使用；debug session 啟動時會建立本機服務與
`common/gsp/gsp_panel.html` 的副本，暫停選單的使用者動作才開啟面板。GSP 不建立第二份 simulation、telemetry、
coordinate 或 replay authority。

GSP 沒有啟動參數：`GspLauncher` 會在使用者操作時建立本機服務並安裝
bundle，但不會自動開啟瀏覽器。Wayland 不允許應用程式強迫另一個應用程式取得焦點，因此
面板一律由使用者動作開啟。只要 runtime 掛著 `GspLauncher`，暫停選單就會建立
`OPEN GSP PANEL`、`COPY GSP URL` 兩個入口與一個狀態標籤；本機服務尚未就緒時這些控制項
仍然存在，按下時才即時嘗試啟動。狀態標籤只顯示就緒、不可用、已送出開啟請求或已複製網址，
帶 session token 的 URL 不會出現在 HUD。這些控制項屬於 paused／post-flight 的 workstation
入口，不改變飛行中的控制路徑。

### 機體軸與呈現層對齊

runtime 內部的機體約定是 **+X forward、+Z right、+Y up**，而 Godot `Camera3D` 沿 local −Z
看。兩者的差異只在呈現層的單一常數（`FPV_CAMERA_BODY_ALIGNMENT`）處理，主／副 FPV 相機
共用同一個轉換，不各自翻軸。這與對外的 NED／FRD 契約是兩件事：這裡只描述 Godot 內的
camera 與模型擺放。

| 呈現元素 | 對齊規則 | 證據 |
| --- | --- | --- |
| FPV（主／副 chase camera） | 先轉進機體約定，再套用飛行員設定的 camera angle。 | `test_player_cameras_align_with_the_frd_forward_axis` |
| 第三人稱相機 | 位於機體 −X 後上方，且只跟隨水平朝向；機體 pitch／roll 不會讓它繞著飛機轉，機體接近垂直時退回由 +Z right 推得的水平朝向。 | `test_third_person_camera_does_not_orbit_with_body_pitch`、headless smoke 的 body-frame offset 檢查 |
| 玩家自機的可見性 | 自機 mesh 位於獨立 render layer；玩家在地圖內時，主 FPV 相機會剔除這一層，第三人稱相機仍看得到自機，主 FPV 相機也仍看得到副機。 | `test_fpv_excludes_own_airframe_and_keeps_external_camera_visibility` |
| 匯入的機體模型 | 機鼻對齊機體 +X。模型 AABB 由四支外伸機臂主導，不是機鼻方向的證據；以 nose 側的頂點密度判定。 | `test_imported_drone_nose_aligns_with_the_frd_forward_axis` |

FPV 的 camera angle 與 FOV 由 `config/drones/*.json` 的 `fpv` 區塊與 `HardwareConfig` 出廠
預設提供，並且飛行中可由 camera 面板調整。`Camera3D.fov` 在預設 `keep_aspect = KEEP_HEIGHT`
下是**垂直** FOV，因此設定值不可當成水平視角讀。目前出廠預設與 `5_inch_6s` 是 camera angle
0°、vertical FOV 90°，`5_inch_6s_race` 維持 45° 傾角。

### Time Trial 的判定與呈現

`common/flight/time_trial.gd` 擁有 checkpoint 順序、經過時間、各 checkpoint 通過時間與完成判定；
`FlightRuntime` 從地圖的 `TimeTrial` 節點讀取路線並呈現結果：

- 場景中只顯示目前目標的標記與目標環；HUD 提示顯示機體到目標的距離，目標在畫面外時加上方向箭頭，
  暫停時隱藏。
- 完成畫面列出分段時間、本次最佳與差距。最佳成績依「地圖＋出生點」分開，只存在
  `FlightRuntime` 的記憶體中；demo flight 不計入。
- Reset 會清除計時與 checkpoint 進度，並把目標環移回第一個 checkpoint。

證據是 `tests/gut/test_flight_runtime_load.gd` 的 `test_trial_guidance_*`。這些行為不代表 CAP-006
已通過。

## 四個重要時序

### 1. 內建 flight-controller tick

```mermaid
sequenceDiagram
    participant Godot as Godot physics step
    participant Runtime as FlightRuntime
    participant Native as AeroSimNative
    Godot->>Runtime: _physics_process(delta)
    Runtime->>Native: sync state + selected control mode
    Native->>Native: Angle / Acro / Altitude Hold + aero + IMU
    Native-->>Runtime: state, telemetry, collision authority
    Runtime-->>Godot: apply presentation / RigidBody3D handoff
```

### 2. PX4 lockstep tick

```mermaid
sequenceDiagram
    participant PX4 as PX4 SITL
    participant Bridge as PX4 bridge
    participant Runtime as FlightRuntime
    participant Native as AeroSimNative
    PX4->>Bridge: MAVLink actuator output
    Bridge->>Runtime: validated actuator command
    Runtime->>Native: PX4 actuator simulation step
    Native-->>Runtime: vehicle state + sensor snapshot
    Runtime->>Bridge: publish simulation-time sensor data
    Bridge-->>PX4: MAVLink sensor update
```

### 3. AirSim command

```mermaid
sequenceDiagram
    participant Client as AirSim 1.8.1 client
    participant RPC as RPC server
    participant Runtime as FlightRuntime
    participant Native as AeroSimNative
    Client->>RPC: supported command for named vehicle
    RPC->>RPC: validate settings, vehicle, NED/FRD/SI payload
    RPC->>Runtime: command in shared vehicle context
    Runtime->>Native: apply deterministic step
    Native-->>Runtime: state / sensor result
    Runtime-->>RPC: explicit result or explicit unsupported error
    RPC-->>Client: AirSim-compatible response
```

### 4. Flight Replay

```mermaid
sequenceDiagram
    participant Runtime as FlightRuntime
    participant Native as AeroSimNative
    participant Record as replay record
    Runtime->>Native: record input, mode, collision and operation
    Native->>Record: checkpointed deterministic session data
    Runtime->>Native: replay same configuration and inputs
    Native-->>Runtime: comparison result / divergence evidence
```

## Contract Atlas

| 契約 | 白話用途 | 擁有者 | 權威來源 | 證據與驗證 | 狀態 |
| --- | --- | --- | --- | --- | --- |
| External Coordinate Contract | 所有 public spatial payload 只用 NED／FRD／SI；Godot Y-up 留在內部。 | coordinate contract module | `common/rpc/airsim_coordinate_contract.gd`、ADR 0011 | coordinate contract GUT fixtures | Confirmed target |
| GDScript ↔ native boundary | Godot 透過註冊的 `AeroSimNative` methods 操作原生核心。 | GDExtension binding | `src/native/register_types.cpp`、`src/native/aerosim_native.cpp` | native binding、headless smoke | Foundation |
| airframe configuration | JSON/schema 參數同時驅動 Godot runtime 與 native models。 | HardwareConfig | `config/drone_schema.json`、`config/drones/`、`common/flight/hardware_config.gd` | hardware configuration native tests | Foundation |
| AirSim / PX4 boundary | AirSim command 與 PX4 actuator 都進同一 vehicle/runtime context。 | RPC server / PX4 bridge | `common/rpc/airsim_rpc_server.gd`、`common/rpc/px4_sitl_bridge.gd`、compatibility manifest | RPC、PX4 bridge、coordinate tests | Confirmed target |
| Sensor Timebase | sensor timestamp 只取 simulation time；pause 不會偷走時間。 | AirSimSession / sensor suite | `common/rpc/airsim_session.gd`、`common/rpc/airsim_sensor_suite.gd` | sensor rate、pause 與 deterministic fixture tests | Confirmed target |
| Replay / Dataset boundary | replay 重建控制與條件；dataset 保留時間對齊觀測，兩者不可互稱。 | native replay / recording pipeline | `src/native/aerosim_native.cpp`、`docs/dataset_recording.md` | replay integration 與 dataset validation | Foundation / Confirmed target |

## 改動後跑什麼

| 改動範圍 | 先讀 | 首選驗證 |
| --- | --- | --- |
| native flight / aero / collision / IMU / replay | native core 與 hardware config | `tests/native/test_*.cpp`、`scripts/test_native.sh` |
| Godot ↔ GDExtension boundary | FlightRuntime、AeroSimNative binding | headless smoke |
| 玩家相機、機體模型擺放與 FPV 預設 | 本頁「機體軸與呈現層對齊」、`common/flight/camera_profile.gd`、`common/flight/drone_visual_loader.gd` | `tests/gut/test_flight_runtime_load.gd` 的相機與機鼻對齊測試、headless smoke 的 body-frame offset 檢查 |
| AirSim / PX4 / coordinates | coordinate contract、RPC server、PX4 bridge | 對應 GUT 與 headless integration harness |
| Free Flight 地圖場景與視覺資產 | `levels/free_flight/` 的場景，以及 `assets/third_party/terrain3d/asset_notes.md` 記錄的 write boundary：third-party terrain 目錄為唯讀，authoring pass 只寫入 `assets/maps/terrain3d_range/data/` | `tests/headless/terrain3d_range_smoke.gd`、`tests/headless/industrial_yard_renderer_smoke.gd`（兩者除結構外，也檢查可見 Kenney 資產每個 surface 都帶 albedo texture）；`scripts/check_third_party_terrain_integrity.py` 在 CI 內把 vendored region 對照 asset_notes.md 記錄的 SHA-256，編輯器重存造成的位元改寫會讓 build 失敗 |
| Linux 綜合 gate | CI 與驗收規則 | `scripts/verify_issue_11.sh` |
