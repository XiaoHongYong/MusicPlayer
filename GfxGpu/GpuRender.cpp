#include "GpuRender.h"
#include "GpuCanvas.h"
#include "GpuNative.h"
#include "../ImageLib/RawImageData.h"
#include "../Utils/Utils.h"
#include "../Utils/Profile.h"
#include "../Utils/LogAlias.h"

extern CProfile g_profile;

#ifdef WITH_BGFX
#include <bgfx/bgfx.h>
#include <bx/math.h>
#endif

#define SZ_SECT_UI_GPU "MusicPlayer"

namespace {

bool s_inited = false;
bool s_active = false;
bool s_initFailed = false;
WindowHandle s_mainHandle = 0;

} // namespace

namespace GpuRender {

bool isCompiled() {
#ifdef WITH_BGFX
    return true;
#else
    return false;
#endif
}

bool isEnabledPreference() {
    return g_profile.getBool(SZ_SECT_UI_GPU, "GpuRender", true);
}

void setEnabledPreference(bool enabled) {
    g_profile.writeBool(SZ_SECT_UI_GPU, "GpuRender", enabled);
    if (enabled) {
        s_initFailed = false;
    }
}

void *nativeDrawable(WindowHandle windowHandle) {
    return gpuNativeDrawable(windowHandle);
}

bool isActive() {
    return s_active;
}

bool ensureInit(WindowHandle windowHandle, int physWidth, int physHeight) {
#ifdef WITH_BGFX
    if (s_active) {
        return true;
    }
    if (s_initFailed || !isEnabledPreference()) {
        return false;
    }
    if (!windowHandle || physWidth <= 0 || physHeight <= 0) {
        return false;
    }

    void *nwh = gpuNativeDrawable(windowHandle);
    if (!nwh) {
        ERR_LOG0("GPU render: native drawable not found, fallback to CPU");
        s_initFailed = true;
        return false;
    }

    bgfx::Init init;
    init.type = bgfx::RendererType::Count;
    init.fallback = true;
    init.swapChain.nwh = nwh;
    init.swapChain.width = (uint32_t)physWidth;
    init.swapChain.height = (uint32_t)physHeight;
    init.swapChain.flags = BGFX_SWAP_CHAIN_HIDPI | BGFX_SWAP_CHAIN_TRANSPARENT_BACKBUFFER;
    init.swapChain.formatDepthStencil = bgfx::TextureFormat::Count;
    init.reset = BGFX_RESET_NONE;

    if (!bgfx::init(init)) {
        ERR_LOG0("GPU render: bgfx init failed, fallback to CPU");
        s_initFailed = true;
        return false;
    }

    const bgfx::Caps *caps = bgfx::getCaps();
    if (!caps || caps->rendererType == bgfx::RendererType::Noop) {
        ERR_LOG0("GPU render: no usable renderer, fallback to CPU");
        bgfx::shutdown();
        s_initFailed = true;
        return false;
    }

    s_inited = true;
    s_active = true;
    s_mainHandle = windowHandle;
    setRawImageFreeHook([](RawImageData *image) { GpuRender::releaseImageTexture(image); });
    DBG_LOG1("GPU render enabled, renderer=%d", (int)caps->rendererType);
    return true;
#else
    (void)windowHandle;
    (void)physWidth;
    (void)physHeight;
    return false;
#endif
}

void shutdown() {
#ifdef WITH_BGFX
    setRawImageFreeHook(nullptr);
    if (s_inited) {
        // 必须在 bgfx::shutdown 前释放共享 program，并清掉 s_programReady。
        gpuCanvasResetShared();
        bgfx::shutdown();
    }
#endif
    s_inited = false;
    s_active = false;
    s_mainHandle = 0;
}

void releaseImageTexture(RawImageData *image) {
#ifdef WITH_BGFX
    if (!image) {
        return;
    }
    // 临时图（如每帧旋转封面）释放时必须立刻丢掉 GPU 纹理，否则会泄漏并越用越卡。
    gpuCanvasReleaseImage(image);
#else
    (void)image;
#endif
}

WindowHandle mainHandle() {
    return s_mainHandle;
}

} // namespace GpuRender
