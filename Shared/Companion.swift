import Combine
import Foundation
import SwiftUI

// The unmodified TizzyQ atlas contains 8 columns × 11 rows of 192 × 208 px cells.
// The longer actions below sequence poses across rows. No tweening or image warping.
struct Companion: View {
    enum Mood: Hashable, CaseIterable {
        case idle, search, runLeft, wave, happy, sad, speaking, focus, listening, lookRight, lookLeft
        case sleep, discover, celebrate, giggle, agree, explore, gratitude, morning, lullaby
        #if os(iOS) || os(watchOS)
        case responsive(MoodRules.Pose)
        #endif

        // The gallery contains only standalone actions. Live performance uses
        // a stream of samples and is not a separately selectable animation.
        static let allCases: [Mood] = [.idle, .search, .runLeft, .wave, .happy, .sad, .speaking, .focus,
                                       .listening, .lookRight, .lookLeft, .sleep, .discover, .celebrate,
                                       .giggle, .agree, .explore, .gratitude, .morning, .lullaby]

        // Index cells in reading order. Empty cells at row ends are never sampled.
        var frames: [Int] {
            func row(_ r: Int, _ columns: [Int]) -> [Int] { columns.map { 8 * r + $0 } }
            switch self {
            case .idle: return row(0, [0, 1, 2, 2, 2, 2, 2, 3, 4, 5, 5, 5, 5, 5, 5])
            case .search: return row(1, Array(0...7))
            case .runLeft: return row(2, Array(0...7))
            case .wave: return row(3, [0, 1, 2, 1, 2, 1, 2, 3])
            case .happy: return row(4, [0, 1, 2, 3, 4, 4, 4, 4, 4, 4, 4])
            case .sad: return row(5, Array(0...7) + [7, 7, 7, 7])
            case .speaking: return row(6, [0, 1, 2, 3, 2, 4, 5, 4, 3, 1])
            case .focus: return row(7, [0, 1, 2, 3, 4, 5, 5, 5])
            case .listening: return row(8, [0, 1, 2, 3, 4, 5, 5, 5, 4, 3, 2, 1])
            case .lookRight: return row(9, [0, 1, 2, 3, 4, 5, 6, 7, 7, 7, 6, 5, 4, 3, 2, 1])
            case .lookLeft: return row(10, [0, 1, 2, 3, 4, 5, 6, 7, 7, 7, 6, 5, 4, 3, 2, 1])
            case .sleep: return row(5, [3, 3, 4, 4, 3, 3])
            case .discover:
                return row(0, [2, 3, 4]) + row(9, [0, 0, 1, 2, 3, 3, 2, 1, 0])
                    + row(10, [7, 6, 6, 7]) + row(6, [3, 4, 5])
            case .celebrate:
                return row(3, [0, 1, 2, 1, 2, 3]) + row(4, [0, 1, 2, 3, 4, 0, 1, 2, 3, 4])
                    + row(6, [4, 4, 5])
            case .giggle:
                return row(6, [1, 1, 2, 3, 4, 4, 3, 4, 4, 5]) + row(0, [3, 4, 5])
            case .agree:
                return row(8, [4, 5, 0, 1, 2, 1, 0, 1, 2, 1, 0]) + row(6, [3, 4, 5])
            case .explore:
                return row(9, [0, 1, 2, 3, 4, 5]) + row(1, Array(0...7))
                    + row(9, [5, 6, 7]) + row(10, [0, 1, 2, 3, 4]) + row(2, Array(0...7))
                    + row(10, [4, 5, 6, 7])
            case .gratitude:
                return row(5, [7, 6, 5, 4, 4, 3, 3, 4, 5, 6, 7]) + row(6, [4, 4, 5])
            case .morning:
                return row(5, [3, 3, 4, 5, 6, 7]) + row(0, [2, 3, 4]) + row(4, [0, 1, 2, 3, 4])
                    + row(3, [1, 2, 1, 2, 3])
            case .lullaby:
                return row(6, [3, 4, 4, 3, 2, 1]) + row(7, [0, 1, 2, 2]) + row(5, [4, 4, 3, 3, 4, 4])
            #if os(iOS) || os(watchOS)
            case .responsive(let pose): return [pose.channel.still]
            #endif
            }
        }

        var delay: TimeInterval {
            switch self {
            case .explore: return 0.10
            case .search, .runLeft, .wave, .happy, .lookRight, .lookLeft,
                 .discover, .celebrate, .morning: return 0.125
            case .speaking, .giggle, .agree: return 0.15
            case .sleep: return 0.55
            case .lullaby: return 0.25
            default: return 0.20
            }
        }

