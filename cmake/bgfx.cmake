# 可选接入 bgfx：third-parties 下存在源码则编译，否则桌面端保持 CPU 画布。
# third-parties/ 本身 gitignore，由开发者本地 clone：
#   git clone --depth 1 https://github.com/bkaradzic/bx.git
#   git clone --depth 1 https://github.com/bkaradzic/bimg.git
#   git clone --depth 1 https://github.com/bkaradzic/bgfx.git

set(MP_BGFX_ROOT "${PROJECT_SOURCE_DIR}/third-parties/bgfx")
set(MP_BX_ROOT "${PROJECT_SOURCE_DIR}/third-parties/bx")
set(MP_BIMG_ROOT "${PROJECT_SOURCE_DIR}/third-parties/bimg")

set(MP_WITH_BGFX OFF)
if(EXISTS "${MP_BGFX_ROOT}/src/amalgamated.cpp"
        AND EXISTS "${MP_BX_ROOT}/src/amalgamated.cpp"
        AND EXISTS "${MP_BIMG_ROOT}/src/image.cpp")
    set(MP_WITH_BGFX ON)
endif()

if(NOT MP_WITH_BGFX)
    message(STATUS "bgfx not found — UI stays on CPU canvas")
    return()
endif()

set(MP_BX_DEBUG 0)
if(CMAKE_BUILD_TYPE MATCHES "Debug")
    set(MP_BX_DEBUG 1)
endif()

set(MP_BGFX_DEFS
    BX_CONFIG_DEBUG=${MP_BX_DEBUG}
    BGFX_CONFIG_MULTITHREADED=1
    BGFX_CONFIG_VIDEO=0
    BIMG_CONFIG_PARSE_ENABLE=0
    BIMG_CONFIG_DECODE_ENABLE=0
)

add_library(bx_STATIC STATIC ${MP_BX_ROOT}/src/amalgamated.cpp)
target_include_directories(bx_STATIC PUBLIC
    ${MP_BX_ROOT}/include
    ${MP_BX_ROOT}/3rdparty
)
if(APPLE)
    target_include_directories(bx_STATIC PUBLIC ${MP_BX_ROOT}/include/compat/osx)
elseif(MSVC)
    target_include_directories(bx_STATIC PUBLIC ${MP_BX_ROOT}/include/compat/msvc)
elseif(LINUX)
    target_include_directories(bx_STATIC PUBLIC ${MP_BX_ROOT}/include/compat/linux)
endif()
target_compile_definitions(bx_STATIC PUBLIC ${MP_BGFX_DEFS})
set_target_properties(bx_STATIC PROPERTIES CXX_STANDARD 20 CXX_STANDARD_REQUIRED ON)
if(APPLE)
    set_target_properties(bx_STATIC PROPERTIES XCODE_ATTRIBUTE_CLANG_CXX_LANGUAGE_STANDARD "c++20")
endif()
if(APPLE)
    target_compile_options(bx_STATIC PRIVATE -fno-objc-arc)
endif()

add_library(bimg_STATIC STATIC
    ${MP_BIMG_ROOT}/src/image.cpp
    ${MP_BIMG_ROOT}/src/image_decode.cpp
    ${MP_BIMG_ROOT}/src/image_encode.cpp
    ${MP_BIMG_ROOT}/src/image_cubemap_filter.cpp
)
target_include_directories(bimg_STATIC PUBLIC
    ${MP_BIMG_ROOT}/include
    ${MP_BX_ROOT}/include
    ${MP_BIMG_ROOT}/3rdparty
    ${MP_BIMG_ROOT}/3rdparty/astc-encoder/include
    ${MP_BIMG_ROOT}/3rdparty/etc1
    ${MP_BIMG_ROOT}/3rdparty/etc2
    ${MP_BIMG_ROOT}/3rdparty/iqa/include
    ${MP_BIMG_ROOT}/3rdparty/libsquish
    ${MP_BIMG_ROOT}/3rdparty/tinyexr/deps
)
target_compile_definitions(bimg_STATIC PUBLIC ${MP_BGFX_DEFS})
target_link_libraries(bimg_STATIC PUBLIC bx_STATIC)
set_target_properties(bimg_STATIC PROPERTIES CXX_STANDARD 20 CXX_STANDARD_REQUIRED ON)
if(APPLE)
    set_target_properties(bimg_STATIC PROPERTIES XCODE_ATTRIBUTE_CLANG_CXX_LANGUAGE_STANDARD "c++20")
