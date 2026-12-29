#include "ArchiveBridge.h"
#include <archive.h>
#include <archive_entry.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static struct archive *open_reader(const char *path) {
    struct archive *a = archive_read_new();
    if (!a) return NULL;
    archive_read_support_filter_all(a);
    archive_read_support_format_all(a);
    if (archive_read_open_filename(a, path, 65536) == ARCHIVE_OK) return a;
    archive_read_free(a);
    return NULL;
}

static const char *normalized(struct archive_entry *entry) {
    const char *name = archive_entry_pathname(entry);
    if (!name) return NULL;
    while (name[0] == '.' && name[1] == '/') name += 2;
    return name;
}

static int regular(struct archive_entry *e) {
    return archive_entry_filetype(e) == AE_IFREG && !archive_entry_hardlink(e)
        && !archive_entry_symlink(e) && !archive_entry_is_encrypted(e);
}

int64_t MCReadMember(const char *path, const char *member, void *data, size_t capacity) {
    struct archive *a = open_reader(path);
    if (!a) return -1;
    struct archive_entry *entry;
    int rc;
    int64_t result = -1;
    while ((rc = archive_read_next_header(a, &entry)) == ARCHIVE_OK) {
        const char *name = normalized(entry);
        if (!name || strcmp(name, member)) continue;
        if (result >= 0 || !regular(entry)) { result = -1; break; }
        if (archive_entry_size(entry) >= (int64_t)capacity) { result = -2; break; }
        size_t used = 0;
        ssize_t n = 0;
        while (used < capacity && (n = archive_read_data(a, (char *)data + used, capacity - used)) > 0)
            used += (size_t)n;
        if (used >= capacity) { result = -2; break; }
        if (n < 0) { result = -1; break; }
        result = (int64_t)used;
    }
    archive_read_free(a);
    return rc == ARCHIVE_EOF || result < 0 ? result : -1;
}

static int set_format(struct archive *out, const char *format) {
    if (!strcmp(format, "zip")) return archive_write_set_format_zip(out);
    if (!strcmp(format, "7z")) return archive_write_set_format_7zip(out);
    if (archive_write_set_format_pax_restricted(out) != ARCHIVE_OK) return -1;
    if (!strcmp(format, "gz")) return archive_write_add_filter_gzip(out);
    if (!strcmp(format, "bz2")) return archive_write_add_filter_bzip2(out);
    if (!strcmp(format, "xz")) return archive_write_add_filter_xz(out);
    return !strcmp(format, "tar") ? ARCHIVE_OK : -1;
}

static int write_entry(struct archive *src, struct archive *out, struct archive_entry *entry,
                       int fd, int64_t size) {
    if (fd >= 0) {
        archive_entry_set_size(entry, size);
        archive_entry_set_mtime(entry, time(NULL), 0);
    }
    if (archive_write_header(out, entry) != ARCHIVE_OK) return -1;
    char buf[65536];
    int64_t total = 0;
    for (;;) {
        ssize_t n = fd < 0 ? archive_read_data(src, buf, sizeof(buf)) : read(fd, buf, sizeof(buf));
        if (n < 0) return -1;
        if (!n) break;
        if (archive_write_data(out, buf, (size_t)n) != n) return -1;
        total += n;
    }
    if (fd >= 0 && total != size) return -1;
    return archive_write_finish_entry(out);
}

int MCRewriteArchive(const char *path, const char *member, int op, int fd,
                     int64_t size, int output_fd, const char *format) {
    struct archive *src = open_reader(path);
    if (!src) return -1;
    struct archive *out = archive_write_new();
    struct archive_entry *entry;
    int found = 0, status = -1, rc;
    if (!out || set_format(out, format) != ARCHIVE_OK ||
        archive_write_open_fd(out, output_fd) != ARCHIVE_OK) goto done;
    while ((rc = archive_read_next_header(src, &entry)) == ARCHIVE_OK) {
        const char *name = normalized(entry);
        if (!name || archive_entry_is_encrypted(entry) || archive_entry_sparse_count(entry) > 0) goto done;
        int matches = !strcmp(name, member);
        if (matches) {
            if (op == 2 || found || !regular(entry)) goto done;
            found = 1;
            if (op == 3) continue;
        }
        if (write_entry(src, out, entry, matches ? fd : -1, size) != ARCHIVE_OK) goto done;
    }
    if (rc != ARCHIVE_EOF) goto done;
    if (op == 2) {
        entry = archive_entry_new();
        if (!entry) goto done;
        archive_entry_set_pathname(entry, member);
        archive_entry_set_filetype(entry, AE_IFREG);
        archive_entry_set_perm(entry, 0644);
        rc = write_entry(src, out, entry, fd, size);
        archive_entry_free(entry);
        if (rc != ARCHIVE_OK) goto done;
    } else if (!found) goto done;
    if (archive_write_close(out) == ARCHIVE_OK) status = 0;
done:
    if (out) archive_write_free(out);
    archive_read_free(src);
    return status;
}
