// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// One pixel row of an app's main window at up to 120 Hz as the screen shows it, and a panel edge's motion read off it.
//   <bin> <bundle id> <out file> [seconds] [y fraction] [width pt]   record
//   <bin> --read <out file>                                          one line per motion: steps as dx@gap-ms
import AppKit
import ScreenCaptureKit

let args = CommandLine.arguments
if args.count == 3, args[1] == "--read" { read(args[2]); exit(0) }
guard args.count >= 3 else {
    FileHandle.standardError.write("usage: edgeprobe <bundle id> <out file> [seconds] [y fraction] [width pt]\n".data(using: .utf8)!)
    exit(2)
}
let bundleID = args[1], outPath = args[2]
let seconds = args.count > 3 ? Double(args[3])! : 300
let yFraction = args.count > 4 ? Double(args[4])! : 0.5
let widthPt = args.count > 5 ? Double(args[5])! : 640

final class Recorder: NSObject, SCStreamOutput {
    let file: FileHandle
    var frames = 0
    init(file: FileHandle) { self.file = file }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, buffer.isValid,
            let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
            let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
            let pixels = buffer.imageBuffer
        else { return }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        var time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
        var data = Data(bytes: &time, count: 8)
        data.append(CVPixelBufferGetBaseAddress(pixels)!.assumingMemoryBound(to: UInt8.self), count: CVPixelBufferGetWidth(pixels) * 4)
        file.write(data)
        frames += 1
    }
}

func mainWindow() async -> SCWindow? {
    let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    return content?.windows
        .filter { $0.owningApplication?.bundleIdentifier == bundleID && $0.windowLayer == 0 }
        .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
}

let start = Date()
var found: SCWindow?
while found == nil, Date().timeIntervalSince(start) < 60 {
    found = await mainWindow()
    if found == nil { try await Task.sleep(for: .milliseconds(250)) }
}
guard let window = found,
    let display = try await SCShareableContent.current.displays.first(where: { $0.frame.intersects(window.frame) }),
    let screen = NSScreen.screens.first(where: {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
    })
else {
    FileHandle.standardError.write("edgeprobe: no window for \(bundleID)\n".data(using: .utf8)!)
    exit(1)
}
let scale = screen.backingScaleFactor
let width = min(widthPt, window.frame.width)
// display-local points, top-left origin: a screen-space crop, so glass draws as composited
let rect = CGRect(
    x: window.frame.minX - display.frame.minX, y: window.frame.minY - display.frame.minY + window.frame.height * yFraction,
    width: width, height: 1)
let config = SCStreamConfiguration()
config.sourceRect = rect
config.width = Int(width * scale)
config.height = Int(scale)
config.pixelFormat = kCVPixelFormatType_32BGRA
config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
config.queueDepth = 8
config.showsCursor = false
var header = [UInt32(config.width), UInt32(scale)]
FileManager.default.createFile(atPath: outPath, contents: Data(bytes: &header, count: 8))
let recorder = Recorder(file: FileHandle(forWritingAtPath: outPath)!)
recorder.file.seekToEndOfFile()
let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: nil)
try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: DispatchQueue(label: "edgeprobe"))
stream.startCapture { error in
    guard let error else { return }
    FileHandle.standardError.write("edgeprobe: \(error)\n".data(using: .utf8)!)
    exit(1)
}
print("edgeprobe: window \(window.windowID) at \(window.frame), row y \(Int(rect.minY)) pt, \(config.width) px at \(scale)x")
while Date().timeIntervalSince(start) < seconds, await mainWindow()?.windowID == window.windowID {
    try await Task.sleep(for: .milliseconds(500))
}
stream.stopCapture()
print("edgeprobe: \(recorder.frames) frames")

/// a motion runs between rests (no new frame for 100 ms). its edge is the rightmost point that differs
/// from whichever bounding rest is the panel's shut state: against the open state it sits still at the open edge
func read(_ path: String) {
    let data = try! Data(contentsOf: URL(fileURLWithPath: path))
    let px = Int(data.withUnsafeBytes { $0.load(as: UInt32.self) })
    let scale = Int(data.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self) })
    let stride = 8 + px * 4
    let frames: [(t: Double, row: [UInt8])] = Swift.stride(from: 8, to: data.count - stride + 1, by: stride).map { o in
        (data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: Double.self) }, [UInt8](data[(o + 8)..<(o + stride)]))
    }
    func edge(_ a: [UInt8], _ b: [UInt8]) -> Int? {
        for x in Swift.stride(from: px - 1, through: 0, by: -1) {
            let i = x * 4
            if max(abs(Int(a[i]) - Int(b[i])), abs(Int(a[i + 1]) - Int(b[i + 1])), abs(Int(a[i + 2]) - Int(b[i + 2]))) > 24 {
                return x / scale
            }
        }
        return nil
    }
    var bounds = [0]
    for i in 1..<frames.count where frames[i].t - frames[i - 1].t > 0.1 { bounds.append(i) }
    bounds.append(frames.count)
    for (start, end) in zip(bounds, bounds.dropFirst()) where start > 0 && end - start > 2 {
        let motion = frames[start..<end]
        func trace(_ ref: [UInt8]) -> [(t: Double, x: Int)] {
            motion.compactMap { f in edge(f.row, ref).map { (t: f.t, x: $0) } }
        }
        func glides(_ s: [(t: Double, x: Int)]) -> Int { zip(s, s.dropFirst()).filter { (1...40).contains(abs($1.x - $0.x)) }.count }
        let before = trace(frames[start - 1].row), after = trace(frames[end - 1].row)
        let series = glides(before) >= glides(after) ? before : after
        guard let first = series.first, let last = series.last else { continue }
        let steps = zip(series, series.dropFirst()).map { (dx: $1.x - $0.x, dt: ($1.t - $0.t) * 1000) }
        print(String(
            format: "t %.2f  %d → %d  frames %d  max step %d pt  max gap %.1f ms  steps %@", first.t - frames[0].t, first.x, last.x,
            series.count, steps.map { abs($0.dx) }.max() ?? 0, steps.map(\.dt).max() ?? 0,
            steps.map { String(format: "%d@%.0f", $0.dx, $0.dt) }.joined(separator: " ")))
    }
}
