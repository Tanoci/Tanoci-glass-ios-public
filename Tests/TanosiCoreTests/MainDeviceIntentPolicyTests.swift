import Foundation
import XCTest
@testable import TanosiCore

final class MainDeviceIntentPolicyTests: XCTestCase {
    private func action(_ text: String, _ action: String, file: StaticString = #filePath, line: UInt = #line) {
        let intent = MainDeviceIntentPolicy.resolve(text)
        XCTAssertEqual(intent?.tool, "control_glasses", text, file: file, line: line)
        XCTAssertEqual(intent?.expectedArguments, ["action": action], text, file: file, line: line)
        XCTAssertNil(intent?.clarification, file: file, line: line)
    }
    private func clock(_ text: String, _ kind: String, _ value: String, label: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let intent = MainDeviceIntentPolicy.resolve(text)
        XCTAssertEqual(intent?.tool, "set_clock", text, file: file, line: line)
        XCTAssertEqual(intent?.expectedArguments, ["kind":kind,"value":value,"label":label ?? (kind == "alarm" ? "타노시 알람" : "타노시 타이머")], text, file: file, line: line)
        XCTAssertNil(intent?.clarification, file: file, line: line)
    }
    private func clarification(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let intent = MainDeviceIntentPolicy.resolve(text)
        XCTAssertEqual(intent?.tool, "clarify_device_request", text, file: file, line: line)
        XCTAssertEqual(intent?.expectedArguments, [:], text, file: file, line: line)
        XCTAssertFalse(intent?.clarification?.isEmpty ?? true, text, file: file, line: line)
    }
    func testDeviceIntentExplicitPhotoVariants() {
        for text in ["사진찍어줘", "사진 찍어 줘", "사진을 한 장 찍어주세요", "지금 사진 촬영해줘", "사진 촬영 좀 해줘"] { action(text, "photo") }
    }
    func testDeviceIntentExplicitVideoVariants() {
        for text in ["영상촬영해줘", "영상 촬영해 줘", "영상찍어줘", "동영상 촬영해줘", "녹화 시작해줘", "지금 녹화해줘", "영상 촬영 좀 해줘", "동영상 녹화 시작해줘", "동영상 녹화를 시작해줘", "동영상 녹화 좀 시작해줘", "영상 촬영 시작 좀 해줘", "녹화 좀 시작해줘"] { action(text, "start_recording") }
    }
    func testDeviceIntentStopCannotBecomeStart() {
        for text in ["녹화 종료해줘", "녹화종료", "동영상 촬영 정지해줘", "녹화 멈춰줘", "영상 꺼줘", "녹화 종료 좀 해줘"] { action(text, "stop_recording") }
    }
    func testDeviceIntentCompoundMediaOrAdditionalConditionsNeedClarification() {
        for text in ["영상에 나오는 화면을 사진 촬영 좀 해줘", "영상 촬영하고 사진 촬영 좀 해줘", "1시간 동영상 녹화 시작해줘", "4K 동영상 녹화 시작해줘", "영상에 나오는 화면을 사진 찍어줘", "영상 촬영하고 사진 찍어줘", "사진 찍어줘 그리고 영상 촬영해줘", "사진 찍어줘 그리고 사진 찍어줘", "영상을 1시간 촬영해줘", "4K 영상 촬영해줘", "영상 촬영 정지하고 다시 시작해줘"] { clarification(text) }
    }
    func testDeviceIntentCommunicationAndVisualTakePriority() {
        for text in ["엄마한테 영상촬영해줘라고 문자 보내줘", "이게 뭐야", "사진 촬영해서 눈앞 물건 알려줘", "이거 번역해줘"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text), text) }
        XCTAssertEqual(MainDeviceIntentPolicy.communicationIntent("엄마한테 영상촬영해줘라고 문자 보내줘"), "sms")
        XCTAssertEqual(MainDeviceIntentPolicy.communicationIntent("엄마한테 전화 걸어줘"), "call")
        XCTAssertTrue(MainDeviceIntentPolicy.visualRequest("이거 번역해줘"))
    }
    func testDeviceIntentQuotedNegativeHypotheticalAndInformationAreNotCommands() {
        for text in ["사진 찍지 마", "영상 촬영하지 마", "녹화 시작 취소", "알람 맞추지 마", "타이머 설정하지 마", "'영상촬영해줘'", "영상촬영해줘라는 문장을 번역해줘", "영상촬영해줘라고 말하면", "만약 사진 찍어줘", "사진 찍는 방법 알려줘", "녹화 시작할 수 있어", "타이머 설정 방법", "알람 설정해도 되나요", "영상 안 촬영해줘", "영상 촬영 안 해줘", "녹화 안 시작해줘", "타이머 안 설정해줘", "영상 촬영", "사진 촬영", "영상 찍기"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text), text) }
    }
    func testDeviceIntentExactAlarmTimes() {
        clock("오전 7시 알람 맞춰줘", "alarm", "07:00"); clock("오후 일곱 시 반 알람 설정해줘", "alarm", "19:30")
        clock("오전 12시 5분 알람 맞춰줘", "alarm", "00:05"); clock("오후 12시 알람 설정해줘", "alarm", "12:00")
        clock("19시에 알람 맞춰줘", "alarm", "19:00"); clock("07:30 알람 설정해줘", "alarm", "07:30")
        clock("오전 7시에 알람을 맞춰주세요", "alarm", "07:00")
    }
    func testDeviceIntentAlarmSynonymsAndTimeOfDayWords() {
        clock("오전 7시 알림 맞춰줘", "alarm", "07:00"); clock("아침 7시에 알람 맞춰줘", "alarm", "07:00")
        clock("새벽 5시 알람 맞춰줘", "alarm", "05:00"); clock("낮 12시 알람 맞춰줘", "alarm", "12:00")
        clock("저녁 8시 알람 설정해줘", "alarm", "20:00"); clock("밤 11시 알람 맞춰줘", "alarm", "23:00")
        clock("밤 12시 알람 맞춰줘", "alarm", "00:00"); clock("밤 1시 알람 맞춰줘", "alarm", "01:00")
        clock("오후 7:30 알람 설정해줘", "alarm", "19:30"); clock("저녁 일곱 시 반 알람 맞춰줘", "alarm", "19:30")
        clock("내일 오전 7시에 깨워줘", "alarm", "+1 07:00")
    }
    func testDeviceIntentAlarmDayWords() {
        clock("내일 오전 7시 알람 맞춰줘", "alarm", "+1 07:00"); clock("내일 아침 6시 반에 알람 맞춰줘", "alarm", "+1 06:30")
        clock("오늘 밤 11시 알람 맞춰줘", "alarm", "+0 23:00"); clock("모레 오전 9시 알람 설정해줘", "alarm", "+2 09:00")
        clock("내일모레 저녁 8시 알람 맞춰줘", "alarm", "+2 20:00")
        for text in ["내일 알람 맞춰줘", "내일 오늘 7시 알람 맞춰줘", "내일 5분 타이머 맞춰줘", "글피 오전 7시 알람 맞춰줘", "다음 주 오전 7시 알람 설정해줘", "매일 아침 7시 알람 맞춰줘", "평일 오전 7시 알람 맞춰줘"] { clarification(text) }
    }
    func testDeviceIntentRelativeAlarmBecomesCountdown() {
        clock("30분 뒤에 알람 맞춰줘", "timer", "1800", label: "타노시 알람"); clock("1시간 30분 후에 알람 맞춰줘", "timer", "5400", label: "타노시 알람")
        clock("10분 뒤에 약 먹기 알람 맞춰줘", "timer", "600", label: "약 먹기 알람")
        for text in ["뒤에 알람 맞춰줘", "3시간 뒤 오전 7시 알람 맞춰줘", "내일 30분 뒤 알람 맞춰줘", "30분 뒤쯤 알람 맞춰줘", "30분 전에 알람 맞춰줘", "1시간 반 뒤에 알람 맞춰줘", "0분 뒤에 알람 맞춰줘", "25시간 뒤에 알람 맞춰줘"] { clarification(text) }
    }
    func testDeviceIntentAlarmNameIsKeptOnlyWhenSafe() {
        clock("약 먹기 알람 오전 8시에 맞춰줘", "alarm", "08:00", label: "약 먹기 알람"); clock("운동 알람 저녁 7시 맞춰줘", "alarm", "19:00", label: "운동 알람")
        clock("오전7시 약먹기알람설정해줘", "alarm", "07:00", label: "약먹기 알람"); clock("출근 알림 아침 7시 맞춰줘", "alarm", "07:00", label: "출근 알람")
        for text in ["오전7시 진동알람설정해줘", "오전7시 미국시간알람설정해줘", "오전 7시 알람 맞춰줘 소리 크게", "오전 7시 알람 맞춰줘 볼륨 최대"] { clarification(text) }
    }
    func testDeviceIntentNotificationWordIsNotAnAlarmUnlessTimeAndCommand() {
        for text in ["알림 꺼줘", "알림 설정 방법", "카톡 알림 7시에 설정해줘", "오전 7시 알림 설정 방법 알려줘", "푸시 알림 오전 7시 설정해줘", "알림 설정", "문자 알림 켜줘"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text), text) }
        for text in ["오전 7시 알람 취소해줘", "오전 7시 알람 맞추지 마", "알람 끄는 법"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text), text) }
    }
    func testDeviceIntentAlarmPhrasingVariants() {
        clock("13시 알림 맞춰", "alarm", "13:00"); clock("오후 1시 알림", "alarm", "13:00"); clock("오후 1시에 알림 좀 맞춰줄래", "alarm", "13:00")
        clock("오후 1시 알람 맞춰주라", "alarm", "13:00"); clock("오후 1시 알람 맞춰봐", "alarm", "13:00"); clock("오후 1시 알람 맞출래", "alarm", "13:00")
        clock("오후 1시 알람 부탁해", "alarm", "13:00"); clock("오후 1시 알람 부탁드립니다", "alarm", "13:00"); clock("알람 오후 1시 맞춰줘", "alarm", "13:00")
        clock("오후 1시 알림 맞춰줘!!", "alarm", "13:00"); clock("13시 30분 알람 맞춰줘", "alarm", "13:30")
        // A noun that ends in a particle-like syllable must keep it in the name.
        clock("오후 1시에 회의 알림 맞춰줘", "alarm", "13:00", label: "회의 알람"); clock("아이 약 알람 오전 8시 맞춰줘", "alarm", "08:00", label: "아이 약 알람")
        clock("30분 뒤에 알람 맞춰줘", "timer", "1800", label: "타노시 알람")
    }
    func testDeviceIntentNotificationAndEditRequestsAreNotAlarms() {
        for text in ["오후 1시 알림 켜줘", "오후 1시 알림 바꿔줘", "일정 알림 오후 1시 맞춰줘", "캘린더 알림 오후 1시 설정",
                     "오후 1시에 알려줘", "1시간 뒤에 알려줘", "오후 1시에 알림 맞춰줄 수 있어?", "알람 오후 1시로 바꿔줘"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text), text) }
        for text in ["1시 알림 맞춰줘", "오후 1시 알림 맞춰줘 제발", "오후 1시에 회의 있다고 알림 맞춰줘", "오후 1시 알림 두 개 맞춰줘", "13:5 알람 맞춰줘", "오후 1시 알람 5분 전에 울려줘", "오후 1시 알람 맞춰줘 10분마다"] { clarification(text) }
    }
    private func manage(_ text: String, _ action: String, _ target: String, _ value: String = "", kind: String = "alarm", file: StaticString = #filePath, line: UInt = #line) {
        let intent = MainDeviceIntentPolicy.resolve(text)
        XCTAssertEqual(intent?.tool, "manage_clock", text, file: file, line: line)
        XCTAssertEqual(intent?.expectedArguments, ["action": action, "target": target, "value": value, "kind": kind], text, file: file, line: line)
        XCTAssertNil(intent?.clarification, file: file, line: line)
    }
    func testDeviceIntentSeveralAlarmsInOneSentence() {
        clock("오전 7시랑 8시 알람 맞춰줘", "alarm", "07:00;08:00"); clock("오전 7시, 7시 30분 알람 맞춰줘", "alarm", "07:00;07:30")
        clock("오전 7시랑 오후 2시 알람 맞춰줘", "alarm", "07:00;14:00"); clock("아침 7시와 저녁 8시 알람 맞춰줘", "alarm", "07:00;20:00")
        clock("내일 오전 7시랑 8시 알람 맞춰줘", "alarm", "+1 07:00;+1 08:00"); clock("내일 오전 7시랑 모레 오전 8시 알람 맞춰줘", "alarm", "+1 07:00;+2 08:00")
        clock("오후 1시랑 2시 알림 맞춰줘", "alarm", "13:00;14:00"); clock("07:30과 08:30 알람 설정해줘", "alarm", "07:30;08:30")
        clock("오전 7시랑 13시 알람 맞춰줘", "alarm", "07:00;13:00"); clock("오전 7시랑 8시 약 먹기 알람 맞춰줘", "alarm", "07:00;08:00", label: "약 먹기 알람")
        for text in ["1시랑 2시 알림 맞춰줘", "7시랑 8시 알람 맞춰줘", "오전 7시랑 내일 8시 알람 맞춰줘", "오전 7시 오전 7시 알람 맞춰줘", "오전 7시 8시 9시 10시 11시 12시 알람 맞춰줘",
                     "오전 7시랑 8시 알람 맞춰줘 소리 크게", "오전 7시랑 8시 알람 맞춰줘 10분마다", "오전 7시랑 5분 뒤에 알람 맞춰줘", "오전 7시랑 8시 타이머 맞춰줘"] { clarification(text) }
    }
    func testDeviceIntentAlarmListRequests() {
        manage("오늘 알람 보여줘", "list", "day", "+0"); manage("오늘 알림 리스트", "list", "day", "+0"); manage("오늘 알림 리스트로 보여줘", "list", "day", "+0")
        manage("내일 알람 알려줘", "list", "day", "+1"); manage("알람 목록 보여줘", "list", "all"); manage("내 알람 뭐 있어", "list", "all"); manage("알람 확인해줘", "list", "all")
        manage("타이머 목록", "list", "all", kind: "timer"); manage("알람이랑 타이머 보여줘", "list", "all", kind: "any")
        manage("내 알림 불러와", "list", "all"); manage("알림 불러와", "list", "all"); manage("내 알람 불러와줘", "list", "all"); manage("알림 리스트", "list", "all")
        manage("설정해둔 알림 다 불러와", "list", "all"); manage("맞춰둔 알람 보여줘", "list", "all"); manage("내일 알림 불러와", "list", "day", "+1"); manage("모레 알람 가져와", "list", "day", "+2")
        manage("오늘 알림 불러와줘 날짜랑 시간도", "list", "day", "+0"); manage("내 알림 불러와줘 오늘꺼", "list", "day", "+0")
        for text in ["알람 소리 뭐 있어", "카톡 알림 목록 보여줘", "푸시 알림 보여줘", "일정 알림 불러와", "알림 설정해줘", "알림 불러오는 방법", "일정 알림 오늘 보여줘", "알람 목록 보는 방법"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text), text) }
        clarification("다음 주 알람 보여줘")
    }
    func testDeviceIntentAlarmDeleteRequests() {
        manage("오전 7시 알람 삭제해줘", "cancel", "time", "07:00"); manage("오후 1시 알림 삭제해줘", "cancel", "time", "13:00"); manage("내일 오전 7시 알람 삭제", "cancel", "time", "+1 07:00")
        manage("약 먹기 알람 지워줘", "cancel", "name", "약먹기 알람"); manage("운동 알람 삭제", "cancel", "name", "운동 알람")
        manage("내일 알람 지워줘", "cancel", "day", "+1"); manage("내일 알람 전부 삭제해줘", "cancel", "day", "+1")
        manage("알람 전부 삭제해줘", "cancel", "all"); manage("알람 다 지워줘", "cancel", "all")
        manage("방금 만든 알람 삭제해줘", "cancel", "latest"); manage("마지막 알람 지워줘", "cancel", "latest")
        for text in ["알람 삭제해줘", "알람 꺼줘", "타이머 삭제해줘", "7시 알람 삭제해줘", "오전 7시랑 8시 알람 삭제해줘", "알람이랑 타이머 삭제해줘", "오전 7시 알람 삭제해줘 소리도", "오전 7시 알람 전부 삭제해줘"] { clarification(text) }
        for text in ["알람 삭제 방법", "알람 삭제하지 마", "알람 지우는 법", "카톡 알림 삭제해줘", "알림 삭제해줘", "일정 알림 삭제해줘", "오전 7시 알람 취소해줘", "알람 삭제할까"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text), text) }
    }
    func testDeviceIntentManageArgumentsMustEqualWhatWasSaid() {
        let text = "오전 7시 알람 삭제해줘"
        XCTAssertTrue(MainDeviceIntentPolicy.matches(text, tool: "manage_clock", arguments: #"{"action":"cancel","target":"time","value":"07:00","kind":"alarm"}"#))
        for raw in [#"{"action":"cancel","target":"all","value":"","kind":"alarm"}"#, #"{"action":"cancel","target":"time","value":"08:00","kind":"alarm"}"#,
                    #"{"action":"list","target":"all","value":"","kind":"alarm"}"#, #"{"action":"cancel","target":"time","value":"07:00"}"#] { XCTAssertFalse(MainDeviceIntentPolicy.matches(text, tool: "manage_clock", arguments: raw), raw) }
    }
    func testDeviceIntentRelativeTimerAndVerblessAlarmSentences() {
        clock("1분 뒤 타이머 맞춰줘", "timer", "60"); clock("1분 뒤에 타이머 맞춰줘", "timer", "60"); clock("5분 후 타이머", "timer", "300"); clock("1시간 30분 뒤 타이머 설정해줘", "timer", "5400")
        for text in ["1시간 후 5분 타이머 설정해줘", "1분 뒤 타이머 맞춰줘 2분", "25시간 뒤 타이머", "내일 1분 뒤 타이머"] { clarification(text) }
        clock("오늘 오후 1시 10분 약 먹기 알림", "alarm", "+0 13:10", label: "약 먹기 알람"); clock("오후 1시 알림", "alarm", "13:00"); clock("내일 오전 7시 알람", "alarm", "+1 07:00")
        clock("오전 7시 회의 알림", "alarm", "07:00", label: "회의 알람"); clock("12시 34분 알람 맞춰 오후", "alarm", "12:34")
        for text in ["카톡 알림", "일정 오후 1시 알림", "알림"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text), text) }
        clarification("7시 알람")
    }
    func testDeviceIntentContradictoryTimeOfDayNeedsClarification() {
        for text in ["아침 저녁 7시 알람 맞춰줘", "새벽 13시 알람 맞춰줘", "아침 12시 알람 맞춰줘", "저녁 12시 알람 맞춰줘", "오전 오후 7시 알람 맞춰줘", "새벽 25시 알람 맞춰줘", "오후 13:30 알람 설정해줘"] { clarification(text) }
    }
    func testDeviceIntentModelLabelNeverDecidesTheAlarm() {
        let text = "약 먹기 알람 오전 8시에 맞춰줘"
        XCTAssertTrue(MainDeviceIntentPolicy.matches(text, tool: "set_clock", arguments: #"{"kind":"alarm","value":"08:00","label":"마음대로 지은 이름"}"#))
        XCTAssertFalse(MainDeviceIntentPolicy.matches(text, tool: "set_clock", arguments: #"{"kind":"alarm","value":"09:00","label":"약 먹기 알람"}"#))
        XCTAssertFalse(MainDeviceIntentPolicy.matches(text, tool: "set_clock", arguments: #"{"kind":"alarm","value":"+1 08:00","label":"약 먹기 알람"}"#))
    }
    func testDeviceIntentSuggestiveAlarmIsARequestConfirmedOnThePhone() {
        // #377: "맞추죠" is often how the recognizer hears "맞춰줘"; the phone confirmation still guards it.
        let text = "오전 여섯 시에 알람을 맞추죠"
        XCTAssertTrue(MainDeviceIntentPolicy.matches(text, tool: "set_clock", arguments: #"{"kind":"alarm","value":"06:00","label":"타노시 알람"}"#))
        XCTAssertTrue(MainDeviceIntentPolicy.matches("지금부터 2분 타이머 맞춰줘", tool: "set_clock", arguments: #"{"kind":"timer","value":"120","label":"타노시 타이머"}"#))
        XCTAssertNil(MainDeviceIntentPolicy.resolve("어 맞춰줘"))
    }
    func testDeviceIntentAmbiguousUnsupportedAndInvalidAlarmTimes() {
        for text in ["알람 맞춰줘", "알람", "7시에 알람", "7시 알람 맞춰줘", "오전 오후 7시 알람 맞춰줘", "매일 오전 7시 알람 설정해줘", "월요일 19시 알람 설정해줘", "10월 6일 19시 알람 설정해줘", "24시 알람 설정해줘", "오전 13시 알람 설정해줘", "오전 7시 60분 알람 맞춰줘", "119시 알람 맞춰줘", "오전 열세시 알람 맞춰줘", "오전 7시 7분 반 알람 맞춰줘", "07:30 알람 15분 설정해줘", "오전 7시 10분 전에 알람 설정해줘", "다음 주 오전 7시 알람 설정해줘", "오후 7시쯤 알람 맞춰줘"] { clarification(text) }
    }
    func testDeviceIntentExactTimerDuration() {
        clock("5분 타이머 맞춰줘", "timer", "300"); clock("타이머 1시간 2분 3초 설정해줘", "timer", "3723")
        clock("타이머 한 시간 설정해줘", "timer", "3600"); clock("열한 시간 타이머 설정해줘", "timer", "39600")
        clock("24시간 타이머 설정해줘", "timer", "86400"); clock("지금 타이머를 1시간 5분으로 설정해줘", "timer", "3900")
    }
    func testDeviceIntentClockCannotDiscardNumbersNamesOrOptions() {
        for text in ["오전7시 알람맞춰줘18", "오전7시 진동알람설정해줘", "오전7시 미국시간알람설정해줘", "오전7시 알람설정해줘 소리크게", "5분타이머맞춰줘99", "5분진동타이머설정해줘", "타이머1시간5분설정해줘20", "집중5분타이머맞춰줘"] { clarification(text) }
    }
    func testDeviceIntentInvalidPartialAndFractionalTimerNeedsDetails() {
        for text in ["타이머 설정해줘", "타이머", "0초 타이머 맞춰줘", "25시간 타이머 설정해줘", "1.5분 타이머 맞춰줘", "-5분 타이머 설정해줘", "1시간 반 타이머 설정해줘", "1시간 삼십분 타이머 설정해줘", "오전 7시 타이머 설정해줘", "1분 2분 타이머 설정해줘", "1000000초 타이머 맞춰줘", "알람 타이머 설정해줘", "1시간 후 5분 타이머 설정해줘"] { clarification(text) }
    }
    func testDeviceIntentArgumentsRejectWrongActionToolExtraAndDuplicateKeys() {
        let text = "영상촬영해줘"
        XCTAssertTrue(MainDeviceIntentPolicy.matches(text, tool: "control_glasses", arguments: #"{"action":"start_recording"}"#))
        for raw in [#"{"action":"photo"}"#, #"{"action":"stop_recording"}"#, #"{"action":"start_recording","extra":"yes"}"#, #"{"action":"photo","action":"start_recording"}"#, #"{"action":true}"#, "{}", "[]", #"{"action":"start_recording"} {}"#] { XCTAssertFalse(MainDeviceIntentPolicy.matches(text, tool: "control_glasses", arguments: raw), raw) }
        XCTAssertFalse(MainDeviceIntentPolicy.matches(text, tool: "open_feature", arguments: #"{"feature":"camera"}"#))
    }
    func testDeviceIntentClockArgumentsCannotInventTimeKindOrLabel() {
        let text = "오전 7시 알람 맞춰줘"
        XCTAssertTrue(MainDeviceIntentPolicy.matches(text, tool: "set_clock", arguments: #"{"value":"07:00","label":"타노시 알람","kind":"alarm"}"#))
        for raw in [#"{"kind":"alarm","value":"08:00","label":"타노시 알람"}"#, #"{"kind":"timer","value":"25200","label":"타노시 알람"}"#] { XCTAssertFalse(MainDeviceIntentPolicy.matches(text, tool: "set_clock", arguments: raw)) }
    }
    func testDeviceIntentBoundsAndControlCharactersAreRejected() {
        for text in ["", "사진찍어줘\n", "사진\u{0085}찍어줘", String(repeating:"x",count:1_001)+"영상촬영해줘", String(repeating:"😀",count:501)+"사진찍어줘"] { XCTAssertNil(MainDeviceIntentPolicy.resolve(text)) }
    }
    func testDeviceIntentStrictStringObjectHandlesEscapedKeysAndUnicode() {
        XCTAssertEqual(StrictToolStringObject.parse(#" { "a\u0063tion" : "start_recording", "문자":"한글😀\"\\" } "#, maximumUTF16: 200), ["action":"start_recording","문자":"한글😀\"\\"])
        XCTAssertNil(StrictToolStringObject.parse(#"{"action":"photo","a\u0063tion":"start_recording"}"#, maximumUTF16: 200))
        for raw in [#"{"a":"x",}"#, #"{"a":"\q"}"#, #"{"a":"\uD800"}"#, #"{"a":null}"#, #"{"a":{}}"#, #"{"a":1}"#, #"{"a":"x"}//comment"#, "{\"a\":\"x\n\"}", #"{"a":"x" "b":"y"}"#] { XCTAssertNil(StrictToolStringObject.parse(raw, maximumUTF16: 200), raw) }
        XCTAssertNil(StrictToolStringObject.parse(#"{"a":"😀"}"#, maximumUTF16: 9))
    }
    @MainActor func testDeviceClarificationToolReturnsOnlyApplicationAuthoredQuestion() async throws {
        let tools = try MainDeviceClarificationTools()
        XCTAssertEqual(tools.configuration.names, ["clarify_device_request"])
        let result = try await tools.execute(calls: [.init(responseID:"r",callID:"c",name:"clarify_device_request",arguments:"{}")], input:.init(itemID:"u",transcript:"알람 맞춰줘"))
        let body = try JSONSerialization.jsonObject(with: Data(result[0].json.utf8)) as! [String:Any]
        XCTAssertEqual(body["ok"] as? Bool,false); XCTAssertEqual(body["status"] as? String,"clarification_required")
        XCTAssertEqual(body["message"] as? String,MainDeviceIntentPolicy.resolve("알람 맞춰줘")?.clarification)
    }
    @MainActor func testDeviceClarificationToolCannotBeUsedForDirectOrQuotedActions() async throws {
        let tools = try MainDeviceClarificationTools()
        for (text,raw) in [("사진 찍어줘","{}"),("알람 맞춰줘",#"{"time":"07:00"}"#),("'알람 맞춰줘'","{}"),("알람 맞춰줘","[]")] {
            let result = try await tools.execute(calls:[.init(responseID:"r",callID:"c",name:"clarify_device_request",arguments:raw)],input:.init(itemID:"u",transcript:text))
            XCTAssertTrue(result[0].json.contains("explicit_device_clarification_required")); XCTAssertFalse(result[0].json.contains("message"))
        }
    }
}
