import CoreGraphics

struct TrackpadScrollFilter {
    private var blockedDirectEvent: CGEventTimestamp?
    private var blockMomentum: Bool?

    mutating func suppress(_ event: CGEvent, contacts: TrackpadScrollContacts) -> Bool {
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        let recentlyBlocked = blockedDirectEvent.map {
            event.timestamp >= $0 && event.timestamp - $0 <= 250_000_000
        } ?? false

        if momentum != 0 {
            if momentum == CGMomentumScrollPhase.begin.rawValue || blockMomentum == nil {
                blockMomentum = recentlyBlocked || contacts.recent_peak >= 3
            }
            let blocked = blockMomentum == true
            let ended = momentum == CGMomentumScrollPhase.end.rawValue
            if ended { blockMomentum = nil }
            return blocked && suppressMovement(event, isEnding: ended)
        }

        // Independent wheel events have no gesture phase.
        guard phase != 0 else { return false }
        let startsScroll = phase == CGScrollPhase.began.rawValue || phase == CGScrollPhase.mayBegin.rawValue
        let peak = contacts.active_peak > 0 ? contacts.active_peak : contacts.recent_peak
        let blocked = peak >= 3 || (!startsScroll && recentlyBlocked)
        blockedDirectEvent = blocked ? event.timestamp : nil
        let ended = phase == CGScrollPhase.ended.rawValue || phase == CGScrollPhase.cancelled.rawValue
        return blocked && suppressMovement(event, isEnding: ended)
    }

    private func suppressMovement(_ event: CGEvent, isEnding: Bool) -> Bool {
        // Let the receiving view close a scroll it may have seen before the third finger landed.
        guard isEnding else { return true }
        for field: CGEventField in [
            .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2, .scrollWheelEventDeltaAxis3,
            .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventPointDeltaAxis3,
            .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis3,
        ] {
            event.setIntegerValueField(field, value: 0)
        }
        return false
    }
}

func testTrackpadScroll() {
    var filter = TrackpadScrollFilter()
    var time: CGEventTimestamp = 1_000_000_000
    let momentumContinue = CGMomentumScrollPhase(rawValue: 2)! // kCGMomentumScrollPhaseContinue

    func scroll(
        _ phase: CGScrollPhase? = nil, momentum: CGMomentumScrollPhase = .none,
        active: Int32 = 0, recent: Int32 = 0, blocked: Bool, delta: Int64 = 15
    ) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                            wheel1: 15, wheel2: 8, wheel3: 0)!
        time += 10_000_000
        event.timestamp = time
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase?.rawValue ?? 0))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentum.rawValue))
        let contacts = TrackpadScrollContacts(active_peak: active, recent_peak: recent)
        precondition(filter.suppress(event, contacts: contacts) == blocked)
        if !blocked {
            precondition(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == delta)
            precondition(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == (delta == 0 ? 0 : 8))
        }
    }

    scroll(.mayBegin, active: 2, blocked: false)
    scroll(.began, active: 2, blocked: false)
    scroll(.changed, active: 2, blocked: false)
    scroll(.ended, recent: 2, blocked: false)
    scroll(momentum: .begin, recent: 2, blocked: false)
    scroll(momentum: momentumContinue, active: 3, blocked: false)
    scroll(momentum: .end, blocked: false)

    scroll(.began, active: 3, blocked: true)
    scroll(.changed, active: 3, blocked: true)
    scroll(.ended, recent: 3, blocked: false, delta: 0)
    scroll(momentum: .begin, recent: 3, blocked: true)
    time += 400_000_000
    scroll(momentum: momentumContinue, blocked: true)
    scroll(momentum: .end, blocked: false, delta: 0)
    scroll(active: 3, blocked: false)

    scroll(.began, active: 2, recent: 3, blocked: false)
    scroll(.changed, active: 3, blocked: true)
    scroll(.cancelled, recent: 3, blocked: false, delta: 0)
    scroll(.began, active: 2, recent: 3, blocked: false)
    scroll(.ended, recent: 2, blocked: false)
    scroll(momentum: .begin, recent: 2, blocked: false)
    scroll(momentum: .end, blocked: false)
    print("PASS: two-finger scroll and momentum pass; multi-finger scroll and its momentum are blocked.")
}
