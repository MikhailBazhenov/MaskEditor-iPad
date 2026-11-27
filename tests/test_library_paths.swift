import Foundation
@main struct Test {
 static func main() throws {
   let base = try LibraryPaths.makeLibrary()
   let sub = base.appendingPathComponent("v05-test-\(UUID().uuidString)", isDirectory: true)
   try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
   defer { try? FileManager.default.removeItem(at: sub) }
   let names = ["Mask_03.08.2026__MASK__object_01.png", "Café__IMAGE__mask_preview.png", "example+samples & 1__MASK__object 02.png"]
   for n in names {
    let dst = sub.appendingPathComponent(n)
    try Data([137,80,78,71,13,10,26,10]).write(to: dst)
   }
   let relFolder = sub.lastPathComponent
   for n in names {
    let rel = "\(relFolder)/\(n)"
    let file = try LibraryPaths.existingPNG(relativePath: rel)
    guard FileManager.default.fileExists(atPath: file.path), file.lastPathComponent == n else {
      fatalError("Failed to resolve \(n)")
    }
   }
   let canonicalVariant = "\(relFolder)/Cafe\u{301}__IMAGE__mask_preview.png"
   _ = try LibraryPaths.existingPNG(relativePath: canonicalVariant)
   do {
    _ = try LibraryPaths.existingPNG(relativePath: "../anything.png")
    fatalError("Traversal accepted")
   } catch TransferError.invalidPath {}
   do {
    _ = try LibraryPaths.existingPNG(relativePath: "\(relFolder)/missing.png")
    fatalError("Missing file accepted")
   } catch TransferError.notFound {}
   print("Library tests passed: names with spaces, plus, accented Unicode, traversal and missing file")
 }
}
