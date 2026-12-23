import AppKit
import Testing
@testable import AirPrompt

@Test func quickTapsEscalateThenCoolDown() {
    let first = BuddyTap(after: nil, at: 10)
    #expect(first.mood == .delighted)
    #expect(BuddyTap(after: first, at: 10.6).mood == .delighted)
    let second = BuddyTap(after: first, at: 10.4)
    #expect(second.mood == .surprised)
    #expect(BuddyTap(after: second, at: 11).mood == .delighted)
    let third = BuddyTap(after: second, at: 10.8)
    #expect(third.mood == .surprised)
    #expect(BuddyTap(after: third, at: 11.4).mood == .delighted)
    let fourth = BuddyTap(after: third, at: 11.3)
    #expect(fourth.mood == .irritated)
    let fifth = BuddyTap(after: fourth, at: 11.5)
    #expect(fifth.mood == .irritated)
    #expect(BuddyTap(after: fifth, at: 12.6).mood == .irritated)
    #expect(BuddyTap(after: fifth, at: 13.2).mood == .delighted)
}

@Test @MainActor func reactionsReturnToRestAndCanBeCancelled() async throws {
    let reactions = BuddyReactions()
    for _ in 0..<3 { reactions.tap(recording: true) }
    #expect(reactions.current?.mood == .surprised)
    reactions.tap(recording: true)
    #expect(reactions.current?.mood == .irritated)
    try await Task.sleep(for: .milliseconds(1100))
    #expect(reactions.current?.mood == .irritated)
    try await Task.sleep(for: .milliseconds(750))
    #expect(reactions.current == nil)
    reactions.tap(recording: true)
    #expect(reactions.current?.mood == .delighted)
    reactions.reset()
    #expect(reactions.current == nil)
}

@Test @MainActor func reactionSoundsAreShortDistinctAndPlayable() throws {
    var clips = Set<Data>()
    for mood in BuddyTap.Mood.allCases {
        let data = mood.wav
        let sound = try #require(NSSound(data: data))
        #expect(sound.duration > 0.1 && sound.duration < 0.5)
        let samples = data.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        #expect(samples.first == 0 && samples.last == 0)
        let peak = samples.map { abs(Int($0)) }.max() ?? 0
        #expect(peak > 3000 && peak < 12000)
        clips.insert(data)
    }
    #expect(clips.count == 3)
}
