// Checks an update feed against the DMG it describes, with the public key only (spec §6.4).
// Usage: xcrun swift Tools/verify-appcast.swift --appcast <xml> --dmg <dmg> --public-key <base64>
//            --version <0.9.0> --build <12> --url <https url> [--previous <xml>]
// Sparkle's generate_appcast exits 0 when it signs with the wrong key (the item is left unsigned) and when the build
// number did not change (it overwrites the previous item), and it drops old items past --maximum-versions. This is
// what catches all three before a release is published.
// Exit status: 0 the feed is right, 1 a check failed (one line names it), 64 bad arguments.
import CryptoKit
import Foundation

let sparkleNamespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
let downloadPrefix = "https://github.com/cubbieblue16/MacAppDuplicator/releases/download/"
let usage = """
    Usage: xcrun swift Tools/verify-appcast.swift --appcast <xml> --dmg <dmg> --public-key <base64>
               --version <0.9.0> --build <12> --url <https url> [--previous <xml>]

    Fails unless exactly one item of the feed has this build and no item a higher one; that item has this version,
    URL and the DMG's length; its sparkle:edSignature verifies over the DMG with the public key; every build in
    --previous is lower and is still in the feed with the same enclosure URL, length and signature; and every
    enclosure URL is a release download of cubbieblue16/MacAppDuplicator.
    """

struct CheckFailure: Error {
    let reason: String
}

func stop(_ status: Int32, _ message: String) -> Never {
    let line = message.components(separatedBy: .newlines).joined(separator: " ")
    FileHandle.standardError.write(Data("appcast: error: \(line)\n".utf8))
    exit(status)
}

func require(_ condition: Bool, _ reason: @autoclosure () -> String) throws {
    if !condition { throw CheckFailure(reason: reason()) }
}

/// A build number: digits only, so that two of them can be compared.
func buildNumber(_ text: String) -> UInt64? {
    guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    return UInt64(text)
}

func descendants(of node: XMLNode, named name: String) -> [XMLElement] {
    var found: [XMLElement] = []
    for child in node.children ?? [] {
        guard let element = child as? XMLElement else { continue }
        if element.localName == name { found.append(element) }
        found += descendants(of: element, named: name)
    }
    return found
}

/// Whether `node` (a child element or an attribute of `owner`) is `sparkle:<name>`, whatever prefix the feed uses.
func isSparkle(_ node: XMLNode, _ name: String, on owner: XMLElement) -> Bool {
    guard let qualified = node.name, XMLNode.localName(forName: qualified) == name,
          XMLNode.prefix(forName: qualified)?.isEmpty == false else { return false }
    let namespace = (node as? XMLElement)?.resolveNamespace(forName: qualified)
        ?? owner.resolveNamespace(forName: qualified)
    return namespace?.stringValue == sparkleNamespace
}

func sparkleAttribute(_ name: String, of element: XMLElement) -> String? {
    element.attributes?.first { isSparkle($0, name, on: element) }?.stringValue
}

struct Item {
    /// Kept because an element does not keep its document alive, and without it `sparkle:` no longer resolves.
    let document: XMLDocument
    let element: XMLElement
    let enclosures: [XMLElement]

    init(_ element: XMLElement, in document: XMLDocument) {
        self.document = document
        self.element = element
        enclosures = (element.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.name == "enclosure" }
    }

    /// The `sparkle:<element>` child, or `sparkle:<attribute>` on the enclosure when the item has no such element.
    func value(element name: String, attribute: String) throws -> String? {
        let children = (element.children ?? []).compactMap { $0 as? XMLElement }
            .filter { isSparkle($0, name, on: element) }
        try require(children.count < 2, "an item has more than one sparkle:\(name) element")
        if let child = children.first {
            return child.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for enclosure in enclosures {
            if let value = sparkleAttribute(attribute, of: enclosure) { return value }
        }
        return nil
    }

    func build() throws -> UInt64 {
        let text = try value(element: "version", attribute: "version")
        guard let text, let number = buildNumber(text) else {
            throw CheckFailure(reason: "an item has no readable build number (sparkle:version is \"\(text ?? "")\")")
        }
        return number
    }
}

/// The feed at `path`: its document and its items, of which there is at least one.
func readFeed(_ path: String, called label: String) throws -> (XMLDocument, [Item]) {
    let document: XMLDocument
    do {
        document = try XMLDocument(contentsOf: URL(fileURLWithPath: path), options: [.nodeLoadExternalEntitiesNever])
    } catch {
        throw CheckFailure(reason: "\(label) is not readable XML: \(error.localizedDescription)")
    }
    guard let root = document.rootElement(), root.name == "rss" else {
        throw CheckFailure(reason: "\(label) is not an RSS feed")
    }
    let items = descendants(of: root, named: "item").map { Item($0, in: document) }
    try require(!items.isEmpty, "\(label) has no items")
    return (document, items)
}

func isDownloadURL(_ text: String) -> Bool {
    guard text.hasPrefix(downloadPrefix), let parts = URLComponents(string: text),
          parts.query == nil, parts.fragment == nil else { return false }
    // The path is percent-decoded here, so an encoded ".." is caught too.
    return !parts.path.split(separator: "/").contains { $0 == ".." || $0 == "." }
}

struct Arguments {
    let appcast: String
    let dmg: String
    let publicKey: Curve25519.Signing.PublicKey
    let version: String
    let build: UInt64
    let url: String
    let previous: String?
}

func parseArguments(_ list: [String]) -> Arguments {
    let known = ["--appcast", "--dmg", "--public-key", "--version", "--build", "--url", "--previous"]
    var values: [String: String] = [:]
    var rest = list[...]
    while let option = rest.popFirst() {
        if option == "--help" || option == "-h" {
            print(usage)
            exit(0)
        }
        if !known.contains(option) { stop(64, "unknown argument: \(option)") }
        if values[option] != nil { stop(64, "\(option) is given twice") }
        guard let value = rest.popFirst(), !value.isEmpty, !value.hasPrefix("--") else {
            stop(64, "\(option) needs a value")
        }
        values[option] = value
    }
    func needed(_ option: String) -> String {
        guard let value = values[option] else { stop(64, "\(option) is required") }
        return value
    }
    let appcast = needed("--appcast")
    let dmg = needed("--dmg")
    let keyText = needed("--public-key")
    let version = needed("--version")
    let buildText = needed("--build")
    let url = needed("--url")

    for path in [appcast, dmg, values["--previous"]].compactMap({ $0 }) {
        if !FileManager.default.isReadableFile(atPath: path) { stop(64, "no such file: \(path)") }
    }
    guard let keyData = Data(base64Encoded: keyText), keyData.count == 32 else {
        stop(64, "--public-key must be the base64 of a 32-byte key")
    }
    let publicKey: Curve25519.Signing.PublicKey
    do {
        publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: keyData)
    } catch {
        stop(64, "--public-key is not an Ed25519 key: \(error.localizedDescription)")
    }
    guard let build = buildNumber(buildText) else { stop(64, "--build must be a number: \(buildText)") }
    if !url.hasPrefix("https://") { stop(64, "--url must be an https URL: \(url)") }
    return Arguments(appcast: appcast, dmg: dmg, publicKey: publicKey, version: version, build: build, url: url,
                     previous: values["--previous"])
}

