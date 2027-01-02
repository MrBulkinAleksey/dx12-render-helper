// Compact the existing update set before tracing. With 75% history reuse,
// six serial traces per surviving lane would leave most lanes idle.
groupshared uint probeCount;
groupshared uint probeJobs[64];
groupshared float probeMoments[384];
groupshared float3 probeOffsets[64];
groupshared float4 probeContacts[384];

// This coarse bound can only attenuate a sky miss beyond the traced
// segment. It never replaces contact visibility, sun shadows or interiors.
float DistantSkyVisibility(float3 origin, float3 direction)
{
    if (interiorFactor > 0.05 || direction.z <= 0.0 || direction.z >= 0.85 ||
        (qualityFlags & DisableAdaptiveGI)) return 1.0;
    float confidence = 0.0;
    [loop] for (uint j=0u; j<8u; ++j)
    {
        const float3 p = origin + direction*(ProbeRayReach + 4.0 + 8.0*j);
        int2 cell = int2(floor((p.xy-gridOrigin.xy)/6.0));
        if (any(cell < 0) || any(cell >= 64)) break;
        uint index = uint(cell.x+64*cell.y);
        uint span = skyline[index>>2u][index&3u];
        float2 h = float2(span & 65535u,span >> 16u)*0.125-4096.0;
        float weight = saturate(min(p.z-h.x,h.y-p.z)*0.25);
        confidence = max(confidence,weight*(1.0-0.08*j));
        if (confidence >= 0.9) break;
    }
    return 1.0 - 0.35*confidence;
}

// Evaluate the same decision in all three slices. Protect half the
// original turns, including far turns during sustained forward motion.
bool NewStrip(uint3 id, float stepSize)
{
    int3 delta = int3(floor(EyePosition()/stepSize)-floor(historyEye/stepSize));
    int3 previous = int3(id)+delta;
    return any(previous<0) || any(previous>=int3(16,16,8));
}

