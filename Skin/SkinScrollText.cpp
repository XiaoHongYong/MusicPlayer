#include "Skin.h"
#include "SkinScrollText.h"
#include <algorithm>


#define TIMER_SPAN_SCROLL   30
#define WIDTH_TXT_STILL            (2000 / TIMER_SPAN_SCROLL)

UIOBJECT_CLASS_NAME_IMP(CSkinScrollText, "ScrollText")

void CSkinScrollTextClock::attachSkin(CSkinWnd *pSkin, int nTimerId) {
    m_pSkin = pSkin;
    m_nTimerId = nTimerId;
}

bool CSkinScrollTextClock::isActiveMember(CSkinScrollText *p) const {
    return p && p->m_nMaxScroll > 0 && p->isVisible() && p->isParentVisible();
}

int CSkinScrollTextClock::calcMaxTravel() const {
    int nMax = 0;
    for (CSkinScrollText *p : m_members) {
        if (isActiveMember(p) && p->m_nMaxScroll > nMax) {
            nMax = p->m_nMaxScroll;
        }
    }
    return nMax;
}

void CSkinScrollTextClock::startTimer() {
    if (m_bTimerOn || !m_pSkin) {
        return;
    }
    m_pSkin->setTimer(m_nTimerId, TIMER_SPAN_SCROLL);
    m_bTimerOn = true;
}

void CSkinScrollTextClock::stopTimer() {
    if (!m_bTimerOn) {
        return;
    }
    if (m_pSkin) {
        m_pSkin->killTimer(m_nTimerId);
    }
    m_bTimerOn = false;
}

void CSkinScrollTextClock::stop() {
    stopTimer();
    m_members.clear();
    m_nPos = 0;
    m_bToLeft = true;
    m_nMaxTravel = 0;
}

void CSkinScrollTextClock::removeMember(CSkinScrollText *p) {
    auto it = std::find(m_members.begin(), m_members.end(), p);
    if (it == m_members.end()) {
        return;
    }
    m_members.erase(it);
    if (p) {
        p->m_nMaxScroll = 0;
    }
    m_nMaxTravel = calcMaxTravel();
    if (m_nMaxTravel <= 0) {
        stopTimer();
        m_nPos = 0;
        m_bToLeft = true;
        return;
    }
    if (m_nPos > m_nMaxTravel + WIDTH_TXT_STILL) {
        m_nPos = m_nMaxTravel + WIDTH_TXT_STILL;
    }
}

void CSkinScrollTextClock::syncMember(CSkinScrollText *p, int nMaxScroll, bool bTextWidthChanged) {
    if (!p) {
        return;
    }

    auto it = std::find(m_members.begin(), m_members.end(), p);
    bool bWasMember = (it != m_members.end());

    if (nMaxScroll <= 0) {
        if (bWasMember) {
            removeMember(p);
        } else {
            p->m_nMaxScroll = 0;
        }
        return;
    }

    p->m_nMaxScroll = nMaxScroll;
    if (!bWasMember) {
        m_members.push_back(p);
    }

    m_nMaxTravel = calcMaxTravel();

    // 已在滚的控件改了文本宽度（换歌等）：整组一起回到起点停顿。
    // 新加入的超宽控件接入当前相位，避免缩窗时把已经在滚的行打回 0。
    if (bWasMember && bTextWidthChanged) {
        m_nPos = 0;
        m_bToLeft = true;
    }

    if (m_nMaxTravel > 0) {
        startTimer();
    }
}

int CSkinScrollTextClock::getDrawOffset(const CSkinScrollText *p, int nVisibleWidth) const {
    if (!m_bTimerOn || m_nPos <= 0 || !p) {
        return 0;
    }

    int nMax = p->m_nWidthText - nVisibleWidth;
    if (nMax <= 0) {
        return 0;
    }
    if (m_nPos >= nMax) {
        return nMax;
    }
    return m_nPos;
}

void CSkinScrollTextClock::onTimer() {
    m_nMaxTravel = calcMaxTravel();
    if (m_nMaxTravel <= 0) {
        stopTimer();
        m_nPos = 0;
        m_bToLeft = true;
        return;
    }

    struct MemberOffset {
        CSkinScrollText             *p;
        int                         nVisible;
        int                         nBefore;
    };
    std::vector<MemberOffset> vChanged;
    vChanged.reserve(m_members.size());
    for (CSkinScrollText *p : m_members) {
        if (!isActiveMember(p)) {
            continue;
        }
        int nVisible = p->getScrollVisibleWidth();
        vChanged.push_back({ p, nVisible, getDrawOffset(p, nVisible) });
    }

    if (m_bToLeft) {
        m_nPos--;
        if (m_nPos <= -WIDTH_TXT_STILL) {
            m_bToLeft = false;
            m_nPos = 0;
        }
    } else {
        m_nPos++;
        if (m_nPos >= m_nMaxTravel + WIDTH_TXT_STILL) {
            m_bToLeft = true;
            m_nPos = m_nMaxTravel;
        }
    }

    for (const MemberOffset &item : vChanged) {
        if (getDrawOffset(item.p, item.nVisible) != item.nBefore) {
            item.p->invalidate();
        }
    }
}

