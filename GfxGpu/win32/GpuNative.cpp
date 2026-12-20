#include "../GpuNative.h"

void *gpuNativeDrawable(WindowHandle windowHandle) {
    return (void *)(intptr_t)windowHandle;
}

void gpuNativeRestore(WindowHandle) {
}
