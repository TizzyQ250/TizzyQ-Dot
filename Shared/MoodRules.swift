import Foundation

// Presentation hints only. No transcripts are retained in the animation state,
// sent for a second model request, or interpreted as health measurements.
enum MoodRules {
    enum Cue: CaseIterable, Hashable {
        case calm, comfort, greeting, morning, bedtime, thanks, celebration, laughter, discovery, planning, agreement

        var symbol: String? {
            switch self {
            case .comfort, .thanks: return "heart.fill"
            case .morning: return "sun.max.fill"
            case .bedtime: return "moon.stars.fill"
            case .celebration: return "star.fill"
            case .laughter: return "music.note"
            case .discovery: return "sparkles"
            case .planning: return "lightbulb.fill"
            case .agreement: return "checkmark.circle.fill"
            case .calm, .greeting: return nil
            }
        }
    }

    // Bound the cost for growing partial transcripts. Match English as words
    // so “hi” in “this” and “sad” in “saddle” cannot trigger an expression.
    private struct TextCue {
        let text: String
        let words: String
        init(_ input: String) {
            let short = String(input.unicodeScalars.prefix(440)).lowercased()
            text = short
            words = " " + short.split { !$0.isASCII || !$0.isLetter }.joined(separator: " ") + " "
        }
        func matches(_ patterns: [String]) -> Bool {
            patterns.contains {
                $0.first?.isASCII == true ? words.contains(" " + $0 + " ") : text.contains($0)
            }
        }

        var needsCare: Bool {
            matches(["焦虑", "压力", "害怕", "心烦", "烦恼", "难过", "不开心", "伤心", "痛苦", "睡不着", "失眠",
                     "好累", "太累", "有点累", "不舒服", "生病", "抱抱", "陪陪", "失去", "心情不好", "😢", "😭",
                     "anxious", "worried", "scared", "sad", "grief", "stressed", "tired", "not happy", "upset"])
        }

        var expression: Cue? {
            if matches(["晚安", "睡前", "该睡", "好梦", "good night", "goodnight", "bedtime", "🌙"]) { return .bedtime }
            if matches(["早安", "早上好", "早晨好", "早呀", "good morning", "🌅"]) { return .morning }
            if matches(["恭喜", "庆祝", "成功了", "太棒", "生日快乐", "做到了", "🎉", "🥳",
                        "congrats", "congratulations", "happy birthday", "celebrate"]) { return .celebration }
            if matches(["笑话", "好笑", "哈哈", "逗我", "😂", "🤣", "joke", "funny", "haha"]) { return .laughter }
            if matches(["谢谢", "感谢", "不客气", "多谢", "🙏", "thanks", "thank you"]) { return .thanks }
            if matches(["你好", "嗨", "晚上好", "👋", "hello", "hi", "hey"]) { return .greeting }
            return nil
        }
    }

    static func cue(user: String, reply: String) -> Cue {
        let question = TextCue(user), answer = TextCue(reply)
        // Avoid celebratory reactions to “我很难过，讲个笑话吧”.
        if question.needsCare || answer.needsCare { return .comfort }
        if let primary = question.expression { return primary }
        if let response = answer.expression { return response }
        let discovery = ["联网查", "搜索", "发现", "探索", "星星", "为什么", "原来如此", "search", "discover", "why"]
        if question.matches(discovery) || answer.matches(discovery) { return .discovery }
        let plan = ["计划", "安排", "步骤", "三步", "第一步", "待办", "提醒", "plan", "schedule", "steps"]
        if question.matches(plan) || answer.matches(plan) { return .planning }
        if answer.matches(["好的", "没问题", "当然", "可以的", "明白", "sure", "of course", "okay"]) { return .agreement }
        return .calm
    }

    enum Channel: Hashable {
        case hearing, thinking, speaking
        var still: Int {
            switch self {
            case .hearing: return 8 * 8 + 4
            case .thinking: return 7 * 8
            case .speaking: return 6 * 8 + 2
            }
        }
    }

    struct Pose: Hashable {
        let channel: Channel
        let cue: Cue
        let volume: Int
        init(_ channel: Channel, cue: Cue, level: Double) {
            self.channel = channel
            self.cue = cue
            volume = level.isFinite ? Int((min(1, max(0, level)) * 100).rounded()) : 0
        }
    }

