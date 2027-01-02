// Follows GLCanvas3D::render_thumbnail_internal() in the desktop app.
#include "picture.hpp"

#include <libslic3r/Color.hpp>
#include <libslic3r/PrintConfig.hpp>

#include <algorithm>
#include <cmath>

using namespace Slic3r;

static size_t filament_slot(const ModelObject &object, size_t filament_count)
{
    for (const ModelVolume *volume : object.volumes)
        if (volume->is_model_part())
            return std::min(size_t(std::max(volume->extruder_id(), 1)), filament_count) - 1;
    return 0;
}

core::PlatePictures::PlatePictures(const sc_picture_source *source, const Model &model, const DynamicPrintConfig &config, Shown shown)
    : m_source(source != nullptr && source->draw != nullptr ? source : nullptr), m_plate(config.option<ConfigOptionPoints>("printable_area")->values)
{
    if (m_source == nullptr)
        return;
    const std::vector<std::string> &colours = config.option<ConfigOptionStrings>("filament_colour")->values;
    for (const ModelObject *object : model.objects) {
        const size_t slot = filament_slot(*object, std::max<size_t>(colours.size(), 1));
        ColorRGBA    colour;
        decode_color(slot < colours.size() ? colours[slot] : "", colour); // black when it has none
        const auto byte = [](float part) { return uint8_t(std::lround(part * 255.f)); };
        for (size_t i = 0; i < object->instances.size(); ++i) {
            const ModelInstance &instance = *object->instances[i];
            if (shown == Shown::Printed && !(instance.is_printable() && object->get_instance_max_z(i) > 0.))
                continue;
            sc_picture_object drawn = {object->id().id, {}, {byte(colour.r()), byte(colour.g()), byte(colour.b()), 255}};
            const Transform3d matrix = instance.get_matrix();
            std::copy_n(matrix.data(), 16, drawn.matrix);
            m_instances.push_back({drawn, slot, instance.id().id});
        }
    }
}

ThumbnailData core::PlatePictures::draw(sc_picture_view view, int width, int height) const
{
    ThumbnailData picture;
    if (m_source == nullptr || m_instances.empty() || width <= 0 || height <= 0)
        return picture;

    std::vector<sc_picture_object> objects;
    for (const Instance &instance : m_instances) {
        sc_picture_object object = instance.object;
        if (view == SC_PICTURE_FRONT_FLAT)
            object.color[3] = uint8_t(255 - std::min<size_t>(instance.slot, 255));
        else if (view == SC_PICTURE_TOP_FLAT)
            for (int byte = 0; byte < 3; ++byte)
                object.color[byte] = uint8_t(instance.number >> (8 * byte));
        objects.push_back(object);
    }
    // All of the plate, in the middle of the picture.
    const Vec2d  middle = m_plate.center(), size = m_plate.size();
    const double pixel = std::max(size.x() / width, size.y() / height);
    const Vec2d  reach = Vec2d(width, height) * pixel / 2.;
    const sc_picture wanted = {view, width, height, middle.x() - reach.x(), middle.y() - reach.y(), middle.x() + reach.x(),
                               middle.y() + reach.y(), objects.data(), objects.size()};

    picture.set(width, height);
    std::fill(picture.pixels.begin(), picture.pixels.end(), 0); // the engine makes them white
    if (!m_source->draw(m_source->context, &wanted, picture.pixels.data())) {
        picture.reset();
        return picture;
    }
    // The engine expects the order of OpenGL, where the bottom row comes first.
    const size_t row = size_t(width) * 4;
    for (int top = 0, bottom = height - 1; top < bottom; ++top, --bottom)
        std::swap_ranges(picture.pixels.begin() + top * row, picture.pixels.begin() + (top + 1) * row, picture.pixels.begin() + bottom * row);
    return picture;
}
