# entry 原生模块入口：构建 lansync NAPI（并在配置阶段自动编译 liblan_sync）。
cmake_minimum_required(VERSION 3.16)
project(entry_native)

add_subdirectory(lansync)
