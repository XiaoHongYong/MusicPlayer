#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include "../GpuNative.h"
#include "../../Window/mac/ViewMacImp.h"

void *gpuNativeDrawable(WindowHandle windowHandle) {
    if (!windowHandle) {
        return nullptr;
    }

    NSWindow *wnd = (NSWindow *)(void *)(intptr_t)windowHandle;
    if (![wnd isKindOfClass:[NSWindow class]]) {
        return nullptr;
    }

    NSView *content = [wnd contentView];
    if ([content isKindOfClass:[ViewMacImp class]]) {
        return (void *)content;
    }

    for (NSView *sub in [content subviews]) {
        if ([sub isKindOfClass:[ViewMacImp class]]) {
            return (void *)sub;
        }
        for (NSView *nested in [sub subviews]) {
            if ([nested isKindOfClass:[ViewMacImp class]]) {
                return (void *)nested;
            }
        }
    }
    return (void *)content;
}

void gpuNativeRestore(WindowHandle windowHandle) {
    NSView *drawable = (NSView *)gpuNativeDrawable(windowHandle);
    if (!drawable || ![drawable isKindOfClass:[NSView class]]) {
        return;
    }

    if ([drawable isKindOfClass:[ViewMacImp class]]) {
        [(ViewMacImp *)drawable cancelGpuPaint];
    }

    // bgfx 会把 NSView 换成 layer-hosting 的 CAMetalLayer，drawRect 不再触发。
    // 回退 CPU 时必须先关掉 wantsLayer 再拆 layer，否则窗口会停在最后一帧 Metal 画面上。
    CALayer *layer = [drawable layer];
    const BOOL metalLayer = (layer != nil && [layer isKindOfClass:[CAMetalLayer class]]);
    if (metalLayer || [drawable wantsLayer]) {
        [drawable setWantsLayer:NO];
        [drawable setLayer:nil];
    }
    [drawable setNeedsDisplay:YES];
}
