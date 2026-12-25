#include <metal_stdlib>
using namespace metal;

struct Frame {
    float4 eye;      // focus xy, eye height, distance
    float4 axes;     // camera right, projected horizon, lens
    float4 sun;      // unit direction, phase of the artistic daylight cycle
    float4 options;  // shadows, haze, world radius, aspect
    float4 film;     // cos pitch, sin pitch, studio enabled, progress
    float4 weather;  // clouds, snow, elapsed time, reserved
};

constexpr sampler linearGrid(coord::pixel, address::clamp_to_edge, filter::linear);

// Trace toward the sun through the height field in world coordinates. Close
// blockers get one sample per grid cell. Distant blockers have softer edges.
// A stationary sun can reuse the mask even when the camera moves.
kernel void castShadows(texture2d<float, access::sample> heights [[texture(0)]],
                        texture2d<float, access::write> mask [[texture(1)]],
                        constant Frame& f [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    if (id.x >= heights.get_width() || id.y >= heights.get_height()) return;
    float cell = 2.0 * f.options.z / float(heights.get_width()-1);
    float2 start = float2(id) + 0.5;
    float base = heights.read(id).x;
    float2 direction = normalize(f.sun.xy);
    float slope = f.sun.z / max(0.01, length(f.sun.xy));
    float visibility = 1.0;
    for (float k = 1.5; k < 395.0 && visibility > 0.005 && slope > 0.0; k += max(1.0, k * 0.076)) {
        float2 at = start + direction * k;
        if (any(at < 0.5) || any(at > float(heights.get_width()) - 0.5)) break;
        float rise = k * cell * slope;
        if (base + rise > 0.18) break;
        float blocker = heights.sample(linearGrid, at).x - base;
        float penumbra = cell * (0.32 + k * 0.026);
        visibility = min(visibility, smoothstep(-penumbra, penumbra, rise - blocker + cell * 0.27));
    }
    mask.write(float4(visibility), id);
}

// Tileable noise in a physical volume. The weather evolves from replay time
// alone, so revisiting a keyframe reproduces both wind and particle positions.
float seed(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return float(x & 0x00ffffff) / 16777216.0;
}

float lattice(uint3 p, uint n) {
    p %= n;
    return seed(p.x + p.y*167u + p.z*39293u);
}

float field(float3 p, uint n) {
    p *= float(n);
    uint3 i = uint3(floor(p));
    float3 t = smoothstep(0.0,1.0,fract(p));
    uint3 x=uint3(1,0,0), y=uint3(0,1,0), z=uint3(0,0,1);
    float a=mix(mix(lattice(i,n),lattice(i+x,n),t.x),
                mix(lattice(i+y,n),lattice(i+x+y,n),t.x),t.y);
    float b=mix(mix(lattice(i+z,n),lattice(i+x+z,n),t.x),
                mix(lattice(i+y+z,n),lattice(i+x+y+z,n),t.x),t.y);
    return mix(a,b,t.z);
}

kernel void cloudVolume(texture3d<float, access::write> volume [[texture(0)]],
                        uint3 id [[thread_position_in_grid]]) {
    float3 p = (float3(id)+0.5) / float3(volume.get_width(),volume.get_height(),volume.get_depth());
    float v = 0.39*field(p,4) + 0.29*field(p,8) + 0.17*field(p,16)
            + 0.10*field(p,32) + 0.05*field(p,64);
    volume.write(float4(v),id);
}

constexpr sampler vapor(coord::normalized, address::repeat, filter::linear);

float3 rayFor(float2 uv, constant Frame& f) {
    float2 xy = (uv-float2(0.5)) * float2(f.options.w,-1.0) / f.axes.w;
    float2 forward = float2(-f.axes.y, f.axes.x);
    return normalize(float3(forward*(f.film.x+f.film.y*xy.y)+f.axes.xy*xy.x,
                            xy.y*f.film.x-f.film.y));
}

float3 skyLight(float3 ray, constant Frame& f) {
    float day = smoothstep(-0.15,0.11,f.sun.z);
    float gold = 1.0-smoothstep(0.05,0.54,f.sun.z);
    float h = 1.0-exp(-max(ray.z,0.0)*3.1);
    float glow = saturate(dot(ray,f.sun.xyz));
    float3 horizon = mix(float3(0.76,0.88,0.99),float3(1.0,0.71,0.47),gold);
    float3 zenith = mix(float3(0.055,0.265,0.54),float3(0.106,0.18,0.38),gold);
    float3 sky = mix(horizon,zenith,h);
    sky += float3(0.13,0.035,0.04) * gold * sin(h*3.14);
    float3 night = mix(float3(0.20,0.28,0.48),float3(0.009,0.016,0.051),h);
    float3 stars = ray*244.0;
    int3 starCell = int3(floor(stars));
    float brightness = seed(as_type<uint>(starCell.x*587 + starCell.y*9353 + starCell.z*7));
    night += smoothstep(0.943,1.0,brightness) * (1.0-smoothstep(0.03,0.26,length(fract(stars)-0.5))) * 0.6*h;
    float sparkle = 0.23*pow(glow,12.0) + 0.35*pow(glow,235.0) + 0.5*smoothstep(0.99966,0.99988,glow);
    return mix(night,sky,day) + day*float3(1.0,0.89,0.68)*sparkle;
}

float3 cloudUV(float3 xyz, constant Frame& f) {
    return xyz * float3(0.92,0.92,3.8) + f.weather.z*float3(-0.0024,0.0011,0.0007);
}

// Integrate only the portion of the cloud layer in front of this fragment.
// The same ray continues behind a silhouette when the background is visible.
float3 atmosphere(float3 base, float3 ray, float endDistance, constant Frame& f,
                  texture3d<float, access::sample> volume) {
    if (f.weather.x <= 0.0) return base;
    float dz = abs(ray.z) < 0.0001 ? 0.0001 : ray.z;
    float a = (0.057-f.eye.z)/dz, b=(0.133-f.eye.z)/dz;
    float entry = max(min(a,b),0.0), exitPoint = min(max(a,b),min(2.2,endDistance));
    if (entry >= exitPoint) return base;
    float stride = (exitPoint-entry)/18.0;
    float amount=0.0;
    float3 radiance=float3(0);
    float day=smoothstep(-0.14,0.19,f.sun.z);
    float gold=1.0-smoothstep(0.08,0.54,f.sun.z);
    float3 ambient=mix(float3(0.11,0.18,0.33),float3(0.54,0.65,0.76),day);
    float3 direct=mix(float3(0.4,0.38,0.32),float3(0.62,0.30,0.13),gold)*day;
    float3 sunOffset=f.sun.xyz*float3(0.022,0.022,0.076);
    float threshold=0.71-0.29*f.weather.x;
    for (uint i=0; i<18 && amount<0.977; i++) {
        float3 p=f.eye.xyz + ray*(entry+(float(i)+0.5)*stride);
        float layer=1.0-smoothstep(0.0,0.038,abs(p.z-0.095));
        float3 uv=cloudUV(p,f);
        float density=volume.sample(vapor,uv).r;
        float rho=smoothstep(threshold,threshold+0.125,density-0.135*(1.0-layer))*layer;
        if (rho<=0.001) continue;
        float sunlight=saturate(0.55+(density-volume.sample(vapor,uv+sunOffset).r)*4.5 + (p.z-0.088)*7.0);
        float alpha=(1.0-amount)*(1.0-exp(-stride*19.0*rho*f.weather.x));
        radiance+=alpha*(ambient+direct*sunlight);
        amount+=alpha;
    }
    return base*(1.0-amount)+radiance;
}

struct Flake {
    float4 clip [[position]];
    float2 uv;
    float strength;
};

// A volume moving with the camera emits drifting, depth-tested flakes.
// Near particles are softer. A fade at each boundary hides recycling.
vertex Flake flakeVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                         constant Frame& f [[buffer(0)]]) {
    const float2 corners[] = {float2(-1,-1),float2(1,-1),float2(1,1),
                              float2(-1,-1),float2(1,1),float2(-1,1)};
    uint k = instance*7+123u;
    float speed = mix(0.007,0.024,seed(k+3));
    float time = f.weather.z;
    float phase = seed(k+4)*6.283;
    float3 drift = float3(0.004*time+0.004*sin(phase+time*1.35),
                         0.0016*time+0.002*cos(phase+time),-speed*time);
    float3 q = fract(float3(seed(k),seed(k+1),seed(k+2))+(drift-f.eye.xyz*0.095)/0.42)-0.5;
    float3 v = q*0.42;
    float along = dot(v.xy,float2(-f.axes.y,f.axes.x));
    float d = f.film.x*along-f.film.y*v.z;
    float2 xy = float2(dot(v.xy,f.axes.xy),f.film.y*along+f.film.x*v.z);
    float2 corner=corners[id];
    float blur = 1.0-smoothstep(0.02,0.10,d);
    float radius = 0.000235*(0.6+seed(k+5))*(1.0+blur);
    float2 offset = float2(corner.x+0.17*corner.y,corner.y*(1.0+speed*23.0))*radius;
    float2 clip = (xy+offset)*float2(2.0*f.axes.w/f.options.w,2.0*f.axes.w);
    float fade=smoothstep(0.019,0.066,d)*(1.0-smoothstep(0.39,0.50,max(max(abs(q.x),abs(q.y)),abs(q.z))));
    return {float4(clip,d-0.015,d),corner,fade*(0.42+0.49*seed(k+6))};
}

