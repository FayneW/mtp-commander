#include <stddef.h>
#include "Phone.h"
#include <dlfcn.h>

// Open the bundled transport only on explicit use of iOS file sharing.
const MCPhoneAPI *MCLoadPhone(const char *path) {
    void *handle = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!handle) return NULL;
    const MCPhoneAPI *api = dlsym(handle, "MCPhoneFunctions");
    if (!api) dlclose(handle);
    return api;
}
