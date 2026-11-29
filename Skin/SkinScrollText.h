#pragma once

#include <vector>


class CSkinWnd;
class CSkinScrollText;

// 同一 CSkinWnd 内所有 ScrollText 共用一份 ping-pong 时钟：同速度、同方向、按最长行程掉头。
class CSkinScrollTextClock {
public:
    void attachSkin(CSkinWnd *pSkin, int nTimerId);
    void syncMember(CSkinScrollText *p, int nMaxScroll, bool bTextWidthChanged);
    void removeMember(CSkinScrollText *p);
    int getDrawOffset(const CSkinScrollText *p, int nVisibleWidth) const;
    void onTimer();
    void stop();

protected:
    bool isActiveMember(CSkinScrollText *p) const;
    int calcMaxTravel() const;
    void startTimer();
    void stopTimer();

    CSkinWnd                    *m_pSkin = nullptr;
    int                         m_nTimerId = 0;
    bool                        m_bTimerOn = false;
    int                         m_nPos = 0;
    bool                        m_bToLeft = true;
    int                         m_nMaxTravel = 0;
    std::vector<CSkinScrollText *> m_members;
};

class CSkinScrollText : public CSkinStaticText {
    UIOBJECT_CLASS_NAME_DECLARE(CSkinStaticText)
    friend class CSkinScrollTextClock;
public:
    CSkinScrollText();
    virtual ~CSkinScrollText();

    void draw(CRawGraph *canvas) override;

    //     bool setProperty(cstr_t szProperty, cstr_t szValue) override;
    //     void enumProperties(CUIObjProperties &listProperties);

    //    void onCreate();

    bool onLButtonUp(uint32_t nFlags, CPoint point) override;
    bool onLButtonDown(uint32_t nFlags, CPoint point) override;

    void onTimer(int nId) override;

    int getScrollVisibleWidth() const { return m_rcObj.width() - m_nLeftMargin; }

protected:
    // 滚动文本的整串离屏缓存 + 缓存签名，见 getOrBuildTextCache()。
    CRawGraph *getOrBuildTextCache(CRawGraph *canvas);

    // 当前帧的水平滚动偏移；draw() 与时钟共用，保证偏移不变即画面不变。
    int getDrawOffset(int nVisibleWidth) const;

    int                         m_nWidthText;
    int                         m_nMaxScroll;

    CRawGraph                   *m_pTextCache;      // 整串离屏渲染（scale 后 backing 空间）
    int                         m_nCacheWidth;      // 构建时的逻辑文本宽
    float                       m_cacheScale = 0.f;
    void                        *m_cacheFont;       // CRawBmpFont* 身份
    CColor                      m_cacheClrTxt, m_cacheClrBorder;
    bool                        m_cacheOutlined;

};
