// SherpaLayoutProbe.c — see the header for what each probe pins. Field
// order inside offsets[] matches the declaration order of the named fields
// listed in swift/Tests/SkyfallVoiceTests/SherpaStructTests.swift.

#include "SherpaLayoutProbe.h"

static SherpaProbeLayout makeLayout(
    size_t size, size_t stride, size_t count, const size_t *offsets) {
  SherpaProbeLayout layout;
  layout.size = size;
  layout.stride = stride;
  layout.offset_count = count;
  for (size_t i = 0; i < 16; i++) {
    layout.offsets[i] = i < count ? offsets[i] : 0;
  }
  return layout;
}

SherpaProbeLayout SherpaProbeFeatureConfig(void) {
  // sample_rate, feature_dim
  size_t offsets[2] = {
      offsetof(SherpaOnnxFeatureConfig, sample_rate),
      offsetof(SherpaOnnxFeatureConfig, feature_dim),
  };
  return makeLayout(sizeof(SherpaOnnxFeatureConfig),
                    sizeof(SherpaOnnxFeatureConfig), 2, offsets);
}

SherpaProbeLayout SherpaProbeTransducerModelConfig(void) {
  // encoder, decoder, joiner
  size_t offsets[3] = {
      offsetof(SherpaOnnxOfflineTransducerModelConfig, encoder),
      offsetof(SherpaOnnxOfflineTransducerModelConfig, decoder),
      offsetof(SherpaOnnxOfflineTransducerModelConfig, joiner),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineTransducerModelConfig),
                    sizeof(SherpaOnnxOfflineTransducerModelConfig), 3,
                    offsets);
}

SherpaProbeLayout SherpaProbeSingleModelConfig(void) {
  // model
  size_t offsets[1] = {offsetof(SherpaOnnxOfflineParaformerModelConfig, model)};
  return makeLayout(sizeof(SherpaOnnxOfflineParaformerModelConfig),
                    sizeof(SherpaOnnxOfflineParaformerModelConfig), 1,
                    offsets);
}

SherpaProbeLayout SherpaProbeWhisperModelConfig(void) {
  // encoder, decoder, language, task, tail_paddings,
  // enable_token_timestamps, enable_segment_timestamps
  size_t offsets[7] = {
      offsetof(SherpaOnnxOfflineWhisperModelConfig, encoder),
      offsetof(SherpaOnnxOfflineWhisperModelConfig, decoder),
      offsetof(SherpaOnnxOfflineWhisperModelConfig, language),
      offsetof(SherpaOnnxOfflineWhisperModelConfig, task),
      offsetof(SherpaOnnxOfflineWhisperModelConfig, tail_paddings),
      offsetof(SherpaOnnxOfflineWhisperModelConfig, enable_token_timestamps),
      offsetof(SherpaOnnxOfflineWhisperModelConfig, enable_segment_timestamps),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineWhisperModelConfig),
                    sizeof(SherpaOnnxOfflineWhisperModelConfig), 7, offsets);
}

SherpaProbeLayout SherpaProbeLMConfig(void) {
  // model, scale
  size_t offsets[2] = {
      offsetof(SherpaOnnxOfflineLMConfig, model),
      offsetof(SherpaOnnxOfflineLMConfig, scale),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineLMConfig),
                    sizeof(SherpaOnnxOfflineLMConfig), 2, offsets);
}

SherpaProbeLayout SherpaProbeSenseVoiceModelConfig(void) {
  // model, language, use_itn
  size_t offsets[3] = {
      offsetof(SherpaOnnxOfflineSenseVoiceModelConfig, model),
      offsetof(SherpaOnnxOfflineSenseVoiceModelConfig, language),
      offsetof(SherpaOnnxOfflineSenseVoiceModelConfig, use_itn),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineSenseVoiceModelConfig),
                    sizeof(SherpaOnnxOfflineSenseVoiceModelConfig), 3,
                    offsets);
}

SherpaProbeLayout SherpaProbeMoonshineModelConfig(void) {
  // preprocessor, encoder, uncached_decoder, cached_decoder, merged_decoder
  size_t offsets[5] = {
      offsetof(SherpaOnnxOfflineMoonshineModelConfig, preprocessor),
      offsetof(SherpaOnnxOfflineMoonshineModelConfig, encoder),
      offsetof(SherpaOnnxOfflineMoonshineModelConfig, uncached_decoder),
      offsetof(SherpaOnnxOfflineMoonshineModelConfig, cached_decoder),
      offsetof(SherpaOnnxOfflineMoonshineModelConfig, merged_decoder),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineMoonshineModelConfig),
                    sizeof(SherpaOnnxOfflineMoonshineModelConfig), 5, offsets);
}

