#include "../third-parties/Agg/include/agg_scanline_p.h"
#include "../third-parties/Agg/include/agg_renderer_scanline.h"
#include "../third-parties/Agg/include/agg_pixfmt_rgba.h"
#include "../third-parties/Agg/include/agg_pixfmt_rgb.h"
#include "../third-parties/Agg/include/agg_rasterizer_scanline_aa.h"
#include "../third-parties/Agg/include/agg_path_storage.h"
#include "../third-parties/Agg/include/agg_scanline_u.h"
#include "../third-parties/Agg/include/agg_conv_stroke.h"
#include "../third-parties/Agg/include/agg_renderer_mclip.h"
#include "../third-parties/Agg/include/agg_rounded_rect.h"

#include "GfxRaw.h"
#include "RawGraph.h"
#include "ImageBuffBlt.h"
#include "../GfxGpu/GpuCanvas.h"
#include "../GfxGpu/GpuRender.h"
#include <algorithm>
#include <cmath>
#include <vector>


#ifdef WIN32
typedef agg::pixfmt_bgra32 pixfmt;
#else
typedef agg::pixfmt_rgba32 pixfmt;
#endif
typedef agg::renderer_mclip<pixfmt> renderer_mclip;

//////////////////////////////////////////////////////////////////////////

CRawGraph::CRawGraph(float scaleFactor) : m_scaleFactor(scaleFactor) {
    m_rawBmpFont = nullptr;

    m_clrText.set(RGB(255, 255, 255));
    m_nOpacityPainting = 255;
    m_ptOrigin.x = m_ptOrigin.y = 0;

    m_bAlphaChannelEnabled = true;
}

CRawGraph::~CRawGraph() {
    if (m_gpu) {
        m_gpu->destroy();
        delete m_gpu;
        m_gpu = nullptr;
    }
}

bool CRawGraph::tryEnableGpu() {
    if (m_gpu || !GpuRender::isEnabledPreference()) {
        return m_gpu != nullptr;
    }
    if (!m_windowHandle || m_imageData.width <= 0 || m_imageData.height <= 0) {
        return false;
    }

    GpuCanvas *gpu = new GpuCanvas();
    if (!gpu->create(m_windowHandle, m_imageData.width, m_imageData.height)) {
        delete gpu;
        return false;
    }
    m_gpu = gpu;
    m_cpuDirty = false;
    m_gpu->beginPaint();
    return true;
}

RawImageData *CRawGraph::getRawBuff() {
    gpuSyncToCpu();
    m_cpuDirty = (m_gpu != nullptr);
    return &m_imageData;
}

uint8_t *CRawGraph::getBuff() {
    return getRawBuff()->buff;
}

void CRawGraph::gpuSyncToCpu() {
    if (!m_gpu) {
        return;
    }
    gpuCommitScratch();
    if (m_cpuDirty) {
        return;
    }
    m_gpu->readback(&m_imageData);
}

void CRawGraph::gpuPrepareDraw() {
    if (!m_gpu) {
        return;
    }
    gpuCommitScratch();
    if (m_cpuDirty) {
        m_gpu->upload(&m_imageData);
        m_cpuDirty = false;
    }
    m_gpu->setClip(m_rcClipScaleMaped.left, m_rcClipScaleMaped.top,
        m_rcClipScaleMaped.right, m_rcClipScaleMaped.bottom);
}

void CRawGraph::gpuFilterReflect(int x, int y, int xMax, int yMax, int objTop, int objHeight, float startPercent) {
    if (!m_gpu) {
        return;
    }
    gpuPrepareDraw();
    m_gpu->filterReflect(x, y, xMax, yMax, objTop, objHeight, startPercent);
}

CRawGraph *CRawGraph::gpuScratchForCpuDraw() {
    if (!m_gpu) {
        return nullptr;
    }
    if (!m_gpu->ensureScratch(m_scaleFactor, m_width, m_height)) {
        return nullptr;
    }
    CRect rcLogical;
    getClipBoundBox(rcLogical);
    // clip 变化时先把上一批 CPU 绘制提交到 GPU。
    if (m_scratchDirty && m_scratchClip != rcLogical) {
        gpuCommitScratch();
    }
    CRawGraph *scratch = m_gpu->scratch();
    scratch->resetOrigin(CPoint(0, 0));
    scratch->resetOrigin(m_ptOrigin);
    scratch->resetClipBoundBox(m_rcClip);
    scratch->setOpacityPainting(m_nOpacityPainting);
    scratch->setEnableAlphaChannel(m_bAlphaChannelEnabled);
    if (m_rawBmpFont) {
        scratch->setFont(m_rawBmpFont);
    }
    scratch->m_pen = m_pen;
    scratch->setTextColor(m_clrText);
    if (!m_scratchDirty) {
        CRect rc = m_rcClip;
        scratch->fillRect(rc, CColor(0, 0), BPM_COPY);
        m_scratchClip = rcLogical;
        m_scratchDirty = true;
    }
    return scratch;
}

void CRawGraph::gpuCommitScratch() {
    if (!m_gpu || !m_scratchDirty || !m_gpu->scratch()) {
        return;
    }
    if (m_cpuDirty) {
        m_gpu->upload(&m_imageData);
        m_cpuDirty = false;
    }
    CRawGraph *scratch = m_gpu->scratch();
    CRect rcSaved = m_rcClip;
    CRect rcSavedScaled = m_rcClipScaleMaped;
    resetClipBoundBox(m_scratchClip);
    m_gpu->setClip(m_rcClipScaleMaped.left, m_rcClipScaleMaped.top,
        m_rcClipScaleMaped.right, m_rcClipScaleMaped.bottom);
    m_gpu->blt(m_rcClipScaleMaped.left, m_rcClipScaleMaped.top,
        m_rcClipScaleMaped.width(), m_rcClipScaleMaped.height(),
        scratch->getRawBuff(), m_rcClipScaleMaped.left, m_rcClipScaleMaped.top,
        BPM_BLEND, 255, false);
    m_scratchDirty = false;
    resetClipBoundBox(rcSaved);
    m_rcClipScaleMaped = rcSavedScaled;
}

bool CRawGraph::create(int cx, int cy, WindowHandle windowHandle, int nBitCount) {
    if (cx <= 0 || cy <= 0) {
        return false;
    }

    m_rcClip.setLTWH(0, 0, cx, cy);
    m_rcClipScaleMaped = scale(m_rcClip);
    m_ptOrigin.x = m_ptOrigin.y = 0;
    m_width = cx;
    m_height = cy;

    // 与 Window::toPhysical 一致用四舍五入，避免与 GetWindowRect 差 1px
    const int physCx = (int)lround(cx * m_scaleFactor);
    const int physCy = (int)lround(cy * m_scaleFactor);
    if (physCx <= 0 || physCy <= 0) {
        return false;
    }

    if (!CRawGraphData::create(physCx, physCy, windowHandle, nBitCount)) {
        return false;
    }
    // 画布像素会被 CPU 路径改写，GPU 侧不能按静态图缓存。
    m_imageData.gpuDynamic = true;
    m_imageData.markDirty();

    m_bAlphaChannelEnabled = (nBitCount == 32);

    return true;
}

