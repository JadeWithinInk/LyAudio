cmake_minimum_required(VERSION 3.20.0)

project(audio-share
	VERSION 0.4.0
	HOMEPAGE_URL "https://github.com/liangyuR/LyAudio"
)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED True)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

option(AUDIO_SHARE_STATIC_LIBCPP "Link statically with standard C++ library (Only for Linux)" ON)

set(AUDIO_SHARE_BIN_NAME "as-cmd")
configure_file(src/config.h.in config.h)

if(WIN32)
	add_compile_definitions(_UNICODE UNICODE)
endif()

if(${CMAKE_SYSTEM_NAME} STREQUAL "Windows")
	set(PLATFORM_NAME "win32")
elseif(${CMAKE_SYSTEM_NAME} STREQUAL "Linux")
	set(PLATFORM_NAME "linux")
endif()

message(STATUS "PLATFORM_NAME ${PLATFORM_NAME}")

find_package(Protobuf CONFIG REQUIRED)
include_directories(${CMAKE_CURRENT_BINARY_DIR})
protobuf_generate_cpp(PROTO_SRCS PROTO_HDRS ../protos/client.proto)

include_directories("src")
add_library(server-common STATIC
	"src/network_manager.cpp"
	"src/audio_manager.cpp"
	${PROTO_SRCS}
)

add_executable(server-cmd
	"src/${PLATFORM_NAME}/audio_manager_impl.cpp"
	"src/main.cpp"
)
set_target_properties(server-cmd PROPERTIES OUTPUT_NAME ${AUDIO_SHARE_BIN_NAME})
if(AUDIO_SHARE_STATIC_LIBCPP AND UNIX)
	target_link_options(server-cmd PRIVATE "-static-libstdc++")
endif()

find_package(asio CONFIG REQUIRED)
find_package(spdlog CONFIG REQUIRED)
find_package(cxxopts CONFIG REQUIRED)
target_link_libraries(server-common PUBLIC asio::asio spdlog::spdlog protobuf::libprotobuf)
find_package(nlohmann_json CONFIG REQUIRED)
target_link_libraries(server-cmd PRIVATE server-common cxxopts::cxxopts nlohmann_json::nlohmann_json)
if(MSVC)
    target_sources(server-cmd PRIVATE src/win32/sender.manifest)
endif()

if(${PLATFORM_NAME} STREQUAL "linux")
	find_package(PkgConfig REQUIRED)
	pkg_check_modules(pipewire REQUIRED IMPORTED_TARGET libpipewire-0.3)
	target_link_libraries(server-cmd PRIVATE PkgConfig::pipewire)
endif()

install(TARGETS server-cmd)

option(BUILD_TESTING "Build the loopback network tests" OFF)
include(CTest)
if(BUILD_TESTING)
	add_executable(server-network-test tests/server_network.cpp)
	target_link_libraries(server-network-test PRIVATE server-common)
	add_test(NAME server-network COMMAND server-network-test)
	set_tests_properties(server-network PROPERTIES TIMEOUT 20)

    if(WIN32)
        find_package(Python3 REQUIRED COMPONENTS Interpreter)
        add_executable(sender-device-loss-test src/main.cpp tests/disconnected_endpoint.cpp)
        target_link_libraries(sender-device-loss-test PRIVATE server-common cxxopts::cxxopts nlohmann_json::nlohmann_json)
        add_test(NAME sender-device-loss COMMAND Python3::Interpreter
            ${CMAKE_CURRENT_SOURCE_DIR}/tests/disconnected_endpoint.py $<TARGET_FILE:sender-device-loss-test>)
        set_tests_properties(sender-device-loss PROPERTIES TIMEOUT 10)
    endif()
endif()

if(WIN32)
    add_subdirectory(src/aec)
endif()
