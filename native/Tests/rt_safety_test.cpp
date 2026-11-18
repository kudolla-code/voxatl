/* "The callback allocates nothing, locks nothing and opens nothing" as a test.

   An offline render cannot see this: a block that allocates still produces the
   right samples, and an allocation only bites when the malloc that serves it
   happens to take a lock another thread holds — which is why this defect
   crackles on some machines and never in a test that measures output.

   So the callback is run under supervision instead. Three things are
   interposed:

     - operator new/delete in every form the compiler can emit, including the
       over-aligned ones, plus malloc/calloc/realloc/free underneath — a
       juce::String's malloc counts as well as a C++ allocation;
     - pthread_mutex_lock/trylock, so a lock taken on the audio thread is
       recorded rather than merely suspected;
     - open/openat/fopen, so a file call from the callback is recorded.

   Each one records only when the calling thread is inside processBlock: a
   message-thread allocation while the callback runs is not the defect. The
   first calls after prepareToPlay are warm-up — a chain may build tables once —
   so the hooks are armed only afterwards.

   Every check but one drives a fixed parameter set. The last phase moves four
   of them from another thread while the callback runs — a fader, an automation
   lane, the editor's knob — because the smoothing path is what reads a value
   the audio thread does not own, and an allocation or a lock there would only
   show up under a write. It also requires the moves to reach the chain: a sweep
   that never arrived would be as vacuous as hooks that never fired.

   A last phase re-prepares the same live instance at every rate (44.1 to 192 kHz)
   and block size (1 to 1024 frames) a host hands over, with the supervision armed
   throughout: a rate rebuilds the resampler and every time constant from the rate,
   and a one-frame block is where an "at least a grain" assumption would surface as
   work done inside the callback.

   What this cannot see, so a green run is not read as more than it is: the
   aligned allocation entry points called directly from C (posix_memalign,
   aligned_alloc), anything that waits without a pthread mutex (os_unfair_lock,
   dispatch_sync, a condition variable), and file calls other than the three
   above (opendir, stat). None is reachable from this chain's callback today.

   Exit status is non-zero if anything was recorded, with each call site named,
   so it can gate a build. `--selftest` proves every hook records by calling each
   one on purpose, so green means the supervision works and not that it was
   never reached. */

#include "TestGuiLayer.h"
#include "../Source/PluginProcessor.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cxxabi.h>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <fcntl.h>
#include <malloc/malloc.h>
#include <new>
#include <pthread.h>
#include <thread>

