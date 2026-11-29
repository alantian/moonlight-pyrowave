# Upstream's native Metal PyroWave decoder (codec/src/metal, upstream a32b05e: decodes the
# same frozen v1 bitstream as the 186f0393 Vulkan library; see codec/VENDOR.txt), for a
# qmake static-lib subproject (moonlight-qt pyrowave/metal/pyrowave-metal.pro).
# Only the decoder is built; the shaders are MSL embedded in a committed header and compiled
# at runtime, so no shader tools are needed.
#
# Consumers that call the Metal API add PYROWAVE_METAL_GLUE_DIR (codec/metal) to their include
# path, include "pyrowave_metal_symbols.h" before <metal/pyrowave_metal.h> (resolved through
# codec/src), and never in the same translation unit as <pyrowave.h>.

PYROWAVE_METAL_DIR = $$clean_path($$PWD/../codec/src/metal)
PYROWAVE_METAL_GLUE_DIR = $$clean_path($$PWD/../codec/metal)
INCLUDEPATH += $$PYROWAVE_METAL_DIR

# Rename every symbol so this links next to the Vulkan library
# (see codec/metal/pyrowave_metal_symbols.h).
PYROWAVE_METAL_PREFIX = -include $$shell_quote($$PYROWAVE_METAL_GLUE_DIR/pyrowave_metal_symbols.h)
QMAKE_CXXFLAGS += $$PYROWAVE_METAL_PREFIX -fvisibility=hidden -fvisibility-inlines-hidden
QMAKE_OBJECTIVE_CFLAGS += $$PYROWAVE_METAL_PREFIX -fvisibility=hidden -fvisibility-inlines-hidden

# The port uses ARC; keep it local to this library (Moonlight's Objective-C++
# uses manual reference counting).
QMAKE_OBJECTIVE_CFLAGS += -fobjc-arc

SOURCES += $$PYROWAVE_METAL_DIR/pyrowave_bitstream.cpp

OBJECTIVE_SOURCES += \
    $$PYROWAVE_METAL_DIR/pyrowave_common.mm \
    $$PYROWAVE_METAL_DIR/pyrowave_decoder.mm

HEADERS += \
    $$PYROWAVE_METAL_GLUE_DIR/pyrowave_metal_symbols.h \
    $$PYROWAVE_METAL_DIR/pyrowave_metal.h \
    $$PYROWAVE_METAL_DIR/pyrowave_common.hpp \
    $$PYROWAVE_METAL_DIR/pyrowave_bitstream.hpp \
    $$PYROWAVE_METAL_DIR/shaders/pyrowave_msl.h
