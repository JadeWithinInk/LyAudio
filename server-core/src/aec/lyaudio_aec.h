#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef LYAEC_BUILD
#define LYAEC_API __declspec(dllexport)
#else
#define LYAEC_API __declspec(dllimport)
#endif

#ifdef __cplusplus
extern "C" {
#endif

LYAEC_API void* __cdecl lyaec_open(const char* endpoint_utf8, char* error, size_t capacity);
LYAEC_API int __cdecl lyaec_process(void* context, int16_t* inout480);
LYAEC_API void __cdecl lyaec_reset(void* context);
LYAEC_API void __cdecl lyaec_close(void* context);

#ifdef __cplusplus
}
#endif
