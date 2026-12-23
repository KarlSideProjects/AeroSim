extends GutTest

const InputProfiles = preload("res://common/flight/input_profiles.gd")
const GamepadDeviceState = preload("res://common/flight/gamepad_device_state.gd")
const CollisionProbeBody = preload("res://common/flight/collision_probe_body.gd")
const RatesProfile = preload("res://common/flight/rates_profile.gd")
const LanguageProfile = preload("res://common/flight/language_profile.gd")
const Localization = preload("res://common/flight/localization.gd")
const AirSimSession = preload("res://common/rpc/airsim_session.gd")
const AirSimCameraSurface = preload("res://common/rpc/airsim_camera_surface.gd")
const EnvironmentState = preload("res://common/rpc/environment_state.gd")
const AirSimSensorSuite = preload("res://common/rpc/airsim_sensor_suite.gd")
const AirSimRpcServer = preload("res://common/rpc/airsim_rpc_server.gd")
const Px4SitlBridge = preload("res://common/rpc/px4_sitl_bridge.gd")
const TimeTrial = preload("res://common/flight/time_trial.gd")
const OsdProfile = preload("res://common/flight/osd_profile.gd")
const FlightRuntime = preload("res://common/flight/flight_runtime.gd")
const DroneVisualLoader = preload("res://common/flight/drone_visual_loader.gd")
const SmokeScene = preload("res://levels/smoke/smoke.tscn")
const StatusDiagramDebug = preload("res://common/flight/status_diagram_debug.gd")


class FakeDemoGspLauncher:
    extends Node

    var demo_open_calls := 0

    func open_demo_panel() -> Dictionary:
        demo_open_calls += 1
        return {"ok": true}


class FakeNative:
    extends RefCounted

    var disarmed := false
    var armed := false
    var collision_angle_arguments: Dictionary = {}

    func flight_control_armed() -> bool:
        return armed

    func arm_flight_control(_timestamp: float) -> bool:
        armed = true
        return true

    func flight_control_arm_reject_code() -> String:
        return ""

    func disarm_flight_control() -> void:
        disarmed = true

    func reset_flight() -> void:
        armed = false

    func hardware_power_diagnostics() -> Dictionary:
        return {"hover_throttle": 0.30}

    func sync_flight_state(
        _position_x: float,
        _position_y: float,
        _position_z: float,
        _orientation_x: float,
        _orientation_y: float,
        _orientation_z: float,
        _orientation_w: float,
        _velocity_x: float,
        _velocity_y: float,
        _velocity_z: float,
        _angular_velocity_x: float,
        _angular_velocity_y: float,
        _angular_velocity_z: float
    ) -> void:
        pass

    func step_collision_angle_mode(
        _physics_hz: int,
        _substep_hz: int,
        throttle: float,
        roll: float,
        pitch: float,
        yaw_rate: float,
        _touching: bool,
        _normal_x: float,
        _normal_y: float,
        _normal_z: float,
        _impulse_x: float,
        _impulse_y: float,
        _impulse_z: float,
        _restitution: float,
        _velocity_x: float,
        _velocity_y: float,
        _velocity_z: float,
        _angular_velocity_x: float,
        _angular_velocity_y: float,
        _angular_velocity_z: float,
        _energy_limit: float
    ) -> PackedFloat64Array:
        collision_angle_arguments = {
            "throttle": throttle,
            "roll": roll,
            "pitch": pitch,
            "yaw_rate": yaw_rate,
            "touching": _touching,
        }
        var row := PackedFloat64Array()
        row.resize(17)
        row[7] = 1.0
        return row


class FakeTelemetryNative extends FakeNative:
    func telemetry_snapshot() -> Dictionary:
        return {"publish_count": 1, "timestamp_us": 1, "motors": []}


class CollisionHandoffNative extends FakeNative:
    var sync_calls := 0
    var step_calls := 0
    var jolt_handoff_next := true

    func sync_flight_state(..._args) -> void:
        sync_calls += 1

    func step_collision_angle_mode(..._args) -> PackedFloat64Array:
        step_calls += 1
        var row := PackedFloat64Array()
        row.resize(17)
        row[7] = 1.0
        row[12] = 1.0 if jolt_handoff_next else 0.0
        jolt_handoff_next = false
        return row


class Px4CollisionBoundaryNative extends FakeNative:
    var px4_touching_arguments: Array[bool] = []
    var px4_resolved_velocity_inputs: Array[Vector3] = []
    var lift_readiness := {
        "valid": true,
        "ready": false,
        "projected_lift_newtons": 0.0,
        "required_lift_newtons": 1.0,
    }
    var probe_vertical_velocity := 0.0
    var probe_is_jolt := false

    func px4_support_lift_readiness(..._arguments) -> Dictionary:
        return lift_readiness.duplicate(true)

    func step_collision_px4_actuator_mode(...arguments) -> PackedFloat64Array:
        px4_touching_arguments.append(bool(arguments[6]))
        px4_resolved_velocity_inputs.append(Vector3(float(arguments[14]), float(arguments[15]), float(arguments[16])))
        var row := PackedFloat64Array()
        row.resize(17)
        row[7] = 1.0
        row[9] = probe_vertical_velocity
        row[12] = 1.0 if probe_is_jolt else 0.0
        return row


class ResetRecordingNative extends FakeNative:
    var reset_operation_count := 0
    var environment_record_count := 0
    var reset_flight_count := 0
    var disarm_count := 0
    var replay_event_order: Array[String] = []
    var replay_timestamps: Array[int] = []

    func reset_flight() -> void:
        reset_flight_count += 1
        super.reset_flight()

    func disarm_flight_control() -> void:
        disarm_count += 1
        super.disarm_flight_control()

    func record_replay_simulation_operation(timestamp_us: int, operation: int, _value: float) -> Dictionary:
        replay_event_order.append("reset" if operation == 4 else "operation_%d" % operation)
        replay_timestamps.append(timestamp_us)
        if operation == 5:
            reset_operation_count += 1
        return {"ok": true}

    func configure_wind(_config: Dictionary) -> void:
        pass

    func record_replay_environment(timestamp_us: int, _state_json: String) -> Dictionary:
        replay_event_order.append("environment")
        replay_timestamps.append(timestamp_us)
        environment_record_count += 1
        return {
            "ok": true,
            "event_identity": {
                "timestamp_us": timestamp_us,
                "physics_tick": 0,
                "event_order": replay_event_order.size() - 1,
                "type": "environment",
            },
        }


class ArmRejectingNative extends FakeNative:
    var arm_attempt_count := 0

    func arm_flight_control(_timestamp: float) -> bool:
        arm_attempt_count += 1
        return false

    func flight_control_arm_reject_code() -> String:
        return "test_arm_rejected"


class ArmPreservingResetNative extends ResetRecordingNative:
    var arm_attempt_count := 0

    func reset_flight() -> void:
        # Match AeroSimNative: reset clears flight state but retains arming.
        reset_flight_count += 1

    func arm_flight_control(_timestamp: float) -> bool:
        arm_attempt_count += 1
        armed = true
        return true

    func disarm_flight_control() -> void:
        disarm_count += 1
        disarmed = true
        armed = false


class PreArmedRejectingNative extends ArmRejectingNative:
    func reset_flight() -> void:
        # Match AeroSimNative reset semantics so commit owns the disarm.
        pass

    func disarm_flight_control() -> void:
        disarmed = true
        armed = false


class FailingStepNative:
    extends FakeNative

    var step_calls := 0
    var sync_calls := 0

    func sync_flight_state(
        _position_x: float,
        _position_y: float,
        _position_z: float,
        _orientation_x: float,
        _orientation_y: float,
        _orientation_z: float,
        _orientation_w: float,
        _velocity_x: float,
        _velocity_y: float,
        _velocity_z: float,
        _angular_velocity_x: float,
        _angular_velocity_y: float,
        _angular_velocity_z: float
    ) -> void:
        sync_calls += 1

    func step_collision_angle_mode(
        _physics_hz: int,
        _substep_hz: int,
        _throttle: float,
        _roll: float,
        _pitch: float,
        _yaw_rate: float,
        _touching: bool,
        _normal_x: float,
        _normal_y: float,
        _normal_z: float,
        _impulse_x: float,
        _impulse_y: float,
        _impulse_z: float,
        _restitution: float,
        _velocity_x: float,
        _velocity_y: float,
        _velocity_z: float,
        _angular_velocity_x: float,
        _angular_velocity_y: float,
        _angular_velocity_z: float,
        _energy_limit: float
    ) -> PackedFloat64Array:
        step_calls += 1
        return PackedFloat64Array()


class FailingAtomicNative:
    extends RefCounted

    var step_calls := 0
    var error := ""

    func flight_control_armed() -> bool:
        return true

    func step_angle_mode(_physics_hz: int, _substep_hz: int, _throttle: float, _roll: float, _pitch: float, _yaw: float) -> PackedFloat64Array:
        step_calls += 1
        error = "AeroSimNative.step_angle_mode: InvalidControlOutput: simulation"
        return PackedFloat64Array()

    func last_step_error() -> String:
        return error


class SuccessfulAtomicNative:
    extends RefCounted

    var step_calls := 0

    func flight_control_armed() -> bool:
        return true

    func step_angle_mode(_physics_hz: int, _substep_hz: int, _throttle: float, _roll: float, _pitch: float, _yaw: float) -> PackedFloat64Array:
        step_calls += 1
        var row := PackedFloat64Array()
        row.resize(17)
        row[7] = 1.0
        return row

    func a5_downwash_configuration() -> Dictionary:
        return {}

    func last_step_error() -> String:
        return ""


class SecondaryAtomicNative:
    extends RefCounted

    var sync_calls := 0
    var step_calls := 0
    var error := ""

    func flight_control_armed() -> bool:
        return true

    func sync_flight_state(_position_x: float, _position_y: float, _position_z: float, _orientation_x: float, _orientation_y: float, _orientation_z: float, _orientation_w: float, _velocity_x: float, _velocity_y: float, _velocity_z: float, _angular_x: float, _angular_y: float, _angular_z: float) -> void:
        sync_calls += 1

    func step_collision_angle_mode(_physics_hz: int, _substep_hz: int, _throttle: float, _roll: float, _pitch: float, _yaw: float, _touching: bool, _normal_x: float, _normal_y: float, _normal_z: float, _impulse_x: float, _impulse_y: float, _impulse_z: float, _restitution: float, _velocity_x: float, _velocity_y: float, _velocity_z: float, _angular_x: float, _angular_y: float, _angular_z: float, _energy_limit: float) -> PackedFloat64Array:
        step_calls += 1
        error = "AeroSimNative.step_collision_angle_mode: InvalidControlOutput: simulation"
        return PackedFloat64Array()

    func last_step_error() -> String:
        return error

    func set_a5_downwash_model(_enabled: bool, _radius: float, _coeff_1: float, _coeff_2: float, _coeff_3: float) -> bool:
        return true


class FakeBodyDragPanel extends Node:
    var blind_mode := false
    var paused := false

    func set_blind_mode(value: bool) -> void:
        blind_mode = value

    func set_paused(value: bool) -> void:
        paused = value


class FakeTakeoffBody extends RefCounted:
    var global_position := Vector3.ZERO
    var linear_velocity := Vector3.ZERO
    var angular_velocity := Vector3.ZERO
    var freeze := true
    var sleeping := true

    func reset_contact() -> void:
        pass

    func apply_native_state(position: Vector3, _orientation: Quaternion, velocity: Vector3, _angular: Vector3) -> void:
        global_position = position
        linear_velocity = velocity


class UnacknowledgedResetBody extends RefCounted:
    var global_position := Vector3.ZERO
    var global_transform := Transform3D.IDENTITY
    var linear_velocity := Vector3.ZERO
    var angular_velocity := Vector3.ZERO
    var freeze := true
    var sleeping := true

    func reset_contact() -> void:
        pass

    func queue_reset_state(_position: Vector3, _orientation: Quaternion, token: int) -> int:
        return token

    func reset_acknowledged(_token: int) -> bool:
        return false


class QuickFlyRuntime extends FlightRuntime:
    var reset_to_spawn_calls := 0

    func _ready() -> void:
        pass

    func reset_to_spawn(rpc_owned_reset: bool = false) -> bool:
        reset_to_spawn_calls += 1
        return super.reset_to_spawn(rpc_owned_reset)


class GraphicsTestRuntime extends FlightRuntime:
    func _load_and_validate_airsim_settings() -> Dictionary:
        return {
            "SettingsVersion": 1.2,
            "SimMode": "Multirotor",
            "RpcEnabled": false,
        }


class ResetPublicationRuntime extends FlightRuntime:
    var kinematic_reset_count := 0

    func _reset_secondary_kinematic_contexts() -> void:
        kinematic_reset_count += 1
        super._reset_secondary_kinematic_contexts()


class ArmOrderingRuntime extends FlightRuntime:
    var pause_values: Array[bool] = []

    func set_paused(value: bool, sync_session: bool = true) -> void:
        pause_values.append(value)
        super.set_paused(value, sync_session)


class CountingTimeTrial extends TimeTrial:
    var reset_count := 0

    func reset() -> void:
        reset_count += 1
        super.reset()


class FakeDeviceState:
    extends GamepadDeviceState.DeviceState

    var supported := true

    func _init(is_supported: bool = true) -> void:
        supported = is_supported

    func is_joy_known(device_id: int) -> bool:
        return supported and device_id == 7

    func connected_joypads() -> Array[int]:
        return [7]

    func joy_name(_device_id: int) -> String:
        return "Xbox Controller" if supported else "Unknown Controller"


class FakeLicenseProvider extends Node:
    var snapshot: Dictionary
    var activation_result: Dictionary = {"ok": true}
    var refresh_result: Dictionary = {"ok": true}
    var activation_snapshot: Dictionary = {}
    var refresh_snapshot: Dictionary = {}
    var activation_calls := 0
    var refresh_calls := 0

    func _init(status: String, last_online_result := "never", fatal: Dictionary = {}) -> void:
        snapshot = {
            "ok": status in ["online_valid", "offline_grace_valid", "not_activated"],
            "status": status,
            "last_online_result": last_online_result,
        }
        if not fatal.is_empty():
            snapshot["fatal"] = fatal

    func get_snapshot() -> Dictionary:
        return snapshot.duplicate(true)

    func activate(_license_key: String) -> Dictionary:
        activation_calls += 1
        if not activation_snapshot.is_empty():
            snapshot = activation_snapshot.duplicate(true)
        return activation_result.duplicate(true)

    func refresh_online() -> Dictionary:
        refresh_calls += 1
        if not refresh_snapshot.is_empty():
            snapshot = refresh_snapshot.duplicate(true)
        return refresh_result.duplicate(true)


class RecoverySettingsStore:
    extends RefCounted

    var save_called := false
    var retained_document := {
        "schema_version": 1,
        "confirmed_gamepad": null,
        "rates": null,
        "osd": null,
        "camera": null,
        "language": {"locale": "en"},
        "quality": null,
    }

    func load_document() -> Dictionary:
        return {"ok": false, "error": "settings recovery required", "document": retained_document, "recovered": true}

    func save_document(_candidate: Dictionary) -> Dictionary:
        save_called = true
        return {"ok": true, "error": "", "document": retained_document}


class GamepadSchemaRecoverySettingsStore extends RecoverySettingsStore:
    func load_document() -> Dictionary:
        return {"ok": false, "error": "unsupported confirmed_gamepad schema", "document": retained_document, "recovered": true}


class PersistedGamepadSettingsStore:
    extends RefCounted

    var document: Dictionary

    func _init(profile: Dictionary) -> void:
        document = {
            "schema_version": 1,
            "confirmed_gamepad": profile,
            "rates": null,
            "osd": null,
            "camera": null,
            "language": {"locale": "en"},
            "quality": null,
        }

    func load_document() -> Dictionary:
        return {"ok": true, "error": "", "document": document, "recovered": false}


class QualitySettingsStore:
    extends RefCounted

    var document: Dictionary
    var save_calls := 0
    var fail_save := false
    var factory_reset_calls := 0
    var fail_factory_reset := false

    var save_called: bool:
        get:
            return save_calls > 0

    func _init(render_scale: Variant) -> void:
        var quality = null if render_scale == null else {"schema_version": 1, "render_scale": render_scale}
        document = {
            "schema_version": 1,
            "confirmed_gamepad": null,
            "rates": null,
            "osd": null,
            "camera": null,
            "language": null,
            "quality": quality,
        }

    func load_document() -> Dictionary:
        return {"ok": true, "error": "", "document": document.duplicate(true), "recovered": false}

    func save_document(candidate: Dictionary) -> Dictionary:
        save_calls += 1
        if fail_save:
            return {"ok": false, "error": "test save failure", "document": document}
        document = candidate.duplicate(true)
        return {"ok": true, "error": "", "document": document, "recovered": false}

    func factory_reset() -> Dictionary:
        factory_reset_calls += 1
        if fail_factory_reset:
            return {"ok": false, "error": "test factory reset failure", "document": document}
        document = {
            "schema_version": 1,
            "confirmed_gamepad": null,
            "rates": null,
            "osd": null,
            "camera": null,
            "language": null,
            "quality": null,
        }
        return {"ok": true, "error": "", "document": document, "recovered": false}


func _graphics_runtime_with_store(render_scale: Variant) -> FlightRuntime:
    var runtime := SmokeScene.instantiate() as FlightRuntime
    runtime.set_script(GraphicsTestRuntime)
    get_tree().root.add_child(runtime)
    autofree(runtime)
    runtime.settings_store = QualitySettingsStore.new(render_scale)
    runtime._load_player_settings()
    return runtime


func _locale_runtime_with_store() -> FlightRuntime:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime.settings_store = QualitySettingsStore.new(null)
    runtime._load_player_settings()
    return runtime


func _native_runtime_available() -> bool:
    if ClassDB.class_exists("AeroSimNative"):
        return true
    pending("native extension is intentionally unavailable in GUT recovery mode")
    return false


func _send_ui_action(action: String, device: int = -1) -> void:
    for pressed in [true, false]:
        var event := InputEventAction.new()
        event.action = action
        event.device = device
        event.pressed = pressed
        event.strength = 1.0
        Input.parse_input_event(event)


func _send_ui_action_and_wait(action: String, device: int = -1) -> void:
    _send_ui_action(action, device)
    await get_tree().process_frame


func _flight_exit_event(use_gamepad: bool) -> InputEvent:
    if use_gamepad:
        var gamepad_event := InputEventJoypadButton.new()
        gamepad_event.button_index = JOY_BUTTON_B
        gamepad_event.pressed = true
        return gamepad_event
    var key_event := InputEventKey.new()
    key_event.keycode = KEY_ESCAPE
    key_event.physical_keycode = KEY_ESCAPE
    key_event.pressed = true
    return key_event


func _controller_monitor_runtime() -> FlightRuntime:
    var runtime := FlightRuntime.new()
    runtime.main_menu_layer = CanvasLayer.new()
    runtime.add_child(runtime.main_menu_layer)
    runtime._build_controller_settings_panel()
    runtime.controller_settings_panel.show()
    runtime.session_gamepad_device_id = 0
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.new()
    for axis_value in [
        {"axis": JOY_AXIS_LEFT_X, "value": 0.5},
        {"axis": JOY_AXIS_LEFT_Y, "value": -0.5},
        {"axis": JOY_AXIS_RIGHT_X, "value": 0.25},
        {"axis": JOY_AXIS_RIGHT_Y, "value": -0.75},
    ]:
        var event := InputEventJoypadMotion.new()
        event.device = 0
        event.axis = axis_value.axis
        event.axis_value = axis_value.value
        Input.parse_input_event(event)
    return runtime


func _runtime_with_missing_license_config() -> FlightRuntime:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime.development_license_bypass = false
    runtime._configure_license_provider({})
    return runtime


func _runtime_with_license_snapshot(status: String, last_online_result := "never", fatal: Dictionary = {}) -> FlightRuntime:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime.development_license_bypass = false
    var provider := FakeLicenseProvider.new(status, last_online_result, fatal)
    runtime.license_provider = provider
    runtime.add_child(provider)
    return runtime


func _licensed_runtime() -> FlightRuntime:
    var runtime := _runtime_with_license_snapshot("online_valid")
    runtime.gamepad_device_state = FakeDeviceState.new(false)
    return runtime


func _attach_runtime_ui(runtime: FlightRuntime) -> FlightRuntime:
    runtime._build_main_menu()
    runtime._build_flight_hud()
    for layer in [runtime.main_menu_layer, runtime.flight_hud_layer]:
        runtime.remove_child(layer)
        get_tree().root.add_child(layer)
        autofree(layer)
    return runtime


