// A small ABI bridge to the pinned sherpa-onnx C API.
#include "c-api.h"
#include <math.h>
#include <string.h>

const void *sidecue_voice_open(const char *path) {
    SherpaOnnxSpeakerEmbeddingExtractorConfig config = {0};
    config.model = path;
    config.provider = "cpu";
    config.num_threads = 2;
    return SherpaOnnxCreateSpeakerEmbeddingExtractor(&config);
}

void sidecue_voice_close(const void *extractor) {
    SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor);
}

// Return a normalized embedding, or zero if the audio does not yield one.
int32_t sidecue_voice_embed(const void *extractor, const float *pcm, int32_t count,
                            int32_t rate, float *out, int32_t capacity) {
    const int32_t dim = SherpaOnnxSpeakerEmbeddingExtractorDim(extractor);
    if (dim <= 0 || dim > capacity || rate <= 0 || count < rate / 4) return 0;
    const SherpaOnnxOnlineStream *stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor);
    if (!stream) return 0;
    SherpaOnnxOnlineStreamAcceptWaveform(stream, rate, pcm, count);
    SherpaOnnxOnlineStreamInputFinished(stream);
    const float *result = SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream)
        ? SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream) : 0;
    double square = 0;
    if (result) {
        for (int32_t i = 0; i < dim; i++) square += (double)result[i] * result[i];
        if (isfinite(square) && square > 1e-12) {
            const double scale = 1 / sqrt(square);
            for (int32_t i = 0; i < dim; i++) out[i] = result[i] * scale;
        }
        SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(result);
    }
    SherpaOnnxDestroyOnlineStream(stream);
    return isfinite(square) && square > 1e-12 ? dim : 0;
}
