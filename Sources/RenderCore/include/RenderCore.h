#pragma once
#include <CoreAudio/CoreAudio.h>

// State shared between the app and one real-time audio callback.
typedef struct RenderState RenderState;

RenderState *_Nonnull RenderStateCreate(float gain, bool active);
void RenderStateFree(RenderState *_Nonnull s);
void RenderStateSetGain(RenderState *_Nonnull s, float gain);
// active: write the app's audio to the device. Inactive: only measure levels.
void RenderStateSetActive(RenderState *_Nonnull s, bool active);
// Highest level since the last call (0...1+), before and after the gain.
float RenderStateTakePeak(RenderState *_Nonnull s);
float RenderStateTakeInputPeak(RenderState *_Nonnull s);
unsigned long long RenderStateCycles(RenderState *_Nonnull s);

OSStatus RenderProc(AudioObjectID device, const AudioTimeStamp *_Nonnull now,
                    const AudioBufferList *_Nonnull input, const AudioTimeStamp *_Nonnull inputTime,
                    AudioBufferList *_Nonnull output, const AudioTimeStamp *_Nonnull outputTime,
                    void *_Nullable context);
