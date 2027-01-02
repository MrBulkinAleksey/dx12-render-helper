#include "renderer/coast.hpp"
#include <cassert>
int main()
{
    using namespace RenderScene;
    CoastField field;
    WaterGrid grid{};
    WaterSampler sampler;
    float eye[3]{-17,12,10};
    sampler.Update(eye,grid,100,1,4096,[](float x,float y,float& z){
        z = x<-17 ? 2.f : y>12 ? -65503.f : 0.f;
        return x<-17;
    });
    field.Build(grid,2.f);
    assert(field.valid==1.f && field.origin[0]==-41.f);
    assert((field.samples[24*48+23]&255u)==32u);
    assert(field.samples[24*48+23]&(1u<<24));
    assert(!(field.samples[22*48+23]&(1u<<24)));
    assert(field.samples[22*48+24]&(1u<<25));
    field.Build(grid,12.f);
    assert(!field.valid);
    ShoreHistory history;
    field={};
    field.valid=1;
    constexpr unsigned land=1u<<25;
    field.samples[1]=32|land;
    field.samples[2]=32;
    field.samples[3]=32|(1u<<24);
    history.Update(field,500);
    assert((field.samples[1]>>26)>0 && (field.samples[2]>>26)>0 && !(field.samples[3]>>26));
    field.origin[0]=1;
    field.samples[0]=220|land;
    field.samples[1]=220;
    history.Update(field,1500);
    assert((field.samples[0]>>26)>(field.samples[1]>>26) && (field.samples[1]>>26)>0);
    for (unsigned i=2;i<=4;++i) history.Update(field,i*1000+500);
    assert((field.samples[0]>>26)>0 && !(field.samples[1]>>26));
    history.Update(field,100);
    assert(!(field.samples[0]>>26));
    OceanSlopes::C row[16]{};
    row[1]=1.f;
    OceanSlopes::Inverse(row,1);
    for (unsigned i=0;i<16;++i)
        assert(std::abs(row[i]-std::polar(1.f,OceanSlopes::tau*i/16.f))<1e-5f);
    OceanSlopes a{},b{};
    float wind[]={1,0,1};
    a.Build(0,wind);
    b.Build(1000000,wind);
    for (int i=0;i<4;++i)
    {
        assert(std::equal(a.slope[i],a.slope[i]+256,b.slope[i]));
        assert(std::any_of(a.slope[i],a.slope[i]+256,[](auto x){return x!=0x8080u;}));
    }
}
