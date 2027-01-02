// Exercise the actual HLSL entry points on a synthetic 16x16 scene.
// Slots match t0..8, u0..4, and b0 with the shifts in test_motion.sh.
#include "upscaleinputflags.hlsli"
#include <vulkan/vulkan.hpp>
#include <bit>
#include <cmath>
#include <cstring>
#include <fstream>
#include <iostream>
#include <stdexcept>

static std::vector<uint32_t> readShader(const char* path)
{
    std::ifstream input(path,std::ios::binary|std::ios::ate);
    if (!input || input.tellg()<=0 || input.tellg()%4) throw std::runtime_error(path);
    std::vector<uint32_t> code(size_t(input.tellg())/4);
    if (!input.seekg(0).read(reinterpret_cast<char*>(code.data()),code.size()*4))
        throw std::runtime_error(path);
    return code;
}

static void check(vk::PhysicalDevice gpu, unsigned family, char** paths)
{
    using namespace UpscaleInput;
    using Type = vk::DescriptorType;
    using Access = vk::AccessFlagBits;
    using Stage = vk::PipelineStageFlagBits;
    constexpr unsigned size = 16, page = size*size*16;
    constexpr auto general = vk::ImageLayout::eGeneral;
    constexpr auto color = vk::ImageAspectFlagBits::eColor;
    float priority = 1;
    vk::PhysicalDeviceFeatures enabled{};
    enabled.shaderStorageImageExtendedFormats = true;
    vk::DeviceQueueCreateInfo queues({},family,1,&priority);
    auto device = gpu.createDeviceUnique(vk::DeviceCreateInfo({},queues,{}, {},&enabled));
    auto allocate = [&](vk::MemoryRequirements req, vk::MemoryPropertyFlags flags) {
        auto props = gpu.getMemoryProperties();
        for (unsigned i=0; i<props.memoryTypeCount; ++i)
            if ((req.memoryTypeBits & (1u<<i)) && (props.memoryTypes[i].propertyFlags & flags)==flags)
                return device->allocateMemoryUnique({req.size,i});
        throw std::runtime_error("No suitable memory type");
    };
    vk::DescriptorSetLayoutBinding bindings[17];
    for (unsigned i=0; i<17; ++i)
        bindings[i] = vk::DescriptorSetLayoutBinding(i>=14 ? i+1 : i,i<9 ? Type::eSampledImage :
            i<14 ? Type::eStorageImage : i<16 ? Type::eStorageBuffer : Type::eUniformBuffer,1,vk::ShaderStageFlagBits::eCompute);
    auto layout = device->createDescriptorSetLayoutUnique(vk::DescriptorSetLayoutCreateInfo({},bindings));
    auto pipelineLayout = device->createPipelineLayoutUnique(vk::PipelineLayoutCreateInfo({},*layout));
    auto make = [&](const char* path, const char* entry) {
        auto code = readShader(path);
        auto shader = device->createShaderModuleUnique(vk::ShaderModuleCreateInfo({},code.size()*4,code.data()));
        vk::PipelineShaderStageCreateInfo stage({},vk::ShaderStageFlagBits::eCompute,*shader,entry);
        return device->createComputePipelineUnique({},vk::ComputePipelineCreateInfo({},stage,*pipelineLayout)).value;
    };
    auto prepare = make(paths[1],"PrepareInputs"), diagnostic = make(paths[2],"SpatialFallback");
    vk::UniquePipeline clear, search;
    if (paths[3])
    {
        clear = make(paths[3],"ClearRepair");
        search = make(paths[4],"RepairQueued");
    }
    vk::DescriptorPoolSize sizes[] = {{Type::eStorageBuffer,2},{Type::eSampledImage,9},{Type::eStorageImage,5},{Type::eUniformBuffer,1}};
    auto pool = device->createDescriptorPoolUnique(vk::DescriptorPoolCreateInfo({},1,sizes));
    auto set = device->allocateDescriptorSets(vk::DescriptorSetAllocateInfo(*pool,*layout))[0];
    vk::UniqueDeviceMemory memory[15];
    vk::UniqueImage images[14];
    vk::UniqueImageView views[14];
    using B = vk::BufferUsageFlagBits;
    auto buffer = device->createBufferUnique(vk::BufferCreateInfo({},page*17,B::eStorageBuffer|B::eIndirectBuffer|B::eTransferSrc|B::eTransferDst|B::eUniformBuffer));
    memory[14] = allocate(device->getBufferMemoryRequirements(*buffer),
        vk::MemoryPropertyFlagBits::eHostVisible|vk::MemoryPropertyFlagBits::eHostCoherent);
    device->bindBufferMemory(*buffer,*memory[14],0);
    vk::DescriptorBufferInfo uniform(*buffer,page*14,176);
    device->updateDescriptorSets(vk::WriteDescriptorSet(set,17,0,1,Type::eUniformBuffer,nullptr,&uniform),{});
    for (unsigned i=15;i<=16;++i)
    {
        vk::DescriptorBufferInfo part(*buffer,page*i,page);
        device->updateDescriptorSets(vk::WriteDescriptorSet(set,i,0,1,Type::eStorageBuffer,nullptr,&part),{});
    }
    auto commands = device->createCommandPoolUnique(vk::CommandPoolCreateInfo({},family));
    auto cmd = device->allocateCommandBuffers({*commands,vk::CommandBufferLevel::ePrimary,1})[0];
    cmd.begin(vk::CommandBufferBeginInfo{});
    constexpr unsigned channels[] = {4,1,2,1,4,4,4,2,2,2,1,1,4,2};
    vk::ImageSubresourceRange range(color,0,1,0,1);
    auto region = [](unsigned i) {
        return vk::BufferImageCopy(page*i,0,0,{color,0,0,1},{},{size,size,1});
    };
    for (unsigned i=0; i<14; ++i) {
        // Diagnostic t8 aliases the motion UAV after the compute barrier.
        if (i==8) continue;
        auto format = channels[i]==1 ? vk::Format::eR32Sfloat :
            channels[i]==2 ? vk::Format::eR32G32Sfloat : vk::Format::eR32G32B32A32Sfloat;
        using I = vk::ImageUsageFlagBits;
        images[i] = device->createImageUnique(vk::ImageCreateInfo({},vk::ImageType::e2D,format,{size,size,1},
            1,1,vk::SampleCountFlagBits::e1,vk::ImageTiling::eOptimal,I::eSampled|I::eStorage|I::eTransferSrc|I::eTransferDst));
        memory[i] = allocate(device->getImageMemoryRequirements(*images[i]),{});
        device->bindImageMemory(*images[i],*memory[i],0);
        views[i] = device->createImageViewUnique(vk::ImageViewCreateInfo({},*images[i],vk::ImageViewType::e2D,format,{},range));
        vk::DescriptorImageInfo info({},*views[i],general);
        device->updateDescriptorSets(vk::WriteDescriptorSet(set,i,0,1,bindings[i].descriptorType,&info),{});
        if (i==9) device->updateDescriptorSets(vk::WriteDescriptorSet(set,8,0,1,Type::eSampledImage,&info),{});
        vk::ImageMemoryBarrier init({},Access::eTransferWrite|Access::eShaderWrite,vk::ImageLayout::eUndefined,general,
            VK_QUEUE_FAMILY_IGNORED,VK_QUEUE_FAMILY_IGNORED,*images[i],range);
        cmd.pipelineBarrier(Stage::eTopOfPipe,Stage::eTransfer|Stage::eComputeShader,{}, {}, {},init);
        if (i<8) cmd.copyBufferToImage(*buffer,*images[i],general,region(i));
    }
    cmd.pipelineBarrier(Stage::eTransfer,Stage::eComputeShader,{},vk::MemoryBarrier(Access::eTransferWrite,Access::eShaderRead),{},{});
    cmd.bindDescriptorSets(vk::PipelineBindPoint::eCompute,*pipelineLayout,0,set,{});
    if (clear)
    {
        cmd.bindPipeline(vk::PipelineBindPoint::eCompute,*clear);
        cmd.dispatch(1,1,1);
        cmd.pipelineBarrier(Stage::eComputeShader,Stage::eComputeShader,{},
            vk::MemoryBarrier(Access::eShaderWrite,Access::eShaderRead|Access::eShaderWrite),{},{});
    }
    cmd.bindPipeline(vk::PipelineBindPoint::eCompute,*prepare);
    cmd.dispatch(2,2,1);
    if (search)
    {
        cmd.pipelineBarrier(Stage::eComputeShader,Stage::eComputeShader|Stage::eDrawIndirect,{},
            vk::MemoryBarrier(Access::eShaderWrite,Access::eShaderRead|Access::eShaderWrite|Access::eIndirectCommandRead),{},{});
        cmd.bindPipeline(vk::PipelineBindPoint::eCompute,*search);
        cmd.dispatchIndirect(*buffer,page*16);
    }
    cmd.pipelineBarrier(Stage::eComputeShader,Stage::eComputeShader,{},vk::MemoryBarrier(Access::eShaderWrite,Access::eShaderRead),{},{});
    cmd.bindPipeline(vk::PipelineBindPoint::eCompute,*diagnostic);
    cmd.dispatch(2,2,1);
    cmd.pipelineBarrier(Stage::eComputeShader,Stage::eTransfer,{},vk::MemoryBarrier(Access::eShaderWrite,Access::eTransferRead),{},{});
    for (unsigned i=9; i<14; ++i) cmd.copyImageToBuffer(*images[i],general,*buffer,region(i));
    cmd.pipelineBarrier(Stage::eTransfer,Stage::eHost,{},vk::MemoryBarrier(Access::eTransferWrite,Access::eHostRead),{},{});
    cmd.end();

    auto ptr = static_cast<unsigned char*>(device->mapMemory(*memory[14],0,15*page));
    std::memset(ptr,0,15*page);
    auto pixel = [&](unsigned i, unsigned x, unsigned y) {
        return reinterpret_cast<float*>(ptr+page*i)+channels[i]*(x+size*y);
    };
    struct Constants {
        uint32_t width=size, height=size, displayX=size, displayY=size;
        uint32_t features=InputTransparency|InputColorMask|OutputMasks|OutputLighting|InputRepair|
            InputFlowHistory|OutputFlow|InputMotionDebug, padding=0;
        float offset[2]={.5f,.5f}, old[2]{}, scale[2]={1,1};
        uint32_t previous[2]={size,size};
        float depth[2]={1,0}, camera[12]={1,0,0,0, 0,1,0,0, 0,0,0,1};
        MotionWindow bounds{0,0,size,size};
        float unused[12]{};
    } constants;
    static_assert(sizeof(Constants)==176);
    auto light = [](float brightness) {
        return static_cast<float>(std::bit_cast<_Float16>(uint16_t(PackCasterLight(0,brightness))));
    };
    for (unsigned y=0; y<size; ++y)
        for (unsigned x=0; x<size; ++x) {
            pixel(1,x,y)[0]=.5f;
            pixel(7,x,y)[0]=light(0);
            pixel(7,x,y)[1]=.5f;
        }
    for (unsigned y : {2,6,10,14}) {
        for (unsigned c=0; c<3; ++c) pixel(0,5,y)[c]=1;
        pixel(7,7,y)[0]=light(7.f/11.f);
    }
    pixel(0,5,6)[3]=.5f;           // valid host motion, no search
    pixel(7,5,10)[1]=.25f;         // disocclusion
    pixel(2,5,14)[0]=2.f/size;     // already tracks the correct texel
    auto queue=device->getQueue(family,0);
    auto run = [&] {
        std::memcpy(ptr+page*14,&constants,sizeof(constants));
        queue.submit(vk::SubmitInfo({}, {}, cmd),{});
        queue.waitIdle();
    };
    auto expect = [&](unsigned i,unsigned y,unsigned c,float want) {
        float value=pixel(i,5,y)[c];
        if (!(std::abs(value-want)<.001f)) {
            std::cerr << "slot " << i << " row " << y << " component " << c << ": " << value << " expected " << want << '\n';
            throw std::runtime_error("motion check");
        }
    };
    run();
    expect(9,2,0,2.f/size); expect(12,2,0,1); expect(12,2,1,0);
    expect(9,6,0,0); expect(12,6,0,1); expect(12,6,1,1);
    expect(9,10,0,0); expect(12,10,2,.2f);
    expect(9,14,0,2.f/size); expect(12,14,0,0); expect(12,14,1,0);
    expect(10,2,0,.2f); expect(10,6,0,.8f);
    constants.features &= ~InputRepair;
    run();
    expect(9,2,0,0); expect(12,2,1,1);
    constants.features |= InputRepair;
    constants.features &= ~InputFlowHistory;
    run();
    expect(9,2,0,0); expect(12,2,2,.2f);
    constants.features = 0;
    run();
    expect(12,2,0,1); expect(12,2,1,1); expect(12,2,2,1);
    device->unmapMemory(*memory[14]);
    std::cout << gpu.getProperties().deviceName.data() << " passed motion and history checks\n";
}

int main(int argc, char** argv)
{
    if (argc!=3 && argc!=5) return 1;
    auto instance = vk::createInstanceUnique(vk::InstanceCreateInfo{});
    unsigned tested=0;
    for (auto gpu : instance->enumeratePhysicalDevices()) {
        if (!gpu.getFeatures().shaderStorageImageExtendedFormats) continue;
        auto props=gpu.getQueueFamilyProperties();
        for (unsigned i=0; i<props.size(); ++i)
            if (props[i].queueFlags & vk::QueueFlagBits::eCompute) {
                check(gpu,i,argv);
                ++tested;
                break;
            }
    }
    return tested ? 0 : 1;
}
