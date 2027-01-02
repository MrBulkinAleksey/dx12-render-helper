// Front-to-back atmospheric scattering. A column has 32 quadratic distance
// intervals and a clear boundary at the eye. All lights share the scene grid.
// Two resolution reductions in shared memory. Keep the 2-cell halo
// outside the 8x8 output tile so kernels agree at workgroup seams.
groupshared float4 glowSeed[144];
groupshared float4 glowFine[100];
float4 FogSource(int2 tile)
{
    float2 center=(clamp(tile,int2(0,0),int2(159,89))+0.5)*float2(renderSize)/float2(160,90)+jitter;
    float3 sum=0;
    float weight=0;
    float nearest=1e5;
    [unroll] for (int j=0;j<4;++j)
    {
        int2 px=clamp(int2(center+(float2(j&1,j>>1)-0.5)*float2(renderSize)/float2(320,180)),0,int2(renderSize)-1);
        bool valid;
        float3 p=RelativeWorldAt(px,valid);
        if (!valid) continue;
        float d=length(p);
        nearest=min(nearest,d);
        float3 c=clamp(sceneColor[px].rgb,0.0,12.0);
        float y=dot(c,float3(0.2126,0.7152,0.0722));
        float w=rcp(1.0+y);
        // Prefer strongly emissive colours to already lit diffuse walls.
        float peak=max(c.x,max(c.y,c.z));
        sum+=w*c*smoothstep(0.62,1.35,peak);
        weight+=w;
    }
    return float4(sum/max(weight,0.001),nearest);
}

float4 FogSpread(uint index,uint pitch,bool coarse)
{
    float4 center=coarse ? glowFine[min(index,99u)] : glowSeed[index];
    float3 sum=0;
    [unroll] for (int y=-1;y<=1;++y)
    [unroll] for (int x=-1;x<=1;++x)
    {
        uint at=index+y*int(pitch)+x;
        float4 v=coarse ? glowFine[min(at,99u)] : glowSeed[at];
        float w=(x==0 ? 2.0 : 1.0)*(y==0 ? 2.0 : 1.0);
        // Suppress light from behind a nearer occluder. Do not
        // renormalise missing neighbours into a bright silhouette.
        w*=1.0-smoothstep(0.4,1.8+0.08*center.w,v.w-center.w);
        sum+=v.rgb*w;
    }
    return float4(sum*0.0625,center.w);
}

float4 FogDiffusion(uint2 pixel,uint lane)
{
    int2 base=int2(pixel&~7u)-2;
    [loop] for (uint i=lane;i<144;i+=64)
        glowSeed[i]=FogSource(base+int2(i%12u,i/12u));
    GroupMemoryBarrierWithGroupSync();
    [loop] for (uint j=lane;j<100;j+=64)
        glowFine[j]=FogSpread((j%10u+1u)+(j/10u+1u)*12u,12u,false);
    GroupMemoryBarrierWithGroupSync();
    uint index=lane%8u+1u+(lane/8u+1u)*10u;
    float4 broad=FogSpread(index,10u,true);
    return float4(lerp(glowFine[index].rgb,broad.rgb,0.6),broad.w);
}

