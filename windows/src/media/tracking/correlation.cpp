// Portions derived from Deathcore Studio (AGPL-3.0).
#include "tracking/correlation.h"

#include <algorithm>
#include <cmath>

namespace moga::tracking {

void ImageMoments::build(const GrayImage& image) {
    width_ = image.width;
    height_ = image.height;
    const size_t stride = static_cast<size_t>(width_ + 1);
    sums_.assign(stride * static_cast<size_t>(height_ + 1), 0.0);
    squares_.assign(stride * static_cast<size_t>(height_ + 1), 0.0);
    for (int y = 0; y < height_; ++y) {
        double rowSum = 0.0;
        double rowSquares = 0.0;
        for (int x = 0; x < width_; ++x) {
            const double value = image.at(x, y);
            rowSum += value;
            rowSquares += value * value;
            sums_[(static_cast<size_t>(y) + 1) * stride + static_cast<size_t>(x) + 1] =
                sums_[static_cast<size_t>(y) * stride + static_cast<size_t>(x) + 1] + rowSum;
            squares_[(static_cast<size_t>(y) + 1) * stride + static_cast<size_t>(x) + 1] =
                squares_[static_cast<size_t>(y) * stride + static_cast<size_t>(x) + 1] + rowSquares;
        }
    }
}

double ImageMoments::sum(int x, int y, int w, int h) const {
    if (w <= 0 || h <= 0 || width_ <= 0 || height_ <= 0) return 0.0;
    const size_t stride = static_cast<size_t>(width_ + 1);
    const int x0 = std::clamp(x, 0, width_);
    const int y0 = std::clamp(y, 0, height_);
    const int x1 = std::clamp(x + w, 0, width_);
    const int y1 = std::clamp(y + h, 0, height_);
    return sums_[static_cast<size_t>(y1) * stride + static_cast<size_t>(x1)] -
           sums_[static_cast<size_t>(y0) * stride + static_cast<size_t>(x1)] -
           sums_[static_cast<size_t>(y1) * stride + static_cast<size_t>(x0)] +
           sums_[static_cast<size_t>(y0) * stride + static_cast<size_t>(x0)];
}

double ImageMoments::sumSquares(int x, int y, int w, int h) const {
    if (w <= 0 || h <= 0 || width_ <= 0 || height_ <= 0) return 0.0;
    const size_t stride = static_cast<size_t>(width_ + 1);
    const int x0 = std::clamp(x, 0, width_);
    const int y0 = std::clamp(y, 0, height_);
    const int x1 = std::clamp(x + w, 0, width_);
    const int y1 = std::clamp(y + h, 0, height_);
    return squares_[static_cast<size_t>(y1) * stride + static_cast<size_t>(x1)] -
           squares_[static_cast<size_t>(y0) * stride + static_cast<size_t>(x1)] -
           squares_[static_cast<size_t>(y1) * stride + static_cast<size_t>(x0)] +
           squares_[static_cast<size_t>(y0) * stride + static_cast<size_t>(x0)];
}

void CorrelationBlock::build(const GrayImage& templateImage, const GrayImage* mask) {
    width_ = templateImage.width;
    height_ = templateImage.height;
    masked_ = false;
    template_.clear();
    mask_.clear();
    active_.clear();
    count_ = 0.0;
    sumTemplate_ = 0.0;
    sumSquaresTemplate_ = 0.0;
    if (templateImage.empty()) {
        width_ = 0;
        height_ = 0;
        return;
    }

    template_ = templateImage.pixels;
    if (mask && !mask->empty() && mask->width == width_ && mask->height == height_) {
        masked_ = true;
        mask_ = mask->pixels;
    }

    for (int i = 0; i < height_; ++i) {
        for (int j = 0; j < width_; ++j) {
            const size_t index = static_cast<size_t>(i) * static_cast<size_t>(width_) + static_cast<size_t>(j);
            if (masked_ && mask_[index] <= 0.5f) continue;
            active_.push_back(static_cast<int>(index));
            const double value = template_[index];
            count_ += 1.0;
            sumTemplate_ += value;
            sumSquaresTemplate_ += value * value;
        }
    }
}

double CorrelationBlock::scoreWithMoments(const GrayImage& image, const ImageMoments& moments, int x, int y) const {
    if (count_ <= 0.0) return 0.0;
    const double sumImage = moments.sum(x, y, width_, height_);
    const double sumSquaresImage = moments.sumSquares(x, y, width_, height_);
    const double meanImage = sumImage / count_;
    const double varianceImage = sumSquaresImage - count_ * meanImage * meanImage;
    const double meanTemplate = sumTemplate_ / count_;
    const double varianceTemplate = sumSquaresTemplate_ - count_ * meanTemplate * meanTemplate;
    if (varianceImage <= 0.0 || varianceTemplate <= 0.0) return 0.0;

    double cross = 0.0;
    for (int i = 0; i < height_; ++i) {
        for (int j = 0; j < width_; ++j) {
            cross += static_cast<double>(image.at(x + j, y + i)) *
                     static_cast<double>(template_[static_cast<size_t>(i) * static_cast<size_t>(width_) +
                                                   static_cast<size_t>(j)]);
        }
    }

    // La covarianza: los términos con la media se cancelan (la suma de las
    // desviaciones de la plantilla es cero), así que solo queda este resto ✓.
    const double covariance = cross - meanImage * sumTemplate_;
    return covariance / std::sqrt(varianceImage * varianceTemplate);
}

double CorrelationBlock::scoreMasked(const GrayImage& image, int x, int y) const {
    if (count_ <= 0.0) return 0.0;
    double sumImage = 0.0;
    double sumSquaresImage = 0.0;
    double cross = 0.0;
    for (int index : active_) {
        const int i = index / width_;
        const int j = index % width_;
        const double value = image.at(x + j, y + i);
        sumImage += value;
        sumSquaresImage += value * value;
        cross += value * static_cast<double>(template_[static_cast<size_t>(index)]);
    }
    const double meanImage = sumImage / count_;
    const double varianceImage = sumSquaresImage - count_ * meanImage * meanImage;
    const double meanTemplate = sumTemplate_ / count_;
    const double varianceTemplate = sumSquaresTemplate_ - count_ * meanTemplate * meanTemplate;
    if (varianceImage <= 0.0 || varianceTemplate <= 0.0) return 0.0;
    const double covariance = cross - meanImage * sumTemplate_;
    return covariance / std::sqrt(varianceImage * varianceTemplate);
}

double CorrelationBlock::scoreAt(const GrayImage& image, int x, int y) const {
    if (empty() || image.empty()) return 0.0;
    if (x < 0 || y < 0 || x + width_ > image.width || y + height_ > image.height) return 0.0;
    if (masked_) return scoreMasked(image, x, y);
    ImageMoments moments;
    moments.build(image);
    return scoreWithMoments(image, moments, x, y);
}

CorrelationPeak CorrelationBlock::findPeak(const GrayImage& image, int centerX, int centerY, int radius) const {
    CorrelationPeak best;
    if (empty() || image.empty()) return best;
    if (image.width < width_ || image.height < height_) return best;

    const int minX = std::max(0, centerX - radius);
    const int maxX = std::min(image.width - width_, centerX + radius);
    const int minY = std::max(0, centerY - radius);
    const int maxY = std::min(image.height - height_, centerY + radius);
    if (minX > maxX || minY > maxY) return best;

    ImageMoments moments;
    if (!masked_) moments.build(image);

    double centerDistance = double(centerX) * double(centerX) + double(centerY) * double(centerY);
    for (int y = minY; y <= maxY; ++y) {
        for (int x = minX; x <= maxX; ++x) {
            const double score = masked_ ? scoreMasked(image, x, y) : scoreWithMoments(image, moments, x, y);
            const double distance = double(x - centerX) * double(x - centerX) + double(y - centerY) * double(y - centerY);
            const bool better = !best.valid || score > best.score + 1e-12;
            // En un empate, gana el candidato más cerca del centro: el rasgo
            // se mueve poco de un fotograma a otro, y así no salta al
            // candidato equivalente más lejos ✓.
            const bool tieCloser = best.valid && std::abs(score - best.score) <= 1e-12 && distance < centerDistance;
            if (better || tieCloser) {
                best.x = x;
                best.y = y;
                best.score = score;
                best.valid = true;
                centerDistance = distance;
            }
        }
    }
    return best;
}

} // namespace moga::tracking
