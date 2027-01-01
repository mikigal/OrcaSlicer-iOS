// Replaces libslic3r/OpenVDBUtils.cpp. See openvdb/openvdb.h in this folder.
#include <libslic3r/Exception.hpp>
#include <libslic3r/OpenVDBUtils.hpp>

namespace Slic3r {

[[noreturn]] static void not_supported()
{
    throw RuntimeError("Hollowing of resin prints is not supported in this build.");
}

openvdb::FloatGrid::Ptr mesh_to_grid(const indexed_triangle_set &, const openvdb::math::Transform &, float, float, float, int)
{
    not_supported();
}

indexed_triangle_set grid_to_mesh(const openvdb::FloatGrid &, double, double, bool)
{
    not_supported();
}

openvdb::FloatGrid::Ptr redistance_grid(const openvdb::FloatGrid &, double, double, double)
{
    not_supported();
}

} // namespace Slic3r
