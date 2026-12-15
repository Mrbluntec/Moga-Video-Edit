// Portions derived from Deathcore Studio (AGPL-3.0).
#include "tracking/image_pyramid.h"

#include <algorithm>
#include <cmath>

namespace moga::tracking {

namespace {
// El kernel binomial de cinco taps (1 4 6 4 1)/16: un gaussiano con sigma
// cercana a 1, que es lo que evita el aliasing al reducir a la mitad ✓.
constexpr float kKernel[5] = {1.0f / 16.0f, 4.0f / 16.0f, 6.0f / 16.0f, 4.0f / 16.0f, 1.0f / 16.0f};

// Un valor del borde, sujeto: los bordes de la imagen se repiten en vez de
// salirse (si no, el desenfoque oscurece el marco entero).
int clampIndex(int value, int limit) { return std::clamp(value, 0, limit); }
} // namespace

GrayImage::GrayImage(int w, int h, float fill) : width(std::max(0, w)), height(std::max(0, h)) {
    pixels.assign(static_cast<size_t>(width) * static_cast<size_t>(height), fill);
}

float GrayImage::at(int x, int y) const {
    if (x < 0 || y < 0 || x >= width || y >= height) return 0.0f;
    return pixels[static_cast<size_t>(y) * static_cast<size_t>(width) + static_cast<size_t>(x)];
}

float GrayImage::sample(float x, float y) const {
    if (empty()) return 0.0f;
    const float maxX = static_cast<float>(width - 1);
    const float maxY = static_cast<float>(height - 1);
    const float fx = std::clamp(x, 0.0f, maxX);
    const float fy = std::clamp(y, 0.0f, maxY);
    const int x0 = static_cast<int>(std::floor(fx));
    const int y0 = static_cast<int>(std::floor(fy));
    const int x1 = std::min(x0 + 1, width - 1);
    const int y1 = std::min(y0 + 1, height - 1);
    const float tx = fx - static_cast<float>(x0);
    const float ty = fy - static_cast<float>(y0);
    const float a = at(x0, y0);
    const float b = at(x1, y0);
    const float c = at(x0, y1);
    const float d = at(x1, y1);
    return (a * (1.0f - tx) + b * tx) * (1.0f - ty) + (c * (1.0f - tx) + d * tx) * ty;
}

void ImagePyramid::build(const GrayImage& base, int levels) {
    levels_.clear();
    if (base.empty() || levels <= 0) return;
    levels_.push_back(base);
    while (static_cast<int>(levels_.size()) < levels) {
        const GrayImage& previous = levels_.back();
        if (previous.width < 2 && previous.height < 2) break;
        levels_.push_back(downsampleHalf(previous));
    }
}

const GrayImage& ImagePyramid::level(int index) const {
    static const GrayImage kEmpty;
    if (index < 0 || index >= static_cast<int>(levels_.size())) return kEmpty;
    return levels_[static_cast<size_t>(index)];
}

double ImagePyramid::scaleOf(int index) const {
    if (index <= 0) return 1.0;
    return 1.0 / static_cast<double>(1 << index);
}

GrayImage blurGaussian(const GrayImage& image) {
    if (image.empty()) return GrayImage();
    const int w = image.width;
    const int h = image.height;

    // Horizontal.
    GrayImage temp(w, h);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            float sum = 0.0f;
            for (int k = -2; k <= 2; ++k) {
                sum += kKernel[k + 2] * image.at(clampIndex(x + k, w - 1), y);
            }
            temp.pixels[static_cast<size_t>(y) * static_cast<size_t>(w) + static_cast<size_t>(x)] = sum;
        }
    }

    // Vertical.
    GrayImage result(w, h);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            float sum = 0.0f;
            for (int k = -2; k <= 2; ++k) {
                sum += kKernel[k + 2] * temp.at(x, clampIndex(y + k, h - 1));
            }
            result.pixels[static_cast<size_t>(y) * static_cast<size_t>(w) + static_cast<size_t>(x)] = sum;
        }
    }
    return result;
}

GrayImage downsampleHalf(const GrayImage& image) {
    if (image.empty()) return GrayImage();
    const GrayImage blurred = blurGaussian(image);
    const int w = std::max(1, image.width / 2);
    const int h = std::max(1, image.height / 2);
    GrayImage result(w, h);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            result.pixels[static_cast<size_t>(y) * static_cast<size_t>(w) + static_cast<size_t>(x)] = blurred.at(x * 2, y * 2);
        }
    }
    return result;
}

GrayImage cutRegion(const GrayImage& image, int x, int y, int width, int height) {
    if (image.empty() || width <= 0 || height <= 0) return GrayImage();
    if (width > image.width || height > image.height) return GrayImage();
    const int originX = std::clamp(x, 0, image.width - width);
    const int originY = std::clamp(y, 0, image.height - height);
    GrayImage result(width, height);
    for (int j = 0; j < width; ++j) {
        for (int i = 0; i < height; ++i) {
            result.pixels[static_cast<size_t>(i) * static_cast<size_t>(width) + static_cast<size_t>(j)] =
                image.at(originX + j, originY + i);
        }
    }
    return result;
}

GrayImage cutRegionSubpixel(const GrayImage& image, double x, double y, int width, int height) {
    if (image.empty() || width <= 0 || height <= 0) return GrayImage();
    GrayImage result(width, height);
    for (int j = 0; j < width; ++j) {
        for (int i = 0; i < height; ++i) {
            result.pixels[static_cast<size_t>(i) * static_cast<size_t>(width) + static_cast<size_t>(j)] =
                image.sample(static_cast<float>(x + j), static_cast<float>(y + i));
        }
    }
    return result;
}

} // namespace moga::tracking
