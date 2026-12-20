#include "GpuCanvas.h"
#include "GpuRender.h"
#include "GpuNative.h"
#include "GpuShadersGenerated.h"
#include "../GfxRaw/RawGraph.h"
#include "../Utils/Utils.h"
#include "../Utils/LogAlias.h"

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <unordered_map>
#include <vector>

#ifdef WITH_BGFX
#include <bgfx/bgfx.h>
#include <bx/math.h>
#endif

#ifdef WITH_BGFX

namespace {

const bgfx::ViewId kViewBlit = 253;
const bgfx::ViewId kViewPresent = 254;
const bgfx::ViewId kViewMaxDraw = 248;

struct UiVertex {
    float x, y, z;
    float u, v;
    float u1, v1;
    uint32_t abgr;
};

struct CachedTexture {
    bgfx::TextureHandle handle = BGFX_INVALID_HANDLE;
    uint16_t width = 0;
    uint16_t height = 0;
    uint32_t serial = 0;
};

std::vector<GpuCanvas *> s_liveCanvases;

bgfx::VertexLayout s_layout;
bgfx::ProgramHandle s_program = BGFX_INVALID_HANDLE;
bgfx::UniformHandle s_texColor = BGFX_INVALID_HANDLE;
bgfx::UniformHandle s_texMask = BGFX_INVALID_HANDLE;
bgfx::UniformHandle s_texPat2 = BGFX_INVALID_HANDLE;
bgfx::UniformHandle s_texDest = BGFX_INVALID_HANDLE;
bgfx::UniformHandle s_uiParams = BGFX_INVALID_HANDLE;
bgfx::UniformHandle s_uiParams2 = BGFX_INVALID_HANDLE;
bgfx::UniformHandle s_uiParams3 = BGFX_INVALID_HANDLE;
bgfx::UniformHandle s_uiParams4 = BGFX_INVALID_HANDLE;
bgfx::TextureHandle s_whiteTex = BGFX_INVALID_HANDLE;
bool s_programReady = false;
bool s_programFailed = false;
bool s_layoutReady = false;

UiVertex makeVert(float x, float y, float u, float v, float u1, float v1, uint32_t abgr) {
    UiVertex vert;
    vert.x = x;
    vert.y = y;
    vert.z = 0;
    vert.u = u;
    vert.v = v;
    vert.u1 = u1;
    vert.v1 = v1;
    vert.abgr = abgr;
    return vert;
}

uint32_t packAbgr(const CColor &clr, int opacity) {
    int a = clr.a() * opacity / 255;
    int r = clr.r() * a / 255;
    int g = clr.g() * a / 255;
    int b = clr.b() * a / 255;
    return (uint32_t(a) << 24) | (uint32_t(b) << 16) | (uint32_t(g) << 8) | uint32_t(r);
}

uint32_t packUnpremul(const CColor &clr) {
    return (uint32_t(clr.a()) << 24) | (uint32_t(clr.b()) << 16) | (uint32_t(clr.g()) << 8) | uint32_t(clr.r());
}

bgfx::TextureFormat::Enum canvasFormat() {
#ifdef _WIN32
    return bgfx::TextureFormat::BGRA8;
#else
    return bgfx::TextureFormat::RGBA8;
#endif
}

const bgfx::Memory *shaderMem(const uint8_t *data, uint32_t size) {
    if (!data || size == 0) {
        return nullptr;
    }
    return bgfx::copy(data, size);
}

bool loadProgram() {
    if (s_programReady) {
        if (GpuRender::isActive() && bgfx::isValid(s_program) && bgfx::isValid(s_whiteTex)) {
            return true;
        }
        gpuCanvasResetShared();
    }
    if (s_programFailed) {
        return false;
    }

    const bgfx::Memory *vsMem = nullptr;
    const bgfx::Memory *fsMem = nullptr;
    switch (bgfx::getRendererType()) {
#if defined(kGpuShader_vs_ui_mtl_size)
    case bgfx::RendererType::Metal:
        vsMem = shaderMem(kGpuShader_vs_ui_mtl, kGpuShader_vs_ui_mtl_size);
        fsMem = shaderMem(kGpuShader_fs_ui_mtl, kGpuShader_fs_ui_mtl_size);
        break;
#endif
#if defined(kGpuShader_vs_ui_glsl_size)
    case bgfx::RendererType::OpenGL:
        vsMem = shaderMem(kGpuShader_vs_ui_glsl, kGpuShader_vs_ui_glsl_size);
        fsMem = shaderMem(kGpuShader_fs_ui_glsl, kGpuShader_fs_ui_glsl_size);
        break;
#endif
#if defined(kGpuShader_vs_ui_spv_size)
    case bgfx::RendererType::Vulkan:
        vsMem = shaderMem(kGpuShader_vs_ui_spv, kGpuShader_vs_ui_spv_size);
        fsMem = shaderMem(kGpuShader_fs_ui_spv, kGpuShader_fs_ui_spv_size);
        break;
#endif
#if defined(kGpuShader_vs_ui_essl_size)
    case bgfx::RendererType::OpenGLES:
        vsMem = shaderMem(kGpuShader_vs_ui_essl, kGpuShader_vs_ui_essl_size);
        fsMem = shaderMem(kGpuShader_fs_ui_essl, kGpuShader_fs_ui_essl_size);
        break;
#endif
#if defined(kGpuShader_vs_ui_dx11_size)
    case bgfx::RendererType::Direct3D11:
        vsMem = shaderMem(kGpuShader_vs_ui_dx11, kGpuShader_vs_ui_dx11_size);
        fsMem = shaderMem(kGpuShader_fs_ui_dx11, kGpuShader_fs_ui_dx11_size);
        break;
#endif
#if defined(kGpuShader_vs_ui_dxil_size)
    case bgfx::RendererType::Direct3D12:
        vsMem = shaderMem(kGpuShader_vs_ui_dxil, kGpuShader_vs_ui_dxil_size);
        fsMem = shaderMem(kGpuShader_fs_ui_dxil, kGpuShader_fs_ui_dxil_size);
        break;
#elif defined(kGpuShader_vs_ui_dx11_size)
    case bgfx::RendererType::Direct3D12:
        vsMem = shaderMem(kGpuShader_vs_ui_dx11, kGpuShader_vs_ui_dx11_size);
        fsMem = shaderMem(kGpuShader_fs_ui_dx11, kGpuShader_fs_ui_dx11_size);
        break;
#endif
    default:
        break;
    }

    if (!vsMem || !fsMem) {
        ERR_LOG0("GPU render: UI shaders missing, fallback to CPU");
        s_programFailed = true;
        return false;
    }

    bgfx::ShaderHandle vs = bgfx::createShader(vsMem);
    bgfx::ShaderHandle fs = bgfx::createShader(fsMem);
    if (!bgfx::isValid(vs) || !bgfx::isValid(fs)) {
        ERR_LOG0("GPU render: createShader failed, fallback to CPU");
        s_programFailed = true;
        return false;
    }
    s_program = bgfx::createProgram(vs, fs, true);
    s_texColor = bgfx::createUniform("s_texColor", bgfx::UniformType::Sampler);
    s_texMask = bgfx::createUniform("s_texMask", bgfx::UniformType::Sampler);
    s_texPat2 = bgfx::createUniform("s_texPat2", bgfx::UniformType::Sampler);
    s_texDest = bgfx::createUniform("s_texDest", bgfx::UniformType::Sampler);
    s_uiParams = bgfx::createUniform("u_uiParams", bgfx::UniformType::Vec4);
    s_uiParams2 = bgfx::createUniform("u_uiParams2", bgfx::UniformType::Vec4);
    s_uiParams3 = bgfx::createUniform("u_uiParams3", bgfx::UniformType::Vec4);
    s_uiParams4 = bgfx::createUniform("u_uiParams4", bgfx::UniformType::Vec4);
    uint32_t white = 0xffffffff;
    s_whiteTex = bgfx::createTexture2D(1, 1, false, 1, canvasFormat(),
        BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT,
        bgfx::copy(&white, 4));
    s_programReady = bgfx::isValid(s_program) && bgfx::isValid(s_whiteTex);
    s_programFailed = !s_programReady;
    if (!s_programReady) {
        ERR_LOG0("GPU render: createProgram failed, fallback to CPU");
    }
    return s_programReady;
}

void ensureLayout() {
    if (s_layoutReady) {
        return;
    }
    s_layout.begin()
        .add(bgfx::Attrib::Position, 3, bgfx::AttribType::Float)
        .add(bgfx::Attrib::TexCoord0, 2, bgfx::AttribType::Float)
        .add(bgfx::Attrib::TexCoord1, 2, bgfx::AttribType::Float)
        .add(bgfx::Attrib::Color0, 4, bgfx::AttribType::Uint8, true)
        .end();
    s_layoutReady = true;
}

void setOrtho(bgfx::ViewId view, int width, int height) {
    float viewMtx[16];
    bx::mtxIdentity(viewMtx);
    float proj[16];
    bx::mtxOrtho(proj, 0.0f, float(width), float(height), 0.0f, 0.0f, 100.0f, 0.0f,
        bgfx::getCaps()->homogeneousDepth);
    bgfx::setViewTransform(view, viewMtx, proj);
    bgfx::setViewRect(view, 0, 0, uint16_t(width), uint16_t(height));
}

void setUiUniforms(float mode, float opacity, float extra, float effect,
    float canvasW, float canvasH, float patW, float patH,
    float destX, float destY, float patStartY,
    float pat2W, float pat2H, float alpha1, float alpha2) {
    float p[4] = { mode, opacity, extra, effect };
    float p2[4] = { canvasW, canvasH, patW, patH };
    float p3[4] = { destX, destY, 0.f, patStartY };
    float p4[4] = { pat2W, pat2H, alpha1, alpha2 };
    bgfx::setUniform(s_uiParams, p);
    bgfx::setUniform(s_uiParams2, p2);
    bgfx::setUniform(s_uiParams3, p3);
    bgfx::setUniform(s_uiParams4, p4);
}

void copyImageTopDown(const RawImageData *image, std::vector<uint8_t> &out) {
    const int w = image->width;
    const int h = image->height;
    out.resize((size_t)w * h * 4);
    if (image->bitCount == 32) {
        for (int y = 0; y < h; y++) {
            memcpy(out.data() + (size_t)y * w * 4, image->rowPtr(y), (size_t)w * 4);
        }
        return;
    }
    for (int y = 0; y < h; y++) {
        const uint8_t *src = image->rowPtr(y);
        uint8_t *dst = out.data() + (size_t)y * w * 4;
        for (int x = 0; x < w; x++) {
            dst[x * 4 + 0] = src[x * 3 + 0];
            dst[x * 4 + 1] = src[x * 3 + 1];
            dst[x * 4 + 2] = src[x * 3 + 2];
            dst[x * 4 + 3] = 255;
        }
    }
}

bool copyImageRegion(const RawImageData *image, int x, int y, int w, int h, std::vector<uint8_t> &out) {
    if (!image || w <= 0 || h <= 0 || image->bitCount != 32) {
        return false;
    }
    if (x < 0) {
        w += x;
        x = 0;
    }
    if (y < 0) {
        h += y;
        y = 0;
    }
    if (x + w > image->width) {
        w = image->width - x;
    }
    if (y + h > image->height) {
        h = image->height - y;
    }
    if (w <= 0 || h <= 0) {
        return false;
    }
    const size_t bytes = (size_t)w * h * 4;
    if (out.size() != bytes) {
        out.resize(bytes);
    }
    for (int row = 0; row < h; row++) {
        memcpy(out.data() + (size_t)row * w * 4, image->rowPtr(y + row) + x * 4, (size_t)w * 4);
    }
    return true;
}

void waitUntilFrame(uint32_t readyAt) {
    for (int i = 0; i < 8 && bgfx::frame() < readyAt; i++) {
    }
}

uint64_t blendState(BlendPixMode bpm) {
    uint64_t state = BGFX_STATE_WRITE_RGB | BGFX_STATE_WRITE_A | BGFX_STATE_MSAA;
    if (bpm & BPM_OP_COPY) {
        return state;
    }
    if (bpm & BPM_OP_MULTIPLY) {
        return state | BGFX_STATE_BLEND_MULTIPLY;
    }
    return state | BGFX_STATE_BLEND_FUNC(BGFX_STATE_BLEND_ONE, BGFX_STATE_BLEND_INV_SRC_ALPHA);
}

uint64_t copyState() {
    return BGFX_STATE_WRITE_RGB | BGFX_STATE_WRITE_A;
}

uint64_t glyphBlendState(bool writeAlpha) {
    uint64_t state = BGFX_STATE_WRITE_RGB | BGFX_STATE_MSAA
        | BGFX_STATE_BLEND_FUNC(BGFX_STATE_BLEND_ONE, BGFX_STATE_BLEND_INV_SRC_ALPHA);
    if (writeAlpha) {
        state |= BGFX_STATE_WRITE_A;
    }
    return state;
}

} // namespace

