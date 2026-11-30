#ifndef LOUPE_VIRTUAL_DISPLAY_H
#define LOUPE_VIRTUAL_DISPLAY_H

#include <CoreGraphics/CoreGraphics.h>

/// Creates a virtual display. Inspect CGDisplayBounds for the system-selected size.
CGDirectDisplayID LoupeCreateVirtualDisplay(unsigned int width, unsigned int height);

/// Releases the virtual display created above.
void LoupeDestroyVirtualDisplay(void);

#endif
