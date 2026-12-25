#include "Terrain.h"
#include <algorithm>
#include <cmath>
#include <new>

// A height field in local east/north coordinates. One world unit spans the
// longest axis of the route. All rendering uses an off-axis perspective lens.
namespace {
constexpr int N = AT_GRID_SIDE-1;
constexpr float radius = AT_GROUND_RADIUS;
constexpr float step = 2 * radius / N;
constexpr float lens = 1.15f;
constexpr float aspect = 16.f / 9;
constexpr float center = .445f;
struct RGB {
    float r, g, b;
    RGB operator*(float f) const { return {r*f,g*f,b*f}; }
    RGB operator+(RGB v) const { return {r+v.r,g+v.g,b+v.b}; }
};
struct Cell { float z; RGB color; };
float sat(float v) { return std::max(0.f,std::min(1.f,v)); }
float ease(float x) { x = sat(x); return x*x*(3-2*x); }
template<class T> T mix(T a, T b, float t) { return a*(1-t)+b*t; }
uint32_t pack(RGB c) {
    auto u = [](float v) { return uint32_t(std::min(255.f,std::max(0.f,v))); };
    return 0xff000000u | (u(c.r)<<16) | (u(c.g)<<8) | u(c.b);
}
float randomAt(int x, int y) {
    uint32_t h = uint32_t(x)*0x8da6b343u ^ uint32_t(y)*0xd8163841u;
    h ^= h>>16; h *= 0x7feb352du; h ^= h>>15;
    return float(h & 65535)/32768.f-1;
}
float noise(float x, float y) {
    int i=int(floorf(x)), j=int(floorf(y));
    float a=ease(x-i), b=ease(y-j);
    return mix(mix(randomAt(i,j),randomAt(i+1,j),a),mix(randomAt(i,j+1),randomAt(i+1,j+1),a),b);
}
float peaks(float x, float y) {
    float h = 0, amp = .092f;
    x *= 4; y *= 4;
    x += .43f*noise(x+4,y); y += .57f*noise(x,y+6);
    for (int i=0;i<7;i++) {
        float v = 1-std::abs(noise(x+11,y-3));
        h += amp*v*v;
        float xx=1.68f*x+1.24f*y;
        y=1.68f*y-1.24f*x; x=xx; amp *= .50f;
    }
    return h;
}
// Reduce the GPX to a smooth influence field. Heights between lines of
// measured points are illustrative only. Never claim these are survey data.
float simulated(float x, float y, const ATPoint *points, int count) {
    float weight=0, sum=0, nearest=10;
    for (int i=0;i<count;i++) {
        auto p=points[i];
        float dx=x-p.x, dy=y-p.y, d=dx*dx+dy*dy;
        nearest=std::min(nearest,d);
        float w=1/(.0009f+d);
        weight += w*w; sum += w*w*p.z;
    }
    float t=ease(sqrtf(nearest)/.185f);
    return mix(sum/weight,peaks(x,y),t) + .008f*t;
}
// HGT rows start in the north. Both endpoints belong to the tile.
float measured(const uint8_t *bytes, int side, double east, double north) {
    double u=std::min(1.,std::max(0.,east))*(side-1);
    double v=std::min(1.,std::max(0.,1-north))*(side-1);
    int i=std::min(int(u),side-2), j=std::min(int(v),side-2);
    auto h = [&](int a,int b) {
        int k=2*(b*side+a);
        return float(int16_t((uint16_t(bytes[k])<<8) | bytes[k+1]));
    };
    float a=h(i,j), b=h(i+1,j), c=h(i,j+1), d=h(i+1,j+1);
    if (std::min({a,b,c,d}) <= -32768) return NAN;
    return mix(mix(a,b,u-i),mix(c,d,u-i),v-j);
}
// Keep the native bilinear sample intact. Near a shared edge add only
// half the *difference at the same geographic point on that edge*. Each
// tile contributes its own signed term, so matching edges cancel exactly.
struct Axis {
    double position, edge;
    float native, correction;
    float weight() const { return native + correction; }
};

Axis axis(double t, double start, double span) {
    const bool left = t < .5;
    const double edge = left ? 0 : 1;
    const double distance = left ? t : 1-t;
    const bool neighbor = left ? start < 0 : start+span > 1;
    const double band = std::min(span/N,1./1200);
    if (!neighbor) return {t,edge,1,0};
    float amount = .5f * sat(float(1-std::abs(distance)/band));
    if (distance < 0) return {edge,edge,0,amount};
    return {t,edge,1,-amount};
}

constexpr RGB haze={194,213,218};
}

