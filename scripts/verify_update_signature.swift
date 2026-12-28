#!/usr/bin/env swift
// Check a Sparkle signature against the public key inside an app, which is what
// an installed copy will do before it accepts the update.
//
//   verify_update_signature.swift <app> <dmg> <signature file>
//   verify_update_signature.swift --self-test
//
// The signature file holds sign_update's output: sparkle:edSignature="…" length="…"
import CryptoKit
import Foundation

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func verify(app: URL, archive: URL, signature: URL) throws {
    let info = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil
    ) as? [String: Any]
    guard let keyText = info?["SUPublicEDKey"] as? String,
          let key = Data(base64Encoded: keyText), key.count == 32
    else { throw Failure("the app has no valid SUPublicEDKey") }

    let attributes = try String(contentsOf: signature, encoding: .utf8)
    guard let match = attributes.firstMatch(of: #/sparkle:edSignature="([^"]+)"/#),
          let bytes = Data(base64Encoded: String(match.1)), bytes.count == 64
    else { throw Failure("no valid sparkle:edSignature in the signature file") }

    let data = try Data(contentsOf: archive, options: .mappedIfSafe)
    guard try Curve25519.Signing.PublicKey(rawRepresentation: key).isValidSignature(bytes, for: data)
    else { throw Failure("the signature does not match the archive and the app's SUPublicEDKey") }
}

/// RFC 8032 test vector 1: a published key and its signature of an empty file.
func selfTest() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let app = root.appendingPathComponent("Test.app")
    let archive = root.appendingPathComponent("test.dmg")
    let signature = root.appendingPathComponent("signature.txt")
    try FileManager.default.createDirectory(
        at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true
    )
    try PropertyListSerialization.data(
        fromPropertyList: ["SUPublicEDKey": "11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="], format: .xml, options: 0
    ).write(to: app.appendingPathComponent("Contents/Info.plist"))
    try Data().write(to: archive)
    try #"sparkle:edSignature="5VZDAMNgrHKQhuLMgG6CioSHfx645dl02HPgZSJJAVVfuIIVkKM7rMYeOXAc+bRr0lv18FlbviRlUUFDjnoQCw==" length="0""#
        .write(to: signature, atomically: true, encoding: .utf8)

    try verify(app: app, archive: archive, signature: signature)
    try Data([0]).write(to: archive)
    guard (try? verify(app: app, archive: archive, signature: signature)) == nil else {
        throw Failure("a changed archive was accepted")
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    if arguments == ["--self-test"] {
        try selfTest()
    } else if arguments.count == 3 {
        let urls = arguments.map { URL(fileURLWithPath: $0) }
        try verify(app: urls[0], archive: urls[1], signature: urls[2])
    } else {
        throw Failure("usage: verify_update_signature.swift <app> <dmg> <signature file> | --self-test")
    }
    print("update signature: pass")
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
