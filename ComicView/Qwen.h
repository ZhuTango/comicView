#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
void *qwen_open(const char *path, int bits);
void qwen_close(void *handle);
int qwen_reset(void *handle, int prefix);
int qwen_feed(void *handle, int text, int codec);
int qwen_next(void *handle, int32_t *frame);
#ifdef __cplusplus
}
#endif