void CRawGraph::drawToWindow(int xdest, int ydest, int width, int height, int xsrc, int ysrc) {
    if (m_gpu) {
        gpuCommitScratch();
        if (m_cpuDirty) {
            m_gpu->upload(&m_imageData);
            m_cpuDirty = false;
        }
        // Swap chain 每帧换新 drawable，不能只提交脏区，否则其余区域会闪空。
        m_gpu->present(0, 0, m_width, m_height, 0, 0, m_scaleFactor);
        return;
    }
    CRawGraphData::drawToWindow(xdest, ydest, width, height, xsrc, ysrc, m_scaleFactor);
}

namespace {

bool isConvexPath(const VecPoints &points) {
    const int n = (int)points.size();
    if (n < 3) {
        return false;
    }
    int sign = 0;
    for (int i = 0; i < n; ++i) {
        const CPoint &p0 = points[i];
        const CPoint &p1 = points[(i + 1) % n];
        const CPoint &p2 = points[(i + 2) % n];
        const long long cross = (long long)(p1.x - p0.x) * (p2.y - p1.y)
            - (long long)(p1.y - p0.y) * (p2.x - p1.x);
        // 圆盘多边形取整后可能出现 1px 凹陷，忽略这种数值噪声。
        if (cross >= -2 && cross <= 2) {
            continue;
        }
        const int s = cross > 0 ? 1 : -1;
        if (sign == 0) {
            sign = s;
        } else if (sign != s) {
            return false;
        }
    }
    return sign != 0;
}

// 圆盘取整后可能不是严格凸包，但仍可从重心做三角扇。
bool isStarConvexPath(const VecPoints &points) {
    const int n = (int)points.size();
    if (n < 3) {
        return false;
    }
    double cx = 0;
    double cy = 0;
    for (int i = 0; i < n; ++i) {
        cx += points[i].x;
        cy += points[i].y;
    }
    cx /= n;
    cy /= n;
    int sign = 0;
    for (int i = 0; i < n; ++i) {
        const CPoint &p0 = points[i];
        const CPoint &p1 = points[(i + 1) % n];
        const double cross = (p0.x - cx) * (p1.y - cy) - (p0.y - cy) * (p1.x - cx);
        if (cross > -0.5 && cross < 0.5) {
            continue;
        }
        const int s = cross > 0 ? 1 : -1;
        if (sign == 0) {
            sign = s;
        } else if (sign != s) {
            return false;
        }
    }
    return sign != 0;
}

void appendArc(std::vector<float> &xy, float cx, float cy, float radius, float a0, float a1, int segs) {
    for (int i = 0; i <= segs; ++i) {
        const float t = a0 + (a1 - a0) * float(i) / float(segs);
        xy.push_back(cx + std::cos(t) * radius);
        xy.push_back(cy + std::sin(t) * radius);
    }
}

void tessellateRoundedRect(std::vector<float> &xy, float x, float y, float w, float h, float radius) {
    xy.clear();
    radius = std::max(0.f, std::min(radius, std::min(w, h) * 0.5f));
    if (radius < 0.5f) {
        xy = { x, y, x + w, y, x + w, y + h, x, y + h };
        return;
    }
    const int segs = std::max(4, (int)std::lround(radius * 0.6f));
    appendArc(xy, x + w - radius, y + radius, radius, -1.5707963f, 0.f, segs);
    appendArc(xy, x + w - radius, y + h - radius, radius, 0.f, 1.5707963f, segs);
    appendArc(xy, x + radius, y + h - radius, radius, 1.5707963f, 3.1415926f, segs);
    appendArc(xy, x + radius, y + radius, radius, 3.1415926f, 4.7123889f, segs);
}

float polygonArea(const float *xy, int n) {
    double a = 0;
    for (int i = 0; i < n; ++i) {
        const int j = (i + 1) % n;
        a += (double)xy[i * 2] * xy[j * 2 + 1] - (double)xy[j * 2] * xy[i * 2 + 1];
    }
    return (float)(a * 0.5);
}

bool pointInTri(float px, float py, float ax, float ay, float bx, float by, float cx, float cy) {
    const float v0x = cx - ax, v0y = cy - ay;
    const float v1x = bx - ax, v1y = by - ay;
    const float v2x = px - ax, v2y = py - ay;
    const float dot00 = v0x * v0x + v0y * v0y;
    const float dot01 = v0x * v1x + v0y * v1y;
    const float dot02 = v0x * v2x + v0y * v2y;
    const float dot11 = v1x * v1x + v1y * v1y;
    const float dot12 = v1x * v2x + v1y * v2y;
    const float inv = 1.f / (dot00 * dot11 - dot01 * dot01 + 1e-12f);
    const float u = (dot11 * dot02 - dot01 * dot12) * inv;
    const float v = (dot00 * dot12 - dot01 * dot02) * inv;
    return u >= -1e-4f && v >= -1e-4f && (u + v) <= 1.0001f;
}

bool triangulatePolygon(const float *xy, int n, std::vector<float> &tris) {
    tris.clear();
    if (n < 3) {
        return false;
    }
    std::vector<int> idx(n);
    for (int i = 0; i < n; ++i) {
        idx[i] = i;
    }
    if (polygonArea(xy, n) < 0) {
        std::reverse(idx.begin(), idx.end());
    }
    int guard = 0;
    while ((int)idx.size() > 3 && guard++ < n * n) {
        bool clipped = false;
        const int m = (int)idx.size();
        for (int i = 0; i < m; ++i) {
            const int i0 = idx[(i + m - 1) % m];
            const int i1 = idx[i];
            const int i2 = idx[(i + 1) % m];
            const float ax = xy[i0 * 2], ay = xy[i0 * 2 + 1];
            const float bx = xy[i1 * 2], by = xy[i1 * 2 + 1];
            const float cx = xy[i2 * 2], cy = xy[i2 * 2 + 1];
            const float cross = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
            if (cross <= 1e-4f) {
                continue;
            }
            bool ear = true;
            for (int k = 0; k < m; ++k) {
                const int ik = idx[k];
                if (ik == i0 || ik == i1 || ik == i2) {
                    continue;
                }
                if (pointInTri(xy[ik * 2], xy[ik * 2 + 1], ax, ay, bx, by, cx, cy)) {
                    ear = false;
                    break;
                }
            }
            if (!ear) {
                continue;
            }
            tris.push_back(ax); tris.push_back(ay);
            tris.push_back(bx); tris.push_back(by);
            tris.push_back(cx); tris.push_back(cy);
            idx.erase(idx.begin() + i);
            clipped = true;
            break;
        }
        if (!clipped) {
            return false;
        }
    }
    if (idx.size() == 3) {
        for (int i = 0; i < 3; ++i) {
            tris.push_back(xy[idx[i] * 2]);
            tris.push_back(xy[idx[i] * 2 + 1]);
        }
        return true;
    }
    return false;
}

void strokePolyline(GpuCanvas *gpu, const float *xy, int count, bool closed, float width, const CColor &clr, int opacity) {
    if (!gpu || count < 2) {
        return;
    }
    const int last = closed ? count : count - 1;
    for (int i = 0; i < last; ++i) {
        const int j = (i + 1) % count;
        gpu->drawLine(xy[i * 2], xy[i * 2 + 1], xy[j * 2], xy[j * 2 + 1], width, clr, opacity);
    }
}

} // namespace

