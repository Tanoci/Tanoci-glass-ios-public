import XCTest
@testable import TanosiCore

final class GlassesSpeechLoudnessTests: XCTestCase {
    private func pcm(_ values: [Int16]) -> Data {
        Data(values.flatMap { value -> [UInt8] in let bits=UInt16(bitPattern:value);return [UInt8(truncatingIfNeeded:bits),UInt8(truncatingIfNeeded:bits>>8)] })
    }
    func testAll65536SamplesMatchIndependentJVMFloatReference() {
        var processor=GlassesSpeechLoudness()
        let result=processor.process(pcm((-32768...32767).map(Int16.init)))
        XCTAssertEqual(PublicSourceIdentifier.sha256(Array(result)).map{String(format:"%02x",$0)}.joined(),
                       "82e2b31fe819ed0f8ab320bd8f5787eb497763ca5cff3070f2e8d31dfbaff2ea")
        XCTAssertFalse(processor.hasIncompleteSample)
    }
    func testSilenceRemainsSilence() { XCTAssertEqual(GlassesSpeechLoudness.sample(0),0) }
    func testQuietSpeechIsLiftedWithoutExceedingCeiling() {
        XCTAssertEqual(GlassesSpeechLoudness.sample(1000),1687)
        XCTAssertEqual(GlassesSpeechLoudness.sample(-1000),-1687)
        XCTAssertEqual(GlassesSpeechLoudness.sample(.min),-31456)
        XCTAssertEqual(GlassesSpeechLoudness.sample(.max),31456)
    }
    func testEverySamplePreservesSignAndMonotonicity() {
        var previous=Int16.min
        for raw in -32768...32767 {
            let result=GlassesSpeechLoudness.sample(Int16(raw))
            XCTAssertGreaterThanOrEqual(result,previous);XCTAssertLessThanOrEqual(abs(Int(result)),31456)
            XCTAssertEqual(result < 0,raw < 0);previous=result
        }
    }
    func testEveryChunkSplitMatchesWholeProcessing() {
        let input=pcm([.min,-1000,-1,0,1,1000,.max]);var whole=GlassesSpeechLoudness();let expected=whole.process(input)
        for split in 0...input.count {
            var processor=GlassesSpeechLoudness();let first=processor.process(Data(input.prefix(split)))
            XCTAssertEqual(first+processor.process(Data(input.dropFirst(split))),expected)
            XCTAssertFalse(processor.hasIncompleteSample)
        }
    }
    func testOneByteChunksAndEmptyPacketsRetainPendingSample() {
        var processor=GlassesSpeechLoudness()
        XCTAssertTrue(processor.process(Data([0xe8])).isEmpty);XCTAssertTrue(processor.hasIncompleteSample)
        XCTAssertTrue(processor.process(Data()).isEmpty);XCTAssertTrue(processor.hasIncompleteSample)
        XCTAssertEqual(processor.process(Data([3])),pcm([1687]));XCTAssertFalse(processor.hasIncompleteSample)
    }
    func testRetiredResponsePendingByteCannotEnterReplacement() {
        var old=GlassesSpeechLoudness();_ = old.process(Data([255]));var next=GlassesSpeechLoudness()
        XCTAssertEqual(next.process(pcm([1000])),pcm([1687]));XCTAssertTrue(old.hasIncompleteSample)
    }
    func testPreferenceDefaultsOff() {
        let name="speech-test."+UUID().uuidString;let defaults=UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        XCTAssertFalse(GlassesSpeechOutputPreference.isEnhanced(in:defaults))
    }
    func testPreferenceRoundTripsExplicitOnAndOff() {
        let name="speech-test."+UUID().uuidString;let defaults=UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        GlassesSpeechOutputPreference.setEnhanced(true,in:defaults)
        XCTAssertTrue(GlassesSpeechOutputPreference.isEnhanced(in:UserDefaults(suiteName:name)!))
        GlassesSpeechOutputPreference.setEnhanced(false,in:defaults)
        XCTAssertFalse(GlassesSpeechOutputPreference.isEnhanced(in:UserDefaults(suiteName:name)!))
    }
    func testCorruptPreferenceDoesNotEnableEnhancement() {
        let name="speech-test."+UUID().uuidString;let defaults=UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        for value:Any in ["true",1,"YES",[true],Data([1])] {
            defaults.set(value,forKey:GlassesSpeechOutputPreference.key)
            XCTAssertFalse(GlassesSpeechOutputPreference.isEnhanced(in:defaults))
        }
    }
}
