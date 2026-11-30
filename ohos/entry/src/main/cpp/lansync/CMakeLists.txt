# HarmonyOS NAPI wrapper around liblan_sync.
# DevEco / hvigor 构建时由本文件（或 entry/hvigorfile）自动调用 tools/build_lan_sync_ohos.sh。

cmake_minimum_required(VERSION 3.16)
project(lansync_napi)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})
if(DEFINED PACKAGE_FIND_FILE)
    include(${PACKAGE_FIND_FILE})
endif()

# OHOS_ARCH 由 DevEco 传入：arm64-v8a / armeabi-v7a / x86_64
if(NOT DEFINED OHOS_ARCH OR OHOS_ARCH STREQUAL "")
    set(OHOS_ARCH "arm64-v8a")
endif()

# lansync/ → cpp → main → src → entry → ohos → repo root
set(REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../..")
set(BUILD_LAN_SYNC_SH "${REPO_ROOT}/tools/build_lan_sync_ohos.sh")
# 产物目录：ohos/entry/libs/<abi>/
set(LAN_SYNC_LIB_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../../libs/${OHOS_ARCH}")

# 配置阶段自动确保 liblan_sync（脚本在已有产物时会快速跳过）
if(EXISTS "${BUILD_LAN_SYNC_SH}")
    message(STATUS "Ensuring liblan_sync for ${OHOS_ARCH} via tools/build_lan_sync_ohos.sh ...")
    execute_process(
        COMMAND bash "${BUILD_LAN_SYNC_SH}" "${OHOS_ARCH}"
        WORKING_DIRECTORY "${REPO_ROOT}"
        RESULT_VARIABLE _lan_sync_rc
        OUTPUT_VARIABLE _lan_sync_out
        ERROR_VARIABLE _lan_sync_err
    )
    if(NOT _lan_sync_rc EQUAL 0)
        message(WARNING "build_lan_sync_ohos.sh failed (rc=${_lan_sync_rc}).\n${_lan_sync_out}${_lan_sync_err}")
    else()
        message(STATUS "${_lan_sync_out}")
    endif()
else()
    message(WARNING "tools/build_lan_sync_ohos.sh not found at ${BUILD_LAN_SYNC_SH}")
endif()

add_library(lansync SHARED napi_init.cpp)
target_include_directories(lansync PRIVATE
    ${NATIVERENDER_ROOT_PATH}
    ${NATIVERENDER_ROOT_PATH}/include
    ${REPO_ROOT}/lan-sync-protocol/include
)

# 优先静态链接 .a，避免运行时再找 liblan_sync.so
if(EXISTS "${LAN_SYNC_LIB_DIR}/liblan_sync.a")
    target_link_libraries(lansync PUBLIC
        "${LAN_SYNC_LIB_DIR}/liblan_sync.a"
        ace_napi.z
        libhilog_ndk.z.so
        uv
        dl
        m
    )
elseif(EXISTS "${LAN_SYNC_LIB_DIR}/liblan_sync.so")
    target_link_directories(lansync PRIVATE ${LAN_SYNC_LIB_DIR})
    target_link_libraries(lansync PUBLIC lan_sync ace_napi.z libhilog_ndk.z.so)
else()
    message(WARNING "liblan_sync not found under ${LAN_SYNC_LIB_DIR}; building NAPI stub (LANSYNC_STUB=1)")
    target_compile_definitions(lansync PRIVATE LANSYNC_STUB=1)
    target_link_libraries(lansync PUBLIC ace_napi.z)
endif()