func _interactive_runtime() -> FlightRuntime:
    return _attach_runtime_ui(_licensed_runtime())


func _menu_runtime() -> FlightRuntime:
    var runtime := _licensed_runtime()
    autofree(runtime)
    runtime._build_main_menu()
    var menu_layer := runtime.main_menu_layer
    runtime.remove_child(menu_layer)
    get_tree().root.add_child(menu_layer)
    autofree(menu_layer)
    return runtime


func _runtime_with_startup_license_path(path: String) -> FlightRuntime:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime.development_license_bypass = false
    runtime._build_main_menu()
    runtime._build_flight_hud()
    runtime._configure_license_provider_from_path(path)
    return runtime


func _write_license_config(path: String, public_key_path: String) -> void:
    var file := FileAccess.open(path, FileAccess.WRITE)
    file.store_string(JSON.stringify({
        "schema_version": 1,
        "issue_endpoint": "https://license.example.test/issue",
        "verify_endpoint": "https://license.example.test/verify",
        "public_key_path": public_key_path,
        "allowed_kids": ["ubuntu-2026"],
        "state_path": "user://aerosim-task-1-fix-state.json",
    }))
    file.close()


func after_each() -> void:
    Localization.set_locale(LanguageProfile.DEFAULT_LOCALE)
    for path in [
        "user://aerosim-task-1-fix-missing-key.json",
        "user://aerosim-task-1-fix-state.json",
    ]:
        DirAccess.remove_absolute(path)
        DirAccess.remove_absolute("%s.tmp" % path)


func test_production_flight_runtime_script_loads_with_airsim_rpc_dependencies() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")

    assert_not_null(runtime_script)


func test_environment_reset_restores_map_authored_fog() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var map := Node3D.new()
    autofree(map)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    var world_environment := WorldEnvironment.new()
    world_environment.name = "AeroSimEnvironment"
    world_environment.environment = Environment.new()
    world_environment.environment.fog_enabled = true
    world_environment.environment.fog_density = 0.0025
    map.add_child(world_environment)

    runtime._apply_environment_visuals({"weather_enabled": false, "fog": 0.0, "time_of_day_enabled": false, "move_sun": true})

    assert_true(world_environment.environment.fog_enabled)
    assert_almost_eq(world_environment.environment.fog_density, 0.0025, 0.000001)


func test_terrain_range_missing_authored_environment_does_not_receive_a_blank_fallback() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var map := Node3D.new()
    autofree(map)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.loaded_map_id = "terrain3d_range"

    runtime._apply_environment_visuals({"weather_enabled": false, "fog": 0.0, "time_of_day_enabled": false, "move_sun": true})

    assert_null(map.get_node_or_null("AeroSimEnvironment"))
    assert_string_contains(runtime.last_error_message, "required AeroSimEnvironment")


func test_load_map_rejects_terrain_range_without_an_authored_environment() -> void:
    var runtime := _runtime_with_terrain_range_scene("res://tests/fixtures/maps/terrain_range_missing_environment.tscn")

    assert_false(runtime.load_map("terrain3d_range"))
    assert_null(runtime.loaded_map)
    assert_string_contains(runtime.last_error_message, "required AeroSimEnvironment")


func test_load_map_rejects_terrain_range_with_an_unresourced_environment() -> void:
    var runtime := _runtime_with_terrain_range_scene("res://tests/fixtures/maps/terrain_range_unresourced_environment.tscn")

    assert_false(runtime.load_map("terrain3d_range"))
    assert_null(runtime.loaded_map)
    assert_string_contains(runtime.last_error_message, "required AeroSimEnvironment")


func test_second_quick_fly_reuses_the_loaded_terrain_range_and_resets_spawn() -> void:
    var runtime := _quick_fly_runtime()

    runtime.quick_fly()
    await _await_reset_commit()
    var first_loaded_map := runtime.loaded_map
    var spawn := first_loaded_map.get_node("SpawnNorth") as Marker3D if first_loaded_map != null else null
    runtime.drone_body.global_position = Vector3(99.0, 99.0, 99.0)
    runtime.environment_state.apply({"rain": 0.75, "wind_preset": "severe"})
    runtime.quick_fly()
    runtime.accept_fallback()
    await _await_reset_commit()

    assert_not_null(first_loaded_map)
    assert_same(runtime.loaded_map, first_loaded_map)
    if runtime.loaded_map == first_loaded_map:
        assert_not_null(spawn)
        assert_eq(runtime.drone_body.global_position, spawn.global_position)
    assert_eq(runtime.loaded_map_wind_preset, "calm")
    assert_eq(float(runtime.environment_state.snapshot().rain), 0.0)
    assert_eq(String(runtime.environment_state.snapshot().wind_preset), "calm")


func test_second_quick_fly_with_an_active_profile_reuses_the_map_and_resets_once() -> void:
    var runtime := _quick_fly_runtime()
    runtime.gamepad_device_state = FakeDeviceState.new(true)
    runtime.session_gamepad_device_id = 7
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.xbox_default(7, runtime.gamepad_device_state)

    runtime.quick_fly()
    await _await_reset_commit()
    var first_loaded_map := runtime.loaded_map
    var spawn := first_loaded_map.get_node("SpawnNorth") as Marker3D if first_loaded_map != null else null
    var reset_calls_before: int = runtime.reset_to_spawn_calls
    runtime.drone_body.global_position = Vector3(99.0, 99.0, 99.0)
    runtime.environment_state.apply({"rain": 0.75, "wind_preset": "severe"})
    runtime.third_person_view = false
    runtime.quick_fly()
    await _await_reset_commit()

    assert_not_null(first_loaded_map)
    assert_same(runtime.loaded_map, first_loaded_map)
    assert_eq(runtime.reset_to_spawn_calls - reset_calls_before, 1)
    if spawn != null:
        assert_eq(runtime.drone_body.global_position, spawn.global_position)
    assert_eq(float(runtime.environment_state.snapshot().rain), 0.0)
    assert_eq(String(runtime.environment_state.snapshot().wind_preset), "calm")
    assert_true(runtime.third_person_view)

    assert_true(runtime.third_person_camera.current)
    assert_false(runtime.chase_camera.current)
    assert_same(runtime._airsim_camera_source(), runtime.chase_camera)


func test_cancelled_fallback_retains_the_preloaded_terrain_range_for_the_next_quick_fly() -> void:
    var runtime := _quick_fly_runtime()
    runtime.quick_fly()
    await _await_reset_commit()
    var retained_map := runtime.loaded_map
    var native := FakeNative.new()
    runtime.native = native
    native.armed = true
    runtime.takeoff_requested = true
    runtime.drone_body.freeze = false
    runtime._cancel_controller_route()

    assert_eq(runtime.screen, "main_menu")
    assert_same(runtime.loaded_map, retained_map)
    assert_eq(runtime.loaded_map_id, "terrain3d_range")
    assert_false(runtime.takeoff_requested)
    assert_true(runtime.paused)
    assert_true(runtime.drone_body.freeze)
    assert_true(native.disarmed)

    runtime.native = null
    runtime.quick_fly()
    await _await_reset_commit()

    assert_eq(runtime.screen, "fallback_prompt")
    assert_same(runtime.loaded_map, retained_map)


func test_cancelled_controller_confirmation_retains_the_preloaded_terrain_range() -> void:
    var runtime := _quick_fly_runtime()
    runtime.gamepad_device_state = FakeDeviceState.new(true)
    runtime._build_flight_hud()

    runtime.quick_fly()
    var retained_map := runtime.loaded_map
    var native := FakeNative.new()
    runtime.native = native
    native.armed = true
    runtime._cancel_controller_route()

    assert_eq(runtime.screen, "main_menu")
    assert_same(runtime.loaded_map, retained_map)
    assert_eq(runtime.loaded_map_id, "terrain3d_range")
    assert_true(runtime.paused)
    assert_true(runtime.drone_body.freeze)
    assert_true(native.disarmed)


func test_trial_guidance_tracks_checkpoints_finish_and_reset() -> void:
    var runtime := _quick_fly_runtime()
    runtime._build_flight_hud()
    assert_true(runtime.load_map("industrial_yard"))
    var route := runtime.loaded_map.get_node("TimeTrial")
    var ring := route.get_node("TargetRing") as MeshInstance3D
    var trial := runtime.time_trial
    trial.start()
    for position in trial.checkpoint_positions:
        assert_eq(ring.global_position, position)
        assert_false(route.get_node("Finish/FinishLabel").is_visible_in_tree())
        trial.advance(position, 1.0)
    assert_eq(ring.global_position, trial.finish_position)
    assert_true(route.get_node("Finish/FinishLabel").is_visible_in_tree())
    assert_string_contains(runtime.time_trial_status_label.text, runtime._t("ui.map.finish"))
    assert_string_contains(runtime.osd_labels["lap_checkpoint"].text, runtime._t("ui.map.finish"))
    trial.advance(trial.finish_position, 1.0)
    assert_false(ring.visible)

    assert_true(runtime.reset_to_spawn())
    await _await_runtime_reset_commit(runtime)
    assert_true(ring.visible)
    assert_eq(ring.global_position, trial.checkpoint_positions.front())


func test_trial_guidance_range_uses_drone_and_hides_on_pause() -> void:
    var runtime := _quick_fly_runtime()
    runtime._build_flight_hud()
    assert_true(runtime.load_map("industrial_yard"))
    runtime.screen = "flight"
    runtime.drone_body.global_position = runtime.time_trial.checkpoint_positions.front() + Vector3(3, 4, 0)
    runtime._refresh_flight_hud()
    assert_string_contains(runtime._trial_cue.text, "5.0 m")
    runtime.set_paused(true)
    runtime._refresh_flight_hud()
    assert_false(runtime._trial_cue.visible)


func test_trial_guidance_points_to_offscreen_targets_only() -> void:
    var runtime := _quick_fly_runtime()
    runtime._build_flight_hud()
    assert_true(runtime.load_map("industrial_yard"))
    runtime.screen = "flight"
    var camera := Camera3D.new()
    runtime.add_child(camera)
    camera.current = true
    var target: Vector3 = runtime.time_trial.checkpoint_positions.front()
    camera.global_position = target + Vector3(10, 0, -2)
    runtime._refresh_flight_hud()
    assert_true(runtime._trial_cue.text.begins_with("←"))
    camera.global_position = target + Vector3(0, -10, 1)
    runtime._refresh_flight_hud()
    assert_true(runtime._trial_cue.text.begins_with("↑"))
    camera.global_position = target + Vector3(0, 0, 10)
    runtime._refresh_flight_hud()
    assert_true(runtime._trial_cue.text.left(1).is_valid_int())


func test_trial_guidance_confirms_pass_until_simulation_advances() -> void:
    var runtime := _quick_fly_runtime()
    runtime._build_flight_hud()
    assert_true(runtime.load_map("industrial_yard"))
    runtime.screen = "flight"
    var trial := runtime.time_trial
    trial.start()
    trial.advance(trial.checkpoint_positions.front(), 2.75)
    assert_string_contains(runtime._trial_cue.text, "1/3 · 2.75 s")
    trial.advance(trial.checkpoint_positions.front(), 1.5)
    runtime._refresh_flight_hud()
    assert_false(runtime._trial_cue.text.contains("2.75 s"))
    trial.start()
    assert_true(trial.checkpoint_times.is_empty())


func test_trial_guidance_lists_individual_sectors_at_finish() -> void:
    var runtime := _quick_fly_runtime()
    runtime._build_flight_hud()
    assert_true(runtime.load_map("industrial_yard"))
    var trial := runtime.time_trial
    trial.start()
    trial.advance(trial.checkpoint_positions[0], 2.5)
    trial.advance(trial.checkpoint_positions[1], 1.25)
    trial.advance(trial.checkpoint_positions[2], 4.0)
    trial.advance(trial.finish_position, 3.0)
    assert_string_contains(runtime._finish_sectors.text, "2.50 · 1.25 · 4.00 · 3.00")


func _finish_test_run(runtime: FlightRuntime, seconds_per_leg: float) -> void:
    var trial := runtime.time_trial
    trial.start()
    for gate in trial.checkpoint_positions:
        trial.advance(gate, seconds_per_leg)
    trial.advance(trial.finish_position, seconds_per_leg)


func test_trial_guidance_best_survives_retry_and_separates_spawns() -> void:
    var runtime := _quick_fly_runtime()
    runtime._build_flight_hud()
    assert_true(runtime.load_map("industrial_yard"))
    _finish_test_run(runtime, 3.0)
    _finish_test_run(runtime, 4.0)
    assert_string_contains(runtime._finish_best.text, runtime._format("ui.finish.best", [12.0]))
    runtime.current_spawn_index = 1
    _finish_test_run(runtime, 5.0)
    assert_string_contains(runtime._finish_best.text, runtime._format("ui.finish.best", [20.0]))


func test_trial_guidance_compares_against_the_previous_best() -> void:
    var runtime := _quick_fly_runtime()
    runtime._build_flight_hud()
    assert_true(runtime.load_map("industrial_yard"))
    _finish_test_run(runtime, 4.0)
    assert_false(runtime._finish_delta.visible)
    _finish_test_run(runtime, 3.0)
    assert_string_contains(runtime._finish_delta.text, runtime._format("ui.finish.improved", [4.0]))
    _finish_test_run(runtime, 3.0)
    assert_string_contains(runtime._finish_delta.text, runtime._t("ui.finish.tied"))
    _finish_test_run(runtime, 3.25)
    assert_string_contains(runtime._finish_delta.text, runtime._format("ui.finish.slower", [1.0]))


func test_fpv_excludes_own_airframe_and_keeps_external_camera_visibility() -> void:
    var runtime := _quick_fly_runtime()
    runtime._configure_player_airframe()
    assert_true(runtime.load_map("industrial_yard"))
    runtime.screen = "flight"
    runtime.third_person_view = false
    runtime._update_chase_camera()
    var meshes: Array[Node] = runtime.drone_body.find_children("*", "MeshInstance3D", true, false)
    assert_false(meshes.is_empty())
    for mesh: MeshInstance3D in meshes:
        assert_eq(mesh.layers & runtime.chase_camera.cull_mask, 0)
        assert_ne(mesh.layers & runtime.third_person_camera.cull_mask, 0)
    var other := runtime.secondary_drone_body.get_node("DroneMesh") as MeshInstance3D
    assert_ne(other.layers & runtime.chase_camera.cull_mask, 0)
    runtime.screen = "main_menu"
    runtime._update_chase_camera()
    for mesh: MeshInstance3D in meshes:
        assert_ne(mesh.layers & runtime.chase_camera.cull_mask, 0)

func test_switching_to_industrial_yard_unloads_the_retained_terrain_range() -> void:
    var runtime := _quick_fly_runtime()
    runtime.quick_fly()
    var terrain_range := runtime.loaded_map
    runtime._cancel_controller_route()

    assert_true(runtime.load_map("industrial_yard"))

    assert_eq(runtime.loaded_map_id, "industrial_yard")
    assert_not_same(runtime.loaded_map, terrain_range)
    assert_not_null(runtime.loaded_map)

    await get_tree().process_frame

    assert_false(is_instance_valid(terrain_range))


func test_license_invalid_after_cancel_unloads_the_retained_terrain_range() -> void:
    var runtime := _quick_fly_runtime()
    runtime.quick_fly()
    var retained_map := runtime.loaded_map
    runtime._cancel_controller_route()
    (runtime.license_provider as FakeLicenseProvider).snapshot = {
        "ok": false,
        "status": "revoked",
        "last_online_result": "revoked",
    }

    runtime.quick_fly()

    assert_eq(runtime.screen, "license_blocked")
    assert_null(runtime.loaded_map)
    assert_eq(runtime.loaded_map_id, "")

    await get_tree().process_frame

    assert_false(is_instance_valid(retained_map))


func test_exit_after_cancel_disarms_freezes_and_unloads_the_retained_terrain_range() -> void:
    var runtime := _quick_fly_runtime()
    runtime.quit_on_exit = false
    runtime.quick_fly()
    var retained_map := runtime.loaded_map
    runtime._cancel_controller_route()
    var native := FakeNative.new()
    native.armed = true
    runtime.native = native
    runtime.takeoff_requested = true
    runtime.drone_body.freeze = false

    runtime.request_exit()

    assert_true(runtime.exit_requested)
    assert_eq(runtime.screen, "main_menu")
    assert_false(runtime.takeoff_requested)
    assert_true(runtime.paused)
    assert_true(runtime.drone_body.freeze)
    assert_true(native.disarmed)
    assert_false(native.armed)
    assert_null(runtime.loaded_map)
    assert_eq(runtime.loaded_map_id, "")

    await get_tree().process_frame

    assert_false(is_instance_valid(retained_map))


func test_other_maps_keep_the_runtime_weather_environment_fallback() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var map := Node3D.new()
    autofree(map)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.loaded_map_id = "industrial_yard"

    runtime._apply_environment_visuals({"weather_enabled": false, "fog": 0.0, "time_of_day_enabled": false, "move_sun": true})

    assert_not_null(map.get_node_or_null("AeroSimEnvironment"))


func _runtime_with_terrain_range_scene(scene_path: String) -> FlightRuntime:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime._map_scene_paths = FlightRuntime.MAP_SCENE_PATHS.duplicate()
    runtime._map_scene_paths["terrain3d_range"] = scene_path
    return runtime


func _quick_fly_runtime() -> FlightRuntime:
    var runtime := SmokeScene.instantiate() as FlightRuntime
    runtime.set_script(QuickFlyRuntime)
    runtime.development_license_bypass = false
    runtime.license_provider = FakeLicenseProvider.new("online_valid")
    runtime.add_child(runtime.license_provider)
    runtime.gamepad_device_state = FakeDeviceState.new(false)
    runtime.environment_state = preload("res://common/rpc/environment_state.gd").new()
    runtime._map_scene_paths = FlightRuntime.MAP_SCENE_PATHS.duplicate()
    runtime._map_scene_paths["terrain3d_range"] = "res://tests/fixtures/maps/terrain_range_valid_minimal.tscn"
    get_tree().root.add_child(runtime)
    autofree(runtime)
    return runtime


func _px4_collision_boundary_runtime() -> Dictionary:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    autofree(map)
    var body := CollisionProbeBody.new()
    get_tree().root.add_child(body)
    autofree(body)
    var bridge := Px4SitlBridge.new()
    assert_true(bridge.configure({
        "VehicleType": "PX4Multirotor",
        "Transport": "Fake",
        "HeartbeatTimeout": 60.0,
        "FailureTimeout": 180.0,
        "ActuatorTimeout": 60.0,
        "UseSerial": false,
        "LockStep": false,
    }).ok)
    assert_true(bridge.start().ok)
    bridge.inject_heartbeat(false)
    bridge.poll(0.0)
    assert_true(bridge.arm_disarm(true).ok)
    bridge.inject_heartbeat(true)
    bridge.inject_actuators([0.5, 0.5, 0.5, 0.5])
    bridge.poll(0.01)
    var native := Px4CollisionBoundaryNative.new()
    runtime.loaded_map = map
    runtime.drone_body = body
    runtime.native = native
    runtime.airsim_session = AirSimSession.new(240)
    runtime.px4_sitl_bridge = bridge
    runtime.takeoff_requested = true
    runtime.screen = "flight"
    assert_eq(bridge.state, "armed")
    assert_true(runtime._airsim_px4_command("takeoff", []).ok)
    return {"runtime": runtime, "native": native}


func _await_reset_commit() -> void:
    await get_tree().physics_frame
    await get_tree().process_frame
    await get_tree().physics_frame
    await get_tree().process_frame


func _await_runtime_reset_commit(runtime: FlightRuntime) -> void:
    if runtime._reset_pending_token == 0:
        return
    for _frame in 2:
        await get_tree().physics_frame
        await get_tree().process_frame
        runtime._advance_reset_pending()
        if runtime._reset_pending_token == 0:
            return


func test_quick_fly_fails_loudly_when_license_provider_configuration_fails() -> void:
    var runtime := _runtime_with_missing_license_config()
    assert_eq(runtime.screen, "license_blocked")
    runtime.quick_fly()
    assert_false(runtime.takeoff_requested)


func test_flight_setup_fly_requires_current_license_before_preflight() -> void:
    var runtimes: Array[FlightRuntime] = [
        _runtime_with_license_snapshot("revoked"),
        _runtime_with_missing_license_config(),
    ]
    for runtime in runtimes:
        runtime.flight_setup = runtime.default_flight_setup()
        runtime._fly_from_flight_setup()
        assert_eq(runtime.screen, "license_blocked")
        assert_null(runtime.loaded_map)


