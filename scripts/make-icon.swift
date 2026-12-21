#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: make-icon.swift OUTPUT.icns\n", stderr)
    exit(1)
}

let outputICNS = CommandLine.arguments[1]

func renderIcon(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixels, height: pixels)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    let s = CGFloat(pixels)
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225

    // Rounded background squircle
    let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colors = [
        CGColor(red: 0.19, green: 0.50, blue: 0.96, alpha: 1),
        CGColor(red: 0.07, green: 0.28, blue: 0.74, alpha: 1),
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    ctx.restoreGState()

    // Subtle border
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.24))
    ctx.setLineWidth(max(1, s * 0.014))
    ctx.strokePath()
    ctx.restoreGState()

    if let sym = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: s * 0.44, weight: .semibold)) {
        let tinted = NSImage(size: sym.size, flipped: false) { drawRect in
            sym.draw(in: drawRect)
            NSColor.white.set()
            drawRect.fill(using: .sourceAtop)
            return true
        }
        let targetW = s * 0.50
        let aspect = sym.size.height / max(sym.size.width, 1)
        let targetH = targetW * aspect
        ctx.saveGState()
        ctx.translateBy(x: s * 0.5, y: s * 0.5)
        ctx.rotate(by: -.pi / 8)
        tinted.draw(in: CGRect(x: -targetW / 2, y: -targetH / 2, width: targetW, height: targetH))
        ctx.restoreGState()
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// Standard PNG-backed Apple ICNS chunks (macOS 10.7+ / 14+)
let chunks: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("ic11", 32),
    ("icp6", 64),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024),
]

func be32(_ value: UInt32) -> Data {
    var v = value.bigEndian
    return Data(bytes: &v, count: 4)
}

var body = Data()
for (code, px) in chunks {
    let png = renderIcon(pixels: px)
    body.append(contentsOf: code.utf8)
    body.append(be32(UInt32(8 + png.count)))
    body.append(png)
}

var icns = Data("icns".utf8)
icns.append(be32(UInt32(8 + body.count)))
icns.append(body)

try icns.write(to: URL(fileURLWithPath: outputICNS))
