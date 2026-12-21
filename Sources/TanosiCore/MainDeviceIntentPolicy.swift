import Foundation

/// Android's bounded device-command grammar. Resolving an intent never executes
/// hardware, opens a screen or stores the spoken request.
public enum MainDeviceIntentPolicy {
    public static let clarificationTool = "clarify_device_request"
    public struct Intent: Equatable, Sendable {
        public let tool: String
        public let expectedArguments: [String: String]
        public let clarification: String?
    }
    public static func resolve(_ text: String) -> Intent? {
        guard (2...1_000).contains(text.utf16.count), !text.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) }) else { return nil }
        let q = replacing(text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingTrailingPunctuation, #"\s+"#, "")
        if let manage = clockManageIntent(q) { return manage }
        guard !has(q, #"["'“”‘’`]|번역|예문|문장|표현|뜻|방법|어떻게|설명|추천|알려|무엇|뭐|가능|되는지|검색|찾아봐|알아봐|라고|라는|만약|가정|라면|한다면|하면|할까|해도|수있|수없|하지마|지마|지말|말아|말고|취소|아니|않|안(?:찍|촬영|녹화|켜|시작|맞|설정|해)|필요없|없이"#),
              communicationIntent(text) == nil, !visualRequest(text) else { return nil }
        let finish = "(?:해줘|해주세요|해주십시오|해|해요|해줄래|해줄래요|해주시겠어요|해주실래요|줘|주세요|줄래|줄래요)?$"
        let requestFinish = "(?:해줘|해주세요|해주십시오|해|해요|해줄래|해줄래요|해주시겠어요|해주실래요)$"
        var media = replacing(q, "^(?:지금|현재|안경카메라로|안경으로|안경|좀)+", "")
        media = replacing(media, "(촬영|녹화|찍어|시작|종료|정지|중지|멈춰|멈추어|그만|꺼)좀(?=" + requestFinish + ")", "$1")
        if full(media, "(?:녹화|영상|동영상)(?:촬영|녹화)?(?:을|를)?(?:종료|정지|중지|멈춰|멈추어|그만|꺼)" + finish) { return glasses("stop_recording") }
        let start = "(?:영상|동영상)(?:을|좀)?(?:(?:촬영|녹화)" + requestFinish + "|(?:촬영|녹화)(?:를)?(?:좀)?(?:시작|켜)" + finish + "|(?:찍어|시작|켜)" + finish + ")"
        if full(media, start) || full(media, "녹화(?:를)?(?:좀)?(?:(?:시작|켜)" + finish + "|" + requestFinish + ")") { return glasses("start_recording") }
        if full(media, "사진(?:을)?(?:한장|좀|하나)?(?:찍어(?:줘|주세요|줄래|줄래요)?|촬영" + requestFinish + ")$") { return glasses("photo") }
        if has(q, "사진|영상|동영상|녹화") && has(media, "(?:찍어(?:줘|주세요|줄래|줄래요)?|(?:촬영|녹화)" + requestFinish + "|(?:시작|종료|정지|중지|멈춰|멈추어|그만|꺼)" + finish + ")$") {
            return clarify("사진 촬영, 영상 녹화 시작, 녹화 종료 중 한 동작만 명확하게 요청해 주세요. 촬영은 저장된 설정을 사용하며 추가 조건은 임의로 바꾸지 않아요.")
        }
        let timeish = has(q, "(?<![0-9])(?:[0-9]{1,2}|열두|열한|일곱|여덟|아홉|다섯|여섯|한|두|세|네|열)시(?!간)|[0-9]{1,2}:[0-9]{2}")
        let notificationNoise = has(q, "문자|카톡|카카오|메시지|메세지|푸시|앱|소리|진동|배지|배너|잠금|방해|권한|일정|캘린더|달력|리마인더|미리알림|이벤트|켜|끄|꺼|삭제|바꿔|변경|수정")
        let alarmWord = q.contains("알람") || (q.contains("알림") && timeish && !notificationNoise)
        let wake = q.contains("깨워") && timeish && !q.contains("알람")
        let alarm = alarmWord || wake, timer = q.contains("타이머")
        let shorthand = full(q, "(?:알람|알림|타이머)") || full(q, "(?:오전|오후|아침|새벽|저녁|낮|점심|밤)?[0-9:가-힣]+(?:시|분|초)(?:에|짜리)?(?:알람|알림|타이머)")
        // "오늘 오후 1시 10분 약 먹기 알림" — a time plus a closing 알람/알림 is itself the request.
        let nounEnding = (alarm && timeish && (q.hasSuffix("알람") || q.hasSuffix("알림"))) || (timer && q.hasSuffix("타이머") && has(q, "[0-9]+(?:시간|분|초)"))
        guard (alarm || timer) && (has(q, "맞춰|맞추어|맞추죠|맞출래|설정|시작|켜|해줘|해주세요|잡아|울려|깨워|등록|예약|추가|만들어|부탁") || shorthand || nounEnding) else { return nil }
        if alarm && timer { return clarify("알람과 타이머 중 어떤 것을 설정할까요?") }
        let dayWords = groups(q, "내일모레|모레|내일|오늘").map { $0[0] }
        let scanned = scanClockTokens(q)
        let multipleTimes = alarm && scanned.times.count >= 2 && !has(q, "(?:시간|분|초)(?:후|뒤)")
        if dayWords.count > 1 && !multipleTimes { return clarify("날짜는 오늘·내일·모레 중 하나만 말씀해 주세요.") }
        if has(q, "어제|그제|그저께|엊그제|글피|그글피|이틀|사흘|나흘|이번|다음|올해|내년|날짜|요일|매일|매주|매월|반복|주말|평일|(?:월|화|수|목|금|토|일)요일|[0-9]+(?:년|월|일)") { return clarify("이 기능은 오늘·내일·모레 외의 날짜나 반복 조건은 전달하지 못해요. 날짜 없이 시각만, 또는 오늘·내일·모레와 시각으로 요청해 주세요.") }
        if timer && !dayWords.isEmpty { return clarify("타이머에는 날짜를 쓸 수 없어요. 몇 시간·분·초 동안인지만 알려 주세요.") }
        if has(q, "(?:시간|시|분|초)전|미리|앞당|늦춰|쯤|정도") { return clarify("지연·상대 시각·대략적인 시간을 그대로 설정할 수 없어요. 정확한 알람 시각이나 타이머 기간을 알려 주세요.") }
        let relative = has(q, "(?:시간|분|초)(?:후|뒤)")
        let relativeTimer = timer && relative && !has(q, "(?:후|뒤).*[0-9]")
        if has(q, "(?:시간|시|분|초)(?:후|뒤)") && !(alarm && relative) && !relativeTimer { return clarify("지연·상대 시각·대략적인 시간을 그대로 설정할 수 없어요. 정확한 알람 시각이나 타이머 기간을 알려 주세요.") }
        if has(q, "[0-9][.,][0-9]|-[0-9]|마이너스|음수|스물|서른|마흔|쉰|예순|일흔|여든|아흔|십|백|천|열세|열네|열다섯|열여섯|열일곱|열여덟|열아홉") { return clarify("시각이나 기간을 정수 숫자로 다시 알려 주세요.") }
        if timer { return timerIntent(q) }
        let chunk = relative ? alarmName(text, relative: true) : alarmName(text, relative: false)
        if multipleTimes { return multiAlarmIntent(q, scanned: scanned, name: chunk) }
        if relative { return relativeAlarmIntent(q, dayWords: dayWords, name: chunk) }
        return alarmIntent(q, dayWord: dayWords.first, name: chunk, wake: wake)
    }
    public static func matches(_ text: String, tool: String, arguments: String) -> Bool {
        guard let intent = resolve(text), intent.tool == tool,
              let values = StrictToolStringObject.parse(arguments, maximumUTF16: 2_000) else { return false }
        var actual = values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var expected = intent.expectedArguments
        // The alarm name is taken from what the user said; a model-chosen label never decides the action.
        if tool == "set_clock", actual["label"] != nil { actual["label"] = nil; expected["label"] = nil }
        return actual == expected
    }
    // Shared priority predicates are pure and do not connect inspect_view/phone_action.
    static func visualRequest(_ text: String) -> Bool {
        // #377: a question about the ability ("말로 사진 촬영을 할 수 있냐") is not a request to take one.
        guard (2...1_000).contains(text.utf16.count), !has(text, #"하지\s*마|말고|취소|찍지|촬영하지|보내지|필요\s*없|할\s*수\s*있|할\s*수\s*없|가능해|가능한가|되나요|할\s*줄"#) else { return false }
        if has(text, #"라고\s*(하면|말하면|했|하|말해)|라는\s*(말|문장|표현|예문)|방금\s*(말|답)|이전\s*(말|답)|네\s*(말|답변)|너의\s*(말|답변)|이\s*(문장|단어|답변|대답|오류|에러)"#) { return false }
        if has(text, #"(?:이|저|그)(?:게|건|거|것[은이]?)\s*(?:뭐|무엇|뭔지)"#) || has(text, #"(?:이|저|그)(?:거|것)\s*(?:좀\s*)?(?:해석|번역|읽어|설명)"#) { return true }
        return has(text, #"보이는|눈앞|앞에|(?:이|저|그)\s*(글자|간판|메뉴|물건|제품|사진|장면)|카메라|촬영"#) && has(text, "알려|설명|뭐|무엇|읽어|번역|해석|확인")
    }
    static func communicationIntent(_ text: String) -> String? {
        let smsImperative = has(text, #"(문자|SMS|sms).{0,100}(보내\s*(줘|주세요)|전송해\s*(줘|주세요)|써\s*줘|작성해\s*줘)[.!?\s]*$"#)
        let cancelled = full(text.trimmingCharacters(in: .whitespacesAndNewlines), #"(?:(아니|그거|전화|문자|발신|전송)\s*)*취소(해\s*줘|해\s*주세요|해|해주세요|해요)?[.!?\s]*"#) || (!smsImperative && has(text, #"하지\s*마|걸지\s*마|보내지\s*마"#))
        if cancelled || has(text, #"^\s*(만약|예를\s*들어)"#) { return nil }
        if smsImperative { return "sms" }
        if has(text, #"번역|예문|뜻|방법|어떻게|검색|찾아봐|라고\s*(말|하면|했)|라면|만약|수\s*있"#) { return nil }
        let call = has(text, #"전화.{0,12}(걸어|걸게|해\s*줘|해주세요|연결|부탁|넣어|해\s*(?:요|봐)?[.!\s]*$)|통화.{0,8}(해\s*줘|연결)"#)
        let sms = has(text, #"(문자|SMS|sms).{0,100}(보내|전송|써\s*줘|작성)"#)
        return call == sms ? nil : call ? "call" : "sms"
    }
    private static func glasses(_ action: String) -> Intent { .init(tool: "control_glasses", expectedArguments: ["action": action], clarification: nil) }
    private static func clarify(_ message: String) -> Intent { .init(tool: clarificationTool, expectedArguments: [:], clarification: message) }
    private static func clock(_ kind: String, _ value: String, label: String? = nil) -> Intent { .init(tool: "set_clock", expectedArguments: ["kind": kind, "value": value, "label": label ?? (kind == "alarm" ? "타노시 알람" : "타노시 타이머")], clarification: nil) }
    private static func extras(_ q: String, tokens: [String]) -> Bool {
        let remaining = tokens.sorted { $0.count > $1.count }.reduce(q) { $0.replacingOccurrences(of: $1, with: "") }
        return !replacing(remaining, "지금부터|부터|동안|맞추죠|오전|오후|아침|새벽|저녁|낮|점심|밤|오늘|내일모레|내일|모레|후|뒤|알람|알림|깨워|등록|예약|추가|만들어|타이머|맞추어|맞춰|설정|시작|잡아|울려|켜|부탁드립니다|부탁드려요|부탁해요|부탁해|맞출래|맞춰주라|주라|봐|해주십시오|해주시겠어요|해주실래요|해줄래요|해줄래|해주세요|해줘|해요|주세요|줄래요|줄래|줘|해|좀|지금|현재|으로|짜리|을|를|에|로", "").isEmpty
    }
    struct ParsedTime { let raw: Int; let minute: Int; let viaColon: Bool; let period: String?; let inherited: Bool; let day: String? }
    /// Reads "내일 오전 7시랑 8시" left to right. A day or period word applies to the times after it; a new day word
    /// after a time clears the period (it is never guessed across days).
    static func scanClockTokens(_ q: String) -> (times: [ParsedTime], consumed: [String]) {
        let pattern = "(내일모레|모레|내일|오늘)|(" + periodPattern + ")|(?<![0-9])([0-9]{1,2}):([0-9]{2})(?![0-9])|(?<![0-9])([0-9]{1,2}|" + hourWords + ")시(?!간)(?:([0-9]{1,2})분|(반))?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return ([], []) }
        var times: [ParsedTime] = [], consumed: [String] = [], day: String?, period: String?, explicit = false
        for match in regex.matches(in: q, range: NSRange(q.startIndex..., in: q)) {
            func group(_ i: Int) -> String? { Range(match.range(at: i), in: q).map { String(q[$0]) } }
            guard let whole = group(0) else { continue }
            consumed.append(whole)
            if let word = group(1) { day = word; if !times.isEmpty { period = nil; explicit = false } }
            else if let word = group(2) { period = word; explicit = true }
            else if let hour = group(3).flatMap({ Int($0) }), let minute = group(4).flatMap({ Int($0) }) {
                times.append(.init(raw: hour, minute: minute, viaColon: true, period: period, inherited: period != nil && !explicit, day: day)); explicit = false
            } else if let word = group(5), let hour = number(word) {
                let minute = group(6).flatMap { Int($0) } ?? (group(7) != nil ? 30 : 0)
                times.append(.init(raw: hour, minute: minute, viaColon: false, period: period, inherited: period != nil && !explicit, day: day)); explicit = false
            }
        }
        return (times, consumed)
    }
    private static func dayOffset(_ word: String?) -> Int? { ["오늘": 0, "내일": 1, "모레": 2, "내일모레": 2][word ?? ""] }
    /// "HH:mm" (24h) for one parsed time, or the reason it cannot be understood.
    static func timeValue(_ time: ParsedTime) -> (value: String?, error: String?) {
        guard (0...59).contains(time.minute) else { return (nil, "유효한 알람 시각을 00:00부터 23:59 사이로 알려 주세요.") }
        let period = (time.inherited && !(1...12).contains(time.raw)) ? nil : time.period
        let hour: Int
        if let period {
            guard (1...12).contains(time.raw), let value = Self.hour(time.raw, period: period) else { return (nil, "'\(period) \(time.raw)시'는 시간대와 시각이 맞지 않아요. 오전·오후를 붙여 다시 알려 주세요.") }
            hour = value
        } else if time.viaColon ? (0...23).contains(time.raw) : ((13...23).contains(time.raw) || time.raw == 0) { hour = time.raw }
        else { return (nil, "오전과 오후 중 언제인지 시각마다 알려 주세요. 예: 오전 7시, 저녁 8시") }
        return (String(format: "%02d:%02d", hour, time.minute), nil)
    }
    private static func multiAlarmIntent(_ q: String, scanned: (times: [ParsedTime], consumed: [String]), name: String?) -> Intent {
        guard scanned.times.count <= 5 else { return clarify("한 번에 최대 5개까지 알람을 맞출 수 있어요. 나눠서 말씀해 주세요.") }
        var values: [String] = []
        for time in scanned.times {
            let parsed = timeValue(time)
            guard let value = parsed.value else { return clarify(parsed.error ?? "알람 시각을 다시 알려 주세요.") }
            values.append(dayOffset(time.day).map { "+\($0) " + value } ?? value)
        }
        guard Set(values).count == values.count else { return clarify("같은 시각이 두 번 들어 있어요. 시각을 다시 확인해 주세요.") }
        let nameToken = name.map { $0.replacingOccurrences(of: " 알람", with: "").replacingOccurrences(of: " ", with: "") }
        let delimiters = ["이랑", "랑", "하고", "그리고", "및", "와", "과", ",", "，"]
        if extras(q, tokens: scanned.consumed + (nameToken.map { [$0] } ?? []) + delimiters) { return clarify("여러 알람은 시각만 나열해 주세요. 추가 숫자·옵션은 임의로 생략하지 않아요. 예: 오전 7시랑 8시 알람 맞춰줘") }
        return clock("alarm", values.joined(separator: ";"), label: name)
    }
    /// 알람 조회·삭제 ("오늘 알람 보여줘", "오전 7시 알람 삭제해줘"). Read-only list or confirmed deletion of Tanosi-owned alarms.
    private static func clockManageIntent(_ q: String) -> Intent? {
        let alarmW = q.contains("알람"), timerW = q.contains("타이머"), noticeW = q.contains("알림")
        guard alarmW || timerW || noticeW else { return nil }
        let existing = replacing(q, "(?:설정|맞춰|맞추어|등록|예약|만들어|추가)(?:해둔|해놓은|해논|해놨던|했던|한|둔|놓은|된)|만든", "")
        if has(existing, #"["'“”‘’`]|번역|예문|문장|표현|뜻|방법|어떻게|설명|추천|가능|되는지|수있|수없|하지마|지마|지말|말아|말고|만약|가정|라면|한다면|할까|해도|않|필요없|라고|라는|법(?:$|[을이은는])|맞춰|맞추|설정|만들|추가|등록|소리|진동|볼륨|벨|음악|노래|앱|가격|얼마|스펙|사양|종류|브랜드|리뷰|후기|무료|유료|다운|비교|순위"#) { return nil }
        let noisy = has(q, "문자|카톡|카카오|메시지|메세지|푸시|앱|배지|배너|잠금|방해|권한|일정|캘린더|달력|리마인더|미리알림|이벤트")
        if !alarmW && !timerW && (noisy || !(has(q, "오늘|내일|모레|예약|타노시|방금|마지막|최근|불러|가져|목록|리스트|보여|확인|조회|내알림|나의알림|전체|모든|전부") || !scanClockTokens(q).times.isEmpty)) { return nil }
        let deleteVerb = has(q, "삭제|지워|지우|없애|제거|해제|꺼줘|꺼주세요|꺼요|(?<![늘일레])꺼$|끄기")
        let listVerb = has(q, "보여|알려|목록|리스트|뭐|무엇|몇|있어|있나|있는|확인|읽어|조회|말해|불러|가져|띄워|열어")
        guard deleteVerb || listVerb else { return nil }
        let kind = alarmW && timerW ? "any" : timerW ? "timer" : "alarm"
        let days = groups(q, "내일모레|모레|내일|오늘").map { $0[0] }
        let scanned = scanClockTokens(q)
        // When listing, "날짜랑 시간도 보여줘" only asks for more detail; every listing already includes day and time.
        let datePhrases = deleteVerb ? q : replacing(q, "(?:날짜|시각|시간)(?:랑|이랑|와|과|하고|도|까지|를|을)?", "")
        if has(datePhrases, "어제|그제|그저께|엊그제|글피|이틀|사흘|나흘|이번|다음|올해|내년|날짜|요일|매일|매주|매월|반복|주말|평일|[0-9]+(?:년|월|일)") {
            return clarify("오늘·내일·모레 또는 전체 알람만 다룰 수 있어요. 날짜를 다시 알려 주세요.")
        }
        if days.count > 1 { return clarify("날짜는 오늘·내일·모레 중 하나만 말씀해 주세요.") }
        func manage(_ action: String, _ target: String, _ value: String = "") -> Intent {
            .init(tool: "manage_clock", expectedArguments: ["action": action, "target": target, "value": value, "kind": kind], clarification: nil)
        }
        if !deleteVerb {
            if !scanned.times.isEmpty { return nil }
            if let day = days.first, let offset = dayOffset(day) { return manage("list", "day", "+\(offset)") }
            return manage("list", "all")
        }
        if alarmW && timerW { return clarify("알람과 타이머 중 무엇을 삭제할까요?") }
        let nameChunk = alarmName(q: q)
        let scope = has(q, "전부|모두|전체|싹|모든|다")
        let latest = has(q, "방금|마지막|최근")
        let nameToken = nameChunk.map { [$0.replacingOccurrences(of: " 알람", with: "")] } ?? []
        let tokens = nameToken + scanned.consumed + days + ["삭제", "지워", "지우", "없애", "제거", "해제", "꺼줘", "꺼주세요", "꺼요", "꺼", "끄기", "전부", "모두", "전체", "싹", "모든", "다", "방금", "마지막", "최근", "만든", "목록", "리스트", "에서", "의", "개"]
        func finish(_ intent: Intent) -> Intent { extras(q, tokens: tokens) ? clarify("삭제 대상을 정확히 알 수 없어요. '오전 7시 알람 삭제', '내일 알람 삭제', '방금 만든 알람 삭제', '알람 전부 삭제'처럼 하나만 알려 주세요.") : intent }
        if scanned.times.count > 1 { return clarify("삭제할 알람은 한 번에 하나의 시각으로 알려 주세요. 여러 개는 '알람 전부 삭제'를 쓰세요.") }
        if let time = scanned.times.first {
            if scope || latest { return clarify("시각과 '전부·방금'을 함께 쓰면 어떤 알람인지 알 수 없어요. 하나만 알려 주세요.") }
            if kind == "timer" { return clarify("타이머는 시각으로 삭제할 수 없어요. '타이머 삭제'라고 말씀해 주세요.") }
            let parsed = timeValue(time)
            guard let value = parsed.value else { return clarify(parsed.error ?? "삭제할 알람 시각을 다시 알려 주세요.") }
            return finish(manage("cancel", "time", dayOffset(time.day).map { "+\($0) " + value } ?? value))
        }
        if latest { return finish(manage("cancel", "latest")) }
        if scope { return finish(manage("cancel", days.isEmpty ? "all" : "day", days.first.flatMap(dayOffset).map { "+\($0)" } ?? "")) }
        if let offset = days.first.flatMap(dayOffset) { return finish(manage("cancel", "day", "+\(offset)")) }
        if let name = nameChunk, kind != "timer" { return finish(manage("cancel", "name", name)) }
        return clarify("어떤 알람을 삭제할까요? '오전 7시 알람', '내일 알람', '약 먹기 알람', '방금 만든 알람', '알람 전부'처럼 알려 주세요.")
    }
    /// Name before "알람" in a delete request ("약 먹기 알람 삭제해줘"); nil for generic words.
    private static func alarmName(q: String) -> String? {
        guard let range = q.range(of: "알람|알림", options: .regularExpression) else { return nil }
        var name = String(q[..<range.lowerBound])
        name = replacing(name, "^(?:지금|좀|내|나의|타노시|예약된|예약한|등록된)", "")
        name = replacing(name, "(?:에서|의|을|를|은|는|이|가)$", "")
        guard (1...30).contains(name.count), has(name, "^[가-힣A-Za-z0-9]+$"),
              !has(name, "삭제|지워|지우|없애|제거|해제|전부|모두|전체|방금|마지막|최근|오늘|내일|모레|오전|오후|아침|새벽|저녁|낮|점심|밤|시|분|초|목록|리스트|보여|알려|확인") else { return nil }
        return name + " 알람"
    }
    private static let periodPattern = "오전|오후|아침|새벽|저녁|낮|점심|밤"
    private static let hourWords = "열두|열한|일곱|여덟|아홉|다섯|여섯|한|두|세|네|열"
    /// Hour on a 24h clock for a spoken 1...12 hour and a time-of-day word; nil when the words contradict each other.
    private static func hour(_ raw: Int, period: String) -> Int? {
        switch period {
        case "오전", "새벽": return (1...12).contains(raw) ? raw % 12 : nil
        case "아침": return (1...11).contains(raw) ? raw : nil
        case "오후", "낮", "점심": return (1...12).contains(raw) ? raw % 12 + 12 : nil
        case "저녁": return (1...11).contains(raw) ? raw + 12 : nil
        case "밤": return (6...11).contains(raw) ? raw + 12 : raw == 12 ? 0 : (1...5).contains(raw) ? raw : nil
        default: return nil
        }
    }
    /// A user-spoken alarm name such as "약 먹기" in "약 먹기 알람 오전 8시에 맞춰줘". nil when absent or unusable.
    private static func alarmName(_ text: String, relative: Bool) -> String? {
        var t = replacing(text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingTrailingPunctuation, #"\s+"#, " ")
        let stripped = [#"내일모레|모레|내일|오늘"#, "(?:" + periodPattern + ")", #"[0-9]{1,2}\s*:\s*[0-9]{2}"#,
                        "(?:[0-9]{1,6}|" + hourWords + #")\s*(?:시간|분|초)\s*(?:후|뒤)?"#,
                        "(?:[0-9]{1,2}|" + hourWords + #")\s*시(?:\s*(?:[0-9]{1,2}\s*분|반))?"#, #"(?:후|뒤)(?=\s|에|$)"#, #"(?<=\s|^)(?:이랑|랑|하고|그리고|및|와|과)(?=\s|$)"#, #"[,，]"#]
        for pattern in stripped { t = replacing(t, pattern, " ") }
        guard let range = t.range(of: "알람|알림", options: .regularExpression) else { return nil }
        var name = String(t[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
        name = replacing(name, #"^(?:(?:에는|에)(?:\s+|$))?(?:지금|좀|새로운|새로|새)?\s*"#, "")
        name = replacing(name, #"\s+(?:에는|에|으로|로|을|를|은|는|의|이|가)$"#, "")
        name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.count <= 30, has(name, #"^[가-힣A-Za-z0-9 ]+$"#),
              !has(name, "맞춰|맞추|맞출|설정|켜|해줘|해주|잡아|울려|깨워|등록|예약|추가|만들|시작|줘|부탁|있|없|다고|라고|하고|해서|인데|진동|무음|소리|볼륨|크게|작게|벨|반복|스누즈|시간|미국|한국|현지"),
              !["지금", "좀", "나", "저", "내", "그", "이", "하나", "한개", "타노시"].contains(name) else { return nil }
        return name + " 알람"
    }
    private static func alarmIntent(_ q: String, dayWord: String?, name: String?, wake: Bool) -> Intent {
        let colon = groups(q, "(?<![0-9])([0-9]{1,2}):([0-9]{2})(?![0-9])")
        let hours = groups(q, "(?<![0-9])([0-9]{1,2}|" + hourWords + ")시(?!간)")
        guard colon.count + hours.count == 1 else { return clarify("알람을 몇 시에 맞출까요? 오전·오후 또는 24시간 시각으로 알려 주세요.") }
        let periods = Set(groups(q, periodPattern).map { $0[0] })
        if periods.count > 1 { return clarify(periods.isSuperset(of: ["오전", "오후"]) ? "오전과 오후 중 어느 시각인가요?" : "시간대는 하나만 말씀해 주세요. 예: 아침 7시, 저녁 8시") }
        let period = periods.first
        let hour: Int, minute: Int
        if let time = colon.first {
            if has(q.replacingOccurrences(of: time[0], with: ""), "시간|시|분|초|반") { return clarify("알람 시각을 하나의 시와 분으로 알려 주세요.") }
            let raw = Int(time[1])!; minute = Int(time[2])!
            if let period {
                guard (1...12).contains(raw), let value = Self.hour(raw, period: period) else { return clarify("'오전 7:30'처럼 1~12시와 시간대를 맞춰 알려 주시거나, 24시간 시각은 '07:30'처럼 알려 주세요.") }
                hour = value
            } else { hour = raw }
        } else {
            guard let raw = number(hours[0][1]) else { return clarify("알람 시각을 숫자로 다시 알려 주세요.") }
            let minutes = groups(q, "(?<![0-9])([0-9]{1,2})분")
            if minutes.count > 1 || (q.contains("분") && minutes.isEmpty) || q.contains("초") { return clarify("알람은 시와 분 하나씩으로 알려 주세요.") }
            if q.contains("반") {
                if !minutes.isEmpty { return clarify("알람의 분을 하나로 알려 주세요.") }
                minute = 30
            } else { minute = minutes.first.flatMap { Int($0[1]) } ?? 0 }
            if let period {
                guard (1...12).contains(raw) else { return clarify("오전·오후 시각은 1시부터 12시 사이로 알려 주세요.") }
                guard let value = Self.hour(raw, period: period) else { return clarify("'\(period) \(raw)시'는 시간대와 시각이 맞지 않아요. 오전·오후를 붙여 다시 알려 주세요.") }
                hour = value
            } else if (13...23).contains(raw) || raw == 0 { hour = raw }
            else { return clarify("오전과 오후 중 언제 알람을 맞출까요?") }
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return clarify("유효한 알람 시각을 00:00부터 23:59 사이로 알려 주세요.") }
        let tokens = (name.map { [$0.replacingOccurrences(of: " 알람", with: "").replacingOccurrences(of: " ", with: "")] } ?? [])
            + colon.map { $0[0] } + hours.map { $0[0] } + groups(q, "(?<![0-9])[0-9]{1,2}분").map { $0[0] } + ["반"] + (dayWord.map { [$0] } ?? [])
        if extras(q, tokens: tokens) { return clarify("추가 숫자·시간대·옵션은 임의로 생략하지 않아요. 날짜와 이름 외 추가 조건 없이 알람 시각 하나만 알려 주세요.") }
        let value = String(format: "%02d:%02d", hour, minute)
        let offset = ["오늘": 0, "내일": 1, "모레": 2, "내일모레": 2][dayWord ?? ""]
        return clock("alarm", offset.map { "+\($0) " + value } ?? value, label: name)
    }
    /// "30분 뒤에 알람" is an alarm that rings after a fixed duration, so it is scheduled as a countdown.
    private static func relativeAlarmIntent(_ q: String, dayWords: [String], name: String?) -> Intent {
        if !dayWords.isEmpty || has(q, periodPattern + "|:|시(?!간)") { return clarify("'30분 뒤'처럼 지금부터의 시간으로만, 또는 날짜와 시각으로만 알려 주세요. 둘을 섞으면 설정하지 않아요.") }
        let durations = groups(q, "(?<![0-9])([0-9]{1,6}|" + hourWords + ")(시간|분|초)")
        if durations.isEmpty || Set(durations.map { $0[2] }).count != durations.count { return clarify("몇 시간·분·초 뒤에 울릴지 알려 주세요.") }
        if has(q, "반") { return clarify("알람의 시간은 정수 시간·분·초로 알려 주세요.") }
        let unmatched = durations.reduce(q) { $0.replacingOccurrences(of: $1[0], with: "") }
        if has(unmatched, "시간|분|초|시") { return clarify("시간 길이를 정수 숫자로 다시 알려 주세요.") }
        let nameToken = name.map { $0.replacingOccurrences(of: " 알람", with: "").replacingOccurrences(of: " ", with: "") }
        if extras(q, tokens: (nameToken.map { [$0] } ?? []) + durations.map { $0[0] }) { return clarify("추가 숫자·옵션은 임의로 생략하지 않아요. 이름 외 추가 조건 없이 몇 분 뒤인지만 알려 주세요.") }
        let seconds = durations.reduce(0) { $0 + (number($1[1]) ?? 0) * ($1[2] == "시간" ? 3_600 : $1[2] == "분" ? 60 : 1) }
        guard (1...86_400).contains(seconds) else { return clarify("지금부터 1초 이상 24시간 이하로 알려 주세요.") }
        return clock("timer", String(seconds), label: name ?? "타노시 알람")
    }
    private static func timerIntent(_ q: String) -> Intent {
        if has(q, "오전|오후|시각|[0-9]:|반") { return clarify("타이머를 몇 시간·분·초 동안 설정할까요?") }
        let durations = groups(q, "(?<![0-9])([0-9]{1,6}|열두|열한|일곱|여덟|아홉|다섯|여섯|한|두|세|네|열)(시간|분|초)")
        if durations.isEmpty || Set(durations.map { $0[2] }).count != durations.count { return clarify("타이머를 몇 시간·분·초로 맞출까요?") }
        let unmatched = durations.reduce(q) { $0.replacingOccurrences(of: $1[0], with: "") }
        if has(unmatched, "시간|분|초") { return clarify("타이머의 모든 기간을 정수 숫자로 다시 알려 주세요.") }
        if extras(q, tokens: durations.map { $0[0] }) { return clarify("추가 숫자·이름·옵션은 임의로 생략하지 않아요. 추가 조건 없이 타이머 기간 하나만 알려 주세요.") }
        let seconds = durations.reduce(0) { $0 + (number($1[1]) ?? 0) * ($1[2] == "시간" ? 3_600 : $1[2] == "분" ? 60 : 1) }
        guard (1...86_400).contains(seconds) else { return clarify("타이머는 1초부터 24시간 사이로 알려 주세요.") }
        return clock("timer", String(seconds))
    }
    private static func number(_ value: String) -> Int? { Int(value) ?? ["한":1,"두":2,"세":3,"네":4,"다섯":5,"여섯":6,"일곱":7,"여덟":8,"아홉":9,"열":10,"열한":11,"열두":12][value] }
    private static func has(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
    private static func full(_ text: String, _ pattern: String) -> Bool { has(text, "\\A(?:" + pattern + ")\\z") }
    private static func replacing(_ text: String, _ pattern: String, _ replacement: String) -> String { text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression) }
    private static func groups(_ text: String, _ pattern: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }
}

private extension String {
    var trimmingTrailingPunctuation: String {
        var value = self
        while let last = value.last, ".?!。？！".contains(last) { value.removeLast() }
        return value
    }
}