struct GpuCanvas::Impl {
    bgfx::FrameBufferHandle swapChain = BGFX_INVALID_HANDLE;
    bgfx::TextureHandle rtColor = BGFX_INVALID_HANDLE;
    bgfx::FrameBufferHandle rtFb = BGFX_INVALID_HANDLE;
    bgfx::TextureHandle readbackTex = BGFX_INVALID_HANDLE;
    bgfx::TextureHandle sampleTex = BGFX_INVALID_HANDLE;
    bool isMainWindow = false;
    bgfx::ViewId drawView = 0;
    std::unordered_map<const RawImageData *, CachedTexture> textures;
    std::unordered_map<const uint8_t *, CachedTexture> glyphs;
    UiVertex *colorBatch = nullptr;
    int colorBatchCount = 0;
    int colorBatchCap = 0;
    uint64_t colorBatchState = 0;
    std::vector<uint8_t> uploadScratch;
};

void gpuCanvasResetShared() {
    if (GpuRender::isActive()) {
        if (bgfx::isValid(s_program)) {
            bgfx::destroy(s_program);
        }
        if (bgfx::isValid(s_texColor)) {
            bgfx::destroy(s_texColor);
        }
        if (bgfx::isValid(s_texMask)) {
            bgfx::destroy(s_texMask);
        }
        if (bgfx::isValid(s_texPat2)) {
            bgfx::destroy(s_texPat2);
        }
        if (bgfx::isValid(s_texDest)) {
            bgfx::destroy(s_texDest);
        }
        if (bgfx::isValid(s_uiParams)) {
            bgfx::destroy(s_uiParams);
        }
        if (bgfx::isValid(s_uiParams2)) {
            bgfx::destroy(s_uiParams2);
        }
        if (bgfx::isValid(s_uiParams3)) {
            bgfx::destroy(s_uiParams3);
        }
        if (bgfx::isValid(s_uiParams4)) {
            bgfx::destroy(s_uiParams4);
        }
        if (bgfx::isValid(s_whiteTex)) {
            bgfx::destroy(s_whiteTex);
        }
    }
    s_program = BGFX_INVALID_HANDLE;
    s_texColor = BGFX_INVALID_HANDLE;
    s_texMask = BGFX_INVALID_HANDLE;
    s_texPat2 = BGFX_INVALID_HANDLE;
    s_texDest = BGFX_INVALID_HANDLE;
    s_uiParams = BGFX_INVALID_HANDLE;
    s_uiParams2 = BGFX_INVALID_HANDLE;
    s_uiParams3 = BGFX_INVALID_HANDLE;
    s_uiParams4 = BGFX_INVALID_HANDLE;
    s_whiteTex = BGFX_INVALID_HANDLE;
    s_programReady = false;
    s_programFailed = false;
}

void gpuCanvasReleaseImage(RawImageData *image) {
    if (!image) {
        return;
    }
    for (GpuCanvas *canvas : s_liveCanvases) {
        if (canvas) {
            canvas->releaseImage(image);
        }
    }
}

void gpuCanvasReleaseGlyphBitmap(const uint8_t *bitmap) {
    if (!bitmap) {
        return;
    }
    for (GpuCanvas *canvas : s_liveCanvases) {
        if (canvas) {
            canvas->releaseGlyphBitmap(bitmap);
        }
    }
}

GpuCanvas::GpuCanvas() {
    m_impl = new Impl();
}

GpuCanvas::~GpuCanvas() {
    destroy();
    delete m_impl;
    m_impl = nullptr;
}

