/*
 * aqx_policy.h -- small pure scheduling policy helpers for AquaTeX.
 */
#ifndef AQX_POLICY_H
#define AQX_POLICY_H

/* Background engine children run at low scheduling priority so typing and
   scrolling stay responsive on single-CPU PowerPC systems. */
#define AQX_ENGINE_CHILD_NICE 15

/* Once a compile takes longer than this, an isolated edit uses the typing
   debounce delay too, avoiding immediately launching a heavy compile on the
   first keystroke after a thinking pause. */
#define AQX_SLOW_COMPILE_SECONDS 0.9f

#ifdef __cplusplus
extern "C" {
#endif

float aqx_effective_compile_delay(int typing_burst, float idle_seconds,
                                  float typing_seconds,
                                  float last_compile_seconds);
int aqx_engine_child_nice_value(void);

#ifdef __cplusplus
}
#endif

#endif /* AQX_POLICY_H */