    // One sampler per visible character, clocked at 8 Hz, regardless of how
    // often the audio tap publishes. Energy affects the face, never the clock.
    struct Track {
        private(set) var channel: Channel
        private(set) var cue: Cue
        private(set) var beat = 0
        private(set) var band = 0
        private var energy = 0.0
        private var pending: Cue?
        private var stableTicks = 0
        private var gesture: [Int] = []
        private var gestureIndex = 0
        private var nextGesture = 3
        private var quietTicks = 0

        init(_ pose: Pose) {
            channel = pose.channel
            cue = pose.cue
            followLevel(pose.volume)
        }

        mutating func advance(_ pose: Pose) {
            guard channel == pose.channel else { self = Track(pose); return }
            beat += 1
            followLevel(pose.volume)
            if pose.cue != pending {
                pending = pose.cue
                stableTicks = 0
            }
            stableTicks = min(stableTicks + 1, 3)
            if pose.cue != cue && (stableTicks >= 3 || pose.cue == .comfort) {
                cue = pose.cue
                gesture = []
                nextGesture = beat + 1
            }
            guard channel == .speaking else { return }
            if !gesture.isEmpty {
                gestureIndex += 1
                if gestureIndex == gesture.count { gesture = [] }
            }
            // Start a complete pose sequence during a pause. Never interrupt
            // the character mid-bow on the next noisy audio sample.
            if gesture.isEmpty && beat >= nextGesture && quietTicks >= 2 {
                gesture = Self.sequence(cue)
                gestureIndex = 0
                nextGesture = beat + 32
            }
        }

        private mutating func followLevel(_ sample: Int) {
            let value = Double(sample)
            energy += (value - energy) * (value >= energy ? 0.72 : 0.45)
            // Two separated thresholds per band suppress chatter at the edges.
            if energy >= 47 { band = 2 }
            else if energy <= 6 { band = 0 }
            else if band == 0 && energy >= 13 || band == 2 && energy <= 33 { band = 1 }
            quietTicks = band == 0 ? min(3, quietTicks + 1) : 0
        }

        var cell: Int {
            if !gesture.isEmpty { return gesture[gestureIndex] }
            switch channel {
            case .hearing:
                // Tilt toward the speaker, then nod to a stronger phrase.
                if beat % 23 == 22 { return 8 * 8 + 3 }
                if band == 2 { return 8 * 8 + [0, 1, 2, 1, 0, 4, 4, 5][beat % 8] }
                return 8 * 8 + (band == 1 ? 4 : 5)
            case .thinking:
                if cue == .discovery { return 9 * 8 + [0, 1, 2, 3, 2, 1, 0, 0][(beat / 2) % 8] }
                return 7 * 8 + [0, 1, 2, 3, 4, 5, 5, 5][(beat / 2) % 8]
            case .speaking:
                // Row 6 has three poses with the same outstretched hand.
                // They provide natural mouth changes without shifting the torso.
                if band == 2 { return 6 * 8 + (beat % 7 == 6 ? 2 : 3) }
                if band == 1 { return 6 * 8 + (beat % 5 == 4 ? 3 : 2) }
                return 6 * 8 + (beat % 19 == 18 ? 4 : 5)
            }
        }

        private static func sequence(_ cue: Cue) -> [Int] {
            func row(_ r: Int, _ cells: [Int]) -> [Int] { cells.map { r * 8 + $0 } }
            switch cue {
            case .calm: return row(0, [2, 3, 4])
            case .comfort: return row(8, [4, 5, 0, 1, 0, 4])
            case .greeting, .morning: return row(3, [0, 1, 2, 1, 2, 3])
            case .bedtime: return row(5, [7, 6, 5, 4, 4, 5, 6, 7])
            case .thanks: return row(5, [7, 5, 4, 3, 4, 5, 7])
            case .celebration: return row(4, [0, 1, 2, 3, 4])
            case .laughter: return row(6, [3, 4, 3, 4, 5])
            case .discovery: return row(9, [0, 1, 2, 3, 2, 1, 0])
            case .planning: return row(7, [0, 1, 2, 3, 4, 5])
            case .agreement: return row(8, [0, 1, 2, 1, 0])
            }
        }
    }
}
