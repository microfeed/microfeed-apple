import XCTest
@testable import MicrofeedCore

final class InstanceTests: XCTestCase {
    func testCanonicalInstanceAndCredentialBoundary() throws {
        let instance = try Instance(url: " WWW.microfeed.org/ ")
        XCTAssertEqual(instance.origin.absoluteString, "https://www.microfeed.org")
        XCTAssertEqual(instance.id, try Instance(url: "https://www.microfeed.org:443").id)
        XCTAssertTrue(instance.accepts(URL(string: "https://www.microfeed.org/api/v1/sync/")!))
        XCTAssertFalse(instance.accepts(URL(string: "//www.microfeed.org/api/v1/sync/")!))
        XCTAssertFalse(instance.accepts(URL(string: "https://evil.example/api/v1/sync/")!))
        XCTAssertFalse(instance.accepts(URL(string: "https://www.microfeed.org.evil.example/")!))
        for value in ["https://user:password@example.com", "http://public.example", "https://example.com/a", "https://example.com?token=secret", ""] {
            XCTAssertThrowsError(try Instance(url: value))
        }
        XCTAssertNoThrow(try Instance(url: "http://localhost:4323"))
    }

    func testPastedInstanceAddressesUseOnlyTheOrigin() throws {
        let origin = try Instance(url: "https://www.microfeed.org")
        for address in [
            "www.microfeed.org",
            "https://www.microfeed.org/",
            "  HTTPS://WWW.microfeed.org:443/admin/?section=items#drafts\n",
            "www.microfeed.org/admin?next=https://example.com/",
            "//www.microfeed.org/admin/"
        ] {
            XCTAssertEqual(try Instance(address: address), origin, address)
        }
        XCTAssertEqual(try Instance(address: "https://www.microfeed.org:8443/admin").origin.absoluteString,
                       "https://www.microfeed.org:8443")
        XCTAssertEqual(try Instance(address: "http://localhost:4323/admin").origin.absoluteString,
                       "http://localhost:4323")

        for address in ["http://www.microfeed.org/admin", "https://user:pass@www.microfeed.org/admin",
                        "ftp://www.microfeed.org/admin", "https:/www.microfeed.org/admin", "\n"] {
            XCTAssertThrowsError(try Instance(address: address), address)
        }
    }
}