fragment float4 flakeColor(Flake v [[stage_in]],constant Frame& f [[buffer(0)]]) {
    float3 tint=mix(float3(0.65,0.79,1.0),float3(0.97,0.99,1.0),smoothstep(-0.11,0.08,f.sun.z));
    return float4(tint,v.strength*(1.0-smoothstep(0.1,1.0,length(v.uv))));
}

struct Sky {
    float4 clip [[position]];
    float2 screen;
};

vertex Sky skyVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    return { float4(2.0*p-1.0, 0.99999, 1.0), float2(p.x, 1.0-p.y) };
}

float3 air(constant Frame& f, float2 screen) {
    float day = smoothstep(-0.15, 0.14, f.sun.z);
    float warmth = 1.0 - smoothstep(0.03, 0.53, f.sun.z);
    float up = smoothstep(-0.04, 0.28, f.axes.z - screen.y);
    // Keep an atmospheric gradient even when looking down over the map edge.
    up = max(up, 0.55*(1.0-smoothstep(-0.02,0.27,screen.y)));
    float3 horizon = mix(float3(0.74,0.86,0.92), float3(1.0,0.72,0.49), warmth);
    float3 high = mix(float3(0.20,0.46,0.66), float3(0.38,0.35,0.56), warmth);
    float3 night = mix(float3(0.14,0.21,0.37), float3(0.017,0.039,0.12), up);
    float2 forward = float2(-f.axes.y, f.axes.x);
    float2 view = normalize(forward + (screen.x-0.5)*f.axes.xy*f.options.w/f.axes.w);
    float sunward = pow(saturate(dot(view, f.sun.xy)), 5.0);
    float3 glow = float3(0.16,0.12,0.08) * sunward * warmth * (1.0-up);
    return mix(night, mix(horizon, high, up)+glow, day);
}

