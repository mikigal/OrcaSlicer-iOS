// The engine keeps its points, and so all paths and outlines, in the memory of TBB. That hardly gives anything back: after
// the walls and the infill of a print it held twice what was in use, and it kept that until the app was closed. So here
// they are in the system's memory, except for the large ones, which TBB returns at once and the system does not. Clipper's
// nodes, for which upstream says that TBB is much faster, stay where they were.
#pragma once

#define scalable_allocator scalable_allocator_of_tbb
#include_next <oneapi/tbb/scalable_allocator.h>
#undef scalable_allocator

#include <cstdlib>
#include <new>
#include <type_traits>

namespace tbb {

template<typename T> class scalable_allocator
{
public:
    using value_type                             = T;
    using propagate_on_container_move_assignment = std::true_type;
    using is_always_equal                        = std::true_type;

    scalable_allocator() = default;
    template<typename U> scalable_allocator(const scalable_allocator<U> &) noexcept {}

    T *allocate(size_t count)
    {
        static_assert(alignof(T) <= alignof(std::max_align_t));
        if (void *memory = is_large(count) ? scalable_malloc(count * sizeof(T)) : std::malloc(count * sizeof(T)))
            return static_cast<T *>(memory);
        throw std::bad_alloc();
    }
    void deallocate(T *memory, size_t count) noexcept
    {
        if (is_large(count))
            scalable_free(memory);
        else
            std::free(memory);
    }

private:
    static constexpr bool is_large(size_t count) { return count * sizeof(T) >= 256 * 1024; }
};

template<typename T, typename U> bool operator==(const scalable_allocator<T> &, const scalable_allocator<U> &) noexcept { return true; }
template<typename T, typename U> bool operator!=(const scalable_allocator<T> &, const scalable_allocator<U> &) noexcept { return false; }

} // namespace tbb
