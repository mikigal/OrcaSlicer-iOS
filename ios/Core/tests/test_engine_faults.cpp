// Faults of the engine that only show now and then, and that we correct. Here they are provoked.
#include "support.hpp"

#include <libslic3r/BoundingBox.hpp>
#include <libslic3r/GCode/RetractWhenCrossingPerimeters.hpp>
#include <libslic3r/Layer.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/Print.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_test_macros.hpp>
#include <catch2/generators/catch_generators.hpp>
#include <tbb/task_arena.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <future>
#include <new>
#include <set>
#include <thread>

using namespace Slic3r;

TEST_CASE("What is left in the memory does not change where the printer retracts", "[slicing][faults]")
{
    Model        model;
    ModelObject *cube = model.add_object();
    cube->add_volume(make_cube(20., 20., 2.));
    cube->add_instance();
    Print print;
    print.apply(model, DynamicPrintConfig::full_print_config());
    print.process();
    const Layer      &layer = *print.objects().at(0)->layers().at(3);
    const BoundingBox box   = layer.lslices.at(0).contour.bounding_box();
    const Polyline    inside(box.center(), box.center() + Point::new_scale(3., 3.));
    const Polyline    across(box.center(), box.max + Point::new_scale(3., 3.));

    // The engine creates this object in new memory. The address of the layer can still be there from the slice before.
    alignas(RetractWhenCrossingPerimeters) unsigned char memory[sizeof(RetractWhenCrossingPerimeters)];
    const Layer *const                                   left = &layer;
    for (size_t at = 0; at + sizeof(left) <= sizeof(memory); at += sizeof(left))
        std::memcpy(memory + at, &left, sizeof(left));
    asm volatile("" : : "r"(memory) : "memory"); // or the compiler sees that nobody should read this
    auto *retract = new (memory) RetractWhenCrossingPerimeters;
    asm volatile("" : : "r"(memory) : "memory");
    CHECK(retract->travel_inside_internal_regions(layer, inside));
    CHECK(retract->travel_inside_internal_regions(layer, inside));
    CHECK_FALSE(retract->travel_inside_internal_regions(layer, across));
    retract->~RetractWhenCrossingPerimeters();
}

// Only tests something when it is the first slice of the process, so test.sh runs it alone first.
TEST_CASE("A slice does not wait for threads that do not come", "[slicing][faults][alone]")
{
    Engine  engine;
    Project project(engine, {model("20mm_cube.obj")});

    // Somebody else has work for all threads of the pool.
    std::atomic<bool> release{false}, released{false};
    const int         threads = tbb::this_task_arena::max_concurrency();
    std::atomic<int>  busy{0};
    tbb::task_arena   others(threads);
    for (int i = 0; i < threads; ++i)
        others.enqueue([&] {
            ++busy;
            while (!release)
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
            --busy;
        });
    std::thread limit([&] {
        for (int i = 0; i < 600 && !release; ++i)
            std::this_thread::sleep_for(std::chrono::milliseconds(100));
        released = !release.exchange(true);
    });
    while (busy < threads - 1)
        std::this_thread::sleep_for(std::chrono::milliseconds(1));

    Slice slice(project);
    CHECK(slice.wait() == SC_OK);
    release = true;
    limit.join();
    CHECK_FALSE(released); // it ended by itself
    while (busy > 0)
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
}

namespace {

// Two cubes in two filaments beside each other, so that the filament changes on every layer, and a prime tower. The engine
// cannot be stopped while it makes the tower, and one that never ends fills the memory, so this ends the process then.
struct Towered
{
    Towered(const char *vendor, const char *printer, const char *filament) : engine(nullptr)
    {
        REQUIRE(sc_vendor_install(engine.handle, vendor, engine.error.out()) == SC_OK);
        REQUIRE(engine.select(SC_PRESET_PRINTER, printer) == SC_OK);
        for (const int slot : {0, 1})
            REQUIRE(engine.select(SC_PRESET_FILAMENT, filament, slot) == SC_OK);
        REQUIRE(engine.set(SC_PRESET_PROCESS, "enable_prime_tower", "1") == SC_OK);
    }

