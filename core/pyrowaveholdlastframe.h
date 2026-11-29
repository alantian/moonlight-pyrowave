#pragma once

#include <cstdint>

// "Hold Last Good PyroWave Frame" (client option, default off; idea and 100 ms limit from
// aixile/moonlight-ios PyroWaveRenderer). When a frame arrives with packets missing (lost and
// not recovered by FEC), the client drops it and keeps showing the last complete frame instead
// of decoding the damaged partial frame, but only within MaxHoldUs of that complete frame. If
// the loss continues past that, partial frames decode again, so motion keeps going (blurred
// where detail was lost) instead of freezing.
//
// One instance per stream, used on the thread that decodes. Times come from any monotonic
// microsecond clock. Presenting (or not) is up to the client: shouldHold() == true means
// "don't decode or present this frame".
class PyroWaveHoldLastFrame {
public:
    // The same settings key, label and default on every client (Qt QSettings, Android
    // SharedPreferences, iOS NSUserDefaults / tvOS Settings.bundle).
    static constexpr const char* SettingKey = "pyroWaveHoldLastFrame";
    static constexpr const char* SettingName = "Hold Last Good PyroWave Frame";
    static constexpr bool DefaultEnabled = false;
    // Longest a complete frame stays on screen in place of damaged ones
    static constexpr uint64_t MaxHoldUs = 100000;

    explicit PyroWaveHoldLastFrame(bool enabled = DefaultEnabled) : m_Enabled(enabled) {}

    bool enabled() const { return m_Enabled; }
    void setEnabled(bool enabled) { m_Enabled = enabled; }

    // Before decoding a frame. missingPackets: any of its packets were lost. True if the
    // frame should be dropped so the last complete frame stays on screen. Nothing is held
    // before the first complete frame, or once MaxHoldUs have passed since the last one.
    bool shouldHold(uint64_t nowUs, bool missingPackets)
    {
        if (!m_Enabled || !missingPackets || m_LastCompleteUs == 0) return false;
        if (nowUs > m_LastCompleteUs && nowUs - m_LastCompleteUs >= MaxHoldUs) return false;
        ++m_HeldFrames;
        return true;
    }

    // After a frame was decoded for display. complete: it had no missing packets and the
    // parser found every record (not a partial frame).
    void frameDecoded(uint64_t nowUs, bool complete)
    {
        if (complete) m_LastCompleteUs = nowUs ? nowUs : 1;
    }

    // New stream or decoder: nothing to hold on to
    void reset() { m_LastCompleteUs = 0; }

    // Frames dropped by shouldHold() so far, for stats / logs
    uint32_t heldFrames() const { return m_HeldFrames; }

private:
    uint64_t m_LastCompleteUs = 0;
    uint32_t m_HeldFrames = 0;
    bool m_Enabled;
};
