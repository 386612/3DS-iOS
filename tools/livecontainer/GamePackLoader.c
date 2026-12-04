/*
 * GamePackLoader.c
 *
 * LiveContainer app-specific Tweak that loads per-title AOT GamePacks on
 * demand. Install this file as GamePackLoader.dylib in the app's Tweak folder.
 *
 * Put each game pack in the same app-specific Tweak folder and append
 * ".disabled" to its filename, for example:
 *   GamePack-0004000000055E00.dylib.disabled
 *
 * LiveContainer's TweakLoader skips *.disabled entries. This loader can still
 * dlopen those Mach-O files by their full path when the Swift shell requests a
 * title. Successful handles are retained for the process lifetime because the
 * Zakuro runtime stores pointers into each GamePack's static tables.
 */

#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define ZK_GAMEPACK_ABI_VERSION 1u
#define MAX_GAMEPACKS 64

typedef uint64_t (*TitleIDFunction)(void);
typedef uint32_t (*ABIVersionFunction)(void);
typedef int32_t (*RegisterFunction)(uint32_t);

typedef struct {
    char title_id[17];
    char path[PATH_MAX];
    void *handle;
} LoadedPack;

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static LoadedPack g_loaded[MAX_GAMEPACKS];
static size_t g_loaded_count = 0;
static char g_last_error[1024];
static char g_pack_directory[PATH_MAX];
static int g_directory_resolved = 0;

static void set_error(const char *message) {
    snprintf(g_last_error, sizeof(g_last_error), "%s",
             message ? message : "unknown GamePack loader error");
}

typedef uint64_t (*CurrentTitleFunction)(void);
typedef int32_t (*UnregisterFunction)(void);

static void unregister_runtime_pack(void) {
    UnregisterFunction unregister_pack =
        (UnregisterFunction)dlsym(RTLD_DEFAULT, "zk_unregister_gamepack");
    if (unregister_pack) unregister_pack();
}

static int verify_registered_title(uint64_t expected_title) {
    CurrentTitleFunction current_title =
        (CurrentTitleFunction)dlsym(RTLD_DEFAULT, "zk_registered_gamepack_title_id");
    if (!current_title) {
        set_error("host does not export zk_registered_gamepack_title_id");
        return 0;
    }
    uint64_t actual_title = current_title();
    if (actual_title != expected_title) {
        snprintf(g_last_error, sizeof(g_last_error),
                 "runtime registered title %016llX, expected %016llX",
                 (unsigned long long)actual_title,
                 (unsigned long long)expected_title);
        return 0;
    }
    return 1;
}

static int valid_title_id(const char *title_id) {
    if (!title_id || strlen(title_id) != 16) return 0;
    for (size_t i = 0; i < 16; ++i) {
        char c = title_id[i];
        if (!((c >= '0' && c <= '9') ||
              (c >= 'A' && c <= 'F') ||
              (c >= 'a' && c <= 'f'))) return 0;
    }
    return 1;
}

static int resolve_pack_directory(void) {
    if (g_directory_resolved) return g_pack_directory[0] != '\0';

    Dl_info info;
    memset(&info, 0, sizeof(info));
    if (dladdr((void *)&resolve_pack_directory, &info) == 0 ||
        !info.dli_fname || !info.dli_fname[0]) {
        set_error("could not resolve GamePackLoader.dylib location with dladdr");
        g_directory_resolved = 1;
        return 0;
    }

    char tweak_directory[PATH_MAX];
    snprintf(tweak_directory, sizeof(tweak_directory), "%s", info.dli_fname);
    char *slash = strrchr(tweak_directory, '/');
    if (!slash) {
        set_error("GamePackLoader.dylib path has no parent directory");
        g_directory_resolved = 1;
        return 0;
    }
    *slash = '\0';

    int written = snprintf(g_pack_directory, sizeof(g_pack_directory),
                           "%s", tweak_directory);
    g_directory_resolved = 1;
    if (written < 0 || (size_t)written >= sizeof(g_pack_directory)) {
        set_error("app-specific Tweak folder path is too long");
        g_pack_directory[0] = '\0';
        return 0;
    }
    return 1;
}

static int pack_path_for_title(const char *title_id, char *out, size_t out_size) {
    if (!valid_title_id(title_id)) {
        set_error("title ID must contain exactly 16 hexadecimal characters");
        return 0;
    }
    if (!resolve_pack_directory()) return 0;

    int written = snprintf(out, out_size,
                           "%s/GamePack-%s.dylib.disabled",
                           g_pack_directory, title_id);
    if (written < 0 || (size_t)written >= out_size) {
        set_error("GamePack path is too long");
        return 0;
    }
    if (access(out, R_OK) != 0) {
        set_error("GamePack file is missing; expected GamePack-<TITLEID>.dylib.disabled");
        return 0;
    }
    return 1;
}

