shader_type spatial;

uniform sampler2D patina : source_color, filter_linear_mipmap, repeat_enable;
varying float elevation;

void vertex() {
    elevation = VERTEX.y + 5.5;
}

void fragment() {
    float band = mod(elevation, 2.0);
    float edge = max(0.001, fwidth(elevation));
    float red = smoothstep(0.5 - edge, 0.5 + edge, band) - smoothstep(1.5 - edge, 1.5 + edge, band);
    float seam = 1.0 - smoothstep(0.035, 0.035 + edge, abs(band - 1.0));
    float weather = texture(patina, UV * vec2(2.0, 3.0)).r;
    vec3 enamel = mix(vec3(0.68, 0.7, 0.69), vec3(0.86, 0.07, 0.015), red);
    ALBEDO = mix(enamel * (0.46 + weather), vec3(0.05), seam);
    METALLIC = 0.15 + 0.6 * seam;
    ROUGHNESS = 0.48 + 0.3 * weather;
}