struct ATGround {
    Cell grid[N+1][N+1];
    float hazeStrength;
    const Cell &at(int i,int j) const {
        return grid[std::max(0,std::min(j,N))][std::max(0,std::min(i,N))];
    }
    Cell sample(float x,float y) const {
        float u=(x+radius)/step, v=(y+radius)/step;
        int i=std::max(0,std::min(N-1,int(u))), j=std::max(0,std::min(N-1,int(v)));
        const auto *a=&grid[j][i], *b=&grid[j+1][i];
        float s=u-i, t=v-j;
        return {mix(mix(a[0].z,a[1].z,s),mix(b[0].z,b[1].z,s),t),
                mix(mix(a[0].color,a[1].color,s),mix(b[0].color,b[1].color,s),t)};
    }
};

// Project one tile at a time onto a common, fixed-size grid. Shared borders
// contribute equally, even at four-way corners or across different resolutions.
int ATAddTile(ATHeightSample *grid, int gridCount, ATWindow window,
              const uint8_t *bytes, int byteCount, int side) {
    if (!grid || gridCount!=(N+1)*(N+1) || !bytes || (side!=1201 && side!=3601)
        || byteCount!=2*side*side || !(window.width>0 && window.height>0)) return 0;
    const double dx=window.width/N, dy=window.height/N;
    Axis columns[N+1];
    for (int i=0;i<=N;i++) columns[i]=axis(window.x+dx*i,window.x,window.width);
    for (int j=0;j<=N;j++) {
        const auto y=axis(window.y+dy*j,window.y,window.height);
        if (!y.weight()) continue;
        for (int i=0;i<=N;i++) {
            const auto x=columns[i];
            if (!x.weight()) continue;
            auto row = [&](double north) {
                float value = x.native ? measured(bytes,side,x.position,north) : 0;
                if (x.correction) value += x.correction*measured(bytes,side,x.edge,north);
                return value;
            };
            float h=y.native ? row(y.position) : 0;
            if (y.correction) h+=y.correction*row(y.edge);
            if (!std::isfinite(h)) return 0;
            auto &out=grid[j*(N+1)+i];
            out.sum+=h;
            out.weight+=x.weight()*y.weight();
        }
    }
    return 1;
}

ATGround *ATCreateGround(const ATPoint *points,int count,const ATHeightSample *grid,
                         int gridCount,float metersPerUnit) {
    if (grid ? (gridCount!=(N+1)*(N+1) || !(metersPerUnit>0)) : (!points || count<1)) return nullptr;
    auto *g=new(std::nothrow) ATGround;
    if (!g) return nullptr;
    g->hazeStrength=grid ? .62f : .83f;
    float low=1e6f, high=-1e6f;
    for (int j=0;j<=N;j++) for (int i=0;i<=N;i++) {
        float x=i*step-radius, y=j*step-radius;
        float h;
        if (grid) {
            const auto &s=grid[j*(N+1)+i];
            if (!(s.weight>0)) { delete g; return nullptr; }
            h=s.sum/s.weight;
        } else {
            h=simulated(x,y,points,count);
        }
        if (!std::isfinite(h)) { delete g; return nullptr; }
        g->grid[j][i]={h,{0,0,0}};
        low=std::min(low,h); high=std::max(high,h);
    }
    if (grid) {
        // One scale for the entire mosaic, including lighting and shadows.
        float scale=std::min(.165f/std::max(1.f,high-low),2.4f/metersPerUnit);
        for (auto &row:g->grid) for (auto &p:row) p.z=(p.z-low)*scale;
    }
    return g;
}

void ATCopyHeights(const ATGround *g, float *heights) {
    for (const auto &row:g->grid) for (const auto &p:row) *heights++=p.z;
}

