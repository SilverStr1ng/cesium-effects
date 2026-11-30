// CUDA adaptive-solar B contract. This shader uses the scaled WGS84 space
// of the cloud ray marcher, so positions, offsets and steps are already in km.
uniform bool u_useNeuralMS;
uniform bool u_neuralCoarse;
vec3 neuralDebugSum = vec3(0);
float neuralDebugWeight = 0.;
vec2 neuralBlendDebug = vec2(0);

// The renderer builds the resolved density expression once at the query
// site below. A uniform job count keeps ANGLE from duplicating it per segment.
uniform int u_neuralJobs;

void neuralFeatures(vec3 p, vec3 up, vec3 sun, float rho, float footprint, float jitter,
    bool sunVisible, out vec3 localDensity, out vec4 solar, out vec4 vertical, out float edge) {
    vec2 outer = sphere(p, sun, Rg + u_base + u_thickness);
    vec2 inner = sphere(p, sun, Rg + u_base);
    edge = clamp(outer.y, 0., 32.);
    if (inner.x > 0.) edge = min(edge, inner.x);
    else if (inner.y > 0. && length(p) <= Rg + u_base) edge = 0.;
    vec4 knots = min(vec4(.05, .13, .28, .5), vec4(edge));
    float middleEnd = min(edge, 2.), farEnd = min(edge, 8.);
    float height = clamp(length(p) - Rg - u_base, 0., u_thickness);
    vec2 edges = vec2(u_thickness - height, height);
    vec3 east = normalize(cross(abs(up.z) < .999 ? vec3(0,0,1) : vec3(0,1,0), up));
    mat3 axes = mat3(east, cross(up, east), up);
    localDensity = vec3(rho);
    solar = vec4(0);
    vertical = vec4(0);
    for (int job = sunVisible ? 0 : 7; job < u_neuralJobs; ++job) {
        float begin = 0., end = 0., sum = 0., prefix = 0.;
        int steps = 1;
        vec3 direction = sun;
        bool trapezoid = job == 0;
        bool early = job == 4 || job == 5;
        bool local = job >= 11;
        float j = .35 + .3 * jitter;
        if (job < 4) {
            end = knots[job];
            if (trapezoid) sum = .5 * end * rho;
            else begin = knots[job-1];
        } else if (job <= 6) {
            if (job == 4) {
                begin = knots.w; end = middleEnd; steps = 5; prefix = solar.x;
            } else if (job == 5) {
                begin = middleEnd; end = farEnd; steps = 6; prefix = solar.x + solar.y;
            } else {
                begin = farEnd; end = edge; steps = 2;
            }
        } else if (!local) {
            int i = job - 7;
            float bound = edges[i/2];
            bool near = i % 2 == 0;
            direction = i < 2 ? up : -up;
            begin = near ? 0. : 1.;
            end = near ? min(1., bound) : bound;
            steps = near ? 2 : 1;
            j = jitter;
        } else {
            steps = 6; sum = 2. * rho;
        }
        if (!local && end <= begin + (trapezoid ? 0. : 1e-4)) continue;
        float dt = (end - begin) / float(steps);
        for (int i = 0; i < steps; ++i) {
            bool fill = early && prefix + sum >= 7.;
            vec3 q;
            float weight;
            if (local) {
                q = p + axes[i/2] * (.25 * float(job - 10)) * (i % 2 == 0 ? 1. : -1.);
                weight = 1.;
            } else {
                float start = begin + float(i) * dt;
                float t = start + j * dt;
                weight = dt;
                if (trapezoid) { t = end; weight *= .5; }
                if (fill) {
                    weight = end - start;
                    if (weight <= 1e-4) break;
                    t = .5 * (start + end);
                }
                q = p + direction * t;
            }
            vec3 unusedBody;
            float unusedRho;
            bool coarse = u_neuralCoarse && job >= 5;
            float queryFootprint = coarse && (job == 5 || job == 6) ? max(footprint, dt * .25) : footprint;
            sum += weight * resolvedCloudDensity(q, queryFootprint, coarse, unusedBody, unusedRho);
            if (fill) break;
        }
        if (job < 4) solar.x += sum;
        else if (job <= 6) solar[job-3] = sum;
        else if (!local) vertical[job-7] = sum;
        else localDensity[job-10] = sum * .125;
    }
    vertical.y += vertical.x;
    vertical.w += vertical.z;
    solar = min(solar, TAU_SUN_MAX);
    vertical = min(vertical, TAU_VERT_MAX);
    localDensity = min(localDensity, LOCAL0_MAX);
}

vec3 neuralCloudIllumination(vec3 p, vec3 view, float rho, float footprint, float jitter, CloudPhases phases, float debugView) {
    vec3 up = normalize(p), sun = normalize(u_sun);
    float mu = dot(sun, up);
    vec3 angles = vec3(clamp(dot(view, sun), -1., 1.), clamp(mu, .01, 1.), clamp(dot(view, up), -1., 1.));
    bool sunVisible = !planetOccludes(p, sun);
    vec3 local;
    vec4 tau, vertical;
    float edge;
    neuralFeatures(p, up, sun, rho, footprint, jitter, sunVisible, local, tau, vertical, edge);
    float phase = mix(waterPhase(angles.x, CLOUD_HG_G1), waterPhase(angles.x, CLOUD_HG_G2), CLOUD_HG_BLEND);
    vec3 solar = vec3(0);
    vec3 incident = vec3(0);
    if (sunVisible) {

        float direct = CLOUD_SINGLE_ALBEDO * phase * exp(-dot(tau, vec4(1)));
        vec3 atmosphere = u_atmosphere ? sunTransmission(u_transmittance, p, sun) : vec3(1);
        incident = vec3(1.6, 1.55, 1.47) * atmosphere;
        solar = incident * (direct + evalCloudSunMS(local, tau, vertical, angles));
    }
    vec3 sky, horizon;
    cloudEnvironment(p, sky, horizon);
    if (u_atmosphere && !u_hasSkyIrradiance) sky = mix(sky, horizon, .35);
    // Lambertian ground proxy until the scene provides an upward radiance field.
    vec3 ground = vec3(.18, .19, .17) * (sky + incident * (max(0., mu) / PI));
    vec2 env = evalCloudAmbient(local, vertical, angles.z);
    vec3 result = solar + sky * env.x + ground * env.y;
    // The water-cloud network represents one directional sun. Preserve the
    // existing analytical moon source on the same resolved observation sample.
    float moonEnergy = pow(clamp(u_moonFraction,0.,1.),1.6) * u_moonGain * (1.-smoothstep(-.1,.04,mu));
    if (moonEnergy > .0001)
        result += resolvedMoonIllumination(p, rho, footprint, phases, moonEnergy);
    if (debugView == 11.) {
        float phasePeak = mix(waterPhase(1., CLOUD_HG_G1), waterPhase(1., CLOUD_HG_G2), CLOUD_HG_BLEND);
        neuralDebugSum += rho * vec3(log2(1. + rho) / log2(1. + LOCAL0_MAX.x),
                                      .5 + .5 * angles.x, phase / phasePeak);
        neuralDebugWeight += rho;
    } else if (debugView == 12. && sunVisible) {
        neuralDebugSum += rho * vec3(step(8.0001, edge), edge / 32., min(tau.w / 8., 1.));
        neuralDebugWeight += rho;
    }
    return result;
}
