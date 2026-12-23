shader_type spatial;
render_mode unshaded, cull_disabled;

uniform sampler2D cloud_noise : repeat_enable, filter_linear_mipmap;

void fragment() {
    vec2 p = UV * 2.0 - 1.0;
    float density = texture(cloud_noise, UV).r * 0.7 + texture(cloud_noise, UV * 3.1).r * 0.3;
    ALBEDO = mix(vec3(0.48, 0.57, 0.68), vec3(1.15), density);
    ALPHA = 0.26 * smoothstep(0.18, 0.78, density - dot(p, p) * 0.55);
}