bool GpuCanvas::createTargets() {
    destroyTargets();
    const uint64_t rtFlags = BGFX_TEXTURE_RT | BGFX_TEXTURE_BLIT_DST
        | BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    m_impl->rtColor = bgfx::createTexture2D(uint16_t(m_width), uint16_t(m_height), false, 1,
        canvasFormat(), rtFlags);
    m_impl->rtFb = bgfx::createFrameBuffer(1, &m_impl->rtColor, false);
    m_impl->readbackTex = bgfx::createTexture2D(uint16_t(m_width), uint16_t(m_height), false, 1,
        canvasFormat(), BGFX_TEXTURE_BLIT_DST | BGFX_TEXTURE_READ_BACK | BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP);
    m_impl->sampleTex = bgfx::createTexture2D(uint16_t(m_width), uint16_t(m_height), false, 1,
        canvasFormat(), BGFX_TEXTURE_BLIT_DST
            | BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT);
    return bgfx::isValid(m_impl->rtColor) && bgfx::isValid(m_impl->rtFb)
        && bgfx::isValid(m_impl->readbackTex) && bgfx::isValid(m_impl->sampleTex);
}

void GpuCanvas::destroyTargets() {
    if (!m_impl) {
        return;
    }
    if (bgfx::isValid(m_impl->rtFb)) {
        bgfx::destroy(m_impl->rtFb);
        m_impl->rtFb = BGFX_INVALID_HANDLE;
    }
    if (bgfx::isValid(m_impl->rtColor)) {
        bgfx::destroy(m_impl->rtColor);
        m_impl->rtColor = BGFX_INVALID_HANDLE;
    }
    if (bgfx::isValid(m_impl->readbackTex)) {
        bgfx::destroy(m_impl->readbackTex);
        m_impl->readbackTex = BGFX_INVALID_HANDLE;
    }
    if (bgfx::isValid(m_impl->sampleTex)) {
        bgfx::destroy(m_impl->sampleTex);
        m_impl->sampleTex = BGFX_INVALID_HANDLE;
    }
    for (auto &kv : m_impl->textures) {
        if (bgfx::isValid(kv.second.handle)) {
            bgfx::destroy(kv.second.handle);
        }
    }
    m_impl->textures.clear();
    for (auto &kv : m_impl->glyphs) {
        if (bgfx::isValid(kv.second.handle)) {
            bgfx::destroy(kv.second.handle);
        }
    }
    m_impl->glyphs.clear();
}

bool GpuCanvas::create(WindowHandle windowHandle, int physWidth, int physHeight) {
    destroy();
    if (std::find(s_liveCanvases.begin(), s_liveCanvases.end(), this) == s_liveCanvases.end()) {
        s_liveCanvases.push_back(this);
    }
    m_windowHandle = windowHandle;
    m_width = physWidth;
    m_height = physHeight;
    m_clip[0] = 0;
    m_clip[1] = 0;
    m_clip[2] = physWidth;
    m_clip[3] = physHeight;
    m_paintStarted = false;

    if (!GpuRender::ensureInit(windowHandle, physWidth, physHeight) || !loadProgram()) {
        return false;
    }
    ensureLayout();

    m_native = gpuNativeDrawable(windowHandle);
    m_impl->isMainWindow = (GpuRender::mainHandle() == windowHandle);
    if (m_impl->colorBatchCap < 18000) {
        UiVertex *grown = (UiVertex *)realloc(m_impl->colorBatch, sizeof(UiVertex) * 18000);
        if (grown) {
            m_impl->colorBatch = grown;
            m_impl->colorBatchCap = 18000;
        }
    }
    if (m_impl->isMainWindow) {
        bgfx::SwapChain sc;
        sc.nwh = m_native;
        sc.width = (uint32_t)physWidth;
        sc.height = (uint32_t)physHeight;
        sc.flags = BGFX_SWAP_CHAIN_HIDPI | BGFX_SWAP_CHAIN_TRANSPARENT_BACKBUFFER;
        sc.formatDepthStencil = bgfx::TextureFormat::Count;
        bgfx::reset(BGFX_RESET_NONE, &sc);
    } else {
        const bgfx::Caps *caps = bgfx::getCaps();
        if (!caps || !(caps->supported & BGFX_CAPS_SWAP_CHAIN) || !m_native) {
            ERR_LOG0("GPU render: extra window swap chain unsupported, fallback to CPU");
            return false;
        }
        bgfx::SwapChain sc;
        sc.nwh = m_native;
        sc.width = (uint32_t)physWidth;
        sc.height = (uint32_t)physHeight;
        sc.flags = BGFX_SWAP_CHAIN_HIDPI | BGFX_SWAP_CHAIN_TRANSPARENT_BACKBUFFER;
        sc.formatDepthStencil = bgfx::TextureFormat::Count;
        m_impl->swapChain = bgfx::createFrameBuffer(sc);
        if (!bgfx::isValid(m_impl->swapChain)) {
            ERR_LOG0("GPU render: create window swap chain failed, fallback to CPU");
            return false;
        }
    }

    if (!createTargets()) {
        ERR_LOG0("GPU render: create canvas targets failed, fallback to CPU");
        return false;
    }
    beginPaint();
    bgfx::setViewClear(m_impl->drawView, BGFX_CLEAR_COLOR, 0x00000000);
    bgfx::touch(m_impl->drawView);
    return true;
}

void GpuCanvas::appendColorTris(const void *verts, int count, uint64_t state) {
    if (!m_impl || !verts || count < 3) {
        return;
    }
    const UiVertex *src = static_cast<const UiVertex *>(verts);
    if (m_impl->colorBatchCount > 0 && m_impl->colorBatchState != state) {
        flushColorBatch();
    }
    if (m_impl->colorBatchCount + count > 18000) {
        flushColorBatch();
    }
    const int need = m_impl->colorBatchCount + count;
    if (need > m_impl->colorBatchCap) {
        int cap = std::max(18000, m_impl->colorBatchCap * 2);
        if (cap < need) {
            cap = need;
        }
        UiVertex *grown = (UiVertex *)realloc(m_impl->colorBatch, sizeof(UiVertex) * (size_t)cap);
        if (!grown) {
            return;
        }
        m_impl->colorBatch = grown;
        m_impl->colorBatchCap = cap;
    }
    memcpy(m_impl->colorBatch + m_impl->colorBatchCount, src, sizeof(UiVertex) * (size_t)count);
    m_impl->colorBatchCount += count;
    m_impl->colorBatchState = state;
}

void GpuCanvas::flushColorBatch() {
    if (!m_impl || m_impl->colorBatchCount <= 0) {
        return;
    }
    bindDrawView();
    int offset = 0;
    const int total = m_impl->colorBatchCount;
    while (offset < total) {
        uint32_t avail = bgfx::getAvailTransientVertexBuffer(uint32_t(total - offset), s_layout);
        uint32_t n = std::min(avail, uint32_t(total - offset));
        n -= n % 3;
        if (n < 3) {
            break;
        }
        bgfx::TransientVertexBuffer tvb;
        bgfx::allocTransientVertexBuffer(&tvb, n, s_layout);
        memcpy(tvb.data, m_impl->colorBatch + offset, sizeof(UiVertex) * n);
        setUiUniforms(0.f, 1.f, 1.f, 0.f, float(m_width), float(m_height), 1.f, 1.f, 0.f, 0.f, 0.f, 1.f, 1.f, 1.f, 1.f);
        bgfx::setVertexBuffer(0, &tvb);
        bgfx::setState(m_impl->colorBatchState);
        bgfx::submit(m_impl->drawView, s_program);
        offset += n;
    }
    m_impl->colorBatchCount = 0;
}

void GpuCanvas::destroy() {
    if (m_impl) {
        m_impl->colorBatchCount = 0;
        free(m_impl->colorBatch);
        m_impl->colorBatch = nullptr;
        m_impl->colorBatchCap = 0;
    }
    s_liveCanvases.erase(std::remove(s_liveCanvases.begin(), s_liveCanvases.end(), this), s_liveCanvases.end());
    if (m_scratch) {
        delete m_scratch;
        m_scratch = nullptr;
    }
    if (GpuRender::isActive() && m_impl) {
        destroyTargets();
        if (bgfx::isValid(m_impl->swapChain)) {
            bgfx::destroy(m_impl->swapChain);
            m_impl->swapChain = BGFX_INVALID_HANDLE;
        }
    }
    m_width = m_height = 0;
    m_native = nullptr;
    m_paintStarted = false;
}

