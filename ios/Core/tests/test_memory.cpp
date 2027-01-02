// What keeps the memory of a slice small. iOS ends an app that takes too much.
#include "support.hpp"

#include <libslic3r/GCode/GCodeProcessor.hpp>
#include <libslic3r/Layer.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/Print.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_test_macros.hpp>

#include <algorithm>

using namespace Slic3r;

namespace Slic3r {
void reserve_moves(std::vector<GCodeProcessorResult::MoveVertex> &moves, const Print *print);
void release_layers_of(const Print *print);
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
        object->add_instance()->set_offset(Vec3d(150., 150., 0.));
        object->ensure_on_bed();
        print.apply(model, config);
        print.process();
    }
    ~Sliced() { release_layers_of(nullptr); }
    void export_gcode() { print.export_gcode((engine.folder.path / "a.gcode").string(), &result, nullptr); }

    Engine               engine; // tells the engine where its files are
    Model                model;
    Print                print;
    GCodeProcessorResult result;
};

static TriangleMesh mushroom() // needs supports
{
    TriangleMesh mesh(make_cube(10., 10., 20.)), hat(make_cylinder(20., 4.));
    hat.translate(5.f, 5.f, 20.f);
    mesh.merge(hat);
    return mesh;
}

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
        Sliced supported(mushroom(), [](DynamicPrintConfig &config) { config.set("enable_support", true); });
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

TEST_CASE("Layers are released when they are in the G-code", "[slicing][memory]")
{
    // With something that only their G-code needs.
    const auto count_layers = [](const Print &print) {
        size_t layers = 0;
        for (const PrintObject *object : print.objects()) {
            for (const Layer *layer : object->layers()) {
                CHECK_FALSE(layer->lslices.empty()); // others need this: the next layer, and the sliced 3MF
                const auto &regions = layer->regions();
                layers += std::any_of(regions.begin(), regions.end(), [](const LayerRegion *region) {
                    return region->has_extrusions() || !region->slices.empty() || !region->fill_surfaces.empty() ||
                           !region->fill_expolygons.empty() || !region->fill_no_overlap_expolygons.empty();
                });
            }
            for (const SupportLayer *layer : object->support_layers())
                layers += layer->has_extrusions();
        }
        return layers;
    };
    const auto with_supports = [](DynamicPrintConfig &config) { config.set("enable_support", true); };
    SECTION("When the layers of all objects are printed together")
    {
        Sliced sliced(mushroom(), with_supports);
        CHECK(count_layers(sliced.print) > 150);
        release_layers_of(&sliced.print);
        sliced.export_gcode();
        CHECK(count_layers(sliced.print) <= 4); // the last two, with their supports
    }
    SECTION("But not when nobody has said that they can go")
    {
        Sliced       sliced(mushroom(), with_supports);
        const size_t layers = count_layers(sliced.print);
        sliced.export_gcode();
        CHECK(count_layers(sliced.print) == layers);
    }
    SECTION("But not when a copy needs them again")
    {
        Sliced sliced(TriangleMesh(make_cube(10., 10., 10.)), [](DynamicPrintConfig &config) {
            config.set_key_value("print_sequence", new ConfigOptionEnum<PrintSequence>(PrintSequence::ByObject));
        });
        const size_t layers = count_layers(sliced.print);
        release_layers_of(&sliced.print);
        sliced.export_gcode();
        CHECK(layers > 40);
        CHECK(count_layers(sliced.print) == layers);
    }
}
