// Stands in for OpenVDB, which the engine uses only to hollow resin prints (SLA/Hollowing.cpp).
// Resin printing is not part of the app. These types let that file compile unchanged, because the rest of it is
// needed by code we do use. ios/compat/OpenVDBUtils.cpp throws when something tries to hollow a mesh.
#pragma once

#include <memory>

namespace openvdb {

template<class T> struct Vec3
{
    T values[3] = {};

    T x() const { return values[0]; }
    T y() const { return values[1]; }
    T z() const { return values[2]; }
    T operator[](int i) const { return values[i]; }
};

using Vec3s = Vec3<float>;
using Vec3d = Vec3<double>;
using Vec3I = Vec3<unsigned int>;

struct Coord
{
    int x = 0, y = 0, z = 0;
};

namespace math {
struct Transform
{
    Coord worldToIndexCellCentered(const Vec3d &) const { return {}; }
};
} // namespace math

struct FloatGrid
{
    using Ptr = std::shared_ptr<FloatGrid>;

    struct ConstAccessor
    {
        float getValue(const Coord &) const { return 0.f; }
    };

    ConstAccessor          getConstAccessor() const { return {}; }
    const math::Transform &transform() const { return m_transform; }

private:
    math::Transform m_transform;
};

} // namespace openvdb
