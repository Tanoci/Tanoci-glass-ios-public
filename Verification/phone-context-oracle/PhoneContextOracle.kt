import com.keione.smartglasses.context.ingestion.*
import com.keione.smartglasses.context.extraction.KoreanRoleLexicon
import java.time.ZoneId

fun json(value: Any?): String = when (value) {
    null -> "null"
    is String -> "\"" + value.map { c -> when (c) {
        '"' -> "\\\""; '\\' -> "\\\\"; else -> if (c.code < 32) "\\u%04x".format(c.code) else c.toString()
    }}.joinToString("") + "\""
    is Number, is Boolean -> value.toString()
    is Map<*, *> -> value.entries.joinToString(",", "{", "}") { json(it.key.toString()) + ":" + json(it.value) }
    is Iterable<*> -> value.joinToString(",", "[", "]") { json(it) }
    else -> error("Unknown JSON field ${value.javaClass}")
}
fun main() {
    val cases = mutableListOf<Map<String, Any?>>()
    val now = 1785121200000L
    fun event(title: String, place: String? = null, allDay: Boolean = false, hour: Int = 19) =
        CalendarEventSample(title, 1785081600000L + hour * 3600000L, 1785085200000L + hour * 3600000L, allDay, place)
    fun run(name: String, events: List<CalendarEventSample> = emptyList(), contacts: List<ContactSample> = emptyList(), zone: String = "Asia/Seoul") {
        val result = PhoneContextDerivation.derive(events, contacts, now, ZoneId.of(zone))
        cases += mapOf("name" to name, "nowMS" to now, "zone" to zone,
            "events" to events.map { mapOf("title" to it.title, "startMS" to it.startMillis, "allDay" to it.isAllDay, "location" to it.location) },
            "contacts" to contacts.map { mapOf("displayName" to it.displayName, "starred" to it.isStarred) },
            "plans" to result.plans.map { p -> mapOf("predicate" to p.predicate.name,
                "entity" to p.objectEntity?.let { mapOf("type" to it.type.name, "name" to it.canonicalName, "importance" to it.importance, "aliases" to it.aliases.toList()) },
                "value" to p.valueText, "confidence" to p.confidence, "observedText" to p.observedText,
                "source" to p.sourceType.name, "scope" to p.temporalScope.name, "expiresMS" to p.expiresAt) })
    }
    run("empty")
    for (count in 1..10) run("repeat-$count", List(count) { event("필라테스", "판교 테크원") })
    for (title in listOf("제목 없는 일정", " 새 일정 ", "일정", "미정", "TBD", "12345", "!@#$", "a", "가".repeat(30), "가".repeat(31), "𐐀𐐁", "가" + "😀".repeat(14), "가" + "😀".repeat(15), "\u0085요가\u0085", "\u00a0요가\u00a0")) {
        run("title-${cases.size}", List(3) { event(title) })
    }
    for (place in listOf("a", "장".repeat(40), "장".repeat(41), "123", "\u0085장소\u0085")) run("place-${cases.size}", List(3) { event("x", place, true) })
    run("frequency", listOf(event(" Yoga "), event("yoga"), event("yoga")))
    run("canonical-tie", listOf(event("Yoga"), event("yoga"), event("YOGA")))
    run("group-tie", listOf("요가", "수영", "수영", "요가", "수영", "요가").map { event(it) })
    run("nfd-distinct", listOf(event("가족"), event("가족"), event("가족")))
    run("ascii-whitespace", listOf(event("Team Meet"), event("Team\tMeet"), event("Team\nMeet")))
    run("nbsp-distinct", listOf(event("Team Meet"), event("Team Meet"), event("Team\u00a0Meet")))
    for (hour in 0..23) for (zone in listOf("Asia/Seoul", "UTC", "America/New_York")) {
        run("slot-$hour-$zone", List(6) { event("모임 $it", hour=hour) }, zone=zone)
    }
    run("slot-tie", listOf(19,19,19,8,8,8).mapIndexed { i,h -> event("모임$i",hour=h) })
    run("slot-spread", listOf(8,12,15,19,22,7).mapIndexed { i,h -> event("모임$i",hour=h) })
    run("all-day", List(6) { event("광복절", "판교", true) })
    for (term in KoreanRoleLexicon.TERMS) for (name in term.variants) run("role-$name", contacts=listOf(ContactSample(name, true)))
    for (name in listOf("큰이모", "우리엄마", "엄마손칼국수판교점", "김철수", "큰아빠", "외삼촌", "우리친한엄마", "😀엄마", "😀😀엄마", "\u00a0 우리 엄마 \t", "우리\u00a0\u00a0엄마", "엄마")) {
        run("role-boundary-${cases.size}", contacts=listOf(ContactSample(name, false)))
    }
    run("starred", contacts=listOf(ContactSample("김민수",true), ContactSample("스팸업체",false)))
    run("caps", (0..15).flatMap { n -> List(3) { event("활동$n", "장소$n") } },
        List(13) { ContactSample("엄마",true) } + (0..19).map { ContactSample("지인$it",true) })
    println(json(cases))
}
