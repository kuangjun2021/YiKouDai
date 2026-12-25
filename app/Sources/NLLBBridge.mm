#import "NLLBBridge.h"
#import "onnxruntime.h"

#include <float.h>
#include <string.h>

@interface YKDNLLBHandle : NSObject
@property(nonatomic, strong) ORTEnv *env;
/// 每次翻译按 encoder -> decoder -> decoder_with_past 顺序加载一个、用完立即释放，避免三份权重同时驻留。
@property(nonatomic, copy) NSString *encoderPath;
@property(nonatomic, copy) NSString *decoderPath;
@property(nonatomic, copy) NSString *decoderPastPath;
@end

@implementation YKDNLLBHandle
@end

static void ykd_nllb_set_error(char *buf, int len, NSString *msg) {
    if (!buf || len <= 0) return;
    const char *c = msg.UTF8String ?: "";
    strncpy(buf, c, (size_t)len - 1);
    buf[len - 1] = '\0';
}

static NSString *ykd_nllb_error_text(NSError *error, NSString *fallback) {
    if (error.localizedDescription.length > 0) return error.localizedDescription;
    return fallback;
}

static ORTValue *ykd_nllb_tensor_i64(const int64_t *values, NSUInteger count,
                                     NSArray<NSNumber *> *shape, NSError **error) {
    NSMutableData *data = [NSMutableData dataWithBytes:values length:count * sizeof(int64_t)];
    return [[ORTValue alloc] initWithTensorData:data
                                    elementType:ORTTensorElementDataTypeInt64
                                          shape:shape
                                          error:error];
}

/// ORT 输出张量的底层内存可能属于 session 的 allocator；释放 session 前必须先拷贝到独立内存。
static ORTValue *ykd_nllb_copy_value(ORTValue *value, NSError **error) {
    if (!value) return nil;
    NSError *localError = nil;
    ORTTensorTypeAndShapeInfo *info = [value tensorTypeAndShapeInfoWithError:&localError];
    if (!info) {
        if (error) *error = localError;
        return nil;
    }
    NSMutableData *src = [value tensorDataWithError:&localError];
    if (!src) {
        if (error) *error = localError;
        return nil;
    }
    NSMutableData *copy = [NSMutableData dataWithData:src];
    return [[ORTValue alloc] initWithTensorData:copy
                                    elementType:info.elementType
                                          shape:info.shape
                                          error:&localError];
}

static int32_t ykd_nllb_argmax(ORTValue *logits, NSUInteger lastIndex, NSString **message) {
    NSError *error = nil;
    ORTTensorTypeAndShapeInfo *info = [logits tensorTypeAndShapeInfoWithError:&error];
    if (!info || info.shape.count < 2) {
        *message = error.localizedDescription ?: @"无法读取 NLLB logits 形状";
        return -1;
    }
    NSArray<NSNumber *> *shape = info.shape;
    NSUInteger vocab = shape.lastObject.unsignedIntegerValue;
    NSUInteger seq = shape[shape.count - 2].unsignedIntegerValue;
    if (seq == 0 || vocab == 0) {
        *message = @"NLLB logits 形状为空";
        return -1;
    }
    if (lastIndex >= seq) lastIndex = seq - 1;
    NSMutableData *data = [logits tensorDataWithError:&error];
    if (!data) {
        *message = error.localizedDescription ?: @"无法读取 NLLB logits";
        return -1;
    }
    NSUInteger offset = lastIndex * vocab;
    if ((offset + vocab) * sizeof(float) > data.length) {
        *message = @"NLLB logits 数据长度不够";
        return -1;
    }
    const float *ptr = (const float *)data.bytes;
    float best = -FLT_MAX;
    int32_t bestId = 0;
    for (NSUInteger i = 0; i < vocab; i++) {
        float v = ptr[offset + i];
        if (v > best) {
            best = v;
            bestId = (int32_t)i;
        }
    }
    return bestId;
}