void CRawGraph::line(float x1, float y1, float x2, float y2) {
    if (m_gpu) {
        gpuPrepareDraw();
        const float sx1 = mapAndScaleX(x1);
        const float sy1 = mapAndScaleY(y1);
        const float sx2 = mapAndScaleX(x2);
        const float sy2 = mapAndScaleY(y2);
        m_gpu->drawLine(sx1, sy1, sx2, sy2, (float)m_pen.m_nWidth, m_pen.m_clrPen, m_nOpacityPainting);
        return;
    }
    agg::scanline_p8 sl;
    agg::rasterizer_scanline_aa<> ras;

    x1 = mapAndScaleX(x1);
    x2 = mapAndScaleX(x2);
    y1 = mapAndScaleY(y1);
    y2 = mapAndScaleY(y2);

    agg::path_storage ps;
    agg::conv_stroke<agg::path_storage> pg(ps);
    agg::rgba clr(m_pen.m_clrPen.r() / (double)255,
        m_pen.m_clrPen.g() / (double)255,
        m_pen.m_clrPen.b() / (double)255,
        m_pen.m_clrPen.a() * m_nOpacityPainting / 255 / (double)255);

    pg.width(m_pen.m_nWidth);

    ps.remove_all();
    ps.move_to(x1, y1);
    ps.line_to(x2, y2);
    ras.add_path(pg);

    assert(m_imageData.bitCount == 32);

    agg::rendering_buffer buf(m_imageData.buff, m_imageData.width, m_imageData.height, m_imageData.stride);
    pixfmt pixf(buf);
    renderer_mclip rb(pixf);
    rb.add_clip_box(m_rcClipScaleMaped.left, m_rcClipScaleMaped.top, m_rcClipScaleMaped.right, m_rcClipScaleMaped.bottom);

    agg::render_scanlines_aa_solid(ras, sl, rb, clr);
}

void CRawGraph::rectangle(float x, float y, float width, float height) {
    if (m_gpu) {
        gpuPrepareDraw();
        const float x0 = mapAndScaleX(x);
        const float y0 = mapAndScaleY(y);
        const float x1 = mapAndScaleX(x + width);
        const float y1 = mapAndScaleY(y + height);
        const float pw = (float)m_pen.m_nWidth;
        m_gpu->drawLine(x0, y0, x1, y0, pw, m_pen.m_clrPen, m_nOpacityPainting);
        m_gpu->drawLine(x1, y0, x1, y1, pw, m_pen.m_clrPen, m_nOpacityPainting);
        m_gpu->drawLine(x1, y1, x0, y1, pw, m_pen.m_clrPen, m_nOpacityPainting);
        m_gpu->drawLine(x0, y1, x0, y0, pw, m_pen.m_clrPen, m_nOpacityPainting);
        return;
    }
    typedef agg::scanline_p8 scanline_type;

    x = mapAndScaleX(x);
    y = mapAndScaleY(y);
    width *= m_scaleFactor;
    height *= m_scaleFactor;

    scanline_type sl;
    agg::rasterizer_scanline_aa<> ras;

    agg::path_storage ps;
    agg::conv_stroke<agg::path_storage> pg(ps);
    agg::rgba clr(m_pen.m_clrPen.r() / (double)255,
        m_pen.m_clrPen.g() / (double)255,
        m_pen.m_clrPen.b() / (double)255,
        m_pen.m_clrPen.a() * m_nOpacityPainting / 255 / (double)255);

    pg.width(m_pen.m_nWidth);

    ps.move_to(x, y);
    ps.line_to(x + width, y);
    ps.line_to(x + width, y + height);
    ps.line_to(x, y + height);
    ps.line_to(x, y);
    ras.add_path(pg);

    assert(m_imageData.bitCount == 32);

    agg::rendering_buffer buf(m_imageData.buff, m_imageData.width, m_imageData.height, m_imageData.stride);
    pixfmt pixf(buf);
    renderer_mclip rb(pixf);
    rb.add_clip_box(m_rcClipScaleMaped.left, m_rcClipScaleMaped.top, m_rcClipScaleMaped.right, m_rcClipScaleMaped.bottom);

    agg::render_scanlines_aa_solid(ras, sl, rb, clr);
}

void CRawGraph::roundedRect(float x, float y, float width, float height, float radius) {
    if (m_gpu) {
        gpuPrepareDraw();
        std::vector<float> xy;
        tessellateRoundedRect(xy, mapAndScaleX(x), mapAndScaleY(y),
            width * m_scaleFactor, height * m_scaleFactor, radius * m_scaleFactor);
        strokePolyline(m_gpu, xy.data(), (int)xy.size() / 2, true, (float)m_pen.m_nWidth,
            m_pen.m_clrPen, m_nOpacityPainting);
        return;
    }
    typedef agg::scanline_p8 scanline_type;

    radius *= m_scaleFactor;
    x = mapAndScaleX(x);
    y = mapAndScaleY(y);
    width *= m_scaleFactor;
    height *= m_scaleFactor;

    scanline_type sl;
    agg::rasterizer_scanline_aa<> ras;

    agg::rounded_rect rr(x, y, x + width, y + height, radius);
    rr.normalize_radius();

    agg::conv_stroke<agg::rounded_rect> pg(rr);
    pg.width(m_pen.m_nWidth);
    ras.add_path(pg);

    assert(m_imageData.bitCount == 32);

    agg::rendering_buffer buf(m_imageData.buff, m_imageData.width, m_imageData.height, m_imageData.stride);
    pixfmt pixf(buf);
    renderer_mclip rb(pixf);
    rb.add_clip_box(m_rcClipScaleMaped.left, m_rcClipScaleMaped.top, m_rcClipScaleMaped.right, m_rcClipScaleMaped.bottom);

    agg::rgba clr(m_pen.m_clrPen.r() / (double)255,
        m_pen.m_clrPen.g() / (double)255,
        m_pen.m_clrPen.b() / (double)255,
        m_pen.m_clrPen.a() * m_nOpacityPainting / 255 / (double)255);

    agg::render_scanlines_aa_solid(ras, sl, rb, clr);
}

