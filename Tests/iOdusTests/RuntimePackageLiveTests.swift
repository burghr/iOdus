import XCTest
@testable import iOdus

/// The real release package, installed into a temporary folder as the normal and
/// the D3DMetal 4 runtime. Runs only with these variables. No download, no game prefix.
/// - IODUS_RUNTIME_PACKAGE: the Wine package (.tar.xz)
/// - IODUS_D3DMETAL3_PACKAGE and IODUS_D3DMETAL4_PACKAGE: the D3DMetal packages (.tar.xz)
/// - IODUS_D3D12_LAYER: highball-d3d12-shim.dll
/// - IODUS_RUNTIME_TARGET: the folder for the result (optional)
final class RuntimePackageLiveTests: XCTestCase {
    func testRealPackageInstalls() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["IODUS_RUNTIME_PACKAGE"] else { throw XCTSkip("IODUS_RUNTIME_PACKAGE is not set") }
        let archive = URL(fileURLWithPath: path)
        let shim = URL(fileURLWithPath: try XCTUnwrap(env["IODUS_D3D12_LAYER"]))
        let runtimes = URL(fileURLWithPath: env["IODUS_RUNTIME_TARGET"] ?? NSTemporaryDirectory())
            .appendingPathComponent("live-runtimes-\(UUID().uuidString)")
        for (download, variable) in [(RuntimeDownload.crossover, "IODUS_D3DMETAL3_PACKAGE"),
                                     (RuntimeDownload.crossoverD3DMetal4, "IODUS_D3DMETAL4_PACKAGE")] {
            let d3dmetal = URL(fileURLWithPath: try XCTUnwrap(env[variable], variable))
            try RuntimeSetup.verify(archive, sha256: download.sha256)
            try RuntimeSetup.verify(d3dmetal, sha256: try XCTUnwrap(download.d3dmetal).sha256)
            try RuntimeInstaller.install(archive: archive, download: download, runtimes: runtimes,
                                         d3dmetalArchive: d3dmetal, shim: shim)
            let list = RuntimeCatalog.discover(folder: runtimes, prefixes: runtimes.appendingPathComponent("Prefixes"))
            let runtime = try XCTUnwrap(list.first { $0.id == download.id })
            XCTAssertNil(runtime.problem.flatMap { $0.contains("Wine") ? $0 : nil })
            XCTAssertTrue(FileManager.default.fileExists(atPath: runtime.root.appendingPathComponent("lib/external/D3DMetal.framework/D3DMetal").path))
            let manifest = try JSONDecoder().decode(RuntimeManifest.self, from: Data(contentsOf: runtime.root.appendingPathComponent("runtime.json")))
            XCTAssertEqual(manifest.release, download.release)
            print("LIVE runtime folder: \(runtime.root.path)")
        }
    }
}
