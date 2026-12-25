// Verify the public release without access to the signing key.
import Foundation
import CryptoKit

struct Invalid: Error { let reason: String }
func require(_ valid: Bool, _ reason: String) throws {
    if !valid { throw Invalid(reason: reason) }
}
func value<T>(_ item: T?, _ label: String) throws -> T {
    guard let item else { throw Invalid(reason: label) }
    return item
}
guard CommandLine.arguments.count == 4 else {
    fatalError("usage: swift scripts/verify_macos_update.swift App.app feed.xml update.dmg")
}
func verify() throws {
    let app = URL(fileURLWithPath: CommandLine.arguments[1])
    let info = try value(Bundle(url: app)?.infoDictionary, "bundle")
    let publicKey = try value(info["SUPublicEDKey"] as? String, "public key")
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: value(Data(base64Encoded: publicKey), "key data"))
    let feed = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
    let image = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3]), options: .mappedIfSafe)
    let marker = try value(feed.range(of: Data("<!-- sparkle-signatures:".utf8), options: .backwards), "signature marker")
    let trailer = String(decoding: feed[marker.lowerBound...], as: UTF8.self)
    func field(_ name: String) throws -> String {
        let lines = trailer.components(separatedBy: .newlines)
        return try value(lines.first { $0.hasPrefix(name + ": ") }.map { String($0.dropFirst(name.count + 2)) }, name)
    }
    let signature = try value(Data(base64Encoded: field("edSignature")), "feed signature")
    let size = try value(Int(field("length")), "feed length")
    try require(size == marker.lowerBound && key.isValidSignature(signature, for: feed.prefix(size)), "invalid feed")
    let doc = try XMLDocument(data: feed, options: [.nodeLoadExternalEntitiesNever])
    let channel = try value(doc.rootElement()?.elements(forName: "channel").first, "channel")
    let item = try value(channel.elements(forName: "item").first, "item")
    let enclosure = try value(item.elements(forName: "enclosure").first, "enclosure")
    let version = try value(info["CFBundleShortVersionString"] as? String, "version")
    let build = try value(info["CFBundleVersion"] as? String, "build")
    let identifier = try value(info["CFBundleIdentifier"] as? String, "bundle identifier")
    try require(channel.elements(forName: "sparkle:bundleIdentifier").first?.stringValue == identifier, "product")
    try require(item.elements(forName: "sparkle:version").first?.stringValue == build, "build")
    try require(item.elements(forName: "sparkle:shortVersionString").first?.stringValue == version, "version")
    let url = "https://github.com/ndsmansyj/SPP-Audio-Studio/releases/download/v\(version)/SPP-Audio-Studio-\(version).dmg"
    try require(enclosure.attribute(forName: "url")?.stringValue == url, "URL")
    try require(enclosure.attribute(forName: "length")?.stringValue == String(image.count), "size")
    let encoded = try value(enclosure.attribute(forName: "sparkle:edSignature")?.stringValue, "archive signature")
    let archiveSignature = try value(Data(base64Encoded: encoded), "archive signature data")
    try require(key.isValidSignature(archiveSignature, for: image), "invalid download")
    print("Verified signed feed, bundle ID, version, URL and archive · \(version) (\(build))")
}

do { try verify() } catch {
    fputs("Update validation failed: \(error)\n", stderr)
    exit(1)
}