    sc_status slice(double x, double y)
    {
        Project project(engine, {model("20mm_cube.obj"), model("20mm_cube.obj")});
        for (const int i : {0, 1})
            REQUIRE(project.place({{x + 25. * i, y, 0}, {0, 0, 0}, {1, 1, 1}}, size_t(i)) == SC_OK);
        REQUIRE(sc_project_filament_set(project.handle, project.objects()[1]["id"], 0, 1, engine.error.out()) == SC_OK);

        std::promise<void> ended;
        std::thread        limit([end = ended.get_future()] {
            if (end.wait_for(std::chrono::seconds(30)) == std::future_status::ready)
                return;
            std::fputs("The slice does not end.\n", stderr);
            std::abort();
        });
        Slice           slice(project);
        const sc_status status = slice.started == SC_OK ? slice.wait() : slice.started;
        ended.set_value();
        limit.join();
        if (status != SC_OK)
            return status;

        const sc_preview preview = slice.preview();
        layers                   = preview.layer_count;
        warnings                 = slice.summary()["warnings"];
        box                      = {};
        std::set<uint32_t> with_tower;
        for (size_t i = 0; i < preview.move_count; ++i) {
            const sc_preview_move &move = preview.moves[i];
            if (move.move != SC_MOVE_EXTRUDE || move.role != SC_ROLE_PRIME_TOWER)
                continue;
            with_tower.insert(move.layer);
            box.merge(Vec2d(move.x, move.y));
        }
        layers_with_tower = with_tower.size();
        return status;
    }

    Engine         engine;
    size_t         layers = 0, layers_with_tower = 0;
    BoundingBoxf   box; // of the tower
    nlohmann::json warnings;
};

} // namespace

TEST_CASE("A tower with ribs that purges little is not too narrow to print", "[slicing][faults][tower]")
{
    const std::string nozzle = GENERATE("3.00mm", "4.00mm");
    Towered           towered("FELIX Printers", ("FELIX Food Double " + nozzle + " nozzle").c_str(),
                              ("Food Medium Plastic Syringe @" + nozzle).c_str());
    const sc_status   status = towered.slice(100, 97.5);
    INFO(towered.engine.error.message());
    REQUIRE(status == SC_OK);
    CHECK(towered.warnings.empty()); // it does not touch the cubes
    CHECK(towered.layers_with_tower == towered.layers);
    INFO(towered.box.size().x() << " x " << towered.box.size().y());
    CHECK(towered.box.size().x() < 40);
    CHECK(towered.box.size().y() < 40);
}

// It gets as wide as it has to be. That can make it longer than the plate, which the engine tells.
static void check_narrow_towers(Towered &towered, double x, double y)
{
    for (const char *walls : {"rectangle", "cone", "rib"})
        for (const char *width : {"2", "3", "3.1"}) {
            REQUIRE(towered.engine.set(SC_PRESET_PROCESS, "wipe_tower_wall_type", walls) == SC_OK);
            REQUIRE(towered.engine.set(SC_PRESET_PROCESS, "prime_tower_width", width) == SC_OK);
            const sc_status   status  = towered.slice(x, y);
            const std::string message = status == SC_OK ? "" : towered.engine.error.message();
            INFO(width << " mm, " << walls << ": " << message);
            if (status == SC_OK)
                CHECK(towered.layers_with_tower == towered.layers);
            else
                CHECK(message.find("Prime tower is partially outside the printable area") != std::string::npos);
        }
}

TEST_CASE("A slice with a very narrow prime tower ends", "[slicing][faults][tower]")
{
    Towered towered("Voron", "Voron 2.4 300 0.8 nozzle", "Generic PLA @System");
    check_narrow_towers(towered, 125, 150);
}

TEST_CASE("A slice with a very narrow prime tower ends on a printer of Bambu Lab", "[slicing][faults][tower]")
{
    Towered towered("BBL", "Bambu Lab X1 Carbon 0.8 nozzle", "Bambu PLA Basic @BBL X1C 0.8 nozzle");
    check_narrow_towers(towered, 100, 100);
}
