#include "fxcatalog.h"

// Parameter keys, ranges and defaults from FXLibrary.swift and FXLibraryDeathcore.swift.
namespace moga::fx {
const QList<Definition> &catalog() {
    static const QList<Definition> items{
        {"gaussianBlur", "Gaussian Blur", "blur", {{"radius","Radius",0,100,20},{"amount","Amount",0,100,100}}},
        {"directionalBlur", "Directional Blur", "blur", {{"length","Length",0,100,35},{"angle","Angle",-180,180,0},{"amount","Amount",0,100,100}}},
        {"dreamBlur", "Dream Blur", "blur", {{"radius","Softness",0,100,40},{"glow","Glow",0,100,50},{"amount","Amount",0,100,100}}},
        {"sharpen", "Sharpen", "blur", {{"strength","Strength",0,100,50},{"amount","Amount",0,100,100}}},
        {"lensBlur", "Lens Blur", "blur", {{"focus","Focus size",0,100,35},{"blur","Blur",0,100,45},{"amount","Amount",0,100,100}}},
        {"radialBlur", "CC Radial Blur", "blur", {{"amount","Amount",0,100,35},{"centerX","Center X",0,100,50},{"centerY","Center Y",0,100,50}}},
        {"deepGlow", "Deep Glow", "light", {{"radius","Radius",1,300,85},{"exposure","Exposure",0,300,100},{"threshold","Threshold",0,95,25},{"aspect","Aspect Ratio",-100,100,0},{"tint","Tint Hue",0,360,210},{"tintAmount","Tint Amount",0,100,0},{"chroma","Chromatic",0,100,0},{"amount","Amount",0,100,100}}},
        {"lightWrap", "Light Wrap", "light", {{"intensity","Intensity",0,100,55},{"width","Width",1,100,35},{"hue","Colour",0,360,40},{"saturation","Saturation",0,100,25},{"amount","Amount",0,100,100}}},
        {"lightRays", "CC Light Rays", "light", {{"intensity","Intensity",0,100,65},{"radius","Radius",5,100,45},{"centerX","Center X",0,100,50},{"centerY","Center Y",0,100,50},{"amount","Amount",0,100,100}}},
        {"glow", "Glow", "light", {{"radius","Radius",0,100,35},{"intensity","Intensity",0,100,60},{"amount","Amount",0,100,100}}},
        {"neonOutline", "Neon Outline", "light", {{"hue","Colour",0,360,78},{"edges","Edges",0,100,60},{"glow","Glow",0,100,55},{"amount","Amount",0,100,100}}},
        {"lightSweep", "Light Sweep", "light", {{"speed","Speed",1,100,35},{"width","Width",5,100,30},{"intensity","Intensity",0,100,65},{"angle","Angle",-90,90,25},{"amount","Amount",0,100,100}}},
        {"edgeDetect", "Edge Detect", "light", {{"strength","Strength",0,100,45},{"amount","Amount",0,100,100}}},
        {"bulge", "Bulge", "distort", {{"strength","Strength",-100,100,55},{"radius","Radius",5,100,55},{"amount","Amount",0,100,100}}},
        {"twirl", "Twirl", "distort", {{"angle","Angle",-720,720,120},{"radius","Radius",5,100,60},{"amount","Amount",0,100,100}}},
        {"waveWarp", "Wave Warp", "distort", {{"strength","Strength",0,100,50},{"length","Wavelength",5,100,30},{"speed","Speed",0,100,30},{"amount","Amount",0,100,100}}},
        {"heatHaze", "Heat Haze", "distort", {{"strength","Strength",0,100,35},{"scale","Scale",1,100,40},{"speed","Speed",0,100,50},{"amount","Amount",0,100,100}}},
        {"kaleidoscope", "Kaleidoscope", "distort", {{"count","Segments",2,24,6},{"angle","Angle",-180,180,0},{"amount","Amount",0,100,100}}},
        {"motionTile", "Motion Tile", "distort", {{"tiles","Tiles",1,8,2},{"scroll","Scroll",-100,100,0},{"amount","Amount",0,100,100}}},
        {"brushStrokes", "Brush Strokes", "stylize", {{"size","Brush size",0,100,45},{"flatten","Flatten colour",0,100,35},{"amount","Amount",0,100,100}}},
        {"crtTV", "CRT TV", "retro", {{"scan","Scanlines",0,100,55},{"curve","Curvature",0,100,30},{"fringe","Colour fringe",0,100,25},{"amount","Amount",0,100,100}}},
        {"oldFilm", "Old Film", "retro", {{"sepia","Sepia",0,100,65},{"grain","Grain",0,100,45},{"flicker","Flicker",0,100,35},{"vignette","Vignette",0,100,45},{"amount","Amount",0,100,100}}},
        {"bleachBypass", "Bleach Bypass", "retro", {{"contrast","Contrast",0,100,50},{"amount","Amount",0,100,100}}},
        {"blackWhite", "Black & White", "color", {{"contrast","Contrast",-50,100,15},{"amount","Amount",0,100,100}}},
        {"invert", "Invert", "color", {{"amount","Amount",0,100,100}}},
        {"channelMixer", "Channel Mixer", "color", {{"rr","Red ← Red",-200,200,100},{"rg","Red ← Green",-200,200,0},{"rb","Red ← Blue",-200,200,0},{"gr","Green ← Red",-200,200,0},{"gg","Green ← Green",-200,200,100},{"gb","Green ← Blue",-200,200,0},{"br","Blue ← Red",-200,200,0},{"bg","Blue ← Green",-200,200,0},{"bb","Blue ← Blue",-200,200,100},{"amount","Amount",0,100,100}}},
        {"duoTone", "Duo Tone", "color", {{"shadow","Shadows",0,360,270},{"light","Lights",0,360,78},{"amount","Amount",0,100,100}}},
        {"tritone", "Tritone", "color", {{"shadows","Shadows",0,360,245},{"midtones","Midtones",0,360,315},{"highlights","Highlights",0,360,48},{"blend","Blend",0,100,100},{"amount","Amount",0,100,100}}},
        {"threshold", "Threshold", "color", {{"level","Level",0,100,50},{"amount","Amount",0,100,100}}},
        {"dropShadow", "Drop Shadow", "stylize", {{"opacity","Opacity",0,100,65},{"angle","Direction",-180,180,135},{"distance","Distance",0,200,22},{"softness","Softness",0,100,25},{"amount","Amount",0,100,100}}},
        {"chromaticAberration", "Chromatic Aberration", "distort", {{"amount","Amount",0,100,28},{"angle","Angle",-180,180,0}}},
        {"turbulentDisplace", "Turbulent Displace", "distort", {{"amount","Amount",0,100,30},{"size","Size",5,100,40},{"speed","Evolution",0,100,25}}},
        {"mosaic", "Mosaic", "stylize", {{"size","Block Size",1,100,20},{"amount","Amount",0,100,100}}},
        {"posterize", "Posterize", "stylize", {{"levels","Levels",2,32,6},{"amount","Amount",0,100,100}}},
        {"emboss", "Emboss", "stylize", {{"intensity","Relief",0,100,55},{"amount","Amount",0,100,100}}},
        {"unmult", "Unmult", "color", {{"threshold","Clip Black",0,50,0},{"boost","Alpha Boost",50,250,100},{"amount","Amount",0,100,100}}},
        {"fill", "Fill", "color", {{"hue","Hue",0,360,265},{"sat","Saturation",0,100,85},{"bri","Brightness",0,100,95},{"opacity","Opacity",0,100,100},{"amount","Amount",0,100,100}}},
        {"tint", "Tint", "color", {{"blackHue","Map Black",0,360,230},{"whiteHue","Map White",0,360,50},{"amount","Amount",0,100,100}}},
        {"gradientRamp", "Gradient Ramp", "light", {{"startHue","Start Colour",0,360,265},{"endHue","End Colour",0,360,190},{"angle","Angle",-180,180,90},{"blend","Blend",0,100,60},{"amount","Amount",0,100,100}}},
        {"lensFlare", "Lens Flare", "light", {{"brightness","Brightness",0,100,65},{"centerX","Center X",0,100,30},{"centerY","Center Y",0,100,30},{"hue","Tint",0,360,42},{"amount","Amount",0,100,100}}},
        {"opticsComp", "Optics Compensation", "distort", {{"fov","Field of View",-100,100,45},{"amount","Amount",0,100,100}}},
        {"spherize", "Spherize", "distort", {{"radius","Radius",5,100,45},{"strength","Strength",-100,100,60},{"centerX","Center X",0,100,50},{"centerY","Center Y",0,100,50},{"amount","Amount",0,100,100}}},
        {"mirror", "Mirror", "distort", {{"angle","Angle",-180,180,0},{"centerX","Center X",0,100,50},{"amount","Amount",0,100,100}}},
        {"linearWipe", "Linear Wipe", "stylize", {{"completion","Completion",0,100,35},{"angle","Wipe Angle",-180,180,90},{"feather","Feather",0,100,15},{"amount","Amount",0,100,100}}},
        {"venetianBlinds", "Venetian Blinds", "stylize", {{"completion","Completion",0,100,30},{"width","Width",5,100,25},{"angle","Direction",-90,90,0},{"amount","Amount",0,100,100}}},
        {"fractalNoise", "Fractal Noise", "stylize", {{"contrast","Contrast",20,300,130},{"scale","Scale",5,100,40},{"speed","Evolution",0,100,20},{"blend","Opacity",0,100,50},{"amount","Amount",0,100,100}}},
        {"unsharpMask", "Unsharp Mask", "blur", {{"radius","Radius",1,50,8},{"intensity","Amount",0,200,80},{"amount","Amount",0,100,100}}},
        {"sepia", "Sepia", "color", {{"amount","Amount",0,100,100}}},
        {"filmPortra", "Film Portra", "color", {{"amount","Amount",0,100,100}}},
        {"dayNight", "Day to Night", "color", {{"amount","Amount",0,100,100}}},
        {"infrared", "Infrared", "color", {{"amount","Amount",0,100,100}}},
        {"cinematic", "Cinematic", "color", {{"amount","Amount",0,100,100}}},
        {"animeLook", "Anime", "color", {{"amount","Amount",0,100,100}}},
        {"channelShuffle", "Channel Shuffle", "color", {{"order","Order",0,1,0},{"amount","Amount",0,100,100}}},
        {"roundCorners", "Round Corners", "stylize", {{"radius","Radius",0,50,12},{"feather","Feather",0,20,0.5},{"amount","Amount",0,100,100}}},
        {"rgbSplit", "RGB Split", "distort", {{"split","Split",0,100,40},{"angle","Angle",-180,180,0},{"amount","Amount",0,100,100}}},
        {"echo", "Echo Trails", "distort", {{"echoes","Echoes",1,8,4},{"start","Start",0,200,75},{"decay","Decay",0,100,50},{"offset","Offset",0,100,25},{"mode","Mode",0,3,0},{"amount","Amount",0,100,100}}},
        {"roughen", "Roughen", "distort", {{"grain","Grain",1,100,20},{"strength","Strength",0,100,40},{"amount","Amount",0,100,100}}},
        {"glitchVHS", "VHS", "retro", {{"split","Split",0,100,35},{"lines","Lines",0,100,40},{"amount","Amount",0,100,100}}}
    };
    return items;
}
const Definition *find(const QString &kind) {
    for (const auto &item:catalog()) if (item.kind==kind) return &item;
    return nullptr;
}
const Param *parameter(const QJsonObject &instance,const QString &key) {
    if (const auto *def=find(instance.value("kind").toString()))
        for (const auto &p:def->params) if (p.key==key) return &p;
    return nullptr;
}
QStringList tracks(const QJsonObject &raw) {
    QStringList keys;
    for (const auto &v:raw.value("fx").toArray()) {
        const auto inst=v.toObject();
        if (const auto *def=find(inst.value("kind").toString()))
            for (const auto &p:def->params)
                keys.append("fx."+inst.value("id").toString().toUpper()+"."+p.key);
    }
    return keys;
}
double baseValue(const QJsonObject &raw,const QString &track) {
    const auto key=track.section('.',2);
    for (const auto &v:raw.value("fx").toArray()) {
        const auto inst=v.toObject();
        if (inst.value("id").toString().toUpper()!=track.section('.',1,1)) continue;
        if (const auto *p=parameter(inst,key))
            return inst.value("values").toObject().value(key).toDouble(p->initial);
    }
    return 0;
}
}
