# Placeholder (P2, backlog and-pyrowave-shared).
#
# moonlight-android will add this repo as a submodule at app/src/main/jni/moonlight-pyrowave
# and include this file from app/src/main/jni/Android.mk. Planned modules:
#   libpyrowave       codec/src (same source list as build/pyrowave.pri) built from a tree
#                     produced by `codec/fetch.sh --out <obj>/pyrowave-src --android`
#                     (adds the Android-only Granite patch until it joins the shared set),
#                     or from codec/src once the Adreno patch is shared.
#   libpyrowave-core  core/pyrowaveframing.cpp core/pyrowavecompression.cpp third_party/lz4/lz4.c
#                     (LOCAL_EXPORT_C_INCLUDES := core)
# Today Android still builds its own vendored copy (app/src/main/jni/pyrowave), which
# `codec/fetch.sh --out DIR --android` reproduces byte for byte (plus eval-results/).
