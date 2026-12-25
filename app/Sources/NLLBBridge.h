#import <Foundation/Foundation.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 创建一个 NLLB ONNX Runtime 会话组：encoder_model.onnx / decoder_model.onnx / decoder_with_past_model.onnx。
/// 返回的 handle 需要调用 ykd_nllb_destroy 释放；失败返回 NULL，错误信息写入 errorBuf。
void *ykd_nllb_create(const char *encoderPath,
                      const char *decoderPath,
                      const char *decoderPastPath,
                      char *errorBuf,
                      int errorBufLen);

void ykd_nllb_destroy(void *handle);

/// 用 NLLB 编码输入 token（含源语言 token 和结尾 </s>）并贪心解码。
/// 返回生成的 token 数量（不含 EOS）；失败返回负数，错误信息写入 errorBuf。
int32_t ykd_nllb_generate(void *handle,
                          const int64_t *inputIds,
                          int32_t inputCount,
                          int64_t targetLangId,
                          int32_t maxNewTokens,
                          int64_t *outIds,
                          int32_t outCapacity,
                          char *errorBuf,
                          int errorBufLen);

#ifdef __cplusplus
}
#endif
