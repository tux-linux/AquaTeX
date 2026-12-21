/*
 * aqx_policy.c -- pure compile-delay policy (testable headless).
 */
#include "aqx_policy.h"

float aqx_effective_compile_delay(int typing_burst, float idle_seconds,
                                  float typing_seconds,
                                  float last_compile_seconds)
{
    float d;
    if (idle_seconds < 0.0f) idle_seconds = 0.0f;
    if (typing_seconds < 0.0f) typing_seconds = 0.0f;
    d = typing_burst ? typing_seconds : idle_seconds;
    if (last_compile_seconds > AQX_SLOW_COMPILE_SECONDS &&
        d < typing_seconds)
        d = typing_seconds;
    if (d < 0.0f) d = 0.0f;
    return d;
}

int aqx_engine_child_nice_value(void)
{
    return AQX_ENGINE_CHILD_NICE;
}
