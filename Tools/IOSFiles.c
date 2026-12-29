#include "Phone.h"
#include <libimobiledevice/house_arrest.h>
#include <libimobiledevice/installation_proxy.h>
#include <libimobiledevice/lockdown.h>
#include <plist/plist.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    idevice_t device;
    house_arrest_client_t service;
    afc_client_t afc;
} Documents;

static char *xml(plist_t value) {
    if (!value) return NULL;
    uint32_t len = 0;
    char *raw = NULL;
    plist_to_xml(value, &raw, &len);
    plist_free(value);
    if (!raw) return NULL;
    char *result = strndup(raw, len);
    plist_mem_free(raw);
    return result;
}

static char *devices(void) {
    char **ids = NULL;
    int count = 0;
    if (idevice_get_device_list(&ids, &count)) return NULL;
    plist_t out = plist_new_array();
    for (int i = 0; i < count; ++i) {
        idevice_t device = NULL;
        lockdownd_client_t lockdown = NULL;
        char *name = NULL;
        if (!idevice_new(&device, ids[i]) && !lockdownd_client_new(device, &lockdown, "MTPCommander"))
            lockdownd_get_device_name(lockdown, &name);
        plist_t item = plist_new_dict();
        plist_dict_set_item(item, "id", plist_new_string(ids[i]));
        plist_dict_set_item(item, "name", plist_new_string(name ? name : "iOS"));
        plist_array_append_item(out, item);
        free(name);
        if (lockdown) lockdownd_client_free(lockdown);
        if (device) idevice_free(device);
    }
    idevice_device_list_free(ids);
    return xml(out);
}

static char *applications(const char *udid) {
    idevice_t device = NULL;
    instproxy_client_t proxy = NULL;
    plist_t result = NULL;
    if (!idevice_new(&device, udid) && !instproxy_client_start_service(device, &proxy, "MTPCommander")) {
        plist_t options = instproxy_client_options_new();
        instproxy_client_options_add(options, "ApplicationType", "User", NULL);
        instproxy_client_options_set_return_attributes(options, "CFBundleIdentifier", "CFBundleDisplayName",
                                                     "CFBundleName", "UIFileSharingEnabled", NULL);
        if (instproxy_browse(proxy, options, &result) != INSTPROXY_E_SUCCESS) {
            plist_free(result);
            result = NULL;
        }
        instproxy_client_options_free(options);
    }
    if (proxy) instproxy_client_free(proxy);
    if (device) idevice_free(device);
    return xml(result);
}

static void finish(void *ctx) {
    Documents *d = ctx;
    if (d->afc) afc_client_free(d->afc);
    if (d->service) house_arrest_client_free(d->service);
    if (d->device) idevice_free(d->device);
    free(d);
}

static void *session(const char *udid, const char *app) {
    Documents *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    plist_t reply = NULL;
    if (!idevice_new(&d->device, udid) &&
        !house_arrest_client_start_service(d->device, &d->service, "MTPCommander") &&
        !house_arrest_send_command(d->service, "VendDocuments", app) &&
        !house_arrest_get_result(d->service, &reply) && reply) {
        const char *status = plist_get_string_ptr(plist_dict_get_item(reply, "Status"), NULL);
        if (status && !strcmp(status, "Complete") && !afc_client_new_from_house_arrest_client(d->service, &d->afc)) {
            plist_free(reply);
            return d;
        }
    }
    if (reply) plist_free(reply);
    finish(d);
    return NULL;
}

static int info(void *ctx, const char *path, int64_t *size, int64_t *modified) {
    char **data = NULL;
    afc_error_t status = afc_get_file_info(((Documents *)ctx)->afc, path, &data);
    if (status == AFC_E_OBJECT_NOT_FOUND) return 0;
    if (status != AFC_E_SUCCESS || !data) return -1;
    int type = -2;
    *size = -1;
    *modified = 0;
    for (size_t i = 0; data[i] && data[i+1]; i += 2) {
        if (!strcmp(data[i], "st_size")) *size = strtoll(data[i+1], NULL, 10);
        if (!strcmp(data[i], "st_mtime")) *modified = strtoll(data[i+1], NULL, 10);
        if (!strcmp(data[i], "st_ifmt")) {
            if (!strcmp(data[i+1], "S_IFDIR")) type = 2;
            if (!strcmp(data[i+1], "S_IFREG")) type = 1;
        }
    }
    afc_dictionary_free(data);
    return type == 1 && *size < 0 ? -1 : type;
}

static char *listing(void *ctx, const char *path) {
    char **names = NULL;
    if (afc_read_directory(((Documents *)ctx)->afc, path, &names) || !names) return NULL;
    plist_t list = plist_new_array();
    for (size_t i = 0; names[i]; ++i) {
        if (!strcmp(names[i], ".") || !strcmp(names[i], "..") || strchr(names[i], '/')) continue;
        plist_array_append_item(list, plist_new_string(names[i]));
    }
    afc_dictionary_free(names);
    return xml(list);
}

static int read_part(void *ctx, const char *path, int64_t at, void *data, uint32_t count) {
    afc_client_t afc = ((Documents *)ctx)->afc;
    uint64_t file = 0;
    uint32_t done = 0;
    if (afc_file_open(afc, path, AFC_FOPEN_RDONLY, &file)) return -1;
    int failed = afc_file_seek(afc, file, at, SEEK_SET) || afc_file_read(afc, file, data, count, &done);
    afc_file_close(afc, file);
    return failed ? -1 : (int)done;
}
static int append_part(void *ctx, const char *path, int64_t at, const void *data, uint32_t count) {
    afc_client_t afc = ((Documents *)ctx)->afc;
    uint64_t file = 0;
    uint32_t done = 0;
    int64_t size, modified;
    int kind = info(ctx, path, &size, &modified);
    if (!(kind == 0 && at == 0) && !(kind == 1 && size == at)) return -1;
    if (afc_file_open(afc, path, AFC_FOPEN_APPEND, &file)) return -1;
    int failed = afc_file_write(afc, file, data, count, &done);
    return afc_file_close(afc, file) || failed || done != count ? -1 : 0;
}

static int publish(void *ctx, const char *src, const char *dst) {
    int64_t size, modified;
    if (info(ctx, dst, &size, &modified) != 0) return -1;
    return afc_rename_path(((Documents *)ctx)->afc, src, dst);
}
static int remove_stage(void *ctx, const char *path) {
    return afc_remove_path(((Documents *)ctx)->afc, path);
}

const MCPhoneAPI MCPhoneFunctions = {
    devices, applications, session, finish, listing, info, read_part, append_part, publish, remove_stage
};
