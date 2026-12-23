extends Control

var state: Dictionary = {"connected": false, "mode": "-", "yaw": 0.0, "throttle": 0.0, "roll": 0.0, "pitch": 0.0}

func _ready() -> void:
    custom_minimum_size = Vector2(282.0, 142.0)
    mouse_filter = Control.MOUSE_FILTER_IGNORE

func set_controller_state(value: Dictionary) -> void:
    state = value
    queue_redraw()

func _draw() -> void:
    var connected := bool(state.get("connected", false))
    var color := Color("53ddff") if connected else Color("bacbd9")
    var font := get_theme_font("font")
    draw_string(font, Vector2(12, 19), state.get("title", ""), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, Color.WHITE)
    draw_string(font, Vector2(0, 19), state.mode, HORIZONTAL_ALIGNMENT_RIGHT, size.x - 12, 13, color)
    _draw_stick(Vector2(size.x * 0.25, 56), state.yaw, state.throttle, state.get("left_label", ""), color, connected)
    _draw_stick(Vector2(size.x * 0.75, 56), state.roll, state.pitch, state.get("right_label", ""), color, connected)
    draw_string(font, Vector2(0, 116), state.get("actions", ""), HORIZONTAL_ALIGNMENT_CENTER, size.x, 12, color)
    draw_string(font, Vector2(0, 134), state.get("connection", ""), HORIZONTAL_ALIGNMENT_CENTER, size.x, 12, color)

func _draw_stick(center: Vector2, horizontal: float, vertical: float, label: String, color: Color, connected: bool) -> void:
    draw_circle(center, 26.0, Color(color, 0.13 if connected else 0.05))
    draw_arc(center, 26.0, 0.0, TAU, 20, Color(color, 0.85 if connected else 0.6), 1.0)
    draw_line(center - Vector2(24.0, 0.0), center + Vector2(24.0, 0.0), Color(color, 0.35), 1.0)
    draw_line(center - Vector2(0.0, 24.0), center + Vector2(0.0, 24.0), Color(color, 0.35), 1.0)
    var dot := center + Vector2(clampf(horizontal, -1.0, 1.0), -clampf(vertical, -1.0, 1.0)) * 22.0
    draw_circle(dot, 6.0, color)
    draw_string(get_theme_font("font"), center + Vector2(-70, 42), label, HORIZONTAL_ALIGNMENT_CENTER, 140, 12, Color.WHITE)