namespace {

enum Kind { kAlloc = 0, kRelease, kLock, kFile, kKindCount };

constexpr int kMaxEvents = 96;

struct Event {
    int kind;
    const void* caller;
    size_t size;
    char what[72];
};

Event g_events[kMaxEvents];
std::atomic<int> g_eventCount { 0 };
/* The list is capped; the totals are not, so the summary is the real count. */
std::atomic<int> g_perKind[kKindCount];
std::atomic<bool> g_armed { false };

/* Only a call made while this thread is inside processBlock counts. */
thread_local int t_callbackDepth = 0;
/* The recorder itself must not be recorded (a symbol lookup may allocate). */
thread_local int t_recording = 0;
/* new forwards to malloc; count a new once, not twice. */
thread_local int t_inNew = 0;
/* dlsym can call malloc while the libc pointers are still being resolved. */
thread_local int t_resolving = 0;

void record(int kind, size_t size, const char* what, const void* caller) {
    if (! g_armed.load(std::memory_order_relaxed)) return;
    if (t_callbackDepth == 0) return;
    if (t_recording != 0) return;
    /* An allocation made by dlsym while it resolves a slot belongs to the
       resolver, not to the callback that happened to trigger the first call. */
    if (t_resolving != 0) return;
    t_recording = 1;
    const int i = g_eventCount.fetch_add(1, std::memory_order_relaxed);
    g_perKind[kind].fetch_add(1, std::memory_order_relaxed);
    if (i < kMaxEvents) {
        g_events[i].kind = kind;
        g_events[i].caller = caller;
        g_events[i].size = size;
        std::memset(g_events[i].what, 0, sizeof g_events[i].what);
        if (what != nullptr) std::strncpy(g_events[i].what, what, sizeof g_events[i].what - 1);
    }
    t_recording = 0;
}

/* ---- the allocator ------------------------------------------------------ */

void* (*g_malloc)(size_t) = nullptr;
void* (*g_calloc)(size_t, size_t) = nullptr;
void* (*g_realloc)(void*, size_t) = nullptr;
void (*g_free)(void*) = nullptr;

/* Until the libc pointers are resolved — and if dlsym itself needs memory while
   it is resolving them — the default zone is the allocator, which needs no
   resolution and cannot recurse through these hooks. */
void* zoneMalloc(size_t n) { return malloc_zone_malloc(malloc_default_zone(), n); }
void* zoneCalloc(size_t n, size_t size) { return malloc_zone_calloc(malloc_default_zone(), n, size); }
void* zoneRealloc(void* p, size_t n) { return malloc_zone_realloc(malloc_default_zone(), p, n); }
void zoneFree(void* p) { if (p != nullptr) malloc_zone_free(malloc_default_zone(), p); }

/* The C++ operator forms are interposed explicitly as well, so the report says
   `operator new` rather than only `malloc`: the same call means different
   things to whoever has to fix it, and the address reported is the allocation
   site rather than the middle of libc++'s forwarding wrapper. The caller is
   passed in from the operator's own frame for that reason. */
void* allocate(std::size_t size, const void* caller, const char* what) {
    t_inNew = 1;
    void* p = std::malloc(size);
    t_inNew = 0;
    record(kAlloc, size, what, caller);
    if (p == nullptr) throw std::bad_alloc();
    return p;
}
void* allocateAligned(std::size_t size, std::size_t align, const void* caller) {
    void* p = nullptr;
    if (posix_memalign(&p, align < sizeof(void*) ? sizeof(void*) : align, size) != 0) p = nullptr;
    record(kAlloc, size, "operator new (over-aligned)", caller);
    if (p == nullptr) throw std::bad_alloc();
    return p;
}
void release(void* p, const void* caller, const char* what) {
    t_inNew = 1;
    std::free(p);
    t_inNew = 0;
    record(kRelease, 0, what, caller);
}

/* ---- libc functions the callback must not call -------------------------- */

int (*g_mutexLock)(pthread_mutex_t*) = nullptr;
int (*g_mutexTryLock)(pthread_mutex_t*) = nullptr;
int (*g_open)(const char*, int, ...) = nullptr;
int (*g_openat)(int, const char*, int, ...) = nullptr;
FILE* (*g_fopen)(const char*, const char*) = nullptr;

template <typename Fn>
void resolve(Fn& slot, const char* name) {
    if (slot != nullptr) return;
    if (t_resolving != 0) return;
    t_resolving = 1;
    slot = reinterpret_cast<Fn>(dlsym(RTLD_NEXT, name));
    t_resolving = 0;
}

void installHooks() {
    resolve(g_malloc, "malloc");
    resolve(g_calloc, "calloc");
    resolve(g_realloc, "realloc");
    resolve(g_free, "free");
    resolve(g_mutexLock, "pthread_mutex_lock");
    resolve(g_mutexTryLock, "pthread_mutex_trylock");
    resolve(g_open, "open");
    resolve(g_openat, "openat");
    resolve(g_fopen, "fopen");
}

} // namespace

/* C++ linkage: these are the replaceable global forms, not C symbols.

   Every form gets its own definition, including the nothrow and sized ones that
   the standard would forward to the plain forms: forwarding would still be
   counted, but the frame it was counted in would be libc++'s wrapper, and the
   report would name the wrapper instead of the line in the callback that
   allocated. The over-aligned forms are here because their defaults do not go
   through the plain ones at all — without them an over-aligned allocation in
   the callback would be invisible.

   None of them may be inlined. `__builtin_return_address(0)` folded into a
   caller reports that caller's own return address, and this is not a theory:
   without NOINLINE, a deliberate allocation inside the callback was reported as
   `start+0x775` — the C runtime frame that entered main — for every one of them. */
