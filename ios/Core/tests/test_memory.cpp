// What keeps the memory of a slice small. iOS ends an app that takes too much.
#include "support.hpp"

#include <libslic3r/GCode/GCodeProcessor.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/Print.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_test_macros.hpp>

using namespace Slic3r;

namespace Slic3r {
void reserve_moves(std::vector<GCodeProcessorResult::MoveVertex> &moves, const Print *print);
}

// A print of the engine, without the contract in between.
struct Sliced
{
    explicit Sliced(const TriangleMesh &mesh, const std::function<void(DynamicPrintConfig &)> &change = {})
    {
        DynamicPrintConfig config = DynamicPrintConfig::full_print_config();
        if (change)
            change(config);
        ModelObject *object = model.add_object();
        object->add_volume(mesh);
        object->add_instance()->set_offset(Vec3d(50., 50., 0.));
        object->ensure_on_bed();
        print.apply(model, config);
        print.process();
    }
    void export_gcode() { print.export_gcode((engine.folder.path / "a.gcode").string(), &result, nullptr); }

    Engine               engine; // tells the engine where its files are
    Model                model;
    Print                print;
    GCodeProcessorResult result;
};

TEST_CASE("The moves of a print fit into the memory that is reserved for them", "[slicing][memory]")
{
    const auto check = [](Sliced &sliced) {
        std::vector<GCodeProcessorResult::MoveVertex> reserved;
        reserve_moves(reserved, &sliced.print);
        sliced.export_gcode();
        CHECK(sliced.result.moves.capacity() == reserved.capacity() + 1); // the vector had one move before
        CHECK(sliced.result.moves.size() * 5 > reserved.capacity());
    };
    SECTION("With long lines")
    {
        Sliced cube(TriangleMesh(make_cube(40., 40., 10.)));
        check(cube);
    }
    SECTION("With short lines")
    {
        Sliced sphere(TriangleMesh(make_sphere(15., PI / 90.)));
        check(sphere);
    }
    SECTION("With supports")
    {
        TriangleMesh mushroom(make_cube(10., 10., 20.));
        TriangleMesh hat(make_cylinder(20., 4.));
        hat.translate(5.f, 5.f, 20.f);
        mushroom.merge(hat);
        Sliced supported(mushroom, [](DynamicPrintConfig &config) { config.set("enable_support", true); });
        CHECK_FALSE(supported.print.objects().front()->support_layers().empty());
        check(supported);
    }
}

TEST_CASE("No memory is reserved for G-code without a print", "[slicing][memory]")
{
    std::vector<GCodeProcessorResult::MoveVertex> moves;
    reserve_moves(moves, nullptr);
    CHECK(moves.capacity() == 0);
}
