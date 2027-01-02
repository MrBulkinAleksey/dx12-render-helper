#include "../dxrflags.hlsli"
#include <algorithm>
#include <cassert>
int main() {
    using namespace DxrReflections;
    unsigned order[]{1,2,4,8};
    do {
        for (unsigned roof=0;roof<16;++roof) {
            unsigned word=0x2356ffu;
            constexpr unsigned tag=0x235700u;
            for (auto bit:order) {
                assert(!RainKnown(word,tag,bit));
                word=RainRecord(word,tag,bit,(roof&bit)!=0);
                assert(RainKnown(word,tag,bit));
                assert(!RainKnown(word,tag+256,bit));
            }
            assert(word==(tag|15u|(roof<<4)));
        }
    } while (std::next_permutation(order,order+4));
}
