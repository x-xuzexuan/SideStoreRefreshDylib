#include "SideStoreRefreshLoader.h"

extern void sidestore_refresh_auto_init(void);

void sidestore_refresh_loader_anchor(void) {
    // Referenced by CAPI so the linker keeps this object file and its constructor.
}

__attribute__((constructor))
static void sidestore_refresh_ctor(void) {
    sidestore_refresh_auto_init();
}
