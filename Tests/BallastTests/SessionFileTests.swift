import CryptoKit
import Darwin
import Foundation
import Testing

@testable import Ballast

@Suite struct SessionFileTests {
  let key = SymmetricKey(data: Data(repeating: 1, count: 32))

  func temp() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "sf-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  @Test func roundTripIsPrivateAndSealed() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = SessionFile(url: dir.appending(path: "Session/latest"))
    #expect(try file.read(using: key) == nil)
    let secret = Data("synthetic-window-title".utf8)
    try file.replace(secret, using: key)
    try file.replace(secret + secret, using: key)
    #expect(try file.read(using: key) == secret + secret)
    let raw = try Data(contentsOf: file.url)
    #expect(raw.range(of: secret) == nil)
    let mode = try FileManager.default.attributesOfItem(atPath: file.url.path)[.posixPermissions]
    #expect(mode as? Int == 0o600)
    let dirMode = try FileManager.default.attributesOfItem(
      atPath: file.url.deletingLastPathComponent().path)[.posixPermissions]
    #expect(dirMode as? Int == 0o700)
    let contents = try FileManager.default.contentsOfDirectory(
      atPath: file.url.deletingLastPathComponent().path)
    #expect(contents == ["latest"])
  }

  @Test func eraseAlsoRemovesAnInterruptedReplacement() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = SessionFile(url: dir.appending(path: "latest"))
    try file.replace(Data("old".utf8), using: key)
    let pending = dir.appending(path: ".latest.pending")
    try FileManager.default.copyItem(at: file.url, to: pending)
    try file.erase()
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
  }

  @Test func tamperAndWrongKeyThrow() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = SessionFile(url: dir.appending(path: "latest"))
    try file.replace(Data("x".utf8), using: key)
    #expect(throws: SessionFile.Failure.self) {
      _ = try file.read(using: SymmetricKey(data: Data(repeating: 2, count: 32)))
    }
    var raw = try Data(contentsOf: file.url)
    raw[raw.count - 1] ^= 1
    try raw.write(to: file.url)
    #expect(throws: SessionFile.Failure.self) { _ = try file.read(using: key) }
  }

  @Test func oversizedIsRefused() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = SessionFile(url: dir.appending(path: "latest"))
    try file.replace(Data("keep".utf8), using: key)
    #expect(throws: SessionFile.Failure.self) {
      try file.replace(Data(count: SessionFile.maxPlaintext + 1), using: key)
    }
    #expect(try file.read(using: key) == Data("keep".utf8))
    try Data(count: SessionFile.maxPlaintext + 100).write(to: file.url)
    #expect(throws: SessionFile.Failure.self) { _ = try file.read(using: key) }
  }

  @Test func failedReplacementKeepsPrevious() throws {
    let dir = try temp()
    defer {
      chmod(dir.path, 0o700)
      try? FileManager.default.removeItem(at: dir)
    }
    let file = SessionFile(url: dir.appending(path: "latest"))
    try file.replace(Data("old".utf8), using: key)
    chmod(dir.path, 0o500)
    #expect(throws: (any Error).self) { try file.replace(Data("new".utf8), using: key) }
    chmod(dir.path, 0o700)
    #expect(try file.read(using: key) == Data("old".utf8))
  }

  @Test func symlinkAndDirectoryAreRefusedAndEraseIsSafe() throws {
    let dir = try temp()
    defer { try? FileManager.default.removeItem(at: dir) }
    let target = dir.appending(path: "target")
    try Data("precious".utf8).write(to: target)
    let link = SessionFile(url: dir.appending(path: "link"))
    try FileManager.default.createSymbolicLink(at: link.url, withDestinationURL: target)
    #expect(throws: SessionFile.Failure.self) { _ = try link.read(using: key) }
    try link.erase()  // removes the link only
    #expect(try Data(contentsOf: target) == Data("precious".utf8))

    let sub = dir.appending(path: "folder")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try Data("inner".utf8).write(to: sub.appending(path: "f"))
    let asDir = SessionFile(url: sub)
    #expect(throws: SessionFile.Failure.self) { _ = try asDir.read(using: key) }
    #expect(throws: SessionFile.Failure.self) { try asDir.erase() }
    #expect(FileManager.default.fileExists(atPath: sub.appending(path: "f").path))

    try SessionFile(url: dir.appending(path: "absent")).erase()
  }
}
