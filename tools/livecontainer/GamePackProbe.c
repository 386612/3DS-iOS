/*
 * GamePackProbe.c
 *
 * A minimal LiveContainer-injected Tweak used to verify that the host app
 * exports the GamePack registration entry point. It deliberately does not
 * load or execute a GamePack; it only checks symbol visibility.
 *
 * Build on macOS:
 *   xcrun --sdk iphoneos clang -arch arm64 -dynamiclib \
 *     -isysroot "$(xcrun --sdk iphoneos --show-sdk-path)" \
 *     -miphoneos-version-min=16.0 \
 *     -o GamePackProbe.dylib tools/livecontainer/GamePackProbe.c
 *
 * Put GamePackProbe.dylib in the app-specific Tweak folder in LiveContainer,
 * enable it for 3ds2apple, then launch the app and inspect the device log.
 */
#include <dlfcn.h>
#include <os/log.h>

__attribute__((constructor))
static void gamepack_probe_init(void) {
    _ = dlerror();
    void *symbol = dlsym(RTLD_DEFAULT, "zk_register_gamepack");
    if (symbol != NULL) {
        os_log_with_type(OS_LOG_DEFAULT, OS_LOG_TYPE_DEFAULT,
                         "[3ds2apple-LC-Probe] zk_register_gamepack FOUND: %{public}p",
                         symbol);
        return;
    }

    const char *error = dlerror();
    os_log_with_type(OS_LOG_DEFAULT, OS_LOG_TYPE_ERROR,
                     "[3ds2apple-LC-Probe] zk_register_gamepack NOT FOUND: %{public}s",
                     error ? error : "unknown");
}
