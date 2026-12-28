cmake_minimum_required(VERSION 3.21)
project(moga_video_edit VERSION 1.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(MOGA_BUILD_APP "Build the QML application (needs Qt Quick)" ON)
option(MOGA_BUILD_TESTS "Build the QtTest suite" ON)

find_package(Qt6 6.5 REQUIRED COMPONENTS Core)
qt_standard_project_setup(REQUIRES 6.5)

# Speech to text for captions: whisper.cpp built from a source folder the builder already has (MIT). Optional:
# without WHISPER_DIR the editor builds and runs, and says captions are unavailable. Static, CPU only, and
# nothing is fetched. Added before the warning flags so they do not apply to it.
set(WHISPER_DIR "" CACHE PATH "whisper.cpp source folder (optional, enables captions)")
if(WHISPER_DIR)
    if(NOT EXISTS "${WHISPER_DIR}/include/whisper.h")
        message(FATAL_ERROR "WHISPER_DIR=${WHISPER_DIR} has no include/whisper.h")
    endif()
    enable_language(C)
    set(CMAKE_POLICY_DEFAULT_CMP0077 NEW) # its option() calls keep these values
    set(BUILD_SHARED_LIBS OFF)
    set(WHISPER_BUILD_TESTS OFF)
    set(WHISPER_BUILD_EXAMPLES OFF)
    set(WHISPER_BUILD_SERVER OFF)
    set(GGML_NATIVE OFF) # the program runs on other computers: AVX2, not "whatever this one has"
    set(GGML_CCACHE OFF)
    set(GGML_OPENMP OFF) # ggml's own threads; no extra runtime DLL
    set(GGML_OPENMP_FETCH OFF)
    set(FETCHCONTENT_FULLY_DISCONNECTED ON)
    set(CMAKE_AUTOMOC OFF)
    add_subdirectory("${WHISPER_DIR}" whisper EXCLUDE_FROM_ALL)
    set(CMAKE_AUTOMOC ON)
endif()

if(MSVC)
    add_compile_options(/W4 /utf-8 /permissive-)
else()
    add_compile_options(-Wall -Wextra -Wpedantic)
endif()

# Sources are globbed so modules can grow without editing this file (re-run cmake after adding one).
# Project model, .mogaproj reader/writer and the editing session. Qt Core only: no GUI dependency.
file(GLOB moga_core_sources CONFIGURE_DEPENDS src/core/[a-z]*.cpp src/core/[a-z]*.h)
qt_add_library(moga_core STATIC ${moga_core_sources})
target_include_directories(moga_core PUBLIC src/core)
target_link_libraries(moga_core PUBLIC Qt6::Core)

# Magic: the @ mentions of a request and the CLI of the external agents (Claude Code, Codex, agy),
# including the Win32 Job objects their runs die by. Qt Core only: no GUI, no server.
file(GLOB moga_magic_sources CONFIGURE_DEPENDS src/magic/[a-z]*.cpp src/magic/[a-z]*.h)
qt_add_library(moga_magic STATIC ${moga_magic_sources})
target_include_directories(moga_magic PUBLIC src/magic)
target_link_libraries(moga_magic PUBLIC moga_core Qt6::Core)

# Decoding, compositing, audio mixing and export (FFmpeg + QImage/QPainter, no window needed).
find_package(Qt6 6.5 REQUIRED COMPONENTS Gui)
set(FFMPEG_ROOT "" CACHE PATH "FFmpeg install prefix (with include/ and lib/)")
if(NOT FFMPEG_ROOT AND APPLE)
    set(FFMPEG_ROOT /opt/homebrew/opt/ffmpeg)
endif()
find_path(FFMPEG_INCLUDE_DIR libavcodec/avcodec.h HINTS ${FFMPEG_ROOT}/include REQUIRED)
set(moga_ffmpeg_libs)
foreach(lib avformat avcodec swscale swresample avutil)
    find_library(FFMPEG_${lib}_LIBRARY ${lib} HINTS ${FFMPEG_ROOT}/lib REQUIRED)
    list(APPEND moga_ffmpeg_libs ${FFMPEG_${lib}_LIBRARY})
endforeach()
file(GLOB moga_media_sources CONFIGURE_DEPENDS src/media/[a-z]*.cpp src/media/[a-z]*.h
    src/media/tracking/[a-z]*.cpp src/media/tracking/[a-z]*.h)
qt_add_library(moga_media STATIC ${moga_media_sources})
target_include_directories(moga_media PUBLIC src/media PRIVATE ${FFMPEG_INCLUDE_DIR})
target_link_libraries(moga_media PUBLIC moga_core Qt6::Gui PRIVATE ${moga_ffmpeg_libs})
if(WIN32)
    # GPU pipeline (media/gpu.cpp): Direct3D 11 device, HLSL shaders compiled at startup.
    target_link_libraries(moga_media PRIVATE d3d11 d3dcompiler dxgi)
endif()
if(WHISPER_DIR)
    target_link_libraries(moga_media PRIVATE whisper)
    target_compile_definitions(moga_media PRIVATE MOGA_HAS_WHISPER)
endif()

if(MOGA_BUILD_APP)
    find_package(Qt6 6.5 REQUIRED COMPONENTS Gui Multimedia Qml Quick QuickControls2 QuickDialogs2 Network)
    # MCP server (HTTP on 127.0.0.1:47920): compiled into the app and, with the controller, into tst_mcp.
    file(GLOB moga_mcp_sources CONFIGURE_DEPENDS src/mcp/[a-z]*.cpp src/mcp/[a-z]*.h)

    qt_add_executable(moga_video_edit
        src/app/main.cpp src/app/recentprojects.h
        src/app/projectcontroller.h
        src/app/projectcontroller.cpp
        src/app/captioncontroller.cpp
        src/app/player.h
        src/app/player.cpp
        src/app/selftest.h
        src/app/selftest.cpp
        src/app/magicagent.h
        src/app/magicagent.cpp
        ${moga_mcp_sources}
    )
    qt_add_resources(moga_video_edit mcp_catalog PREFIX /mcp BASE src/mcp FILES src/mcp/tools.json)
    set_source_files_properties(src/app/qml/Theme.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)
    set(moga_qml Main LevelMeter Theme PanelFrame MogaButton ProjectPanel CompositionPanel ViewerGizmo InspectorPanel TimelinePanel
        ScrubValue MogaCombo MogaMenu MogaMenuItem MogaSeparator SplitHandleLine
        TransportIcon IconButton HomeScreen DockArea SourceMonitor ExportSheet Workspace ProjectTabs
        SettingsDialog AboutDialog ShortcutsDialog DialogFooter ToolPanel
        MoveGraph LevelsHistogram SafeMarginsOverlay ViewerLayerControls PenOverlay MaskBoxOverlay)
    set(moga_qml_files)
    foreach(name IN LISTS moga_qml)
        set_source_files_properties(src/app/qml/${name}.qml PROPERTIES QT_RESOURCE_ALIAS ${name}.qml)
        list(APPEND moga_qml_files src/app/qml/${name}.qml)
    endforeach()
    qt_add_qml_module(moga_video_edit
        URI MogaVideoEdit
        VERSION 1.0
        QML_FILES ${moga_qml_files}
        SOURCES src/app/videoview.h
    )
    target_include_directories(moga_video_edit PRIVATE src/app src/mcp src/magic)
    target_link_libraries(moga_video_edit PRIVATE
        moga_magic moga_media Qt6::Gui Qt6::Multimedia Qt6::Qml Qt6::Quick Qt6::QuickControls2 Qt6::Network)
    set_target_properties(moga_video_edit PROPERTIES WIN32_EXECUTABLE TRUE)
    qt_add_resources(moga_video_edit app_icon PREFIX /icons BASE resources FILES resources/MogaVideoEdit-256.png)
    if(WIN32)
        target_sources(moga_video_edit PRIVATE resources/MogaVideoEdit.rc) # embeds the .ico in the exe (same art as the Mac icon)
        target_link_libraries(moga_video_edit PRIVATE user32) # MessageBoxW for startup failures (the GUI build has no console)
    endif()

    # Portable layout for Windows: the executable plus the MSVC runtime; windeployqt adds Qt.
    if(WIN32)
        set(CMAKE_INSTALL_SYSTEM_RUNTIME_DESTINATION .)
        include(InstallRequiredSystemLibraries)
        install(TARGETS moga_video_edit RUNTIME DESTINATION .)
    endif()
endif()

if(MOGA_BUILD_TESTS)
    find_package(Qt6 6.5 REQUIRED COMPONENTS Test)
    enable_testing()
    file(GLOB moga_tests CONFIGURE_DEPENDS tests/tst_[a-z]*.cpp)
    foreach(source IN LISTS moga_tests)
        get_filename_component(name ${source} NAME_WE)
        if(name STREQUAL "tst_mcp" AND NOT MOGA_BUILD_APP)
            continue() # it needs the controller
        endif()
        qt_add_executable(${name} ${source})
        if(name STREQUAL "tst_mcp")
            target_sources(${name} PRIVATE ${moga_mcp_sources} src/app/projectcontroller.h src/app/projectcontroller.cpp src/app/recentprojects.h
                src/app/captioncontroller.cpp src/app/player.h src/app/player.cpp src/app/magicagent.h src/app/magicagent.cpp)
            qt_add_resources(${name} mcp_catalog_test PREFIX /mcp BASE src/mcp FILES src/mcp/tools.json)
            target_include_directories(${name} PRIVATE src/app src/mcp src/magic)
            target_link_libraries(${name} PRIVATE Qt6::Network Qt6::Multimedia moga_magic)
        endif()
        if(name STREQUAL "tst_mentions")
            target_link_libraries(${name} PRIVATE moga_magic)
        endif()
        if(name STREQUAL "tst_magic")
            # The draft of Magic with an agent: the whole editor plus the server, and mentions/CLI.
            target_sources(${name} PRIVATE ${moga_mcp_sources} src/app/projectcontroller.h src/app/projectcontroller.cpp src/app/recentprojects.h
                src/app/captioncontroller.cpp src/app/player.h src/app/player.cpp src/app/magicagent.h src/app/magicagent.cpp)
            qt_add_resources(${name} mcp_catalog_test PREFIX /mcp BASE src/mcp FILES src/mcp/tools.json)
            target_include_directories(${name} PRIVATE src/app src/mcp src/magic)
            target_link_libraries(${name} PRIVATE Qt6::Network Qt6::Multimedia moga_magic)
        endif()
        target_link_libraries(${name} PRIVATE moga_media Qt6::Test)
        if(name STREQUAL "tst_export")
            target_include_directories(${name} PRIVATE ${FFMPEG_INCLUDE_DIR}) # reads the files back with libavformat
        endif()
        target_compile_definitions(${name} PRIVATE MOGA_TEST_DATA="${CMAKE_CURRENT_SOURCE_DIR}/tests/data")
        add_test(NAME ${name} COMMAND ${name})
        set_tests_properties(${name} PROPERTIES ENVIRONMENT "QT_QPA_PLATFORM=offscreen")
    endforeach()
    if(MOGA_BUILD_APP)
        add_test(NAME app_selftest COMMAND moga_video_edit
            --selftest ${CMAKE_CURRENT_BINARY_DIR}/selftest ${CMAKE_CURRENT_SOURCE_DIR}/tests/data)
        set_tests_properties(app_selftest PROPERTIES TIMEOUT 600
            ENVIRONMENT "QT_QPA_PLATFORM=offscreen;QT_QUICK_BACKEND=software")
    endif()
endif()

