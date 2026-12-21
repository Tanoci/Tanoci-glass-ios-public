import ActivityKit
import Foundation

struct MeetingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var message: String
        var stoppedAt: Date? = nil
        var waveformPhase: Double = 0
        var isSaved = false
        var saveProgress: Double = 0

        private enum CodingKeys: String, CodingKey { case message, stoppedAt, waveformPhase, isSaved, saveProgress }
        private enum LegacyCodingKeys: String, CodingKey { case audioLevel }

        init(message: String, stoppedAt: Date? = nil, waveformPhase: Double = 0, isSaved: Bool = false, saveProgress: Double = 0) {
            self.message = message
            self.stoppedAt = stoppedAt
            self.waveformPhase = waveformPhase
            self.isSaved = isSaved
            self.saveProgress = saveProgress
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let legacyValues = try decoder.container(keyedBy: LegacyCodingKeys.self)
            message = try values.decode(String.self, forKey: .message)
            stoppedAt = try values.decodeIfPresent(Date.self, forKey: .stoppedAt)
            waveformPhase = try values.decodeIfPresent(Double.self, forKey: .waveformPhase)
                ?? legacyValues.decodeIfPresent(Double.self, forKey: .audioLevel) ?? 0
            isSaved = try values.decodeIfPresent(Bool.self, forKey: .isSaved) ?? false
            saveProgress = try values.decodeIfPresent(Double.self, forKey: .saveProgress) ?? 0
        }
    }

    var startedAt: Date
}

/// AI voice conversation shown on the Lock Screen and in the Dynamic Island (#383).
struct VoiceConversationActivityAttributes: ActivityAttributes {
    enum Status: String, Codable, Hashable {
        case preparing, listening, thinking, searching, checkingMail, speaking, reconnecting, standby, ending, ended

        var label: String {
            switch self {
            case .preparing: "준비 중"
            case .listening: "듣는 중"
            case .thinking: "생각 중"
            case .searching: "검색 중"
            case .checkingMail: "메일 확인 중"
            case .speaking: "말하는 중"
            case .reconnecting: "재연결 중"
            case .standby: "호출 대기 중"
            case .ending: "종료 중"
            case .ended: "종료됨"
            }
        }

        var symbol: String {
            switch self {
            case .preparing, .reconnecting: "arrow.triangle.2.circlepath"
            case .listening: "mic.fill"
            case .thinking: "ellipsis"
            case .searching: "magnifyingglass"
            case .checkingMail: "envelope.fill"
            case .speaking: "waveform"
            case .standby: "ear"
            // #397: 끝내는 중·끝남은 주황 상태 아이콘도 종료 아이콘이다. 체크는 오른쪽 종료 버튼 원에만 보인다.
            case .ending, .ended: "stop.circle.fill"
            }
        }
    }

    /// The main and map conversations share one activity, so the title and the start time are part of the state.
    struct ContentState: Codable, Hashable {
        var status: Status
        var title: String
        /// When the current conversation started; nil while only waiting (no timer is shown).
        var startedAt: Date?
        /// 종료 버튼 원이 흰색으로 차오른 정도(0...1). "종료 중"일 때만 쓴다 (#397).
        var endingProgress: Double = 0

        private enum CodingKeys: String, CodingKey { case status, title, startedAt, endingProgress }
        init(status: Status, title: String, startedAt: Date?, endingProgress: Double = 0) {
            self.status = status; self.title = title; self.startedAt = startedAt; self.endingProgress = endingProgress
        }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            status = (try? values.decode(Status.self, forKey: .status)) ?? .listening
            title = (try? values.decode(String.self, forKey: .title)) ?? "음성 대화"
            startedAt = try? values.decodeIfPresent(Date.self, forKey: .startedAt)
            endingProgress = (try? values.decodeIfPresent(Double.self, forKey: .endingProgress)) ?? 0
        }
    }
}

/// The time machine shown on the Lock Screen and in the Dynamic Island (#392): what it is doing now,
/// with "촬영", "촬영 종료" and "끄기" buttons like the meeting recording's.
struct TimeMachineActivityAttributes: ActivityAttributes {
    enum Status: String, Codable, Hashable {
        case connecting, joiningWiFi, waitingForWiFi, reconnecting, preparing, ready, recording, saving, saved, waitingForUnlock