void CRawGraph::fillRoundedRect(float x, float y, float width, float height, float radius, const CColor &clrFill) {
    if (m_gpu) {
        gpuPrepareDraw();
        std::vector<float> xy;
        tessellateRoundedRect(xy, mapAndScaleX(x), mapAndScaleY(y),
            width * m_scaleFactor, height * m_scaleFactor, radius * m_scaleFactor);
        m_gpu->fillConvex(xy.data(), (int)xy.size() / 2, clrFill, BPM_BLEND, m_nOpacityPainting);
        return;
    }
    typedef agg::scanline_p8 scanline_type;

    x = mapAndScaleX(x); y = mapAndScaleY(y);
    width *= m_scaleFactor; height *= m_scaleFactor;

    scanline_type sl;
    agg::rasterizer_scanline_aa<> ras;

    agg::rounded_rect rr(x, y, x + width, y + height, radius);
    rr.normalize_radius();

    ras.add_path(rr);

    assert(m_imageData.bitCount == 32);

    agg::rendering_buffer buf(m_imageData.buff, m_imageData.width, m_imageData.height, m_imageData.stride);
    pixfmt pixf(buf);
    renderer_mclip rb(pixf);
    rb.add_clip_box(m_rcClipScaleMaped.left, m_rcClipScaleMaped.top, m_rcClipScaleMaped.right, m_rcClipScaleMaped.bottom);

    agg::rgba clr(clrFill.r() / (double)255, clrFill.g() / (double)255,
        clrFill.b() / (double)255, clrFill.a() * m_nOpacityPainting / 255 / (double)255);

    agg::render_scanlines_aa_solid(ras, sl, rb, clr);
}

void CRawGraph::fillPath(const VecPoints &points, const CColor &clrFill) {
    if (m_gpu && points.size() >= 3) {
        gpuPrepareDraw();
        std::vector<float> xy(points.size() * 2);
        for (size_t i = 0; i < points.size(); ++i) {
            xy[i * 2] = mapAndScaleX((float)points[i].x);
            xy[i * 2 + 1] = mapAndScaleY((float)points[i].y);
        }
        if (isConvexPath(points) || isStarConvexPath(points)) {
            m_gpu->fillConvex(xy.data(), (int)points.size(), clrFill, BPM_BLEND, m_nOpacityPainting);
            return;
        }
        std::vector<float> tris;
        if (triangulatePolygon(xy.data(), (int)points.size(), tris) && tris.size() >= 6) {
            m_gpu->fillTriangles(tris.data(), (int)tris.size() / 2, clrFill, BPM_BLEND, m_nOpacityPainting);
            return;
        }
        CRawGraph *scratch = gpuScratchForCpuDraw();
        if (scratch) {
            scratch->fillPath(points, clrFill);
            return;
        }
    }
    typedef agg::scanline_p8 scanline_type;

    agg::path_storage path;
    scanline_type sl;
    agg::rasterizer_scanline_aa<> ras;

    path.move_to(mapAndScaleX(points[0].x), mapAndScaleX(points[0].y));
    for (int i = 1; i < points.size(); i++) {
        path.line_to(mapAndScaleX(points[i].x), mapAndScaleX(points[i].y));
    }
    path.close_polygon();

    ras.add_path(path);

    assert(m_imageData.bitCount == 32);

    agg::rendering_buffer buf(m_imageData.buff, m_imageData.width, m_imageData.height, m_imageData.stride);
    pixfmt pixf(buf);
    renderer_mclip rb(pixf);
    rb.add_clip_box(m_rcClipScaleMaped.left, m_rcClipScaleMaped.top, m_rcClipScaleMaped.right, m_rcClipScaleMaped.bottom);

    agg::rgba clr(clrFill.r() / (double)255, clrFill.g() / (double)255,
        clrFill.b() / (double)255, clrFill.a() * m_nOpacityPainting / 255 / (double)255);

    agg::render_scanlines_aa_solid(ras, sl, rb, clr);
}

void CRawGraph::fillConvexLogical(const float *xy, int count, const CColor &clrFill) {
    if (!xy || count < 3) {
        return;
    }
    if (m_gpu) {
        gpuPrepareDraw();
        float stackXy[128];
        std::vector<float> heapXy;
        float *phys = stackXy;
        if (count > 64) {
            heapXy.resize((size_t)count * 2);
            phys = heapXy.data();
        }
        for (int i = 0; i < count; ++i) {
            phys[i * 2] = mapAndScaleX(xy[i * 2]);
            phys[i * 2 + 1] = mapAndScaleY(xy[i * 2 + 1]);
        }
        m_gpu->fillConvex(phys, count, clrFill, BPM_BLEND, m_nOpacityPainting);
        return;
    }
    VecPoints poly;
    poly.reserve((size_t)count);
    for (int i = 0; i < count; ++i) {
        poly.push_back(CPoint((int)std::lround(xy[i * 2]), (int)std::lround(xy[i * 2 + 1])));
    }
    fillPath(poly, clrFill);
}

void CRawGraph::setPen(const CRawPen &pen) {
    m_pen = pen;
    m_pen.m_nWidth *= m_scaleFactor;
}

void CRawGraph::getClipBoundBox(CRect &rc) {
    rc = m_rcClip;
}

void CRawGraph::setClipBoundBox(const CRect &rc) {
    m_rcClip.intersect(rc);
    m_rcClipScaleMaped.intersect(scale(rc));
}

void CRawGraph::resetClipBoundBox(const CRect &rc) {
    if (rc.empty()) {
        m_rcClip.setEmpty();
        m_rcClipScaleMaped.setEmpty();
        return;
    }

    m_rcClip = rc;
    m_rcClip.offsetRect(m_ptOrigin.x, m_ptOrigin.y);
    m_rcClipScaleMaped = scale(m_rcClip);
}

void CRawGraph::clearClipBoundBox() {
    m_rcClip.setLTWH(-m_ptOrigin.x, -m_ptOrigin.y, m_width, m_height);
    m_rcClipScaleMaped = scale(m_rcClip);
}