SherpaProbeLayout SherpaProbeOfflineModelConfig(void) {
  // transducer, paraformer, nemo_ctc, whisper, tdnn, tokens, num_threads,
  // debug, provider, model_type, modeling_unit, bpe_vocab, telespeech_ctc,
  // sense_voice, moonshine
  size_t offsets[15] = {
      offsetof(SherpaOnnxOfflineModelConfig, transducer),
      offsetof(SherpaOnnxOfflineModelConfig, paraformer),
      offsetof(SherpaOnnxOfflineModelConfig, nemo_ctc),
      offsetof(SherpaOnnxOfflineModelConfig, whisper),
      offsetof(SherpaOnnxOfflineModelConfig, tdnn),
      offsetof(SherpaOnnxOfflineModelConfig, tokens),
      offsetof(SherpaOnnxOfflineModelConfig, num_threads),
      offsetof(SherpaOnnxOfflineModelConfig, debug),
      offsetof(SherpaOnnxOfflineModelConfig, provider),
      offsetof(SherpaOnnxOfflineModelConfig, model_type),
      offsetof(SherpaOnnxOfflineModelConfig, modeling_unit),
      offsetof(SherpaOnnxOfflineModelConfig, bpe_vocab),
      offsetof(SherpaOnnxOfflineModelConfig, telespeech_ctc),
      offsetof(SherpaOnnxOfflineModelConfig, sense_voice),
      offsetof(SherpaOnnxOfflineModelConfig, moonshine),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineModelConfig),
                    sizeof(SherpaOnnxOfflineModelConfig), 15, offsets);
}

SherpaProbeLayout SherpaProbeCtcFstDecoderConfig(void) {
  // graph, max_active
  size_t offsets[2] = {
      offsetof(SherpaOnnxOfflineCtcFstDecoderConfig, graph),
      offsetof(SherpaOnnxOfflineCtcFstDecoderConfig, max_active),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineCtcFstDecoderConfig),
                    sizeof(SherpaOnnxOfflineCtcFstDecoderConfig), 2, offsets);
}

SherpaProbeLayout SherpaProbeHomophoneReplacerConfig(void) {
  // dict_dir, lexicon, rule_fsts
  size_t offsets[3] = {
      offsetof(SherpaOnnxHomophoneReplacerConfig, dict_dir),
      offsetof(SherpaOnnxHomophoneReplacerConfig, lexicon),
      offsetof(SherpaOnnxHomophoneReplacerConfig, rule_fsts),
  };
  return makeLayout(sizeof(SherpaOnnxHomophoneReplacerConfig),
                    sizeof(SherpaOnnxHomophoneReplacerConfig), 3, offsets);
}

SherpaProbeLayout SherpaProbeOfflineRecognizerConfig(void) {
  // feat_config, model_config, lm_config, decoding_method,
  // max_active_paths, hotwords_file, hotwords_score, rule_fsts, rule_fars,
  // blank_penalty, hr, ctc_fst_decoder_config
  size_t offsets[12] = {
      offsetof(SherpaOnnxOfflineRecognizerConfig, feat_config),
      offsetof(SherpaOnnxOfflineRecognizerConfig, model_config),
      offsetof(SherpaOnnxOfflineRecognizerConfig, lm_config),
      offsetof(SherpaOnnxOfflineRecognizerConfig, decoding_method),
      offsetof(SherpaOnnxOfflineRecognizerConfig, max_active_paths),
      offsetof(SherpaOnnxOfflineRecognizerConfig, hotwords_file),
      offsetof(SherpaOnnxOfflineRecognizerConfig, hotwords_score),
      offsetof(SherpaOnnxOfflineRecognizerConfig, rule_fsts),
      offsetof(SherpaOnnxOfflineRecognizerConfig, rule_fars),
      offsetof(SherpaOnnxOfflineRecognizerConfig, blank_penalty),
      offsetof(SherpaOnnxOfflineRecognizerConfig, hr),
      offsetof(SherpaOnnxOfflineRecognizerConfig, ctc_fst_decoder_config),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineRecognizerConfig),
                    sizeof(SherpaOnnxOfflineRecognizerConfig), 12, offsets);
}

