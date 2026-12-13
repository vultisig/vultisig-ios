//
//  ChainKeyImportTests.swift
//  VultisigAppTests
//

import XCTest
@testable import VultisigApp

final class ChainKeyImportTests: XCTestCase {
    func testNearIsKeyImportEnabled() {
        XCTAssertTrue(Chain.keyImportEnabledChains.contains(.near))
    }

    func testCardanoAndQbtcStayExcludedFromKeyImport() {
        XCTAssertFalse(Chain.keyImportEnabledChains.contains(.cardano))
        XCTAssertFalse(Chain.keyImportEnabledChains.contains(.qbtc))
    }
}