bool CRawGraph::textOut(float x, float y, cstr_t szText, size_t nLen) {
    if (nLen == -1) {
        nLen = strlen(szText);
    }

    if (m_rawBmpFont) {
        return m_rawBmpFont->textOut(this, x, y, m_clrText, szText, nLen, m_bAlphaChannelEnabled);
    }
    return false;
}

bool CRawGraph::drawTextClip(cstr_t szText, size_t nLen, const CRect &rcPos, float xLeftClipOffset) {
    if (nLen == -1) {
        nLen = strlen(szText);
    }

    if (m_rawBmpFont) {
        return m_rawBmpFont->drawTextClip(this, rcPos.left, rcPos.top, rcPos.right - rcPos.left, xLeftClipOffset, m_clrText, szText, nLen, m_bAlphaChannelEnabled);
    }
    return false;
}

bool CRawGraph::textOutOutlined(float x, float y, cstr_t szText, size_t nLen, const CColor &clrText, const CColor &clrBorder) {
    if (nLen == -1) {
        nLen = strlen(szText);
    }

    if (m_rawBmpFont) {
        return m_rawBmpFont->outlinedTextOut(this, x, y, clrText, clrBorder, szText, nLen, m_bAlphaChannelEnabled);
    }
    return false;
}

bool CRawGraph::drawTextClipOutlined(cstr_t szText, size_t nLen, const CRect &rcPos, const CColor &clrText, const CColor &clrBorder, float xLeftClipOffset) {
    if (nLen == -1) {
        nLen = strlen(szText);
    }

    if (m_rawBmpFont) {
        return m_rawBmpFont->outlinedDrawTextClip(this, rcPos.left, rcPos.top, rcPos.right - rcPos.left, xLeftClipOffset, clrText, clrBorder, szText, nLen, m_bAlphaChannelEnabled);
    }
    return false;
}

bool CRawGraph::drawTextOutlined(cstr_t szText, size_t nLen, const CRect &rcPos, const CColor &clrText, const CColor &clrBorder, uint32_t uFormat) {
    if (nLen == -1) {
        nLen = strlen(szText);
    }

    if (m_rawBmpFont) {
        return m_rawBmpFont->outlinedDrawTextEx(this, rcPos, clrText, clrBorder, szText, nLen, uFormat, m_bAlphaChannelEnabled);
    }

    return false;
}

bool CRawGraph::drawText(cstr_t szText, size_t nLen, const CRect &rcPos, uint32_t uFormat) {
    if (nLen == -1) {
        nLen = strlen(szText);
    }

    if (m_rawBmpFont) {
        return m_rawBmpFont->drawTextEx(this, rcPos, m_clrText, szText, nLen, uFormat, m_bAlphaChannelEnabled);
    }

    return false;
}

bool CRawGraph::getTextExtentPoint32(cstr_t szText, size_t nLen, CSize *pSize) {
    if (nLen == -1) {
        nLen = strlen(szText);
    }

    if (m_rawBmpFont) {
        return m_rawBmpFont->getTextExtentPoint32(szText, nLen, pSize);
    }

    return false;
}

void CRawGraph::setFont(CRawBmpFont *font) {
    assert(font);
    if (!font) {
        return;
    }

    font->setScaleFactor(m_scaleFactor);
    m_rawBmpFont = font;
}

void CRawGraph::resetAlphaChannel(uint8_t alpha, const CRect &rcDst) {
    if (!m_bAlphaChannelEnabled) {
        return;
    }

    assert(m_imageData.bitCount == 32);

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }
    if (m_gpu) {
        gpuPrepareDraw();
        m_gpu->applyEffect(x, y, xMax, yMax, 1, 0.f, 0.f, true, alpha / 255.f, CColor());
        return;
    }
    int strideModify = (xMax - x) * PIX_SIZE;

    // Modify alpha channel directly
    uint8_t *row = m_imageData.pixPtr(x, y) + PIX_A;
    for (; y < yMax; y++) {
        uint8_t *end = row + strideModify;
        for (uint8_t *p = row; p < end; p += PIX_SIZE) {
            *p = alpha;
        }
        row += m_imageData.stride;
    }
}

void CRawGraph::multiplyAlpha(uint8_t alpha, const CRect &rcDst) {
    if (!m_bAlphaChannelEnabled) {
        return;
    }

    assert(m_imageData.bitCount == 32);

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }
    if (m_gpu) {
        gpuPrepareDraw();
        m_gpu->applyEffect(x, y, xMax, yMax, 2, 0.f, 0.f, true, alpha / 256.f, CColor());
        return;
    }
    // PIX_SIZE is the pixel size(rgba).
    int strideModify = (xMax - x) * PIX_SIZE;

    uint8_t *row = m_imageData.pixPtr(x, y);
    for (; y < yMax; y++) {
        uint8_t *end = row + strideModify;
        for (uint8_t *p = row; p < end; p ++) {
            *p = (uint8_t)((*p * alpha) / 256);
        }
        row += m_imageData.stride;
    }
}

void CRawGraph::vertAlphaFadeOut(const CRect &rcDst, bool bTop) {
    if (!m_bAlphaChannelEnabled) {
        return;
    }

    assert(m_imageData.bitCount == 32);

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }
    int strideModify = (xMax - x) * PIX_SIZE;

    float fStep = (float)1 / scale(rcDst.height()), fStart;
    if (bTop) {
        fStart = 0;
    } else {
        fStep = -fStep;
        fStart = 1;
    }

    fStart += fStep * (y - mapAndScaleY(rcDst.top));
    assert(fStart <= 1.0 && fStart >= 0.0);
    if (m_gpu) {
        gpuPrepareDraw();
        const float t1 = fStart + fStep * float(yMax - y);
        m_gpu->applyEffect(x, y, xMax, yMax, 3, fStart, t1, true, 0.f, CColor());
        return;
    }

    // PIX_SIZE is the pixel size(rgba).
    uint8_t *row = m_imageData.pixPtr(x, y);
    for (; y < yMax; y++) {
        uint8_t *end = row + strideModify;
        for (uint8_t *p = row; p < end; p ++) {
            *p = (uint8_t)(*p * fStart);
        }
        row += m_imageData.stride;
        fStart += fStep;
    }
}

