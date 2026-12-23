shader_type spatial;
render_mode unshaded, fog_disabled;

uniform vec3 tint : source_color;

void vertex() {
    MODELVIEW_MATRIX = mat4(vec4(1.0, 0.0, 0.0, 0.0),
                            vec4(0.0, 1.0, 0.0, 0.0),
                            vec4(0.0, 0.0, 1.0, 0.0),
                            MODELVIEW_MATRIX[3]);
}

void fragment() {
    // Keep the aiming point clear and the rim legible against both sky and ground.
    vec2 p = abs(UV - 0.5) * 2.4;
    float radius = length(p);
    float pixel = max(fwidth(radius), 0.0001);
    float width = clamp(2.5 * pixel, 0.075, 0.22);
    float rim = abs(radius - 0.96) - width * 0.5;
    float tick = max(min(p.x, p.y) - 0.026, abs(radius - 1.065) - 0.088);
    float edge = min(rim, tick);
    float border = clamp(1.4 * pixel, 0.012, 0.075);
    ALBEDO = mix(tint * 1.6, vec3(0.01, 0.022, 0.038), smoothstep(-pixel, 0.0, edge));
    ALPHA = 1.0 - smoothstep(border - pixel, border, edge);
}