        var label: String {
            switch self {
            case .connecting: "안경 연결 중"
            case .joiningWiFi: "와이파이 연결 중"
            case .waitingForWiFi: "와이파이 연결 대기 중"
            case .reconnecting: "다시 연결 중"
            case .preparing: "준비 중"
            case .ready: "보관 중"
            case .recording: "촬영 중"
            case .saving: "저장 중"
            case .saved: "저장 완료"
            case .waitingForUnlock: "잠금 해제하면 저장"
            }
        }

        var detail: String {
            switch self {
            case .connecting, .joiningWiFi, .reconnecting: "안경 영상을 연결하고 있어요"
            case .waitingForWiFi: "타노시를 열면 바로 이어서 연결해요"
            case .preparing: "지난 영상을 모으고 있어요"
            case .ready: "지난 30초를 보관하고 있어요"
            case .recording: "지난 영상부터 이어 촬영 중"
            case .saving: "갤러리에 저장하고 있어요"
            case .saved: "알림을 눌러 확인하세요"
            case .waitingForUnlock: "화면 잠금을 풀면 갤러리에 저장해요"
            }
        }

        var symbol: String {
            switch self {
            case .connecting, .reconnecting: "arrow.triangle.2.circlepath"
            case .joiningWiFi, .waitingForWiFi: "wifi"
            case .preparing, .ready: "clock.arrow.circlepath"
            case .recording: "record.circle"
            case .saving: "square.and.arrow.down"
            case .saved: "checkmark.circle.fill"
            case .waitingForUnlock: "lock.fill"
            }
        }
    }

    struct ContentState: Codable, Hashable {
        var status: Status
        /// 0...100 while preparing.
        var percent: Int
        /// When the clip being recorded started.
        var recordingStartedAt: Date?

        private enum CodingKeys: String, CodingKey { case status, percent, recordingStartedAt }
        init(status: Status, percent: Int = 0, recordingStartedAt: Date? = nil) {
            self.status = status; self.percent = percent; self.recordingStartedAt = recordingStartedAt
        }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            status = (try? values.decode(Status.self, forKey: .status)) ?? .connecting
            percent = (try? values.decode(Int.self, forKey: .percent)) ?? 0
            recordingStartedAt = try? values.decodeIfPresent(Date.self, forKey: .recordingStartedAt)
        }

        var title: String { status == .preparing ? "준비 중 \(percent)%" : status.label }
    }
}

/// Live interpretation on the Lock Screen and in the Dynamic Island (#408): the app's "한국어" panel. The partner's
/// speech translated into Korean sits on the left in large black text, the wearer's own Korean on the right in orange.
struct TranslationActivityAttributes: ActivityAttributes {
    struct Line: Codable, Hashable {
        var text: String
        /// true: the wearer's own Korean (right, orange). false: the partner translated into Korean (left, black).
        var wearer: Bool
    }

    struct ContentState: Codable, Hashable {
        /// The sentences in view, oldest first, at most four.
        var lines: [Line]
        /// "통역 중", "다시 연결하는 중" ...
        var status: String
        var reconnecting: Bool = false
        /// ▲ and ▼ (#408): there are older sentences above, or the window is not at the newest.
        var canScrollUp: Bool = false
        var canScrollDown: Bool = false

        private enum CodingKeys: String, CodingKey { case lines, status, reconnecting, canScrollUp, canScrollDown }
        init(lines: [Line], status: String, reconnecting: Bool = false, canScrollUp: Bool = false, canScrollDown: Bool = false) {
            self.lines = lines; self.status = status; self.reconnecting = reconnecting
            self.canScrollUp = canScrollUp; self.canScrollDown = canScrollDown
        }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            lines = (try? values.decode([Line].self, forKey: .lines)) ?? []
            status = (try? values.decode(String.self, forKey: .status)) ?? "통역 중"
            reconnecting = (try? values.decodeIfPresent(Bool.self, forKey: .reconnecting)) ?? false
            canScrollUp = (try? values.decodeIfPresent(Bool.self, forKey: .canScrollUp)) ?? false
            canScrollDown = (try? values.decodeIfPresent(Bool.self, forKey: .canScrollDown)) ?? false
        }
    }

    /// The partner's language name, e.g. "영어".
    var partnerLanguage: String
    var startedAt: Date
}

