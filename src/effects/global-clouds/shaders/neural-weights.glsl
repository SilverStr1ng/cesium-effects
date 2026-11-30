// Extinction in km^-1. All optical depths are dimensionless.
// tauSun: 0–0.5, 0.5–2, 2–8, 8 km to the occupied domain's exit or 32 km, whichever comes first.
// tauVertical: up within 1 km, full up, down within 1 km, full down.
// angles: view dot sun, solar elevation sine, view elevation sine.
// local0 in km^-1: center, 250 m six-axis mean, 500 m six-axis mean.
// Each mean weights the center 2/8 and p +/- radius along each orthonormal axis 1/8.
// Positive radial axis is up. The two other axes are local tangents.
// HG(c,g) = (1-g*g) / (4*pi * pow(1+g*g-2*g*clamp(c,-1,1),1.5)).
// Sun direct = albedo * mix(HG(c,g1), HG(c,g2), blend) * exp(-sum(tauSun)).
// Sun-MS and ambient labels already include collision albedo.
const float CLOUD_HG_G1 = 0.8;
const float CLOUD_HG_G2 = -0.2;
const float CLOUD_HG_BLEND = 0.5;
const float CLOUD_SINGLE_ALBEDO = 0.999;
// Per-channel P99.9 of the raw training inputs.
const vec3 LOCAL0_MAX = vec3(2.494046402e+01, 2.192025185e+01, 2.053770447e+01);
const vec4 TAU_SUN_MAX = vec4(1.731019783e+01, 5.395200348e+01, 1.525775452e+02, 8.741886902e+01);
const vec4 TAU_VERT_MAX = vec4(3.636703110e+01, 9.418672180e+01, 3.708016586e+01, 1.194101181e+02);

// Folded weights are uploaded once as vec4s. Keeping the weights out of the
// shader source avoids constant expansion inside ANGLE's raymarch compiler.
uniform vec4 u_neuralWeights[398];
uniform int u_neuralAmbientGroups, u_neuralSunGroups;

vec4 neuralHidden(vec4 x) {
    return x / (1. + exp(-x));
}

vec4 neuralAffine(vec4 blocks[6], int inputs, int offset) {
    vec4 result = u_neuralWeights[offset];
    for (int i = 0; i < inputs; ++i) {
        int at = offset + 1 + 4 * i;
        result += mat4(u_neuralWeights[at], u_neuralWeights[at+1], u_neuralWeights[at+2], u_neuralWeights[at+3]) * blocks[i];
    }
    return result;
}

vec4 neuralHead(vec4 features[6], int inputs, int groups, int offset) {
    vec4 first[6] = vec4[6](vec4(0), vec4(0), vec4(0), vec4(0), vec4(0), vec4(0));
    vec4 second[6] = vec4[6](vec4(0), vec4(0), vec4(0), vec4(0), vec4(0), vec4(0));
    int inputStride = 1 + inputs * 4;
    for (int k = 0; k < groups; ++k)
        first[k] = neuralHidden(neuralAffine(features, inputs, offset + k * inputStride));
    offset += groups * inputStride;
    int hiddenStride = 1 + groups * 4;
    for (int k = 0; k < groups; ++k)
        second[k] = neuralHidden(neuralAffine(first, groups, offset + k * hiddenStride));
    vec4 x = neuralAffine(second, groups, offset + groups * hiddenStride);
    return max(x, 0.) + log(1. + exp(-abs(x)));
}

vec2 evalCloudAmbient(vec3 local0, vec4 tauVertical, float viewSin) {
    vec4 f[6] = vec4[6](vec4(local0, tauVertical.x), vec4(tauVertical.yzw, viewSin),
                        vec4(0), vec4(0), vec4(0), vec4(0));
    vec2 value = neuralHead(f, 2, u_neuralAmbientGroups, 0).xy;
    return value / max(1., value.x + value.y);
}

float evalCloudSunMS(vec3 local0, vec4 tauSun, vec4 tauVertical, vec3 angles) {
    vec4 f[6] = vec4[6](vec4(local0, tauSun.x), vec4(tauSun.yzw, tauVertical.x),
                        vec4(tauVertical.yzw, angles.x), vec4(angles.yz, 0., 0.), vec4(0), vec4(0));
    return neuralHead(f, 4, u_neuralSunGroups, 121).x;
}