void CRawGraph::vertFadeOut(const CRect &rcDst, const CColor &clrBg, bool bTop) {
    assert(m_imageData.bitCount == 32);
    if (rcDst.empty()) {
        return;
    }

    int a = clrBg.getAlpha() * m_nOpacityPainting / 255;
    int r = clrBg.r() * a / 255;
    int g = clrBg.g() * a / 255;
    int b = clrBg.b() * a / 255;

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }

    int strideModify = (xMax - x) * PIX_SIZE;

    int nFadeRange = scale(rcDst.height());
    int nFadeStart = y - mapAndScaleY(rcDst.top);

    if (!bTop) {
        nFadeStart = nFadeRange - nFadeStart;
    }
    if (m_gpu) {
        gpuPrepareDraw();
        CColor premul(RGB(r, g, b), (uint8_t)a);
        const float t0 = nFadeRange > 0 ? float(nFadeStart) / float(nFadeRange) : 0.f;
        const int nFadeEnd = bTop ? nFadeStart + (yMax - y) : nFadeStart - (yMax - y);
        const float t1 = nFadeRange > 0 ? float(nFadeEnd) / float(nFadeRange) : 0.f;
        m_gpu->applyEffect(x, y, xMax, yMax, 4, t0, t1, true, 0.f, premul);
        return;
    }

    uint8_t *row = m_imageData.pixPtr(x, y);
    for (; y < yMax; y++) {
        uint8_t *end = row + strideModify;
        for (uint8_t *p = row; p < end; p += PIX_SIZE) {
            p[PIX_B] = (uint8_t)((p[PIX_B] - b) * nFadeStart / nFadeRange + b);
            p[PIX_G] = (uint8_t)((p[PIX_G] - g) * nFadeStart / nFadeRange + g);
            p[PIX_R] = (uint8_t)((p[PIX_R] - r) * nFadeStart / nFadeRange + r);
            p[PIX_A] = (uint8_t)((p[PIX_A] - a) * nFadeStart / nFadeRange + a);
        }
        row += m_imageData.stride;
        if (bTop) {
            nFadeStart++;
        } else {
            nFadeStart--;
        }
    }
}


void CRawGraph::horzAlphaFadeOut(const CRect &rcDst, bool bLeft) {
    if (!m_bAlphaChannelEnabled) {
        return;
    }

    assert(m_imageData.bitCount == 32);

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }
    int strideModify = (xMax - x) * PIX_SIZE;

    float fStep = (float)1 / scale(rcDst.width()), fStart;
    if (bLeft) {
        fStart = 0;
    } else {
        fStep = -fStep;
        fStart = 1;
    }

    fStart += fStep * (x - mapAndScaleX(rcDst.left));
    assert(fStart <= 1.0 && fStart >= 0.0);
    if (m_gpu) {
        gpuPrepareDraw();
        const float t1 = fStart + fStep * float(xMax - x);
        m_gpu->applyEffect(x, y, xMax, yMax, 5, fStart, t1, false, 0.f, CColor());
        return;
    }

    uint8_t *row = m_imageData.pixPtr(x, y);
    for (; y < yMax; y++) {
        float f = fStart;

        uint8_t *end = row + strideModify;
        for (uint8_t *p = row; p < end; p += PIX_SIZE) {
            p[PIX_B] = (uint8_t)(p[PIX_B] * f);
            p[PIX_G] = (uint8_t)(p[PIX_G] * f);
            p[PIX_R] = (uint8_t)(p[PIX_R] * f);
            p[PIX_A] = (uint8_t)(p[PIX_A] * f);
            f += fStep;
        }
        row += m_imageData.stride;
    }
}


void CRawGraph::horzFadeOut(const CRect &rcDst, const CColor &clrBg, bool bLeft) {
    assert(m_imageData.bitCount == 32);

    int a = clrBg.getAlpha();
    int r = clrBg.r() * a / 255;
    int g = clrBg.g() * a / 255;
    int b = clrBg.b() * a / 255;

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }
    int strideModify = (xMax - x) * PIX_SIZE;

    float fStep = (float)1 / scale(rcDst.width()), fStart;
    if (bLeft) {
        fStart = 0;
    } else {
        fStep = -fStep;
        fStart = 1;
    }

    fStart += fStep * (x - mapAndScaleX(rcDst.left));
    assert(fStart <= 1.0 && fStart >= 0.0);
    if (m_gpu) {
        gpuPrepareDraw();
        CColor premul(RGB(r, g, b), (uint8_t)a);
        const float t1 = fStart + fStep * float(xMax - x);
        m_gpu->applyEffect(x, y, xMax, yMax, 6, fStart, t1, false, 0.f, premul);
        return;
    }

    uint8_t *row = m_imageData.pixPtr(x, y);
    for (; y < yMax; y++) {
        float f = fStart;

        uint8_t *end = row + strideModify;
        for (uint8_t *p = row; p < end; p += PIX_SIZE) {
            p[PIX_B] = (uint8_t)((p[PIX_B] - b) * f + b);
            p[PIX_G] = (uint8_t)((p[PIX_G] - g) * f + g);
            p[PIX_R] = (uint8_t)((p[PIX_R] - r) * f + r);
            p[PIX_A] = (uint8_t)((p[PIX_A] - a) * f + a);
            f += fStep;
        }
        row += m_imageData.stride;
    }
}

void CRawGraph::fillRectXOR(const CRect &rcDst, const CColor &clrFill) {
    assert(m_imageData.bitCount == 32);

    uint8_t r = clrFill.r(), g = clrFill.g(), b = clrFill.b();

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }
    if (m_gpu) {
        gpuPrepareDraw();
        m_gpu->applyEffect(x, y, xMax, yMax, 7, 0.f, 0.f, true, 0.f, clrFill);
        return;
    }
    int strideModify = (xMax - x) * PIX_SIZE;

    uint8_t *row = m_imageData.pixPtr(x, y);
    for (; y < yMax; y++) {
        uint8_t *end = row + strideModify;
        for (uint8_t *p = row; p < end; p += PIX_SIZE) {
            p[PIX_B] = p[PIX_B] ^ b;
            p[PIX_G] = p[PIX_G] ^ g;
            p[PIX_R] = p[PIX_R] ^ r;
        }
        row += m_imageData.stride;
    }
}


template<class _PixRGBBlender, class _PixAlphaBlender>
void fillRectMask(RawImageData *pImage, int x, int y, int xMax, int yMax, RawImageData *pImageMask, int xMask, int yMask, uint8_t *srcPixel) {
    int nPixSizeMask;

    assert(pImage->bitCount == 32);
    const int nPixSize = 4;

    if (pImageMask->bitCount == 32) {
        nPixSizeMask = 4;
    } else if (pImageMask->bitCount == 24) {
        nPixSizeMask = 3;
    } else {
        assert(0);
        return;
    }

    int strideModify = (xMax - x) * nPixSize;

    uint8_t *row = pImage->pixPtr(x, y);
    uint8_t *pRowMask = pImageMask->pixPtr(xMask, yMask);
    for (; y < yMax; y++) {
        uint8_t *end = row + strideModify;
        uint8_t *pMask = pRowMask;
        for (uint8_t *p = row; p < end; p += nPixSize, pMask += nPixSizeMask) {
            if (pMask[3] != 0) {
                _PixRGBBlender::blend(p, srcPixel, pMask);
                _PixAlphaBlender::blend(p, srcPixel, pMask);
            }
        }
        row += pImage->stride;
        pRowMask += pImageMask->stride;
    }
}

