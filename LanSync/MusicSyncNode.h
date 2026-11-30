#pragma once

#include "lan_sync.h"

/** 返回接好媒体库 Collection 约定的 HostNodeCallbacks（读写骨架，可渐进替换）。 */
HostNodeCallbacks musicSyncNodeCallbacks(void *userdata = nullptr);
