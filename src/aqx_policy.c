/*
 * aqx_policy.c -- pure compile-delay policy (testable headless).
 */
#include "aqx_policy.h"

float aqx_typing_delay_for_gap(float typing_seconds,
                               float last_edit_gap_seconds)
{
    float d, scaled;
    if (typing_seconds < 0.0f) typing_seconds = 0.0f;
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
