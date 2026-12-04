cmake_minimum_required(VERSION 3.20)
project(lyaudio-aec LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
include(CTest)

include_directories("../server-core/src")
add_subdirectory("../server-core/src/aec" aec)
