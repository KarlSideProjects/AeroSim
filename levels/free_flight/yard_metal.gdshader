shader_type spatial;

uniform vec3 paint : source_color;
uniform bool cargo = false;
uniform bool turn = false;
varying vec3 local;

void vertex() {
    local = VERTEX;
}

void fragment() {
    vec3 color = paint;
    if (cargo) {
        float u = local.x + local.z;
        float rib = sin(u * 25.0);
        float panel = 1.0 - smoothstep(1.07, 1.11, abs(local.y));
        float ridge = smoothstep(-0.6, 0.6, rib);
        color *= mix(0.46, 0.72 + 0.42 * ridge, panel);
        NORMAL_MAP = vec3(0.5 + 0.23 * cos(u * 25.0) * panel, 0.5, 1.0);
        float lock = 1.0 - smoothstep(0.024, 0.042, abs(abs(local.x) - 0.74));
        color = mix(color, vec3(0.48), lock * step(2.99, abs(local.z)));
    } else {
        float band = local.y + local.x;
        if (turn) {
            band = local.x - abs(local.y) * 0.85;
        }
        float stripe = smoothstep(-0.16, 0.16, sin(band * 9.0));
        color = mix(vec3(0.012, 0.018, 0.026), paint, stripe);
        EMISSION = color * 0.36;
    }
    ALBEDO = color;
    METALLIC = 0.32;
    ROUGHNESS = 0.56;
}