#define NOINLINE __attribute__((noinline))

NOINLINE void* operator new(std::size_t size) {
    return allocate(size, __builtin_return_address(0), "operator new");
}
NOINLINE void* operator new[](std::size_t size) {
    return allocate(size, __builtin_return_address(0), "operator new[]");
}
NOINLINE void* operator new(std::size_t size, const std::nothrow_t&) noexcept {
    return allocate(size, __builtin_return_address(0), "operator new (nothrow)");
}
NOINLINE void* operator new[](std::size_t size, const std::nothrow_t&) noexcept {
    return allocate(size, __builtin_return_address(0), "operator new[] (nothrow)");
}
NOINLINE void* operator new(std::size_t size, std::align_val_t a) {
    return allocateAligned(size, std::size_t(a), __builtin_return_address(0));
}
NOINLINE void* operator new[](std::size_t size, std::align_val_t a) {
    return allocateAligned(size, std::size_t(a), __builtin_return_address(0));
}
NOINLINE void operator delete(void* p) noexcept {
    release(p, __builtin_return_address(0), "operator delete");
}
NOINLINE void operator delete[](void* p) noexcept {
    release(p, __builtin_return_address(0), "operator delete[]");
}
NOINLINE void operator delete(void* p, std::size_t) noexcept {
    release(p, __builtin_return_address(0), "operator delete (sized)");
}
NOINLINE void operator delete[](void* p, std::size_t) noexcept {
    release(p, __builtin_return_address(0), "operator delete[] (sized)");
}
NOINLINE void operator delete(void* p, std::align_val_t) noexcept {
    release(p, __builtin_return_address(0), "operator delete (over-aligned)");
}
NOINLINE void operator delete[](void* p, std::align_val_t) noexcept {
    release(p, __builtin_return_address(0), "operator delete[] (over-aligned)");
}

/* Same rule as the C++ forms above: an interposed function that gets inlined
   reports its caller's return address, not its own call site. These are called
   from outside this file in the real run, but the self-test calls them from
   inside it, and a report should not depend on which. */
