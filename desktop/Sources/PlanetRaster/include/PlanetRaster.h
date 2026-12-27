#pragma once
#include <stdint.h>

// Fixed projection for one output size and native equirectangular texture.
// The caller owns the map; drawing does no allocation or trigonometry.
typedef struct RMPlanetMap RMPlanetMap;
RMPlanetMap *RMPlanetMapCreate(int side, int width, int height);
void RMPlanetMapDestroy(RMPlanetMap *map);
void RMPlanetMapDraw(const RMPlanetMap *map, const uint8_t *rgba, double turn, uint8_t *premultipliedRGBA);
