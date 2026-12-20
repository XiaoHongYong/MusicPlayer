#pragma once

#include "../Window/WindowTypes.h"

class CRawGraph;
class GpuCanvas;
class RawImageData;

// 桌面 UI 硬件加速（bgfx）。初始化失败或用户关闭时，全部走原 CPU 画布。
namespace GpuRender {

bool isCompiled();
bool isEnabledPreference();
void setEnabledPreference(bool enabled);

// 首次需要 GPU 窗口时初始化；失败则永久回退 CPU。
bool ensureInit(WindowHandle windowHandle, int physWidth, int physHeight);
bool isActive();
void shutdown();

WindowHandle mainHandle();
void *nativeDrawable(WindowHandle windowHandle);
void releaseImageTexture(RawImageData *image);

} // namespace GpuRender
