#pragma once

#include "../ImageLib/RawImageData.h"
#include "../GfxRaw/Color.h"
#include "../Window/WindowTypes.h"

class CRawGraph;

// 单个窗口的 GPU 离屏画布：绘制提交到持久 RT，present 时贴到 swap chain。
class GpuCanvas {
public:
    GpuCanvas();
    ~GpuCanvas();

    bool create(WindowHandle windowHandle, int physWidth, int physHeight);
    void destroy();
    bool resize(int physWidth, int physHeight);

    void beginPaint();
    void setClip(int x, int y, int xMax, int yMax);
    void fillRect(int x, int y, int xMax, int yMax, const CColor &clr, BlendPixMode bpm, int opacity);
    void fillConvex(const float *xy, int count, const CColor &clr, BlendPixMode bpm, int opacity);
    void fillTriangles(const float *xy, int vertCount, const CColor &clr, BlendPixMode bpm, int opacity);
    void drawLine(float x1, float y1, float x2, float y2, float width, const CColor &clr, int opacity);
    void blt(int xDst, int yDst, int wDst, int hDst, RawImageData *image, int xSrc, int ySrc,
        BlendPixMode bpm, int opacity, bool stretch, int wSrc = 0, int hSrc = 0, float rotateRad = 0.f);
    void bltMask(int xDst, int yDst, int wDst, int hDst, RawImageData *image, int xSrc, int ySrc,
        RawImageData *mask, int xMask, int yMask, BlendPixMode bpm, int opacity);
    void fillMask(int x, int y, int xMax, int yMax, RawImageData *mask, int xMask, int yMask,
        const CColor &clr, BlendPixMode bpm, int opacity);
    void bltGlyph(int xDst, int yDst, int wDst, int hDst, const uint8_t *bitmap, int bmpW, int bmpH, int stride,
        int xSrc, int ySrc, int wSrc, int hSrc, const CColor &clr, int opacity, bool drawAlpha);
    void bltGlyphPattern(int xDst, int yDst, int wDst, int hDst, const uint8_t *bitmap, int bmpW, int bmpH, int stride,
        int xSrc, int ySrc, int wSrc, int hSrc, RawImageData *pattern, int patX, int patY, int opacity);
    void bltGlyphDualPattern(int xDst, int yDst, int wDst, int hDst, const uint8_t *bitmap, int bmpW, int bmpH, int stride,
        int xSrc, int ySrc, int wSrc, int hSrc, RawImageData *pattern1, int pat1X, int pat1Y, int alpha1,
        RawImageData *pattern2, int pat2X, int pat2Y, int alpha2, int opacity);
    void bltGlyphPatternColor(int xDst, int yDst, int wDst, int hDst, const uint8_t *bitmap, int bmpW, int bmpH, int stride,
        int xSrc, int ySrc, int wSrc, int hSrc, RawImageData *pattern, int patX, int patY, int alphaPattern,
        const CColor &clr, int opacity);
    void applyEffect(int x, int y, int xMax, int yMax, int effect, float t0, float t1, bool vertical,
        float extra, const CColor &clr);
    void filterReflect(int x, int y, int xMax, int yMax, int objTop, int objHeight, float startPercent);
    void releaseImage(const RawImageData *image);
    void releaseGlyphBitmap(const uint8_t *bitmap);
    void present(int xdest, int ydest, int width, int height, int xsrc, int ysrc, float scaleFactor);

    bool readback(RawImageData *dst);
    bool upload(const RawImageData *src);

    int width() const { return m_width; }
    int height() const { return m_height; }

    CRawGraph *scratch() { return m_scratch; }
    bool ensureScratch(float scaleFactor, int logicalW, int logicalH);

    void flushColorBatch();

private:
    bool createTargets();
    void destroyTargets();
    void bindDrawView();
    void appendColorTris(const void *verts, int count, uint64_t state);
    bool ensureImageTexture(RawImageData *image);
    bool ensureGlyphTexture(const uint8_t *bitmap, int bmpW, int bmpH, int stride);
    bool copyRtRegion(int x, int y, int w, int h);
    bool copyRtFull();

    WindowHandle                m_windowHandle = 0;
    void                        *m_native = nullptr;
    int                         m_width = 0;
    int                         m_height = 0;
    int                         m_clip[4] = { 0, 0, 0, 0 };
    bool                        m_paintStarted = false;
    CRawGraph                   *m_scratch = nullptr;

    struct Impl;
    Impl                        *m_impl = nullptr;
};

void gpuCanvasReleaseImage(RawImageData *image);
void gpuCanvasReleaseGlyphBitmap(const uint8_t *bitmap);
// bgfx::shutdown 前释放共享 program/uniform，并清掉“已创建”标记，否则再次启用 GPU 会拿着失效句柄崩溃。
void gpuCanvasResetShared();