static ORTSession *ykd_nllb_open_session(YKDNLLBHandle *handle,
                                         NSString *path,
                                         NSError **error) {
    NSError *localError = nil;
    ORTSessionOptions *options = [[ORTSessionOptions alloc] initWithError:&localError];
    if (!options) {
        if (error) *error = localError;
        return nil;
    }
    if (![options setIntraOpNumThreads:2 error:&localError]) {
        if (error) *error = localError;
        return nil;
    }
    if (![options setGraphOptimizationLevel:ORTGraphOptimizationLevelAll error:&localError]) {
        if (error) *error = localError;
        return nil;
    }
    ORTSession *session = [[ORTSession alloc] initWithEnv:handle.env
                                                modelPath:path
                                           sessionOptions:options
                                                    error:&localError];
    if (!session) {
        if (error) *error = localError;
        return nil;
    }
    return session;
}

void *ykd_nllb_create(const char *encoderPath,
                      const char *decoderPath,
                      const char *decoderPastPath,
                      char *errorBuf,
                      int errorBufLen) {
    @autoreleasepool {
        if (!encoderPath || !decoderPath || !decoderPastPath) {
            ykd_nllb_set_error(errorBuf, errorBufLen, @"NLLB 模型路径为空");
            return NULL;
        }
        NSString *encPath = [NSString stringWithUTF8String:encoderPath];
        NSString *decPath = [NSString stringWithUTF8String:decoderPath];
        NSString *pastPath = [NSString stringWithUTF8String:decoderPastPath];
        if (!encPath || !decPath || !pastPath) {
            ykd_nllb_set_error(errorBuf, errorBufLen, @"NLLB 模型路径编码无效");
            return NULL;
        }
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *path in @[encPath, decPath, pastPath]) {
            if (![fm fileExistsAtPath:path]) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   [NSString stringWithFormat:@"NLLB 模型文件不完整：%@", path.lastPathComponent]);
                return NULL;
            }
        }

        YKDNLLBHandle *handle = [YKDNLLBHandle new];
        NSError *error = nil;
        handle.env = [[ORTEnv alloc] initWithLoggingLevel:ORTLoggingLevelWarning error:&error];
        if (!handle.env) {
            ykd_nllb_set_error(errorBuf, errorBufLen,
                               ykd_nllb_error_text(error, @"ORTEnv 创建失败"));
            return NULL;
        }
        handle.encoderPath = encPath;
        handle.decoderPath = decPath;
        handle.decoderPastPath = pastPath;
        return (__bridge_retained void *)handle;
    }
}

void ykd_nllb_destroy(void *handle) {
    if (!handle) return;
    @autoreleasepool {
        YKDNLLBHandle *obj = (__bridge_transfer YKDNLLBHandle *)handle;
        obj = nil;
    }
}

