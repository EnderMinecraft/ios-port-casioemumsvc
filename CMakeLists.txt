cmake_minimum_required(VERSION 3.16...3.25)

project(GAME)

enable_language(OBJC OBJCXX)

set(SDL_TEST OFF CACHE BOOL "Disable building the SDL_test library" FORCE)
set(BUILD_EXECUTABLE ON CACHE BOOL "Build the project as an executable" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "Build shared libraries" FORCE)
set(BUILD_MCP_PLUGIN OFF CACHE BOOL "Disable MCP debugger plugin" FORCE)

add_subdirectory(SDL)

set(SDL2IMAGE_AVIF OFF CACHE BOOL "Disable AVIF" FORCE)
set(SDL2IMAGE_WEBP OFF CACHE BOOL "Disable WEBP" FORCE)
set(SDL2IMAGE_JXL OFF CACHE BOOL "Disable JXL" FORCE)
set(SDL2IMAGE_TIF OFF CACHE BOOL "Disable TIFF" FORCE)
add_subdirectory(SDL_image)

add_subdirectory(CasioEmuMsvc)