func test_drone_and_map_open_the_same_flight_setup_with_different_focus() -> void:
    var runtime := _licensed_runtime()
    runtime.open_flight_setup("drone")
    assert_eq(runtime.screen, "flight_setup")
    assert_eq(runtime.flight_setup_focus, "drone")
    runtime.open_flight_setup("map")
    assert_eq(runtime.flight_setup_focus, "map")


func test_drone_and_map_buttons_share_panel_and_move_actual_focus() -> void:
    var runtime := _menu_runtime()
    var panel := runtime.flight_setup_panel
    var drone_entry := runtime.main_menu_layer.get_node("Entries/Drone") as Button
    var map_entry := runtime.main_menu_layer.get_node("Entries/Map") as Button
    var drone_button := runtime.flight_setup_panel.get_node("Rows/Drone") as Button
    var map_button := runtime.flight_setup_panel.get_node("Rows/Map") as Button

    drone_entry.pressed.emit()
    assert_eq(runtime.flight_setup_panel, panel)
    assert_eq(runtime.main_menu_layer.get_viewport().gui_get_focus_owner(), drone_button)
    map_entry.pressed.emit()
    assert_eq(runtime.flight_setup_panel, panel)
    assert_eq(runtime.main_menu_layer.get_viewport().gui_get_focus_owner(), map_button)


func test_quick_fly_reapplies_default_setup_after_a_prior_setup_choice() -> void:
    var runtime := _licensed_runtime()
    runtime.apply_flight_setup({"wind_preset": "severe"})
    runtime.flight_setup["stale"] = "invalid"
    runtime.quick_fly()
    assert_eq(runtime.flight_setup, runtime.default_flight_setup())
    assert_eq(runtime.selected_wind_preset, "calm")


func test_quick_fly_defaults_the_player_view_to_third_person_before_controller_routing() -> void:
    var runtime := _licensed_runtime()
    runtime.third_person_view = false

    runtime.quick_fly()

    assert_true(runtime.third_person_view)


func test_demo_flight_preserves_the_wind_selected_in_map_setup() -> void:
    var runtime := _quick_fly_runtime()
    _attach_runtime_ui(runtime)

    (runtime.main_menu_layer.get_node("Entries/Map") as Button).pressed.emit()
    (runtime.main_menu_layer.get_node("FlightSetupPanel/Rows/WindPresets/Severe") as Button).pressed.emit()
    (runtime.main_menu_layer.get_node("FlightSetupPanel/Rows/DemoFlight") as Button).pressed.emit()

    var wind: Vector3 = runtime.environment_state.snapshot().steady_wind
    assert_eq(runtime.selected_wind_preset, "severe")
    assert_almost_eq(wind.length(), 8.0, 0.000001)


func test_demo_flight_allows_pause_and_pause_panel_reset_after_map_setup() -> void:
    var runtime := _quick_fly_runtime()
    _attach_runtime_ui(runtime)

    (runtime.main_menu_layer.get_node("Entries/Map") as Button).pressed.emit()
    (runtime.main_menu_layer.get_node("FlightSetupPanel/Rows/WindPresets/Severe") as Button).pressed.emit()
    (runtime.main_menu_layer.get_node("FlightSetupPanel/Rows/DemoFlight") as Button).pressed.emit()
    await _await_reset_commit()

    assert_eq(runtime.selected_wind_preset, "severe")
    assert_true(runtime.demo_flight_active())
    var pause_action := InputEventAction.new()
    pause_action.action = &"flight_pause"
    pause_action.pressed = true
    runtime._unhandled_input(pause_action)

    assert_true(runtime.paused)
    var reset_button := runtime.flight_hud_layer.get_node_or_null("PausePanel/Rows/Reset") as Button
    assert_not_null(reset_button)
    if reset_button != null:
        reset_button.pressed.emit()
    assert_ne(runtime._reset_pending_token, 0)


func test_demo_controls_are_angle_commands_and_drive_both_sticks() -> void:
    var runtime := _quick_fly_runtime()
    _attach_runtime_ui(runtime)
    var installed_gsp_launcher := runtime.get_node_or_null("GspLauncher")
    if installed_gsp_launcher != null:
        runtime.remove_child(installed_gsp_launcher)
        installed_gsp_launcher.queue_free()
    var gsp_launcher := FakeDemoGspLauncher.new()
    gsp_launcher.name = "GspLauncher"
    runtime.add_child(gsp_launcher)

    (runtime.main_menu_layer.get_node("Entries/Map") as Button).pressed.emit()
    (runtime.main_menu_layer.get_node("FlightSetupPanel/Rows/DemoFlight") as Button).pressed.emit()
    assert_false(runtime.demo_flight_active())
    await _await_reset_commit()
    var native := FakeNative.new()
    native.armed = true
    runtime.native = native
    runtime.demo_flight_route.advance(31.0, runtime.drone_body.global_position, runtime.drone_body.linear_velocity, runtime.drone_body.rotation.y)
    runtime.drone_body.global_position.y += FlightRuntime.AIRSIM_GROUND_BODY_CLEARANCE_M
    runtime._physics_process(1.0 / 60.0)
    runtime._refresh_gamepad_hud()

    var display := runtime.flight_hud_layer.get_node("GamepadHudMargin/GamepadHudPanel/GamepadTelemetryPanel") as Control
    assert_eq(runtime.loaded_map_id, FlightRuntime.DEFAULT_FREE_FLIGHT_MAP_ID)
    assert_eq(gsp_launcher.demo_open_calls, 1)
    assert_true(runtime.third_person_view)
    assert_true(runtime.third_person_camera.current)
    assert_almost_eq(FlightRuntime.DEMO_THIRD_PERSON_FOV_DEG, 18.0, 0.01)
    assert_almost_eq(runtime.third_person_camera.fov, FlightRuntime.DEMO_THIRD_PERSON_FOV_DEG, 0.01)
    assert_true(runtime.demo_flight_active())
    assert_eq(runtime.flight_mode, "ANGLE")
    assert_gt(absf(float(native.collision_angle_arguments.roll)) + absf(float(native.collision_angle_arguments.pitch)), 0.25)
    assert_gte(float(native.collision_angle_arguments.yaw_rate), 15.0)
    assert_gt(absf(float(native.collision_angle_arguments.throttle) * 2.0 - 1.0), 0.25)
    assert_eq(display.state.roll, float(native.collision_angle_arguments.roll) / FlightRuntime.DEMO_MAX_TILT_DEGREES)
    assert_eq(display.state.pitch, float(native.collision_angle_arguments.pitch) / FlightRuntime.DEMO_MAX_TILT_DEGREES)
    assert_eq(display.state.yaw, float(native.collision_angle_arguments.yaw_rate) / FlightRuntime.DEMO_MAX_YAW_RATE_DPS)
    assert_eq(display.state.throttle, float(native.collision_angle_arguments.throttle) * 2.0 - 1.0)
    assert_false(runtime.has_method("_apply_demo_flight_pose"))


func test_demo_route_requires_three_minutes_before_completion() -> void:
    var runtime := _quick_fly_runtime()
    runtime.airsim_session = AirSimSession.new(4)
    runtime.demo_flight_route = preload("res://common/flight/demo_flight_route.gd").new()
    runtime.demo_flight_route.start(runtime.drone_body.global_position)

    for _tick in range(Engine.physics_ticks_per_second * 180 - 1):
        runtime._demo_controls_for_frame(0.0)

    assert_true(runtime.demo_flight_active())
    runtime._demo_controls_for_frame(0.0)
    assert_false(runtime.demo_flight_active())


func test_demo_completion_advances_the_hud_timer_to_three_minutes_before_exit() -> void:
    var runtime := _quick_fly_runtime()
    _attach_runtime_ui(runtime)
    var native := FakeNative.new()
    native.armed = true
    runtime.native = native
    runtime.takeoff_requested = true
    runtime.paused = false
    runtime.demo_flight_route = preload("res://common/flight/demo_flight_route.gd").new()
    runtime.demo_flight_route.start(runtime.drone_body.global_position)
    runtime.demo_flight_route.advance(180.0 - 1.0 / float(Engine.physics_ticks_per_second), runtime.drone_body.global_position, Vector3.ZERO, 0.0)
    runtime.time_trial = TimeTrial.new()
    runtime.time_trial.configure([], Vector3(1000.0, 1000.0, 1000.0))
    runtime.time_trial.start()
    runtime.time_trial.elapsed_seconds = 180.0 - 1.0 / float(Engine.physics_ticks_per_second)

    runtime._physics_process(0.0)
    runtime._refresh_gamepad_hud()

    assert_almost_eq(runtime.time_trial.elapsed_seconds, 180.0, 0.00001)
    assert_true(runtime._demo_flight_finish_pending)
    assert_almost_eq(float(native.collision_angle_arguments.throttle), runtime._configured_hover_throttle(), 0.00001)
    assert_eq(float(native.collision_angle_arguments.roll), 0.0)
    assert_eq(float(native.collision_angle_arguments.pitch), 0.0)
    assert_eq(float(native.collision_angle_arguments.yaw_rate), 0.0)
    var display := runtime.flight_hud_layer.get_node("GamepadHudMargin/GamepadHudPanel/GamepadTelemetryPanel") as Control
    assert_eq(display.state.throttle, runtime._configured_hover_throttle() * 2.0 - 1.0)


func test_demo_controls_damp_native_horizontal_velocity_toward_route_speed() -> void:
    var runtime := _quick_fly_runtime()
    var body := CollisionProbeBody.new()
    get_tree().root.add_child(body)
    autofree(body)
    runtime.drone_body = body
    runtime.demo_flight_route = preload("res://common/flight/demo_flight_route.gd").new()
    runtime.demo_flight_route.start(Vector3.ZERO)
    assert_true(runtime.demo_flight_active())
    runtime.demo_flight_route.advance(31.0, runtime.drone_body.global_position, Vector3.ZERO, runtime.drone_body.rotation.y)
    runtime.drone_body.linear_velocity = Vector3.ZERO
    var accelerating := runtime._demo_controls_for_frame(0.0).duplicate()
    runtime.drone_body.linear_velocity = Vector3(30.0, 0.0, 0.0)
    var braking := runtime._demo_controls_for_frame(0.0)

    assert_gt(float(braking.get("pitch", 0.0)), float(accelerating.get("pitch", 0.0)))


func test_demo_route_caps_horizontal_speed_without_removing_roll_or_pitch() -> void:
    var runtime := _quick_fly_runtime()
    runtime.native = FakeNative.new()
    runtime.demo_flight_route = preload("res://common/flight/demo_flight_route.gd").new()
    runtime.demo_flight_route.start(runtime.drone_body.global_position)
    runtime._demo_spawn_height = runtime.drone_body.global_position.y
    runtime.drone_body.global_position.y += FlightRuntime.AIRSIM_GROUND_BODY_CLEARANCE_M
    runtime.demo_flight_route.advance(31.0, runtime.drone_body.global_position, Vector3.ZERO, runtime.drone_body.rotation.y)

    var controls := runtime._demo_controls_for_frame(0.0)
    assert_gt(float(controls.yaw_rate), 0.0)
    assert_gt(absf(float(controls.roll)), 0.01)
    assert_gt(absf(float(controls.pitch)), 0.01)
    assert_lte(absf(float(controls.roll)), FlightRuntime.DEMO_MAX_ROUTE_SPEED_MPS * 3.0)
    assert_lte(absf(float(controls.pitch)), FlightRuntime.DEMO_MAX_ROUTE_SPEED_MPS * 3.0)


func test_demo_safety_rejects_injected_overspeed_and_altitude() -> void:
    var runtime := _quick_fly_runtime()
    runtime._demo_spawn_height = runtime.drone_body.global_position.y
    runtime.drone_body.linear_velocity = Vector3(FlightRuntime.DEMO_MAX_SPEED_MPS + 1.0, 0.0, 0.0)
    assert_eq(runtime._demo_safety_error(), "Demo Flight safety limit exceeded")
    runtime.drone_body.linear_velocity = Vector3.ZERO
    runtime.drone_body.global_position.y = runtime._demo_spawn_height + FlightRuntime.DEMO_MAX_RELATIVE_ALTITUDE_M + 1.0
    assert_eq(runtime._demo_safety_error(), "Demo Flight altitude limit exceeded")


func test_demo_collision_stops_the_route_without_sending_another_flight_frame() -> void:
    var runtime := _quick_fly_runtime()
    var native := FakeNative.new()
    native.armed = true
    runtime.native = native
    runtime.takeoff_requested = true
    runtime.screen = "flight"
    runtime.demo_flight_route = preload("res://common/flight/demo_flight_route.gd").new()
    runtime.demo_flight_route.start(runtime.drone_body.global_position)
    runtime._demo_spawn_height = runtime.drone_body.global_position.y
    runtime.drone_body.global_position.y += FlightRuntime.AIRSIM_GROUND_BODY_CLEARANCE_M
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.FORWARD

    runtime._physics_process(1.0 / 60.0)

    assert_false(runtime.demo_flight_active())
    assert_eq(runtime.screen, "main_menu")


func test_demo_launch_ignores_only_the_initial_upward_platform_contact() -> void:
    var runtime := _quick_fly_runtime()
    runtime.demo_flight_route = preload("res://common/flight/demo_flight_route.gd").new()
    runtime.demo_flight_route.start(runtime.drone_body.global_position)
    runtime._demo_spawn_height = runtime.drone_body.global_position.y
    runtime._demo_launching = true
    runtime.native = FakeNative.new()
    runtime.native.armed = true
    runtime.takeoff_requested = true
    runtime.screen = "flight"
    runtime.paused = false
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP

    runtime._physics_process(1.0 / 60.0)

    assert_false(bool(runtime.native.collision_angle_arguments.touching))
    assert_almost_eq(float(runtime.native.collision_angle_arguments.throttle), 0.35, 0.000001)
    runtime.drone_body.global_position.y = runtime._demo_spawn_height + FlightRuntime.AIRSIM_GROUND_BODY_CLEARANCE_M
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP
    runtime._physics_process(1.0 / 60.0)
    assert_true(bool(runtime.native.collision_angle_arguments.touching))


func test_px4_takeoff_holds_the_initial_upward_spawn_floor_contact_until_hardware_lift_is_ready() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var native: Px4CollisionBoundaryNative = fixture.native
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP

    runtime._physics_process(1.0 / 240.0)

    assert_eq(native.px4_touching_arguments, [true])
    assert_eq(runtime._px4_launch_phase, "support_held")


func test_px4_takeoff_reuses_the_generic_airsim_takeoff_altitude_for_command_and_completion() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var bridge: Px4SitlBridge = runtime.px4_sitl_bridge
    runtime._airsim_vehicle_name = "Drone1"
    bridge._config.Transport = "Real"

    assert_true(runtime._airsim_px4_command("takeoff", []).ok)
    assert_almost_eq(bridge._takeoff_altitude, FlightRuntime.AIRSIM_TAKEOFF_ALTITUDE_M, 0.000001)
    runtime.drone_body.global_position = runtime._spawn_position() + Vector3.UP * FlightRuntime.AIRSIM_TAKEOFF_ALTITUDE_M
    runtime.drone_body.linear_velocity = Vector3.ZERO
    assert_true(runtime._airsim_task_complete("Drone1"))


func test_px4_jolt_contact_applies_the_native_solved_velocity_before_the_next_contact_step() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var native: Px4CollisionBoundaryNative = fixture.native
    native.probe_is_jolt = true
    runtime.drone_body.global_position.y = 0.015625
    runtime.drone_body.linear_velocity = Vector3(0.0, -0.680928885936737, 0.0)
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP

    runtime._physics_process(1.0 / 240.0)

    assert_almost_eq(native.px4_resolved_velocity_inputs[0].y, -0.680928885936737, 0.000001)
    assert_true(runtime.drone_body.pending_native_state)
    assert_almost_eq(runtime.drone_body.native_linear_velocity.y, 0.0, 0.000001)
    # Mirror CollisionProbeBody's next Jolt integration callback, which is
    # where the native solved contact state commits to the rigid body.
    runtime.drone_body.linear_velocity = runtime.drone_body.native_linear_velocity
    runtime.drone_body.pending_native_state = false
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP
    runtime._physics_process(1.0 / 240.0)
    assert_almost_eq(native.px4_resolved_velocity_inputs[1].y, 0.0, 0.000001)


func test_px4_takeoff_runs_one_hardware_ready_release_probe_and_marks_upward_motion_released() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var native: Px4CollisionBoundaryNative = fixture.native
    native.lift_readiness = {
        "valid": true,
        "ready": true,
        "projected_lift_newtons": 8.0,
        "required_lift_newtons": 7.0,
    }
    native.probe_vertical_velocity = 0.2
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP

    runtime._physics_process(1.0 / 240.0)

    assert_eq(native.px4_touching_arguments, [false])
    assert_eq(runtime._px4_launch_phase, "released")
    assert_true(runtime._px4_takeoff_ground_release_pending)
    # A successful FlightCore probe owns only the initial spawn-floor contact
    # until the normal clearance path observes actual lift-off.
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP
    runtime._physics_process(1.0 / 240.0)
    assert_eq(native.px4_touching_arguments, [false, false])


func test_px4_takeoff_returns_released_spawn_floor_contact_to_support_when_upward_motion_stops() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var native: Px4CollisionBoundaryNative = fixture.native
    native.lift_readiness = {
        "valid": true,
        "ready": true,
        "projected_lift_newtons": 8.0,
        "required_lift_newtons": 7.0,
    }
    native.probe_vertical_velocity = 0.2
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP

    runtime._physics_process(1.0 / 240.0)
    native.probe_vertical_velocity = 0.0
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP
    runtime._physics_process(1.0 / 240.0)

    assert_eq(native.px4_touching_arguments, [false, false])
    assert_eq(runtime._px4_launch_phase, "support_held")
    assert_true(runtime._px4_launch_support_frame_required)
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP
    runtime._physics_process(1.0 / 240.0)
    assert_eq(native.px4_touching_arguments, [false, false, true])


func test_px4_takeoff_keeps_a_released_drone_side_contact_in_the_collision_boundary() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var native: Px4CollisionBoundaryNative = fixture.native
    runtime._px4_launch_phase = "released"
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.RIGHT

    runtime._physics_process(1.0 / 240.0)

    assert_eq(native.px4_touching_arguments, [true])


func test_px4_takeoff_returns_a_non_upward_release_probe_to_jolt_support() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var native: Px4CollisionBoundaryNative = fixture.native
    native.lift_readiness = {
        "valid": true,
        "ready": true,
        "projected_lift_newtons": 8.0,
        "required_lift_newtons": 7.0,
    }
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP

    runtime._physics_process(1.0 / 240.0)

    assert_eq(native.px4_touching_arguments, [false])
    assert_eq(runtime._px4_launch_phase, "support_held")
    assert_true(runtime._px4_launch_support_frame_required)
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP
    runtime._physics_process(1.0 / 240.0)
    assert_eq(native.px4_touching_arguments, [false, true])


func test_px4_takeoff_keeps_side_contact_in_the_collision_boundary() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var native: Px4CollisionBoundaryNative = fixture.native
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.RIGHT

    runtime._physics_process(1.0 / 240.0)

    assert_eq(native.px4_touching_arguments, [true])


func test_px4_takeoff_closes_ground_release_after_clearance_and_keeps_later_floor_contact() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    var native: Px4CollisionBoundaryNative = fixture.native
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP
    runtime._physics_process(1.0 / 240.0)
    runtime.drone_body.global_position.y = FlightRuntime.AIRSIM_GROUND_BODY_CLEARANCE_M + 0.001
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP

    runtime._physics_process(1.0 / 240.0)

    assert_eq(native.px4_touching_arguments, [true, true])
    assert_false(runtime._px4_takeoff_ground_release_pending)
    assert_eq(runtime._px4_launch_phase, "idle")


func test_px4_takeoff_ground_release_clears_for_land_reset_and_authority_loss() -> void:
    var fixture := _px4_collision_boundary_runtime()
    var runtime: FlightRuntime = fixture.runtime
    assert_true(runtime._px4_takeoff_ground_release_pending)
    assert_true(runtime._airsim_px4_command("land", []).ok)
    assert_false(runtime._px4_takeoff_ground_release_pending)
    assert_eq(runtime._px4_launch_phase, "idle")
    assert_true(runtime._airsim_px4_command("takeoff", []).ok)
    runtime._on_px4_authority_changed(false)
    assert_false(runtime._px4_takeoff_ground_release_pending)
    assert_eq(runtime._px4_launch_phase, "idle")
    assert_true(runtime._airsim_px4_command("takeoff", []).ok)
    assert_true(runtime._px4_takeoff_ground_release_pending)

    assert_true(runtime.reset_to_spawn())

    assert_false(runtime._px4_takeoff_ground_release_pending)
    assert_eq(runtime._px4_launch_phase, "idle")