SherpaProbeLayout SherpaProbeSileroVadModelConfig(void) {
  // model, threshold, min_silence_duration, min_speech_duration,
  // window_size, max_speech_duration
  size_t offsets[6] = {
      offsetof(SherpaOnnxSileroVadModelConfig, model),
      offsetof(SherpaOnnxSileroVadModelConfig, threshold),
      offsetof(SherpaOnnxSileroVadModelConfig, min_silence_duration),
      offsetof(SherpaOnnxSileroVadModelConfig, min_speech_duration),
      offsetof(SherpaOnnxSileroVadModelConfig, window_size),
      offsetof(SherpaOnnxSileroVadModelConfig, max_speech_duration),
  };
  return makeLayout(sizeof(SherpaOnnxSileroVadModelConfig),
                    sizeof(SherpaOnnxSileroVadModelConfig), 6, offsets);
}

SherpaProbeLayout SherpaProbeTenVadModelConfig(void) {
  // model, threshold, min_silence_duration, min_speech_duration,
  // window_size, max_speech_duration
  size_t offsets[6] = {
      offsetof(SherpaOnnxTenVadModelConfig, model),
      offsetof(SherpaOnnxTenVadModelConfig, threshold),
      offsetof(SherpaOnnxTenVadModelConfig, min_silence_duration),
      offsetof(SherpaOnnxTenVadModelConfig, min_speech_duration),
      offsetof(SherpaOnnxTenVadModelConfig, window_size),
      offsetof(SherpaOnnxTenVadModelConfig, max_speech_duration),
  };
  return makeLayout(sizeof(SherpaOnnxTenVadModelConfig),
                    sizeof(SherpaOnnxTenVadModelConfig), 6, offsets);
}

SherpaProbeLayout SherpaProbeVadModelConfig(void) {
  // silero_vad, sample_rate, num_threads, provider, debug, ten_vad
  size_t offsets[6] = {
      offsetof(SherpaOnnxVadModelConfig, silero_vad),
      offsetof(SherpaOnnxVadModelConfig, sample_rate),
      offsetof(SherpaOnnxVadModelConfig, num_threads),
      offsetof(SherpaOnnxVadModelConfig, provider),
      offsetof(SherpaOnnxVadModelConfig, debug),
      offsetof(SherpaOnnxVadModelConfig, ten_vad),
  };
  return makeLayout(sizeof(SherpaOnnxVadModelConfig),
                    sizeof(SherpaOnnxVadModelConfig), 6, offsets);
}

SherpaProbeLayout SherpaProbeSpeechSegment(void) {
  // start, samples, n
  size_t offsets[3] = {
      offsetof(SherpaOnnxSpeechSegment, start),
      offsetof(SherpaOnnxSpeechSegment, samples),
      offsetof(SherpaOnnxSpeechSegment, n),
  };
  return makeLayout(sizeof(SherpaOnnxSpeechSegment),
                    sizeof(SherpaOnnxSpeechSegment), 3, offsets);
}

SherpaProbeLayout SherpaProbeOfflineRecognizerResult(void) {
  // text, timestamps, count, tokens, tokens_arr, json, lang, emotion,
  // event, durations, ys_log_probs, segment_timestamps, segment_durations,
  // segment_texts, segment_texts_arr, segment_count
  size_t offsets[16] = {
      offsetof(SherpaOnnxOfflineRecognizerResult, text),
      offsetof(SherpaOnnxOfflineRecognizerResult, timestamps),
      offsetof(SherpaOnnxOfflineRecognizerResult, count),
      offsetof(SherpaOnnxOfflineRecognizerResult, tokens),
      offsetof(SherpaOnnxOfflineRecognizerResult, tokens_arr),
      offsetof(SherpaOnnxOfflineRecognizerResult, json),
      offsetof(SherpaOnnxOfflineRecognizerResult, lang),
      offsetof(SherpaOnnxOfflineRecognizerResult, emotion),
      offsetof(SherpaOnnxOfflineRecognizerResult, event),
      offsetof(SherpaOnnxOfflineRecognizerResult, durations),
      offsetof(SherpaOnnxOfflineRecognizerResult, ys_log_probs),
      offsetof(SherpaOnnxOfflineRecognizerResult, segment_timestamps),
      offsetof(SherpaOnnxOfflineRecognizerResult, segment_durations),
      offsetof(SherpaOnnxOfflineRecognizerResult, segment_texts),
      offsetof(SherpaOnnxOfflineRecognizerResult, segment_texts_arr),
      offsetof(SherpaOnnxOfflineRecognizerResult, segment_count),
  };
  return makeLayout(sizeof(SherpaOnnxOfflineRecognizerResult),
                    sizeof(SherpaOnnxOfflineRecognizerResult), 16, offsets);
}