        var accent: String? {
            switch self {
            case .discover: return "sparkles"
            case .celebrate: return "star.fill"
            case .giggle, .gratitude: return "heart.fill"
            case .agree: return "checkmark.circle.fill"
            case .explore: return "globe"
            case .morning: return "sun.max.fill"
            case .lullaby: return "music.note"
            default: return nil
            }
        }
    }

    #if os(iOS) || os(watchOS)
    static func replyMood(user: String, reply: String) -> Mood {
        switch MoodRules.cue(user: user, reply: reply) {
        case .calm: return .idle
        case .comfort: return .listening
        case .greeting: return .wave
        case .morning: return .morning
        case .bedtime: return .lullaby
        case .thanks: return .gratitude
        case .celebration: return .celebrate
        case .laughter: return .giggle
        case .discovery: return .discover
        case .planning: return .focus
        case .agreement: return .agree
        }
    }

    static func liveMood(phase: LivePhase, user: String, reply: String, level: Double) -> Mood {
        switch phase {
        case .idle: return reply.isEmpty ? .idle : replyMood(user: user, reply: reply)
        case .connecting: return .explore
        case .listening: return .listening
        case .failed: return .sad
        case .hearing, .thinking, .speaking:
            let channel: MoodRules.Channel = phase == .speaking ? .speaking : (phase == .hearing ? .hearing : .thinking)
            let cue = MoodRules.cue(user: user, reply: channel == .speaking ? reply : "")
            return .responsive(MoodRules.Pose(channel, cue: cue, level: level))
        }
    }
    #endif

    let mood: Mood
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var phase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var epoch = Date()

    var body: some View {
        Group {
            if phase == .active && !dimmed && !reduceMotion && !lowPower {
                #if os(iOS) || os(watchOS)
                if case .responsive(let pose) = mood {
                    LiveSprite(pose: pose) { cell, accent, tick in
                        sprite(cell: cell, accent: accent, step: tick)
                    }
                    .id(pose.channel)
                } else {
                    routine
                }
                #else
                routine
                #endif
            } else {
                // Unmount the schedule on wrist-down, rather than running hidden animation.
                let pose: Mood = dimmed ? .sleep : mood
                sprite(cell: pose.frames[0], accent: pose.accent, step: 0)
            }
        }
        .onChange(of: mood) { next in
            #if os(iOS) || os(watchOS)
            if case .responsive = next { return }
            #endif
            epoch = Date()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var routine: some View {
        let frames = mood.frames
        return TimelineView(.periodic(from: epoch, by: mood.delay)) { context in
            let step = Int(max(0, context.date.timeIntervalSince(epoch)) / mood.delay)
            let index = context.cadence == .live ? step % frames.count : 0
            sprite(cell: frames[index], accent: mood.accent, step: index)
        }
        .id(mood)
    }

    private func sprite(cell: Int, accent: String?, step: Int) -> some View {
        let width = size * (192.0 / 208.0)
        let lift = CGFloat(1 - cos(Double(step) * .pi / 5)) * size * 0.055
        return Image("TizzyQ")
            .resizable()
            .frame(width: width * 8, height: size * 11)
            .offset(x: -width * CGFloat(cell % 8), y: -size * CGFloat(cell / 8))
            .frame(width: width, height: size, alignment: .topLeading)
            .clipped()
            .frame(width: size, height: size)
            .overlay(alignment: .topTrailing) {
                if let accent {
                    Image(systemName: accent)
                        .font(.system(size: size * 0.16, weight: .bold))
                        .foregroundStyle(Color(red: 1, green: 0.82, blue: 0.59))
                        .shadow(color: .purple.opacity(0.7), radius: 1.5)
                        .offset(y: size * 0.13 - lift)
                }
            }
            .transaction { $0.animation = nil }
    }
}

#if os(iOS) || os(watchOS)
// Keep the stateful sampler in a child whose identity is the speech phase.
// Microphone and transcript updates cannot reset its clock or gesture.
private struct LiveSprite<Frame: View>: View {
    let pose: MoodRules.Pose
    let render: (Int, String?, Int) -> Frame
    @State private var epoch = Date()
    @State private var track: MoodRules.Track

    init(pose: MoodRules.Pose, render: @escaping (Int, String?, Int) -> Frame) {
        self.pose = pose
        self.render = render
        _track = State(initialValue: MoodRules.Track(pose))
    }

    var body: some View {
        TimelineView(.periodic(from: epoch, by: 0.125)) { context in
            let tick = Int(max(0, context.date.timeIntervalSince(epoch)) * 8)
            if context.cadence == .live {
                render(track.cell, track.cue.symbol, track.beat)
                    .onChange(of: tick) { _ in track.advance(pose) }
            } else {
                render(pose.channel.still, nil, 0)
            }
        }
    }
}
#endif