endif()

add_library(bgfx_STATIC STATIC ${MP_BGFX_ROOT}/src/amalgamated.cpp)
target_include_directories(bgfx_STATIC PUBLIC
    ${MP_BGFX_ROOT}/include
    ${MP_BGFX_ROOT}/3rdparty
    ${MP_BGFX_ROOT}/3rdparty/khronos
    ${MP_BX_ROOT}/include
    ${MP_BIMG_ROOT}/include
)
if(APPLE)
    target_include_directories(bgfx_STATIC PUBLIC ${MP_BX_ROOT}/include/compat/osx)
    target_include_directories(bimg_STATIC PUBLIC ${MP_BX_ROOT}/include/compat/osx)
elseif(MSVC)
    target_include_directories(bgfx_STATIC PUBLIC ${MP_BX_ROOT}/include/compat/msvc)
    target_include_directories(bimg_STATIC PUBLIC ${MP_BX_ROOT}/include/compat/msvc)
endif()
target_compile_definitions(bgfx_STATIC PUBLIC ${MP_BGFX_DEFS})
if(APPLE)
    # 一旦显式关掉其它后端，config.h 不会再自动打开 Metal，必须手动启用。
    target_compile_definitions(bgfx_STATIC PRIVATE
        BGFX_CONFIG_RENDERER_METAL=1
        BGFX_CONFIG_RENDERER_VULKAN=0
        BGFX_CONFIG_RENDERER_OPENGL=0
        BGFX_CONFIG_RENDERER_OPENGLES=0
    )
    # renderer_mtl / Cocoa 需要按 Objective-C++ 编译 amalgamated。
    set_source_files_properties(${MP_BGFX_ROOT}/src/amalgamated.cpp PROPERTIES
        COMPILE_FLAGS "-x objective-c++"
    )
    set_target_properties(bgfx_STATIC PROPERTIES XCODE_ATTRIBUTE_CLANG_CXX_LANGUAGE_STANDARD "c++20")
endif()
target_link_libraries(bgfx_STATIC PUBLIC bx_STATIC bimg_STATIC)
set_target_properties(bgfx_STATIC PROPERTIES CXX_STANDARD 20 CXX_STANDARD_REQUIRED ON)
if(APPLE)
    set_target_properties(bgfx_STATIC PROPERTIES XCODE_ATTRIBUTE_CLANG_CXX_LANGUAGE_STANDARD "c++20")
endif()
if(MSVC)
    target_compile_options(bgfx_STATIC PRIVATE /wd4100 /wd4189 /wd4324)
endif()

# shaderc 可用时生成 UI shader blob；失败不阻断配置，运行时会回退 CPU。
find_program(MP_SHADERC shaderc
    PATHS
        "${MP_BGFX_ROOT}/.build/osx-arm64/bin"
        "${MP_BGFX_ROOT}/.build/darwin-arm64/bin"
        "${MP_BGFX_ROOT}/.build/linux64_gcc/bin"
        "${MP_BGFX_ROOT}/tools/bin/darwin"
        "${MP_BGFX_ROOT}/tools/bin/linux"
    NO_DEFAULT_PATH)
if(NOT MP_SHADERC)
    find_program(MP_SHADERC shaderc)
endif()
if(MP_SHADERC)
    execute_process(
        COMMAND python3 "${PROJECT_SOURCE_DIR}/tools/compile_gpu_shaders.py"
        WORKING_DIRECTORY "${PROJECT_SOURCE_DIR}"
        RESULT_VARIABLE MP_SHADER_RC
    )
    if(MP_SHADER_RC EQUAL 0)
        message(STATUS "GPU UI shaders generated")
    else()
        message(STATUS "GPU UI shaders not generated; runtime will fall back to CPU if blobs are missing")
    endif()
else()
    message(STATUS "shaderc not found; GPU UI stays on CPU until shaders are compiled")
endif()

message(STATUS "bgfx enabled (${MP_BGFX_ROOT})")
