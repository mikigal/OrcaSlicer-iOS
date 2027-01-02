// Faults of the engine that only show now and then, and that we correct. Here they are provoked.
#include "support.hpp"

#include <libslic3r/GCode/RetractWhenCrossingPerimeters.hpp>
#include <libslic3r/Layer.hpp>
#include <libslic3r/Model.hpp>
#include <libslic3r/Print.hpp>
#include <libslic3r/TriangleMesh.hpp>

#include <catch2/catch_test_macros.hpp>
#include <tbb/task_arena.h>

#include <atomic>
#include <chrono>
#include <cstring>
#include <new>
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