func test_demo_launch_commands_level_sticks() -> void:
    var runtime := _quick_fly_runtime()
    runtime.demo_flight_route = preload("res://common/flight/demo_flight_route.gd").new()
    runtime.demo_flight_route.start(runtime.drone_body.global_position)
    runtime._demo_spawn_height = runtime.drone_body.global_position.y
    runtime._demo_launching = true
    runtime.drone_body.global_position.x += 0.1
    runtime.native = FakeNative.new()

    var launch_controls := runtime._demo_controls_for_frame(0.0)
    assert_almost_eq(float(launch_controls.throttle), 0.35, 0.000001)
    assert_eq(float(launch_controls.roll), 0.0)
    assert_eq(float(launch_controls.pitch), 0.0)
    assert_eq(float(launch_controls.yaw_rate), 0.0)


func test_demo_collision_handoff_resyncs_native_state_on_the_next_frame() -> void:
    var runtime := _quick_fly_runtime()
    runtime.quit_on_exit = false
    runtime._demo_spawn_height = runtime.drone_body.global_position.y
    runtime.native = CollisionHandoffNative.new()
    runtime.native.armed = true
    runtime.takeoff_requested = true
    runtime.screen = "flight"
    runtime.paused = false
    runtime.drone_body.contact_seen = true
    runtime.drone_body.contact_normal = Vector3.UP
    runtime.drone_body.contact_impulse = Vector3(0.0, 1.0, 0.0)

    runtime._physics_process(1.0 / 60.0)

    assert_eq(runtime.collision_handoff_count, 1)
    assert_eq(runtime.last_collision_authority, 1)
    assert_eq(runtime.native.sync_calls, 1)
    assert_false(runtime.drone_body.contact_seen)
    runtime._physics_process(1.0 / 60.0)
    assert_eq(runtime.native.sync_calls, 2)


func test_demo_safety_cancels_before_sending_another_native_command() -> void:
    var runtime := _quick_fly_runtime()
    runtime.quit_on_exit = false
    runtime.demo_flight_route = preload("res://common/flight/demo_flight_route.gd").new()
    runtime.demo_flight_route.start(runtime.drone_body.global_position)
    runtime._demo_spawn_height = runtime.drone_body.global_position.y
    runtime.native = CollisionHandoffNative.new()
    runtime.native.armed = true
    runtime.takeoff_requested = true
    runtime.screen = "flight"
    runtime.paused = false
    runtime.drone_body.linear_velocity = Vector3(FlightRuntime.DEMO_MAX_SPEED_MPS + 1.0, 0.0, 0.0)

    runtime._physics_process(1.0 / 60.0)

    assert_eq(runtime.native.step_calls, 0)
    assert_false(runtime.demo_flight_active())
    assert_eq(runtime.last_error_message, "Demo Flight safety limit exceeded")


func test_demo_native_sync_only_follows_reset_or_jolt_authority() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime._demo_native_state_synced = true
    runtime.last_collision_authority = 0
    assert_false(runtime._demo_needs_native_sync())
    runtime.last_collision_authority = 1
    assert_true(runtime._demo_needs_native_sync())
    runtime._demo_native_state_synced = false
    assert_true(runtime._demo_needs_native_sync())


func test_demo_flight_exit_returns_to_menu_without_quitting_the_application() -> void:
    var runtime := _quick_fly_runtime()
    runtime.start_demo_flight()
    await _await_reset_commit()

    runtime._unhandled_input(_flight_exit_event(false))

    assert_eq(runtime.screen, "main_menu")
    assert_false(runtime.demo_flight_active())
    assert_false(runtime.exit_requested)
    assert_null(runtime.loaded_map)


func test_controller_confirmation_keeps_the_selected_third_person_player_view() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var body := Node3D.new()
    var chase := Camera3D.new()
    var third_person := Camera3D.new()
    var map := Node3D.new()
    for node in [body, chase, third_person, map]:
        get_tree().root.add_child(node)
        autofree(node)
    runtime.drone_body = body
    runtime.chase_camera = chase
    runtime.third_person_camera = third_person
    runtime.loaded_map = map
    runtime.screen = "controller_confirmation"
    runtime.third_person_view = true

    runtime._update_chase_camera()

    assert_true(third_person.current)
    assert_false(chase.current)


func test_player_cameras_align_with_the_frd_forward_axis() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var body := Node3D.new()
    var chase := Camera3D.new()
    var third_person := Camera3D.new()
    var secondary_body := Node3D.new()
    var secondary_chase := Camera3D.new()
    var map := Node3D.new()
    for node in [body, chase, third_person, secondary_body, secondary_chase, map]:
        get_tree().root.add_child(node)
        autofree(node)
    runtime.drone_body = body
    runtime.chase_camera = chase
    runtime.third_person_camera = third_person
    runtime.secondary_drone_body = secondary_body
    runtime.secondary_chase_camera = secondary_chase
    runtime.loaded_map = map
    runtime.screen = "flight"

    runtime.third_person_view = false
    runtime._update_chase_camera()
    var fpv_forward := (chase.global_basis * Vector3.FORWARD).normalized()
    var fpv_horizontal_forward := Vector3(fpv_forward.x, 0.0, fpv_forward.z).normalized()
    assert_gt(fpv_horizontal_forward.dot(body.global_basis.x), 0.99,
        "FPV camera must look along the body +X forward axis, not body-left.")
    assert_gt((chase.global_basis * Vector3.RIGHT).dot(body.global_basis.z), 0.99,
        "FPV screen-right must align with the body +Z right axis.")
    var secondary_forward := (secondary_chase.global_basis * Vector3.FORWARD).normalized()
    var secondary_horizontal_forward := Vector3(secondary_forward.x, 0.0, secondary_forward.z).normalized()
    assert_gt(secondary_horizontal_forward.dot(secondary_body.global_basis.x), 0.99,
        "Secondary FPV camera must look along the body +X forward axis.")

    runtime.third_person_view = true
    runtime._update_chase_camera()
    var third_person_offset := body.global_basis.inverse() * (third_person.global_position - body.global_position)
    assert_lt(third_person_offset.x, 0.0,
        "Third-person camera must sit behind the body -X aft axis.")
    assert_almost_eq(third_person_offset.z, 0.0, 0.000001,
        "Third-person camera must not sit on the body-right axis.")


func test_imported_drone_nose_aligns_with_the_frd_forward_axis() -> void:
    var body := Node3D.new()
    var fallback_mesh := MeshInstance3D.new()
    fallback_mesh.name = "DroneMesh"
    body.add_child(fallback_mesh)
    var loader := DroneVisualLoader.new()
    body.add_child(loader)
    get_tree().root.add_child(body)
    autofree(body)
    await get_tree().process_frame

    var model := loader.get_node_or_null("ImportedDroneModel") as Node3D
    assert_not_null(model)

    # Measure the mesh, not the loader's own rotation constant, and not the bounding box.
    #
    # Two earlier versions of this test were useless. The first asserted that model-space
    # +Z lands on body +X, which only restated whatever rotation the loader applied. The
    # second compared AABB extents, but the AABB is dominated by the four outstretched
    # rotor arms rather than the fuselage, so it pointed 90 degrees away from the nose.
    #
    # The asset carries its detail at the nose: the canopy and twin camera assembly put
    # 9883 of 13743 vertices on that side against 3860 on the tail side, a 2.56x lead.
    # Requiring 1.5x forward of the origin uniquely selects the correct heading and
    # rejects 0, +90 and 180 degrees, which read 1.06x, 0.39x and 0.95x.
    var forward_vertices := 0
    var aft_vertices := 0
    for node in _descendants(model):
        if node is MeshInstance3D:
            var mesh_instance := node as MeshInstance3D
            var to_body: Transform3D = body.global_transform.affine_inverse() * mesh_instance.global_transform
            var mesh: Mesh = mesh_instance.mesh
            for surface in mesh.get_surface_count():
                var vertices: PackedVector3Array = mesh.surface_get_arrays(surface)[Mesh.ARRAY_VERTEX]
                for vertex in vertices:
                    if (to_body * vertex).x >= 0.0:
                        forward_vertices += 1
                    else:
                        aft_vertices += 1
    assert_gt(forward_vertices + aft_vertices, 0,
        "The imported drone model must contain mesh vertices.")
    assert_gt(float(forward_vertices), float(aft_vertices) * 1.5,
        "The airframe's detailed nose must face the body's +X forward axis.")


func _descendants(node: Node) -> Array:
    var out: Array = [node]
    for child in node.get_children():
        out.append_array(_descendants(child))
    return out


func test_third_person_camera_does_not_orbit_with_body_pitch() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var body := Node3D.new()
    var chase := Camera3D.new()
    var camera := Camera3D.new()
    var map := Node3D.new()
    for node in [body, chase, camera, map]:
        get_tree().root.add_child(node)
        autofree(node)
    runtime.drone_body = body
    runtime.chase_camera = chase
    runtime.third_person_camera = camera
    runtime.loaded_map = map
    runtime.screen = "flight"
    runtime.third_person_view = true

    runtime._update_chase_camera()
    var level_offset := camera.global_position - body.global_position
    var level_basis := camera.global_basis
    body.global_basis = Basis(Vector3.BACK, deg_to_rad(30.0))
    runtime._update_chase_camera()
    var pitched_offset := camera.global_position - body.global_position

    assert_lt(pitched_offset.distance_to(level_offset), 0.000001,
        "Body pitch must not make the third-person camera orbit around the aircraft.")
    assert_lt(
        camera.global_basis.x.distance_to(level_basis.x) +
        camera.global_basis.y.distance_to(level_basis.y) +
        camera.global_basis.z.distance_to(level_basis.z),
        0.000001,
        "Body pitch must not rotate the third-person camera view."
    )
    body.global_basis = Basis(Vector3.BACK, PI * 0.5)
    runtime._update_chase_camera()
    assert_lt(
        (camera.global_position - body.global_position).distance_to(level_offset),
        0.000001,
        "A vertical body attitude must preserve a finite horizontal camera heading."
    )


func test_controller_confirmation_from_menu_returns_to_menu() -> void:
    var runtime := _licensed_runtime()
    runtime.gamepad_device_state = FakeDeviceState.new()
    runtime.settings_store = QualitySettingsStore.new(null)
    runtime._build_flight_hud()
    runtime.open_controller_from_menu()
    assert_eq(runtime.screen, "controller_confirmation")
    runtime.accept_controller_confirmation()
    assert_eq(runtime.screen, "main_menu")
    assert_false(runtime.takeoff_requested)


func test_controller_fallback_and_cancel_from_menu_return_to_menu() -> void:
    var runtime := _licensed_runtime()
    runtime.gamepad_device_state = FakeDeviceState.new(false)
    runtime._build_flight_hud()
    runtime.open_controller_from_menu()
    assert_eq(runtime.screen, "fallback_prompt")
    runtime.accept_fallback()
    assert_eq(runtime.screen, "main_menu")

    runtime.gamepad_device_state = FakeDeviceState.new()
    runtime.open_controller_from_menu()
    assert_eq(runtime.screen, "controller_confirmation")
    runtime._handle_primary_action()
    assert_eq(runtime.screen, "main_menu")


func test_controller_route_exit_input_cancels_each_caller_without_requesting_exit() -> void:
    for use_gamepad in [false, true]:
        for route in ["main_menu", "controller_settings", "preflight"]:
            for fallback in [false, true]:
                var runtime := _interactive_runtime()
                runtime.settings_store = QualitySettingsStore.new(null)
                runtime.gamepad_device_state = FakeDeviceState.new(not fallback)
                if route == "main_menu":
                    (runtime.main_menu_layer.get_node("Entries/Controller") as Button).pressed.emit()
                elif route == "controller_settings":
                    runtime.show_controller_settings()
                    (runtime.main_menu_layer.get_node("ControllerSettingsPanel/Rows/ResetXboxDefault") as Button).pressed.emit()
                else:
                    (runtime.main_menu_layer.get_node("Entries/QuickFly") as Button).pressed.emit()
                assert_eq(runtime.screen, "fallback_prompt" if fallback else "controller_confirmation", "%s/%s starts the expected route" % [route, "B" if use_gamepad else "Escape"])
                runtime._unhandled_input(_flight_exit_event(use_gamepad))
                assert_eq(runtime.screen, "controller_settings" if route == "controller_settings" else "main_menu", "%s/%s cancels to its caller" % [route, "B" if use_gamepad else "Escape"])
                assert_false(runtime.exit_requested, "%s/%s does not request cleanup exit" % [route, "B" if use_gamepad else "Escape"])
                if route == "controller_settings":
                    var reset_button := runtime.main_menu_layer.get_node("ControllerSettingsPanel/Rows/ResetXboxDefault") as Button
                    assert_eq(runtime.main_menu_layer.get_viewport().gui_get_focus_owner(), reset_button, "%s/%s returns focus to Controller Settings reset" % ["fallback" if fallback else "confirmation", "B" if use_gamepad else "Escape"])


func test_controller_route_completion_rechecks_current_license_before_preflight() -> void:
    var confirmation_runtime := _interactive_runtime()
    confirmation_runtime.settings_store = QualitySettingsStore.new(null)
    confirmation_runtime.gamepad_device_state = FakeDeviceState.new()
    (confirmation_runtime.main_menu_layer.get_node("Entries/QuickFly") as Button).pressed.emit()
    assert_eq(confirmation_runtime.screen, "controller_confirmation")
    (confirmation_runtime.license_provider as FakeLicenseProvider).snapshot = {"ok": false, "status": "revoked"}
    confirmation_runtime.accept_controller_confirmation()
    assert_eq(confirmation_runtime.screen, "license_blocked")
    assert_null(confirmation_runtime.loaded_map)

    var fallback_runtime := _interactive_runtime()
    fallback_runtime.gamepad_device_state = FakeDeviceState.new(false)
    (fallback_runtime.main_menu_layer.get_node("Entries/QuickFly") as Button).pressed.emit()
    assert_eq(fallback_runtime.screen, "fallback_prompt")
    (fallback_runtime.license_provider as FakeLicenseProvider).snapshot = {"ok": false, "status": "offline_grace_expired"}
    fallback_runtime.accept_fallback()
    assert_eq(fallback_runtime.screen, "license_blocked")
    assert_null(fallback_runtime.loaded_map)


func test_controller_route_focuses_its_visible_primary_action() -> void:
    var confirmation_runtime := _interactive_runtime()
    confirmation_runtime.gamepad_device_state = FakeDeviceState.new()
    (confirmation_runtime.main_menu_layer.get_node("Entries/Controller") as Button).pressed.emit()
    var confirm_button := confirmation_runtime.flight_hud_layer.get_node("ControllerConfirmation/Rows/UseXboxDefaultProfile") as Button
    assert_eq(confirmation_runtime.main_menu_layer.get_viewport().gui_get_focus_owner(), confirm_button)

    var fallback_runtime := _interactive_runtime()
    fallback_runtime.gamepad_device_state = FakeDeviceState.new(false)
    (fallback_runtime.main_menu_layer.get_node("Entries/Controller") as Button).pressed.emit()
    assert_eq(fallback_runtime.main_menu_layer.get_viewport().gui_get_focus_owner(), fallback_runtime.arm_takeoff_button)


func test_lab_mode_button_reuses_runtime_and_visible_back_control_returns_to_menu() -> void:
    var runtime := _interactive_runtime()
    var native_before := FakeNative.new()
    runtime.native = native_before
    var lab_button := runtime.main_menu_layer.get_node("Entries/LabMode") as Button
    lab_button.pressed.emit()
    assert_eq(runtime.screen, "lab_mode")
    assert_eq(runtime.dashboard_layout_mode, "full")
    assert_same(runtime.native, native_before)
    var back_button := runtime.flight_hud_layer.get_node_or_null("StatusMargin/StatusPanel/StatusRows/LabBack") as Button
    assert_not_null(back_button)
    assert_true(back_button.visible)
    assert_eq(runtime.main_menu_layer.get_viewport().gui_get_focus_owner(), back_button)
    back_button.pressed.emit()
    assert_eq(runtime.screen, "main_menu")
    assert_eq(runtime.dashboard_layout_mode, "compact")


func test_main_menu_exposes_the_ordered_cap006_entries_and_defaults() -> void:
    var runtime := _licensed_runtime()
    assert_eq(runtime.main_menu_entries, ["Quick Fly", "Lab Mode", "Controller", "Drone", "Map", "Settings", "Quit"])
    assert_eq(runtime.default_flight_setup(), {
        "hardware_preset": "res://config/drones/5_inch_6s.json",
        "map_id": "terrain3d_range",
        "mode": "ANGLE",
        "wind_preset": "calm",
    })


func test_flight_setup_localizes_dynamic_mode_values() -> void:
    var runtime := _licensed_runtime()
    runtime._build_main_menu()
    Localization.set_locale("zh_TW")
    runtime.flight_setup = runtime.default_flight_setup()
    runtime._refresh_flight_setup_panel()
    runtime._refresh_localized_ui()

    var mode_label := runtime.main_menu_layer.get_node("FlightSetupPanel/Rows/Mode") as Label
    assert_eq(mode_label.text, "模式：角度")
    var map_button := runtime.main_menu_layer.get_node("FlightSetupPanel/Rows/Map") as Button
    assert_eq(map_button.text, "地圖：地形飛行場")

    runtime.flight_setup["mode"] = "ACRO"
    runtime._refresh_flight_setup_panel()
    assert_eq(mode_label.text, "模式：特技")


func test_px4_hud_localizes_finite_state_and_diagnostic() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var bridge := Px4SitlBridge.new()
    bridge.state = "starting"
    bridge._message = "waiting for PX4 heartbeat"
    runtime.px4_sitl_bridge = bridge
    Localization.set_locale("zh_TW")

    var status := runtime._px4_status_text()
    assert_string_contains(status, "PX4")
    assert_string_contains(status, "啟動中")
    assert_string_contains(status, "等待 PX4 心跳")
    assert_false(status.contains("STARTING"))
    assert_false(status.contains("waiting for PX4 heartbeat"))


    var visible_messages := [
        "PX4 disarmed",
        "PX4 is not connected",
        "PX4 SITL requires UseTcp=true",
        "PX4 SITL bridge requires VehicleType PX4Multirotor",
        "PX4 SITL bridge does not support serial/HITL transport",
        "PX4 SITL bridge ports must be in the range 1..65535",
        "PX4 SITL bridge timeouts must be positive and ordered",
        "PX4 heartbeat received; awaiting actuator output",
        "PX4 simulator TCP connection failed: 7",
        "PX4 control UDP bind failed on 127.0.0.1:14540: 98",
        "PX4 authority is inactive",
        "PX4 command 400 rejected with result 4",
        "PX4 SITL does not support AirSim command 'foo' in this slice",
        "PX4 moveOnPath requires at least one waypoint",
        "PX4 actuator output is pending",
        "PX4 thrust output is pending",
        "PX4 arm failed: denied",
    ]
    for message in visible_messages:
        var localized := runtime._localize_fallback_message(message)
        assert_false(localized.contains(message))
        assert_false(localized.contains("ui."))
    var combined := runtime._localize_fallback_message(
        "PX4 SITL requires UseTcp=true; PX4 SITL bridge ports must be in the range 1..65535")
    assert_false(combined.contains("PX4 SITL requires UseTcp=true"))
    assert_false(combined.contains("PX4 SITL bridge ports must be in the range 1..65535"))
    assert_true(combined.contains("；"))
    var heartbeat_with_semicolon := runtime._localize_fallback_message("PX4 heartbeat received; awaiting actuator output")
    assert_false(heartbeat_with_semicolon.contains("awaiting actuator output"))
    assert_true(heartbeat_with_semicolon.contains("等待致動器輸出"))


func test_gsp_cached_native_snapshot_refreshes_px4_observability() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime.native = FakeTelemetryNative.new()
    var bridge := Px4SitlBridge.new()
    bridge.configure({"VehicleType": "PX4Multirotor", "Transport": "Fake", "HeartbeatTimeout": 1.0, "FailureTimeout": 3.0, "ActuatorTimeout": 0.1})
    bridge._record_px4_message("attitude", {"roll_rad": 0.0}, Time.get_ticks_usec() / 1_000_000.0 - 2.0)
    runtime.px4_sitl_bridge = bridge

    assert_true(runtime.gsp_telemetry_snapshot().px4_mavlink.attitude.stale)
    bridge._record_px4_message("attitude", {"roll_rad": 0.0}, Time.get_ticks_usec() / 1_000_000.0)
    assert_false(runtime.gsp_telemetry_snapshot().px4_mavlink.attitude.stale)


