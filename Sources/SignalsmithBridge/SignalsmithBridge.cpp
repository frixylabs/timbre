#include "SignalsmithBridge.h"
#include "signalsmith-stretch.h"

struct SSBPitchShifter {
    signalsmith::stretch::SignalsmithStretch<float> stretch;
    int channels = 2;
};

SSBPitchShifter *ssb_create(int channels, double sampleRate, double blockSeconds) {
    auto *shifter = new SSBPitchShifter();
    shifter->channels = channels;
    // The library's default shape (a quarter-block hop), with its computation spread
    // evenly over calls so no single audio callback has to do a whole block's work.
    int block = int(sampleRate * blockSeconds);
    shifter->stretch.configure(channels, block, block / 4, true);
    // Formants, when kept, follow a "true envelope" whose detail adapts to a voice's
    // pitch, looked for between 60 Hz and 1 kHz.
    shifter->stretch.setFormantTrueEnvelope(true, float(60.0 / sampleRate), float(1000.0 / sampleRate));
    return shifter;
}

void ssb_destroy(SSBPitchShifter *shifter) { delete shifter; }

void ssb_reset(SSBPitchShifter *shifter) { shifter->stretch.reset(); }

void ssb_set_transpose(SSBPitchShifter *shifter, float semitones, bool keepFormants) {
    shifter->stretch.setTransposeSemitones(semitones);
    // Formants stay where they were (0 semitones), compensating for the pitch shift.
    shifter->stretch.setFormantSemitones(0, keepFormants);
}

int ssb_latency(const SSBPitchShifter *shifter) {
    return shifter->stretch.inputLatency() + shifter->stretch.outputLatency();
}

void ssb_process(SSBPitchShifter *shifter, const float *const *input, float *const *output, int frames) {
    shifter->stretch.process(input, frames, output, frames);
}
