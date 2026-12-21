#!/bin/bash

# === CCache und Altlasten rigoros abschalten ===
export GGML_CCACHE=OFF
unset CCACHE_PREFIX
unset CMAKE_PREFIX_PATH
unset CMAKE_LIBRARY_PATH

# Saubere Standard-Compiler nutzen
#export CC=/usr/bin/gcc
#export CXX=/usr/bin/g++

# Alten Build komplett wegwerfen
rm -rf build-cpu

# === Optimierter CPU-Build via Ninja ===
cmake -B build-cpu -S . -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_NATIVE=ON \
  -DGGML_CUDA=OFF \
  -DGGML_OPENMP=ON \
  -DLLAMA_BUILD_SERVER=ON \
  -DGGML_CCACHE=OFF

# Kompilieren
# cmake --build build-cpu --config Release -j $(nproc)