func test_finite_settings_messages_are_localized_without_generic_error_prefix() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    Localization.set_locale("zh_TW")

    assert_eq(runtime._localize_fallback_message("Graphics settings applied"), "圖形設定已套用")
    assert_eq(runtime._localize_fallback_message("Graphics settings save failed: disk full"), "圖形設定儲存失敗")
    assert_eq(runtime._localize_fallback_message("Settings reset to factory defaults"), "設定已恢復原廠預設")
    assert_eq(runtime._localize_fallback_message("Arm blocked: throttle_not_low"), "解鎖受阻：油門未在低位")
    assert_eq(runtime._localize_fallback_message("Respawn blocked: controller_resume_required"), "重生受阻：需要先恢復控制器")
    assert_eq(runtime._localize_fallback_message("Settings recovered to factory defaults: invalid JSON"), "設定已恢復原廠預設")
    assert_eq(runtime._localize_fallback_message("Cannot load Free Flight map missing_map: unknown map"), "無法載入 Free Flight 地圖")
    assert_eq(runtime._localize_fallback_message("Cannot reset Free Flight: no map is loaded"), "無法重設 Free Flight：尚未載入地圖")
    assert_eq(runtime._localize_fallback_message("unclassified diagnostic"), "錯誤")


func test_failed_locale_persistence_restores_previous_locale() -> void:
    var runtime := _locale_runtime_with_store()
    var store := runtime.settings_store as QualitySettingsStore
    store.document["language"] = {"schema_version": LanguageProfile.SCHEMA_VERSION, "locale": "zh_TW"}
    runtime._load_player_settings()
    store.fail_save = true

    assert_false(runtime.set_locale("en"))
    assert_eq(Localization.current_locale, "zh_TW")
    assert_eq(store.document["language"].locale, "zh_TW")


func test_factory_reset_applies_default_locale_after_successful_persistence() -> void:
    var runtime := _locale_runtime_with_store()
    var store := runtime.settings_store as QualitySettingsStore
    store.document["language"] = {"schema_version": LanguageProfile.SCHEMA_VERSION, "locale": "zh_TW"}
    runtime._load_player_settings()
    assert_eq(Localization.current_locale, "zh_TW")

    runtime.factory_reset_player_settings()

    assert_eq(Localization.current_locale, LanguageProfile.DEFAULT_LOCALE)
    assert_null(store.document["language"])


func test_only_online_and_offline_grace_license_snapshots_can_start_quick_fly() -> void:
    var runtime := _runtime_with_license_snapshot("offline_grace_valid")
    assert_true(runtime.can_start_quick_fly())
    runtime = _runtime_with_license_snapshot("revoked")
    assert_false(runtime.can_start_quick_fly())


func test_debug_development_bypass_allows_quick_fly_without_license() -> void:
    var runtime := _runtime_with_license_snapshot("not_activated")
    runtime.development_license_bypass = true
    assert_true(runtime.can_start_quick_fly())


func test_debug_quick_fly_routes_without_license_block() -> void:
    var runtime := _attach_runtime_ui(_runtime_with_license_snapshot("not_activated"))
    runtime.development_license_bypass = true
    runtime.gamepad_device_state = FakeDeviceState.new(false)

    runtime.quick_fly()

    assert_eq(runtime.screen, "fallback_prompt")
    assert_false(runtime.license_panel.visible)


func test_flight_hud_hints_follow_active_input_profile() -> void:
    var runtime := _attach_runtime_ui(_licensed_runtime())
    runtime.screen = "preflight"
    runtime._refresh_flight_hud()
    assert_string_contains(runtime.key_hints_label.text, "T Arm/Takeoff")

    runtime.gamepad_device_state = FakeDeviceState.new()
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.xbox_default(7, runtime.gamepad_device_state)
    runtime.session_gamepad_device_id = 7
    runtime._refresh_flight_hud()

    assert_string_contains(runtime.key_hints_label.text, "A Arm/Takeoff")
    assert_string_contains(runtime.key_hints_label.text, "RB ACRO")
    assert_false(runtime.key_hints_label.text.contains("T Arm/Takeoff"))


func test_motor_hud_stays_visible_for_minimal_osd_and_shows_paused_or_error_state() -> void:
    var runtime := _attach_runtime_ui(_licensed_runtime())
    runtime.status_diagram = StatusDiagramDebug.new()
    autofree(runtime.status_diagram)
    runtime.status_diagram._ready()
    var snapshot := {
        "vehicle_name": "DroneA",
        "timestamp_us": 1_000_000,
        "publish_count": 1,
        "snapshot_hz": 30.0,
        "source": "native_double_buffer",
        "motors": [
            {"thrust_newtons": 1.0, "speed_rad_s": 2.0, "current_a": 3.0, "saturated": false},
            {"thrust_newtons": 1.0, "speed_rad_s": 2.0, "current_a": 3.0, "saturated": false},
            {"thrust_newtons": 1.0, "speed_rad_s": 2.0, "current_a": 3.0, "saturated": false},
            {"thrust_newtons": 4.0, "speed_rad_s": 20.0 * PI, "current_a": 5.0, "saturated": false},
        ],
    }
    runtime.status_diagram.update_from_snapshot(snapshot, 1_000_000)
    runtime.screen = "flight"
    runtime.osd_profile = OsdProfile.profile_for_preset("Minimal")
    runtime._refresh_flight_hud()

    var panel := runtime.flight_hud_layer.get_node_or_null("MotorHudMargin/MotorHudPanel") as PanelContainer
    var rotors := runtime.flight_hud_layer.get_node_or_null("MotorHudMargin/MotorHudPanel/RotorTelemetryPanel") as Control
    assert_not_null(panel)
    assert_not_null(rotors)
    if panel == null or rotors == null:
        return
    assert_true(panel.is_visible_in_tree())
    assert_eq(String(rotors.motor_hud.state), "live")
    assert_eq(int(round(float(rotors.motor_hud.cells[0].speed_rad_s) * 60.0 / TAU)), 600)

    runtime.paused = true
    runtime._refresh_flight_hud()
    assert_eq(String(rotors.motor_hud.state), "unavailable")
    runtime.paused = false
    runtime.screen = "error"
    runtime.last_error_message = "AeroSimNative.step: InvalidState"
    runtime._refresh_flight_hud()
    assert_true(panel.is_visible_in_tree())
    assert_eq(String(rotors.motor_hud.state), "error")


func test_gamepad_hud_stays_visible_and_clears_sticks_without_a_controller() -> void:
    var runtime := _attach_runtime_ui(_licensed_runtime())
    runtime.screen = "flight"
    runtime._refresh_flight_hud()

    var panel := runtime.flight_hud_layer.get_node_or_null("GamepadHudMargin/GamepadHudPanel") as PanelContainer
    var display := runtime.flight_hud_layer.get_node_or_null("GamepadHudMargin/GamepadHudPanel/GamepadTelemetryPanel") as Control
    assert_not_null(panel)
    assert_not_null(display)
    if panel == null or display == null:
        return
    assert_true(panel.is_visible_in_tree())
    assert_false(bool(display.state.connected))
    assert_eq(float(display.state.yaw), 0.0)
    assert_eq(float(display.state.roll), 0.0)


func test_altitude_hold_only_changes_while_actively_flying() -> void:
    var runtime := _licensed_runtime()
    runtime.native = FakeNative.new()
    runtime.takeoff_requested = true
    runtime.flight_mode = "ASSISTED_HOLD"
    runtime.screen = "flight"
    runtime.paused = true
    runtime.toggle_altitude_hold()
    assert_eq(runtime.flight_mode, "ASSISTED_HOLD", "Pause preserves the selected hold mode")

    runtime.paused = false
    runtime.screen = "preflight"
    runtime.flight_mode = "ASSISTED_HOLD"
    runtime.toggle_altitude_hold()
    assert_eq(runtime.flight_mode, "ASSISTED_HOLD", "Preflight ignores stale takeoff requests")

    runtime.screen = "flight"
    runtime.flight_mode = "ASSISTED_HOLD"
    runtime.toggle_altitude_hold()
    assert_eq(runtime.flight_mode, "ANGLE")


func test_request_takeoff_does_not_inject_jump_velocity() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var fake_native := FakeNative.new()
    runtime.native = fake_native
    runtime.loaded_map_id = "industrial_yard"
    var map_root := Node3D.new()
    var spawn := Marker3D.new()
    spawn.position = Vector3(2.0, 3.0, 4.0)
    map_root.add_child(spawn)
    get_tree().root.add_child(map_root)
    autofree(map_root)
    map_root.name = "LoadedMap"
    spawn.name = "SpawnNorth"
    runtime.loaded_map = map_root
    var body := FakeTakeoffBody.new()
    runtime.drone_body = body
    runtime.session_gamepad_device_id = 7
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.new()
    runtime.reset_hold_frames = 1

    runtime.request_takeoff()

    assert_null(runtime.demo_flight_route)
    assert_true(runtime.takeoff_requested)
    assert_true(runtime.takeoff_assist_active)
    assert_eq(runtime.flight_mode, "ASSISTED_HOLD")
    assert_true(runtime.assisted_throttle_waiting_for_neutral)
    assert_eq(runtime.takeoff_assist_commanded_altitude_m, 0.0)
    assert_eq(runtime.assisted_hover_throttle, 0.3)
    assert_eq(runtime.reset_hold_frames, 0)
    assert_false(body.freeze)
    assert_eq(body.global_position, spawn.global_position)
    assert_eq(body.linear_velocity, Vector3.ZERO)



func test_license_routes_expose_status_actions_and_only_retry_provider_states() -> void:
    var runtime := _runtime_with_license_snapshot("not_activated")
    assert_eq(runtime.license_actions(), ["activate_license", "diagnostics", "exit"])
    var provider := runtime.license_provider as FakeLicenseProvider
    runtime._build_flight_hud()
    runtime.license_key_input.text = runtime.license_key_input.placeholder_text
    var activation: Dictionary = await runtime.activate_license("")
    assert_true(activation.ok)
    assert_eq(provider.activation_calls, 1)
    var retry_before_activation: Dictionary = await runtime.retry_license()
    assert_false(retry_before_activation.ok)
    assert_eq(provider.refresh_calls, 0)

    runtime = _runtime_with_license_snapshot("revoked")
    provider = runtime.license_provider as FakeLicenseProvider
    assert_eq(runtime.license_actions(), ["retry_license", "diagnostics", "exit"])
    await runtime.retry_license()
    assert_eq(provider.refresh_calls, 1)


func test_activation_clears_the_real_nonpersistent_input_field_after_request() -> void:
    var runtime := _runtime_with_license_snapshot("not_activated")
    runtime._build_flight_hud()
    runtime.license_key_input.text = runtime.license_key_input.placeholder_text
    assert_false(runtime.license_key_input.text.is_empty())
    await runtime.activate_license("")
    assert_true(runtime.license_key_input.text.is_empty())


func test_missing_license_config_builds_observable_blocked_ui() -> void:
    var runtime := _runtime_with_startup_license_path("user://aerosim-task-1-fix-no-config.json")
    assert_eq(runtime.screen, "license_blocked")
    assert_not_null(runtime.get_node_or_null("MainMenu"))
    assert_true(runtime.license_panel.visible)
    assert_string_contains(runtime.license_status_label.text, "LICENSE BLOCKED")
    assert_eq(runtime.license_actions(), ["exit"])
    assert_false(runtime.license_status_label.text.contains("jwt"))


func test_missing_license_public_key_builds_observable_blocked_ui() -> void:
    var config_path := "user://aerosim-task-1-fix-missing-key.json"
    _write_license_config(config_path, "res://config/license-public-key-does-not-exist.pem")
    var runtime := _runtime_with_startup_license_path(config_path)
    assert_eq(runtime.screen, "license_blocked")
    assert_true(runtime.license_panel.visible)
    assert_eq(runtime.license_actions(), ["exit"])
    assert_false(runtime.license_status_label.text.contains("jwt"))


func test_license_status_table_exposes_exact_actions_and_dispatches_retry_safely() -> void:
    var cases := [
        {"status": "online_valid", "actions": [], "activation": 0, "refresh": 0},
        {"status": "offline_grace_valid", "actions": [], "activation": 0, "refresh": 0},
        {"status": "offline_grace_expired", "actions": ["retry_license", "diagnostics", "exit"], "activation": 1, "refresh": 0},
        {"status": "invalid_token", "actions": ["retry_license", "diagnostics", "exit"], "activation": 1, "refresh": 0},
        {"status": "revoked", "actions": ["retry_license", "diagnostics", "exit"], "activation": 0, "refresh": 1},
        {"status": "not_activated", "actions": ["activate_license", "diagnostics", "exit"], "activation": 0, "refresh": 0},
    ]
    for case in cases:
        var runtime := _runtime_with_license_snapshot(String(case.status))
        runtime._build_flight_hud()
        if String(case.status) in ["offline_grace_expired", "invalid_token"]:
            runtime.license_key_input.text = runtime.license_key_input.placeholder_text
        var provider := runtime.license_provider as FakeLicenseProvider
        assert_eq(runtime.license_actions(), case.actions, case.status)
        await runtime.retry_license()
        assert_eq(provider.activation_calls, int(case.activation), case.status)
        assert_eq(provider.refresh_calls, int(case.refresh), case.status)

    var fatal := _runtime_with_license_snapshot("invalid_token", "rejected", {"kind": "config", "code": "public_key_missing"})
    fatal._build_flight_hud()
    assert_eq(fatal.license_actions(), ["exit"])
    await fatal.retry_license()
    assert_eq((fatal.license_provider as FakeLicenseProvider).activation_calls, 0)
    assert_eq((fatal.license_provider as FakeLicenseProvider).refresh_calls, 0)

    var absent := FlightRuntime.new()
    autofree(absent)
    assert_eq(absent.license_actions(), ["exit"])
    await absent.retry_license()


func test_license_actions_reconcile_snapshot_after_activation_and_refresh() -> void:
    var runtime := _runtime_with_license_snapshot("not_activated")
    runtime._build_flight_hud()
    runtime.screen = "license_blocked"
    runtime.last_error_message = "activation pending"
    runtime._refresh_flight_hud()
    var provider := runtime.license_provider as FakeLicenseProvider
    provider.activation_snapshot = {"ok": true, "status": "online_valid", "last_online_result": "accepted"}
    runtime.license_key_input.text = runtime.license_key_input.placeholder_text
    await runtime.activate_license("")
    assert_eq(runtime.screen, "main_menu")
    assert_true(runtime.last_error_message.is_empty())

    runtime = _runtime_with_license_snapshot("revoked")
    runtime._build_flight_hud()
    runtime.screen = "license_blocked"
    runtime.last_error_message = "refresh pending"
    runtime._refresh_flight_hud()
    provider = runtime.license_provider as FakeLicenseProvider
    provider.refresh_snapshot = {"ok": false, "status": "revoked", "last_online_result": "rejected"}
    await runtime.retry_license()
    assert_eq(runtime.screen, "license_blocked")
    assert_true(runtime.license_panel.visible)
    assert_string_contains(runtime.license_status_label.text, "revoked")


func test_failed_license_actions_publish_only_typed_sanitized_reason_to_diagnostics() -> void:
    var activation_runtime := _attach_runtime_ui(_runtime_with_license_snapshot("not_activated"))
    activation_runtime.screen = "license_blocked"
    var activation_provider := activation_runtime.license_provider as FakeLicenseProvider
    activation_provider.activation_result = {
        "ok": false,
        "error_type": "request",
        "error_code": "activation_rejected",
        "error": "untyped-secret-canary",
    }
    activation_provider.activation_snapshot = {"ok": false, "status": "invalid_token"}
    activation_runtime.license_key_input.text = "test-license-key"
    await activation_runtime.activate_license("")
    assert_eq(activation_runtime.last_error_message, "License request failed: activation_rejected")
    var activation_diagnostics := activation_runtime.flight_hud_layer.get_node("LicensePanel/Rows/Diagnostics") as Button
    activation_diagnostics.pressed.emit()
    assert_eq(activation_runtime.screen, "settings")
    assert_eq(activation_runtime.settings_status_label.text, "License request failed: activation_rejected")
    assert_false(activation_runtime.settings_status_label.text.contains("untyped-secret-canary"))

    var retry_runtime := _attach_runtime_ui(_runtime_with_license_snapshot("revoked"))
    retry_runtime.screen = "license_blocked"
    var retry_provider := retry_runtime.license_provider as FakeLicenseProvider
    retry_provider.refresh_result = {
        "ok": false,
        "error_type": "network",
        "error_code": "refresh_unavailable",
        "error": "untyped-refresh-canary",
    }
    retry_provider.refresh_snapshot = {"ok": false, "status": "revoked"}
    await retry_runtime.retry_license()
    assert_eq(retry_runtime.last_error_message, "License network failed: refresh_unavailable")
    var retry_diagnostics := retry_runtime.flight_hud_layer.get_node("LicensePanel/Rows/Diagnostics") as Button
    retry_diagnostics.pressed.emit()
    assert_eq(retry_runtime.settings_status_label.text, "License network failed: refresh_unavailable")
    assert_false(retry_runtime.settings_status_label.text.contains("untyped-refresh-canary"))


func test_license_key_visibility_and_clearing_follow_activation_backed_statuses() -> void:
    var cases := [
        {"status": "not_activated", "key": true, "diagnostics": true},
        {"status": "offline_grace_expired", "key": true, "diagnostics": true},
        {"status": "invalid_token", "key": true, "diagnostics": true},
        {"status": "revoked", "key": false, "diagnostics": true},
        {"status": "online_valid", "key": false, "diagnostics": false},
        {"status": "offline_grace_valid", "key": false, "diagnostics": false},
        {"status": "unknown", "key": false, "diagnostics": false},
    ]
    for case in cases:
        var runtime := _runtime_with_license_snapshot(String(case.status))
        runtime._build_flight_hud()
        runtime.screen = "license_blocked"
        runtime._refresh_flight_hud()
        assert_eq(runtime.license_key_input.visible, bool(case.key), case.status)
        var diagnostics := runtime.get_node_or_null("FlightHud/LicensePanel/Rows/Diagnostics") as Button
        assert_not_null(diagnostics)
        assert_eq(diagnostics.visible, bool(case.diagnostics), case.status)
        if bool(case.key):
            runtime.license_key_input.text = runtime.license_key_input.placeholder_text
            (runtime.license_provider as FakeLicenseProvider).snapshot = {"ok": false, "status": "revoked"}
            runtime._refresh_flight_hud()
            assert_true(runtime.license_key_input.text.is_empty(), case.status)
            assert_false(runtime.license_key_input.visible, case.status)

    var fatal := _runtime_with_license_snapshot("invalid_token", "rejected", {"kind": "config", "code": "public_key_missing"})
    fatal._build_flight_hud()
    fatal.screen = "license_blocked"
    fatal._refresh_flight_hud()
    assert_false(fatal.license_key_input.visible)
    var fatal_diagnostics := fatal.get_node_or_null("FlightHud/LicensePanel/Rows/Diagnostics") as Button
    assert_not_null(fatal_diagnostics)
    assert_false(fatal_diagnostics.visible)


func test_license_diagnostics_clears_key_and_reuses_settings_screen() -> void:
    var runtime := _runtime_with_license_snapshot("not_activated")
    runtime._build_main_menu()
    runtime._build_flight_hud()
    runtime.screen = "license_blocked"
    runtime.last_error_message = "license diagnostics requested"
    runtime._refresh_flight_hud()
    runtime.license_key_input.text = runtime.license_key_input.placeholder_text
    var diagnostics := runtime.get_node_or_null("FlightHud/LicensePanel/Rows/Diagnostics") as Button
    assert_not_null(diagnostics)
    diagnostics.pressed.emit()
    assert_true(runtime.license_key_input.text.is_empty())
    assert_eq(runtime.screen, "settings")
    assert_true(runtime.settings_panel.visible)
    assert_eq(runtime.settings_status_label.text, runtime.last_error_message)


