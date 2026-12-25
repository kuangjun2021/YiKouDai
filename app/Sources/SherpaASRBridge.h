#ifndef SherpaASRBridge_h
#define SherpaASRBridge_h

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 创建 Sherpa 中文流式识别器（zh-14M int8）。返回句柄，失败返回 NULL 并在 errorBuf 写原因。
void *ykd_sherpa_create(const char *modelDir, char *errorBuf, int errorBufLen);

/// 释放识别器。
void ykd_sherpa_destroy(void *handle);

/// 把 16k 单声道浮点采样整段送进 Sherpa，返回 UTF-8 文本字节数；失败返回 -1。
int32_t ykd_sherpa_transcribe(void *handle,
                              const float *samples,
                              int32_t count,
                              char *outText,
                              int32_t outCap,
                              char *errorBuf,
                              int errorBufLen);

/// 创建 Sherpa 离线 transducers（Tiny Malaysian STT：马来/英语/中文/泰米尔/混说）。
void *ykd_sherpa_offline_create(const char *modelDir, char *errorBuf, int errorBufLen);
void ykd_sherpa_offline_destroy(void *handle);
int32_t ykd_sherpa_offline_transcribe(void *handle,
                                      const float *samples,
                                      int32_t count,
                                      char *outText,
                                      int32_t outCap,
                                      char *errorBuf,
                                      int errorBufLen);

#ifdef __cplusplus
}
#endif

#endif /* SherpaASRBridge_h */
