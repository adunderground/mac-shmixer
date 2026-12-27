#include "RenderCore.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct RenderState {
    _Atomic float gain;
    _Atomic bool active;
    _Atomic float peak;
    _Atomic float inputPeak;
    _Atomic unsigned long long cycles;
    float current; // audio thread only
};

RenderState *RenderStateCreate(float gain, bool active) {
    RenderState *s = calloc(1, sizeof(RenderState));
    atomic_init(&s->gain, gain);
    atomic_init(&s->active, active);
    s->current = active ? gain : 1.0f;
    return s;
}
void RenderStateFree(RenderState *s) { free(s); }
void RenderStateSetGain(RenderState *s, float g) { atomic_store(&s->gain, g); }
void RenderStateSetActive(RenderState *s, bool a) { atomic_store(&s->active, a); }
float RenderStateTakePeak(RenderState *s) { return atomic_exchange(&s->peak, 0.0f); }
float RenderStateTakeInputPeak(RenderState *s) { return atomic_exchange(&s->inputPeak, 0.0f); }
unsigned long long RenderStateCycles(RenderState *s) { return atomic_load(&s->cycles); }

OSStatus RenderProc(AudioObjectID device, const AudioTimeStamp *now,
                    const AudioBufferList *input, const AudioTimeStamp *inputTime,
                    AudioBufferList *output, const AudioTimeStamp *outputTime, void *context) {
    RenderState *s = context;
    atomic_fetch_add(&s->cycles, 1);

    float *dst[2] = {NULL, NULL};
    UInt32 stride[2] = {1, 1}, capacity[2] = {0, 0}, found = 0;
    for (UInt32 b = 0; b < output->mNumberBuffers; b++) {
        AudioBuffer *buf = &output->mBuffers[b];
        if (!buf->mData || !buf->mNumberChannels) continue;
        memset(buf->mData, 0, buf->mDataByteSize);
        for (UInt32 c = 0; c < buf->mNumberChannels && found < 2; c++, found++) {
            dst[found] = (float *)buf->mData + c;
            stride[found] = buf->mNumberChannels;
            capacity[found] = buf->mDataByteSize / (sizeof(float) * buf->mNumberChannels);
        }
    }
    if (!input->mNumberBuffers) return noErr;

    // The tap is always the last input; earlier ones belong to the device itself (e.g. its mic).
    const AudioBuffer *in = &input->mBuffers[input->mNumberBuffers - 1];
    if (!in->mData || !in->mNumberChannels) return noErr;
    const float *src = in->mData;
    const UInt32 ch = in->mNumberChannels;
    UInt32 frames = in->mDataByteSize / (sizeof(float) * ch);

    const bool active = atomic_load(&s->active);
    const float target = active ? atomic_load(&s->gain) : 1.0f;
    float g = s->current, peak = 0, inPeak = 0;

    for (UInt32 i = 0; i < frames; i++) {
        g += (target - g) * 0.002f; // ~10 ms glide, so moving the slider never clicks
        float inL = src[i * ch], inR = ch > 1 ? src[i * ch + 1] : inL;
        float l = inL * g, r = inR * g;
        inPeak = fmaxf(inPeak, fmaxf(fabsf(inL), fabsf(inR)));
        peak = fmaxf(peak, fmaxf(fabsf(l), fabsf(r)));
        if (!active) continue;
        if (found == 1) {
            if (i < capacity[0]) dst[0][i * stride[0]] = 0.5f * (l + r);
        } else if (found == 2) {
            if (i < capacity[0]) dst[0][i * stride[0]] = l;
            if (i < capacity[1]) dst[1][i * stride[1]] = r;
        }
    }
    if (fabsf(target - g) < 1e-5f) g = target;
    s->current = g;
    if (peak > atomic_load(&s->peak)) atomic_store(&s->peak, peak);
    if (inPeak > atomic_load(&s->inputPeak)) atomic_store(&s->inputPeak, inPeak);
    return noErr;
}