fragment float4 skyColor(Sky v [[stage_in]], constant Frame& f [[buffer(0)]],
                         texture3d<float,access::sample> clouds [[texture(2)]]) {
    if (f.film.z > 0.5) {
        float3 ray=rayFor(v.screen,f);
        return float4(atmosphere(skyLight(ray,f), ray, 3.0, f, clouds),1.0);
    }
    return float4(air(f,v.screen), 1.0);
}

struct Vertex {
    float4 clip [[position]];
    float3 world;
    float distance;
};

vertex Vertex mountainVertex(uint id [[vertex_id]], constant Frame& f [[buffer(0)]],
                             texture2d<float, access::read> heights [[texture(0)]]) {
    uint n = heights.get_width();
    uint2 index = uint2(id % n, id / n);
    float2 p = (float2(index) * (2.0/float(n-1)) - 1.0) * f.options.z;
    float z = heights.read(index).x;
    float2 delta = p - f.eye.xy;
    float d = f.eye.w + dot(delta,float2(-f.axes.y,f.axes.x));
    float x = dot(delta,f.axes.xy)*2.0*f.axes.w/f.options.w;
    float y = (1.0-2.0*f.axes.z)*d - 2.0*(f.eye.z-z)*f.axes.w;
    if (f.film.z > 0.5) {
        float above=z-f.eye.z;
        y=2.0*f.axes.w*(d*f.film.y+above*f.film.x);
        d=d*f.film.x-above*f.film.y;
    }
    // Same off-axis lens as ATProject. The hardware clips against the near
    // plane and resolves which side of a ridge is visible at each pixel.
    return {float4(x,y,d-0.015,d), float3(p,z), d};
}

float hash(float2 p) {
    float3 q = fract(p.xyx * float3(0.1031, 0.11369, 0.13787));
    q += dot(q,q.yzx+19.19);
    return fract((q.x+q.y)*q.z);
}

float noise(float2 p) {
    float2 i = floor(p);
    float2 t = smoothstep(0.0,1.0,fract(p));
    return mix(mix(hash(i),hash(i+float2(1,0)),t.x),
               mix(hash(i+float2(0,1)),hash(i+1.0),t.x),t.y);
}

