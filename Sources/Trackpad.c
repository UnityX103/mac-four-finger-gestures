// MultitouchSupport ABI reference: artginzburg/MiddleClick,
// MoreTouch/Sources/MultitouchSupport/MultitouchSupport.h.
// Read-only callbacks. Each connected trackpad has its own gesture state.
#include "Trackpad.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <assert.h>
#include <dlfcn.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

typedef struct { float x, y; } TouchPoint;
typedef struct { TouchPoint position, velocity; } TouchVector;
typedef struct {
    int frame;
    double timestamp;
    int identifier, stage, fingerID, handID;
    TouchVector normalizedVector;
    float total, pressure, angle, majorAxis, minorAxis;
    TouchVector absoluteVector;
    int unknown14, unknown15;
    float density;
} Contact;
typedef void *Device;

enum { fingers = 4, maxDevices = 16, unattachedRetryLimit = 4 };
typedef struct {
    bool tracking, finished;
    int ids[fingers];
    double began;
    TouchPoint origin;
} Gesture;
typedef struct {
    Gesture three, four;
    int peak_count;
    bool three_pending;
} SwipeSequence;
typedef struct {
    Device device;
    SwipeSequence swipes;
    int contact_count;
    int completed_peak;
    uint64_t completed_at;
} DeviceState;
typedef struct {
    uint64_t ids[maxDevices];
    size_t count;
} ServiceSnapshot;
typedef struct {
    ServiceSnapshot started_iokit;
    ServiceSnapshot last_started_iokit;
    ServiceSnapshot attached_services;
    bool has_attached_services;
    int unattached_retries;
} TopologyState;
static DeviceState devices[maxDevices];
typedef void (*FrameCallback)(Device, Contact *, int, double, int);
static void (*unregister_frame)(Device, FrameCallback);
static void (*stop_device)(Device);
static bool (*is_device_running)(Device);
static io_service_t (*device_service)(Device);
static CFArrayRef device_list;
static CFIndex device_count;
static TrackpadObserver frame_observer;
static uint64_t observer_generation;
static TopologyState topology;
static IONotificationPortRef notify_port;
static io_iterator_t matched_iterator;
static io_iterator_t terminated_iterator;
static TrackpadTopologyObserver topology_observer;
static pthread_mutex_t frame_lock = PTHREAD_MUTEX_INITIALIZER;

static void snapshot_insert(ServiceSnapshot *snapshot, uint64_t id) {
    if (id == 0 || snapshot->count >= maxDevices) return;
    for (size_t i = 0; i < snapshot->count; i++) {
        if (snapshot->ids[i] == id) return;
    }
    size_t i = snapshot->count++;
    while (i > 0 && snapshot->ids[i - 1] > id) {
        snapshot->ids[i] = snapshot->ids[i - 1];
        i--;
    }
    snapshot->ids[i] = id;
}

static bool snapshots_equal(const ServiceSnapshot *a, const ServiceSnapshot *b) {
    if (a->count != b->count) return false;
    for (size_t i = 0; i < a->count; i++) {
        if (a->ids[i] != b->ids[i]) return false;
    }
    return true;
}

static bool has_unattached_service(const ServiceSnapshot *live, const ServiceSnapshot *attached) {
    for (size_t i = 0; i < live->count; i++) {
        bool found = false;
        for (size_t j = 0; j < attached->count; j++) {
            if (live->ids[i] == attached->ids[j]) {
                found = true;
                break;
            }
        }
        if (!found) return true;
    }
    return false;
}

static void topology_on_start(
    TopologyState *state,
    const ServiceSnapshot *iokit,
    const ServiceSnapshot *attached,
    bool has_attached
) {
    if (!snapshots_equal(&state->last_started_iokit, iokit)) {
        state->last_started_iokit = *iokit;
        state->unattached_retries = unattachedRetryLimit;
    }
    state->started_iokit = *iokit;
    state->attached_services = *attached;
    state->has_attached_services = has_attached;
}

