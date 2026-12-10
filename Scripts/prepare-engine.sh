#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

xcodebuild -version
if [[ $(xcodebuild -version) != *'Build version 17C52'* ]]; then
    echo 'Select Xcode 26.2 build 17C52.' >&2
    exit 1
fi

revision=866dc60a3b378e4e40460cddd2fd59deb2e79205
digest=957da9794258b7f5022a68800ad250cca4c3e3c745ac8af29b6b70f48c39c1a3
engine="$PWD/.build/llama.cpp"
archive="$PWD/.build/llama-$revision.tar.gz"
mkdir -p .build build
if [[ -f Vendor/llama.cpp-b13083.tar.gz ]]; then
    archive="$PWD/Vendor/llama.cpp-b13083.tar.gz"
fi
if [[ ! -f $archive ]]; then
    curl --fail --location --retry 2 "https://codeload.github.com/ggml-org/llama.cpp/tar.gz/$revision" -o "$archive.part"
    printf '%s  %s\n' "$digest" "$archive.part" | shasum -c -a 256
    mv "$archive.part" "$archive"
fi
printf '%s  %s\n' "$digest" "$archive" | shasum -c -a 256

if [[ ! -f $engine/.turnline-$revision ]]; then
    stage=$(mktemp -d "$PWD/.build/source.XXXXXXXX")
    trap 'rm -rf "$stage"' EXIT
    tar -xzf "$archive" -C "$stage" --strip-components=1
    touch "$stage/.turnline-$revision"
    rm -rf "$engine"
    mv "$stage" "$engine"
    trap - EXIT
fi

sdk=$(xcrun --sdk iphoneos --show-sdk-path)
cmake -S "$engine" -B "$PWD/.build/iphoneos" -G 'Unix Makefiles' \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_DEPLOYMENT_TARGET=17.4 \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_APP=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TESTS=OFF \
  -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_MTMD=OFF -DLLAMA_OPENSSL=OFF \
  -DGGML_NATIVE=OFF -DGGML_METAL=OFF -DGGML_ACCELERATE=ON -DGGML_BLAS=OFF -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF
cmake --build "$PWD/.build/iphoneos" --target llama --parallel "$(sysctl -n hw.logicalcpu)"
