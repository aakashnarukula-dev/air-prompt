import Foundation

struct ReconnectDelay {
    private var delay: TimeInterval = 2

    mutating func next() -> TimeInterval {
        defer { delay = min(60, delay * 2) }
        return delay
    }

    mutating func reset() { delay = 2 }
}