[numthreads(8,8,1)]
void UpdateProbes(uint3 id : SV_DispatchThreadID, uint lane : SV_GroupIndex)
{
    RecordWave(id,ProbeWave);
    if (lane == 0u) probeCount = 0u;
    GroupMemoryBarrierWithGroupSync();
    const uint level = id.z / 8u;
    id.z &= 7u;
    const float spacing = ProbeStep(level);
    const int3 tag = ProbeBase(spacing) + int3(id);
    const uint2 address = ProbeAddress(tag,level);
    const float4 tagValue = ProbeTag(tag,spacing);
    const bool single = (qualityFlags & DisableAdaptiveGI) != 0u;
    const uint slotIndex = id.x + 16u * (id.y + 16u * id.z);
    uint owner = ProbeTurn(slotIndex,frame);
    if (!single && probeHistory && ((slotIndex+frame)&1u))
    {
        if (NewStrip(id,ProbeStep(1u))) owner = 1u;
        else if (NewStrip(id,ProbeStep(0u))) owner = 0u;
        else if (NewStrip(id,ProbeStep(2u))) owner = 2u;
    }
    const bool scheduled = single || owner == level;
    bool valid = false;
    // An 11-bit stamp is exact in FP16. A collision only delays refresh.
    float epoch = float(Hash(LightingStamp(float3(tag)*spacing)) & 2047u);
    float4 oldMoments = float4(0.0,0.0,0.0,epoch);
    if (probeHistory)
    {
        float4 oldTag = probeAtlas[address];
        valid = all(oldTag == tagValue);
        oldMoments = probeAtlas[address+uint2(7,0)];
    }
    bool changed = oldMoments.w != epoch;
    uint state = Hash(1u + ProbeSampleIndex(address.x,address.y) + frame * 0x9e3779b9u);
    // Give near-field probes more updates at the same expected budget.
    // The central 8x8x4 cells are exactly one eighth of the grid.
    bool nearEye = all(id.xy >= 4u) && all(id.xy < 12u) && id.z >= 2u && id.z < 6u;
    float skipRate = (flags & FlagAdaptive) ? (nearEye ? 0.40 : 0.80) : 0.75;
    const float probePressure = (flags & FlagAdaptive) ? max(volumePressure, 0.55) : volumePressure;
    bool update = scheduled && (!valid || Random(state) >= skipRate * probePressure);
    // Transfer slots from unchanged probes to changed neighbours. Keep
    // newly exposed cells and the exact per-wave ray budget even in traffic.
    if ((flags & FlagAdaptive) && probePressure > 0.0)
    {
        // Periodically protect each unchanged cell from starvation.
        bool donate = valid && update && !changed && ((lane + frame) & 3u) != 0u;
        bool request = scheduled && valid && !update && changed;
        uint transfers = min(WaveActiveCountBits(donate),WaveActiveCountBits(request));
        uint donorRank = WavePrefixCountBits(donate);
        uint requestRank = WavePrefixCountBits(request);
        if (donate && donorRank < transfers) update = false;
        if (request && requestRank < transfers) update = true;
    }
    // Never publish stale wrapped cells while a new strip awaits its turn.
    nextProbeAtlas[address] = valid || update ? tagValue : -1.0;
    float4 placement = float4(0,0,0,1);
    float4 pending = placement;
    if (valid)
    {
        placement = probeAtlas[address+uint2(9,0)];
        pending = probeAtlas[address+uint2(10,0)];
    }
    probeOffsets[lane] = pending.xyz;
    float4 oldTail = 0.0;
    if (valid) oldTail = probeAtlas[address+uint2(8,0)];
    if (update)
    {
        // Load both packed texels once per valid cell. After the group
        // barrier each compacted ray owns one distinct moment slot.
        const float3 shift = pending.xyz - placement.xyz;
        valid = valid && dot(shift,shift) < 0.0004*spacing*spacing;
        if (valid)
        {
            [unroll] for (uint j = 0u; j < 3u; ++j)
            {
                probeMoments[lane*6u+j] = oldMoments[j];
                probeMoments[lane*6u+j+3u] = oldTail[j];
            }
        }
        // Reserve one contiguous run per active wave, including partial waves.
        const uint lanes = WaveActiveCountBits(true);
        uint start = 0u;
        if (WaveIsFirstLane()) InterlockedAdd(probeCount, lanes, start);
        const uint slot = WaveReadLaneFirst(start) + WavePrefixCountBits(true);
        probeJobs[slot] = lane | (valid ? 64u : 0u) | (changed ? 128u : 0u);
    }
    else if (valid)
    {
        nextProbeAtlas[address+uint2(9,0)] = placement;
        nextProbeAtlas[address+uint2(10,0)] = pending;
        [unroll] for (uint j = 1u; j <= 6u; ++j)
            nextProbeAtlas[address + uint2(j,0)] = probeAtlas[address + uint2(j,0)];
        nextProbeAtlas[address+uint2(7,0)] = oldMoments;
        nextProbeAtlas[address+uint2(8,0)] = oldTail;
    }
    GroupMemoryBarrierWithGroupSync();
    // Trace neighbouring cells in the same hemisphere together. The
    // sample key and atlas destination still depend only on cell and axis.
    const uint count = probeCount;
    [loop]
    for (uint job = lane; job < count * 6u; job += 64u)
    {
        const uint k = job / count;
        const uint item = probeJobs[job - k * count];
        const bool keep = (item & 64u) != 0u;
        const int3 cell = ProbeBase(spacing) + int3((id.xy & ~7u) + uint2(item & 7u, (item >> 3u) & 7u), id.z);
        const uint2 base = ProbeAddress(cell,level);
        const float3 origin = float3(cell) * spacing + probeOffsets[item & 63u];
        const float3 axis = k < 2u ? float3(1,0,0) : (k < 4u ? float3(0,1,0) : float3(0,0,1));
        RayDesc ray;
        ray.Origin = origin;
        ray.Direction = DiffuseDirection((k & 1u) ? -axis : axis, DiffuseSample(ProbeSampleIndex(base.x,base.y) + k));
        ray.TMin = 0.04;
        ray.TMax = ProbeRayReach;
        HitInfo hit;
        float3 incident = DirectionalSky(ray.Direction,lerp(skyHorizonColor,skyZenithColor,saturate(ray.Direction.z))) * saturate(ray.Direction.z);
        float d = ray.TMax;
        float4 contact = 0.0;
        if (TraceMaterial(ray, RAY_FLAG_FORCE_OPAQUE, true, hit))
        {
            d = hit.t;
            if (!single && !hit.dynamic && isfinite(d) && !(hit.family & (1024u|16384u|32768u|65536u|131072u)))
                contact = float4(ray.Direction,hit.frontFace ? d : -d);
            LightEvalOptions probe = SurfaceLightOptions();
            probe.probePass = true;
            incident = RebuiltLight(hit, origin + ray.Direction * d, -ray.Direction, probe);
        }
        else
        {
            float3 sky;
            if (EnvironmentSky(ray.Direction,sky)) incident = sky*saturate(ray.Direction.z);
            incident *= DistantSkyVisibility(origin,ray.Direction);
        }
        const uint2 at = base + uint2(k + 1u, 0);
        float4 value = float4(LimitRadiance(max(incident, 0.0), 2.0), d);
        if (!all(isfinite(value))) value = 0.0;
        const uint momentIndex = (item & 63u)*6u + k;
        probeContacts[momentIndex] = contact;
        float moment = value.w*value.w;
        if (keep)
        {
            const float4 old = probeAtlas[at];
            float blend = (item & 128u) ? 0.22 : (abs(old.w - d) > spacing ? 0.16 : 0.08);
            value = lerp(old,value,blend);
            moment = lerp(probeMoments[momentIndex],moment,blend);
        }
        nextProbeAtlas[at] = value;
        probeMoments[momentIndex] = moment;
    }
    GroupMemoryBarrierWithGroupSync();
    if (update)
    {
        uint j = lane*6u;
        // Move only after repeated static evidence. Never pair radiance at
        // the old position with a visibility test from the proposed one.
        float3 offset = pending.xyz;
        float nearest = spacing * 0.36;
        float3 escape = 0.0, push = 0.0;
        uint backs = 0u, close = 0u;
        [unroll] for (uint k = 0u; k < 6u; ++k)
        {
            float4 c = probeContacts[j+k];
            if (c.w < 0.0)
            {
                ++backs;
                if (-c.w < nearest) { nearest = -c.w; escape = c.xyz * (nearest + 0.07*spacing); }
            }
            if (c.w > 0.0 && c.w < 0.10*spacing)
            {
                ++close;
                push -= c.xyz * (0.12*spacing - c.w);
            }
        }
        bool trapped = backs >= 3u;
        float confidence = lerp(pending.w,trapped ? 0.0 : 1.0,trapped ? 0.55 : 0.30);
        float3 target = offset;
        if (trapped && pending.w < 0.6) target += escape;
        else if (!backs && close >= 2u) target += push / float(close);
        target *= min(1.0,0.45*spacing / max(length(target),0.001));
        nextProbeAtlas[address+uint2(9,0)] = float4(offset,confidence);
        nextProbeAtlas[address+uint2(10,0)] = float4(target,confidence);
        nextProbeAtlas[address+uint2(7,0)] = float4(probeMoments[j],probeMoments[j+1],probeMoments[j+2],epoch);
        nextProbeAtlas[address+uint2(8,0)] = float4(probeMoments[j+3],probeMoments[j+4],probeMoments[j+5],0.0);
    }
}

