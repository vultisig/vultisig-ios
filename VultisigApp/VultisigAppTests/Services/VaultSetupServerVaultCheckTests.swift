import XCTest
@testable import VultisigApp

@MainActor
final class VaultSetupServerVaultCheckTests: XCTestCase {
    private final class Client: HTTPClientProtocol, @unchecked Sendable {
        let failure: HTTPError?
        private(set) var paths: [String] = []

        init(failure: HTTPError? = nil) {
            self.failure = failure
        }

        func request(_ target: TargetType) async throws -> HTTPResponse<Data> {
            await Task.yield()
            paths.append(target.path)
            if let failure { throw failure }
            return HTTPResponse(data: Data(), response: HTTPURLResponse(
                url: target.baseURL, statusCode: 200, httpVersion: nil, headerFields: nil
            )!)
        }
    }

    private let input = KeyImportInput(
        mnemonic: "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about",
        chainSettings: [ChainImportSetting(chain: .bitcoin)]
    )

    private func viewModel(
        _ client: Client,
        setupType: KeyImportSetupType = .fast,
        skips: Bool = false
    ) -> VaultSetupViewModel {
        VaultSetupViewModel(
            setupType: setupType,
            skipsServerVaultCheck: skips,
            fastVaultService: FastVaultService(httpClient: client)
        )
    }

    func testConfirmedShareBlocksUsingCompressedRootKey() async {
        let client = Client()
        let exists = await viewModel(client).hasServerVault(keyImportInput: input)
        XCTAssertTrue(exists)
        XCTAssertEqual(client.paths.count, 1)
        XCTAssertTrue(client.paths.first?.hasSuffix(
            "03d902f35f560e0470c63313c7369168d9d7df2d49bf295fd9fb7cb109ccee0494"
        ) == true, "\(client.paths)")
    }

    func testFailedLookupDoesNotBlock() async {
        let errors: [HTTPError] = [.statusCode(400, nil), .networkError(URLError(.notConnectedToInternet))]
        for error in errors {
            let exists = await viewModel(Client(failure: error)).hasServerVault(keyImportInput: input)
            XCTAssertFalse(exists)
        }
    }

    func testNoRequestWithoutAFastSeedImport() async {
        let client = Client()
        let secure = await viewModel(client, setupType: .secure(numberOfDevices: 2)).hasServerVault(keyImportInput: input)
        let noSeed = await viewModel(client).hasServerVault(keyImportInput: nil)
        let reopened = await viewModel(client, skips: true).hasServerVault(keyImportInput: input)
        XCTAssertEqual([secure, noSeed, reopened], [false, false, false])
        XCTAssertTrue(client.paths.isEmpty)
    }
}
