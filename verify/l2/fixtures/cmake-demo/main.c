#include <stdio.h>
#include <stdlib.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif

int main(void) {
    const char *tag = getenv("DEMO_TAG");
    printf("CMAKE_BAR_DEMO_START tag=%s\n", tag ? tag : "default");
    fflush(stdout);
#ifdef _WIN32
    Sleep(60000);
#else
    sleep(60);
#endif
    printf("CMAKE_BAR_DEMO_END tag=%s\n", tag ? tag : "default");
    fflush(stdout);
    return 0;
}