fragment float4 mountainColor(Vertex v [[stage_in]], constant Frame& f [[buffer(0)]],
                              texture2d<float, access::sample> heights [[texture(0)]],
                              texture2d<float, access::sample> visibility [[texture(1)]],
                              texture3d<float,access::sample> clouds [[texture(2)]]) {
    float radius = f.options.z;
    float cell = 2.0*radius / float(heights.get_width()-1);
    float2 p = (v.world.xy+radius)/cell + 0.5;
    float west = heights.sample(linearGrid,p-float2(1,0)).x;
    float east = heights.sample(linearGrid,p+float2(1,0)).x;
    float south = heights.sample(linearGrid,p-float2(0,1)).x;
    float north = heights.sample(linearGrid,p+float2(0,1)).x;
    float3 n = normalize(float3(west-east,south-north,2.0*cell));
    float valley = saturate(((west+east+north+south)*0.25-v.world.z)/cell);
    float grit = (noise(p*0.57)-0.5)*0.55 + (noise(p*1.82)-0.5)*0.32 + (noise(p*0.14)-0.5)*0.45;
    float h = v.world.z + 0.010*grit;
    float rock = max(smoothstep(0.052,0.086,h), 1.0-smoothstep(0.51,0.87,n.z));
    float snow = smoothstep(0.088,0.121,h+0.009*n.y)*smoothstep(0.35,0.76,n.z);
    float3 forest = mix(float3(0.105,0.275,0.235),float3(0.52,0.59,0.35),smoothstep(0.012,0.068,h));
    float3 matter = mix(forest,float3(0.52,0.49,0.46),rock);
    matter = mix(matter,float3(0.94,0.97,1.0),snow)*(1.0+grit*(0.23-0.16*snow));

    float daylight = smoothstep(-0.14,0.25,f.sun.z);
    float golden = 1.0-smoothstep(0.02,0.60,f.sun.z);
    float direct = smoothstep(-0.022,0.055,f.sun.z)*saturate(dot(n,f.sun.xyz));
    float mask = f.options.x > 0.5 ? visibility.sample(linearGrid,p).x : 1.0;
    float3 light = mix(float3(0.93,0.88,0.76),float3(1.62,0.81,0.36),golden);
    float3 ambient = mix(float3(0.18,0.265,0.44),float3(0.36,0.46,0.59),daylight);
    float3 bounce = mix(float3(0.013,0.023,0.055),float3(0.025,0.055,0.080),daylight);
    float moon = (1.0-daylight)*saturate(dot(n,float3(-0.74,0.36,0.56)));
    float3 shade = (ambient*(0.63+0.37*n.z) + moon*float3(0.22,0.30,0.46))*(1.0-0.55*valley);
    float3 rgb = matter*(shade + light*mask*direct) + bounce;
    // Compress highlights without clipping detail on high snowfields.
    float3 excess = max(rgb-0.80,0.0);
    rgb = min(rgb,0.80)+excess/(1.0+5.0*excess);

    if (f.film.z > 0.5) {
        float3 delta=v.world-f.eye.xyz;
        float dist=length(delta);
        float3 ray=delta/dist;
        float3 sky=skyLight(ray,f);
        float valleyMist=exp(-19.0*max(v.world.z,0.0));
        float density=0.34+0.53*valleyMist+0.18*golden;
        float scatter=(1.0-exp(-density*dist*dist))*f.options.y;
        float3 airTint=mix(float3(0.18,0.28,0.48),float3(0.60,0.75,0.91),daylight);
        rgb=mix(rgb,mix(airTint,sky,0.42),scatter);
        float edge=smoothstep(radius*0.87,radius*0.999,max(abs(v.world.x),abs(v.world.y)));
        rgb=mix(rgb,sky,edge);
        return float4(atmosphere(rgb,ray,dist,f,clouds),1.0);
    }
    float2 screen = float2(0.5 + dot(v.world.xy-f.eye.xy,f.axes.xy)*f.axes.w/(v.distance*f.options.w),
                           f.axes.z+(f.eye.z-v.world.z)*f.axes.w/v.distance);
    float3 sky = air(f,screen);
    float valleyMist = exp(-24.0*max(0.0,v.world.z));
    float density = 0.11 + 0.138*golden + 0.32*valleyMist;
    float travel = max(0.0,v.distance-0.28);
    float fog = (1.0-exp(-density*travel*travel*0.68))*f.options.y;
    float3 scatter = mix(float3(0.15,0.25,0.45),float3(0.56,0.74,0.85),daylight);
    scatter = mix(scatter,sky,0.25+0.38*golden);
    float edge = smoothstep(radius*0.72,radius*0.998,max(abs(v.world.x),abs(v.world.y)));
    return float4(mix(mix(rgb,scatter,fog),sky,edge),1);
}
