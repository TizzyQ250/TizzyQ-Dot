import Foundation

// Run with Shared/MoodRules.swift only. No audio device or service required.
@main enum MoodTests {
    static func main() {
        let cases: [(String, String, MoodRules.Cue)] = [
            ("", "", .calm), ("This saddle fits.", "", .calm),
            ("你好，TizzyQ", "", .greeting), ("👋", "Hello", .greeting),
            ("", "GOOD morning!", .morning), ("听个睡前故事", "", .bedtime),
            ("谢谢你", "", .thanks), ("", "Congratulations!", .celebration),
            ("", "哈哈，这很有意思", .laughter), ("联网查：天气", "", .discovery),
            ("帮我安排一个下午", "", .planning), ("", "没问题", .agreement),
            ("有点累，讲个笑话吧", "哈哈", .comfort),
            ("今天不开心", "恭喜", .comfort), ("I am worried.", "Good night.", .comfort),
            ("哈哈", "我在听，别害怕", .comfort)
        ]
        for (user, reply, expected) in cases {
            precondition(MoodRules.cue(user: user, reply: reply) == expected)
        }
        typealias Pose = MoodRules.Pose
        precondition(Pose(.speaking, cue: .calm, level: .infinity).volume == 0)
        precondition(Pose(.speaking, cue: .calm, level: .nan).volume == 0)
        precondition(Pose(.speaking, cue: .calm, level: -1).volume == 0)
        precondition(Pose(.speaking, cue: .calm, level: 2).volume == 100)

        var track = MoodRules.Track(Pose(.speaking, cue: .calm, level: 0))
        let upbeat = Pose(.speaking, cue: .celebration, level: 1)
        track.advance(upbeat)
        precondition(track.cue == .calm && track.band == 2)
        track.advance(upbeat)
        track.advance(upbeat)
        precondition(track.cue == .celebration && track.beat == 3)
        track.advance(Pose(.speaking, cue: .comfort, level: 1))
        precondition(track.cue == .comfort)
        for i in 0..<40 {
            track.advance(Pose(.speaking, cue: .comfort, level: i % 2 == 0 ? 0.38 : 0.43))
            precondition(track.band == 2)
        }
        for _ in 0..<12 { track.advance(Pose(.speaking, cue: .comfort, level: 0)) }
        precondition(track.band == 0)
        track.advance(Pose(.hearing, cue: .thanks, level: 0.2))
        precondition(track.beat == 0 && track.cue == .thanks && track.channel == .hearing)

        // The first 11 rows have varying occupied widths; every routine must
        // stay inside them, including interruptions and mid-word changes.
        let widths = [6, 8, 8, 4, 5, 8, 6, 6, 6, 8, 8]
        var samples = 0
        for channel in [MoodRules.Channel.hearing, .thinking, .speaking] {
            var quietRoutines = Set<[Int]>()
            for cue in MoodRules.Cue.allCases {
                var routine = [Int]()
                var animation = MoodRules.Track(Pose(channel, cue: cue, level: 0))
                for i in 0..<320 {
                    let level = i < 40 || i % 50 < 20 ? 0 : Double(i % 11) / 10
                    animation.advance(Pose(channel, cue: cue, level: level))
                    let cell = animation.cell
                    precondition(cell >= 0 && cell / 8 < widths.count && cell % 8 < widths[cell / 8])
                    if i < 30 { routine.append(cell) }
                    samples += 1
                }
                quietRoutines.insert(routine)
            }
            if channel == .speaking { precondition(quietRoutines.count >= 9) }
        }
        print("通过 · 本地语境匹配、音量平滑、姿态切换与 \(samples) 帧原图边界检查")
    }
}