static bool should_reconnect(
    bool has_devices,
    bool all_running,
    const ServiceSnapshot *current_iokit,
    TopologyState *state
) {
    if (!has_devices) return true;
    if (!all_running) return true;
    if (!snapshots_equal(&state->started_iokit, current_iokit)) return true;
    if (state->has_attached_services &&
        has_unattached_service(current_iokit, &state->attached_services) &&
        state->unattached_retries > 0) {
        state->unattached_retries--;
        return true;
    }
    return false;
}

static ServiceSnapshot snapshot_iokit_services(void) {
    ServiceSnapshot snapshot = {0};
    CFMutableDictionaryRef matching = IOServiceMatching("AppleMultitouchDevice");
    if (!matching) return snapshot;
    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) != KERN_SUCCESS) {
        return snapshot;
    }
    io_service_t service;
    while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        uint64_t entry_id = 0;
        if (IORegistryEntryGetRegistryEntryID(service, &entry_id) == KERN_SUCCESS) {
            snapshot_insert(&snapshot, entry_id);
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(iterator);
    return snapshot;
}

static bool swipe_down(Gesture *gesture, const Contact *contacts, int count, int target, double now) {
    if (count > target || (gesture->tracking && count < target)) gesture->finished = true;
    if (count != target || gesture->finished) return false;

    TouchPoint center = {0};
    for (int i = 0; i < target; i++) {
        center.x += contacts[i].normalizedVector.position.x / target;
        center.y += contacts[i].normalizedVector.position.y / target;
    }
    if (!gesture->tracking) {
        gesture->tracking = true;
        gesture->began = now;
        gesture->origin = center;
        for (int i = 0; i < target; i++) gesture->ids[i] = contacts[i].identifier;
        return false;
    }

    for (int i = 0; i < target; i++) {
        bool found = false;
        for (int j = 0; j < target; j++) {
            if (gesture->ids[i] == contacts[j].identifier) found = true;
        }
        if (!found) {
            gesture->finished = true;
            return false;
        }
    }
    double dx = center.x - gesture->origin.x;
    double dy = center.y - gesture->origin.y;
    double elapsed = now - gesture->began;
    if (dy > 0.04 || fabs(dx) > 0.08 || elapsed > 0.9) {
        gesture->finished = true;
        return false;
    }
    if (dy > -0.12 || elapsed < 0.04) return false;

    gesture->finished = true;
    return true;
}

static int update(SwipeSequence *swipes, const Contact *contacts, int count, double now) {
    if (count == 0) {
        int action = swipes->peak_count == 3 && swipes->three_pending ? 3 : 0;
        *swipes = (SwipeSequence){0};
        return action;
    }
    if (count > swipes->peak_count) swipes->peak_count = count;
    if (swipe_down(&swipes->three, contacts, count, 3, now)) swipes->three_pending = true;
    return swipe_down(&swipes->four, contacts, count, 4, now) ? 4 : 0;
}

static int update_device(DeviceState *device, const Contact *contacts, int count, double now) {
    if (count == 0 && device->swipes.peak_count >= 2) {
        device->completed_peak = device->swipes.peak_count;
        device->completed_at = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    }
    return update(&device->swipes, contacts, count, now);
}

static TrackpadScrollContacts scroll_contacts(const DeviceState *list, CFIndex count, uint64_t now) {
    // Quartz can deliver the last direct event or start momentum after the zero-contact frame.
    const uint64_t release_grace = 100 * NSEC_PER_MSEC;
    TrackpadScrollContacts contacts = {0};
    uint64_t latest_release = 0;
    for (CFIndex i = 0; i < count; i++) {
        const DeviceState *device = &list[i];
        if (device->swipes.peak_count > contacts.active_peak) {
            contacts.active_peak = device->swipes.peak_count;
        }
        if (device->completed_at > latest_release && now - device->completed_at <= release_grace) {
            latest_release = device->completed_at;
            contacts.recent_peak = device->completed_peak;
        }
    }
    return contacts;
}

