#ifndef TONE_DSP_H
#define TONE_DSP_H

#include <CoreAudioTypes/CoreAudioTypes.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

typedef struct ToneKernel ToneKernel;

// Waveform indices: 0 = sine, 1 = square, 2 = triangle.

ToneKernel *_Nullable tone_kernel_create(void);
void tone_kernel_destroy(ToneKernel *kernel);

// Call ONLY while the audio engine is stopped.
void tone_kernel_reset(ToneKernel *kernel, double sampleRate);

// Safe from any thread (lock-free).
void tone_kernel_set_frequency(ToneKernel *kernel, double hertz);
void tone_kernel_set_waveform(ToneKernel *kernel, int32_t waveform);
void tone_kernel_set_gate(ToneKernel *kernel, int32_t isOpen);

// Audio thread only. Expects non-interleaved Float32.
void tone_kernel_render(ToneKernel *kernel, AudioBufferList *buffers, uint32_t frameCount);

// Fills `output` with `count` points, nominally -1...1, covering a few cycles of recent audio.
// Call from the thread that calls reset.
void tone_kernel_snapshot(const ToneKernel *kernel, float *output, int32_t count);

#pragma clang assume_nonnull end

#endif