func test_activate_license_guards_sanitized_status_before_reading_key_or_calling_provider() -> void:
    var cases := [
        {"status": "not_activated", "allowed": true},
        {"status": "offline_grace_expired", "allowed": true},
        {"status": "invalid_token", "allowed": true},
        {"status": "online_valid", "allowed": false},
        {"status": "offline_grace_valid", "allowed": false},
        {"status": "revoked", "allowed": false},
        {"status": "unknown", "allowed": false},
    ]
    for case in cases:
        var runtime := _runtime_with_license_snapshot(String(case.status))
        runtime._build_flight_hud()
        runtime.license_key_input.text = runtime.license_key_input.placeholder_text
        var provider := runtime.license_provider as FakeLicenseProvider
        var result: Dictionary = await runtime.activate_license("")
        if bool(case.allowed):
            assert_true(result.ok, case.status)
            assert_eq(provider.activation_calls, 1, case.status)
        else:
            assert_false(result.ok, case.status)
            assert_eq(result.error_code, "activation_unavailable", case.status)
            assert_eq(provider.activation_calls, 0, case.status)

    var fatal := _runtime_with_license_snapshot("invalid_token", "rejected", {"kind": "config", "code": "public_key_missing"})
    var fatal_result: Dictionary = await fatal.activate_license("")
    assert_false(fatal_result.ok)
    assert_eq(fatal_result.error_type, "fatal")
    assert_eq((fatal.license_provider as FakeLicenseProvider).activation_calls, 0)

    var absent := FlightRuntime.new()
    autofree(absent)
    var absent_result: Dictionary = await absent.activate_license("")
    assert_false(absent_result.ok)
    assert_eq(absent_result.error_type, "fatal")


func test_graphics_startup_applies_persisted_viewport_scale() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(0.75)

    assert_eq(runtime.render_scale, 0.75)
    assert_eq(runtime.get_viewport().scaling_3d_scale, 0.75)


func test_graphics_null_quality_uses_default_viewport_scale() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(null)

    assert_eq(runtime.render_scale, 1.0)
    assert_eq(runtime.get_viewport().scaling_3d_scale, 1.0)


func test_graphics_focus_moves_to_slider_on_open_and_settings_graphics_on_close() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(1.0)
    var graphics_button := runtime.get_node("MainMenu/SettingsPanel/Rows/Graphics") as Button
    graphics_button.pressed.emit()
    var slider := runtime.get_node("MainMenu/GraphicsPanel/Rows/RenderScale") as HSlider
    assert_eq(runtime.get_viewport().gui_get_focus_owner(), slider)
    var back_button := runtime.get_node("MainMenu/GraphicsPanel/Rows/Back") as Button
    back_button.pressed.emit()
    assert_eq(runtime.get_viewport().gui_get_focus_owner(), graphics_button)


func test_keyboard_ui_actions_reach_graphics_apply_and_return() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(1.0)
    var quick_fly := runtime.get_node("MainMenu/Entries/QuickFly") as Button
    assert_eq(runtime.get_viewport().gui_get_focus_owner(), quick_fly)
    for _step in range(5):
        await _send_ui_action_and_wait("ui_down")
    await _send_ui_action_and_wait("ui_accept")
    assert_eq(runtime.screen, "settings")
    var graphics_button := runtime.get_node("MainMenu/SettingsPanel/Rows/Graphics") as Button
    assert_eq(runtime.get_viewport().gui_get_focus_owner(), graphics_button)
    await _send_ui_action_and_wait("ui_accept")
    assert_eq(runtime.screen, "graphics")
    for _step in range(5):
        await _send_ui_action_and_wait("ui_left")
    assert_eq(runtime.render_scale, 0.75)
    assert_eq((runtime.get_node("MainMenu/GraphicsPanel/Rows/RenderScaleValue") as Label).text, "RENDER SCALE: 75%")
    await _send_ui_action_and_wait("ui_down")
    await _send_ui_action_and_wait("ui_accept")
    var store := runtime.settings_store as QualitySettingsStore
    assert_eq(store.document.quality.render_scale, 0.75)
    for _step in range(2):
        await _send_ui_action_and_wait("ui_down")
    await _send_ui_action_and_wait("ui_accept")
    assert_eq(runtime.screen, "settings")


func test_joypad_ui_actions_reach_graphics_apply_and_return() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(1.0)
    var quick_fly := runtime.get_node("MainMenu/Entries/QuickFly") as Button
    assert_eq(runtime.get_viewport().gui_get_focus_owner(), quick_fly)
    for _step in range(5):
        await _send_ui_action_and_wait("ui_down", 7)
    await _send_ui_action_and_wait("ui_accept", 7)
    assert_eq(runtime.screen, "settings")
    var graphics_button := runtime.get_node("MainMenu/SettingsPanel/Rows/Graphics") as Button
    assert_eq(runtime.get_viewport().gui_get_focus_owner(), graphics_button)
    await _send_ui_action_and_wait("ui_accept", 7)
    assert_eq(runtime.screen, "graphics")
    for _step in range(5):
        await _send_ui_action_and_wait("ui_left", 7)
    assert_eq(runtime.render_scale, 0.75)
    await _send_ui_action_and_wait("ui_down", 7)
    await _send_ui_action_and_wait("ui_accept", 7)
    var store := runtime.settings_store as QualitySettingsStore
    assert_eq(store.document.quality.render_scale, 0.75)
    for _step in range(2):
        await _send_ui_action_and_wait("ui_down", 7)
    await _send_ui_action_and_wait("ui_accept", 7)
    assert_eq(runtime.screen, "settings")


func test_graphics_preview_back_restores_the_committed_viewport_scale() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(1.0)
    runtime.show_graphics()
    runtime._on_render_scale_changed(0.75)
    assert_eq(runtime.render_scale, 0.75)
    var store := runtime.settings_store as QualitySettingsStore
    assert_false(store.save_called)
    runtime._close_graphics_panel()
    assert_eq(runtime.render_scale, 1.0)


func test_graphics_slider_and_reset_preview_without_persisting_and_button_signal_applies() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(1.0)
    runtime.show_graphics()
    var slider := runtime.get_node("MainMenu/GraphicsPanel/Rows/RenderScale") as HSlider
    var reset_button := runtime.get_node("MainMenu/GraphicsPanel/Rows/ResetDefaults") as Button
    var apply_button := runtime.get_node("MainMenu/GraphicsPanel/Rows/Apply") as Button
    slider.value = 0.75
    assert_eq(runtime.render_scale, 0.75)
    reset_button.pressed.emit()
    assert_eq(runtime.render_scale, 1.0)
    var store := runtime.settings_store as QualitySettingsStore
    assert_false(store.save_called)
    slider.value = 0.75
    apply_button.pressed.emit()
    assert_eq(store.save_calls, 1)
    assert_eq(store.document.quality.render_scale, 0.75)


func test_graphics_apply_persists_once_and_failed_apply_restores_preview() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(1.0)
    runtime.show_graphics()
    runtime._on_render_scale_changed(0.75)
    runtime._apply_graphics_settings()
    var store := runtime.settings_store as QualitySettingsStore
    assert_eq(store.save_calls, 1)
    assert_eq(store.document.quality.render_scale, 0.75)
    store.fail_save = true
    runtime.show_graphics()
    runtime._on_render_scale_changed(0.50)
    runtime._apply_graphics_settings()
    assert_eq(runtime.render_scale, 0.75)


func test_graphics_value_label_uses_integer_percent() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(0.75)
    runtime.show_graphics()

    assert_eq((runtime.get_node("MainMenu/GraphicsPanel/Rows/RenderScaleValue") as Label).text, "RENDER SCALE: 75%")


func test_factory_reset_changes_viewport_only_after_successful_persistence() -> void:
    if not _native_runtime_available():
        return
    var runtime := _graphics_runtime_with_store(0.75)
    var store := runtime.settings_store as QualitySettingsStore
    runtime.factory_reset_player_settings()
    assert_eq(store.factory_reset_calls, 1)
    assert_eq(runtime.render_scale, 1.0)
    assert_eq(runtime.get_viewport().scaling_3d_scale, 1.0)
    assert_null(store.document.quality)

    runtime._preview_render_scale(0.75)
    store.document.quality = {"schema_version": 1, "render_scale": 0.75}
    store.fail_factory_reset = true
    runtime.factory_reset_player_settings()
    assert_eq(store.factory_reset_calls, 2)
    assert_eq(runtime.render_scale, 0.75)
    assert_eq(runtime.get_viewport().scaling_3d_scale, 0.75)
    assert_eq(store.document.quality.render_scale, 0.75)


func test_exported_replay_runner_is_available_to_the_main_scene() -> void:
    var runner_script := load("res://common/flight/replay_integration_runner.gd")

    assert_not_null(runner_script)


func test_native_failure_freezes_before_airsim_runtime_side_effects() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var primary := FailingAtomicNative.new()
    var secondary := SecondaryAtomicNative.new()
    var secondary_body := RigidBody3D.new()
    runtime.add_child(secondary_body)
    runtime.native = primary
    runtime._airsim_secondary_native = secondary
    runtime.secondary_drone_body = secondary_body
    runtime._airsim_vehicle_name = "DroneA"
    runtime._airsim_vehicle_names = ["DroneA", "DroneB"]
    runtime.airsim_session = AirSimSession.new(240)
    runtime.takeoff_requested = true
    runtime._airsim_vehicle_contexts["DroneB"] = {"api_control": true, "armed": true}

    runtime._physics_process(1.0 / 240.0)

    assert_eq(primary.step_calls, 1)
    assert_eq(secondary.sync_calls, 0)
    assert_eq(runtime.airsim_session.frame_index, 0)
    assert_true(runtime.paused)
    assert_true(secondary_body.freeze)
    assert_true(secondary_body.sleeping)
    assert_eq(runtime.last_error_message, "AeroSimNative.step_angle_mode: InvalidControlOutput: simulation")


func test_secondary_native_failure_freezes_before_airsim_runtime_side_effects() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var primary := SuccessfulAtomicNative.new()
    var secondary := SecondaryAtomicNative.new()
    var secondary_body := CollisionProbeBody.new()
    autofree(secondary_body)
    get_tree().root.add_child(secondary_body)
    runtime.native = primary
    runtime._airsim_secondary_native = secondary
    runtime.secondary_drone_body = secondary_body
    runtime._airsim_vehicle_name = "DroneA"
    runtime._airsim_vehicle_names = ["DroneA", "DroneB"]
    runtime.airsim_session = AirSimSession.new(240)
    runtime.takeoff_requested = true
    runtime._airsim_vehicle_contexts["DroneB"] = {"api_control": true, "armed": true}

    runtime._physics_process(1.0 / 240.0)

    assert_eq(primary.step_calls, 1)
    assert_eq(secondary.sync_calls, 1)
    assert_eq(secondary.step_calls, 1)
    assert_eq(runtime.airsim_session.frame_index, 0)
    assert_true(runtime.paused)
    assert_true(secondary_body.freeze)
    assert_true(secondary_body.sleeping)
    assert_eq(runtime.last_error_message, "AeroSimNative.step_collision_angle_mode: InvalidControlOutput: simulation")


func test_runtime_replay_records_and_replays_two_bound_native_vehicles() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    if not ClassDB.class_exists("AeroSimNative"):
        pending("native extension is intentionally unavailable in GUT recovery mode")
        return
    var upper: Object = ClassDB.instantiate("AeroSimNative")
    var lower: Object = ClassDB.instantiate("AeroSimNative")
    if upper == null or lower == null:
        pending("native extension is intentionally unavailable in GUT recovery mode")
        return
    assert_not_null(upper)
    assert_not_null(lower)
    var per_motor := {
        "inertia_frd": Vector3(0.01, 0.01, 0.02),
        "position_frd": [Vector3(-0.1, 0.1, 0.0), Vector3(0.1, 0.1, 0.0), Vector3(-0.1, -0.1, 0.0), Vector3(0.1, -0.1, 0.0)],
        "spin_direction": [1.0, -1.0, -1.0, 1.0],
        "max_thrust_per_motor_newtons": 1.0,
        "max_current_per_motor_a": 1.0,
        "yaw_torque_per_newton": 0.01,
    }
    for vehicle in [upper, lower]:
        assert_true(bool(vehicle.call("set_hardware_mass_kg", 1.0)))
        assert_true(bool(vehicle.call("set_hardware_power_model", 4.0, 0.5, 0.03, 22.2, 6.0, 0.003, 4.0)))
        assert_true(bool(vehicle.call("set_hardware_telemetry_model", 10000.0, 1000.0)))
        assert_true(bool(vehicle.call("set_hardware_per_motor_model", per_motor)))
        var config_json: String = runtime._replay_canonical_json(vehicle.call("replay_vehicle_config_manifest"))
        var config_hash := String(vehicle.call("replay_manifest_hash", config_json))
        assert_true(bool(vehicle.call("set_config_hash", config_hash)))
    runtime.native = upper
    runtime._airsim_secondary_native = lower
    runtime._airsim_vehicle_name = "DroneA"
    runtime._airsim_vehicle_names = ["DroneA", "DroneB"]
    runtime.airsim_session = AirSimSession.new(240)
    runtime.drone_body = CollisionProbeBody.new()
    runtime.secondary_drone_body = CollisionProbeBody.new()
    autofree(runtime.drone_body)
    autofree(runtime.secondary_drone_body)
    get_tree().root.add_child(runtime.drone_body)
    get_tree().root.add_child(runtime.secondary_drone_body)
    runtime.takeoff_requested = true
    runtime._airsim_vehicle_contexts["DroneB"] = {
        "api_control": true,
        "armed": true,
        "command_state": {},
        "hold_controls": {"mode": "ANGLE", "throttle": 0.0, "roll": 0.0, "pitch": 0.0, "yaw_rate": 0.0},
        "command_remaining_frames": 0,
    }

    runtime._begin_complete_replay_recording({"SettingsVersion": 1.2, "SimMode": "Multirotor"})
    assert_true(runtime._replay_recording_active)
    runtime._physics_process(1.0 / 240.0)
    assert_true(bool(lower.call("flight_control_armed")))
    var finish: Dictionary = runtime._finish_complete_replay_recording("gut-runtime")
    assert_true(bool(finish.get("ok", false)))
    var recorded: Dictionary = JSON.parse_string(String(finish.get("serialized", "")))
    assert_true(recorded.events.size() >= 2)
    var replay: Dictionary = runtime.replay_complete_session(
            String(finish.get("serialized", "")), runtime._replay_settings_manifest_hash,
            runtime._replay_upper_config_manifest_hash, runtime._replay_lower_config_manifest_hash)
    assert_true(bool(replay.get("ok", false)), "runtime replay failed: %s" % replay)

    var altered_manifest := recorded.duplicate(true)
    altered_manifest.vehicles[0].config.mass_kg = 1.25
    var altered_result: Dictionary = runtime.replay_complete_session(
            JSON.stringify(altered_manifest), runtime._replay_settings_manifest_hash,
            runtime._replay_upper_config_manifest_hash, runtime._replay_lower_config_manifest_hash)
    assert_false(bool(altered_result.get("ok", true)))

    var swapped_manifest := recorded.duplicate(true)
    swapped_manifest.vehicles[0].name = "DroneB"
    swapped_manifest.vehicles[1].name = "DroneA"
    var swapped_result: Dictionary = runtime.replay_complete_session(
            JSON.stringify(swapped_manifest), runtime._replay_settings_manifest_hash,
            runtime._replay_upper_config_manifest_hash, runtime._replay_lower_config_manifest_hash)
    assert_false(bool(swapped_result.get("ok", true)))


func test_native_failure_freezes_continue_for_frames_session() -> void:
    _assert_native_failure_freezes_explicit_session(false)


func test_native_failure_freezes_continue_for_time_session() -> void:
    _assert_native_failure_freezes_explicit_session(true)


func _assert_native_failure_freezes_explicit_session(use_time: bool) -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var native := FailingStepNative.new()
    var body := CollisionProbeBody.new()
    autofree(body)
    get_tree().root.add_child(body)
    runtime.native = native
    runtime.drone_body = body
    runtime.screen = "flight"
    runtime.takeoff_requested = true
    runtime._airsim_vehicle_name = "Drone1"
    runtime._airsim_vehicle_names = ["Drone1"]
    runtime.airsim_session = AirSimSession.new(240)
    runtime.airsim_sensor_suite = AirSimSensorSuite.new()
    assert_true(runtime.airsim_sensor_suite.configure({
        "Vehicles": {"Drone1": {"VehicleType": "SimpleFlight", "Sensors": {}}},
    }, ["Drone1"]).ok)
    var start: Dictionary = runtime.airsim_session.continue_for_time(2.0 / 240.0) if use_time else runtime.airsim_session.continue_for_frames(2)
    assert_true(start.ok)

    runtime._physics_process(1.0 / 240.0)
    var frame_after_failure := runtime.airsim_session.frame_index
    var sensor_samples_after_failure: int = int(runtime.airsim_sensor_suite.stats("Drone1", AirSimSensorSuite.SENSOR_IMU, "").sample_count)
    var body_position_after_failure := body.global_position

    assert_true(runtime.paused)
    assert_true(runtime.airsim_session.is_paused())
    assert_true(body.freeze)
    assert_true(body.sleeping)
    assert_eq(runtime.last_error_message, "Native simulation step failed")
    assert_eq(runtime.screen, "flight")

    runtime._process(0.0)
    runtime._physics_process(1.0 / 240.0)

    assert_eq(native.step_calls, 1)
    assert_eq(native.sync_calls, 1)
    assert_eq(runtime.airsim_session.frame_index, frame_after_failure)
    assert_eq(runtime.airsim_sensor_suite.stats("Drone1", AirSimSensorSuite.SENSOR_IMU, "").sample_count, sensor_samples_after_failure)
    assert_eq(body.global_position, body_position_after_failure)
    assert_true(body.freeze)


func test_runtime_rejects_more_than_two_named_vehicles_before_dashboard_setup() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    var validation: Dictionary = runtime._validate_airsim_startup_settings({
        "SettingsVersion": 1.2,
        "SimMode": "Multirotor",
        "Vehicles": {
            "DroneA": {"VehicleType": "SimpleFlight"},
            "DroneB": {"VehicleType": "SimpleFlight"},
            "DroneC": {"VehicleType": "SimpleFlight"},
        },
    })

    assert_false(validation.ok)
    assert_string_contains(validation.error, "one or two")
    runtime.free()


func test_runtime_rejects_secondary_px4_without_a_second_bridge() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    var validation: Dictionary = runtime._validate_airsim_startup_settings({
        "SettingsVersion": 1.2,
        "SimMode": "Multirotor",
        "Vehicles": {
            "DroneA": {"VehicleType": "SimpleFlight"},
            "DroneB": {"VehicleType": "PX4Multirotor"},
        },
    })

    assert_false(validation.ok)
    assert_string_contains(validation.error, "secondary")
    assert_string_contains(validation.error, "PX4Multirotor")
    runtime.free()


func test_single_vehicle_disables_secondary_collision_shape_and_restores_scene_ownership() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    var body := RigidBody3D.new()
    body.collision_layer = 4
    body.collision_mask = 8
    var shape := CollisionShape3D.new()
    body.add_child(shape)
    runtime.add_child(body)
    runtime.secondary_drone_body = body

    runtime._set_secondary_collision_enabled(false)
    assert_eq(body.collision_layer, 0)
    assert_eq(body.collision_mask, 0)
    assert_true(shape.disabled)

    runtime._set_secondary_collision_enabled(true)
    assert_eq(body.collision_layer, 4)
    assert_eq(body.collision_mask, 8)
    assert_false(shape.disabled)
    runtime.free()


func test_set_paused_freezes_and_sleeps_secondary_until_resume() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    var secondary_body := RigidBody3D.new()
    runtime.add_child(secondary_body)
    runtime.secondary_drone_body = secondary_body
    var debug_panel := FakeBodyDragPanel.new()
    runtime.add_child(debug_panel)
    runtime.body_drag_debug_panel = debug_panel

    runtime.set_paused(true, false)
    assert_true(secondary_body.freeze)
    assert_true(secondary_body.sleeping)
    assert_true(debug_panel.paused)
    assert_false(debug_panel.blind_mode)

    runtime.set_paused(false, false)
    assert_false(secondary_body.freeze)
    assert_false(secondary_body.sleeping)
    assert_false(debug_panel.paused)
    assert_false(debug_panel.blind_mode)
    runtime.free()


func test_pause_panel_exposes_the_frozen_overlay_contract() -> void:
    var runtime := FlightRuntime.new()
    runtime.flight_hud_layer = CanvasLayer.new()
    runtime.add_child(runtime.flight_hud_layer)

    runtime._build_pause_panel()

    var names := []
    for child in runtime.pause_panel.get_node("Rows").get_children():
        if child is Button:
            names.append(String(child.name))
    assert_eq(names, [
        "Resume",
        "Reset",
        "ChangeSpawn",
        "Rates",
        "Camera",
        "OSD",
        "ControllerMonitor",
        "StatusDiagram",
        "Exit",
    ])
    runtime.free()


