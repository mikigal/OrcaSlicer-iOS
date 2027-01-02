// Meshes for the tests of splitting and cutting, and what comes out of the core.
#pragma once

#include "support.hpp"

#include <project.hpp> // behind the contract, for objects that no simple file has

#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_approx.hpp>
#include <catch2/catch_test_macros.hpp>

#include <boost/filesystem/fstream.hpp>

#include <algorithm>
#include <cmath>

inline indexed_triangle_set moved(indexed_triangle_set mesh, float x, float y, float z)
{
    for (stl_vertex &vertex : mesh.vertices)
        vertex += stl_vertex(x, y, z);
    return mesh;
}

inline indexed_triangle_set merged(const std::vector<indexed_triangle_set> &meshes)
{
    indexed_triangle_set all;
    for (const indexed_triangle_set &mesh : meshes)
        Slic3r::its_merge(all, mesh);
    return all;
}

// A box whose corner with the smallest coordinates is at x, y, z.
inline indexed_triangle_set box(float x, float y, float z, double width, double depth, double height)
{
    return moved(Slic3r::its_make_cube(width, depth, height), x, y, z);
}

inline std::string write_obj(const TempFolder &folder, const std::string &name, const indexed_triangle_set &mesh)
{
    const boost::filesystem::path file = folder.path / name;
    boost::filesystem::ofstream   out(file);
    out.precision(9);
    for (const stl_vertex &vertex : mesh.vertices)
        out << "v " << vertex.x() << ' ' << vertex.y() << ' ' << vertex.z() << '\n';
    for (const stl_triangle_vertex_indices &triangle : mesh.indices)
        out << "f " << triangle[0] + 1 << ' ' << triangle[1] + 1 << ' ' << triangle[2] + 1 << '\n';
    return file.string();
}

// As it stands on the plate.
inline indexed_triangle_set mesh_of(Project &project, uint64_t id)
{
    sc_mesh mesh = {};
    REQUIRE(sc_project_object_mesh(project.handle, id, &mesh, project.engine.error.out()) == SC_OK);
    indexed_triangle_set its;
    for (size_t i = 0; i < mesh.vertex_count; ++i)
        its.vertices.emplace_back(mesh.positions[3 * i], mesh.positions[3 * i + 1], mesh.positions[3 * i + 2]);
    for (size_t i = 0; i < mesh.index_count; i += 3)
        its.indices.emplace_back(int(mesh.indices[i]), int(mesh.indices[i + 1]), int(mesh.indices[i + 2]));
    sc_mesh_clear(&mesh);
    return its;
}

inline double volume_of(const indexed_triangle_set &mesh) { return Slic3r::its_volume(mesh); }

// The corners of all triangles in an order that does not depend on how the triangles are stored.
inline std::vector<std::array<float, 3>> corners(const indexed_triangle_set &mesh)
{
    std::vector<std::array<float, 3>> all;
    for (const stl_triangle_vertex_indices &triangle : mesh.indices)
        for (int corner = 0; corner < 3; ++corner) {
            const stl_vertex &vertex = mesh.vertices[triangle[corner]];
            all.push_back({std::round(vertex.x() * 1000) / 1000 + 0.f, std::round(vertex.y() * 1000) / 1000 + 0.f, std::round(vertex.z() * 1000) / 1000 + 0.f});
        }
    std::sort(all.begin(), all.end());
    return all;
}

// The largest distance between the corners of two meshes.
inline double difference(const indexed_triangle_set &a, const indexed_triangle_set &b)
{
    const auto first = corners(a), second = corners(b);
    if (first.size() != second.size())
        return 1e9;
    double largest = 0;
    for (size_t i = 0; i < first.size(); ++i)
        for (int axis = 0; axis < 3; ++axis)
            largest = std::max(largest, std::abs(double(first[i][axis]) - second[i][axis]));
    return largest;
}