int32_t ykd_nllb_generate(void *handle,
                          const int64_t *inputIds,
                          int32_t inputCount,
                          int64_t targetLangId,
                          int32_t maxNewTokens,
                          int64_t *outIds,
                          int32_t outCapacity,
                          char *errorBuf,
                          int errorBufLen) {
    @autoreleasepool {
        if (!handle || !inputIds || inputCount <= 0 || !outIds || outCapacity <= 0) {
            ykd_nllb_set_error(errorBuf, errorBufLen, @"NLLB 参数无效");
            return -1;
        }
        if (maxNewTokens <= 0) {
            return 0;
        }
        if (maxNewTokens > outCapacity) {
            maxNewTokens = outCapacity;
        }
        YKDNLLBHandle *h = (__bridge YKDNLLBHandle *)handle;
        NSError *error = nil;
        NSArray<NSNumber *> *encoderShape = @[@1, @(inputCount)];
        ORTValue *srcIds = ykd_nllb_tensor_i64(inputIds, (NSUInteger)inputCount, encoderShape, &error);
        if (!srcIds) {
            ykd_nllb_set_error(errorBuf, errorBufLen,
                               ykd_nllb_error_text(error, @"NLLB 输入张量创建失败"));
            return -1;
        }
        NSMutableData *maskData = [NSMutableData dataWithLength:(NSUInteger)inputCount * sizeof(int64_t)];
        int64_t *maskPtr = (int64_t *)maskData.mutableBytes;
        for (int32_t i = 0; i < inputCount; i++) maskPtr[i] = 1;
        error = nil;
        ORTValue *mask = [[ORTValue alloc] initWithTensorData:maskData
                                                  elementType:ORTTensorElementDataTypeInt64
                                                        shape:encoderShape
                                                        error:&error];
        if (!mask) {
            ykd_nllb_set_error(errorBuf, errorBufLen,
                               ykd_nllb_error_text(error, @"NLLB mask 张量创建失败"));
            return -1;
        }

        // 1) encoder 跑完立即释放；只保留很小的 last_hidden_state 拷贝
        ORTValue *hidden = nil;
        @autoreleasepool {
            NSError *localError = nil;
            ORTSession *encoder = ykd_nllb_open_session(h, h.encoderPath, &localError);
            if (!encoder) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"NLLB encoder 加载失败"));
                return -1;
            }
            NSDictionary<NSString *, ORTValue *> *encOut =
                [encoder runWithInputs:@{@"input_ids": srcIds, @"attention_mask": mask}
                           outputNames:[NSSet setWithObject:@"last_hidden_state"]
                            runOptions:nil
                                 error:&localError];
            ORTValue *rawHidden = encOut[@"last_hidden_state"];
            if (!rawHidden) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"NLLB 编码失败"));
                return -1;
            }
            hidden = ykd_nllb_copy_value(rawHidden, &localError);
            if (!hidden) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"NLLB 隐藏状态复制失败"));
                return -1;
            }
        }

        // 2) decoder 首步跑完立即释放；把 present.* 拷成独立张量给 decoder_with_past 用
        int32_t firstToken = -1;
        NSMutableDictionary<NSString *, ORTValue *> *past = nil;
        @autoreleasepool {
            NSError *localError = nil;
            ORTSession *decoder = ykd_nllb_open_session(h, h.decoderPath, &localError);
            if (!decoder) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"NLLB decoder 加载失败"));
                return -1;
            }
            NSArray<NSString *> *decoderOutputNames = [decoder outputNamesWithError:&localError];
            if (!decoderOutputNames.count) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"无法读取 NLLB decoder 输出名"));
                return -1;
            }
            int64_t decoderStart[2] = {2, targetLangId}; // NLLB decoder_start_token_id=2, then target language token
            error = nil;
            ORTValue *decoderIds = ykd_nllb_tensor_i64(decoderStart, 2, @[@1, @2], &localError);
            if (!decoderIds) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"NLLB 解码起始张量创建失败"));
                return -1;
            }
            NSDictionary<NSString *, ORTValue *> *decOut =
                [decoder runWithInputs:@{@"encoder_attention_mask": mask,
                                         @"input_ids": decoderIds,
                                         @"encoder_hidden_states": hidden}
                           outputNames:[NSSet setWithArray:decoderOutputNames]
                            runOptions:nil
                                 error:&localError];
            ORTValue *logits = decOut[@"logits"];
            if (!logits) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"NLLB 首步解码失败"));
                return -1;
            }
            NSString *argmaxError = nil;
            firstToken = ykd_nllb_argmax(logits, 1, &argmaxError);
            if (firstToken < 0) {
                ykd_nllb_set_error(errorBuf, errorBufLen, argmaxError ?: @"NLLB logits 解析失败");
                return -1;
            }
            if (firstToken != 2) {
                NSMutableDictionary<NSString *, ORTValue *> *copiedPast = [NSMutableDictionary dictionary];
                for (NSString *name in decoderOutputNames) {
                    if (![name hasPrefix:@"present."]) continue;
                    ORTValue *value = decOut[name];
                    if (!value) continue;
                    ORTValue *copy = ykd_nllb_copy_value(value, &localError);
                    if (!copy) {
                        ykd_nllb_set_error(errorBuf, errorBufLen,
                                           ykd_nllb_error_text(localError, @"NLLB 缓存张量复制失败"));
                        return -1;
                    }
                    copiedPast[[@"past_key_values." stringByAppendingString:[name substringFromIndex:8]]] = copy;
                }
                if (copiedPast.count == 0) {
                    ykd_nllb_set_error(errorBuf, errorBufLen, @"NLLB decoder 没有返回缓存");
                    return -1;
                }
                past = copiedPast;
            }
        }
        if (firstToken == 2) {
            return 0;
        }
        outIds[0] = (int64_t)firstToken;
        int32_t count = 1;
        if (count >= maxNewTokens) {
            return count;
        }
        if (!past) {
            ykd_nllb_set_error(errorBuf, errorBufLen, @"NLLB 缺少 decoder 缓存");
            return -1;
        }

        // 3) decoder_with_past 跑完释放；每个翻译任务三个阶段串行，任何时刻只驻留一个 ONNX 会话
        @autoreleasepool {
            NSError *localError = nil;
            ORTSession *pastSession = ykd_nllb_open_session(h, h.decoderPastPath, &localError);
            if (!pastSession) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"NLLB decoder_with_past 加载失败"));
                return -1;
            }
            NSArray<NSString *> *pastOutputNames = [pastSession outputNamesWithError:&localError];
            if (!pastOutputNames.count) {
                ykd_nllb_set_error(errorBuf, errorBufLen,
                                   ykd_nllb_error_text(localError, @"无法读取 NLLB decoder_with_past 输出名"));
                return -1;
            }
            NSSet<NSString *> *pastOutputs = [NSSet setWithArray:pastOutputNames];
            while (count < maxNewTokens) {
                @autoreleasepool {
                    NSError *stepError = nil;
                    int64_t one[1] = {outIds[count - 1]};
                    ORTValue *oneValue = ykd_nllb_tensor_i64(one, 1, @[@1, @1], &stepError);
                    if (!oneValue) {
                        ykd_nllb_set_error(errorBuf, errorBufLen,
                                           ykd_nllb_error_text(stepError, @"NLLB next 张量创建失败"));
                        return -1;
                    }
                    NSMutableDictionary<NSString *, ORTValue *> *inputs = [NSMutableDictionary dictionaryWithDictionary:past];
                    inputs[@"encoder_attention_mask"] = mask;
                    inputs[@"input_ids"] = oneValue;
                    NSDictionary<NSString *, ORTValue *> *stepOut =
                        [pastSession runWithInputs:inputs outputNames:pastOutputs runOptions:nil error:&stepError];
                    ORTValue *logits = stepOut[@"logits"];
                    if (!logits) {
                        ykd_nllb_set_error(errorBuf, errorBufLen,
                                           ykd_nllb_error_text(stepError, @"NLLB 解码失败"));
                        return -1;
                    }
                    for (NSString *name in pastOutputNames) {
                        if (![name hasPrefix:@"present."]) continue;
                        ORTValue *value = stepOut[name];
                        if (value) {
                            past[[@"past_key_values." stringByAppendingString:[name substringFromIndex:8]]] = value;
                        }
                    }
                    NSString *argmaxError = nil;
                    int32_t next = ykd_nllb_argmax(logits, 0, &argmaxError);
                    if (next < 0) {
                        ykd_nllb_set_error(errorBuf, errorBufLen, argmaxError ?: @"NLLB logits 解析失败");
                        return -1;
                    }
                    if (next == 2) break; // EOS
                    outIds[count++] = (int64_t)next;
                }
            }
            // 这些缓存张量属于 pastSession 的 allocator，先释放再结束 autoreleasepool 卸载 session
            past = nil;
        }
        return count;
    }
}