/* Public API called by AOTPackageLoader.swift through dlsym(RTLD_DEFAULT). */
int32_t lc_gamepack_is_available(const char *title_id) {
    char path[PATH_MAX];
    return pack_path_for_title(title_id, path, sizeof(path)) ? 1 : 0;
}

const char *lc_gamepack_path_for_title(const char *title_id) {
    static __thread char path[PATH_MAX];
    if (!pack_path_for_title(title_id, path, sizeof(path))) return NULL;
    return path;
}

const char *lc_gamepack_last_error(void) {
    return g_last_error;
}

void *lc_gamepack_activate_title(const char *title_id) {
    char path[PATH_MAX];
    if (!pack_path_for_title(title_id, path, sizeof(path))) return NULL;

    pthread_mutex_lock(&g_lock);

    for (size_t i = 0; i < g_loaded_count; ++i) {
        if (strcmp(g_loaded[i].title_id, title_id) == 0) {
            void *handle = g_loaded[i].handle;
            RegisterFunction register_pack =
                (RegisterFunction)dlsym(handle, "zk_gamepack_register");
            if (!register_pack) {
                set_error("cached GamePack no longer exports zk_gamepack_register");
                pthread_mutex_unlock(&g_lock);
                return NULL;
            }
            int32_t result = register_pack(ZK_GAMEPACK_ABI_VERSION);
            if (result != 0) {
                snprintf(g_last_error, sizeof(g_last_error),
                         "GamePack registration failed with code %d", result);
                unregister_runtime_pack();
                pthread_mutex_unlock(&g_lock);
                return NULL;
            }
            if (!verify_registered_title(strtoull(title_id, NULL, 16))) {
                unregister_runtime_pack();
                pthread_mutex_unlock(&g_lock);
                return NULL;
            }
            pthread_mutex_unlock(&g_lock);
            return handle;
        }
    }

    dlerror();
    void *handle = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
    const char *load_error = dlerror();
    if (!handle) {
        snprintf(g_last_error, sizeof(g_last_error), "dlopen failed: %s",
                 load_error ? load_error : "unknown error");
        pthread_mutex_unlock(&g_lock);
        return NULL;
    }

    TitleIDFunction title_function =
        (TitleIDFunction)dlsym(handle, "zk_gamepack_title_id");
    ABIVersionFunction abi_function =
        (ABIVersionFunction)dlsym(handle, "zk_gamepack_abi_version");
    RegisterFunction register_function =
        (RegisterFunction)dlsym(handle, "zk_gamepack_register");

    if (!title_function || !abi_function || !register_function) {
        set_error("GamePack must export title ID, ABI version, and registration symbols");
        dlclose(handle);
        pthread_mutex_unlock(&g_lock);
        return NULL;
    }

    uint64_t expected_title = strtoull(title_id, NULL, 16);
    uint64_t actual_title = title_function();
    if (actual_title != expected_title) {
        snprintf(g_last_error, sizeof(g_last_error),
                 "GamePack title mismatch: file is for %016llX, requested %s",
                 (unsigned long long)actual_title, title_id);
        dlclose(handle);
        pthread_mutex_unlock(&g_lock);
        return NULL;
    }

    uint32_t abi = abi_function();
    if (abi != ZK_GAMEPACK_ABI_VERSION) {
        snprintf(g_last_error, sizeof(g_last_error),
                 "GamePack ABI %u is incompatible with host ABI %u",
                 abi, ZK_GAMEPACK_ABI_VERSION);
        dlclose(handle);
        pthread_mutex_unlock(&g_lock);
        return NULL;
    }

    int32_t result = register_function(ZK_GAMEPACK_ABI_VERSION);
    if (result != 0) {
        snprintf(g_last_error, sizeof(g_last_error),
                 "GamePack registration failed with code %d", result);
        unregister_runtime_pack();
        dlclose(handle);
        pthread_mutex_unlock(&g_lock);
        return NULL;
    }
    if (!verify_registered_title(expected_title)) {
        unregister_runtime_pack();
        dlclose(handle);
        pthread_mutex_unlock(&g_lock);
        return NULL;
    }

    if (g_loaded_count >= MAX_GAMEPACKS) {
        set_error("too many GamePacks are loaded in this process");
        unregister_runtime_pack();
        dlclose(handle);
        pthread_mutex_unlock(&g_lock);
        return NULL;
    }

    LoadedPack *loaded = &g_loaded[g_loaded_count++];
    snprintf(loaded->title_id, sizeof(loaded->title_id), "%s", title_id);
    snprintf(loaded->path, sizeof(loaded->path), "%s", path);
    loaded->handle = handle;

    /* Do not dlclose a successful pack: Zakuro retains pointers into its tables. */
    pthread_mutex_unlock(&g_lock);
    return handle;
}
