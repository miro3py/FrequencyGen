#include "ToneDSP.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define RING_SIZE (1 << 17)
#define RING_MASK (RING_SIZE - 1)

static const double kAmplitude = 0.25;
static const double kGainRampSeconds = 0.015;
static const double kCrossfadeSeconds = 0.010;
static const double kGlideSeconds = 0.005;
static const double kTwoPi = 6.283185307179586;
static const double kMaxCyclesPerSample = 0.49;

struct ToneKernel {
    // Control -> audio.
    _Atomic double targetFrequency;
    _Atomic int32_t targetWaveform;
    _Atomic int32_t gate;

    // Audio-thread state (written by reset only while stopped).
    double sampleRate;
    double phase;
    double frequency;
    double glide;
    double gain;
    double gainStep;
    double mix;
    double mixStep;
    int32_t waveform;
    int32_t previousWaveform;

    // Audio -> UI.
    _Atomic uint64_t written;
    _Atomic float ring[RING_SIZE];
};

ToneKernel *tone_kernel_create(void) {
    ToneKernel *k = calloc(1, sizeof(ToneKernel));
    if (!k) return NULL;
    atomic_init(&k->targetFrequency, 440.0);
    atomic_init(&k->targetWaveform, 0);
    atomic_init(&k->gate, 0);
    atomic_init(&k->written, 0);
    for (int i = 0; i < RING_SIZE; i++) atomic_init(&k->ring[i], 0.0f);
    tone_kernel_reset(k, 48000.0);
    return k;
}

void tone_kernel_destroy(ToneKernel *k) {
    free(k);
}

void tone_kernel_reset(ToneKernel *k, double sampleRate) {
    k->sampleRate = sampleRate;
    k->phase = 0.0;
    k->frequency = atomic_load(&k->targetFrequency);
    k->glide = 1.0 - exp(-1.0 / (kGlideSeconds * sampleRate));
    k->gain = 0.0;
    k->gainStep = 1.0 / (kGainRampSeconds * sampleRate);
    k->mix = 1.0;
    k->mixStep = 1.0 / (kCrossfadeSeconds * sampleRate);
    k->waveform = atomic_load(&k->targetWaveform);
    k->previousWaveform = k->waveform;
    for (int i = 0; i < RING_SIZE; i++) atomic_store_explicit(&k->ring[i], 0.0f, memory_order_relaxed);
    atomic_store(&k->written, 0);
}

void tone_kernel_set_frequency(ToneKernel *k, double hertz) {
    atomic_store_explicit(&k->targetFrequency, hertz, memory_order_relaxed);
}

void tone_kernel_set_waveform(ToneKernel *k, int32_t waveform) {
    atomic_store_explicit(&k->targetWaveform, waveform, memory_order_relaxed);
}

void tone_kernel_set_gate(ToneKernel *k, int32_t isOpen) {
    atomic_store_explicit(&k->gate, isOpen, memory_order_relaxed);
}

// Band-limiting residual for a step discontinuity.
static inline double poly_blep(double t, double dt) {
    if (t < dt) {
        double x = t / dt;
        return x + x - x * x - 1.0;
    }
    if (t > 1.0 - dt) {
        double x = (t - 1.0) / dt;
        return x * x + x + x + 1.0;
    }
    return 0.0;
}

// Band-limiting residual for a slope discontinuity.
static inline double poly_blamp(double t, double dt) {
    if (t < dt) {
        double x = t / dt - 1.0;
        return -x * x * x / 3.0;
    }
    if (t > 1.0 - dt) {
        double x = (t - 1.0) / dt + 1.0;
        return x * x * x / 3.0;
    }
    return 0.0;
}

static inline double wrap(double t) {
    return t >= 1.0 ? t - 1.0 : t;
}

static inline double oscillate(int32_t waveform, double t, double dt) {
    switch (waveform) {
    case 1: {
        double value = t < 0.5 ? 1.0 : -1.0;
        return value + poly_blep(t, dt) - poly_blep(wrap(t + 0.5), dt);
    }
    case 2: {
        double u = wrap(t + 0.25);
        double value = 1.0 - 4.0 * fabs(u - 0.5);
        return value + 4.0 * dt * (poly_blamp(u, dt) - poly_blamp(wrap(u + 0.5), dt));
    }
    default:
        return sin(kTwoPi * t);
    }
}