extern "C" {

NOINLINE void* malloc(size_t size) {
    /* operator new counts its own call; the malloc under it is the same event. */
    if (t_inNew == 0) record(kAlloc, size, "malloc", __builtin_return_address(0));
    if (g_malloc == nullptr) resolve(g_malloc, "malloc");
    return g_malloc != nullptr ? g_malloc(size) : zoneMalloc(size);
}

NOINLINE void* calloc(size_t n, size_t size) {
    if (t_inNew == 0) record(kAlloc, n * size, "calloc", __builtin_return_address(0));
    if (g_calloc == nullptr) resolve(g_calloc, "calloc");
    return g_calloc != nullptr ? g_calloc(n, size) : zoneCalloc(n, size);
}

NOINLINE void* realloc(void* p, size_t size) {
    if (t_inNew == 0) record(kAlloc, size, "realloc", __builtin_return_address(0));
    if (g_realloc == nullptr) resolve(g_realloc, "realloc");
    return g_realloc != nullptr ? g_realloc(p, size) : zoneRealloc(p, size);
}

NOINLINE void free(void* p) {
    if (t_inNew == 0) record(kRelease, 0, "free", __builtin_return_address(0));
    if (g_free == nullptr) resolve(g_free, "free");
    if (g_free != nullptr) g_free(p); else zoneFree(p);
}

/* A lock is recorded before it is taken, because waiting is the defect: a
   callback that never comes back would otherwise leave unrecorded the very call
   it died in. A trylock is recorded only when it succeeds — one that finds the
   mutex held returns immediately, waits for nothing, and would be a false
   alarm. */
NOINLINE int pthread_mutex_lock(pthread_mutex_t* m) {
    record(kLock, 0, "pthread_mutex_lock", __builtin_return_address(0));
    if (g_mutexLock == nullptr) resolve(g_mutexLock, "pthread_mutex_lock");
    return g_mutexLock != nullptr ? g_mutexLock(m) : 0;
}

NOINLINE int pthread_mutex_trylock(pthread_mutex_t* m) {
    if (g_mutexTryLock == nullptr) resolve(g_mutexTryLock, "pthread_mutex_trylock");
    const int rc = g_mutexTryLock != nullptr ? g_mutexTryLock(m) : 0;
    if (rc == 0) record(kLock, 0, "pthread_mutex_trylock", __builtin_return_address(0));
    return rc;
}

NOINLINE int open(const char* path, int flags, ...) {
    mode_t mode = 0;
    if ((flags & O_CREAT) != 0) {
        va_list args;
        va_start(args, flags);
        mode = (mode_t) va_arg(args, int);
        va_end(args);
    }
    record(kFile, 0, path != nullptr ? path : "(null)", __builtin_return_address(0));
    if (g_open == nullptr) resolve(g_open, "open");
    return g_open != nullptr ? g_open(path, flags, mode) : -1;
}

NOINLINE int openat(int dirfd, const char* path, int flags, ...) {
    mode_t mode = 0;
    if ((flags & O_CREAT) != 0) {
        va_list args;
        va_start(args, flags);
        mode = (mode_t) va_arg(args, int);
        va_end(args);
    }
    record(kFile, 0, path != nullptr ? path : "(null)", __builtin_return_address(0));
    if (g_openat == nullptr) resolve(g_openat, "openat");
    return g_openat != nullptr ? g_openat(dirfd, path, flags, mode) : -1;
}

NOINLINE FILE* fopen(const char* path, const char* mode) {
    record(kFile, 0, path != nullptr ? path : "(null)", __builtin_return_address(0));
    if (g_fopen == nullptr) resolve(g_fopen, "fopen");
    return g_fopen != nullptr ? g_fopen(path, mode) : nullptr;
}

} // extern "C"

namespace {

const char* kindName(int kind) {
    switch (kind) {
        case kAlloc:   return "allocation";
        case kRelease: return "release";
        case kLock:    return "lock";
        case kFile:    return "file call";
        default:       return "?";
    }
}

/* The report is read by whoever has to fix it, so the names are demangled: an
   address is cheaper to print and useless to act on. */
void nameCaller(const void* address, char* out, size_t size) {
    Dl_info info;
    if (dladdr(address, &info) == 0 || info.dli_sname == nullptr) {
        std::snprintf(out, size, "%p", address);
        return;
    }
    int status = 0;
    char* demangled = abi::__cxa_demangle(info.dli_sname, nullptr, nullptr, &status);
    const char* name = (status == 0 && demangled != nullptr) ? demangled : info.dli_sname;
    std::snprintf(out, size, "%s+0x%lx", name,
                  (unsigned long) ((const char*) address - (const char*) info.dli_saddr));
    std::free(demangled);
}

} // namespace

/* A green run has to mean the hooks work, not that they were never reached, so
   this calls every interposed function on purpose — both allocator paths, both
   lock paths, a file open — once inside a callback and once outside, and
   requires the first to be recorded and the second not to be.

   The pointers are parked in a volatile sink before they are freed: the compiler
   may delete a new-expression it can prove is unobserved, and it did — an
   earlier version of this test "proved" the operator hooks by allocating objects
   nothing could see, and the compiler removed them, leaving the self-test green
   on the malloc path alone. */
volatile void* g_escape = nullptr;