// Only the software renderer needs baked colors. Metal lights the height
// field at the requested replay time on every frame.
void ATBakeStaticLight(ATGround *g) {
    for (int j=0;j<=N;j++) for (int i=0;i<=N;i++) {
        auto &p=g->grid[j][i];
        float dx=(g->at(i+1,j).z-g->at(i-1,j).z)/2/step;
        float dy=(g->at(i,j+1).z-g->at(i,j-1).z)/2/step;
        float nz=1/sqrtf(1+dx*dx+dy*dy);
        float light=sat((.82f*dx-.34f*dy+.46f)*nz);
        float shade=0;
        // A low sun from the northwest casts soft shadows across the valleys.
        for (int k=2;k<96;k+=1+k/4) {
            float rise=g->at(i-k,j+int(.415f*k)).z-p.z;
            shade=std::max(shade,ease((rise/(step*k)-.46f)*4));
        }
        float grit=randomAt(i,j);
        float h=p.z+.005f*grit;
        RGB base=mix(RGB{31,85,78},RGB{118,142,102},ease((h-.018f)*18));
        base=mix(base,RGB{134,131,121},std::max(ease((h-.068f)*30),ease((.91f-nz)*2)));
        base=mix(base,RGB{238,244,249},ease((h-.098f)*43)*ease((nz-.29f)*2));
        float sun=light*(1-.82f*shade);
        RGB c={base.r*(.28f+1.25f*sun)+7,base.g*(.43f+1.03f*sun)+10,base.b*(.61f+.76f*sun)+18};
        float edge=std::max(std::abs(i*step-radius),std::abs(j*step-radius));
        p.color=mix(c*(.9f+.10f*nz+.06f*grit),haze,ease((edge-1.08f)/.56f));
    }
}
void ATFreeGround(ATGround *g) { delete g; }
float ATHeight(const ATGround *g,float x,float y) { return g->sample(x,y).z; }
ATPoint ATProject(ATCamera c,ATPoint p) {
    float x=p.x-c.x, y=p.y-c.y;
    float d=c.distance-c.rightY*x+c.rightX*y;
    float horizon=center-lens*c.altitude/c.distance;
    float scale=lens/std::max(.02f,d);
    return {.5f+(x*c.rightX+y*c.rightY)*scale/aspect,horizon+(c.z+c.altitude-p.z)*scale,d};
}

// Sweep each vertical ray from the eye to the horizon. Keep the highest
// visible pixel so ridges occlude the slopes and valleys behind them.
void ATDrawGround(const ATGround *g, ATCamera c, uint32_t *dst, int w, int h, int stride) {
    float horizon=center-lens*c.altitude/c.distance;
    float eyeX=c.x+c.distance*c.rightY, eyeY=c.y-c.distance*c.rightX;
    for (int y=0;y<h;y++) {
        RGB sky=mix(haze,RGB{76,137,165},ease((horizon-float(y)/h+.09f)*3.1f));
        std::fill_n(dst+y*stride,w,pack(sky));
    }
    for (int x=0;x<w;x++) {
        float off=((float(x)+.5f)/w-.5f)*aspect/lens;
        float vx=c.rightX*off-c.rightY, vy=c.rightY*off+c.rightX;
        int top=h;
        RGB last=haze;
        float lastY=h;
        float start=std::max(.015f,(c.z+c.altitude-.20f)*lens/(1-horizon));
        for (float d=start;d<4.2f && top>0;d+=std::max(.00115f,d*.0021f)) {
            float a=eyeX+d*vx,b=eyeY+d*vy;
            if (std::abs(a)>=radius || std::abs(b)>=radius) break;
            auto p=g->sample(a,b);
            float y=h*(horizon+(c.z+c.altitude-p.z)*lens/d);
            float fog=ease((d-.18f)/2.8f)*g->hazeStrength;
            RGB color=mix(p.color,haze,fog);
            int next=std::max(0,int(y));
            if (next<top) {
                float inv=1/std::max(.001f,lastY-y);
                for (int j=next;j<top;j++)
                    dst[j*stride+x]=pack(mix(color,last,sat((j+.5f-y)*inv)));
                top=next;
            }
            lastY=y; last=color;
        }
    }
}