void tone_kernel_render(ToneKernel *k, AudioBufferList *buffers, uint32_t frameCount) {
    if (buffers->mNumberBuffers == 0) return;

    const double limit = kMaxCyclesPerSample * k->sampleRate;
    double target = atomic_load_explicit(&k->targetFrequency, memory_order_relaxed);
    if (target > limit) target = limit;
    const int32_t requested = atomic_load_explicit(&k->targetWaveform, memory_order_relaxed);
    const double gateTarget = atomic_load_explicit(&k->gate, memory_order_relaxed) ? 1.0 : 0.0;

    float *out = buffers->mBuffers[0].mData;
    uint64_t written = atomic_load_explicit(&k->written, memory_order_relaxed);

    for (uint32_t i = 0; i < frameCount; i++) {
        // A new waveform is accepted only once the previous crossfade finished.
        if (requested != k->waveform && k->mix >= 1.0) {
            k->previousWaveform = k->waveform;
            k->waveform = requested;
            k->mix = 0.0;
        }

        k->frequency += (target - k->frequency) * k->glide;
        const double dt = k->frequency / k->sampleRate;

        double value = oscillate(k->waveform, k->phase, dt);
        if (k->mix < 1.0) {
            const double previous = oscillate(k->previousWaveform, k->phase, dt);
            value = previous + (value - previous) * k->mix;
            k->mix = fmin(1.0, k->mix + k->mixStep);
        }

        if (k->gain < gateTarget) k->gain = fmin(gateTarget, k->gain + k->gainStep);
        else if (k->gain > gateTarget) k->gain = fmax(gateTarget, k->gain - k->gainStep);
        const double envelope = k->gain * k->gain * (3.0 - 2.0 * k->gain);

        const float sample = (float)(value * envelope * kAmplitude);
        out[i] = sample;
        atomic_store_explicit(&k->ring[written & RING_MASK], sample, memory_order_relaxed);
        written++;

        k->phase = wrap(k->phase + dt);
    }

    atomic_store_explicit(&k->written, written, memory_order_release);

    for (uint32_t b = 1; b < buffers->mNumberBuffers; b++) {
        memcpy(buffers->mBuffers[b].mData, out, frameCount * sizeof(float));
    }
}

static inline float ring_at(const ToneKernel *k, int64_t index) {
    if (index < 0) return 0.0f;
    return atomic_load_explicit(&k->ring[index & RING_MASK], memory_order_relaxed);
}

void tone_kernel_snapshot(const ToneKernel *k, float *output, int32_t count) {
    if (count < 2) return;

    const double frequency = fmin(atomic_load_explicit(&k->targetFrequency, memory_order_relaxed),
                                  kMaxCyclesPerSample * k->sampleRate);
    const double period = k->sampleRate / frequency;
    const double longest = fmin(2.0 * k->sampleRate, RING_SIZE * 0.75);
    const double window = fmin(fmax(3.0 * period, 48.0), longest);
    const int64_t written = (int64_t)atomic_load_explicit(&k->written, memory_order_acquire);

    double start = (double)(written - 2) - window;

    // Rising zero-crossing trigger. Slow tones scroll freely instead.
    if (frequency >= 20.0) {
        const int64_t newest = (int64_t)floor(start);
        const int64_t oldest = newest - (int64_t)period - 2;
        for (int64_t i = newest; i > oldest; i--) {
            const float a = ring_at(k, i - 1);
            const float b = ring_at(k, i);
            if (a < 0.0f && b >= 0.0f) {
                start = (double)(i - 1) + (double)(-a / (b - a));
                break;
            }
        }
    }

    for (int32_t n = 0; n < count; n++) {
        const double position = start + window * n / (count - 1);
        const int64_t index = (int64_t)floor(position);
        const float fraction = (float)(position - (double)index);
        const float a = ring_at(k, index);
        const float b = ring_at(k, index + 1);
        output[n] = (a + (b - a) * fraction) / (float)kAmplitude;
    }
}
