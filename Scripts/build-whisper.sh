#!/usr/bin/env bash
# Builds whisper.cpp as static libraries into Vendor/build/whisper, where Package.swift looks for
# them when the `Whisper` trait is enabled. Extra arguments are passed to CMake, for example:
#
#   Scripts/build-whisper.sh -DGGML_NATIVE=OFF
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$root/Vendor/whisper.cpp"
build_dir="$root/Vendor/build/whisper-cmake"
prefix="$root/Vendor/build/whisper"

command -v cmake >/dev/null || { echo "error: cmake is required to build whisper.cpp" >&2; exit 1; }

# ggml picks its warning flags from the C++ compiler and passes them to the C compiler too, so the build
# breaks when CMake would pair GCC for C with Clang for C++. That happens in the official Swift Docker
# images: they ship Clang, and installing cmake adds `cc` (GCC) but no `c++`.
if [[ -z "${CC:-}" && -z "${CXX:-}" ]] && command -v clang >/dev/null && command -v clang++ >/dev/null; then
    is_clang() { [[ "$("$1" --version 2>/dev/null)" == *clang* ]]; }
    if ! is_clang cc && { ! command -v c++ >/dev/null || is_clang c++; }; then
        export CC=clang CXX=clang++
    fi
fi

if [[ ! -f "$source_dir/CMakeLists.txt" ]]; then
    git -C "$root" submodule update --init --depth 1 Vendor/whisper.cpp
fi

args=(
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX="$prefix"
    -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    -DBUILD_SHARED_LIBS=OFF
    -DWHISPER_BUILD_EXAMPLES=OFF
    -DWHISPER_BUILD_TESTS=OFF
    -DWHISPER_BUILD_SERVER=OFF
    -DGGML_OPENMP=OFF
)
if [[ "$(uname -s)" == "Darwin" ]]; then
    args+=(-DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON)
fi

cmake -S "$source_dir" -B "$build_dir" "${args[@]}" "$@"
cmake --build "$build_dir" --config Release --parallel "$(getconf _NPROCESSORS_ONLN)"
cmake --install "$build_dir" --config Release

echo
echo "whisper.cpp is ready. Build voxmd with:  swift build --traits Whisper"
