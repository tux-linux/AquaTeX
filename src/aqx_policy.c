/*
 * aqx_policy.c -- pure compile-delay policy (testable headless).
 */
#include "aqx_policy.h"

float aqx_typing_delay_for_gap(float typing_seconds,
                               float last_edit_gap_seconds)
{
    float d, scaled;
    if (typing_seconds <= 0.0f) return 0.0f; /* explicit immediate/live mode */
    d = typing_seconds;
    if (last_edit_gap_seconds > 0.0f) {
        scaled = last_edit_gap_seconds * 1.5f;
        if (scaled > d) d = scaled;
    }
    if (d > AQX_TYPING_DELAY_CAP_SECONDS) d = AQX_TYPING_DELAY_CAP_SECONDS;
    if (d < 0.0f) d = 0.0f;
    return d;
}

float aqx_effective_compile_delay(int typing_burst, float idle_seconds,
                                  float typing_seconds,
                                  float last_compile_seconds,
                                  float last_edit_gap_seconds)
{
    float d, typingTarget;
    if (idle_seconds < 0.0f) idle_seconds = 0.0f;
    if (typing_seconds < 0.0f) typing_seconds = 0.0f;
    typingTarget = aqx_typing_delay_for_gap(typing_seconds,
                                            last_edit_gap_seconds);
    d = typing_burst ? typingTarget : idle_seconds;
    if (last_compile_seconds > AQX_SLOW_COMPILE_SECONDS && d < typingTarget)
        d = typingTarget;
    if (d < 0.0f) d = 0.0f;
    return d;
}

int aqx_engine_child_nice_value(void)
{
    return AQX_ENGINE_CHILD_NICE;
}

float aqx_preserved_fit_pan_y(float pan_y, float old_limit, float new_limit)
{
    float frac;
    if (new_limit <= 0.0f) return 0.0f;
    if (old_limit <= 0.001f) return -new_limit; /* default: top-aligned */
    frac = (pan_y + old_limit) / (2.0f * old_limit);
    if (frac < 0.0f) frac = 0.0f;
    if (frac > 1.0f) frac = 1.0f;
    return -new_limit + frac * 2.0f * new_limit;
}
