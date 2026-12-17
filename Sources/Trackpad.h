#ifndef FOUR_FINGER_TRACKPAD_H
#define FOUR_FINGER_TRACKPAD_H

#include <stdbool.h>
#include <stdint.h>

// Swipe is 0 for a contact-only update, or the number of fingers in the swipe.
typedef void (*TrackpadObserver)(int32_t device, int32_t count, int32_t swipe, uint64_t generation);
typedef void (*TrackpadTopologyObserver)(void);
typedef struct {
    int32_t active_peak;
    int32_t recent_peak;
} TrackpadScrollContacts;

// Start, stop, watch, and health checks are called on the UI thread.
// The observer queues data and returns immediately.
int32_t trackpad_start(TrackpadObserver observer, uint64_t generation);
void trackpad_stop(void);
bool trackpad_needs_reconnect(void);
bool trackpad_watch_changes(TrackpadTopologyObserver observer);
void trackpad_unwatch_changes(void);
TrackpadScrollContacts trackpad_scroll_contacts(void);
void trackpad_self_test(void);

#endif