TrackpadScrollContacts trackpad_scroll_contacts(void) {
    pthread_mutex_lock(&frame_lock);
    TrackpadScrollContacts contacts = scroll_contacts(devices, device_count, clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
    pthread_mutex_unlock(&frame_lock);
    return contacts;
}

static void frame(Device device, Contact *raw, int count, double now, int frame_number) {
    (void)frame_number;
    Contact active[fingers];
    int active_count = 0;
    for (int i = 0; i < count; i++) {
        if (raw[i].stage != 3 && raw[i].stage != 4) continue;
        if (active_count < fingers) active[active_count] = raw[i];
        active_count++;
    }
    pthread_mutex_lock(&frame_lock);
    for (int32_t i = 0; frame_observer && i < device_count; i++) {
        if (devices[i].device != device) continue;
        int swipe = update_device(&devices[i], active, active_count, now);
        if (swipe || devices[i].contact_count != active_count) {
            devices[i].contact_count = active_count;
            frame_observer(i, active_count, swipe, observer_generation);
        }
        break;
    }
    pthread_mutex_unlock(&frame_lock);
}

void trackpad_self_test(void) {
    SwipeSequence gesture = {0};
    Contact contacts[fingers] = {0};
    for (int i = 0; i < fingers; i++) contacts[i].identifier = i;

    assert(!update(&gesture, contacts, 3, 0));
    assert(!update(&gesture, contacts, 4, 0.01));
    for (int i = 0; i < fingers; i++) contacts[i].normalizedVector.position.y = -0.15f;
    assert(update(&gesture, contacts, 4, 0.15) == 4);
    assert(!update(&gesture, contacts, 4, 0.20));
    assert(!update(&gesture, contacts, 3, 0.25));
    assert(!update(&gesture, contacts, 0, 0.30));

    assert(!update(&gesture, contacts, 5, 1));
    assert(!update(&gesture, contacts, 4, 1.1));
    assert(!update(&gesture, contacts, 0, 1.2));

    const TouchPoint rejected[] = {{0, 0.20f}, {0.15f, -0.15f}, {0, 0}};
    for (size_t i = 0; i < sizeof(rejected) / sizeof(rejected[0]); i++) {
        for (int j = 0; j < fingers; j++) contacts[j].normalizedVector.position = (TouchPoint){0};
        assert(!update(&gesture, contacts, 4, 2));
        for (int j = 0; j < fingers; j++) contacts[j].normalizedVector.position = rejected[i];
        assert(!update(&gesture, contacts, 4, 2.2));
        assert(!update(&gesture, contacts, 0, 2.3));
    }
    for (int i = 0; i < fingers; i++) contacts[i].normalizedVector.position.y = 0;
    assert(update(&gesture, contacts, 3, 3) == 0);
    for (int i = 0; i < fingers; i++) contacts[i].normalizedVector.position.y = -0.15f;
    assert(update(&gesture, contacts, 3, 3.2) == 0);
    assert(update(&gesture, contacts, 2, 3.3) == 0);
    assert(update(&gesture, contacts, 0, 3.4) == 3);

    for (int i = 0; i < fingers; i++) contacts[i].normalizedVector.position.y = 0;
    assert(update(&gesture, contacts, 3, 4) == 0);
    for (int i = 0; i < fingers; i++) contacts[i].normalizedVector.position.y = -0.15f;
    assert(update(&gesture, contacts, 3, 4.2) == 0);
    assert(update(&gesture, contacts, 4, 4.3) == 0);
    assert(update(&gesture, contacts, 0, 4.4) == 0);
    puts("PASS: independent three- and four-finger down swipes, including a late fourth finger.");

    DeviceState device = {0};
    update_device(&device, contacts, 2, 5);
    assert(scroll_contacts(&device, 1, 0).active_peak == 2);
    update_device(&device, contacts, 3, 5.1);
    update_device(&device, contacts, 2, 5.2);
    assert(scroll_contacts(&device, 1, 0).active_peak == 3);
    update_device(&device, contacts, 0, 5.3);
    TrackpadScrollContacts released = scroll_contacts(&device, 1, device.completed_at);
    assert(released.active_peak == 0 && released.recent_peak == 3);
    assert(scroll_contacts(&device, 1, device.completed_at + NSEC_PER_SEC).recent_peak == 0);
    update_device(&device, contacts, 2, 5.4);
    assert(scroll_contacts(&device, 1, device.completed_at).active_peak == 2);
    update_device(&device, contacts, 0, 5.5);
    assert(scroll_contacts(&device, 1, device.completed_at).recent_peak == 2);
    puts("PASS: scroll contact peak survives partial lifts and resets on a new touch sequence.");

    TopologyState topo = {0};
    ServiceSnapshot builtin = {0};
    snapshot_insert(&builtin, 100);
    ServiceSnapshot both = {0};
    snapshot_insert(&both, 200);
    snapshot_insert(&both, 100);
    snapshot_insert(&both, 200);
    assert(both.count == 2 && both.ids[0] == 100 && both.ids[1] == 200);

    topology_on_start(&topo, &both, &both, true);
    assert(!should_reconnect(true, true, &both, &topo));
    assert(should_reconnect(false, true, &both, &topo));
    assert(should_reconnect(true, false, &both, &topo));
    assert(should_reconnect(true, true, &builtin, &topo));

    ServiceSnapshot reconnected = {0};
    snapshot_insert(&reconnected, 100);
    snapshot_insert(&reconnected, 300);
    assert(should_reconnect(true, true, &reconnected, &topo));

    // Simulate Bluetooth service present in IOKit before MTDeviceCreateList includes it.
    topology_on_start(&topo, &reconnected, &builtin, true);
    for (int attempt = 0; attempt < unattachedRetryLimit; attempt++) {
        assert(should_reconnect(true, true, &reconnected, &topo));
        topology_on_start(&topo, &reconnected, &builtin, true);
    }
    assert(!should_reconnect(true, true, &reconnected, &topo));

    // Once a new topology change happens, retry budget refreshes and settles on attach.
    ServiceSnapshot next = {0};
    snapshot_insert(&next, 100);
    snapshot_insert(&next, 400);
    assert(should_reconnect(true, true, &next, &topo));
    topology_on_start(&topo, &next, &next, true);
    assert(!should_reconnect(true, true, &next, &topo));
    puts("PASS: trackpad reconnect detection handles disconnect, hotplug, stopped device, and bounded retry.");
}

int32_t trackpad_start(TrackpadObserver observer, uint64_t generation) {
    if (device_list) return -2;
    static void *library;
    if (!library) library = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW);
    if (!library) return -1;

    CFArrayRef (*create)(void) = dlsym(library, "MTDeviceCreateList");
    void (*register_frame)(Device, FrameCallback) = dlsym(library, "MTRegisterContactFrameCallback");
    unregister_frame = dlsym(library, "MTUnregisterContactFrameCallback");
    void (*start_device)(Device, int) = dlsym(library, "MTDeviceStart");
    stop_device = dlsym(library, "MTDeviceStop");
    is_device_running = dlsym(library, "MTDeviceIsRunning");
    device_service = dlsym(library, "MTDeviceGetService");
    if (!create || !register_frame || !unregister_frame || !start_device || !stop_device) return -1;

    ServiceSnapshot iokit = snapshot_iokit_services();
    device_list = create();
    if (!device_list) return 0;
    device_count = CFArrayGetCount(device_list);
    if (device_count == 0) {
        CFRelease(device_list);
        device_list = NULL;
        return 0;
    }
    if (device_count > maxDevices) device_count = maxDevices;

    ServiceSnapshot attached = {0};
    bool has_attached = device_service != NULL;
    pthread_mutex_lock(&frame_lock);
    for (CFIndex i = 0; i < device_count; i++) {
        devices[i].device = (Device)CFArrayGetValueAtIndex(device_list, i);
        if (has_attached) {
            io_service_t service = device_service(devices[i].device);
            uint64_t entry_id = 0;
            if (service != IO_OBJECT_NULL &&
                IORegistryEntryGetRegistryEntryID(service, &entry_id) == KERN_SUCCESS) {
                snapshot_insert(&attached, entry_id);
            } else {
                has_attached = false;
            }
        }
    }
    frame_observer = observer;
    observer_generation = generation;
    pthread_mutex_unlock(&frame_lock);

    topology_on_start(&topology, &iokit, &attached, has_attached);
    for (CFIndex i = 0; i < device_count; i++) {
        register_frame(devices[i].device, frame);
        start_device(devices[i].device, 0);
    }
    return (int32_t)device_count;
}

