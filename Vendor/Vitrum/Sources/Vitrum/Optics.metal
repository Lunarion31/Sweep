#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Lengths are points. The backdrop is z=0 and the viewer is above the glass.
namespace vitrum {
struct Lens {
    float2 center, extent;
    float radius, thickness, bevel, gap;
    float4 tint;
    float glow, frost;
    float distanceAt(float2 p) const {
        float2 q = abs(p - center) - extent + radius;
        return length(max(q, 0.f)) + min(max(q.x,q.y),0.f) - radius;
    }
    float height(float d) const {
        float u = saturate(1.f + d/bevel);
        return gap + thickness * powr(max(0.f, 1.f-powr(u,3.2f)),1.f/3.2f);
    }
    float3 normal(float2 p, float d, float pixel) const {
        float u = saturate(1.f + d/bevel);
        if (u <= 0) return float3(0,0,1);
        float w = max(1.f-powr(u,3.2f),1e-4f);
        float slope = min(30.f, thickness/bevel * powr(u,2.2f) * powr(w,-2.2f/3.2f));
        float2 dx(pixel,0), dy(0,pixel);
        float2 g(distanceAt(p+dx)-distanceAt(p-dx),distanceAt(p+dy)-distanceAt(p-dy));
        return normalize(float3(g * (slope/max(length(g),1e-6f)),1.f));
    }
};

float3 linearRGB(float3 c) {
    return select(c/12.92f, powr((c+.055f)/1.055f,float3(2.4f)), c>=.04045f);
}
float3 displayRGB(float3 c) {
    return select(12.92f*c,1.055f*powr(max(c,0.f),float3(1.f/2.4f))-.055f,c>=.0031308f);
}
float fresnel(float c, float n, bool physical) {
    c = saturate(c);
    if (!physical) {
        float r = (n-1)/(n+1);
        return mix(r*r,1.f,powr(1-c,5.f));
    }
    if (n == 1.f) return 0;
    float ct = sqrt(max(0.f,1-(1-c*c)/(n*n)));
    float rs = (c-n*ct)/(c+n*ct), rp = (n*c-ct)/(n*c+ct);
    return .5f*(rs*rs+rp*rp);
}

// Resolve the transmitted ray before filtering, so neighboring rays can
// estimate the projected screen pixel footprint even at a silhouette.
struct Ray { float2 uv; float path, exitCos; bool sky; };
Ray trace(Lens g, float2 p, float3 N, float n, float pixel) {
    float3 pos(p,g.height(g.distanceAt(p)));
    float3 dir = refract(float3(0,0,-1),N,1.f/n);
    float path = 0;
    for(int bounce=0;bounce<5;bounce++) {
        if (dir.z<0) {
            float t = (pos.z-g.gap)/-dir.z;
            pos += dir*t; path += t;
            float3 outDir = refract(dir,float3(0,0,1),n);
            if (dot(outDir,outDir)>1e-6f)
                return {pos.xy+outDir.xy*g.gap/max(-outDir.z,.05f),path,-outDir.z,false};
            dir.z = -dir.z;
        } else {
            float end = min((g.gap+g.thickness-pos.z)/max(dir.z,.001f),4*(g.bevel+g.thickness));
            float lo=0,hi=end;
            for(int i=1;i<=24;i++){
                float t=end*i/24.f;
                float3 q=pos+dir*t;
                if(q.z>g.height(g.distanceAt(q.xy))) {hi=t;break;}
                lo=t;
            }
            for(int i=0;i<6;i++){
                float mid=(lo+hi)*.5f;
                float3 q=pos+dir*mid;
                if(q.z>g.height(g.distanceAt(q.xy))) hi=mid; else lo=mid;
            }
            pos+=dir*hi; path+=hi;
            float3 top=g.normal(pos.xy,g.distanceAt(pos.xy),pixel);
            float3 outDir=refract(dir,-top,n);
            if(dot(outDir,outDir)>1e-6f) return {pos.xy+220*outDir.xy,path,dot(outDir,top),true};
            dir=reflect(dir,top);
        }
    }
    return {pos.xy+220*dir.xy,0,-1,true};
}

constant float2 pattern[] = {{-3,-1},{1,-3},{3,1},{-1,3},{-1,-2},{2,-1},{1,2},{-2,1}};

// The WebGL sampler uses CLAMP_TO_EDGE. SwiftUI may allocate transparent
// padding around its layer, so clamp to the visible image before sampling.
struct Backdrop {
    SwiftUI::Layer layer;
    float2 size;
    float inset;
    half4 sample(float2 p) const {
        return layer.sample(clamp(p,float2(inset),max(size-inset,float2(inset))));
    }
};

// SwiftUI layers have no public mipmap chain. Sample the projected footprint
// directly, using a wider disk for frost and screen-space reflections.

float3 filtered(Backdrop src,float2 p,float radius,bool physical) {
    float3 sum=0;
    int count=radius>1.5f ? 16 : 5;
    for(int i=0;i<count;i++){
        float a=i*2.399963f;
        float2 offset=float2(cos(a),sin(a))*sqrt((i+.5f)/count)*radius;
        float3 rgb=float3(src.sample(p+offset).rgb);
        sum+=physical ? linearRGB(rgb) : rgb;
    }
    return sum/float(count);
}

// Each row is center.xy, half-size.xy, radius, thickness, bevel, gap,
// tint.rgba, glow and frost. See GlassScene.swift.

half4 shade(float2 p,Backdrop src,device const float *rows,int count,float pixel,
            float3 indices,float absorption,bool physical) {
    float d=1e6f;
    Lens g={};
    for(int i=0;i+13<count;i+=14){
        device const float *v=rows+i;
        Lens candidate={{v[0],v[1]},{v[2],v[3]},v[4],v[5],v[6],v[7],
                        {v[8],v[9],v[10],v[11]},v[12],v[13]};
        float sd=candidate.distanceAt(p);
        if(sd<d){g=candidate;d=sd;}
    }
    half4 original=src.sample(p);
    if(d>=.75f) return original;
    float3 N=g.normal(p,d,pixel);
    float spread=1.f;
    if(d>-g.bevel-pixel) {
        Ray center=trace(g,p,N,indices.y,pixel);
        for(int i=0;i<2;i++) {
            float2 q=p+(i==0 ? float2(pixel,0) : float2(0,pixel));
            Ray neighbor=trace(g,q,g.normal(q,g.distanceAt(q),pixel),indices.y,pixel);
            spread=max(spread,distance(neighbor.uv,center.uv)/pixel);
        }
        spread=min(spread,16.f);
    }
    int samples=d>-1.5f || spread>6 ? 8 : (spread>2 ? 4 : 1);
    float footprint=clamp(spread*rsqrt(float(samples)),1.f,2.828427f);
    float radius=max(g.frost*1.5f,footprint*pixel*1.1f);
    float3 tint=mix(float3(1),g.tint.rgb,g.tint.a);
    float3 sigma=physical ? absorption-log(max(linearRGB(tint),1e-6f))/34.f : float3(absorption);
    float3 col=0;
    if (d < -g.bevel-pixel) {
        // Flat center: all wavelengths see the same backdrop and path length.
        col=filtered(src,p,radius,physical)*exp(-sigma*g.thickness);
        if(physical) for(int c=0;c<3;c++) col[c]*=1-fresnel(1,indices[c],true);
    } else {
        for(int i=0;i<samples;i++){
            float2 q=p+(samples==1 ? float2(0) : pattern[i]*pixel/8);
            float3 normal=g.normal(q,g.distanceAt(q),pixel);
            for(int c=0;c<3;c++){
                Ray r=trace(g,q,normal,indices[c],pixel);
                float value=filtered(src,r.uv,r.sky ? 32*pixel : radius,physical)[c];
                value*=exp(-sigma[c]*r.path);
                if(physical) value*=r.exitCos<0 ? 0 : 1-fresnel(r.exitCos,indices[c],true);
                col[c]+=value;
            }
        }
        col/=float(samples);
    }
    float2 reflectAt=p+reflect(float3(0,0,-1),N).xy*220;
    float3 ambient=filtered(src,reflectAt,32*pixel,physical);
    if(!physical) {
        col=col*tint+g.tint.rgb*g.glow*1.5f*powr(saturate((g.height(d)-g.gap)/g.thickness),.8f);
    }
    for(int c=0;c<3;c++){
        col[c]=mix(col[c],ambient[c],fresnel(N.z,physical ? indices[c] : indices.y,physical));
    }
    col=min(col,.92f+.08f*(1-exp(-max(col-.92f,0.f)/.08f)));
    if(physical) col=displayRGB(col);
    return mix(half4(half3(col),1),original,half(smoothstep(-.75f,.75f,d)));
}
}

[[ stitchable ]] half4 vitrumGlass(float2 p, SwiftUI::Layer src, device const float *rows,
    int count, float pixel, float3 indices, float absorption, float physical, float2 size) {
    return vitrum::shade(p,vitrum::Backdrop{src,size,pixel*.5f},rows,count,pixel,indices,absorption,physical>0);
}