int harnessSelfTest() {
    const int before = g_eventCount.load();
    g_armed.store(true);
    t_callbackDepth = 1;
    void* p = std::malloc(64);
    std::free(p);
    int* fresh = new int(7);
    g_escape = fresh;
    delete fresh;
    struct alignas(64) Wide { char bytes[64]; };
    Wide* wide = new Wide();
    g_escape = wide;
    delete wide;
    g_escape = nullptr;
    if (FILE* f = std::fopen("/dev/null", "rb")) std::fclose(f);
    pthread_mutex_t held = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&held);
    pthread_mutex_t spare = PTHREAD_MUTEX_INITIALIZER;
    const int took = pthread_mutex_trylock(&spare);
    if (took == 0) pthread_mutex_unlock(&spare);
    /* A hook that recorded the call but forwarded nothing would hide every real
       lock in the callback, so the lock has to be a lock: a second attempt from
       this thread must fail with EBUSY. That attempt is also the false alarm a
       trylock must not raise, so it must not be counted either. */
    const int busy = pthread_mutex_trylock(&held);
    pthread_mutex_unlock(&held);
    t_callbackDepth = 0;
    const int inside = g_eventCount.load() - before;

    const int beforeOutside = g_eventCount.load();
    void* q = std::malloc(64);
    std::free(q);
    int* outsideNew = new int(1);
    g_escape = outsideNew;
    delete outsideNew;
    g_escape = nullptr;
    if (FILE* f = std::fopen("/dev/null", "rb")) std::fclose(f);
    const int outside = g_eventCount.load() - beforeOutside;
    g_armed.store(false);

    int seen[kKindCount] = {};
    bool aligned = false, tryTaken = false;
    for (int i = 0; i < std::min(inside, kMaxEvents); ++i) {
        ++seen[g_events[i].kind];
        if (std::strcmp(g_events[i].what, "operator new (over-aligned)") == 0) aligned = true;
        if (std::strcmp(g_events[i].what, "pthread_mutex_trylock") == 0) tryTaken = true;
    }

    const bool everyKind = seen[kAlloc] > 0 && seen[kRelease] > 0 && seen[kLock] > 0
                           && seen[kFile] > 0;
    std::printf("%s  every hook records inside a callback (%d events: %d allocation, %d release, "
                "%d lock, %d file)\n",
                everyKind ? "ok  " : "FAIL", inside, seen[kAlloc], seen[kRelease], seen[kLock],
                seen[kFile]);
    std::printf("%s  including an over-aligned allocation and a trylock that took the lock (%s, %s)\n",
                aligned && tryTaken ? "ok  " : "FAIL", aligned ? "yes" : "no",
                tryTaken ? "yes" : "no");
    std::printf("%s  and record nothing outside one (%d events)\n",
                outside == 0 ? "ok  " : "FAIL", outside);
    std::printf("%s  the mutex hook really takes the lock (second lock: %s)\n",
                busy != 0 ? "ok  " : "FAIL", busy != 0 ? "refused, as it must be" : "acquired twice");
    return everyKind && aligned && tryTaken && outside == 0 && busy != 0 ? 0 : 1;
}

