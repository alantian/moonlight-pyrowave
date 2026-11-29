# Shared PyroWave client core for qmake consumers (moonlight-qt app.pro): include path and
# the header-only policy headers (bitrate model, bandwidth, link/calibration policy, packet
# loss warning, hold-last-frame policy). Clients include core headers by bare name, e.g. "pyrowavebitrate.h".
# pyrowavebitrate.h reads the codec's regression table from codec/src/eval-results, so the
# codec tree must be present even in builds that do not compile the codec.
# The framing parser and LZ4 expander are in pyrowave-framing.pri.

PYROWAVE_CORE_DIR = $$clean_path($$PWD/../core)
INCLUDEPATH *= $$PYROWAVE_CORE_DIR

HEADERS += \
    $$PYROWAVE_CORE_DIR/pyrowavebandwidth.h \
    $$PYROWAVE_CORE_DIR/pyrowavebitrate.h \
    $$PYROWAVE_CORE_DIR/pyrowavecalibrationpolicy.h \
    $$PYROWAVE_CORE_DIR/pyrowaveholdlastframe.h \
    $$PYROWAVE_CORE_DIR/pyrowavelinkpolicy.h \
    $$PYROWAVE_CORE_DIR/pyrowavepacketlosswarning.h
