#ifndef AVENUE_TERRAIN_H
#define AVENUE_TERRAIN_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct ATGround ATGround;
typedef struct { float x, y, z; } ATPoint;
typedef struct { float x, y, z, rightX, rightY, distance, altitude; } ATCamera;
#define AT_GRID_SIDE 1025
#define AT_GROUND_RADIUS 1.65
typedef struct { float sum, weight; } ATHeightSample;
// Lower left of the scene relative to a tile's southwest corner, in degrees.
typedef struct { double x, y, width, height; } ATWindow;

// Buffers are borrowed for a single call. No pointers to file data escape.
int ATAddTile(ATHeightSample *grid, int gridCount, ATWindow window,
              const uint8_t *bytes, int byteCount, int side);
ATGround *ATCreateGround(const ATPoint *samples, int count, const ATHeightSample *grid,
                         int gridCount, float metersPerUnit);
void ATCopyHeights(const ATGround *ground, float *heights);
void ATBakeStaticLight(ATGround *ground);
void ATFreeGround(ATGround *ground);
float ATHeight(const ATGround *ground, float x, float y);
ATPoint ATProject(ATCamera camera, ATPoint point);
void ATDrawGround(const ATGround *ground, ATCamera camera, uint32_t *bgra, int width, int height, int stride);

#ifdef __cplusplus
}
#endif
#endif
