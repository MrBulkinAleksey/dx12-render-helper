#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace RenderScene
{
    // One conservative vertical interval per 6 m column, anchored to the
    // 384 m light grid. Keep the highest solid building, never bridge the
    // open space below a raised structure by merging disjoint intervals.
    struct Skyline
    {
        static constexpr unsigned Side = 64;
        uint32_t spans[Side*Side]{};

        void Add(float x0, float y0, float z0, float x1, float y1, float z1)
        {
            if (!(x1-x0 >= 4.f && x1-x0 <= 72.f && y1-y0 >= 4.f && y1-y0 <= 72.f &&
                  z1-z0 >= 7.f && z0 > -4096.f && z1 < 4096.f &&
                  x0 < 384.f && y0 < 384.f && x1 > 0 && y1 > 0)) return;
            // Only cover columns whose centres lie inside the footprint.
            const auto first = [](float x) { return int(std::clamp(std::ceil((x-3.f)/6.f),0.f,64.f)); };
            const auto low = uint32_t(std::ceil((z0+4096.f)*8.f));
            const auto high = uint32_t((z1+4096.f)*8.f);
            const uint32_t interval = (high << 16u) | low;
            for (int y=first(y0); y<first(y1); ++y)
                for (int x=first(x0); x<first(x1); ++x)
                {
                    auto& span = spans[y*Side+x];
                    span = (std::max)(span,interval);
                }
        }
    };
    static_assert(sizeof(Skyline)==16384);
}
