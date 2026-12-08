#pragma once
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// A real-time pitch shifter built on Signalsmith Stretch. Create and configure
/// it off the audio thread; `ssb_process` and the setters never allocate.
typedef struct SSBPitchShifter SSBPitchShifter;

/// `blockSeconds` sets the analysis window: longer is more accurate on low notes but adds latency.
SSBPitchShifter *ssb_create(int channels, double sampleRate, double blockSeconds);
void ssb_destroy(SSBPitchShifter *shifter);
/// Clears all internal state (also safe on the audio thread).
void ssb_reset(SSBPitchShifter *shifter);
/// Pitch shift in semitones; `keepFormants` keeps voices sounding natural.
void ssb_set_transpose(SSBPitchShifter *shifter, float semitones, bool keepFormants);
/// Total delay between input and output, in frames.
int ssb_latency(const SSBPitchShifter *shifter);
/// Shifts `frames` frames of planar audio; input and output may not overlap.
void ssb_process(SSBPitchShifter *shifter, const float *const *input, float *const *output, int frames);

#ifdef __cplusplus
}
#endif