bool GpuCanvas::resize(int physWidth, int physHeight) {
    flushColorBatch();
    if (physWidth == m_width && physHeight == m_height) {
        return true;
    }
    m_width = physWidth;
    m_height = physHeight;
    if (m_impl->isMainWindow) {
        bgfx::SwapChain sc;
        sc.nwh = m_native;
        sc.width = (uint32_t)physWidth;
        sc.height = (uint32_t)physHeight;
        sc.flags = BGFX_SWAP_CHAIN_HIDPI | BGFX_SWAP_CHAIN_TRANSPARENT_BACKBUFFER;
        sc.formatDepthStencil = bgfx::TextureFormat::Count;
        bgfx::reset(BGFX_RESET_NONE, &sc);
    } else if (bgfx::isValid(m_impl->swapChain)) {
        bgfx::SwapChain sc;
        sc.nwh = m_native;
        sc.width = (uint32_t)physWidth;
        sc.height = (uint32_t)physHeight;
        sc.flags = BGFX_SWAP_CHAIN_HIDPI | BGFX_SWAP_CHAIN_TRANSPARENT_BACKBUFFER;
        bgfx::updateSwapChain(m_impl->swapChain, sc);
    }
    return createTargets();
}

void GpuCanvas::bindDrawView() {
    bgfx::setViewFrameBuffer(m_impl->drawView, m_impl->rtFb);
    bgfx::setViewMode(m_impl->drawView, bgfx::ViewMode::Sequential);
    bgfx::setViewClear(m_impl->drawView, BGFX_CLEAR_NONE);
    setOrtho(m_impl->drawView, m_width, m_height);
    bgfx::setScissor(uint16_t(m_clip[0]), uint16_t(m_clip[1]),
        uint16_t(std::max(0, m_clip[2] - m_clip[0])),
        uint16_t(std::max(0, m_clip[3] - m_clip[1])));
}

void GpuCanvas::beginPaint() {
    flushColorBatch();
    m_paintStarted = true;
    m_impl->drawView = 0;
    bindDrawView();
    bgfx::touch(m_impl->drawView);
}

void GpuCanvas::setClip(int x, int y, int xMax, int yMax) {
    int nx0 = std::max(0, x);
    int ny0 = std::max(0, y);
    int nx1 = std::min(m_width, xMax);
    int ny1 = std::min(m_height, yMax);
    if (nx0 != m_clip[0] || ny0 != m_clip[1] || nx1 != m_clip[2] || ny1 != m_clip[3]) {
        flushColorBatch();
    }
    m_clip[0] = nx0;
    m_clip[1] = ny0;
    m_clip[2] = nx1;
    m_clip[3] = ny1;
}

void GpuCanvas::releaseImage(const RawImageData *image) {
    if (!m_impl || !image) {
        return;
    }
    auto it = m_impl->textures.find(image);
    if (it == m_impl->textures.end()) {
        return;
    }
    if (bgfx::isValid(it->second.handle)) {
        bgfx::destroy(it->second.handle);
    }
    m_impl->textures.erase(it);
}

void GpuCanvas::releaseGlyphBitmap(const uint8_t *bitmap) {
    if (!m_impl || !bitmap) {
        return;
    }
    auto it = m_impl->glyphs.find(bitmap);
    if (it == m_impl->glyphs.end()) {
        return;
    }
    if (bgfx::isValid(it->second.handle)) {
        bgfx::destroy(it->second.handle);
    }
    m_impl->glyphs.erase(it);
}

bool GpuCanvas::ensureImageTexture(RawImageData *image) {
    if (!image || image->width <= 0 || image->height <= 0) {
        return false;
    }
    if (image->bitCount != 32 && image->bitCount != 24) {
        return false;
    }
    CachedTexture &cached = m_impl->textures[image];
    const bool sizeChanged = cached.width != image->width || cached.height != image->height;
    if (!bgfx::isValid(cached.handle) || sizeChanged) {
        if (bgfx::isValid(cached.handle)) {
            bgfx::destroy(cached.handle);
        }
        cached.handle = bgfx::createTexture2D(image->width, image->height, false, 1, canvasFormat(),
            BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT);
        cached.width = image->width;
        cached.height = image->height;
        cached.serial = 0;
    }
    if (!bgfx::isValid(cached.handle)) {
        return false;
    }
    const bool needUpload = image->gpuDynamic || cached.serial != image->serial || image->bitCount == 24;
    if (needUpload && !image->gpuDynamic) {
        copyImageTopDown(image, m_impl->uploadScratch);
        const bgfx::Memory *mem = bgfx::copy(m_impl->uploadScratch.data(), (uint32_t)m_impl->uploadScratch.size());
        bgfx::updateTexture2D(cached.handle, 0, 0, 0, 0, image->width, image->height, mem,
            uint16_t(image->width * 4));
        cached.serial = image->serial;
    }
    return true;
}

bool GpuCanvas::ensureGlyphTexture(const uint8_t *bitmap, int bmpW, int bmpH, int stride) {
    if (!bitmap || bmpW <= 0 || bmpH <= 0) {
        return false;
    }
    CachedTexture &cached = m_impl->glyphs[bitmap];
    if (bgfx::isValid(cached.handle) && cached.width == bmpW && cached.height == bmpH) {
        return true;
    }
    if (bgfx::isValid(cached.handle)) {
        bgfx::destroy(cached.handle);
    }
    std::vector<uint8_t> pixels((size_t)bmpW * bmpH * 4);
    for (int y = 0; y < bmpH; y++) {
        memcpy(pixels.data() + (size_t)y * bmpW * 4, bitmap + y * stride, (size_t)bmpW * 4);
    }
    cached.handle = bgfx::createTexture2D(uint16_t(bmpW), uint16_t(bmpH), false, 1, canvasFormat(),
        BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT,
        bgfx::copy(pixels.data(), (uint32_t)pixels.size()));
    cached.width = uint16_t(bmpW);
    cached.height = uint16_t(bmpH);
    cached.serial = 1;
    return bgfx::isValid(cached.handle);
}

bool GpuCanvas::copyRtRegion(int x, int y, int w, int h) {
    flushColorBatch();
    if (w <= 0 || h <= 0 || !bgfx::isValid(m_impl->sampleTex)) {
        return false;
    }
    if (x < 0) {
        w += x;
        x = 0;
    }
    if (y < 0) {
        h += y;
        y = 0;
    }
    if (x + w > m_width) {
        w = m_width - x;
    }
    if (y + h > m_height) {
        h = m_height - y;
    }
    if (w <= 0 || h <= 0) {
        return false;
    }
    if (m_impl->drawView >= kViewMaxDraw) {
        return false;
    }
    // blit 必须排在当前已提交绘制之后，否则会采到上一帧或未完成的 RT。
    const bgfx::ViewId copyView = bgfx::ViewId(m_impl->drawView + 1);
    bgfx::setViewFrameBuffer(copyView, BGFX_INVALID_HANDLE);
    bgfx::setViewMode(copyView, bgfx::ViewMode::Sequential);
    bgfx::TextureRegion src;
    src.init(m_impl->rtColor, uint16_t(x), uint16_t(y), uint16_t(w), uint16_t(h));
    bgfx::TextureRegion dst;
    dst.init(m_impl->sampleTex, uint16_t(x), uint16_t(y), uint16_t(w), uint16_t(h));
    bgfx::blit(copyView, dst, src);
    m_impl->drawView = bgfx::ViewId(m_impl->drawView + 2);
    return true;
}

bool GpuCanvas::copyRtFull() {
    return copyRtRegion(0, 0, m_width, m_height);
}

void GpuCanvas::fillConvex(const float *xy, int count, const CColor &clr, BlendPixMode bpm, int opacity) {
    if (!xy || count < 3) {
        return;
    }
    float cx = 0.f;
    float cy = 0.f;
    for (int i = 0; i < count; ++i) {
        cx += xy[i * 2];
        cy += xy[i * 2 + 1];
    }
    cx /= float(count);
    cy /= float(count);
    const int vertCount = count * 3;
    UiVertex stackTris[384];
    std::vector<UiVertex> heapTris;
    UiVertex *tris = stackTris;
    if (vertCount > 384) {
        heapTris.resize((size_t)vertCount);
        tris = heapTris.data();
    }
    uint32_t abgr = packAbgr(clr, opacity);
    int out = 0;
    for (int i = 0; i < count; ++i) {
        const int j = (i + 1) % count;
        tris[out++] = makeVert(cx, cy, 0, 0, 0, 0, abgr);
        tris[out++] = makeVert(xy[i * 2], xy[i * 2 + 1], 0, 0, 0, 0, abgr);
        tris[out++] = makeVert(xy[j * 2], xy[j * 2 + 1], 0, 0, 0, 0, abgr);
    }
    appendColorTris(tris, vertCount, blendState(bpm));
}

