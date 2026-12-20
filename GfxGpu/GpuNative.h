#pragma once

#include "../Window/WindowTypes.h"

void *gpuNativeDrawable(WindowHandle windowHandle);

// GPU 失败或关闭后，恢复窗口原先的 CPU 绘制视图。
void gpuNativeRestore(WindowHandle windowHandle);
