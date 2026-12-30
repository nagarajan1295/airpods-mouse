// Apple's parametric pointer acceleration, as published in Apple's open-source
// IOHIDFamily ((c) Apple, Apple Public Source License 2.0; IOHIDAccelerationAlgorithm.cpp, IOHIDAcceleration.cpp) with the
// curve table from its Info-IOHIDEventDriver.plist. This is the published default
// pointer curve; the MacBook trackpad's own tables are not open source.
#import <math.h>

typedef struct { double index, linear, parabolic, cubic, tangentLinear, tangentRoot; } AccelCurve;

#define F(x) ((x) / 65536.0)
static const AccelCurve kAppleCurves[] = {
    {F(0), F(65536), 0, 0, F(524288), 0},
    {F(8192), F(60293), F(26214), F(5243), F(537395), F(1245184)},
    {F(32768), F(60948), F(36045), F(6554), F(543949), F(1179648)},
    {F(45056), F(61604), F(46531), F(7864), F(550502), F(1114112)},
    {F(57344), F(62259), F(57672), F(9830), F(557056), F(1048576)},
    {F(65536), F(62915), F(69468), F(11796), F(563610), F(983040)},
    {F(98304), F(63570), F(81920), F(14418), F(570163), F(917504)},
    {F(131072), F(64225), F(95027), F(17695), F(576717), F(851968)},
    {F(163840), F(64881), F(108790), F(21627), F(583270), F(786432)},
    {F(196608), F(65536), F(123208), F(26214), F(589824), F(786432)},
};
#undef F

// The curve for a tracking speed, blended between the two nearest like Apple does.
static AccelCurve AppleCurve(double index) {
    int i = 0, last = sizeof(kAppleCurves) / sizeof(kAppleCurves[0]) - 1;
    while (i < last && index >= kAppleCurves[i + 1].index) i++;
    AccelCurve low = kAppleCurves[i];
    if (i == last || index <= low.index) return low;
    AccelCurve high = kAppleCurves[i + 1];
    double r = (index - low.index) / (high.index - low.index);
    AccelCurve c = {index,
                    low.linear + r * (high.linear - low.linear),
                    low.parabolic + r * (high.parabolic - low.parabolic),
                    low.cubic + r * (high.cubic - low.cubic),
                    low.tangentLinear + r * (high.tangentLinear - low.tangentLinear),
                    low.tangentRoot + r * (high.tangentRoot - low.tangentRoot)};
    return c;
}

// Pixels to move per mouse count, at a speed given in counts per 1/67 s frame
// for a 400 counts-per-inch device.
static double AppleGain(AccelCurve c, double velocity) {
    double value = velocity / (400.0 / 67.0), x = c.tangentLinear, out;
    if (value <= x) {
        out = c.linear * value + pow(c.parabolic * value, 2) + pow(c.cubic * value, 3);
    } else {
        double y0 = c.linear * x + pow(c.parabolic * x, 2) + pow(c.cubic * x, 3);
        double m0 = c.linear + 2 * x * pow(c.parabolic, 2) + 3 * x * x * pow(c.cubic, 3);
        double b0 = y0 - m0 * x;
        if (c.tangentRoot == 0 || value <= c.tangentRoot) {
            out = m0 * value + b0;
        } else {
            double y1 = m0 * c.tangentRoot + b0, m1 = 2 * y1 * m0;
            out = sqrt(m1 * value + y1 * y1 - m1 * c.tangentRoot);
        }
    }
    return out * (96.0 / 67.0) / velocity;
}
