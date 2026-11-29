# Shared PyroWave framing parser (record / length-prefixed framing, partial frames, host
# resolution cap) plus the gated independent-LZ4 group expander and LZ4 v1.10.0 itself.
# For qmake consumers that decode PyroWave (moonlight-qt app.pro, CONFIG pyrowave).

PYROWAVE_CORE_DIR = $$clean_path($$PWD/../core)
PYROWAVE_LZ4_DIR = $$clean_path($$PWD/../third_party/lz4)
INCLUDEPATH *= $$PYROWAVE_CORE_DIR
# lz4.h makes its API default-visible unless this is defined; keep it internal to the app
DEFINES *= LZ4LIB_VISIBILITY=

SOURCES += \
    $$PYROWAVE_CORE_DIR/pyrowaveframing.cpp \
    $$PYROWAVE_CORE_DIR/pyrowavecompression.cpp \
    $$PYROWAVE_LZ4_DIR/lz4.c
HEADERS += \
    $$PYROWAVE_CORE_DIR/pyrowaveframing.h \
    $$PYROWAVE_CORE_DIR/pyrowavecompression.h \
    $$PYROWAVE_LZ4_DIR/lz4.h
