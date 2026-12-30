//
//  FormPromptTests.swift
//  RegisterTests
//

import ComposableArchitecture
import SwiftUI
import XCTest

@testable import Register

/// The JSON here is what fm-apis sends, so a change on either side shows up.
@MainActor
final class FormPromptTests: XCTestCase {
  private let waiverJson = """
    {"orderReference": "ABC123", "name": "A B", "address": "", "city": "T", "state": "WI",
     "zipcode": "54487", "date": "2026-12-29", "emergencyContactName": "G",
     "emergencyContactRelationship": "Friend", "emergencyContactPhone": "555",
     "replyTopic": "apis/desk1/web/notify/waiver"}
    """

  private func event(_ topic: String, _ json: String) throws -> TerminalEvent {
    try TerminalEvent(topic: topic, data: Data(json.utf8))
  }

  private func store(mode: RegSetupFeature.Mode = .setup) -> TestStoreOf<RegSetupFeature> {
    let store = TestStore(
      initialState: RegSetupFeature.State(config: .mock, regState: .init(mode: mode))
    ) {
      RegSetupFeature()
    } withDependencies: {
      $0.date.now = Date(timeIntervalSince1970: 0)
    }
    store.exhaustivity = .off
    return store
  }

  func testDecodesPrompts() throws {
    guard case .waiverPrompt(let waiver) = try event("payment/waiver/prompt", waiverJson) else {
      return XCTFail("not a waiver")
    }
    XCTAssertEqual(waiver.orderReference, "ABC123")
    XCTAssertEqual(waiver.emergencyContactName, "G")

    XCTAssertEqual(
      try event("payment/emergencycontact/prompt", #"{"orderReference": "X", "replyTopic": "t"}"#),
      .emergencyContactPrompt(.init(orderReference: "X"))
    )
  }

  func testReplyTopicsMatchServer() {
    XCTAssertEqual(ApisMqtt.Topic.waiver.rawValue, "web/notify/waiver")
    XCTAssertEqual(ApisMqtt.Topic.emergencyContact.rawValue, "web/notify/emergencycontact")
  }

  func testCancelReturnsToPreviousScreen() async {
    let store = store(mode: .close)

    await store.send(.terminalEvent(.success(.waiverPrompt(.mock)))) {
      $0.regState.mode = .waiver
      $0.waiverState = .init(waiver: .mock)
    }
    // A second prompt must not make the first one the screen to go back to.
    await store.send(
      .terminalEvent(.success(.emergencyContactPrompt(.init(orderReference: "X"))))
    ) {
      $0.regState.mode = .emergencyContact
    }
    await store.send(.emergencyContactAction(.cancel)) {
      $0.regState.mode = .close
      $0.waiverState = nil
      $0.emergencyContactState = nil
    }
  }

  func testSignedWaiverIsPublished() async throws {
    let sent = LockIsolated<(ApisMqtt.Topic, SignedWaiver?)?>(nil)
    let store = store()
    store.dependencies.apis.publish = { topic, body in
      sent.setValue((topic, body as? SignedWaiver))
    }

    await store.send(.terminalEvent(.success(.waiverPrompt(.mock))))
    await store.send(
      .waiverAction(.dragChanged(startPoint: .zero, location: CGPoint(x: 900, y: 20))))
    await store.send(.waiverAction(.dragEnded))
    await store.send(.waiverAction(.submitTapped))
    await store.receive(\.waiverAction.submitResult) {
      $0.regState.mode = .setup
      $0.waiverState = nil
    }

    let (topic, waiver) = try XCTUnwrap(sent.value)
    XCTAssertEqual(topic, .waiver)
    XCTAssertEqual(waiver?.orderReference, "MOCK-REF")
    XCTAssertEqual(waiver?.emailCopy, true)
    let png = try XCTUnwrap(Data(base64Encoded: waiver?.signature ?? ""))
    let image = try XCTUnwrap(UIImage(data: png))
    // The PNG is in pixels, the signature in points.
    let width = image.size.width / UIGraphicsImageRendererFormat.default().scale
    XCTAssertGreaterThanOrEqual(width, 900, "the end of the signature is cut off")
  }

  func testEmergencyContactIsPublished() async throws {
    let sent = LockIsolated<(ApisMqtt.Topic, EmergencyContact?)?>(nil)
    let store = store()
    store.dependencies.apis.publish = { topic, body in
      sent.setValue((topic, body as? EmergencyContact))
    }

    await store.send(
      .terminalEvent(.success(.emergencyContactPrompt(.init(orderReference: "X")))))
    await store.send(.emergencyContactAction(.nameChanged(" Grace ")))
    await store.send(.emergencyContactAction(.relationshipChanged("Friend")))
    await store.send(.emergencyContactAction(.phoneChanged("555")))
    await store.send(.emergencyContactAction(.confirmTapped))
    await store.receive(\.emergencyContactAction.confirmResult) {
      $0.regState.mode = .setup
    }

    XCTAssertEqual(sent.value?.0, .emergencyContact)
    XCTAssertEqual(
      sent.value?.1,
      .init(orderReference: "X", name: "Grace", relationship: "Friend", phone: "555")
    )
  }

  func testSignatureSize() {
    let short = Path { $0.addLines([.zero, CGPoint(x: 100, y: 10)]) }
    XCTAssertEqual(signatureSize([short]).width, 600)

    let long = Path { $0.addLines([.zero, CGPoint(x: 900, y: 10)]) }
    XCTAssertGreaterThanOrEqual(signatureSize([short, long]).width, 900)
  }
}