void CRawGraph::fillRect(const CRect &rcDst, CRawImage &imageMask, const CRect &rcMask, const CColor &clrFill, BlendPixMode bpm) {
    assert(m_imageData.bitCount == 32);

    uint8_t srcPixel[4];

    srcPixel[PIX_R] = clrFill.r() * clrFill.getAlpha() / 255;
    srcPixel[PIX_G] = clrFill.g() * clrFill.getAlpha() / 255;
    srcPixel[PIX_B] = clrFill.b() * clrFill.getAlpha() / 255;
    srcPixel[PIX_A] = clrFill.getAlpha();

    if (!imageMask.isValid()) {
        return;
    }

    RawImageData *maskImageData = imageMask.getRawImageData(getScaleFactor()).get();
    if (maskImageData->pixFormat != PF_RGBA32) {
        return;
    }

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }

    CRect realRcMask = scale(rcMask);

    if (!m_bAlphaChannelEnabled) {
        bpm &= ~BPM_CHANNEL_ALPHA;
    }

    // Fill region must be within mask image
    if (xMax - x > realRcMask.width()) {
        xMax = realRcMask.width() + x;
    }
    if (yMax - y > realRcMask.height()) {
        yMax = realRcMask.height() + y;
    }

    int xSrc = realRcMask.left, ySrc = realRcMask.top;

    if (m_gpu) {
        gpuPrepareDraw();
        m_gpu->fillMask(x, y, xMax, yMax, maskImageData, xSrc, ySrc, clrFill, bpm, m_nOpacityPainting);
        return;
    }

    if (isFlagSet(bpm, BPM_OP_BLEND)) {
        // blend
        if (isFlagSet(bpm, BPM_CHANNEL_RGB)) {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRectMask<mask_blend_rgb, mask_blend_alpha>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            } else {
                ::fillRectMask<mask_blend_rgb, mask_blend_copy_none>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            }
        } else {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRectMask<mask_blend_copy_none, mask_blend_alpha>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            }
        }
    } else if (isFlagSet(bpm, BPM_OP_MULTIPLY)) {
        // Multiply
        if (isFlagSet(bpm, BPM_CHANNEL_RGB)) {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRectMask<mask_multiply_rgb, mask_multiply_alpha>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            } else {
                ::fillRectMask<mask_multiply_rgb, mask_blend_copy_none>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            }
        } else {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRectMask<mask_blend_copy_none, mask_multiply_alpha>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            }
        }
    } else {
        // copy
        if (isFlagSet(bpm, BPM_CHANNEL_RGB)) {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRectMask<mask_copy_rgb, mask_copy_alpha>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            } else {
                ::fillRectMask<mask_copy_rgb, mask_blend_copy_none>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            }
        } else {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRectMask<mask_blend_copy_none, mask_copy_alpha>(&m_imageData, x, y, xMax, yMax, maskImageData, xSrc, ySrc, srcPixel);
            }
        }
    }
}


template<class _PixRGBBlender, class _PixAlphaBlender, class _PixRGBBlender_Opacity, class _PixAlphaBlender_Opacity>
void fillRect(RawImageData *pImage, int x, int y, int xMax, int yMax, uint8_t *srcPixel, uint8_t alpha) {
    assert(pImage->bitCount == 32);
    const int nPixSize = 4;

    int strideModify = (xMax - x) * nPixSize;
    uint8_t *row = pImage->pixPtr(x, y);

    if (alpha == 255) {
        for (; y < yMax; y++) {
            uint8_t *end = row + strideModify;
            for (uint8_t *p = row; p < end; p += nPixSize) {
                _PixRGBBlender::blend(p, srcPixel);
                _PixAlphaBlender::blend(p, srcPixel);
            }
            row += pImage->stride;
        }
    } else {
        for (; y < yMax; y++) {
            uint8_t *end = row + strideModify;
            for (uint8_t *p = row; p < end; p += nPixSize) {
                _PixRGBBlender_Opacity::blend(p, srcPixel, alpha);
                _PixAlphaBlender_Opacity::blend(p, srcPixel, alpha);
            }
            row += pImage->stride;
        }
    }
}

void fillRect(RawImageData *pImage, int x, int y, int xMax, int yMax, const CColor &clrFill, BlendPixMode bpm, int nOpacityFill) {
    assert(pImage);
    assert(pImage->width >= xMax && pImage->height >= yMax);

    uint8_t srcPixel[4];
    srcPixel[PIX_R] = clrFill.r() * clrFill.getAlpha() / 255;
    srcPixel[PIX_G] = clrFill.g() * clrFill.getAlpha() / 255;
    srcPixel[PIX_B] = clrFill.b() * clrFill.getAlpha() / 255;
    srcPixel[PIX_A] = clrFill.getAlpha();

    if (isFlagSet(bpm, BPM_OP_BLEND)) {
        // blend
        if (isFlagSet(bpm, BPM_CHANNEL_RGB)) {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRect<blend_rgb, blend_alpha, blend_rgb_opacity, blend_alpha_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
            } else {
                ::fillRect<blend_rgb, blend_copy_none, blend_rgb_opacity, blend_copy_none_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
            }
        } else {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRect<blend_copy_none, blend_alpha, blend_copy_none_opacity, blend_alpha_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
            }
        }
    } else if (isFlagSet(bpm, BPM_OP_MULTIPLY)) {
        // Multiply
        if (isFlagSet(bpm, BPM_CHANNEL_RGB)) {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRect<multiply_rgb, multiply_alpha, multiply_rgb_opacity, multiply_alpha_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
            } else {
                ::fillRect<multiply_rgb, blend_copy_none, multiply_rgb_opacity, blend_copy_none_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
            }
        } else {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRect<blend_copy_none, multiply_alpha, blend_copy_none_opacity, multiply_alpha_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
            }
        }
    } else {
        // copy
        if (isFlagSet(bpm, BPM_CHANNEL_RGB)) {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRect<copy_rgb, copy_alpha, copy_rgb_opacity, copy_alpha_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
            } else {
                ::fillRect<copy_rgb, blend_copy_none, copy_rgb_opacity, blend_copy_none_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
                // FillRectCopyRGB(pImage, x, y, xMax, yMax, srcPixel);
            }
        } else {
            if (isFlagSet(bpm, BPM_CHANNEL_ALPHA)) {
                ::fillRect<blend_copy_none, copy_alpha, blend_copy_none_opacity, copy_alpha_opacity>(pImage, x, y, xMax, yMax, srcPixel, nOpacityFill);
            }
        }
    }
}