void GpuCanvas::fillTriangles(const float *xy, int vertCount, const CColor &clr, BlendPixMode bpm, int opacity) {
    if (!xy || vertCount < 3) {
        return;
    }
    vertCount -= vertCount % 3;
    std::vector<UiVertex> tris((size_t)vertCount);
    uint32_t abgr = packAbgr(clr, opacity);
    for (int i = 0; i < vertCount; ++i) {
        tris[i] = makeVert(xy[i * 2], xy[i * 2 + 1], 0, 0, 0, 0, abgr);
    }
    appendColorTris(tris.data(), vertCount, blendState(bpm));
}

void GpuCanvas::drawLine(float x1, float y1, float x2, float y2, float width, const CColor &clr, int opacity) {
    float dx = x2 - x1;
    float dy = y2 - y1;
    float len = std::sqrt(dx * dx + dy * dy);
    if (len < 0.001f) {
        return;
    }
    float hw = std::max(0.5f, width) * 0.5f;
    float nx = -dy / len * hw;
    float ny = dx / len * hw;
    uint32_t abgr = packAbgr(clr, opacity);
    UiVertex quad[6] = {
        makeVert(x1 + nx, y1 + ny, 0, 0, 0, 0, abgr), makeVert(x2 + nx, y2 + ny, 0, 0, 0, 0, abgr),
        makeVert(x1 - nx, y1 - ny, 0, 0, 0, 0, abgr), makeVert(x2 + nx, y2 + ny, 0, 0, 0, 0, abgr),
        makeVert(x2 - nx, y2 - ny, 0, 0, 0, 0, abgr), makeVert(x1 - nx, y1 - ny, 0, 0, 0, 0, abgr),
    };
    appendColorTris(quad, 6, blendState(BPM_BLEND));
}

void GpuCanvas::fillRect(int x, int y, int xMax, int yMax, const CColor &clr, BlendPixMode bpm, int opacity) {
    if (x >= xMax || y >= yMax) {
        return;
    }
    uint32_t abgr = packAbgr(clr, opacity);
    float x0 = float(x), y0 = float(y), x1 = float(xMax), y1 = float(yMax);
    UiVertex quad[6] = {
        makeVert(x0, y0, 0, 0, 0, 0, abgr), makeVert(x1, y0, 1, 0, 0, 0, abgr), makeVert(x0, y1, 0, 1, 0, 0, abgr),
        makeVert(x1, y0, 1, 0, 0, 0, abgr), makeVert(x1, y1, 1, 1, 0, 0, abgr), makeVert(x0, y1, 0, 1, 0, 0, abgr),
    };
    appendColorTris(quad, 6, blendState(bpm));
}

void GpuCanvas::blt(int xDst, int yDst, int wDst, int hDst, RawImageData *image, int xSrc, int ySrc,
    BlendPixMode bpm, int opacity, bool stretch, int wSrc, int hSrc, float rotateRad) {
    flushColorBatch();
    if (!image || wDst <= 0 || hDst <= 0) {
        return;
    }
    if (wSrc <= 0) {
        wSrc = wDst;
    }
    if (hSrc <= 0) {
        hSrc = hDst;
    }
    if (!ensureImageTexture(image)) {
        return;
    }
    CachedTexture &cached = m_impl->textures[image];
    if (image->gpuDynamic) {
        std::vector<uint8_t> &pixels = m_impl->uploadScratch;
        if (!copyImageRegion(image, xSrc, ySrc, wSrc, hSrc, pixels)) {
            return;
        }
        const bgfx::Memory *mem = bgfx::copy(pixels.data(), (uint32_t)pixels.size());
        int uploadX = std::max(0, xSrc);
        int uploadY = std::max(0, ySrc);
        int uploadW = wSrc;
        int uploadH = hSrc;
        if (xSrc < 0) {
            uploadW += xSrc;
        }
        if (ySrc < 0) {
            uploadH += ySrc;
        }
        uploadW = std::min(uploadW, image->width - uploadX);
        uploadH = std::min(uploadH, image->height - uploadY);
        bgfx::updateTexture2D(cached.handle, 0, 0, uint16_t(uploadX), uint16_t(uploadY),
            uint16_t(uploadW), uint16_t(uploadH), mem, uint16_t(uploadW * 4));
        cached.serial = image->serial;
    }

    bindDrawView();
    bgfx::TransientVertexBuffer tvb;
    if (bgfx::getAvailTransientVertexBuffer(6, s_layout) < 6) {
        return;
    }
    bgfx::allocTransientVertexBuffer(&tvb, 6, s_layout);
    UiVertex *v = (UiVertex *)tvb.data;
    int opacityClamped = std::max(0, std::min(255, opacity));
    uint32_t abgr = 0xffffffff;
    float x0 = float(xDst), y0 = float(yDst), x1 = float(xDst + wDst), y1 = float(yDst + hDst);
    float u0 = float(xSrc) / float(image->width);
    float v0 = float(ySrc) / float(image->height);
    float u1 = float(xSrc + wSrc) / float(image->width);
    float v1 = float(ySrc + hSrc) / float(image->height);
    float px0 = x0, py0 = y0, px1 = x1, py1 = y0, px2 = x0, py2 = y1, px3 = x1, py3 = y1;
    if (std::fabs(rotateRad) > 1e-5f) {
        float cx = (x0 + x1) * 0.5f;
        float cy = (y0 + y1) * 0.5f;
        float cs = std::cos(rotateRad);
        float sn = std::sin(rotateRad);
        auto rot = [&](float x, float y, float &ox, float &oy) {
            float dx = x - cx;
            float dy = y - cy;
            ox = cx + dx * cs - dy * sn;
            oy = cy + dx * sn + dy * cs;
        };
        rot(x0, y0, px0, py0);
        rot(x1, y0, px1, py1);
        rot(x0, y1, px2, py2);
        rot(x1, y1, px3, py3);
    }
    UiVertex quad[6] = {
        makeVert(px0, py0, u0, v0, 0, 0, abgr), makeVert(px1, py1, u1, v0, 0, 0, abgr), makeVert(px2, py2, u0, v1, 0, 0, abgr),
        makeVert(px1, py1, u1, v0, 0, 0, abgr), makeVert(px3, py3, u1, v1, 0, 0, abgr), makeVert(px2, py2, u0, v1, 0, 0, abgr),
    };
    memcpy(v, quad, sizeof(quad));
    setUiUniforms(1.f, opacityClamped / 255.f, 1.f, 0.f, float(m_width), float(m_height), 1.f, 1.f, 0.f, 0.f, 0.f, 1.f, 1.f, 1.f, 1.f);
    uint32_t sampler = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP;
    if (!stretch && std::fabs(rotateRad) <= 1e-5f) {
        sampler |= BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    }
    bgfx::setTexture(0, s_texColor, cached.handle, sampler);
    bgfx::setVertexBuffer(0, &tvb);
    bgfx::setState(blendState(bpm));
    bgfx::submit(m_impl->drawView, s_program);
}

void GpuCanvas::bltMask(int xDst, int yDst, int wDst, int hDst, RawImageData *image, int xSrc, int ySrc,
    RawImageData *mask, int xMask, int yMask, BlendPixMode bpm, int opacity) {
    flushColorBatch();
    if (!image || !mask || wDst <= 0 || hDst <= 0) {
        return;
    }
    if (!ensureImageTexture(image) || !ensureImageTexture(mask)) {
        return;
    }
    bindDrawView();
    bgfx::TransientVertexBuffer tvb;
    if (bgfx::getAvailTransientVertexBuffer(6, s_layout) < 6) {
        return;
    }
    bgfx::allocTransientVertexBuffer(&tvb, 6, s_layout);
    UiVertex *v = (UiVertex *)tvb.data;
    uint32_t abgr = 0xffffffff;
    float x0 = float(xDst), y0 = float(yDst), x1 = float(xDst + wDst), y1 = float(yDst + hDst);
    float u0 = float(xSrc) / float(image->width);
    float v0 = float(ySrc) / float(image->height);
    float u1 = float(xSrc + wDst) / float(image->width);
    float v1 = float(ySrc + hDst) / float(image->height);
    float mu0 = float(xMask) / float(mask->width);
    float mv0 = float(yMask) / float(mask->height);
    float mu1 = float(xMask + wDst) / float(mask->width);
    float mv1 = float(yMask + hDst) / float(mask->height);
    UiVertex quad[6] = {
        makeVert(x0, y0, u0, v0, mu0, mv0, abgr), makeVert(x1, y0, u1, v0, mu1, mv0, abgr), makeVert(x0, y1, u0, v1, mu0, mv1, abgr),
        makeVert(x1, y0, u1, v0, mu1, mv0, abgr), makeVert(x1, y1, u1, v1, mu1, mv1, abgr), makeVert(x0, y1, u0, v1, mu0, mv1, abgr),
    };
    memcpy(v, quad, sizeof(quad));
    setUiUniforms(2.f, std::max(0, std::min(255, opacity)) / 255.f, 1.f, 0.f,
        float(m_width), float(m_height), 1.f, 1.f, 0.f, 0.f, 0.f, 1.f, 1.f, 1.f, 1.f);
    uint32_t sampler = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    bgfx::setTexture(0, s_texColor, m_impl->textures[image].handle, sampler);
    bgfx::setTexture(1, s_texMask, m_impl->textures[mask].handle, sampler);
    bgfx::setVertexBuffer(0, &tvb);
    bgfx::setState(blendState(bpm));
    bgfx::submit(m_impl->drawView, s_program);
}

