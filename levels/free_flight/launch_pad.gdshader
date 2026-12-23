shader_type spatial;

uniform sampler2D concrete : source_color, filter_linear_mipmap_anisotropic;

varying vec2 pad_uv;
varying float top;

void vertex() {
    pad_uv = VERTEX.xz / 4.0;
    top = max(NORMAL.y, 0.0);
}

void fragment() {
    vec2 p = abs(pad_uv);
    float px = max(fwidth(length(p)), 0.0001);
    float circle = abs(length(p) - 0.36) - 0.018;
    float crossbar = max(p.x - 0.12, p.y - 0.03);
    float posts = max(abs(p.x - 0.12) - 0.03, p.y - 0.19);
    float marking = 1.0 - smoothstep(-px, px, min(min(crossbar, posts), circle));
    float border = smoothstep(0.445 - px, 0.445 + px, max(p.x, p.y));
    vec3 paint = mix(vec3(0.095, 0.13, 0.16), vec3(0.92), marking);
    ALBEDO = mix(paint, vec3(1.0, 0.52, 0.03), border) * (0.35 + texture(concrete, pad_uv + 0.5).rgb);
    ALBEDO = mix(vec3(0.065, 0.09, 0.11), ALBEDO, top);
    ROUGHNESS = 0.78;
}
