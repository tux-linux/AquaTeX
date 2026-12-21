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

/* Keystrokes closer than this belong to the same typing session even across
   short thinking pauses; the delay then scales with the observed key gap. */
#define AQX_TYPING_SESSION_GAP_SECONDS 2.0f
#define AQX_TYPING_DELAY_CAP_SECONDS 1.0f

#ifdef __cplusplus
extern "C" {
#endif

float aqx_effective_compile_delay(int typing_burst, float idle_seconds,
                                  float typing_seconds,
                                  float last_compile_seconds,
                                  float last_edit_gap_seconds);
float aqx_typing_delay_for_gap(float typing_seconds,
                               float last_edit_gap_seconds);
int aqx_engine_child_nice_value(void);

/* Preserve the vertical scroll position (as a fraction of the scrollable
   range) when fit-to-width crop reflow changes the page height. */
float aqx_preserved_fit_pan_y(float pan_y, float old_limit, float new_limit);

#ifdef __cplusplus
}
#endif

#endif /* AQX_POLICY_H */