void GpuCanvas::fillMask(int x, int y, int xMax, int yMax, RawImageData *mask, int xMask, int yMask,
    const CColor &clr, BlendPixMode bpm, int opacity) {
    flushColorBatch();
    if (!mask || x >= xMax || y >= yMax) {
        return;
    }
    if (!ensureImageTexture(mask)) {
        return;
    }
    bindDrawView();
    bgfx::TransientVertexBuffer tvb;
    if (bgfx::getAvailTransientVertexBuffer(6, s_layout) < 6) {
        return;
    }
    bgfx::allocTransientVertexBuffer(&tvb, 6, s_layout);
    UiVertex *v = (UiVertex *)tvb.data;
    uint32_t abgr = packAbgr(clr, 255);
    float x0 = float(x), y0 = float(y), x1 = float(xMax), y1 = float(yMax);
    int w = xMax - x;
    int h = yMax - y;
    float mu0 = float(xMask) / float(mask->width);
    float mv0 = float(yMask) / float(mask->height);
    float mu1 = float(xMask + w) / float(mask->width);
    float mv1 = float(yMask + h) / float(mask->height);
    UiVertex quad[6] = {
        makeVert(x0, y0, 0, 0, mu0, mv0, abgr), makeVert(x1, y0, 1, 0, mu1, mv0, abgr), makeVert(x0, y1, 0, 1, mu0, mv1, abgr),
        makeVert(x1, y0, 1, 0, mu1, mv0, abgr), makeVert(x1, y1, 1, 1, mu1, mv1, abgr), makeVert(x0, y1, 0, 1, mu0, mv1, abgr),
    };
    memcpy(v, quad, sizeof(quad));
    setUiUniforms(2.f, std::max(0, std::min(255, opacity)) / 255.f, 1.f, 0.f,
        float(m_width), float(m_height), 1.f, 1.f, 0.f, 0.f, 0.f, 1.f, 1.f, 1.f, 1.f);
    uint32_t sampler = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    bgfx::setTexture(0, s_texColor, s_whiteTex, sampler);
    bgfx::setTexture(1, s_texMask, m_impl->textures[mask].handle, sampler);
    bgfx::setVertexBuffer(0, &tvb);
    bgfx::setState(blendState(bpm));
    bgfx::submit(m_impl->drawView, s_program);
}

static void submitGlyphQuad(bgfx::VertexLayout &layout, bgfx::ProgramHandle program, bgfx::ViewId view,
    GpuCanvas *canvas, int canvasW, int canvasH, int xDst, int yDst, int wDst, int hDst,
    int bmpW, int bmpH, int xSrc, int ySrc, int wSrc, int hSrc, uint32_t abgr, uint64_t state) {
    (void)canvas;
    bgfx::TransientVertexBuffer tvb;
    if (bgfx::getAvailTransientVertexBuffer(6, layout) < 6) {
        return;
    }
    bgfx::allocTransientVertexBuffer(&tvb, 6, layout);
    UiVertex *v = (UiVertex *)tvb.data;
    float x0 = float(xDst), y0 = float(yDst), x1 = float(xDst + wDst), y1 = float(yDst + hDst);
    float u0 = float(xSrc) / float(bmpW);
    float v0 = float(ySrc) / float(bmpH);
    float u1 = float(xSrc + wSrc) / float(bmpW);
    float v1 = float(ySrc + hSrc) / float(bmpH);
    float du0 = x0 / float(canvasW);
    float dv0 = y0 / float(canvasH);
    float du1 = x1 / float(canvasW);
    float dv1 = y1 / float(canvasH);
    UiVertex quad[6] = {
        makeVert(x0, y0, u0, v0, du0, dv0, abgr), makeVert(x1, y0, u1, v0, du1, dv0, abgr), makeVert(x0, y1, u0, v1, du0, dv1, abgr),
        makeVert(x1, y0, u1, v0, du1, dv0, abgr), makeVert(x1, y1, u1, v1, du1, dv1, abgr), makeVert(x0, y1, u0, v1, du0, dv1, abgr),
    };
    memcpy(v, quad, sizeof(quad));
    bgfx::setVertexBuffer(0, &tvb);
    bgfx::setState(state);
    bgfx::submit(view, program);
}

void GpuCanvas::bltGlyph(int xDst, int yDst, int wDst, int hDst, const uint8_t *bitmap, int bmpW, int bmpH, int stride,
    int xSrc, int ySrc, int wSrc, int hSrc, const CColor &clr, int opacity, bool drawAlpha) {
    if (!bitmap || wDst <= 0 || hDst <= 0 || wSrc <= 0 || hSrc <= 0) {
        return;
    }
    if (!ensureGlyphTexture(bitmap, bmpW, bmpH, stride)) {
        return;
    }
    flushColorBatch();
    bindDrawView();
    setUiUniforms(3.f, std::max(0, std::min(255, opacity)) / 255.f, drawAlpha ? 1.f : 0.f, 0.f,
        float(m_width), float(m_height), 1.f, 1.f, float(xDst), float(yDst), 0.f, 1.f, 1.f, 1.f, 1.f);
    uint32_t sampler = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    bgfx::setTexture(0, s_texColor, m_impl->glyphs[bitmap].handle, sampler);
    submitGlyphQuad(s_layout, s_program, m_impl->drawView, this, m_width, m_height, xDst, yDst, wDst, hDst,
        bmpW, bmpH, xSrc, ySrc, wSrc, hSrc, packUnpremul(clr), glyphBlendState(drawAlpha));
}

void GpuCanvas::bltGlyphPattern(int xDst, int yDst, int wDst, int hDst, const uint8_t *bitmap, int bmpW, int bmpH, int stride,
    int xSrc, int ySrc, int wSrc, int hSrc, RawImageData *pattern, int patX, int patY, int opacity) {
    (void)patX;
    if (!bitmap || !pattern || wDst <= 0 || hDst <= 0) {
        return;
    }
    if (!ensureGlyphTexture(bitmap, bmpW, bmpH, stride) || !ensureImageTexture(pattern)) {
        return;
    }
    flushColorBatch();
    bindDrawView();
    setUiUniforms(4.f, std::max(0, std::min(255, opacity)) / 255.f, 1.f, 0.f,
        float(m_width), float(m_height), float(pattern->width), float(pattern->height),
        float(xDst), float(yDst), float(patY), 1.f, 1.f, 1.f, 1.f);
    uint32_t point = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    uint32_t wrap = BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    bgfx::setTexture(0, s_texColor, m_impl->glyphs[bitmap].handle, point);
    bgfx::setTexture(1, s_texMask, m_impl->textures[pattern].handle, wrap);
    submitGlyphQuad(s_layout, s_program, m_impl->drawView, this, m_width, m_height, xDst, yDst, wDst, hDst,
        bmpW, bmpH, xSrc, ySrc, wSrc, hSrc, 0xffffffff, glyphBlendState(true));
}

