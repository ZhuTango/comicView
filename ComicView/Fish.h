#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
void *fish_open(const char *path);
void fish_close(void *context);
void fish_resample(const float *pcm,int32_t length,float *output);
int fish_load_prefix(void *context,const char *path);
void fish_reset(void *context,uint32_t seed,int continuation,int prompt_length);
int fish_input(void *context,int token,const int32_t *codes);
int fish_next(void *context,int32_t *codes);
#ifdef __cplusplus
}
#endif