void CRawGraph::fillRect(const CRect &rcDst, const CColor &clrFill, BlendPixMode bpm) {
    assert(m_imageData.bitCount == 32);

    int x, y, xMax, yMax;
    if (!clipMapScaleRect(rcDst, x, y, xMax, yMax)) {
        return;
    }

    if (!m_bAlphaChannelEnabled) {
        bpm &= ~BPM_CHANNEL_ALPHA;
    }

    if (m_gpu) {
        gpuPrepareDraw();
        m_gpu->fillRect(x, y, xMax, yMax, clrFill, bpm, m_nOpacityPainting);
        return;
    }

    ::fillRect(&m_imageData, x, y, xMax, yMax, clrFill, bpm, m_nOpacityPainting);
}

void CRawGraph::fillRectPhysical(int x, int y, int xMax, int yMax, const CColor &clrFill, BlendPixMode bpm) {
    assert(m_imageData.bitCount == 32);

    x = max(x, (int)m_rcClipScaleMaped.left);
    y = max(y, (int)m_rcClipScaleMaped.top);
    xMax = min(xMax, (int)m_rcClipScaleMaped.right);
    yMax = min(yMax, (int)m_rcClipScaleMaped.bottom);
    if (x >= xMax || y >= yMax) {
        return;
    }

    if (!m_bAlphaChannelEnabled) {
        bpm &= ~BPM_CHANNEL_ALPHA;
    }

    if (m_gpu) {
        gpuPrepareDraw();
        m_gpu->fillRect(x, y, xMax, yMax, clrFill, bpm, m_nOpacityPainting);
        return;
    }

    ::fillRect(&m_imageData, x, y, xMax, yMax, clrFill, bpm, m_nOpacityPainting);
}

void CRawGraph::bltImage(int xDest, int yDest, int widthDest, int heightDest, RawImageData *image, int xSrc, int ySrc, BlendPixMode bpm, int nOpacitySrc)
{
    assert(image);

    // 逻辑 → 物理：与 create()/toPhysical 一致用四舍五入，避免非整型 DPI 下截断少一截。
    xDest = (int)lround((xDest + m_ptOrigin.x) * m_scaleFactor);
    yDest = (int)lround((yDest + m_ptOrigin.y) * m_scaleFactor);
    widthDest = (int)lround(widthDest * m_scaleFactor);
    heightDest = (int)lround(heightDest * m_scaleFactor);
    xSrc = (int)lround(xSrc * m_scaleFactor);
    ySrc = (int)lround(ySrc * m_scaleFactor);

    widthDest = min(widthDest, (int)image->width);
    heightDest = min(heightDest, (int)image->height);

    CRect rcDst = m_rcClipScaleMaped;

    // get the clip box to copy
    rcDst.right = min((int)rcDst.right, xDest + widthDest);
    rcDst.bottom = min((int)rcDst.bottom, yDest + heightDest);

    // determine the start position of Graph, image, mask.
    if (xDest >= rcDst.left) {
        rcDst.left = xDest;
    } else {
        xSrc += rcDst.left - xDest;
    }
    if (yDest >= rcDst.top) {
        rcDst.top = yDest;
    } else {
        ySrc += rcDst.top - yDest;
    }

    if (rcDst.empty()) {
        return;
    }

    if (!getEnableAlphaChannel()) {
        bpm &= ~BPM_CHANNEL_ALPHA;
    }

    if (m_gpu) {
        gpuPrepareDraw();
        int opacity = nOpacitySrc * m_nOpacityPainting / 255;
        m_gpu->blt(rcDst.left, rcDst.top, rcDst.width(), rcDst.height(),
            image, xSrc, ySrc, bpm, opacity, false);
        return;
    }

    bltRawImage(CRawGraphData::getRawBuff(), rcDst, image, xSrc, ySrc, bpm, getOpacityPainting());
}

void CRawGraph::stretchBltImage(int xDest, int yDest, int widthDest, int heightDest, RawImageData *image,
    float xSrc, float ySrc, float widthSrc, float heightSrc, BlendPixMode bpm, int nOpacitySrc, float rotateRad) {
    if (!image) {
        return;
    }
    if (m_gpu) {
        gpuPrepareDraw();
        int x = (int)lround((xDest + m_ptOrigin.x) * m_scaleFactor);
        int y = (int)lround((yDest + m_ptOrigin.y) * m_scaleFactor);
        int w = (int)lround(widthDest * m_scaleFactor);
        int h = (int)lround(heightDest * m_scaleFactor);
        m_gpu->blt(x, y, w, h, image, (int)lround(xSrc * m_scaleFactor), (int)lround(ySrc * m_scaleFactor),
            bpm, nOpacitySrc, true, (int)lround(widthSrc * m_scaleFactor), (int)lround(heightSrc * m_scaleFactor),
            rotateRad);
        return;
    }

    CRect rcDst(xDest, yDest, xDest + widthDest, yDest + heightDest);
    rcDst.left = (int)lround(rcDst.left * m_scaleFactor);
    // CPU 拉伸仍走原 CRawImage 路径；此函数主要给 GPU 使用。
    (void)rcDst;
    (void)widthSrc;
    (void)heightSrc;
}

CPoint CRawGraph::resetOrigin(const CPoint &ptOrg) {
    // 重置 origin
    auto ptOrgOld = m_ptOrigin;

    // 先恢复 clipBox 的 origin
    m_rcClip.offsetRect(-m_ptOrigin.x, -m_ptOrigin.y);

    // 设置新的
    m_rcClip.offsetRect(ptOrg.x, ptOrg.y);
    m_rcClipScaleMaped = scale(m_rcClip);

    m_ptOrigin = ptOrg;

    return ptOrgOld;
}

void CRawGraph::mapAndScale(CRect &r) const {
    r.left = mapAndScaleX(r.left);
    r.top = mapAndScaleY(r.top);
    r.right = mapAndScaleX(r.right);
    r.bottom = mapAndScaleY(r.bottom);
}

bool CRawGraph::clipMapScaleRect(const CRect &rc, int &x, int &y, int &xMax, int &yMax) {
    x = max(rc.left, m_rcClip.left);
    y = max(rc.top, m_rcClip.top);

    xMax = min(rc.right, m_rcClip.right);
    if (xMax < x) {
        xMax = x;
    }

    yMax = min(rc.bottom, m_rcClip.bottom);
    if (yMax < y) {
        yMax = y;
    }

    x = mapAndScaleX(x);
    y = mapAndScaleY(y);
    xMax = mapAndScaleX(xMax);
    yMax = mapAndScaleY(yMax);

    return x < xMax && y < yMax;
}