void GpuCanvas::bltGlyphDualPattern(int xDst, int yDst, int wDst, int hDst, const uint8_t *bitmap, int bmpW, int bmpH, int stride,
    int xSrc, int ySrc, int wSrc, int hSrc, RawImageData *pattern1, int pat1X, int pat1Y, int alpha1,
    RawImageData *pattern2, int pat2X, int pat2Y, int alpha2, int opacity) {
    (void)pat1X;
    (void)pat2X;
    (void)pat2Y;
    if (!bitmap || !pattern1 || !pattern2 || wDst <= 0 || hDst <= 0) {
        return;
    }
    if (!ensureGlyphTexture(bitmap, bmpW, bmpH, stride) || !ensureImageTexture(pattern1) || !ensureImageTexture(pattern2)) {
        return;
    }
    flushColorBatch();
    bindDrawView();
    setUiUniforms(6.f, std::max(0, std::min(255, opacity)) / 255.f, 1.f, 0.f,
        float(m_width), float(m_height), float(pattern1->width), float(pattern1->height),
        float(xDst), float(yDst), float(pat1Y), float(pattern2->width), float(pattern2->height),
        alpha1 / 255.f, alpha2 / 255.f);
    uint32_t point = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    uint32_t wrap = BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    bgfx::setTexture(0, s_texColor, m_impl->glyphs[bitmap].handle, point);
    bgfx::setTexture(1, s_texMask, m_impl->textures[pattern1].handle, wrap);
    bgfx::setTexture(2, s_texPat2, m_impl->textures[pattern2].handle, wrap);
    submitGlyphQuad(s_layout, s_program, m_impl->drawView, this, m_width, m_height, xDst, yDst, wDst, hDst,
        bmpW, bmpH, xSrc, ySrc, wSrc, hSrc, 0xffffffff, glyphBlendState(true));
}

void GpuCanvas::bltGlyphPatternColor(int xDst, int yDst, int wDst, int hDst, const uint8_t *bitmap, int bmpW, int bmpH, int stride,
    int xSrc, int ySrc, int wSrc, int hSrc, RawImageData *pattern, int patX, int patY, int alphaPattern,
    const CColor &clr, int opacity) {
    (void)patX;
    if (!bitmap || !pattern || wDst <= 0 || hDst <= 0) {
        return;
    }
    if (!ensureGlyphTexture(bitmap, bmpW, bmpH, stride) || !ensureImageTexture(pattern)) {
        return;
    }
    flushColorBatch();
    bindDrawView();
    setUiUniforms(7.f, std::max(0, std::min(255, opacity)) / 255.f, 1.f, 0.f,
        float(m_width), float(m_height), float(pattern->width), float(pattern->height),
        float(xDst), float(yDst), float(patY), 1.f, 1.f, alphaPattern / 255.f, 1.f);
    uint32_t point = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    uint32_t wrap = BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    bgfx::setTexture(0, s_texColor, m_impl->glyphs[bitmap].handle, point);
    bgfx::setTexture(1, s_texMask, m_impl->textures[pattern].handle, wrap);
    submitGlyphQuad(s_layout, s_program, m_impl->drawView, this, m_width, m_height, xDst, yDst, wDst, hDst,
        bmpW, bmpH, xSrc, ySrc, wSrc, hSrc, packUnpremul(clr), glyphBlendState(true));
}

void GpuCanvas::applyEffect(int x, int y, int xMax, int yMax, int effect, float t0, float t1, bool vertical,
    float extra, const CColor &clr) {
    if (x >= xMax || y >= yMax) {
        return;
    }
    if (!copyRtFull()) {
        return;
    }
    bindDrawView();
    bgfx::TransientVertexBuffer tvb;
    if (bgfx::getAvailTransientVertexBuffer(6, s_layout) < 6) {
        return;
    }
    bgfx::allocTransientVertexBuffer(&tvb, 6, s_layout);
    UiVertex *v = (UiVertex *)tvb.data;
    float x0 = float(x), y0 = float(y), x1 = float(xMax), y1 = float(yMax);
    float u0 = x0 / float(m_width), v0 = y0 / float(m_height);
    float u1 = x1 / float(m_width), v1 = y1 / float(m_height);
    float a0 = t0, a1 = t0, b0 = t1, b1 = t1;
    if (!vertical) {
        // 水平渐变：左右顶点分别带 t0/t1。
        UiVertex quad[6] = {
            makeVert(x0, y0, u0, v0, t0, 0, packUnpremul(clr)), makeVert(x1, y0, u1, v0, t1, 0, packUnpremul(clr)),
            makeVert(x0, y1, u0, v1, t0, 0, packUnpremul(clr)), makeVert(x1, y0, u1, v0, t1, 0, packUnpremul(clr)),
            makeVert(x1, y1, u1, v1, t1, 0, packUnpremul(clr)), makeVert(x0, y1, u0, v1, t0, 0, packUnpremul(clr)),
        };
        memcpy(v, quad, sizeof(quad));
    } else {
        UiVertex quad[6] = {
            makeVert(x0, y0, u0, v0, a0, 0, packUnpremul(clr)), makeVert(x1, y0, u1, v0, a1, 0, packUnpremul(clr)),
            makeVert(x0, y1, u0, v1, b0, 0, packUnpremul(clr)), makeVert(x1, y0, u1, v0, a1, 0, packUnpremul(clr)),
            makeVert(x1, y1, u1, v1, b1, 0, packUnpremul(clr)), makeVert(x0, y1, u0, v1, b1, 0, packUnpremul(clr)),
        };
        memcpy(v, quad, sizeof(quad));
    }
    uint32_t abgr = packUnpremul(clr);
    (void)abgr;
    setUiUniforms(5.f, 1.f, extra, float(effect), float(m_width), float(m_height), 1.f, 1.f, 0.f, 0.f, 0.f, 1.f, 1.f, 1.f, 1.f);
    uint32_t sampler = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
    bgfx::setTexture(0, s_texColor, m_impl->sampleTex, sampler);
    bgfx::setVertexBuffer(0, &tvb);
    bgfx::setState(copyState());
    bgfx::submit(m_impl->drawView, s_program);
}

void GpuCanvas::filterReflect(int x, int y, int xMax, int yMax, int objTop, int objHeight, float startPercent) {
    if (x >= xMax || y >= yMax) {
        return;
    }
    if (!copyRtFull()) {
        return;
    }
    bindDrawView();
    float f = startPercent;
    float fStep = startPercent / float(std::max(1, objHeight));
    f = startPercent - fStep * float(y - objTop);
    for (int row = y; row < yMax && f > 0.0000001f; ++row, f -= fStep) {
        int srcY = objTop - (row - objTop) - 1;
        if (srcY < 0) {
            break;
        }
        float y0 = float(row), y1 = float(row + 1);
        float x0 = float(x), x1 = float(xMax);
        float du0 = x0 / float(m_width), du1 = x1 / float(m_width);
        float dv0 = y0 / float(m_height), dv1 = y1 / float(m_height);
        float sv0 = float(srcY) / float(m_height);
        float sv1 = float(srcY + 1) / float(m_height);
        uint32_t abgr = 0xffffffff;
        UiVertex quad[6] = {
            makeVert(x0, y0, du0, dv0, du0, sv0, abgr), makeVert(x1, y0, du1, dv0, du1, sv0, abgr),
            makeVert(x0, y1, du0, dv1, du0, sv1, abgr), makeVert(x1, y0, du1, dv0, du1, sv0, abgr),
            makeVert(x1, y1, du1, dv1, du1, sv1, abgr), makeVert(x0, y1, du0, dv1, du0, sv1, abgr),
        };
        setUiUniforms(8.f, 1.f, f, 0.f, float(m_width), float(m_height), 1.f, 1.f, 0.f, 0.f, 0.f, 1.f, 1.f, 1.f, 1.f);
        bgfx::TransientVertexBuffer tvb;
        if (bgfx::getAvailTransientVertexBuffer(6, s_layout) < 6) {
            break;
        }
        bgfx::allocTransientVertexBuffer(&tvb, 6, s_layout);
        memcpy(tvb.data, quad, sizeof(quad));
        uint32_t sampler = BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT;
        bgfx::setTexture(0, s_texColor, m_impl->sampleTex, sampler);
        bgfx::setVertexBuffer(0, &tvb);
        bgfx::setState(copyState());
        bgfx::submit(m_impl->drawView, s_program);
        bindDrawView();
    }
}

bool GpuCanvas::readback(RawImageData *dst) {
    flushColorBatch();
    if (!dst || !dst->buff) {
        return false;
    }

    bgfx::frame();

    bgfx::setViewFrameBuffer(kViewBlit, BGFX_INVALID_HANDLE);
    bgfx::setViewMode(kViewBlit, bgfx::ViewMode::Sequential);
    bgfx::TextureRegion srcRegion;
    srcRegion.init(m_impl->rtColor);
    bgfx::TextureRegion dstRegion;
    dstRegion.init(m_impl->readbackTex);
    bgfx::blit(kViewBlit, dstRegion, srcRegion);

    std::vector<uint8_t> pixels((size_t)m_width * m_height * 4);
    uint32_t readyAt = bgfx::read(dstRegion, pixels.data());
    waitUntilFrame(readyAt);

    for (int y = 0; y < m_height && y < dst->height; y++) {
        memcpy(dst->rowPtr(y), pixels.data() + (size_t)y * m_width * 4,
            (size_t)std::min(m_width, (int)dst->width) * 4);
    }
    beginPaint();
    return true;
}

