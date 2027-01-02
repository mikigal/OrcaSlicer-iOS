// Reads the pictures in files back, with Apple's decoder.
#pragma once

#include <catch2/catch_test_macros.hpp>

#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>

#include <array>
#include <cstdint>
#include <string>
#include <utility>
#include <vector>

using Color      = std::array<int, 4>;
using Dimensions = std::pair<int, int>;

struct Image
{
    explicit Image(const std::string &file)
    {
        CFDataRef        data   = CFDataCreate(nullptr, reinterpret_cast<const UInt8 *>(file.data()), CFIndex(file.size()));
        CGImageSourceRef source = CGImageSourceCreateWithData(data, nullptr);
        CGImageRef       image  = CGImageSourceCreateImageAtIndex(source, 0, nullptr);
        CFRelease(source);
        CFRelease(data);
        REQUIRE(image != nullptr);
        size  = {int(CGImageGetWidth(image)), int(CGImageGetHeight(image))};
        row   = CGImageGetBytesPerRow(image);
        bytes = CGImageGetBitsPerPixel(image) / 8;
        CFDataRef copied = CGDataProviderCopyData(CGImageGetDataProvider(image));
        pixels.assign(CFDataGetBytePtr(copied), CFDataGetBytePtr(copied) + CFDataGetLength(copied));
        CFRelease(copied);
        CGImageRelease(image);
    }

    Color at(int x, int y) const
    {
        const uint8_t *pixel = &pixels[y * row + x * bytes];
        return {pixel[0], pixel[1], pixel[2], bytes == 4 ? pixel[3] : 255};
    }

    Dimensions                 size;
    size_t                     row, bytes;
    std::vector<uint8_t>       pixels;
};