int main(int argc, char** argv) {
    TestGuiLayer gui;   // no GUI layer without a window server (TestGuiLayer.h)
    installHooks();     // resolved and installed before anything is recorded

    if (argc > 1 && std::strcmp(argv[1], "--selftest") == 0) return harnessSelfTest();

    VoxAtlAudioProcessor proc;
    proc.prepareToPlay(48000.0, 512);

    constexpr int blockSize = 512;
    juce::AudioBuffer<float> stereo(2, blockSize);
    juce::AudioBuffer<float> mono(1, blockSize);
    juce::MidiBuffer midi;
    for (int i = 0; i < blockSize; ++i) {
        const float v = 0.2f * float(std::sin(2.0 * 3.14159265358979 * 220.0 * i / 48000.0));
        stereo.setSample(0, i, v);
        stereo.setSample(1, i, v);
    }
    mono.copyFrom(0, 0, stereo, 0, 0, blockSize);

    /* Warm-up: a chain is entitled to build its tables on the first blocks.
       prepareToPlay sizes the buffers; nothing here is what the test is about. */
    for (int i = 0; i < 8; ++i) {
        proc.processBlock(stereo, midi);
        proc.processBlock(mono, midi);
    }

    constexpr int blocks = 128;        // a fixed parameter set
    constexpr int sweptBlocks = 256;   // with another thread moving four of them

    auto* mixParam = proc.state().getParameter("mix");
    auto* outGainParam = proc.state().getParameter("outGain");
    auto* thrParam = proc.state().getParameter("bands.3.thr");
    auto* xfParam = proc.state().getParameter("xf.1");
    std::atomic<bool> stopSweep {false};
    std::atomic<int> sweepMoves {0};

    g_eventCount.store(0);
    g_armed.store(true);
    for (int i = 0; i < blocks; ++i) {
        t_callbackDepth = 1;
        proc.processBlock(stereo, midi);
        proc.processBlock(mono, midi);
        t_callbackDepth = 0;
    }

    /* The host does not hand over a fixed set: a fader, an automation lane or
       the editor's knob moves a value while the callback reads it. A ramp on
       both sides, because the ramp is what the smoothing slides along. */
    std::thread mover([&] {
        int i = 0;
        while (! stopSweep.load(std::memory_order_relaxed)) {
            const float v = 0.5f + 0.4f * float(std::sin(2.0 * 3.14159265358979 * double(i % 512) / 512.0));
            for (auto* p : { mixParam, outGainParam, thrParam, xfParam }) {
                if (p == nullptr) continue;
                p->setValueNotifyingHost(v);
                sweepMoves.fetch_add(1, std::memory_order_relaxed);
            }
            ++i;
        }
    });

    /* The moves have to be visible in what leaves the chain, or this phase says
       nothing: a block peak that never moves is a sweep that never arrived. */
    float sweptLo = 1.0e9f, sweptHi = 0.0f;
    for (int i = 0; i < sweptBlocks; ++i) {
        t_callbackDepth = 1;
        proc.processBlock(stereo, midi);
        proc.processBlock(mono, midi);
        t_callbackDepth = 0;
        float blockPeak = 0.0f;
        for (int ch = 0; ch < stereo.getNumChannels(); ++ch)
            for (int s = 0; s < blockSize; ++s)
                blockPeak = std::max(blockPeak, std::fabs(stereo.getSample(ch, s)));
        sweptLo = std::min(sweptLo, blockPeak);
        sweptHi = std::max(sweptHi, blockPeak);
    }
    stopSweep.store(true);
    mover.join();
    g_armed.store(false);

    /* ---- the same callback at every rate and block size a host hands over ----
       Everything above runs at 48 kHz in 512-frame blocks. A rate change rebuilds
       the resampler and every time constant from the rate, and a block of one frame
       is where anything assuming "at least a grain" of input would show up as work
       done inside the callback. One live instance is re-prepared at each setting in
       turn — what a session does when its interface or buffer size changes — and
       the supervision is armed for every block after the warm-up. */
    const double rates[] = {44100.0, 48000.0, 88200.0, 96000.0, 176400.0, 192000.0};
    const int strides[] = {1, 2, 3, 7, 16, 64, 128, 256, 512, 1024};
    int matrixBlocks = 0;
    for (double rate : rates) {
        int eventsAtRate = 0, rough = 0, silent = 0, firstBad = 0;
        double quietest = 1.0;
        for (int block : strides) {
            proc.setPlayConfigDetails(2, 2, rate, block);
            proc.prepareToPlay(rate, block);
            juce::AudioBuffer<float> buf(2, block);
            juce::MidiBuffer m;
            double phase = 0.0;
            const double inc = 2.0 * juce::MathConstants<double>::pi * 220.0 / rate;
            auto fill = [&] {
                for (int i = 0; i < block; ++i) {
                    const float v = 0.2f * float(std::sin(phase));
                    phase += inc;
                    buf.setSample(0, i, v);
                    buf.setSample(1, i, v);
                }
            };
            /* Warm-up, as above: a chain may build its tables on the first blocks. */
            for (int b = 0; b < 8; ++b) {
                fill();
                t_callbackDepth = 1;
                proc.processBlock(buf, m);
                t_callbackDepth = 0;
            }
            const int eventsBefore = g_eventCount.load();
            g_armed.store(true);
            float peak = 0.0f;
            bool finite = true;
            /* Past the reported latency and then far enough for the shifter to
               fill, so the peak is the tone rather than its ramp: below the latency
               a one-frame block is silence, not a fault, and eight frames past it is
               still a ramp. A tenth of a second is plenty and costs one block. */
            const int past = (proc.getLatencySamples() + rate / 10) / block + 8;
            for (int b = 0; b < past; ++b) {
                fill();
                t_callbackDepth = 1;
                proc.processBlock(buf, m);
                t_callbackDepth = 0;
                for (int i = 0; i < block; ++i) {
                    const float v = buf.getSample(0, i);
                    if (! std::isfinite(v)) finite = false;
                    peak = std::max(peak, std::fabs(v));
                }
            }
            g_armed.store(false);
            matrixBlocks += past;
            eventsAtRate += g_eventCount.load() - eventsBefore;
            if (eventsAtRate != 0 || ! finite || peak < 1.0e-3f) {
                if (firstBad == 0) firstBad = block;
                if (! finite) ++rough;
                if (peak < 1.0e-3f) ++silent;
            }
            quietest = std::min(quietest, double(peak));
        }
        const bool clean = eventsAtRate == 0 && rough == 0 && silent == 0;
        std::printf("%s  %d Hz in blocks 1..1024 on a re-prepared instance: no allocation, lock or "
                    "file call from the callback, finite and audible (quietest peak %.3f, first bad "
                    "block size %d, %d call(s))\n",
                    clean ? "ok  " : "FAIL", int(rate), quietest, firstBad, eventsAtRate);
    }

    const int runBlocks = (blocks + sweptBlocks) * 2 + matrixBlocks;

    const int total = g_eventCount.load();

    /* The callback ran: a silent buffer would mean the hooks measured nothing. */
    float peak = 0.0f;
    for (int ch = 0; ch < stereo.getNumChannels(); ++ch)
        for (int i = 0; i < blockSize; ++i) peak = std::max(peak, std::fabs(stereo.getSample(ch, i)));
    const bool ran = peak > 0.0f;
    std::printf("%s  the callback ran (%d blocks, %d of them while a host thread moved parameters; peak %.3f)\n",
                ran ? "ok  " : "FAIL", runBlocks, sweptBlocks * 2, (double) peak);

    const bool swept = sweepMoves.load() > 0 && sweptHi > sweptLo * 1.5f;
    std::printf("%s  and the moves reached the chain (%d setValueNotifyingHost calls; block peak %.3f to %.3f)\n",
                swept ? "ok  " : "FAIL", sweepMoves.load(), (double) sweptLo, (double) sweptHi);

    int perKind[kKindCount] = {};
    for (int k = 0; k < kKindCount; ++k) perKind[k] = g_perKind[k].load();

    if (total == 0) {
        std::printf("ok    no allocation, lock or file call was made from processBlock\n");
        return ran && swept ? 0 : 1;
    }

    std::printf("FAIL  processBlock is not real-time safe: %d call(s) from the audio thread\n", total);
    for (int i = 0; i < std::min(total, kMaxEvents); ++i) {
        const Event& e = g_events[i];
        char caller[192];
        nameCaller(e.caller, caller, sizeof caller);
        if (e.kind == kAlloc)
            std::printf("  %2d  %-11s %-7zu %-44s %s\n", i + 1, kindName(e.kind), e.size, caller, e.what);
        else
            std::printf("  %2d  %-11s %-7s %-44s %s\n", i + 1, kindName(e.kind), "-", caller, e.what);
    }
    if (total > kMaxEvents) std::printf("  ... %d more not listed\n", total - kMaxEvents);
    std::printf("  %d allocation(s), %d release(s), %d lock(s), %d file call(s) in %d blocks\n",
                perKind[kAlloc], perKind[kRelease], perKind[kLock], perKind[kFile], runBlocks);
    std::printf("  each of these can wait behind another thread in a host, which is heard as a\n"
                "  dropout on the machines where it does\n");
    return 1;
}
