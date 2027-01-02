// Replaces boost/config/user.hpp, the file Boost leaves to its users for their settings. Upstream's contains only comments.
// Boost's own sources and everything that includes its headers read it, so they always agree.

// Boost.Atomic waits with __ulock_wait2 and __ulock_wake, which are private system calls. App Store review can reject
// them. Without them Boost.Log waits with a mutex and a condition variable, and its "event" class has another layout.
#define BOOST_ATOMIC_NO_DARWIN_ULOCK
