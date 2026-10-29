// Builds against only the headers Kumo's cache publishes, with the defines its xcconfig names,
// and links both xcframeworks. scripts/build-mega-sdk.sh runs it before publishing a key.
#include <megaapi.h>

int main()
{
    auto* provider = mega::MegaGfxProvider::createExternalInstance(new mega::MegaGfxProcessor());
    mega::MegaApi api(nullptr, provider, nullptr, "kumo-mega-sdk-smoke", 1);
    delete provider;
    return 0;
}
