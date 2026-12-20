// SherpaLayoutProbe.h
//
// sizeof/offsetof probe for the sherpa-onnx C structs that SkyfallVoice
// passes across the dlopen'd C API. The Swift test target compares every
// value against MemoryLayout<T>.size/stride/offset(of:) to pin the layout
// of the structs imported from the vendored c-api.h (the round-6 bug:
// hand-written Swift mirrors laid out nested struct fields with the inner
// struct's size instead of its padded sizeof, shifting fields such as
// SherpaOnnxVadModelConfig.sample_rate from offset 32 to 28).
//
// Each probe returns the struct's size and stride plus the offsetof of up
// to 16 fields in declaration order; the matching Swift test names every
// offset.

#ifndef SHERPA_LAYOUT_PROBE_H
#define SHERPA_LAYOUT_PROBE_H

#include <stddef.h>
#include <stdint.h>

#include "c-api.h"

typedef struct SherpaProbeLayout {
  size_t size;
  size_t stride;
  size_t offset_count;
  size_t offsets[16];
} SherpaProbeLayout;

/// Index accessor: the fixed-length array imports into Swift as a tuple,
/// which cannot be subscripted, so tests read offsets through this.
static inline size_t SherpaProbeOffset(SherpaProbeLayout layout,
                                       size_t index) {
  return layout.offsets[index];
}

SherpaProbeLayout SherpaProbeFeatureConfig(void);
SherpaProbeLayout SherpaProbeTransducerModelConfig(void);
SherpaProbeLayout SherpaProbeSingleModelConfig(void);
SherpaProbeLayout SherpaProbeWhisperModelConfig(void);
SherpaProbeLayout SherpaProbeLMConfig(void);
SherpaProbeLayout SherpaProbeSenseVoiceModelConfig(void);
SherpaProbeLayout SherpaProbeMoonshineModelConfig(void);
SherpaProbeLayout SherpaProbeOfflineModelConfig(void);
SherpaProbeLayout SherpaProbeCtcFstDecoderConfig(void);
SherpaProbeLayout SherpaProbeHomophoneReplacerConfig(void);
SherpaProbeLayout SherpaProbeOfflineRecognizerConfig(void);
SherpaProbeLayout SherpaProbeSileroVadModelConfig(void);
SherpaProbeLayout SherpaProbeTenVadModelConfig(void);
SherpaProbeLayout SherpaProbeVadModelConfig(void);
SherpaProbeLayout SherpaProbeSpeechSegment(void);
SherpaProbeLayout SherpaProbeOfflineRecognizerResult(void);

#endif  // SHERPA_LAYOUT_PROBE_H