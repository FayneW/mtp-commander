#pragma once
#include <stdint.h>
#include <stddef.h>

int64_t MCReadMember(const char *archive, const char *member, void *data, size_t capacity);
// operation: 1 replace, 2 add, 3 remove. Output must be an exclusive, empty file.
int MCRewriteArchive(const char *archive, const char *member, int operation, int input_fd,
                     int64_t size, int output_fd, const char *format);
