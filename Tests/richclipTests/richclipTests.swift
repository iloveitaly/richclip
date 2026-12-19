import AppKit
import XCTest

struct CLIResult {
    let status: Int32
    let stdout: Data
    let stderr: Data
}

func richClipBinaryPath() -> String {
    // Use the test bundle URL because Bundle.main points at xctest inside Xcode.app.
    Bundle(for: RichClipTests.self).bundleURL
        .deletingLastPathComponent()
        .appendingPathComponent("richclip")
        .path
}

func runRichClip(arguments: [String], binaryPath: String = richClipBinaryPath()) throws -> CLIResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binaryPath)
    process.arguments = arguments

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    try process.run()
    process.waitUntilExit()

    return CLIResult(
        status: process.terminationStatus,
        stdout: stdoutPipe.fileHandleForReading.readDataToEndOfFile(),
        stderr: stderrPipe.fileHandleForReading.readDataToEndOfFile(),
    )
}

final class RichClipTests: XCTestCase {
    override func setUp() {
        super.setUp()
        NSPasteboard.general.clearContents()
    }

    override func tearDown() {
        NSPasteboard.general.clearContents()
        super.tearDown()
    }

    func testListTypes() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("test", forType: .string)

        guard let types = pasteboard.types else {
            XCTFail("No types found in pasteboard")
            return
        }

        XCTAssertTrue(types.contains(.string))
    }

    func testCopyAndPasteString() {
        let testString = "Hello, World!"
        let type = NSPasteboard.PasteboardType.string
        let data = Data(testString.utf8)

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(data, forType: type)

        guard let retrievedData = pasteboard.data(forType: type) else {
            XCTFail("Could not retrieve data from pasteboard")
            return
        }

        let retrievedString = String(data: retrievedData, encoding: .utf8)
        XCTAssertEqual(testString, retrievedString)
    }

    func testCustomType() {
        let testData = Data("custom data".utf8)
        let customType = NSPasteboard.PasteboardType("com.example.custom")

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(testData, forType: customType)

        guard let retrievedData = pasteboard.data(forType: customType) else {
            XCTFail("Could not retrieve custom data from pasteboard")
            return
        }

        XCTAssertEqual(testData, retrievedData)
    }

    func testBinaryOutput() throws {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("test", forType: .string)

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["list"], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 0)
        XCTAssertFalse(result.stdout.isEmpty)
    }

    func testEmptyClipboardError() throws {
        NSPasteboard.general.clearContents()

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["list"], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 1)
        let errorOutput = String(data: result.stderr, encoding: .utf8) ?? ""
        XCTAssertTrue(errorOutput.contains("Error: Clipboard is empty"))
    }

    func testJsonOutput() throws {
        let textData = Data("test string".utf8)
        let binaryData = Data([0x00, 0xFF, 0xDE, 0xAD, 0xBE, 0xEF])
        let customType = NSPasteboard.PasteboardType("com.example.binary")

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(textData, forType: .string)
        pasteboard.setData(binaryData, forType: customType)

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["list", "--json"], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 0)

        let json = try JSONSerialization.jsonObject(with: result.stdout) as? [[String: String]]
        XCTAssertNotNil(json)

        let stringEntry = json?.first { $0["type"] == "public.utf8-plain-text" }
        XCTAssertEqual(stringEntry?["value"], "test string")

        let binaryEntry = json?.first { $0["type"] == "com.example.binary" }
        XCTAssertEqual(binaryEntry?["value"], binaryData.base64EncodedString())
    }

    func testRichestTypeFallback() throws {
        let htmlData = Data("<b>html</b>".utf8)
        let textData = Data("text".utf8)

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // Declare HTML first (richest)
        pasteboard.declareTypes([.html, .string], owner: nil)
        pasteboard.setData(htmlData, forType: .html)
        pasteboard.setData(textData, forType: .string)

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["paste"], binaryPath: binaryPath)
        let output = String(data: result.stdout, encoding: .utf8) ?? ""

        // Should pick HTML because it's the first type declared
        XCTAssertEqual(output, "<b>html</b>")
    }

    func testCopyFileShortcut() throws {
        let tempFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test.txt")
        let content = "test file content"
        try content.write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: [tempFile.path], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 0)

        let pasteboard = NSPasteboard.general
        let data = pasteboard.data(forType: NSPasteboard.PasteboardType("public.plain-text"))
            ?? pasteboard.data(forType: .string)

        XCTAssertNotNil(data)
        if let data {
            XCTAssertEqual(String(data: data, encoding: .utf8), content)
        }
    }

    func testCopyImageSubcommand() throws {
        let tempFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test.png")
        let content = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        try content.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["copy", tempFile.path], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 0)

        let pasteboard = NSPasteboard.general
        let data = pasteboard.data(forType: .png)
        XCTAssertNotNil(data)
        XCTAssertEqual(data, content)
    }

    func testCopyFileWithCustomType() throws {
        let tempFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("test.data")
        let content = Data([0xDE, 0xAD, 0xBE, 0xEF])
        try content.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let customType = "com.example.mytype"
        let result = try runRichClip(arguments: ["--type", customType, tempFile.path], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 0)

        let pasteboard = NSPasteboard.general
        let data = pasteboard.data(forType: NSPasteboard.PasteboardType(customType))
        XCTAssertNotNil(data)
        XCTAssertEqual(data, content)
    }
}
