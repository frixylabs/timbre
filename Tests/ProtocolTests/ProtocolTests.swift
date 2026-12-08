import XCTest
@testable import SonyHeadphonesKit
final class ProtocolTests: XCTestCase {
 func testModelDetection() {
  XCTAssertEqual(HeadphoneModel.identify(name: "wh-1000xm5"), .xm5)
  XCTAssertEqual(HeadphoneModel.identify(name: "My renamed headset", vendor: 0x054c, product: 0x0f8a), .xm6)
  XCTAssertNil(HeadphoneModel.identify(name: "WF-1000XM5"))
  XCTAssertNil(HeadphoneModel.identify(name: "Other XM6 speaker"))
 }
 func testClassicEqualizerEncodingAndRoundTrip() {
  let curve = [-10, -6, 0, 6, 10, 3]
  let command = SonyCommands.buildEqualizerBandsSet(bands: curve, subtype: 0)
  XCTAssertEqual(command, [0x58,0,0xa0,6,0,4,10,16,20,13])
  XCTAssertEqual(SonyCommands.decodeEqualizer([0x57] + command.dropFirst())?.bands, curve)
  XCTAssertNil(SonyCommands.decodeEqualizer([0x57,0,0xa0,6,10]))
 }
 func testXM5AmbientPreservesVoiceAndLevel() {
  var state = SonyCommands.decodeAmbientSound([0x67,0x17,1,1,0,2,1,12])!
  state.mode = .ambientSound
  XCTAssertEqual(SonyCommands.buildAmbientSoundSet(state), [0x68,0x17,1,1,1,2,1,12])
 }
 func testModelSpecificProfiles() {
  XCTAssertEqual(HeadphoneModel.xm5.equalizerSubtype, 0)
  XCTAssertEqual(HeadphoneModel.xm5.ambientSubtype, 0x17)
  XCTAssertEqual(HeadphoneModel.xm5.bandLabels.count, 6)
  XCTAssertFalse(HeadphoneModel.xm5.equalizerPresets.contains(.heavy))
  XCTAssertEqual(HeadphoneModel.xm6.bandCount, 10)
 }
 func testKnownInitFrame() {
  let message = SonyMessage(type: .command1, sequenceNumber: 0, payload: [0])
  XCTAssertEqual(message.encode(), [0x3e,0x0c,0,0,0,0,1,0,0x0d,0x3c])
 }
 func testFragmentedEscapedFrameAndCorruption() {
  let message = SonyMessage(type: .command1, sequenceNumber: 1, payload: [0x3c,0x3d,0x3e])
  let bytes = message.encode(); let parser = FrameParser()
  XCTAssertTrue(parser.feed(Array(bytes.prefix(5))).isEmpty)
  XCTAssertEqual(parser.feed(Array(bytes.dropFirst(5))), [message])
  var damaged = bytes; damaged[1] = 0x0e
  XCTAssertNil(SonyMessage.decode(rawFrame: damaged))
 }
 func testModeChangePreservesReportedLevelAndVoice() {
  var state = SonyCommands.decodeAmbientSound([0x67,0x15,1,1,0,1,7])!
  state.mode = .ambientSound
  XCTAssertEqual(SonyCommands.buildAmbientSoundSet(state), [0x68,0x15,1,1,1,1,7])
 }
 func testCapturedXM6NotificationAndModeWrite() {
  let observed: [UInt8] = [0x69,0x19,1,1,0,0,20,0,0]
  var state = SonyCommands.decodeAmbientSound(observed)!
  XCTAssertEqual(state.mode, .noiseCancelling)
  XCTAssertEqual(state.level, 20)
  state.mode = .ambientSound
  XCTAssertEqual(SonyCommands.buildAmbientSoundSet(state), [0x68,0x19,1,1,1,0,20,0,0])
  state.mode = .off
  XCTAssertEqual(SonyCommands.buildAmbientSoundSet(state), [0x68,0x19,1,0,0,0,20,0,0])
 }
 func testVolumeReplyAndInvalidRange() {
  guard case .volume(let level) = SonyEventDecoder.decode(payload: [0xa7,0x20,15], messageType: .command1) else { return XCTFail("Missing volume") }
  XCTAssertEqual(level, 15)
  XCTAssertNil(SonyEventDecoder.decode(payload: [0xa7,0x20,31], messageType: .command1))
  XCTAssertNil(SonyEventDecoder.decode(payload: [0xa7,0x20], messageType: .command1))
 }
 func testTenBandEqualizerFixture() {
  let bands = [3,2,1,0,-1,-2,-3,0,0,0]
  let command = SonyCommands.buildEqualizerBandsSet(bands: bands, subtype: 4)
  XCTAssertEqual(command, [0x58,4,0xa0,10,9,8,7,6,5,4,3,6,6,6])
  let state = SonyCommands.decodeEqualizer([0x59] + Array(command.dropFirst()))
  XCTAssertEqual(state?.bands, bands)
  XCTAssertEqual(state?.preset, .custom)
  XCTAssertNil(SonyCommands.decodeEqualizer([0x57,4,0xa0,10,6]))
 }
 func testTruncatedAmbientReplyRejected() {
  XCTAssertNil(SonyCommands.decodeAmbientSound([0x68,0x15]))
 }
 func testXM5PresetTable() {
  let xm5 = HeadphoneModel.xm5.equalizerPresets
  XCTAssertEqual(xm5.count, 12)
  XCTAssertEqual(EqualizerPreset.bassBoost.rawValue, 0x16)
  XCTAssertTrue(xm5.contains(.custom2))
  XCTAssertFalse(HeadphoneModel.xm6.equalizerPresets.contains(.bright))
  XCTAssertEqual(SonyCommands.buildEqualizerPresetSet(code: EqualizerPreset.vocal.rawValue, subtype: 0x00), [0x58, 0x00, 0x14, 0x00])
 }

 func testXM5UsesMacVolume() {
  XCTAssertFalse(HeadphoneModel.xm5.hasVolumeCommand)
  XCTAssertTrue(HeadphoneModel.xm6.hasVolumeCommand)
 }
}
