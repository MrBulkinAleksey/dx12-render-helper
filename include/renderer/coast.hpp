#pragma once
#include <cstdint>
#include "water.hpp"
#include <complex>

namespace RenderScene
{
    // One metre samples around the camera. Splat only boundary cells,
    // preserving unknown water until the game thread has surveyed it.
    struct CoastField
    {
        float origin[2]{}, height{}, valid{};
        uint32_t samples[48*48]{};

        void Build(const WaterGrid& map, float level)
        {
            *this = {};
            if (!map.count || map.count>16 || !std::isfinite(level)) return;
            origin[0]=float(map.x)+8.f;
            origin[1]=float(map.y)+8.f;
            height=level;
            auto wet = [&](int i) {
                unsigned k=map.cells[i];
                return k && k<=map.count && std::abs(map.heights[k-1]-level)<0.6f;
            };
            for (int y=4;y<60;++y)
                for (int x=4;x<60;++x)
                {
                    int i=y*64+x;
                    if (!wet(i)) continue;
                    for (int step : {-64,-1,1,64})
                    {
                        unsigned dry=map.cells[i+step];
                        if (dry<254) continue;
                        const float edgeX=float(x-8)+0.5f*float(step%64);
                        const float edgeY=float(y-8)+0.5f*float(step/64);
                        for (int v=(std::max)(0,y-11);v<=(std::min)(47,y-5);++v)
                            for (int u=(std::max)(0,x-11);u<=(std::min)(47,x-5);++u)
                            {
                                int j=(v+8)*64+u+8;
                                if (!wet(j) && map.cells[j]<254) continue;
                                float dx=edgeX-u,dy=edgeY-v;
                                float r=std::sqrt(dx*dx+dy*dy);
                                if (r>=3.5f) continue;
                                auto& sample=samples[v*48+u];
                                uint32_t distance=uint32_t(64.f*r+0.5f);
                                if (sample && (sample&255u)<=distance) continue;
                                sample=distance | (uint32_t(128.f+127.f*dx/r)<<8) |
                                    (uint32_t(128.f+127.f*dy/r)<<16) |
                                    (dry==254 ? 1u<<24 : 0u) | (wet(j) ? 0u : 1u<<25);
                                valid=1.f;
                            }
                    }
                }
        }
    };
    static_assert(sizeof(CoastField)==9232);

    // A one-metre scrolling history indexed by world cells. Water holds
    // residual foam, land holds retained moisture. The field type selects
    // which of the two lifetimes applies. Keep the shader layout unchanged.
    struct ShoreHistory
    {
        float retained[48*48]{};
        int x{},y{};
        float level{};
        uint32_t last{};
        bool ready{};

        void Update(CoastField& field,uint32_t now)
        {
            if (!field.valid) { ready=false; return; }
            int u=int(field.origin[0]), v=int(field.origin[1]);
            float next[48*48]{};
            const bool valid=ready && now-last<=1000 && std::abs(field.height-level)<0.3f;
            const float dt=float(now-last)*0.001f;
            const float t=float(now%1000000u)*0.001f;
            for (int i=0;i<48*48;++i)
            {
                auto& cell=field.samples[i];
                if (!cell || (cell&(1u<<24))) continue;
                const int wx=u+i%48, wy=v+i/48;
                const bool land=(cell&(1u<<25))!=0;
                float age=0;
                if (valid && unsigned(wx-x)<48 && unsigned(wy-y)<48) {
                    const float prior=retained[(wy-y)*48+wx-x];
                    age=(std::max)(0.f,(land ? prior : -prior)-dt/(land ? 8.f : 3.5f));
                }
                const float d=float(cell&255u)/64.f;
                const float wave=std::sin(2.51327412f*t+0.28f*wx+0.17f*wy+(land ? -1.6f : 2.4f)*d);
                const float surge=std::clamp((0.7f+1.12f*wave-d)*2.f,0.f,1.f);
                age=(std::max)(surge,age);
                next[i]=land ? age : -age;
                cell=(cell&0x3ffffffu)|(uint32_t(age*63.f+0.5f)<<26);
            }
            std::copy_n(next,48*48,retained);
            ready=true; last=now; x=u; y=v; level=field.height;
        }
    };

    // Pack the real and imaginary parts of a single inverse transform
    // as X and Y derivatives of a real, travelling deep-water wave field.
    struct OceanSlopes
    {
        using C=std::complex<float>;
        static constexpr float tau=6.28318530718f;
        uint16_t slope[4][256]{};

        static void Inverse(C* p,int stride)
        {
            for (int i=1,j=0;i<16;++i)
            {
                int bit=8;
                while (j&bit) { j^=bit; bit>>=1; }
                j^=bit;
                if (i<j) std::swap(p[i*stride],p[j*stride]);
            }
            for (int size=2;size<=16;size*=2)
            {
                C step=std::polar(1.f,tau/size);
                for (int start=0;start<16;start+=size)
                {
                    C w=1.f;
                    for (int j=0;j<size/2;++j,w*=step)
                    {
                        auto& a=p[(start+j)*stride];
                        auto& b=p[(start+j+size/2)*stride];
                        C t=b*w;
                        b=a-t;
                        a+=t;
                    }
                }
            }
        }

        void Build(uint32_t ms,const float* wind)
        {
            const float time=float(ms%1000000u)*0.001f;
            for (int band=0;band<4;++band)
            {
                C wave[256]{};
                uint32_t seed=47u+band;
                float length=float(64>>band)/float(1<<band);
                for (int y=-7;y<=7;++y)
                    for (int x=-7;x<=7;++x)
                    {
                        int r2=x*x+y*y;
                        if (!r2 || r2>49) continue;
                        float r=std::sqrt(float(r2));
                        float alignment=(x*wind[0]+y*wind[1])/r;
                        float omega=std::round(std::sqrt(9.81f*tau*r/length)*1000.f/tau)*tau/1000.f;
                        seed=1664525u*seed+1013904223u;
                        float amplitude=0.005f*(0.1f+std::pow((std::max)(0.f,alignment),3.f))/r;
                        C coeff=std::polar(amplitude,float(seed>>8)*(tau/16777216.f)-omega*time);
                        C direction(-y/r,x/r);
                        wave[(x&15)+16*(y&15)] += direction*coeff;
                        wave[(-x&15)+16*(-y&15)] -= direction*std::conj(coeff);
                    }
                for (int i=0;i<16;++i) Inverse(wave+i*16,1);
                for (int i=0;i<16;++i) Inverse(wave+i,16);
                auto pack=[](float v) { return unsigned(std::clamp(128.5f+v*1536.f,0.f,255.f)); };
                for (int i=0;i<256;++i)
                    slope[band][i]=uint16_t(pack(wave[i].real())|(pack(wave[i].imag())<<8));
            }
        }
    };
    static_assert(sizeof(OceanSlopes)==2048);
}