/// 안경 사진·영상 가져오기 (#422): 잠금화면과 다이나믹 아일랜드에서 받을 개수와 진행률을 보여 준다.
/// 큰 글자는 짧게 두고 개수는 작은 글자에 둔다. 진행률 %는 오른쪽 원 안에 있다.
struct GlassesImportActivityAttributes: ActivityAttributes {
    enum Status: String, Codable, Hashable {
        case connecting, waitingForWiFi, listing, downloading, finished, paused

        var symbol: String {
            switch self {
            case .connecting, .waitingForWiFi: "wifi"
            case .listing: "magnifyingglass"
            case .downloading: "arrow.down"
            case .finished: "checkmark"
            case .paused: "pause.fill"
            }
        }
    }

    struct ContentState: Codable, Hashable {
        var status: Status
        /// 이번에 새로 받을 사진 장수와 영상 개수. 완료 때는 실제로 받은 개수.
        var photos: Int
        var videos: Int
        /// 지금까지 받은 파일 수(사진+영상).
        var received: Int
        /// 0...100
        var percent: Int

        private enum CodingKeys: String, CodingKey { case status, photos, videos, received, percent }
        init(status: Status, photos: Int = 0, videos: Int = 0, received: Int = 0, percent: Int = 0) {
            self.status = status; self.photos = photos; self.videos = videos
            self.received = received; self.percent = percent
        }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            status = (try? values.decode(Status.self, forKey: .status)) ?? .downloading
            photos = (try? values.decode(Int.self, forKey: .photos)) ?? 0
            videos = (try? values.decode(Int.self, forKey: .videos)) ?? 0
            received = (try? values.decode(Int.self, forKey: .received)) ?? 0
            percent = (try? values.decode(Int.self, forKey: .percent)) ?? 0
        }

        var title: String {
            switch status {
            case .connecting: "안경 Wi-Fi 연결 중"
            case .waitingForWiFi: "Wi-Fi 연결 대기 중"
            case .listing: "파일 확인 중"
            case .downloading:
                if photos > 0 && videos > 0 { "사진·영상 가져오는 중" }
                else if photos > 0 { "사진 \(photos)장 가져오는 중" }
                else if videos > 0 { "영상 \(videos)개 가져오는 중" }
                else { "사진·영상 가져오는 중" }
            case .finished: "가져오기 완료"
            case .paused: "가져오기가 멈췄어요"
            }
        }

        var detail: String {
            switch status {
            case .connecting: "사진·영상을 가져올 준비 중"
            case .waitingForWiFi: "타노시를 열면 바로 이어서 받아요"
            case .listing: "가져올 사진·영상을 찾고 있어요"
            case .downloading:
                if photos > 0 && videos > 0 { "사진 \(photos)장·영상 \(videos)개 중 \(received)개 받음" }
                else if photos > 0 { "\(photos)장 중 \(received)장 받음" }
                else if videos > 0 { "\(videos)개 중 \(received)개 받음" }
                else { "안경에서 받고 있어요" }
            case .finished:
                if photos > 0 && videos > 0 { "사진 \(photos)장·영상 \(videos)개 저장됨" }
                else if photos > 0 { "사진 \(photos)장 저장됨" }
                else if videos > 0 { "영상 \(videos)개 저장됨" }
                else { "갤러리에서 확인하세요" }
            case .paused: "앱을 열면 이어서 가져와요"
            }
        }
    }
}

#if canImport(AlarmKit)
import AlarmKit
import SwiftUI

@available(iOS 26.0, *)
struct TanosiAlarmMetadata: AlarmMetadata {
    var title: String
    // Same orange as AndroidTheme.primary, shared with the extension.
    static var tint: Color { Color(red:1,green:145.0/255,blue:77.0/255) }
    static var background: Color { Color(red:16.0/255,green:18.0/255,blue:20.0/255) }
}
#endif