func check(_ arguments: Arguments) throws {
    let (document, items) = try readFeed(arguments.appcast, called: "the feed")

    for enclosure in descendants(of: document, named: "enclosure") {
        let url = enclosure.attribute(forName: "url")?.stringValue ?? ""
        try require(isDownloadURL(url), "an enclosure URL is not under \(downloadPrefix): \"\(url)\"")
    }

    var matching: [Item] = []
    for item in items {
        let build = try item.build()
        try require(build <= arguments.build, "the feed has build \(build), higher than \(arguments.build)")
        if build == arguments.build { matching.append(item) }
    }
    try require(matching.count == 1,
                "the feed has \(matching.count) items with build \(arguments.build), not exactly one")
    let item = matching[0]

    let version = try item.value(element: "shortVersionString", attribute: "shortVersionString") ?? ""
    try require(version == arguments.version, "the item's version is \"\(version)\", not \(arguments.version)")
    try require(item.enclosures.count == 1, "the item has \(item.enclosures.count) enclosures, not exactly one")
    let enclosure = item.enclosures[0]
    let url = enclosure.attribute(forName: "url")?.stringValue ?? ""
    try require(url == arguments.url, "the item's enclosure URL is \"\(url)\", not \(arguments.url)")

    let dmg: Data
    do {
        dmg = try Data(contentsOf: URL(fileURLWithPath: arguments.dmg), options: .mappedIfSafe)
    } catch {
        throw CheckFailure(reason: "could not read the DMG: \(error.localizedDescription)")
    }
    let length = enclosure.attribute(forName: "length")?.stringValue ?? ""
    try require(length == String(dmg.count), "the item's length is \"\(length)\", but the DMG is \(dmg.count) bytes")

    guard let text = sparkleAttribute("edSignature", of: enclosure), !text.isEmpty else {
        throw CheckFailure(reason: "the item has no sparkle:edSignature (was it signed with the app's key?)")
    }
    guard let signature = Data(base64Encoded: text), arguments.publicKey.isValidSignature(signature, for: dmg) else {
        throw CheckFailure(reason: "the item's sparkle:edSignature does not verify over the DMG with the app's public key")
    }

    if let previous = arguments.previous {
        let (_, old) = try readFeed(previous, called: "the previous feed")
        var oldBuilds: [UInt64] = []
        for item in old {
            let build = try item.build()
            try require(arguments.build > build,
                        "build \(arguments.build) is not higher than build \(build) in the previous feed")
            try require(!oldBuilds.contains(build), "the previous feed has more than one item with build \(build)")
            oldBuilds.append(build)
        }
        // Every older release stays, exactly as published: installed copies on an older macOS still need it.
        for (item, build) in zip(old, oldBuilds) {
            let kept = try items.filter { try $0.build() == build }
            try require(kept.count == 1,
                        "the feed has \(kept.count) items with build \(build) from the previous feed, not exactly one")
            try require(item.enclosures.count == 1 && kept[0].enclosures.count == 1,
                        "the item with build \(build) does not have exactly one enclosure in both feeds")
            let before = item.enclosures[0]
            let after = kept[0].enclosures[0]
            try require(before.attribute(forName: "url")?.stringValue == after.attribute(forName: "url")?.stringValue,
                        "the enclosure URL of build \(build) differs from the previous feed")
            try require(before.attribute(forName: "length")?.stringValue == after.attribute(forName: "length")?.stringValue,
                        "the enclosure length of build \(build) differs from the previous feed")
            try require(sparkleAttribute("edSignature", of: before) == sparkleAttribute("edSignature", of: after),
                        "the sparkle:edSignature of build \(build) differs from the previous feed")
        }
    }
}

let arguments = parseArguments(Array(CommandLine.arguments.dropFirst()))
do {
    try check(arguments)
} catch let failure as CheckFailure {
    stop(1, failure.reason)
} catch {
    stop(1, error.localizedDescription)
}
print("appcast: ok \(arguments.version) (\(arguments.build))")