CSkinScrollText::CSkinScrollText() {
    m_nWidthText = 0;
    m_nMaxScroll = 0;

    m_pTextCache = nullptr;
    m_nCacheWidth = -1;
    m_cacheScale = 0.f;
    m_cacheFont = nullptr;
    m_cacheOutlined = false;
}

CSkinScrollText::~CSkinScrollText() {
    if (m_pSkin) {
        m_pSkin->scrollTextClock().removeMember(this);
    }
    delete m_pTextCache;
    m_pTextCache = nullptr;
}
//
// bool CSkinScrollText::onLButtonUp(uint32_t nFlags, CPoint point)
// {
//     if (!m_enable)
//         return false;
//
//     if (m_id != ID_INVALID)
//         m_pSkin->postCustomCommandMsg(m_id);
//
//     return true;
// }

void CSkinScrollText::draw(CRawGraph *canvas) {
    CRawGraph::CClipBoxAutoRecovery clipRecover(canvas);
    canvas->setClipBoundBox(m_rcObj);

    CUIObject::draw(canvas);

    if (m_font.isGood()) {
        canvas->setFont(m_font.getFont());
    }

    CRect rc = m_rcObj;

    rc.left += m_nLeftMargin;
    rc.top = m_rcObj.top + (m_rcObj.height() - m_font.getHeight()) / 2;
    rc.bottom = rc.top + m_font.getHeight();

    CSize size;
    canvas->getTextExtentPoint32(m_strText.c_str(), m_strText.size(), &size);
    size.cx += 3;
    bool bTextWidthChanged = (m_nWidthText != size.cx);
    if (bTextWidthChanged) {
        m_nWidthText = size.cx;
    }

    int nVisibleWidth = rc.width();
    int nMaxScroll = m_nWidthText - nVisibleWidth;
    m_pSkin->scrollTextClock().syncMember(this, nMaxScroll, bTextWidthChanged);

    int nLeftClip = getDrawOffset(nVisibleWidth);

    // 文本未超出可视区时尊重 AlignText（滚动中仍从左裁切）。
    if (nLeftClip == 0 && m_nWidthText < nVisibleWidth) {
        if (isFlagSet(m_dwAlignText, AT_CENTER)) {
            rc.left += (nVisibleWidth - m_nWidthText) / 2;
            rc.right = rc.left + m_nWidthText;
        } else if (isFlagSet(m_dwAlignText, AT_RIGHT)) {
            rc.left += nVisibleWidth - m_nWidthText;
        }
    }

    rc.left -= nLeftClip;

    // 整串先栅格化进离屏缓存，每帧只做一次切片 blt：滚动只改切片原点，不再每帧逐字形重跑 drawGlyph*。
    // 仅当串/字体/颜色/描边开关/scale 变化（换歌、切显示项等）才重建缓存。
    CRawGraph *pCache = getOrBuildTextCache(canvas);
    if (pCache) {
        // 整串缓存里文本像素 i 对应屏幕 (rc.left + nLeftClip) + (i - nLeftClip)：最终文本左端
        // (m_rcObj.left + m_nLeftMargin) 处放第 nLeftClip 个文本像素，窗口正好显示文本的
        // [nLeftClip - m_nLeftMargin … +nVisibleWidth] 这段。因此 blt 目标锚定在减去前的
        // 原始左端 rc.left + nLeftClip，源从第 nLeftClip 个逻辑像素开始，宽度固定为可视窗 nVisibleWidth。
        // 注意 rc.left 上面已 -= nLeftClip：这一处偏移只能作用在目标或源之一，不能两处都算，
        // 否则右移滚动时 blt 覆盖不到窗口右端，文字滚着滚着会整串消失。
        // scale 由 bltImage 统一换算，这里只传逻辑坐标。
        RawImageData *s = pCache->getRawBuff();
        canvas->bltImage(rc.left + nLeftClip, rc.top, nVisibleWidth, rc.height(),
            s, nLeftClip, 0, BPM_BLEND);
        return;
    }
    // 缓存不可用（空文本/离屏构建失败）：回退原动态路径，逐帧重绘字形。
    // 与缓存路径同参：rc.left 已 -= nLeftClip，文本左端本就随滚动左移、窗口左缘自然裁掉
    // 滚出头的部分，因此 xLeftClipOffset 不再按 nLeftClip 额外裁剪（否则偏移算两遍，最右端整串消失）。
    if (m_font.isOutlined()) {
        canvas->drawTextClipOutlined(m_strText.c_str(), (int)m_strText.size(), rc, m_font.getTextColor(m_enable), m_font.getColorOutlined(), 0);
    } else {
        canvas->setTextColor(m_font.getTextColor(m_enable));
        canvas->drawTextClip(m_strText.c_str(), (int)m_strText.size(), rc, 0);
    }
}
//
// bool CSkinScrollText::setProperty(cstr_t szProperty, cstr_t szValue)
// {
//     if (CSkinStaticText::setProperty(szProperty, szValue))
//         return true;
//     else
//         return false;
//
//     return true;
// }
//
// void CSkinScrollText::enumProperties(CUIObjProperties &listProperties)
// {
//     CSkinStaticText::enumProperties(listProperties);
// }
//
// void CSkinScrollText::onCreate()
// {
// //     m_nTimerIDScroll = m_pSkin->registerTimerObject(this, TIMER_SPAN_SCROLL);
// }

