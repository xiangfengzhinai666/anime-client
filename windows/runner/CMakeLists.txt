cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "guest_view.cpp"
  "main.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter flutter_wrapper_app)
target_link_libraries(${BINARY_NAME} PRIVATE "dwmapi.lib")
target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
# ---------------------------------------------------------------------------
# 随包携带 SQLite 动态库。
# 说明：sqlite3_flutter_libs 会在构建时从 sqlite.org 下载源码并编译，
# 本机网络访问该站不稳定，会让"干净构建"卡住；因此改为仓库内置 sqlite3.dll，
# 构建后直接拷到产物目录（package:sqlite3 会优先从 exe 同目录加载）。
add_custom_command(TARGET ${BINARY_NAME} POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E copy_if_different
    "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/sqlite3.dll"
    "$<TARGET_FILE_DIR:${BINARY_NAME}>/sqlite3.dll"
  COMMENT "Bundling vendored sqlite3.dll"
)
# Pin the Windows SDK. Offline builds may point WEBVIEW2_PACKAGE to
# a previously downloaded NuGet package with the same digest.
if(POLICY CMP0135)
  cmake_policy(SET CMP0135 NEW)
endif()
include(FetchContent)
set(WEBVIEW2_PACKAGE
  "https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.3537.50/microsoft.web.webview2.1.0.3537.50.nupkg")
if(DEFINED ENV{WEBVIEW2_PACKAGE})
  file(TO_CMAKE_PATH "$ENV{WEBVIEW2_PACKAGE}" WEBVIEW2_PACKAGE)
endif()
FetchContent_Declare(webview2
  URL "${WEBVIEW2_PACKAGE}"
  URL_HASH SHA256=5ea526bbd728adda0da4d31219267e96460494a427e4894c4e09d9f320f4b9aa)
FetchContent_MakeAvailable(webview2)
set(WEBVIEW2_NATIVE "${webview2_SOURCE_DIR}/build/native")
target_include_directories(${BINARY_NAME} SYSTEM PRIVATE "${WEBVIEW2_NATIVE}/include")
target_link_libraries(${BINARY_NAME} PRIVATE
  "${WEBVIEW2_NATIVE}/x64/WebView2LoaderStatic.lib" shlwapi version)
install(FILES "${webview2_SOURCE_DIR}/LICENSE.txt" "${webview2_SOURCE_DIR}/NOTICE.txt"
  DESTINATION "$<TARGET_FILE_DIR:${BINARY_NAME}>/licenses/WebView2" COMPONENT Runtime)
