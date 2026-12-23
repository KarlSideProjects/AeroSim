shader_type spatial;

uniform sampler2D floor_color : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D floor_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;

varying vec2 yard;

void vertex() {
    yard = VERTEX.xz;
}

void fragment() {
    vec2 pixel = max(fwidth(yard), vec2(0.0001));
    vec2 joint = abs(mod(yard, 4.0) - 2.0);
    vec2 seam = (1.0 - smoothstep(vec2(0.0), pixel + 0.025, joint)) * min(vec2(1.0), 0.04 / pixel);
    vec2 tile = yard / 9.0;
    vec3 surface = texture(floor_color, tile).rgb;
    vec3 concrete = surface * vec3(0.115, 0.145, 0.185) * (1.0 - 0.55 * max(seam.x, seam.y));

    // The lane bends after the low gate and straightens at the third checkpoint.
    float x = abs(yard.x - 3.0 * smoothstep(3.0, 9.0, yard.y));
    float edge = max(fwidth(x), 0.001);
    float stripe = 1.0 - smoothstep(0.055, 0.055 + edge, abs(x - 1.5));
    float arrow = abs(mod(yard.y + x * 0.85, 4.0) - 2.0);
    float paint = 1.0 - smoothstep(0.18, 0.18 + pixel.y + edge, arrow);
    paint *= 1.0 - smoothstep(0.83, 0.83 + edge, x);
    float lane = 1.0 - smoothstep(20.0, 20.0 + pixel.y, abs(yard.y + 2.0));
    float wheel = abs(x - 0.84 + 0.06 * sin(yard.y * 0.57));
    float tread = 1.0 - smoothstep(0.115, 0.23 + edge, wheel);
    float wear = smoothstep(0.15, 0.45, surface.g);
    concrete *= 1.0 - tread * lane * (0.42 + 0.32 * wear);
    lane *= mix(0.39, 0.97, wear) * (1.0 - 0.7 * max(seam.x, seam.y));
    vec3 road = mix(concrete, vec3(0.58, 0.19, 0.004), stripe * lane);
    ALBEDO = mix(road, vec3(0.55, 0.6, 0.65), paint * lane);
    vec2 finish = yard - vec2(3.0, 18.0);
    vec2 fade = 1.0 - smoothstep(vec2(2.7, 0.675), vec2(2.7, 0.675) + pixel, abs(finish));
    float checker = mod(dot(floor((finish + vec2(2.7, 0.675)) / 0.45), vec2(1.0)), 2.0);
    float resolve = 1.0 - smoothstep(0.16, 0.45, max(pixel.x, pixel.y));
    ALBEDO = mix(ALBEDO, vec3(mix(0.012, 0.56, checker)), fade.x * fade.y * resolve * (0.82 + 0.15 * wear));

    float verge = smoothstep(39.5, 40.5, max(abs(yard.x), abs(yard.y)));
    ALBEDO = mix(ALBEDO, concrete * vec3(0.31, 0.58, 0.16), verge);
    NORMAL_MAP = texture(floor_normal, tile).rgb;
    NORMAL_MAP_DEPTH = mix(0.35, 0.05, verge);
    ROUGHNESS = mix(0.88, 0.54, max(stripe, paint) * lane) + 0.12 * verge;
    SPECULAR = 0.5 * (1.0 - verge);
}
