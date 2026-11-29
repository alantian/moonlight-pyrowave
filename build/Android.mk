# ndk-build modules for moonlight-android, which has this repo as a submodule at
# app/src/main/jni/moonlight-pyrowave and includes this file from app/src/main/jni/Android.mk:
#
#   pyrowave-shared   libpyrowave-shared.so: the codec (codec/src, same source list and defines as
#                     build/pyrowave.pri). The Vulkan renderer dlopen()s it, so where it isn't built,
#                     or the GPU can't run it, PyroWave just isn't offered. PyroWave needs a 64-bit
#                     Vulkan 1.1+ GPU with subgroup size control, so only the 64-bit ABIs get it.
#                     The Delos Adreno query-pool patch (0101) is in the common patch set.
#   pyrowave-core     static library: the framing parser and the gated LZ4 group expander (core/,
#                     third_party/lz4). Exports core/ for the policy headers, which clients include
#                     by bare name ("pyrowaveframing.h"). Every ABI.
#
# Defines PYROWAVE_ROOT (this repo) and PYROWAVE_CODEC_INCLUDES (where pyrowave.h is) for the
# including makefile. Leaves LOCAL_PATH pointing at this repo.

LOCAL_PATH := $(abspath $(call my-dir)/..)
PYROWAVE_ROOT := $(LOCAL_PATH)
PYROWAVE_CODEC_INCLUDES := $(PYROWAVE_ROOT)/codec/src

# --- pyrowave-shared --------------------------------------------------------------------------

ifneq ($(filter arm64-v8a x86_64,$(TARGET_ARCH_ABI)),)

PW_SRC := codec/src

PW_SOURCES := \
    pyrowave_c.cpp \
    pyrowave_common.cpp \
    pyrowave_decoder.cpp \
    pyrowave_encoder.cpp \
    Granite/video/scaler.cpp \
    Granite/math/aabb.cpp \
    Granite/math/frustum.cpp \
    Granite/math/interpolation.cpp \
    Granite/math/math.cpp \
    Granite/math/muglm/muglm.cpp \
    Granite/math/transforms.cpp \
    Granite/util/aligned_alloc.cpp \
    Granite/util/arena_allocator.cpp \
    Granite/util/cli_parser.cpp \
    Granite/util/dynamic_library.cpp \
    Granite/util/environment.cpp \
    Granite/util/logging.cpp \
    Granite/util/message_queue.cpp \
    Granite/util/slab_allocator.cpp \
    Granite/util/string_helpers.cpp \
    Granite/util/thread_id.cpp \
    Granite/util/thread_name.cpp \
    Granite/util/thread_priority.cpp \
    Granite/util/timeline_trace_file.cpp \
    Granite/util/timer.cpp \
    Granite/vulkan/breadcrumbs.cpp \
    Granite/vulkan/buffer.cpp \
    Granite/vulkan/buffer_pool.cpp \
    Granite/vulkan/command_buffer.cpp \
    Granite/vulkan/command_pool.cpp \
    Granite/vulkan/context.cpp \
    Granite/vulkan/cookie.cpp \
    Granite/vulkan/descriptor_set.cpp \
    Granite/vulkan/device.cpp \
    Granite/vulkan/event_manager.cpp \
    Granite/vulkan/fence.cpp \
    Granite/vulkan/fence_manager.cpp \
    Granite/vulkan/image.cpp \
    Granite/vulkan/indirect_layout.cpp \
    Granite/vulkan/memory_allocator.cpp \
    Granite/vulkan/pipeline_cache.cpp \
    Granite/vulkan/pipeline_event.cpp \
    Granite/vulkan/query_pool.cpp \
    Granite/vulkan/render_pass.cpp \
    Granite/vulkan/renderdoc_capture.cpp \
    Granite/vulkan/rtas.cpp \
    Granite/vulkan/sampler.cpp \
    Granite/vulkan/semaphore.cpp \
    Granite/vulkan/semaphore_manager.cpp \
    Granite/vulkan/shader.cpp \
    Granite/vulkan/texture/texture_format.cpp \
    Granite/vulkan/wsi.cpp \
    Granite/vulkan/wsi_pacer.cpp

include $(CLEAR_VARS)
LOCAL_MODULE := pyrowave-shared
LOCAL_SRC_FILES := $(addprefix codec/src/,$(PW_SOURCES)) codec/volk_platform.c

LOCAL_C_INCLUDES := \
    $(PYROWAVE_ROOT)/$(PW_SRC) \
    $(PYROWAVE_ROOT)/$(PW_SRC)/shaders \
    $(PYROWAVE_ROOT)/$(PW_SRC)/Granite/video \
    $(PYROWAVE_ROOT)/$(PW_SRC)/Granite/vulkan \
    $(PYROWAVE_ROOT)/$(PW_SRC)/Granite/util \
    $(PYROWAVE_ROOT)/$(PW_SRC)/Granite/math \
    $(PYROWAVE_ROOT)/$(PW_SRC)/Granite/application/global \
    $(PYROWAVE_ROOT)/$(PW_SRC)/Granite/third_party/volk \
    $(PYROWAVE_ROOT)/$(PW_SRC)/Granite/third_party/renderdoc \
    $(PYROWAVE_ROOT)/$(PW_SRC)/Granite/third_party/khronos/vulkan-headers/include

# Only the C API (PYROWAVE_PUBLIC_API) is exported; Granite and volk's global vk* pointers
# stay hidden so they can't interpose libvulkan's symbols.
LOCAL_CFLAGS := -DGRANITE_SHIPPING -DGRANITE_RENDERDOC_CAPTURE -DPYROWAVE_PRECISION=1 \
                -DPYROWAVE_EXPORT_SYMBOLS \
                -fvisibility=hidden -O2 -Wno-unused-parameter -Wno-unused-variable
LOCAL_CPPFLAGS := -std=c++17 -fvisibility-inlines-hidden
LOCAL_CPP_FEATURES := exceptions rtti
LOCAL_LDLIBS := -llog -ldl -landroid
include $(BUILD_SHARED_LIBRARY)

endif

# --- pyrowave-core ----------------------------------------------------------------------------

include $(CLEAR_VARS)
LOCAL_MODULE := pyrowave-core
LOCAL_SRC_FILES := \
    core/pyrowaveframing.cpp \
    core/pyrowavecompression.cpp \
    third_party/lz4/lz4.c
LOCAL_EXPORT_C_INCLUDES := $(PYROWAVE_ROOT)/core
# Hidden, so what the app doesn't call (LZ4's compressors, the group encoder) is left out of it.
# lz4.h marks its API default-visible unless LZ4LIB_VISIBILITY is defined.
LOCAL_CFLAGS := -O2 -fvisibility=hidden -DLZ4LIB_VISIBILITY=
LOCAL_CPPFLAGS := -std=c++17 -Wall -fvisibility-inlines-hidden
LOCAL_CPP_FEATURES := exceptions rtti
include $(BUILD_STATIC_LIBRARY)
