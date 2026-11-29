# Placeholder (P2, backlog and-pyrowave-shared).
#
# moonlight-android will add this repo as a submodule at app/src/main/jni/moonlight-pyrowave
# and include this file from app/src/main/jni/Android.mk. Planned modules:
#   libpyrowave       codec/src (same source list as build/pyrowave.pri). The Delos Adreno
#                     Granite patch (0101) is in the common set since the a32b05e bump.
#   libpyrowave-core  core/pyrowaveframing.cpp core/pyrowavecompression.cpp third_party/lz4/lz4.c
#                     (LOCAL_EXPORT_C_INCLUDES := core)
# Today Android still builds its own vendored copy (app/src/main/jni/pyrowave) at pyrowave
# 186f0393; `codec/fetch.sh --out DIR --android` at moonlight-pyrowave a454f5b reproduces it.
