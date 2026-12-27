#include "PlanetRaster.h"
#include <math.h>
#include <stdlib.h>

typedef struct {
    uint32_t u256, row;
    uint16_t vFraction, gain;
    uint8_t alpha;
} Sample;

struct RMPlanetMap {
    int side, width;
    Sample samples[];
};

RMPlanetMap *RMPlanetMapCreate(int side, int width, int height) {
    if (side < 1 || side > 1024 || width < 1 || width > 8192 || height < 2 || height > 8192)
        return NULL;
    RMPlanetMap *m = calloc(1, sizeof(*m) + (size_t)side * side * sizeof(Sample));
    if (!m) return NULL;
    m->side = side;
    m->width = width;
    const double c = cos(0.14), s = sin(0.14);
    const unsigned wrap = width * 256;
    for (int j = 0; j < side; ++j) {
        const double y = 1.0 - 2.0 * (j + 0.5) / side;
        for (int i = 0; i < side; ++i) {
            const double x = 2.0 * (i + 0.5) / side - 1.0;
            const double r = sqrt(x*x + y*y);
            const double coverage = fmin(1.0, (1.0-r)*side*0.5 + 0.5);
            if (coverage <= 0) continue;
            const double z = sqrt(fmax(0.0, 1.0-r*r));
            const double u = 0.5 + atan2(x, z*c-y*s) / (2.0*M_PI);
            const double v = 0.5 - asin(fmax(-1.0, fmin(1.0, y*c+z*s))) / M_PI;
            const double row = fmin(height-1, fmax(0, v*height-0.5));
            const unsigned y0 = (unsigned)fmin(height-2, floor(row));
            Sample *p = &m->samples[j*side+i];
            p->u256 = (unsigned)lround(u*wrap) % wrap;
            p->row = y0 * width;
            p->vFraction = (uint16_t)lround((row-y0)*256);
            p->alpha = (uint8_t)lround(255*coverage);
            p->gain = (uint16_t)lround(256*coverage*(0.64+0.36*fmax(0,-0.38*x+0.36*y+0.85*z)));
        }
    }
    return m;
}

void RMPlanetMapDestroy(RMPlanetMap *m) { free(m); }

void RMPlanetMapDraw(const RMPlanetMap *m, const uint8_t *rgba, double turn, uint8_t *out) {
    const unsigned w = m->width, wrap = w*256;
    const unsigned shift = (unsigned)lround((turn-floor(turn))*wrap) % wrap;
    for (int i=0, count=m->side*m->side; i<count; ++i, out+=4) {
        const Sample p = m->samples[i];
        if (!p.alpha) { out[0]=out[1]=out[2]=out[3]=0; continue; }
        unsigned u = p.u256+shift;
        if (u >= wrap) u -= wrap;
        const unsigned x0 = u >> 8, x1 = x0+1 == w ? 0 : x0+1;
        const unsigned fx=u&255, fy=p.vFraction;
        const unsigned wa=(256-fx)*(256-fy), wb=fx*(256-fy), wc=(256-fx)*fy, wd=fx*fy;
        const uint8_t *a=rgba+4*(p.row+x0), *b=rgba+4*(p.row+x1);
        const uint8_t *c=a+4*w, *d=b+4*w;
        for (int k=0; k<3; ++k) {
            unsigned value=(a[k]*wa + b[k]*wb + c[k]*wc + d[k]*wd) >> 16;
            out[k]=(uint8_t)((value*p.gain) >> 8);
        }
        out[3]=p.alpha;
    }
}