func test_status_diagram_from_pause_exposes_user_return_button() -> void:
    var runtime := FlightRuntime.new()
    runtime.flight_hud_layer = CanvasLayer.new()
    runtime.add_child(runtime.flight_hud_layer)

    runtime._build_pause_panel()
    runtime._show_status_diagram_from_pause()

    assert_true(runtime.status_diagram_fullscreen)
    var back_button := runtime.status_diagram_back_button as Button
    assert_not_null(back_button)
    back_button.pressed.emit()
    assert_false(runtime.status_diagram_fullscreen)
    assert_true(runtime.pause_panel.visible)
    runtime.free()


func test_respawn_rearms_only_after_the_reset_commit() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    spawn.position = Vector3(3.0, 2.0, -5.0)
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.native = FakeNative.new()
    runtime.native.armed = true
    runtime.airsim_session = AirSimSession.new(Engine.physics_ticks_per_second)
    runtime.airsim_sensor_suite = AirSimSensorSuite.new()
    runtime.airsim_rpc_server = AirSimRpcServer.new()
    runtime.airsim_rpc_server.settings = {"Vehicles": {}}
    assert_true(runtime.airsim_sensor_suite.configure(runtime.airsim_rpc_server.settings, [""]).ok)
    runtime._advance_airsim_sensors()
    runtime.screen = "flight"
    runtime.takeoff_requested = true

    runtime.respawn()
    await _await_runtime_reset_commit(runtime)

    assert_null(runtime.demo_flight_route)
    assert_true(runtime.native.armed)
    assert_true(runtime.native.disarmed)
    assert_true(runtime.takeoff_requested)
    assert_false(runtime.paused)
    assert_eq(runtime.reset_hold_frames, maxi(1, Engine.physics_ticks_per_second / 4))
    assert_true(runtime.drone_body.freeze)
    assert_true(runtime.drone_body.sleeping)
    assert_eq(runtime.drone_body.global_position, spawn.global_position)
    assert_eq(runtime.drone_body.linear_velocity, Vector3.ZERO)
    assert_eq(runtime.drone_body.angular_velocity, Vector3.ZERO)
    var state: Dictionary = runtime._airsim_state("")
    var kinematics: Dictionary = state.state.kinematics_estimated
    assert_eq(kinematics.position, {"x_val": 0.0, "y_val": 0.0, "z_val": 0.0})
    assert_eq(kinematics.linear_velocity, {"x_val": 0.0, "y_val": 0.0, "z_val": 0.0})
    assert_eq(runtime.airsim_sensor_suite.stats("", AirSimSensorSuite.SENSOR_LIDAR, "").sample_count, 1)
    for _frame in runtime.reset_hold_frames:
        runtime._physics_process(0.0)
    assert_eq(runtime.reset_hold_frames, 0)
    assert_false(runtime.drone_body.freeze)
    assert_false(runtime.drone_body.sleeping)
    runtime.airsim_rpc_server.free()
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_change_spawn_cycles_formal_markers_and_preserves_arm_state() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var north := Marker3D.new()
    north.name = "SpawnNorth"
    north.position = Vector3(0.0, 0.6, -24.0)
    map.add_child(north)
    var south := Marker3D.new()
    south.name = "SpawnSouth"
    south.position = Vector3(-24.0, 0.6, 24.0)
    map.add_child(south)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.native = FakeNative.new()
    runtime.native.armed = true
    runtime.screen = "flight"

    runtime.change_spawn()
    await _await_runtime_reset_commit(runtime)
    assert_eq(runtime.current_spawn_index, 1)
    assert_eq(runtime.drone_body.global_position, south.global_position)
    assert_true(runtime.native.armed)

    runtime.change_spawn()
    await _await_runtime_reset_commit(runtime)
    assert_eq(runtime.current_spawn_index, 0)
    assert_eq(runtime.drone_body.global_position, north.global_position)
    assert_true(runtime.native.armed)
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_fixed_xbox_reset_and_start_x_chord_use_distinct_actions() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var north := Marker3D.new()
    north.name = "SpawnNorth"
    north.position = Vector3(0.0, 0.6, -24.0)
    map.add_child(north)
    var south := Marker3D.new()
    south.name = "SpawnSouth"
    south.position = Vector3(-24.0, 0.6, 24.0)
    map.add_child(south)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.native = FakeNative.new()
    runtime.native.armed = true
    runtime.screen = "flight"
    runtime.session_gamepad_device_id = 7
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.new()

    var x := InputEventJoypadButton.new()
    x.device = 7
    x.button_index = JOY_BUTTON_X
    x.pressed = true
    runtime._unhandled_input(x)
    await _await_runtime_reset_commit(runtime)
    assert_eq(runtime.current_spawn_index, 0)
    assert_eq(runtime.drone_body.global_position, north.global_position)

    var start := InputEventJoypadButton.new()
    start.device = 7
    start.button_index = JOY_BUTTON_START
    start.pressed = true
    runtime._unhandled_input(start)
    runtime._unhandled_input(x)
    await _await_runtime_reset_commit(runtime)
    assert_eq(runtime.current_spawn_index, 1)
    assert_eq(runtime.drone_body.global_position, south.global_position)

    start.pressed = false
    runtime._unhandled_input(start)
    runtime._unhandled_input(x)
    await _await_runtime_reset_commit(runtime)
    assert_eq(runtime.current_spawn_index, 1)
    assert_eq(runtime.drone_body.global_position, south.global_position)

    runtime.handle_controller_connection_changed(7, false)
    assert_false(runtime.gamepad_pause_pressed)
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_respawn_disarms_px4_until_a_post_commit_heartbeat_rearms_it() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    var bridge := Px4SitlBridge.new()
    assert_true(bridge.configure({
        "VehicleType": "PX4Multirotor",
        "Transport": "Fake",
        "HeartbeatTimeout": 1.0,
        "FailureTimeout": 3.0,
        "ActuatorTimeout": 1.0,
        "UseSerial": false,
        "LockStep": true,
    }).ok)
    assert_true(bridge.start().ok)
    bridge.inject_heartbeat(false)
    bridge.poll(0.0)
    bridge.arm_disarm(true)
    bridge.inject_heartbeat(true)
    bridge.inject_actuators([0.5, 0.5, 0.5, 0.5])
    bridge.poll(0.01)
    runtime.px4_sitl_bridge = bridge
    runtime.screen = "flight"

    assert_eq(bridge.state, "armed")
    runtime.respawn()
    await _await_runtime_reset_commit(runtime)

    assert_eq(bridge.state, "connected")
    assert_false(bridge.is_authority_active())
    assert_true(bridge.arm_disarm(true).ok)
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_reset_pending_blocks_control_until_the_physics_ack_is_committed() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    spawn.position = Vector3(3.0, 2.0, -5.0)
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.native = FakeNative.new()
    runtime.native.armed = true
    runtime.airsim_session = AirSimSession.new(240)
    runtime.screen = "flight"

    assert_true(runtime.reset_to_spawn())
    assert_eq(runtime.screen, "reset_pending")
    assert_true(runtime.paused)
    assert_false(runtime.airsim_session.is_paused())
    assert_false(runtime.native.disarmed)
    assert_eq(runtime.drone_body.global_position, Vector3.ZERO)
    assert_eq(runtime._airsim_enable_api_control(true, "").get("error"), "reset_pending")
    assert_eq(runtime._airsim_arm_disarm(true, "").get("error"), "reset_pending")
    assert_eq(runtime._airsim_command("takeoff", [1.0, ""], "").get("error"), "reset_pending")
    runtime.request_takeoff()
    assert_eq(runtime.last_error_message, "Arm blocked: reset_pending")

    await _await_runtime_reset_commit(runtime)

    assert_eq(runtime.screen, "preflight")
    assert_true(runtime.native.disarmed)
    assert_false(runtime.paused)
    assert_false(runtime.airsim_session.is_paused())
    assert_eq(runtime.drone_body.global_position, spawn.global_position)
    assert_eq(runtime.drone_body.linear_velocity, Vector3.ZERO)
    assert_eq(runtime.drone_body.angular_velocity, Vector3.ZERO)
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_reset_commits_primary_and_secondary_bodies_before_preflight_ready() -> void:
    var runtime := ResetPublicationRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    spawn.position = Vector3(6.0, 1.5, -4.0)
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    runtime.secondary_drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    get_tree().root.add_child(runtime.secondary_drone_body)
    runtime.native = ResetRecordingNative.new()
    runtime._airsim_secondary_native = ResetRecordingNative.new()
    runtime.screen = "flight"

    assert_true(runtime.reset_to_spawn())
    assert_eq(runtime.screen, "reset_pending")
    assert_eq(runtime.drone_body.global_position, Vector3.ZERO)
    assert_eq(runtime.secondary_drone_body.global_position, Vector3.ZERO)

    await _await_runtime_reset_commit(runtime)

    assert_eq(runtime.screen, "preflight")
    assert_eq(runtime.drone_body.global_position, spawn.global_position)
    assert_eq(runtime.secondary_drone_body.global_position, spawn.global_position + Vector3(1.0, 0.0, 0.0))
    assert_eq(runtime.drone_body.linear_velocity, Vector3.ZERO)
    assert_eq(runtime.secondary_drone_body.linear_velocity, Vector3.ZERO)
    assert_true(runtime.native.disarmed)
    assert_true(runtime._airsim_secondary_native.disarmed)
    assert_eq(runtime.native.reset_flight_count, 1)
    assert_eq(runtime.native.disarm_count, 1)
    assert_eq(runtime._airsim_secondary_native.reset_flight_count, 1)
    assert_eq(runtime._airsim_secondary_native.disarm_count, 1)
    assert_eq(runtime.kinematic_reset_count, 1)
    runtime.drone_body.free()
    runtime.secondary_drone_body.free()
    runtime.free()
    map.queue_free()


func test_reset_pending_does_not_publish_or_mutate_native_airsim_or_trial_state() -> void:
    var runtime := ResetPublicationRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    spawn.position = Vector3(8.0, 2.0, -6.0)
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = UnacknowledgedResetBody.new()
    runtime.native = ResetRecordingNative.new()
    runtime.airsim_session = AirSimSession.new(240)
    runtime.environment_state = EnvironmentState.new()
    assert_true(runtime.environment_state.apply({"rain": 0.75, "weather_enabled": true}).ok)
    runtime.time_trial = TimeTrial.new()
    runtime.time_trial.configure([Vector3(1.0, 0.0, 0.0)], Vector3(2.0, 0.0, 0.0))
    runtime.time_trial.start()
    runtime.time_trial.elapsed_seconds = 4.0
    runtime._replay_recording_active = true
    runtime.screen = "flight"
    var camera_world := Node3D.new()
    runtime.chase_camera = Camera3D.new()
    camera_world.add_child(runtime.chase_camera)
    var camera_surface := AirSimCameraSurface.new()
    camera_world.add_child(camera_surface)
    get_tree().root.add_child(camera_world)
    camera_surface.configure(
        camera_world,
        Callable(runtime, "_airsim_camera_source"),
        Callable(runtime, "_airsim_camera_vehicle"),
        runtime.airsim_session,
        {},
        Callable(runtime, "_airsim_camera_origin"))

    assert_true(runtime.reset_to_spawn())

    assert_eq(runtime.native.reset_operation_count, 0)
    assert_eq(runtime.native.reset_flight_count, 0)
    assert_eq(runtime.native.disarm_count, 0)
    assert_eq(runtime.kinematic_reset_count, 0)
    assert_eq(float(runtime.environment_state.snapshot().rain), 0.75)
    assert_true(runtime.time_trial.active)
    assert_eq(runtime.time_trial.elapsed_seconds, 4.0)
    assert_eq(runtime._airsim_state("" ).get("error"), "reset_pending")
    assert_eq(runtime._airsim_sensor(2, "imu", "").get("error"), "reset_pending")
    assert_null(runtime._airsim_camera_source())
    var image_result := camera_surface.capture([{
        "camera_name": "front_center",
        "image_type": 0,
        "pixels_as_float": false,
        "compress": false,
    }], "")
    assert_eq(image_result.get("error"), "camera source is unavailable")
    runtime.free()
    map.queue_free()
    camera_world.queue_free()


func test_reset_ack_timeout_discards_all_native_and_airsim_publication() -> void:
    var runtime := ResetPublicationRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = UnacknowledgedResetBody.new()
    runtime.native = ResetRecordingNative.new()
    runtime.airsim_session = AirSimSession.new(240)
    runtime.environment_state = EnvironmentState.new()
    assert_true(runtime.environment_state.apply({"rain": 0.4, "weather_enabled": true}).ok)
    runtime.time_trial = TimeTrial.new()
    runtime.time_trial.configure([Vector3(1.0, 0.0, 0.0)], Vector3(2.0, 0.0, 0.0))
    runtime.time_trial.start()
    runtime.time_trial.elapsed_seconds = 3.0
    runtime._replay_recording_active = true
    runtime.screen = "flight"

    assert_true(runtime.reset_to_spawn())
    for _frame in 9:
        runtime._advance_reset_pending()

    assert_eq(runtime.screen, "error")
    assert_true(runtime.paused)
    assert_true(runtime.drone_body.freeze)
    assert_true(runtime.drone_body.sleeping)
    assert_eq(runtime.native.reset_operation_count, 0)
    assert_eq(runtime.native.environment_record_count, 0)
    assert_eq(runtime.native.reset_flight_count, 0)
    assert_eq(runtime.native.disarm_count, 0)
    assert_eq(runtime.kinematic_reset_count, 0)
    assert_eq(float(runtime.environment_state.snapshot().rain), 0.4)
    assert_true(runtime.time_trial.active)
    assert_eq(runtime.time_trial.elapsed_seconds, 3.0)
    assert_eq(runtime._airsim_state("").get("error"), "reset_failed")
    assert_eq(runtime._airsim_sensor(2, "imu", "").get("error"), "reset_failed")
    runtime.free()
    map.queue_free()


func test_post_commit_arm_failure_never_resumes_or_resets_the_trial_twice() -> void:
    var runtime := ArmOrderingRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.native = ArmRejectingNative.new()
    runtime.keyboard_fallback_explicitly_selected = true
    runtime.screen = "preflight"
    runtime.time_trial = CountingTimeTrial.new()
    runtime.time_trial.configure([Vector3(1.0, 0.0, 0.0)], Vector3(2.0, 0.0, 0.0))
    runtime.time_trial.reset_count = 0

    runtime.arm_and_takeoff()
    await _await_runtime_reset_commit(runtime)

    assert_eq(runtime.screen, "error")
    assert_true(runtime.paused)
    assert_false(runtime.takeoff_requested)
    assert_false(runtime.time_trial.active)
    assert_eq(runtime.time_trial.reset_count, 1)
    assert_true(runtime.drone_body.freeze)
    assert_true(runtime.drone_body.sleeping)
    assert_true(runtime.native.disarmed)
    assert_eq(runtime.native.arm_attempt_count, 1)
    assert_false(runtime.pause_values.has(false))
    assert_eq(runtime.last_error_message, "Quick Fly cannot arm: test_arm_rejected")
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_prearmed_request_takeoff_rearms_once_after_the_reset_commit() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.native = ArmPreservingResetNative.new()
    runtime.native.armed = true
    runtime.screen = "preflight"

    runtime.request_takeoff()
    await _await_runtime_reset_commit(runtime)

    assert_eq(runtime.screen, "flight")
    assert_true(runtime.takeoff_requested)
    assert_false(runtime.paused)
    assert_true(runtime._flight_control_armed())
    assert_eq(runtime.native.arm_attempt_count, 1)
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_prearmed_request_takeoff_arm_failure_stays_terminal_after_commit() -> void:
    var runtime := ArmOrderingRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.native = PreArmedRejectingNative.new()
    runtime.native.armed = true
    runtime.screen = "preflight"

    runtime.request_takeoff()
    await _await_runtime_reset_commit(runtime)

    assert_eq(runtime.screen, "error")
    assert_true(runtime.paused)
    assert_false(runtime.takeoff_requested)
    assert_false(runtime._reset_arm_after_commit)
    assert_true(runtime.drone_body.freeze)
    assert_true(runtime.drone_body.sleeping)
    assert_eq(runtime.native.arm_attempt_count, 1)
    assert_false(runtime.pause_values.has(false))
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_successful_deferred_takeoff_resets_the_time_trial_once() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.native = FakeNative.new()
    runtime.native.armed = true
    runtime.time_trial = CountingTimeTrial.new()
    runtime.time_trial.configure([Vector3(1.0, 0.0, 0.0)], Vector3(2.0, 0.0, 0.0))
    runtime.time_trial.reset_count = 0

    runtime.request_takeoff()
    await _await_runtime_reset_commit(runtime)

    assert_eq(runtime.time_trial.reset_count, 1)
    assert_true(runtime.time_trial.active)
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_rpc_reset_timeout_preserves_public_session_and_control_state() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = UnacknowledgedResetBody.new()
    runtime.native = ResetRecordingNative.new()
    runtime.airsim_session = AirSimSession.new(240)
    runtime.airsim_session.simulation_time_seconds = 3.0
    runtime.airsim_session.set_paused(true)
    runtime.airsim_rpc_server = preload("res://common/rpc/airsim_rpc_server.gd").new()
    runtime.airsim_rpc_server.set_session(runtime.airsim_session)
    runtime.airsim_rpc_server.set_publication_error_handler(Callable(runtime, "_reset_publication_error"))
    runtime.airsim_rpc_server.set_reset_lifecycle_handlers(
        Callable(runtime, "_begin_rpc_reset"),
        Callable(runtime, "_rpc_reset_status"),
        Callable(runtime, "_abort_rpc_reset"))
    runtime.airsim_rpc_server.start_with_settings({
        "SettingsVersion": 1.2,
        "SimMode": "Multirotor",
        "ApiServerPort": 41459,
        "RpcEnabled": false,
        "Vehicles": {"Drone1": {"VehicleType": "SimpleFlight"}},
    })
    runtime.airsim_rpc_server._api_control["Drone1"] = true
    runtime.airsim_rpc_server._armed["Drone1"] = true

    var pending: Dictionary = runtime._begin_rpc_reset()

    assert_true(pending.ok)
    assert_eq(runtime.airsim_session.simulation_time_seconds, 3.0)
    assert_true(runtime.airsim_session.is_paused())
    assert_true(runtime.airsim_rpc_server._api_control["Drone1"])
    assert_true(runtime.airsim_rpc_server._armed["Drone1"])
    assert_string_contains(runtime.airsim_rpc_server.dispatch([0, 902, "isApiControlEnabled", [""]])[2], "reset_pending")
    assert_string_contains(runtime.airsim_rpc_server.dispatch([0, 903, "simGetImages", [[], "", false]])[2], "reset_pending")
    for _frame in 9:
        runtime._advance_reset_pending()

    var failed: Dictionary = runtime._rpc_reset_status(int(pending.generation))
    assert_eq(failed.state, "failed")
    assert_eq(runtime.airsim_session.simulation_time_seconds, 3.0)
    assert_true(runtime.airsim_session.is_paused())
    assert_true(runtime.airsim_rpc_server._api_control["Drone1"])
    assert_true(runtime.airsim_rpc_server._armed["Drone1"])
    runtime.airsim_rpc_server.free()
    runtime.free()
    map.queue_free()


func test_rpc_reset_replay_starts_a_new_timestamp_epoch_after_its_environment_baseline() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.native = ResetRecordingNative.new()
    runtime.environment_state = EnvironmentState.new()
    assert_true(runtime.environment_state.apply({"rain": 0.6, "weather_enabled": true}).ok)
    runtime.airsim_session = AirSimSession.new(240)
    runtime.airsim_session.simulation_time_seconds = 3.0
    runtime._replay_recording_active = true
    runtime.airsim_rpc_server = preload("res://common/rpc/airsim_rpc_server.gd").new()
    runtime.airsim_rpc_server.set_session(runtime.airsim_session)
    runtime.airsim_rpc_server.set_replay_handlers(
        Callable(runtime, "_record_replay_simulation_operation"),
        Callable(),
        Callable(runtime, "_record_replay_reset_environment"))
    runtime.airsim_rpc_server.set_reset_lifecycle_handlers(
        Callable(runtime, "_begin_rpc_reset"),
        Callable(runtime, "_rpc_reset_status"),
        Callable(runtime, "_abort_rpc_reset"))

    var result: Dictionary = runtime._begin_rpc_reset()
    assert_true(result.ok)
    assert_eq(runtime._rpc_reset_status(int(result.generation)).state, "committed")
    runtime.airsim_rpc_server._active_reset_generation = int(result.generation)
    runtime.airsim_rpc_server._flush_pending_reset_waiters()
    runtime.airsim_session.advance_frame()
    runtime._record_replay_simulation_operation(2, 1.0)
    runtime.airsim_session.advance_frame()
    runtime._record_replay_simulation_operation(2, 1.0)

    assert_eq(runtime.native.replay_event_order, ["reset", "environment", "operation_2", "operation_2"])
    assert_gt(runtime.native.replay_timestamps[1], runtime.native.replay_timestamps[0])
    assert_gt(runtime.native.replay_timestamps[2], runtime.native.replay_timestamps[1])
    assert_gt(runtime.native.replay_timestamps[3], runtime.native.replay_timestamps[2])
    assert_eq(runtime.native.environment_record_count, 1)
    assert_eq(float(runtime.environment_state.snapshot().rain), 0.0)
    runtime.airsim_rpc_server.free()
    runtime.free()
    map.queue_free()