bool GpuCanvas::upload(const RawImageData *src) {
    flushColorBatch();
    if (!src || !src->buff) {
        return false;
    }
    std::vector<uint8_t> pixels;
    copyImageTopDown(src, pixels);
    const bgfx::Memory *mem = bgfx::copy(pixels.data(), (uint32_t)pixels.size());
    bgfx::TextureHandle tmp = bgfx::createTexture2D(src->width, src->height, false, 1, canvasFormat(),
        BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT, mem);
    if (!bgfx::isValid(tmp)) {
        return false;
    }
    bgfx::setViewFrameBuffer(kViewBlit, BGFX_INVALID_HANDLE);
    bgfx::TextureRegion s;
    s.init(tmp);
    bgfx::TextureRegion d;
    d.init(m_impl->rtColor);
    bgfx::blit(kViewBlit, d, s);
    bgfx::frame();
    bgfx::destroy(tmp);
    beginPaint();
    return true;
}

void GpuCanvas::present(int xdest, int ydest, int width, int height, int xsrc, int ysrc, float scaleFactor) {
    flushColorBatch();
    bgfx::FrameBufferHandle target = BGFX_INVALID_HANDLE;
    if (!m_impl->isMainWindow) {
        target = m_impl->swapChain;
    }
    bgfx::setViewFrameBuffer(kViewPresent, target);
    bgfx::setViewClear(kViewPresent, BGFX_CLEAR_COLOR, 0x00000000);
    setOrtho(kViewPresent, m_width, m_height);
    bgfx::setViewMode(kViewPresent, bgfx::ViewMode::Sequential);

    int px = (int)(xdest * scaleFactor);
    int py = (int)(ydest * scaleFactor);
    int pw = (int)(width * scaleFactor);
    int ph = (int)(height * scaleFactor);
    int sx = (int)(xsrc * scaleFactor);
    int sy = (int)(ysrc * scaleFactor);

    auto submitPresentQuad = [&]() -> bool {
        if (bgfx::getAvailTransientVertexBuffer(6, s_layout) < 6) {
            return false;
        }
        bgfx::TransientVertexBuffer tvb;
        bgfx::allocTransientVertexBuffer(&tvb, 6, s_layout);
        UiVertex *v = (UiVertex *)tvb.data;
        float x0 = float(px), y0 = float(py), x1 = float(px + pw), y1 = float(py + ph);
        float u0 = float(sx) / float(m_width);
        float v0 = float(sy) / float(m_height);
        float u1 = float(sx + pw) / float(m_width);
        float v1 = float(sy + ph) / float(m_height);
        uint32_t abgr = 0xffffffff;
        UiVertex quad[6] = {
            makeVert(x0, y0, u0, v0, 0, 0, abgr), makeVert(x1, y0, u1, v0, 0, 0, abgr), makeVert(x0, y1, u0, v1, 0, 0, abgr),
            makeVert(x1, y0, u1, v0, 0, 0, abgr), makeVert(x1, y1, u1, v1, 0, 0, abgr), makeVert(x0, y1, u0, v1, 0, 0, abgr),
        };
        memcpy(v, quad, sizeof(quad));
        setUiUniforms(1.f, 1.f, 1.f, 0.f, float(m_width), float(m_height), 1.f, 1.f, 0.f, 0.f, 0.f, 1.f, 1.f, 1.f, 1.f);
        bgfx::setTexture(0, s_texColor, m_impl->rtColor, BGFX_SAMPLER_U_CLAMP | BGFX_SAMPLER_V_CLAMP | BGFX_SAMPLER_MIN_POINT | BGFX_SAMPLER_MAG_POINT);
        bgfx::setVertexBuffer(0, &tvb);
        bgfx::setState(BGFX_STATE_WRITE_RGB | BGFX_STATE_WRITE_A);
        bgfx::submit(kViewPresent, s_program);
        return true;
    };

    if (!submitPresentQuad()) {
        // 只 touch 会把 swap chain clear 成全透明。先推进一帧回收 VB 再提交。
        bgfx::frame();
        beginPaint();
        flushColorBatch();
        bgfx::setViewFrameBuffer(kViewPresent, target);
        bgfx::setViewClear(kViewPresent, BGFX_CLEAR_COLOR, 0x00000000);
        setOrtho(kViewPresent, m_width, m_height);
        bgfx::setViewMode(kViewPresent, bgfx::ViewMode::Sequential);
        if (!submitPresentQuad()) {
            bgfx::touch(kViewPresent);
        }
    }

    bgfx::frame();
    beginPaint();
}

bool GpuCanvas::ensureScratch(float scaleFactor, int logicalW, int logicalH) {
    if (m_scratch && m_scratch->width() == logicalW && m_scratch->height() == logicalH
        && m_scratch->getScaleFactor() == scaleFactor) {
        return true;
    }
    delete m_scratch;
    m_scratch = new CRawGraph(scaleFactor);
    if (!m_scratch->create(logicalW, logicalH, (WindowHandle)0, 32)) {
        delete m_scratch;
        m_scratch = nullptr;
        return false;
    }
    return true;
}

#else // WITH_BGFX

struct GpuCanvas::Impl {};

GpuCanvas::GpuCanvas() : m_impl(nullptr) {}
GpuCanvas::~GpuCanvas() {}
bool GpuCanvas::create(WindowHandle, int, int) { return false; }
void GpuCanvas::destroy() {}
bool GpuCanvas::resize(int, int) { return false; }
void GpuCanvas::beginPaint() {}
void GpuCanvas::setClip(int, int, int, int) {}
void GpuCanvas::fillRect(int, int, int, int, const CColor &, BlendPixMode, int) {}
void GpuCanvas::fillConvex(const float *, int, const CColor &, BlendPixMode, int) {}
void GpuCanvas::fillTriangles(const float *, int, const CColor &, BlendPixMode, int) {}
void GpuCanvas::drawLine(float, float, float, float, float, const CColor &, int) {}
void GpuCanvas::blt(int, int, int, int, RawImageData *, int, int, BlendPixMode, int, bool, int, int, float) {}
void GpuCanvas::bltMask(int, int, int, int, RawImageData *, int, int, RawImageData *, int, int, BlendPixMode, int) {}
void GpuCanvas::fillMask(int, int, int, int, RawImageData *, int, int, const CColor &, BlendPixMode, int) {}
void GpuCanvas::bltGlyph(int, int, int, int, const uint8_t *, int, int, int, int, int, int, int, const CColor &, int, bool) {}
void GpuCanvas::bltGlyphPattern(int, int, int, int, const uint8_t *, int, int, int, int, int, int, int, RawImageData *, int, int, int) {}
void GpuCanvas::bltGlyphDualPattern(int, int, int, int, const uint8_t *, int, int, int, int, int, int, int, RawImageData *, int, int, int, RawImageData *, int, int, int, int) {}
void GpuCanvas::bltGlyphPatternColor(int, int, int, int, const uint8_t *, int, int, int, int, int, int, int, RawImageData *, int, int, int, const CColor &, int) {}
void GpuCanvas::applyEffect(int, int, int, int, int, float, float, bool, float, const CColor &) {}
void GpuCanvas::filterReflect(int, int, int, int, int, int, float) {}
void GpuCanvas::releaseImage(const RawImageData *) {}
void GpuCanvas::releaseGlyphBitmap(const uint8_t *) {}
void GpuCanvas::present(int, int, int, int, int, int, float) {}
bool GpuCanvas::readback(RawImageData *) { return false; }
bool GpuCanvas::upload(const RawImageData *) { return false; }
bool GpuCanvas::ensureScratch(float, int, int) { return false; }
void GpuCanvas::flushColorBatch() {}
void GpuCanvas::appendColorTris(const void *, int, uint64_t) {}
bool GpuCanvas::createTargets() { return false; }
void GpuCanvas::destroyTargets() {}
void GpuCanvas::bindDrawView() {}
bool GpuCanvas::ensureImageTexture(RawImageData *) { return false; }
bool GpuCanvas::ensureGlyphTexture(const uint8_t *, int, int, int) { return false; }
bool GpuCanvas::copyRtRegion(int, int, int, int) { return false; }
bool GpuCanvas::copyRtFull() { return false; }
void gpuCanvasReleaseImage(RawImageData *) {}
void gpuCanvasReleaseGlyphBitmap(const uint8_t *) {}
void gpuCanvasResetShared() {}

#endif