CRawGraph *CSkinScrollText::getOrBuildTextCache(CRawGraph *canvas) {
    // 缓存签名：任一输入变化即重建，否则复用。
    void *pFont = m_font.getFont();
    const CColor &clrTxt = m_font.getTextColor(m_enable);
    const CColor &clrBorder = m_font.getColorOutlined();
    float scale = canvas->getScaleFactor();
    bool bOutlined = m_font.isOutlined();

    bool bStale = (m_pTextCache == nullptr)
        || m_cacheScale != scale
        || m_cacheFont != pFont
        || m_nCacheWidth != m_nWidthText
        || m_cacheOutlined != bOutlined
        || !(m_cacheClrTxt == clrTxt)
        || (bOutlined && !(m_cacheClrBorder == clrBorder));

    if (!bStale) {
        return m_pTextCache;
    }

    delete m_pTextCache;
    m_pTextCache = nullptr;

    if (m_nWidthText <= 0 || m_strText.empty()) {
        return nullptr;
    }

    int nH = m_font.getHeight();   // 与 draw() 中 rc 的垂直盒高一致，保证 blt 顶对齐 rc.top 即原摆位

    CRawGraph *pImg = new CRawGraph(canvas->getScaleFactor());
    if (!pImg->create(m_nWidthText, nH, (WindowHandle)0, 32)) {
        delete pImg;
        return nullptr;
    }
    pImg->fillRect(CRect(0, 0, m_nWidthText, nH), CColor(0, 0), BPM_COPY);
    pImg->setFont(m_font.getFont());

    // 与动态路径同参渲染整串（rc 原点化、nLeftClip=0），切片 blt 即与原绘制逐像素一致。
    if (bOutlined) {
        pImg->drawTextClipOutlined(m_strText.c_str(), (int)m_strText.size(), CRect(0, 0, m_nWidthText, nH), clrTxt, clrBorder, 0);
    } else {
        pImg->setTextColor(clrTxt);
        pImg->drawTextClip(m_strText.c_str(), (int)m_strText.size(), CRect(0, 0, m_nWidthText, nH), 0);
    }

    m_pTextCache = pImg;
    m_cacheScale = scale;
    m_cacheFont = pFont;
    m_nCacheWidth = m_nWidthText;
    m_cacheOutlined = bOutlined;
    m_cacheClrTxt = clrTxt;
    m_cacheClrBorder = clrBorder;
    return pImg;
}

bool CSkinScrollText::onLButtonUp(uint32_t nFlags, CPoint point) {
    return true;
}

bool CSkinScrollText::onLButtonDown(uint32_t nFlags, CPoint point) {
    return true;
}

// 当前帧实际使用的水平滚动偏移（逻辑像素），取自窗口共享时钟后再按自身行程钳位。
int CSkinScrollText::getDrawOffset(int nVisibleWidth) const {
    if (!m_pSkin) {
        return 0;
    }
    return m_pSkin->scrollTextClock().getDrawOffset(this, nVisibleWidth);
}

void CSkinScrollText::onTimer(int nId) {
    // 滚动改由 CSkinWnd 上的共享时钟驱动；保留空实现以免派生类仍转发到这里。
    (void)nId;
}