void trackpad_stop(void) {
    pthread_mutex_lock(&frame_lock);
    frame_observer = NULL;
    pthread_mutex_unlock(&frame_lock);
    if (device_list) {
        for (CFIndex i = 0; i < device_count; i++) {
            unregister_frame(devices[i].device, frame);
            stop_device(devices[i].device);
        }
        CFRelease(device_list);
        device_list = NULL;
    }
    pthread_mutex_lock(&frame_lock);
    device_count = 0;
    memset(devices, 0, sizeof(devices));
    pthread_mutex_unlock(&frame_lock);
    topology.started_iokit = (ServiceSnapshot){0};
    topology.attached_services = (ServiceSnapshot){0};
    topology.has_attached_services = false;
}

bool trackpad_needs_reconnect(void) {
    bool has_devices = device_list != NULL && device_count > 0;
    bool all_running = true;
    if (has_devices && is_device_running) {
        for (CFIndex i = 0; i < device_count; i++) {
            if (!is_device_running(devices[i].device)) {
                all_running = false;
                break;
            }
        }
    }
    ServiceSnapshot current_iokit = snapshot_iokit_services();
    return should_reconnect(has_devices, all_running, &current_iokit, &topology);
}

static void drain_iterator(io_iterator_t iterator, bool notify) {
    bool found = false;
    io_object_t object;
    while ((object = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        found = true;
        IOObjectRelease(object);
    }
    if (notify && found && topology_observer) {
        topology_observer();
    }
}

static void topology_notification(void *refcon, io_iterator_t iterator) {
    (void)refcon;
    drain_iterator(iterator, true);
}

bool trackpad_watch_changes(TrackpadTopologyObserver observer) {
    trackpad_unwatch_changes();
    notify_port = IONotificationPortCreate(kIOMainPortDefault);
    if (!notify_port) return false;
    CFRunLoopSourceRef source = IONotificationPortGetRunLoopSource(notify_port);
    if (!source) {
        trackpad_unwatch_changes();
        return false;
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);

    CFMutableDictionaryRef match_add = IOServiceMatching("AppleMultitouchDevice");
    if (!match_add) {
        trackpad_unwatch_changes();
        return false;
    }
    if (IOServiceAddMatchingNotification(
            notify_port, kIOFirstMatchNotification, match_add,
            topology_notification, NULL, &matched_iterator) != KERN_SUCCESS) {
        trackpad_unwatch_changes();
        return false;
    }

    CFMutableDictionaryRef match_remove = IOServiceMatching("AppleMultitouchDevice");
    if (!match_remove) {
        trackpad_unwatch_changes();
        return false;
    }
    if (IOServiceAddMatchingNotification(
            notify_port, kIOTerminatedNotification, match_remove,
            topology_notification, NULL, &terminated_iterator) != KERN_SUCCESS) {
        trackpad_unwatch_changes();
        return false;
    }

    // Drain initial iterators to arm notifications without firing a synthetic event.
    drain_iterator(matched_iterator, false);
    drain_iterator(terminated_iterator, false);
    topology_observer = observer;
    return true;
}

void trackpad_unwatch_changes(void) {
    topology_observer = NULL;
    if (matched_iterator != IO_OBJECT_NULL) {
        IOObjectRelease(matched_iterator);
        matched_iterator = IO_OBJECT_NULL;
    }
    if (terminated_iterator != IO_OBJECT_NULL) {
        IOObjectRelease(terminated_iterator);
        terminated_iterator = IO_OBJECT_NULL;
    }
    if (notify_port) {
        CFRunLoopSourceRef source = IONotificationPortGetRunLoopSource(notify_port);
        if (source) CFRunLoopRemoveSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        IONotificationPortDestroy(notify_port);
        notify_port = NULL;
    }
}
