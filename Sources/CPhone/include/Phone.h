#pragma once
#include <stdint.h>
typedef struct MCPhoneAPI {
    char *(*devices)(void);
    char *(*applications)(const char *);
    void *(*connect)(const char *, const char *);
    void (*close)(void *);
    char *(*list)(void *, const char *);
    int (*info)(void *, const char *, int64_t *, int64_t *);
    int (*read)(void *, const char *, int64_t, void *, uint32_t);
    int (*append)(void *, const char *, int64_t, const void *, uint32_t);
    int (*rename)(void *, const char *, const char *);
    int (*remove)(void *, const char *);
} MCPhoneAPI;

const MCPhoneAPI *MCLoadPhone(const char *path);
