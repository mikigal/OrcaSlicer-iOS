// What keeps the memory of a slice small. iOS ends an app that takes too much.
#include "support.hpp"

#include <libslic3r/Format/STL.hpp>
#include <libslic3r/GCode.hpp>
#include <libslic3r/GCode/GCodeProcessor.hpp>
#include <libslic3r/Layer.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/Print.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_test_macros.hpp>

#include <algorithm>

#include <malloc/malloc.h>

using namespace Slic3r;

namespace Slic3r {
void reserve_moves(std::vector<GCodeProcessorResult::MoveVertex> &moves, const Print *print);
void release_layers_of(const Print *print);
void release_layers(const Print &print, const std::vector<GCode::LayerToPrint> &layers, SeamPlacer &seams);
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

// Memory that the program has asked for and not freed. It does not depend on what the system does with the rest.
static size_t in_use()
{
    malloc_statistics_t statistics = {};
    ::malloc_zone_statistics(nullptr, &statistics);
    return statistics.size_in_use;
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
        Sliced plate(TriangleMesh(make_cube(90., 90., 1.)));
        check(plate);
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
                           !region->fill_expolygons.empty() || !region->fill_no_overlap_expolygons.empty() || !region->raw_slices.empty();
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

TEST_CASE("Released layers take no memory", "[slicing][memory]")
{
    Sliced sliced(mushroom(), [](DynamicPrintConfig &config) {
        config.set("enable_support", true);
        config.set("raft_layers", 3); // the seams are not counted from there
    });
    const PrintObject *object = sliced.print.objects().front();
    REQUIRE(object->layers().front()->id() == 3);
    SeamPlacer  seams;
    seams.init(sliced.print, [] {});
    const auto &places = seams.m_seam_per_object.at(object).layers;
    const auto  has_places = [](const PrintObjectSeamData::LayerSeams &layer) { return !layer.points.empty() && layer.points_tree; };
    REQUIRE(places.size() == object->layers().size());
    REQUIRE(std::all_of(places.begin(), places.end(), has_places));

    release_layers_of(&sliced.print);
    std::vector<GCode::LayerToPrint> layers(1);
    layers.front().object_layer = object->layers()[20];
    release_layers(sliced.print, layers, seams);
    for (size_t i = 0; i < places.size(); ++i)
        CHECK(has_places(places[i]) == (i != 20));

    // The paths are really gone, and not only out of the lists.
    size_t paths = 0;
    layers.clear();
    for (const Layer *layer : object->layers()) {
        for (LayerRegion *region : layer->regions()) {
            region->slices = region->fill_surfaces = {};
            region->raw_slices = region->fill_expolygons = region->fill_no_overlap_expolygons = {};
            for (const ExtrusionEntityCollection *collection : {&region->perimeters, &region->fills})
                for_each_extrusion_path(*collection, [&](const ExtrusionPath &) { ++paths; });
        }
        layers.emplace_back().object_layer = layer;
    }
    seams = {};
    const size_t before = in_use();
    release_layers(sliced.print, layers, seams);
    CHECK(paths > 400);
    CHECK(in_use() + paths * sizeof(ExtrusionPath) < before);
}

TEST_CASE("A slice gives back its layers while it writes the G-code", "[slicing][memory]")
{
    Engine            engine;
    TriangleMesh      cone(make_cone(40., 30.));
    const std::string file = (engine.folder.path / "cone.stl").string();
    REQUIRE(store_stl(file.c_str(), &cone, true));
    Project           project(engine, {file});

    // The core says when each layer begins. The memory for the moves is reserved before the first one.
    std::vector<double> megabytes;
    Slice               slice(project);
    {
        std::scoped_lock lock(slice.mutex);
        slice.on_progress = [&](int32_t percent) {
            if (percent == 80)
                megabytes.push_back(in_use() / 1e6);
        };
    }
    REQUIRE(slice.wait() == SC_OK);
    REQUIRE(megabytes.size() > 140);
    CHECK(megabytes[2] - megabytes.back() > 5.); // 9 MB less; it was 2 MB more when the layers stayed
}

TEST_CASE("Points are in the system's memory, except for many at once", "[memory]")
{
    const Points few(1000), many(100000);
    CHECK(::malloc_size(few.data()) >= few.size() * sizeof(Point));
    CHECK(::malloc_size(many.data()) == 0);
    CHECK(Points(few).data() != few.data());
}