func test_rpc_reset_seeds_lidar_in_the_zero_time_epoch() -> void:
    var runtime := FlightRuntime.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    spawn.position = Vector3(7.0, 2.0, -5.0)
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime.drone_body.global_position = Vector3(-3.0, 1.0, 4.0)
    runtime.native = FakeNative.new()
    runtime.airsim_session = AirSimSession.new(240)
    runtime.airsim_session.simulation_time_seconds = 3.0
    runtime._airsim_vehicle_name = "Drone1"
    runtime._airsim_vehicle_names = ["Drone1"]
    runtime.airsim_sensor_suite = AirSimSensorSuite.new()
    runtime.airsim_rpc_server = AirSimRpcServer.new()
    runtime.airsim_rpc_server.settings = {"Vehicles": {"Drone1": {"VehicleType": "SimpleFlight", "Sensors": {}}}}
    runtime.airsim_rpc_server.set_session(runtime.airsim_session)
    runtime.airsim_rpc_server.set_reset_lifecycle_handlers(
        Callable(runtime, "_begin_rpc_reset"),
        Callable(runtime, "_rpc_reset_status"),
        Callable(runtime, "_abort_rpc_reset"))
    assert_true(runtime.airsim_sensor_suite.configure(runtime.airsim_rpc_server.settings, ["Drone1"]).ok)
    runtime._advance_airsim_sensors()
    assert_gt(runtime.airsim_sensor_suite.get_sensor("Drone1", AirSimSensorSuite.SENSOR_LIDAR, "").time_stamp, 0)

    var pending: Dictionary = runtime._begin_rpc_reset()
    assert_true(pending.ok)
    await _await_runtime_reset_commit(runtime)
    runtime.airsim_rpc_server._active_reset_generation = int(pending.generation)
    runtime.airsim_rpc_server._flush_pending_reset_waiters()
    runtime._physics_process(1.0 / 240.0)

    var lidar: Dictionary = runtime.airsim_sensor_suite.get_sensor("Drone1", AirSimSensorSuite.SENSOR_LIDAR, "")
    assert_eq(lidar.time_stamp, 0)
    assert_eq(lidar.pose.position, runtime._airsim_state("Drone1").state.kinematics_estimated.position)
    runtime.airsim_rpc_server.free()
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_participant_mode_is_independent_and_hides_debug_panel_input() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var panel_script := load("res://addons/debug_api/aerosim_body_drag_panel.gd")
    var runtime = runtime_script.new()
    var panel = panel_script.new()
    get_tree().root.add_child(panel)
    runtime.body_drag_debug_panel = panel
    var debug_canvas: Control = panel.get("_panel")
    var focus_button := Button.new()
    debug_canvas.add_child(focus_button)
    focus_button.grab_focus()

    runtime.set_paused(true, false)
    assert_true(debug_canvas.visible)
    assert_eq(String(panel.call("_text_value", "body_drag_operating_state")), "PAUSED")

    assert_true(runtime.has_method("set_participant_mode"))
    if not runtime.has_method("set_participant_mode"):
        panel.queue_free()
        runtime.free()
        return
    runtime.set_participant_mode(true)
    assert_true(runtime.participant_mode)
    assert_false(debug_canvas.visible)
    assert_false(panel.is_processing_input())
    assert_false(panel.get("_api").is_processing_input())
    assert_ne(panel.get_viewport().gui_get_focus_owner(), focus_button)

    runtime.set_paused(false, false)
    assert_false(debug_canvas.visible)
    runtime.set_participant_mode(false)
    assert_true(debug_canvas.visible)
    assert_true(panel.is_processing_input())
    panel.call("set_screen_visible", false)
    assert_false(debug_canvas.visible)
    panel.call("set_screen_visible", true)
    assert_true(debug_canvas.visible)
    panel.queue_free()
    runtime.free()


func test_body_drag_panel_waits_for_cold_start_telemetry() -> void:
    var panel_script := load("res://addons/debug_api/aerosim_body_drag_panel.gd")
    var panel = panel_script.new()
    get_tree().root.add_child(panel)
    await get_tree().process_frame

    assert_eq(String(panel.call("_text_value", "body_drag_operating_state")), "WAITING / UNAVAILABLE")
    assert_eq(String(panel.call("_vector", "wind_world_mps")), "WAITING / UNAVAILABLE")
    assert_eq(String(panel.call("_schema_status")), "WAITING / UNAVAILABLE")
    assert_eq(String(panel.call("_timestamp_status")), "WAITING / UNAVAILABLE")
    assert_false(String(panel.call("_vector", "wind_world_mps")).contains("NaN"))
    assert_eq(int(panel.get("_panel").get_config("anchor")), 2)
    panel.queue_free()


func test_direct_spawn_reset_clears_primary_acceleration_sampling_state() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    var map := Node3D.new()
    var spawn := Marker3D.new()
    spawn.name = "SpawnNorth"
    map.add_child(spawn)
    get_tree().root.add_child(map)
    runtime.loaded_map = map
    runtime.drone_body = CollisionProbeBody.new()
    get_tree().root.add_child(runtime.drone_body)
    runtime._airsim_last_velocity = Vector3(4.0, 5.0, 6.0)
    runtime._airsim_linear_acceleration = Vector3(7.0, 8.0, 9.0)
    runtime._airsim_last_body_angular_velocity = Vector3(1.0, 2.0, 3.0)
    runtime._airsim_angular_acceleration = Vector3(4.0, 5.0, 6.0)

    assert_true(runtime.reset_to_spawn())

    await _await_runtime_reset_commit(runtime)

    assert_eq(runtime._airsim_last_velocity, Vector3.ZERO)
    assert_eq(runtime._airsim_linear_acceleration, Vector3.ZERO)
    assert_eq(runtime._airsim_last_body_angular_velocity, Vector3.ZERO)
    assert_eq(runtime._airsim_angular_acceleration, Vector3.ZERO)
    runtime.drone_body.free()
    runtime.free()
    map.queue_free()


func test_rates_save_does_not_overwrite_settings_when_load_recovers() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    var recovery_store := RecoverySettingsStore.new()
    runtime.settings_store = recovery_store

    var result: Dictionary = runtime._save_rates_profile(RatesProfile.default_profile())

    assert_false(result.ok)
    assert_string_contains(result.error, "unavailable")
    assert_false(recovery_store.save_called)
    assert_eq(recovery_store.retained_document.language.locale, "en")
    assert_null(recovery_store.retained_document.rates)
    runtime.free()


func test_gamepad_save_does_not_overwrite_settings_when_load_recovers() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    var recovery_store := RecoverySettingsStore.new()
    runtime.settings_store = recovery_store

    var result: Dictionary = runtime._save_gamepad_profile(InputProfiles.GamepadProfile.new())

    assert_false(result.ok)
    assert_string_contains(result.error, "unavailable")
    assert_false(recovery_store.save_called)
    assert_null(recovery_store.retained_document.confirmed_gamepad)
    assert_eq(recovery_store.retained_document.language.locale, "en")
    runtime.free()


func test_gamepad_confirmation_replaces_only_a_recovered_legacy_profile() -> void:
    var runtime := FlightRuntime.new()
    var recovery_store := GamepadSchemaRecoverySettingsStore.new()
    runtime.settings_store = recovery_store

    var result: Dictionary = runtime._save_gamepad_profile(InputProfiles.GamepadProfile.new())

    assert_true(result.ok, result.error)
    assert_true(recovery_store.save_called)
    assert_not_null(runtime.persisted_gamepad_profile)
    runtime.free()


func test_controller_monitor_renders_active_session_channels_and_unavailable_without_one() -> void:
    var runtime := _controller_monitor_runtime()
    autofree(runtime)
    runtime.native = FakeNative.new()
    await get_tree().process_frame

    runtime.show_controller_settings()

    var monitor: Label = runtime.controller_settings_monitor_label
    assert_string_contains(monitor.text, "CHANNEL MONITOR (30 Hz)")
    assert_string_contains(monitor.text, "roll:     [---------|-------] raw +0.250 | normalized +0.167")
    assert_string_contains(monitor.text, "pitch:    [--|--------------] raw -0.750 | normalized -0.694")
    assert_string_contains(monitor.text, "yaw:      [-----------|-----] raw +0.500 | normalized +0.420")
    assert_string_contains(monitor.text, "throttle: [-----------|-----] raw -0.500 | normalized +0.420 | HIGH")
    assert_string_contains(monitor.text, "DEADZONE: 0.080 (fixed)")
    assert_string_contains(monitor.text, "ARM: RELEASED | flight control: DISARMED")
    assert_string_contains(monitor.text, "MODE: RELEASED | flight mode: ANGLE")

    var low_throttle := InputEventJoypadMotion.new()
    low_throttle.device = 0
    low_throttle.axis = JOY_AXIS_LEFT_Y
    low_throttle.axis_value = 1.0
    Input.parse_input_event(low_throttle)
    await get_tree().process_frame
    runtime._refresh_controller_settings()
    assert_string_contains(monitor.text, "throttle: [|----------------] raw +1.000 | normalized -1.000 | LOW")

    var yaw_deadzone := InputEventJoypadMotion.new()
    yaw_deadzone.device = 0
    yaw_deadzone.axis = JOY_AXIS_LEFT_X
    yaw_deadzone.axis_value = 0.08
    Input.parse_input_event(yaw_deadzone)
    var roll_deadzone := InputEventJoypadMotion.new()
    roll_deadzone.device = 0
    roll_deadzone.axis = JOY_AXIS_RIGHT_X
    roll_deadzone.axis_value = -0.08
    Input.parse_input_event(roll_deadzone)
    await get_tree().process_frame
    runtime._refresh_controller_settings()
    assert_string_contains(monitor.text, "roll:     [--------|--------] raw -0.080 | normalized +0.000")
    assert_string_contains(monitor.text, "yaw:      [--------|--------] raw +0.080 | normalized +0.000")

    var throttle_boundary := InputEventJoypadMotion.new()
    throttle_boundary.device = 0
    throttle_boundary.axis = JOY_AXIS_LEFT_Y
    throttle_boundary.axis_value = 0.08
    Input.parse_input_event(throttle_boundary)
    await get_tree().process_frame
    runtime._refresh_controller_settings()
    assert_string_contains(monitor.text, "throttle: [--------|--------] raw +0.080 | normalized +0.000 | HIGH")
    throttle_boundary.axis_value = 0.92
    Input.parse_input_event(throttle_boundary)
    await get_tree().process_frame
    runtime._refresh_controller_settings()
    assert_string_contains(monitor.text, "throttle: [-|---------------] raw +0.920 | normalized -0.898 | LOW")

    runtime.session_gamepad_profile = null
    runtime.session_gamepad_device_id = -1
    runtime._refresh_controller_settings()
    assert_eq(runtime.controller_settings_mapping_label.text, "FIXED XBOX MAPPING: UNAVAILABLE")
    assert_eq(monitor.text, "\n".join([
        "CHANNEL MONITOR (30 Hz)",
        "roll:     UNAVAILABLE",
        "pitch:    UNAVAILABLE",
        "yaw:      UNAVAILABLE",
        "throttle: UNAVAILABLE",
        "DEADZONE: 0.080 (fixed)",
        "ARM: UNAVAILABLE",
        "MODE: UNAVAILABLE",
    ]))


func _set_flight_keys(keys: Array, pressed: bool) -> void:
    for key in keys:
        var event := InputEventKey.new()
        event.keycode = key
        event.physical_keycode = key
        event.pressed = pressed
        Input.parse_input_event(event)
    await get_tree().process_frame


func test_keyboard_fallback_steers_only_active_local_flights() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime.screen = "flight"
    await _set_flight_keys([KEY_W, KEY_D, KEY_E], true)
    assert_eq(runtime._keyboard_flight_controls(), Vector3.ZERO)
    runtime.keyboard_fallback_explicitly_selected = true
    for mode in ["ANGLE", "ASSISTED_HOLD"]:
        runtime.flight_mode = mode
        var controls := runtime._keyboard_flight_controls()
        assert_gt(controls.x, 0.0)
        assert_lt(controls.y, 0.0)
        assert_gt(controls.z, 0.0)
        assert_lt(Vector2(controls.x, controls.y).length(), FlightRuntime.ANGLE_MAX_TILT_DEGREES)
        assert_eq(runtime._flight_throttle(), FlightRuntime.KEYBOARD_FLIGHT_THROTTLE)
        assert_eq(runtime._profile_axis("roll"), 0.0)
    for field in ["paused", "_airsim_api_control", "controller_safety_latched"]:
        runtime.set(field, true)
        assert_eq(runtime._keyboard_flight_controls(), Vector3.ZERO, field)
        runtime.set(field, false)
    runtime.flight_mode = "ACRO"
    assert_eq(runtime._keyboard_flight_controls(), Vector3.ZERO)
    runtime.flight_mode = "ANGLE"
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.xbox_default(7, FakeDeviceState.new())
    runtime.session_gamepad_device_id = 7
    assert_eq(runtime._keyboard_flight_controls(), Vector3.ZERO)
    runtime.session_gamepad_device_id = -1
    await _set_flight_keys([KEY_S, KEY_A, KEY_Q], true)
    assert_eq(runtime._keyboard_flight_controls(), Vector3.ZERO)
    await _set_flight_keys([KEY_W, KEY_D, KEY_E, KEY_S, KEY_A, KEY_Q], false)
    assert_eq(runtime._keyboard_flight_controls(), Vector3.ZERO)


func test_startup_restores_persisted_profile_for_connected_channel_monitor() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime.native = FakeNative.new()
    runtime.gamepad_device_state = FakeDeviceState.new()
    var profile := InputProfiles.GamepadProfile.xbox_default(7, runtime.gamepad_device_state)
    runtime.settings_store = PersistedGamepadSettingsStore.new(profile.to_persisted_dict())
    runtime.main_menu_layer = CanvasLayer.new()
    runtime.add_child(runtime.main_menu_layer)
    runtime._build_controller_settings_panel()
    runtime.controller_settings_panel.show()
    runtime._load_player_settings()
    runtime._restore_startup_gamepad_session()

    assert_eq(runtime.screen, "main_menu")
    assert_eq(runtime.session_gamepad_device_id, 7)
    assert_not_null(runtime.session_gamepad_profile)

    var roll := InputEventJoypadMotion.new()
    roll.device = 7
    roll.axis = JOY_AXIS_RIGHT_X
    roll.axis_value = 0.5
    Input.parse_input_event(roll)
    await get_tree().process_frame
    runtime.show_controller_settings()

    assert_string_contains(runtime.controller_settings_monitor_label.text, "roll:     [-----------|-----] raw +0.500 | normalized +0.420")
    assert_false(runtime.takeoff_requested)
    assert_false(runtime.controller_safety_latched)


func test_startup_restore_requires_unlatched_supported_device() -> void:
    var profile := InputProfiles.GamepadProfile.xbox_default(7, FakeDeviceState.new())

    var latched := FlightRuntime.new()
    autofree(latched)
    latched.gamepad_device_state = FakeDeviceState.new()
    latched.persisted_gamepad_profile = InputProfiles.GamepadProfile.from_persisted_dict(profile.to_persisted_dict())
    latched.controller_safety_latched = true
    latched.paused = true
    latched.screen = "controller_disconnected"
    latched._restore_startup_gamepad_session()

    assert_null(latched.session_gamepad_profile)
    assert_eq(latched.session_gamepad_device_id, -1)
    assert_true(latched.controller_safety_latched)
    assert_true(latched.paused)
    assert_eq(latched.screen, "controller_disconnected")

    var unsupported := FlightRuntime.new()
    autofree(unsupported)
    unsupported.gamepad_device_state = FakeDeviceState.new(false)
    unsupported.persisted_gamepad_profile = InputProfiles.GamepadProfile.from_persisted_dict(profile.to_persisted_dict())
    unsupported._restore_startup_gamepad_session()

    assert_null(unsupported.session_gamepad_profile)
    assert_eq(unsupported.session_gamepad_device_id, -1)


func test_high_throttle_arm_button_stays_pressed_without_arming_native_control() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    var fake_native := FakeNative.new()
    runtime.native = fake_native
    runtime.screen = "preflight"
    runtime.session_gamepad_device_id = 0
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.new()

    var throttle := InputEventJoypadMotion.new()
    throttle.device = 0
    throttle.axis = JOY_AXIS_LEFT_Y
    throttle.axis_value = -1.0
    Input.parse_input_event(throttle)
    await get_tree().process_frame
    var arm := InputEventJoypadButton.new()
    arm.device = 0
    arm.button_index = JOY_BUTTON_A
    arm.pressed = true

    assert_true(runtime._handle_gamepad_button(arm))
    assert_true(runtime.session_gamepad_profile.arm_pressed)
    assert_false(fake_native.armed)
    assert_false(runtime._flight_control_armed())


func test_pure_angle_collective_uses_the_left_mode_two_vertical_axis() -> void:
    var runtime := FlightRuntime.new()
    autofree(runtime)
    runtime.session_gamepad_device_id = 0
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.new()

    var down := InputEventJoypadMotion.new()
    down.device = 0
    down.axis = JOY_AXIS_LEFT_Y
    down.axis_value = 1.0
    Input.parse_input_event(down)
    await get_tree().process_frame
    assert_almost_eq(runtime._flight_throttle(), 0.0, 0.000001)

    var up := InputEventJoypadMotion.new()
    up.device = 0
    up.axis = JOY_AXIS_LEFT_Y
    up.axis_value = -1.0
    Input.parse_input_event(up)
    await get_tree().process_frame
    assert_almost_eq(runtime._flight_throttle(), 1.0, 0.000001)


func test_controller_disconnect_latches_disarm_freeze_and_blocks_keyboard_resume() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    var fake_native := FakeNative.new()
    runtime.native = fake_native
    runtime.screen = "flight"
    runtime.takeoff_requested = true
    runtime.session_gamepad_device_id = 7
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.new()

    runtime.handle_controller_connection_changed(7, false)

    assert_true(runtime.controller_safety_latched)
    assert_false(runtime.takeoff_requested)
    assert_true(runtime.paused)
    assert_eq(runtime.screen, "controller_disconnected")
    assert_null(runtime.session_gamepad_profile)
    assert_eq(runtime.session_gamepad_device_id, -1)
    assert_true(fake_native.disarmed)

    runtime.arm_and_takeoff()
    assert_true(runtime.controller_safety_latched)
    assert_false(runtime.takeoff_requested)
    runtime.respawn()
    assert_true(runtime.controller_safety_latched)
    assert_false(runtime.takeoff_requested)
    assert_false(runtime._airsim_arm_disarm(true, "").ok)
    assert_false(runtime._airsim_command("takeoff", [], "").ok)
    runtime.free()


func test_controller_reconnect_restores_profile_but_not_authority() -> void:
    var runtime_script := load("res://common/flight/flight_runtime.gd")
    var runtime = runtime_script.new()
    runtime.native = FakeNative.new()
    runtime.gamepad_device_state = FakeDeviceState.new()
    runtime.persisted_gamepad_profile = InputProfiles.GamepadProfile.new()
    runtime.screen = "flight"
    runtime.takeoff_requested = true
    runtime.session_gamepad_device_id = 7
    runtime.session_gamepad_profile = InputProfiles.GamepadProfile.new()

    runtime.handle_controller_connection_changed(7, false)
    runtime.handle_controller_connection_changed(7, true)

    assert_true(runtime.controller_safety_latched)
    assert_true(runtime.controller_reconnected)
    assert_true(runtime.paused)
    assert_false(runtime.takeoff_requested)
    assert_eq(runtime.screen, "preflight")
    assert_not_null(runtime.session_gamepad_profile)
    assert_eq(runtime.session_gamepad_device_id, 7)
    runtime.arm_and_takeoff()
    assert_true(runtime.controller_safety_latched)
    runtime.free()