float3 ProbeGather(float3 position, float3 normal, uint level, out float support, out float visible)
{
    support = visible = 0.0;
    float facingSum = 0.0;
    const float spacing = ProbeStep(level);
    const float3 coord = (position + normal * 0.15) / spacing;
    const float fade = ProbeHistoryWeight(coord,spacing);
    if (fade <= 0.0) return 0.0;
    const int3 low = int3(floor(coord));
    const float3 fraction = frac(coord);
    // Both Z layers share the same four columns. Hash each axis endpoint
    // once while retaining the original corner order and facing rejection.
    const uint2 xKeys = uint2(ProbeTagX(asuint(low.x)),ProbeTagX(asuint(low.x)+1u));
    const uint2 yKeys = uint2(ProbeTagY(asuint(low.y)),ProbeTagY(asuint(low.y)+1u));
    float3 sum = 0.0;
    float weights = 0.0;
    [loop]
    for (uint k = 0; k < 8u; ++k)
    {
        const int3 corner = int3(k & 1u, (k >> 1u) & 1u, k >> 2u);
        const int3 cell = low + corner;
        const float3 tri = lerp(1.0 - fraction, fraction, float3(corner));
        const float probeWeight = tri.x * tri.y * tri.z;
        const uint2 base = ProbeAddress(cell,level);
        if (probeWeight == 0.0) continue;
        const uint columnKey = (corner.x ? xKeys.y : xKeys.x) ^ (corner.y ? yKeys.y : yKeys.x);
        if (any(probeAtlas[base] != ProbeTag(cell,columnKey,spacing))) continue;
        support += probeWeight;
        const float4 placement = probeAtlas[base+uint2(9,0)];
        const float3 delta = float3(cell) * spacing + placement.xyz - position;
        const float dist = max(0.01, length(delta));
        const float3 dir = delta / dist;
        // Reject only exact zero weights before fetching the directional lobes.
        const float facing = probeWeight * saturate(0.35 + dot(dir,normal));
        [branch] if (facing == 0.0) continue;
        facingSum += facing;
        float visibility = DirectionalVisibility(base,dir,dist);
        const float w = facing * visibility;
        [branch] if (w == 0.0) continue;
        sum += w * placement.w * ProbeRadiance(base,normal);
        weights += w;
    }
    visible = weights / max(0.001,facingSum);
    return sum * (fade / max(0.08, weights));
}


// Missing tags are independent of measured occlusion. Never fill a blocked lobe.
float3 ProbeLight(float3 position, float3 normal)
{
    if (!probeHistory) return 0.0;
    uint level = ProbeLevel(position);
    float support, visible;
    float3 value = ProbeGather(position,normal,level,support,visible);
    if (level == 2u || (qualityFlags & DisableAdaptiveGI)) return value;
    float3 d = abs(position - historyEye.xyz);
    float edge = max(max(d.x,d.y)/6.0,d.z/2.0) / ProbeStep(level);
    float missing = 1.0-smoothstep(0.05,0.55,support);
    if (support > 0.0) missing *= smoothstep(0.35,0.85,visible);
    [branch] if (edge > 0.85 || missing > 0.0)
    {
        if (missing>0.0) CountEvent(ProbeFallbackEvent);
        float coarseSupport, coarseVisible;
        float3 coarse = ProbeGather(position,normal,level == 1u ? 0u : 2u,coarseSupport,coarseVisible);
        float fill = missing * smoothstep(0.15,0.65,coarseSupport) * smoothstep(0.5,0.9,coarseVisible);
        value = lerp(value,coarse,max(fill,smoothstep(0.85,1.0,edge)));
    }
    return value;
}