[numthreads(8,8,1)]
void IntegrateFog(uint3 id : SV_DispatchThreadID,uint lane : SV_GroupIndex)
{
    float4 glow=0;
    // Uniform decision before the partial last row exits. Drop the
    // extra reads first when volume timing is above budget.
    if (!(qualityFlags & DisableVolumeRefinements) && !debugView && volumePressure<0.875)
        glow=FogDiffusion(id.xy,lane);
    if (id.x >= 160u || id.y >= 90u) return;
    bool valid;
    const float3 view = ViewRay((float2(id.xy) + 0.5) / float2(160,90),valid);
    const float3 dir = valid ? normalize(view) : float3(0,0,1);
    float4 integral = float4(0,0,0,1);
    fogOutput[uint3(id.xy,0u)] = integral;
    uint sunHint = 0u, lampHint = 0u, coveredThrough = 0u;
    float lastVisibility = -1.0;
    const float sunLimit = min(maxRayDistance, 80.0);
    const float3 sunlight = sunColor * sunIntensity * FogSunPhase(dot(dir,sunDirection));
    uint seed = Hash(1u + id.x + id.y * 160u + frame * 0x9e3779b9u);
    float start = 0.0;
    const uint slices = fogSlices;
    const bool allowChecker = fogCache && !(qualityFlags & DisableSparseSampling);
    [loop]
    for (uint k = 1u; k <= slices; ++k)
    {
        const float endDistance = 96.0 * float(k*k) / float(slices*slices);
        const float3 p = EyePosition() + dir * (0.5 * (start + endDistance));
        const float2 weights = AirWeights(p,endDistance - start);
        // Temporal 3D checkerboard reuse: on alternating froxels, reuse valid previous
        // sun visibility and lamp irradiance directly without tracing any shadow rays.
        bool reusedCell = false;
        uint4 reusedHistory = 0u;
        if (allowChecker && (((id.x ^ id.y ^ k ^ frame) & 1u) != 0u))
        {
            uint3 prevCell;
            uint prevId;
            if (ReadFogHistory(p, prevCell, reusedHistory) &&
                !(reusedHistory.z & FogFlashBit) &&
                ReusableFogIncident(reusedHistory.z, prevId))
            {
                reusedCell = true;
            }
        }
        float visibility = 0.0;
        float3 lamp = 0.0;
        if (reusedCell)
        {
            const float4 oldVal = FogIncident(reusedHistory);
            visibility = sunIntensity > 0.0 ? saturate(oldVal.a) : 0.0;
            lastVisibility = visibility;
            lamp = oldVal.rgb;
            fogCells[FogAddress(id.xy,k-1u)] = reusedHistory;
            lamp *= FogLocalPhase(dir, reusedHistory.w >> 16u);
        }
        else
        {
            if (sunIntensity > 0.0)
            {
                // Beyond half-range (24+ m), alternate slices reuse previous slice sun visibility.
                if (k > (slices >> 1u) && ((k & 1u) == 0u) && lastVisibility >= 0.0)
                    visibility = lastVisibility;
                else
                    visibility = FogSunBlocked(p,dir,sunLimit,k,slices,sunHint,coveredThrough) ? 0.0 : 1.0;
                // Refine a shaft boundary inside the entering half of this
                // interval (near range only). Keep the centre test for detecting the next edge.
                float centreVisibility = visibility;
                if (!(qualityFlags & DisableVolumeRefinements) && lastVisibility >= 0.0 && visibility != lastVisibility &&
                    endDistance <= 24.0 && endDistance-start > 0.6 && volumePressure < 0.6 && weights.y > 0.0)
                {
                    float3 early = p - dir*(0.25*(endDistance-start));
                    float earlyVisibility = TraceShadowAny(early,sunDirection,sunLimit) ? 0.0 : 1.0;
                    visibility = lerp(visibility,earlyVisibility,0.375);
                }
                lastVisibility = centreVisibility;
            }
            if (fogCache)
            {
                uint2 meta;
                uint4 history;
                bool hasHistory;
                float3 scattered;
                lamp = SampleFogLights(p,k,seed,lampHint,meta,history,hasHistory,scattered);
                if (!(meta.x & FogFlashBit)) lamp += scattered;
                lamp += FogSign(p,seed);
                if (probeHistory && endDistance < 32.0)
                    lamp += 0.08 * (1.0 - smoothstep(20.0,32.0,endDistance)) * CachedBounce(p,-dir);
                // A sign can light a cell without an ordinary lamp reservoir.
                // Empty cells and flash-only cells never consume history.
                if (meta.x == 0u && any(lamp > 0.0))
                {
                    uint3 cell;
                    uint unused;
                    if (ReadFogHistory(p,cell,history))
                        hasHistory = ReusableFogIncident(history.z,unused);
                }
                if (hasHistory && !(meta.x & FogFlashBit) && any(lamp > 0.0))
                {
                    float3 old = FogIncident(history).rgb;
                    // A flashing light can change hue at constant peak power.
                    float change = RadiancePeak(abs(lamp-old)) /
                        max(0.02,max(RadiancePeak(lamp),RadiancePeak(old)));
                    lamp = lerp(lamp,old,0.75 * (1.0 - smoothstep(0.15,0.65,change)));
                }
                fogCells[FogAddress(id.xy,k-1u)] = uint4(PackFogIncident(lamp,visibility),meta);
                lamp *= FogLocalPhase(dir,meta.y >> 16u);
            }
            else lamp = FogLamp(p,lampHint,true,k);
        }
        float3 sun = 0.0;
        if (visibility > 0.0) sun = sunlight * (visibility * FogSunTransmission(p));
        float3 scatter = ambientColor * ambientScale + lamp + sun;
        integral.rgb += integral.a * (weights.x * LimitRadiance(scatter, 4.0) + BeamScatter(lamp,sun,weights.y));
        float nearSurface=saturate(1.0-abs(endDistance-glow.w)/max(3.0,0.24*glow.w));
        float diffuseGain=nearSurface*(1.0-smoothstep(0.5,0.875,volumePressure));
        integral.rgb+=glow.rgb*(integral.a*diffuseGain*(weights.x+min(0.25,weights.y))*0.65);
        integral.a *= 1.0 - weights.x;
        fogOutput[uint3(id.xy,k)] = integral;
        start = endDistance;
    }
    // Guard the last active slice against interpolation into old data.
    if (slices < 32u) fogOutput[uint3(id.xy,slices+1u)] = integral;
}

float4 FogAt(uint2 pixel, float distanceToEye)
{
    // IntegrateFog builds an unjittered view grid. Look up the same ray
    // that supplied the receiver depth, including the raster origin.
    const float2 uv = UnjitteredUV(float2(pixel) + 0.5);
    const float2 xy = clamp(uv * float2(160,90) - 0.5, 0.0, float2(159,89));
    const uint slices = fogSlices;
    const float z = sqrt(saturate(distanceToEye / 96.0)) * float(slices);
    return fogVolume.SampleLevel(linearClamp,(float3(xy,z)+0.5)/float3(160,90,33),0.0);
}
